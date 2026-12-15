"""Offline lifecycle and boundary checks; no device or model inference is claimed."""
import asyncio
import json
import sys

import httpx
import pytest

from .service import Models, Workers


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

        async def track(*args, **kwargs):
            process = await spawn(*args, **kwargs)
            started.append(process)
            return process

        monkeypatch.setattr(asyncio, "create_subprocess_exec", track)
        with pytest.raises(OSError):
            await workers.start()
        assert len(started) == 1 and started[0].returncode is not None
        assert not workers.processes
        workers = Workers({"asr": sleeper, "llm": sleeper}, tmp_path)
        for _ in range(2):
            await workers.start()
            processes = list(workers.processes.values())
            with pytest.raises(RuntimeError, match="already started"):
                await workers.start()
            await workers.close()
            assert all(p.returncode is not None for p in processes)
    asyncio.run(run())


def test_worker_readiness_rejects_a_different_service(tmp_path):
    async def run():
        workers = Workers({"asr": [sys.executable, "-c", "import time; time.sleep(60)"],
                           "llm": [sys.executable, "-c", "import time; time.sleep(60)"]}, tmp_path)
        await workers.start()
        try:
            async with httpx.AsyncClient(transport=httpx.MockTransport(
                    lambda req: httpx.Response(200, json={"data": [{"id": "wrong-model"}]}))) as client:
                with pytest.raises(ExceptionGroup) as caught:
                    await workers.ready(client, timeout=1)
            for error in caught.value.exceptions:
                assert isinstance(error, RuntimeError)
                assert "Unexpected model on worker port" in str(error)
        finally:
            await workers.close()
    asyncio.run(run())
