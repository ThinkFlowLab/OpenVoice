"""Offline lifecycle and boundary checks; no device or model inference is claimed."""
import asyncio
import errno
import importlib.util
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
from types import SimpleNamespace

import httpx
import pytest

from . import service
from .bootstrap import SignedExtensions
from .service import ASR_MODEL, LLM_MODEL, Models, Workers


@pytest.fixture(autouse=True)
def worker_ports(monkeypatch):
    with socket.socket() as asr, socket.socket() as llm:
        asr.bind(("127.0.0.1", 0))
        llm.bind(("127.0.0.1", 0))
        ports = {"asr": asr.getsockname()[1], "llm": llm.getsockname()[1]}
    monkeypatch.setattr(service, "WORKER_PORTS", ports)
    return ports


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
        with pytest.raises(RuntimeError, match="Workers are not started"):
            await workers.watch()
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
                    with pytest.raises(RuntimeError, match="Workers are not started"):
                        await workers.watch()
                finally:
                    # Reap every spawned child even if a regression loses its reference.
                    for process in started:
                        if process.returncode is None:
                            process.kill()
                            await process.wait()
    asyncio.run(run())


@pytest.mark.parametrize("large", [False, True])
def test_worker_logs_keep_tail_and_append_both_streams_across_restarts(tmp_path, large):
    async def run():
        logfile = tmp_path / "workers.log"
        previous = b"previous run\n" + (b"x" * (5 * 1024 * 1024) if large else b"")
        logfile.write_bytes(previous)
        commands = {name: [sys.executable, "-c",
                          f"import sys; print('{name} output'); print('{name} error', file=sys.stderr)"]
                    for name in ("asr", "llm")}
        workers = Workers(commands, tmp_path)
        for _ in range(2):
            retained = logfile.read_bytes()[-5 * 1024 * 1024:]
            try:
                await workers.start()
                await asyncio.gather(*(process.wait() for process in workers.processes.values()))
            finally:
                await workers.close()
            contents = logfile.read_bytes()
            assert contents.startswith(retained)
            lines = contents[len(retained):].decode().splitlines()
            for name in commands:
                assert lines.count(f"{name} output") == lines.count(f"{name} error") == 1
        assert not (tmp_path / "workers.log.1").exists()
        assert not (tmp_path / "asr.log").exists() and not (tmp_path / "llm.log").exists()
    asyncio.run(run())


@pytest.mark.parametrize("name", ["asr", "llm"])
def test_busy_worker_port_rejects_start_and_allows_retry(tmp_path, monkeypatch, worker_ports, name):
    async def run():
        sleeper = [sys.executable, "-c", "import time; time.sleep(60)"]
        workers = Workers({"asr": sleeper, "llm": sleeper}, tmp_path)
        started = []
        spawn = asyncio.create_subprocess_exec

        async def track(*args, **kwargs):
            process = await spawn(*args, **kwargs)
            started.append(process)
            return process

        monkeypatch.setattr(asyncio, "create_subprocess_exec", track)
        try:
            with socket.socket() as occupied:
                occupied.bind(("127.0.0.1", worker_ports[name]))
                occupied.listen()
                with pytest.raises(RuntimeError, match=f"{name} worker port {worker_ports[name]} is already in use"):
                    await workers.start()
                assert not started
            await workers.start()
            assert len(started) == 2
        finally:
            await workers.close()
        assert all(process.returncode is not None for process in started)
    asyncio.run(run())


@pytest.mark.parametrize("mode", ["matching", "wrong", "missing", "html"])
def test_worker_readiness_and_exit(tmp_path, monkeypatch, mode):
    client = httpx.AsyncClient

    def respond(request):
        assert request.url.host == "127.0.0.1" and request.url.path == "/v1/models"
        expected = {service.WORKER_PORTS["asr"]: ASR_MODEL,
                    service.WORKER_PORTS["llm"]: LLM_MODEL}[request.url.port]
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


