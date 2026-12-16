"""Own two resident llama-server processes."""
import asyncio
import json
import logging
import time
from dataclasses import dataclass
from pathlib import Path

import httpx

log = logging.getLogger("openvoice.harmonyos")
ASR_MODEL = "Qwen/Qwen3-ASR-1.7B"
LLM_MODEL = "Qwen3-4B-Instruct-2507"


@dataclass(frozen=True)
class Models:
    asr: Path
    encoder: Path
    llm: Path
    threads: int = 8

    @classmethod
    def read(cls, file: Path):
        data = json.loads(file.read_text(encoding="utf-8"))
        if set(data) != {"asr", "encoder", "llm", "threads"}:
            raise ValueError("config.json needs exactly asr, encoder, llm and threads")
        if type(data["threads"]) is not int or not 1 <= data["threads"] <= 32:
            raise ValueError("threads must be an integer in 1..32")
        paths = {}
        for key in ("asr", "encoder", "llm"):
            if not isinstance(data[key], str) or not data[key]:
                raise ValueError(f"{key} must be a model filename")
            path = Path(data[key])
            if not path.is_absolute():
                path = file.parent / path
            with path.open("rb") as stream:
                if stream.read(4) != b"GGUF":
                    raise ValueError(f"{key} is not a GGUF model")
            paths[key] = path
        return cls(**paths, threads=data["threads"])


def worker_commands(native_dir: Path, models: Models):
    common = [str(native_dir / "llama-server"), "--host", "127.0.0.1", "--threads", str(models.threads),
              "--threads-batch", str(models.threads), "--n-gpu-layers", "0", "--parallel", "1",
              "--ctx-size", "8192", "--no-webui", "--offline", "--jinja", "--log-verbosity", "1"]
    return {
        "asr": common + ["--port", "8100", "--model", str(models.asr), "--mmproj", str(models.encoder),
                         "--alias", ASR_MODEL, "--n-predict", "1024", "--temp", "0"],
        "llm": common + ["--port", "8101", "--model", str(models.llm), "--alias", LLM_MODEL,
                         "--n-predict", "1024", "--temp", "0"],
    }


class Workers:
    """Call start()/close() sequentially; always close in finally around ready()/watch()."""
    def __init__(self, commands, directory):
        self.commands, self.directory = commands, directory
        self.processes = {}
        self.started_at = {}
        self._starting = False

    async def start(self):
        if self._starting or self.processes:
            raise RuntimeError("Workers already started")
        self._starting = True
        try:
            with (self.directory / "workers.log").open("ab") as output:
                for name, argv in self.commands.items():
                    started = time.monotonic()
                    self.processes[name] = await asyncio.create_subprocess_exec(
                        *argv, stdin=asyncio.subprocess.DEVNULL, stdout=output, stderr=output)
                    self.started_at[name] = started
                    log.info("%s worker started pid=%d CPU", name, self.processes[name].pid)
        except BaseException:
            await self.close()
            raise
        finally:
            self._starting = False

    async def ready(self, timeout=180):
        async def wait(name, port):
            async with asyncio.timeout(timeout):
                while True:
                    process = self.processes[name]
                    if process.returncode is not None:
                        raise RuntimeError(f"{name} worker exited {process.returncode}; see workers.log")
                    try:
                        response = await client.get(f"http://127.0.0.1:{port}/v1/models")
                        response.raise_for_status()
                        expected = ASR_MODEL if name == "asr" else LLM_MODEL
                        try:
                            model_ids = [item["id"] for item in response.json()["data"]]
                        except (KeyError, TypeError, ValueError) as error:
                            raise RuntimeError(f"Invalid model list from worker port {port}") from error
                        if expected not in model_ids:
                            raise RuntimeError(f"Unexpected model on worker port {port}")
                        log.info("%s worker ready pid=%d startup_ms=%.1f", name, process.pid,
                                 (time.monotonic() - self.started_at[name]) * 1000)
                        return
                    except (OSError, httpx.RequestError, httpx.HTTPStatusError):
                        await asyncio.sleep(.25)
        # TaskGroup cancels the sibling waiter if either worker fails.
        async with httpx.AsyncClient(timeout=2, trust_env=False) as client:
            async with asyncio.TaskGroup() as group:
                group.create_task(wait("asr", 8100))
                group.create_task(wait("llm", 8101))

    async def watch(self):
        tasks = {asyncio.create_task(process.wait()): name for name, process in self.processes.items()}
        try:
            done, _ = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
            task = next(iter(done))
            name = tasks[task]
            raise RuntimeError(f"{name} worker exited unexpectedly with code {task.result()}; see workers.log")
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)

    async def close(self):
        for process in self.processes.values():
            if process.returncode is None:
                try:
                    process.terminate()
                except ProcessLookupError:
                    pass
        for name, process in self.processes.items():
            try:
                await asyncio.wait_for(process.wait(), 5)
            except TimeoutError:
                process.kill()
                await process.wait()
            log.info("%s worker reaped code=%s", name, process.returncode)
        self.processes.clear()
        self.started_at.clear()
