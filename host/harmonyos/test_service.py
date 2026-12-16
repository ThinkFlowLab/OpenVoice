"""Offline lifecycle and boundary checks; no device or model inference is claimed."""
import asyncio
import json
import sys

import httpx
import pytest

from .service import ASR_MODEL, LLM_MODEL, Models, Workers


def test_model_config_rejects_wrong_files_and_invalid_thread_count(tmp_path):
    model = tmp_path / "model.gguf"
    model.write_bytes(b"GGUFtest")
    config = tmp_path / "config.json"
    data = dict(asr="model.gguf", encoder="model.gguf", llm="model.gguf", threads=8)
    config.write_text(json.dumps(data))
    assert Models.read(config).asr == model
    for invalid in (0, -1, 33, True, "8"):
        config.write_text(json.dumps(dict(data, threads=invalid)))
        with pytest.raises(ValueError):
            Models.read(config)
    config.write_text(json.dumps(data))
    model.write_bytes(b"html error page")
    with pytest.raises(ValueError, match="GGUF"):
        Models.read(config)


def test_workers_reap_on_partial_start_failure_and_repeat(tmp_path, monkeypatch):
    async def run():
        sleeper = [sys.executable, "-c", "import time; time.sleep(60)"]
        workers = Workers({"asr": sleeper, "llm": [str(tmp_path / "does-not-exist")]}, tmp_path)
        started = []
        spawn = asyncio.create_subprocess_exec
        entered, resume = asyncio.Event(), asyncio.Event()

        async def track(*args, **kwargs):
            if not entered.is_set():
                entered.set()
                await resume.wait()
            assert resume.is_set(), "A second start attempted to spawn a worker"
            process = await spawn(*args, **kwargs)
            started.append(process)
            return process

        monkeypatch.setattr(asyncio, "create_subprocess_exec", track)
        start = asyncio.create_task(workers.start())
        try:
            await asyncio.wait_for(entered.wait(), 5)
            with pytest.raises(RuntimeError, match="already started"):
                await workers.start()
        finally:
            resume.set()
            with pytest.raises(OSError):
                await start
        assert len(started) == 1 and started[0].returncode is not None
        assert not workers.processes
        workers.commands["llm"] = sleeper
        for _ in range(2):
            started.clear()
            try:
                results = await asyncio.gather(workers.start(), workers.start(), return_exceptions=True)
                assert sum(result is None for result in results) == 1
                errors = [result for result in results if result is not None]
                assert len(errors) == 1 and isinstance(errors[0], RuntimeError)
                assert str(errors[0]) == "Workers already started"
                assert len(started) == 2
                assert set(workers.processes.values()) == set(started)
            finally:
                try:
                    await workers.close()
                    assert all(p.returncode is not None for p in started)
                finally:
                    # Reap every spawned child even if a regression loses its reference.
                    for process in started:
                        if process.returncode is None:
                            process.kill()
                            await process.wait()
    asyncio.run(run())


def test_worker_logs_append_both_streams_across_restarts(tmp_path):
    async def run():
        logfile = tmp_path / "workers.log"
        logfile.write_bytes(b"previous run\n")
        commands = {name: [sys.executable, "-c",
                          f"import sys; print('{name} output'); print('{name} error', file=sys.stderr)"]
                    for name in ("asr", "llm")}
        workers = Workers(commands, tmp_path)
        for _ in range(2):
            try:
                await workers.start()
                await asyncio.gather(*(process.wait() for process in workers.processes.values()))
            finally:
                await workers.close()
        lines = logfile.read_text().splitlines()
        assert lines[0] == "previous run"
        for name in commands:
            assert lines.count(f"{name} output") == lines.count(f"{name} error") == 2
        assert not (tmp_path / "asr.log").exists() and not (tmp_path / "llm.log").exists()
    asyncio.run(run())


@pytest.mark.parametrize("mode", ["matching", "wrong", "missing", "html"])
def test_worker_readiness_and_exit(tmp_path, monkeypatch, mode):
    client = httpx.AsyncClient

    def respond(request):
        assert request.url.host == "127.0.0.1" and request.url.path == "/v1/models"
        expected = {8100: ASR_MODEL, 8101: LLM_MODEL}[request.url.port]
        if mode == "missing":
            return httpx.Response(200, json={"object": "list"})
        if mode == "html":
            return httpx.Response(200, text="<html>another service</html>")
        return httpx.Response(200, json={"data": [{"id": expected if mode == "matching" else "wrong-model"}]})

    def local_client(**options):
        assert options["trust_env"] is False
        return client(transport=httpx.MockTransport(respond), **options)

    monkeypatch.setattr(httpx, "AsyncClient", local_client)

    async def run():
        workers = Workers({"asr": [sys.executable, "-c", "import time; time.sleep(60)"],
                           "llm": [sys.executable, "-c", "import time; time.sleep(60)"]}, tmp_path)
        await workers.start()
        children = list(workers.processes.values())
        try:
            if mode == "matching":
                await workers.ready(timeout=1)
                workers.processes["asr"].terminate()
                with pytest.raises(RuntimeError, match="asr worker exited unexpectedly with code"):
                    await asyncio.wait_for(workers.watch(), 5)
            else:
                with pytest.raises(ExceptionGroup) as caught:
                    await workers.ready(timeout=1)
                message = "Unexpected model" if mode == "wrong" else "Invalid model list from worker port"
                for error in caught.value.exceptions:
                    assert isinstance(error, RuntimeError)
                    assert message in str(error)
        finally:
            await workers.close()
        assert all(child.returncode is not None for child in children)
    asyncio.run(run())