def test_signed_extension_mapping_loads_a_real_desktop_extension(tmp_path):
    import _ctypes
    original = Path(_ctypes.__file__)
    target = tmp_path / ("mapped" + original.suffix)
    shutil.copyfile(original, target)
    finder = SignedExtensions(tmp_path, {"_ctypes": target.name})
    spec = finder.find_spec("_ctypes")
    loaded = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(loaded)
    assert loaded.__version__ == _ctypes.__version__
    assert finder.find_spec("unrelated") is None


def test_bootstrap_main_with_signed_native_path_and_mapped_extension(tmp_path):
    import sysconfig

    native, payload = tmp_path / "native", tmp_path / "app"
    native.mkdir()
    package = payload / "host" / "harmonyos"
    package.mkdir(parents=True)
    extension = Path(importlib.machinery.PathFinder.find_spec("_ctypes").origin)
    for file in extension.parent.iterdir():
        if file.suffix in (".pyd", ".so", ".dll") and file != extension:
            shutil.copyfile(file, native / file.name)
    mapped = native / ("mapped" + extension.suffix)
    shutil.copyfile(extension, mapped)
    (payload / "native-extensions.json").write_text(json.dumps({"_ctypes": mapped.name}))
    bootstrap = package / "bootstrap.py"
    shutil.copyfile(Path(service.__file__).with_name("bootstrap.py"), bootstrap)
    # Exercise the actual stdlib/import setup; model/web packages are outside this test.
    for name in ("httpx", "websockets", "numpy", "pydantic_core", "fastapi"):
        (payload / (name + ".py")).write_text("__version__ = 'test'\n")
    (package / "service.py").write_text(
        "async def serve(native_dir, data_dir):\n"
        "    import _ctypes\n"
        "    assert _ctypes.__file__ == str(native_dir / '" + mapped.name + "')\n"
        "    print('bootstrap main reached serve')\n")
    script = (
        "import os, sys\n"
        f"sys.path[:] = [{sysconfig.get_path('stdlib')!r}, {str(native)!r}]\n"
        "read_fd, write_fd = os.pipe()\n"
        f"sys.argv = [{str(bootstrap)!r}, '--native-dir', {str(native)!r}, "
        f"'--data-dir', {str(tmp_path)!r}, '--lifetime-fd', str(read_fd)]\n"
        f"exec(compile(open({str(bootstrap)!r}, encoding='utf-8').read(), {str(bootstrap)!r}, 'exec'), "
        f"{{'__name__': '__main__', '__file__': {str(bootstrap)!r}}})\n")
    result = subprocess.run([sys.executable, "-S", "-c", script],
                            env=dict(os.environ, PYTHONPATH=str(native)),
                            capture_output=True, text=True, timeout=15)
    assert result.returncode == 0, result.stderr
    assert "bootstrap main reached serve" in result.stdout


@pytest.mark.skipif(os.name != "posix", reason="TIME_WAIT reuse has POSIX socket semantics")
def test_worker_start_after_closed_connection(tmp_path, worker_ports):
    with socket.socket() as listener:
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
        listener.listen()
        with socket.create_connection(listener.getsockname(), timeout=2) as client:
            connection, _ = listener.accept()
            connection.close()  # Server closes first, leaving its port in TIME_WAIT.
            assert client.recv(1) == b""
    with socket.socket() as probe:
        with pytest.raises(OSError) as caught:
            probe.bind(("127.0.0.1", port))
        assert caught.value.errno == errno.EADDRINUSE
    worker_ports["asr"] = port

    async def run():
        sleeper = [sys.executable, "-c", "import time; time.sleep(60)"]
        workers = Workers({"asr": sleeper, "llm": sleeper}, tmp_path)
        try:
            await workers.start()
            assert len(workers.processes) == 2
        finally:
            await workers.close()
    asyncio.run(run())


@pytest.mark.parametrize("mode", ["ready_error", "server_error", "stop_loading", "stop_serving", "worker_exit"])
def test_host_service_reaps_workers_and_supervision(tmp_path, monkeypatch, mode):
    # configure_host must not leak routes or limits into other shared Host tests.
    for key in ("HOST", "PORT", "ASR_URL", "ASR_MODEL", "ASR_FAST_URL", "LLM_URL", "LLM_MODEL",
                "DATA_DIR", "WARM_UP", "MAX_SESSIONS"):
        monkeypatch.setenv("OPENVOICE_" + key, "")

    async def run():
        import signal
        loop = asyncio.get_running_loop()
        handlers, children, watched = {}, [], []
        monkeypatch.setattr(loop, "add_signal_handler", lambda sig, fn: handlers.update({sig: fn}))
        monkeypatch.setattr(loop, "remove_signal_handler", lambda sig: handlers.pop(sig))
        monkeypatch.setattr(Models, "read", lambda path: None)
        sleeper = [sys.executable, "-c", "import time; time.sleep(60)"]
        monkeypatch.setattr(service, "worker_commands", lambda *args: {"asr": sleeper, "llm": sleeper})
        start, watch = Workers.start, Workers.watch

        async def started(self):
            await start(self)
            children.extend(self.processes.values())

        async def ready(self):
            if mode == "ready_error":
                raise RuntimeError("readiness failed")
            if mode == "stop_loading":
                handlers[signal.SIGTERM]()
                await asyncio.Future()

        async def watching(self):
            try:
                await watch(self)
            finally:
                watched.append(True)

        def create_app(vad_factory):
            assert vad_factory() == tmp_path / "libopenvoice_vad.so"
            return "shared Host"

        class Server:
            started = False
            should_exit = False

            def __init__(self, config):
                pass

            async def serve(self):
                self.started = True
                if mode == "server_error":
                    await asyncio.sleep(0)
                    raise RuntimeError("server startup failed")
                if mode == "stop_serving":
                    handlers[signal.SIGTERM]()
                if mode == "worker_exit":
                    children[0].terminate()
                while not self.should_exit:
                    await asyncio.sleep(.001)

        def config(app, **options):
            assert app == "shared Host"
            assert options["host"] == "127.0.0.1" and options["port"] == 8765
            assert options["access_log"] is False

        monkeypatch.setattr(Workers, "start", started)
        monkeypatch.setattr(Workers, "ready", ready)
        monkeypatch.setattr(Workers, "watch", watching)
        monkeypatch.setitem(sys.modules, "uvicorn", SimpleNamespace(Config=config, Server=Server))
        monkeypatch.setitem(sys.modules, "host.sessions.app", SimpleNamespace(create_app=create_app))
        monkeypatch.setitem(sys.modules, "host.harmonyos.vad", SimpleNamespace(NativeVAD=lambda path: path))
        errors = {"ready_error": "readiness failed", "server_error": "server startup failed",
                  "worker_exit": "asr worker exited unexpectedly"}
        if mode in errors:
            with pytest.raises(RuntimeError, match=errors[mode]):
                await asyncio.wait_for(service.serve(tmp_path, tmp_path), 5)
        else:
            await asyncio.wait_for(service.serve(tmp_path, tmp_path), 5)
        assert len(children) == 2 and all(child.returncode is not None for child in children)
        assert not handlers
        assert bool(watched) == (mode not in ("ready_error", "stop_loading"))
        assert service.os.environ["OPENVOICE_ASR_MODEL"] == ASR_MODEL
        assert service.os.environ["OPENVOICE_LLM_MODEL"] == LLM_MODEL
        assert service.os.environ["OPENVOICE_ASR_FAST_URL"] == "none"
        assert service.os.environ["OPENVOICE_DATA_DIR"] == str(tmp_path)

    asyncio.run(run())
