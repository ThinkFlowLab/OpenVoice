#!/usr/bin/env python3
"""Cold-start measurement (#245, #212): launch to the first dictation, and memory.

Each run makes the Mac cold in the chosen way, launches a build, times the host
and every model server becoming ready, sends one fixture utterance to the host's
POST /v1/dictate as soon as the speech model it needs answers, then waits for the
remaining servers and an idle period and samples memory. With several builds the
runs alternate (A B, B A, A B, ...), so drift on the machine hits both alike.

    apps/macos/scripts/measure-cold-start.py \\
        --build release=./release.app --build candidate=apps/macos/.build/OpenVoice.app \\
        --state process-cold --runs 10 --out cold-start-runs

States:
  process-cold  the app, host and every model server have exited; the disk cache is kept
  true-cold     process-cold, and the disk cache is emptied first (sudo -n /usr/sbin/purge),
                like the first launch after a restart
  kept-loaded   Keep models loaded after quitting is on: the model servers the last quit
                kept are running, the app and host are not

It reports #264's cold-start targets, each stage watched in its own thread:

  C1-lite  app launched -> a correct result from the host's POST /v1/dictate. A lighter
           version of C1, which stops at the first correct paste in TextEdit: it bypasses
           the microphone and the paste, which the release procedure in
           docs/verification/README.md still checks by hand.
  C2       host process spawned -> /v1/listen accepts a hands-free session (answers
           start, sent as the app sends it, with ready)
  C3       speech server spawned -> its first POST /v1/audio/transcriptions answered,
           for each speech server (asr, and asr_fast when it runs)

The first dictation is sent once C2 and the C3 of the speech server it uses are
met, so it never shares that server with a probe. In the kept-loaded state the
model servers were spawned before the launch, and C3 is not reported.

Timing uses one monotonic clock (time.monotonic_ns); a process's spawn time comes
from proc_pid_rusage and is converted onto it. Memory is each process's
phys_footprint (what Activity Monitor shows as Memory), read with proc_pid_rusage,
which counts the unified memory MLX allocates that resident size misses. A process
belongs to a build when its executable is the build's own: the app binary, or the
Python under Contents/Resources/host/python (as HostSupervisor.ourPythons decides).

Writes, under --out: runs.jsonl (one line per run, failures included, never
dropped), run.json (machine, builds, fixture and settings) and summary.json.
Python 3.9 (the system python3) and the standard library only.
"""
from __future__ import annotations

import argparse
import base64
import ctypes
import hashlib
import json
import os
import platform
import plistlib
import re
import signal
import socket
import statistics
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Dict, List, Optional, Tuple

BUNDLE_ID = "dev.openvoice.app"
HOST_PORT = 8765
# HostSupervisor.Service ports. The embedding server runs only while notes are on.
MODEL_PORTS = {"asr": 8100, "asr_fast": 8103, "llm": 8101, "embed": 8106}
ALL_PORTS = [HOST_PORT] + list(MODEL_PORTS.values())
SAMPLE_EVERY_S = 0.2
POLL_EVERY_S = 0.05
DEFAULT_TEXT = "The quick brown fox jumps over the lazy dog."

# ---------------------------------------------------------------- libproc


class _RUsageInfoV2(ctypes.Structure):
    _fields_ = [("ri_uuid", ctypes.c_uint8 * 16)] + [(name, ctypes.c_uint64) for name in (
        "ri_user_time", "ri_system_time", "ri_pkg_idle_wkups", "ri_interrupt_wkups", "ri_pageins",
        "ri_wired_size", "ri_resident_size", "ri_phys_footprint", "ri_proc_start_abstime",
        "ri_proc_exit_abstime", "ri_child_user_time", "ri_child_system_time",
        "ri_child_pkg_idle_wkups", "ri_child_interrupt_wkups", "ri_child_pageins",
        "ri_child_elapsed_abstime", "ri_diskio_bytesread", "ri_diskio_byteswritten")]


class _TimebaseInfo(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


_libsystem = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
_RUSAGE_INFO_V2 = 2
_timebase = _TimebaseInfo()
_libsystem.mach_timebase_info(ctypes.byref(_timebase))


def all_pids() -> List[int]:
    buf = (ctypes.c_int * 16384)()
    count = _libsystem.proc_listallpids(buf, ctypes.sizeof(buf))
    return [pid for pid in buf[:max(0, count)] if pid > 0]


def pid_path(pid: int) -> str:
    buf = ctypes.create_string_buffer(4096)
    length = _libsystem.proc_pidpath(pid, buf, len(buf))
    return buf.raw[:length].decode("utf-8", "replace") if length > 0 else ""


def pid_usage(pid: int) -> Optional[Tuple[int, int]]:
    """(phys_footprint bytes, CPU time ns) or None when the process is gone."""
    info = _RUsageInfoV2()
    if _libsystem.proc_pid_rusage(pid, _RUSAGE_INFO_V2, ctypes.byref(info)) != 0:
        return None
    cpu = (info.ri_user_time + info.ri_system_time) * _timebase.numer // _timebase.denom
    return info.ri_phys_footprint, cpu


_libsystem.mach_absolute_time.restype = ctypes.c_uint64


def pid_started_ns(pid: int) -> Optional[int]:
    """When the process was spawned, on time.monotonic_ns's clock; None when it is gone."""
    info = _RUsageInfoV2()
    if _libsystem.proc_pid_rusage(pid, _RUSAGE_INFO_V2, ctypes.byref(info)) != 0:
        return None
    now_mono, now_mach = time.monotonic_ns(), _libsystem.mach_absolute_time()
    return now_mono - (now_mach - info.ri_proc_start_abstime) * _timebase.numer // _timebase.denom


# ---------------------------------------------------------------- processes


class Build:
    def __init__(self, label: str, app: str):
        self.label = label
        self.app = Path(app).resolve()
        if not (self.app / "Contents/Info.plist").is_file():
            sys.exit(f"{app}: not an app bundle")
        info = plistlib.loads((self.app / "Contents/Info.plist").read_bytes())
        self.version = info.get("CFBundleShortVersionString", "")
        self.build = info.get("CFBundleVersion", "")
        self.binary = os.path.realpath(self.app / "Contents/MacOS/OpenVoice")
        self.python = os.path.realpath(self.app / "Contents/Resources/host/python") + "/"

    def owns(self, path: str) -> bool:
        return path == self.binary or path.startswith(self.python)

    def describe(self) -> dict:
        return {"label": self.label, "app": str(self.app), "version": self.version, "build": self.build,
                "binary_sha256": sha256(Path(self.binary))}


def any_openvoice(path: str) -> bool:
    """Any build's app binary or bundled Python, wherever the bundle lives."""
    return path.endswith("/Contents/MacOS/OpenVoice") or "/Contents/Resources/host/python/" in path


def pids_where(test) -> List[int]:
    me = os.getpid()
    return [pid for pid in all_pids() if pid != me and test(pid_path(pid))]


def listeners(port: int) -> List[int]:
    out = subprocess.run(["lsof", "-nP", f"-iTCP:{port}", "-sTCP:LISTEN", "-t"],
                         capture_output=True, text=True).stdout
    return [int(p) for p in out.split()]


def app_running() -> List[int]:
    return pids_where(lambda p: p.endswith("/Contents/MacOS/OpenVoice"))


def quit_app(wait_s: float = 15) -> None:
    """Quit the app the way the menu does, so it stops (or keeps) its servers itself."""
    if not app_running():
        return
    subprocess.run(["osascript", "-e", f'quit app id "{BUNDLE_ID}"'], capture_output=True)
    deadline = time.monotonic() + wait_s
    while app_running() and time.monotonic() < deadline:
        time.sleep(0.2)
    for pid in app_running():
        os.kill(pid, signal.SIGKILL)


def stop_everything(kill_listeners: bool) -> Optional[str]:
    """Quit the app and end every OpenVoice process; None when all ports are free, else why not."""
    quit_app()
    for sig in (signal.SIGTERM, signal.SIGKILL):
        for pid in pids_where(any_openvoice):
            try:
                os.kill(pid, sig)
            except ProcessLookupError:
                pass
        time.sleep(1)
    deadline = time.monotonic() + 10
    while True:
        busy = {port: listeners(port) for port in ALL_PORTS}
        busy = {port: pids for port, pids in busy.items() if pids}
        if not busy:
            return None
        if time.monotonic() > deadline:
            if kill_listeners:
                for pids in busy.values():
                    for pid in pids:
                        os.kill(pid, signal.SIGKILL)
                kill_listeners = False
                deadline = time.monotonic() + 5
                continue
            who = "; ".join(f"port {port}: " + ", ".join(f"{pid} {pid_path(pid) or '?'}" for pid in pids)
                            for port, pids in busy.items())
            return f"ports still in use after stopping OpenVoice ({who}); stop these by hand or pass --kill-listeners"
        time.sleep(0.5)


def defaults_read(key: str) -> Optional[str]:
    out = subprocess.run(["defaults", "read", BUNDLE_ID, key], capture_output=True, text=True)
    return out.stdout.strip() if out.returncode == 0 else None


def defaults_write_bool(key: str, value: Optional[str]) -> None:
    if value is None:
        subprocess.run(["defaults", "delete", BUNDLE_ID, key], capture_output=True)
    else:
        subprocess.run(["defaults", "write", BUNDLE_ID, key, "-bool", "true" if value in ("1", "true") else "false"])


# ---------------------------------------------------------------- HTTP

_http = urllib.request.build_opener(urllib.request.ProxyHandler({}))  # never a proxy for 127.0.0.1


def get_json(port: int, path: str) -> Optional[dict]:
    """The JSON object a 200 answer carries, else None."""
    try:
        with _http.open(f"http://127.0.0.1:{port}{path}", timeout=0.5) as response:
            if response.status != 200:
                return None
            body = json.loads(response.read() or b"null")
            return body if isinstance(body, dict) else None
    except (OSError, ValueError, urllib.error.URLError):
        return None


def post_form(port: int, path: str, fields: Dict[str, str], wav_field: str, wav: bytes,
              timeout_s: float) -> Tuple[Optional[int], Optional[dict], str]:
    """A multipart POST of text fields and one WAV: (HTTP status, JSON body, error)."""
    boundary = uuid.uuid4().hex
    parts = [f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n{value}\r\n'.encode()
             for name, value in fields.items()]
    body = b"".join(parts + [
        f'--{boundary}\r\nContent-Disposition: form-data; name="{wav_field}"; filename="fixture.wav"\r\n'
        f"Content-Type: audio/wav\r\n\r\n".encode(),
        wav, f"\r\n--{boundary}--\r\n".encode()])
    request = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=body, method="POST",
                                     headers={"Content-Type": f"multipart/form-data; boundary={boundary}"})
    try:
        with _http.open(request, timeout=timeout_s) as response:
            return response.status, json.loads(response.read()), ""
    except urllib.error.HTTPError as error:
        return error.code, None, error.read()[:500].decode("utf-8", "replace")
    except (OSError, ValueError) as error:
        return None, None, repr(error)


def dictate(wav: bytes, options: dict, timeout_s: float) -> Tuple[Optional[int], Optional[dict], str]:
    return post_form(HOST_PORT, "/v1/dictate", {"options": json.dumps(options)}, "audio", wav, timeout_s)


def transcribes(port: int, model: Optional[str], wav: bytes, timeout_s: float) -> bool:
    """C3's stop: the speech server answers a transcription of the fixture."""
    status, body, _ = post_form(port, "/v1/audio/transcriptions", {"model": model} if model else {},
                                "file", wav, timeout_s)
    return status == 200 and isinstance(body, dict) and isinstance(body.get("text"), str)


def _ws_send(sock: socket.socket, opcode: int, data: bytes) -> None:
    """One masked client frame (RFC 6455 5.2)."""
    n = len(data)
    head = bytes([0x80 | opcode]) + (bytes([0x80 | n]) if n < 126 else
                                     bytes([0x80 | 126]) + n.to_bytes(2, "big") if n < 65536 else
                                     bytes([0x80 | 127]) + n.to_bytes(8, "big"))
    mask = os.urandom(4)
    sock.sendall(head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))


def _ws_read(reader) -> Tuple[Optional[int], bytes]:
    """(opcode, payload) of the next server frame; (None, b"") when the connection ends."""
    head = reader.read(2)
    if len(head) < 2:
        return None, b""
    n = head[1] & 0x7F
    if n >= 126:
        n = int.from_bytes(reader.read(2 if n == 126 else 8), "big")
    mask = reader.read(4) if head[1] & 0x80 else b""
    payload = reader.read(n)
    if mask:
        payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
    return head[0] & 0x0F, payload


def listen_accepts(options: dict, timeout_s: float = 5) -> bool:
    """C2's stop: the host's /v1/listen WebSocket answers a hands-free start, as the app sends it, with ready.
    The session is stopped at once."""
    start = {"type": "start", "audio": {"encoding": "pcm_s16le", "sample_rate": 16000, "channels": 1},
             "options": options, "vad": {"model": "silero", "end_silence_ms": 512, "partials": True}}
    try:
        with socket.create_connection(("127.0.0.1", HOST_PORT), timeout=timeout_s) as sock:
            key = base64.b64encode(os.urandom(16)).decode()
            sock.sendall((f"GET /v1/listen HTTP/1.1\r\nHost: 127.0.0.1:{HOST_PORT}\r\nUpgrade: websocket\r\n"
                          f"Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
            reader = sock.makefile("rb")
            if b" 101 " not in reader.readline():
                return False
            while reader.readline() not in (b"\r\n", b""):
                pass
            _ws_send(sock, 0x1, json.dumps(start).encode())
            while True:
                opcode, payload = _ws_read(reader)
                if opcode == 0x1:
                    kind = json.loads(payload).get("type")
                    if kind == "ready":
                        _ws_send(sock, 0x1, b'{"type": "stop"}')
                        _ws_send(sock, 0x8, (1000).to_bytes(2, "big"))
                        return True
                    if kind == "error":
                        return False
                elif opcode is None or opcode == 0x8:
                    return False
    except (OSError, ValueError, AttributeError):
        return False


def spawned_ns(port: int, build: Build) -> Optional[int]:
    """When the build's process listening on the port was spawned."""
    starts = [pid_started_ns(pid) for pid in listeners(port) if build.owns(pid_path(pid))]
    starts = [s for s in starts if s is not None]
    return min(starts) if starts else None


def normalized(text: str) -> str:
    return re.sub(r"[\W_]+", "", text.lower())


# ---------------------------------------------------------------- memory sampling


class Sampler(threading.Thread):
    """Samples phys_footprint and CPU time of a build's processes every 200 ms, by role."""

    def __init__(self, build: Build):
        super().__init__(daemon=True)
        self.build = build
        self.roles: Dict[int, str] = {}
        self.samples: List[Tuple[int, Dict[int, Tuple[str, int, int]]]] = []
        self.lock = threading.Lock()
        self.halt = threading.Event()

    def role(self, pid: int, path: str) -> str:
        if pid in self.roles:
            return self.roles[pid]
        if path == self.build.binary:
            role = "app"
        else:
            out = subprocess.run(["ps", "-o", "ppid=,command=", "-p", str(pid)], capture_output=True, text=True).stdout
            ppid, _, command = out.strip().partition(" ")
            role = "other"
            if "host.sessions" in command:
                role = "host"
            else:
                for name, port in MODEL_PORTS.items():
                    if re.search(rf"--port\s+{port}\b", command):
                        role = name
                        break
                else:  # vLLM's engine processes: their server's role. The pid list runs newest first, so
                    # a child can come before its parent: resolve the parent first.
                    parent = int(ppid) if ppid.strip().isdigit() else 0
                    parent_path = pid_path(parent) if parent > 1 else ""
                    if self.build.owns(parent_path):
                        role = self.role(parent, parent_path)
        self.roles[pid] = role
        return role

    def take(self) -> Dict[int, Tuple[str, int, int]]:
        now: Dict[int, Tuple[str, int, int]] = {}
        for pid in all_pids():
            path = pid_path(pid)
            if not self.build.owns(path):
                continue
            usage = pid_usage(pid)
            if usage:
                now[pid] = (self.role(pid, path), usage[0], usage[1])
        return now

    def run(self) -> None:
        while not self.halt.is_set():
            started = time.monotonic_ns()
            sample = self.take()
            with self.lock:
                self.samples.append((started, sample))
            self.halt.wait(max(0.0, SAMPLE_EVERY_S - (time.monotonic_ns() - started) / 1e9))

    def stop(self) -> None:
        self.halt.set()
        self.join(timeout=5)

    @staticmethod
    def by_role(sample: Dict[int, Tuple[str, int, int]]) -> Dict[str, int]:
        totals: Dict[str, int] = {}
        for role, footprint, _ in sample.values():
            totals[role] = totals.get(role, 0) + footprint
        totals["total"] = sum(v for k, v in totals.items())
        return totals

    def peak(self, since_ns: int) -> Dict[str, float]:
        with self.lock:
            samples = [self.by_role(s) for t, s in self.samples if t >= since_ns]
        roles = {role for s in samples for role in s}
        return {role: mib(max(s.get(role, 0) for s in samples)) for role in sorted(roles)} if samples else {}

    def cpu_ms(self, since_ns: int) -> Dict[str, float]:
        first: Dict[int, int] = {}
        last: Dict[int, Tuple[str, int]] = {}
        with self.lock:
            for t, sample in self.samples:
                if t < since_ns:
                    continue
                for pid, (role, _, cpu) in sample.items():
                    first.setdefault(pid, cpu)
                    last[pid] = (role, cpu)
        totals: Dict[str, float] = {}
        for pid, (role, cpu) in last.items():
            totals[role] = totals.get(role, 0.0) + (cpu - first[pid]) / 1e6
        totals["total"] = sum(totals.values())
        return {role: round(ms) for role, ms in sorted(totals.items())}


def mib(n: int) -> float:
    return round(n / 2**20, 1)


def idle_memory(build: Build, samples: int = 5) -> Dict[str, float]:
    """The median of a few quick samples, each role and the total."""
    taker = Sampler(build)
    seen = []
    for _ in range(samples):
        seen.append(Sampler.by_role(taker.take()))
        time.sleep(SAMPLE_EVERY_S)
    roles = {role for s in seen for role in s}
    return {role: mib(int(statistics.median(s.get(role, 0) for s in seen))) for role in sorted(roles)}


# ---------------------------------------------------------------- one run


def ms(since_ns: int, at_ns: Optional[int]) -> Optional[int]:
    return None if at_ns is None else round((at_ns - since_ns) / 1e6)


def prepare(state: str, build: Build, args) -> Optional[str]:
    """Make the Mac cold in the chosen way; None when ready to launch, else why not."""
    if state in ("process-cold", "true-cold"):
        why = stop_everything(args.kill_listeners)
        if why:
            return why
        if state == "true-cold":
            out = subprocess.run(["sudo", "-n", "/usr/sbin/purge"], capture_output=True, text=True)
            if out.returncode != 0:
                return "purge failed: true-cold needs passwordless sudo for /usr/sbin/purge (" + out.stderr.strip() + ")"
        return None
    # kept-loaded: the servers this build's last quit kept are running, nothing else is. Without them
    # (the first run, another build's servers, a failed run), launch once, wait for every server, quit.
    def kept_by_this_build() -> bool:
        pids = [listeners(MODEL_PORTS[name]) for name in args.services]
        return all(pids) and all(build.owns(pid_path(pid)) for found in pids for pid in found)

    if not kept_by_this_build():
        why = stop_everything(args.kill_listeners)
        if why:
            return why
        subprocess.run(["open", "-n", str(build.app)], check=True)
        deadline = time.monotonic() + args.timeout
        while not all(get_json(MODEL_PORTS[name], "/v1/models") for name in args.services) \
                and time.monotonic() < deadline:
            time.sleep(0.5)
        time.sleep(2)
    quit_app()
    time.sleep(1)
    kept = [name for name in args.services if listeners(MODEL_PORTS[name])]
    if set(kept) != set(args.services):
        return f"after quitting, kept {kept or 'nothing'}, expected {args.services}"
    if listeners(HOST_PORT):
        return "the host still answers after quitting"
    if not all(build.owns(pid_path(pid)) for name in kept for pid in listeners(MODEL_PORTS[name])):
        return "a kept model server belongs to another build"
    return None


SPEECH_SERVICES = ("asr", "asr_fast")


class Stamps:
    """When each stage was first seen (time.monotonic_ns), set by the watcher threads."""

    def __init__(self):
        self.at: Dict[str, int] = {}
        self.cond = threading.Condition()

    def set(self, name: str, at: Optional[int] = None) -> None:
        with self.cond:
            self.at.setdefault(name, time.monotonic_ns() if at is None else at)
            self.cond.notify_all()

    def get(self, name: str) -> Optional[int]:
        with self.cond:
            return self.at.get(name)

    def has(self, *names: str) -> bool:
        with self.cond:
            return all(name in self.at for name in names)


def watch_host(stamps: Stamps, build: Build, options: dict, halt: threading.Event) -> None:
    """The host answers /v1/capabilities ("host"), then /v1/listen accepts a session ("listen", C2's stop)."""
    while not halt.is_set():
        if not stamps.has("host") and get_json(HOST_PORT, "/v1/capabilities") is not None:
            stamps.set("host")
            spawned = spawned_ns(HOST_PORT, build)
            if spawned is not None:
                stamps.set("host_spawned", spawned)
        if stamps.has("host") and listen_accepts(options):
            stamps.set("listen")
            return
        halt.wait(POLL_EVERY_S)


def watch_model(stamps: Stamps, build: Build, name: str, wav: bytes, timeout_s: float,
                halt: threading.Event) -> None:
    """The server answers /v1/models (name), then, for a speech server, a transcription (name_transcribed,
    C3's stop)."""
    port, model = MODEL_PORTS[name], None
    while not halt.is_set():
        if not stamps.has(name):
            listed = get_json(port, "/v1/models")
            if listed is not None:
                stamps.set(name)
                spawned = spawned_ns(port, build)
                if spawned is not None:
                    stamps.set(name + "_spawned", spawned)
                data = listed.get("data")
                model = data[0].get("id") if isinstance(data, list) and data and isinstance(data[0], dict) else None
        if stamps.has(name):
            if name not in SPEECH_SERVICES:
                return
            if transcribes(port, model, wav, timeout_s):
                stamps.set(name + "_transcribed")
                return
        halt.wait(POLL_EVERY_S)


def measure(build: Build, state: str, run: int, wav: bytes, args) -> dict:
    row: dict = {"build": build.label, "run": run, "state": state,
                 "started_at": datetime.now(timezone.utc).isoformat(timespec="seconds")}
    why = prepare(state, build, args)
    if why:
        row.update(status="setup_failed", detail=why)
        return row

    sampler = Sampler(build)
    sampler.start()
    t0 = time.monotonic_ns()
    launched = subprocess.run(["open", "-n", str(build.app)], capture_output=True, text=True)
    if launched.returncode != 0:
        sampler.stop()
        row.update(status="launch_failed", detail=launched.stderr.strip())
        return row

    speech = args.speech_services[0]
    speech_run = [name for name in args.services if name in SPEECH_SERVICES]
    # Every stage the run waits for; the first dictation waits for C2 and its speech server's C3.
    stages = ["host", "listen"] + args.services + [name + "_transcribed" for name in speech_run]
    needed = ["host", "listen", speech, speech + "_transcribed"]
    stamps, halt = Stamps(), threading.Event()
    watchers = [threading.Thread(target=watch_host, args=(stamps, build, args.options, halt), daemon=True)]
    watchers += [threading.Thread(target=watch_model, args=(stamps, build, name, wav, args.dictate_timeout, halt),
                                  daemon=True) for name in args.services]
    for watcher in watchers:
        watcher.start()
    deadline = t0 + int(args.timeout * 1e9)
    attempts: List[dict] = []
    correct: Optional[dict] = None
    while True:
        now = time.monotonic_ns()
        if stamps.has(*needed):
            # With --until-correct a wrong one is sent again once the text model answers, then every 0.5 s.
            again = (args.until_correct and correct is None and attempts
                     and ("llm" not in args.services or stamps.has("llm")) and now - attempts[-1]["end"] >= 5e8)
            if not attempts or again:
                start = time.monotonic_ns()
                status, body, error = dictate(wav, args.options, args.dictate_timeout)
                attempt = {"start": start, "end": time.monotonic_ns(), "http": status, "body": body, "error": error}
                attempts.append(attempt)
                text = body.get("text", "") if isinstance(body, dict) else ""
                if status == 200 and normalized(text) == normalized(args.expect):
                    correct = attempt
        done = attempts and (correct is not None or not args.until_correct)
        if done and stamps.has(*stages):
            break
        if now > deadline:
            break
        time.sleep(POLL_EVERY_S)
    halt.set()
    for watcher in watchers:
        watcher.join(timeout=1)

    row["ready_ms"] = {name: ms(t0, stamps.get(name)) for name in ["host"] + args.services}
    row["listen_ms"] = ms(t0, stamps.get("listen"))
    row["first_transcription_ms"] = {name: ms(t0, stamps.get(name + "_transcribed")) for name in speech_run}
    row["spawned_ms"] = {name: ms(t0, stamps.get(name + "_spawned")) for name in ["host"] + args.services}

    def since_spawn(name: str, stop: str) -> Optional[int]:
        """A target from the process's spawn; None when it was spawned before the launch (kept-loaded)."""
        spawned, at = stamps.get(name + "_spawned"), stamps.get(stop)
        return None if spawned is None or at is None or spawned < t0 else ms(spawned, at)

    row["targets_ms"] = {"C2": since_spawn("host", "listen"),
                         "C3": {name: since_spawn(name, name + "_transcribed") for name in speech_run}}
    missing = [name for name in stages if stamps.get(name) is None]
    if not attempts:
        sampler.stop()
        row.update(status="timeout", detail=f"not ready within {args.timeout:g} s: {', '.join(missing)}",
                   memory_peak_mib=sampler.peak(t0))
        return row

    def described(attempt: dict) -> dict:
        result = attempt["body"] if isinstance(attempt["body"], dict) else {}
        return {"http": attempt["http"], "text": result.get("text", ""), "error": attempt["error"] or None,
                "warnings": result.get("warnings"), "timings_ms": result.get("timings_ms"),
                "models": result.get("models")}

    first = attempts[0]
    row["first_dictation_ms"] = ms(t0, first["end"])
    row["dictate_ms"] = ms(first["start"], first["end"])
    row["dictation"] = described(first)
    if args.until_correct:
        row["attempts"] = len(attempts)
        if correct is not None:
            row["first_correct_ms"] = ms(t0, correct["end"])
            row["correct_dictate_ms"] = ms(correct["start"], correct["end"])
            row["correct_dictation"] = described(correct)
    # C1-lite stops at the first correct result: with --until-correct a later attempt may be it.
    row["targets_ms"]["C1_lite"] = ms(t0, correct["end"]) if correct is not None else None
    if correct is None:
        row["status"] = "wrong_text" if any(a["http"] == 200 for a in attempts) else "dictation_failed"
    elif missing:
        row.update(status="timeout", detail=f"not ready within {args.timeout:g} s: {', '.join(missing)}")
    else:
        row["status"] = "ok"

    if row["status"] == "ok":
        time.sleep(args.idle_wait)
        row["memory_idle_mib"] = idle_memory(build)
    sampler.stop()
    row["memory_peak_mib"] = sampler.peak(t0)
    row["cpu_ms"] = sampler.cpu_ms(t0)
    return row


# ---------------------------------------------------------------- summary


def describe(values: List[float]) -> dict:
    return {"n": len(values), "min": min(values), "median": statistics.median(values), "max": max(values)} if values else {"n": 0}


def summarize(rows: List[dict], builds: List[Build]) -> dict:
    summary = {}
    for build in builds:
        mine = [r for r in rows if r["build"] == build.label]
        # A row marked "excluded" by hand (a setup fault, such as another measurement on the Mac) stays in the
        # rows and is counted apart, never as a result.
        ok = [r for r in mine if r["status"] == "ok" and not r.get("excluded")]
        failures: Dict[str, int] = {}
        for r in mine:
            if r not in ok:
                kind = "excluded" if r.get("excluded") else r["status"]
                failures[kind] = failures.get(kind, 0) + 1
        stages = {name: describe([r["ready_ms"][name] for r in ok]) for name in (ok[0]["ready_ms"] if ok else {})}

        def target(pick) -> dict:
            values = [pick(r.get("targets_ms") or {}) for r in ok]
            return describe([v for v in values if v is not None])

        speech_run = sorted({name for r in ok for name in (r.get("targets_ms") or {}).get("C3", {})})
        summary[build.label] = {
            "runs": len(mine), "ok": len(ok), "failures": failures,
            "targets_ms": {"C1_lite": target(lambda t: t.get("C1_lite")), "C2": target(lambda t: t.get("C2")),
                           "C3": {name: target(lambda t, name=name: t.get("C3", {}).get(name)) for name in speech_run}},
            "first_dictation_ms": describe([r["first_dictation_ms"] for r in ok]),
            "dictate_ms": describe([r["dictate_ms"] for r in ok]),
            "first_correct_ms": describe([r["first_correct_ms"] for r in ok if "first_correct_ms" in r]),
            "ready_ms": stages,
            "memory_idle_total_mib": describe([r["memory_idle_mib"]["total"] for r in ok]),
            "memory_peak_total_mib": describe([r["memory_peak_mib"]["total"] for r in ok]),
        }
    return summary


def print_summary(summary: dict) -> None:
    for label, s in summary.items():
        first, idle, peak = s["first_dictation_ms"], s["memory_idle_total_mib"], s["memory_peak_total_mib"]
        print(f"{label}: {s['ok']}/{s['runs']} ok" + (f", failures {s['failures']}" if s["failures"] else ""))
        if first["n"]:
            targets = s["targets_ms"]
            shown = [("C1-lite", "launch -> first correct /v1/dictate", targets["C1_lite"]),
                     ("C2", "host spawned -> /v1/listen ready", targets["C2"])]
            shown += [(f"C3 {name}", f"{name} spawned -> first transcription", stat)
                      for name, stat in targets["C3"].items()]
            for name, what, stat in shown:
                value = f"median {stat['median']:.0f} ms  (min {stat['min']}, max {stat['max']})" if stat["n"] \
                    else "not measured (spawned before launch)"
                print(f"  {name:12} {what:38} {value}")
            print(f"  first dictation (the first result, right or not) median {first['median']:.0f} ms")
            for name, stage in s["ready_ms"].items():
                print(f"  {name + ' answers':16} median {stage['median']:.0f} ms after launch")
            print(f"  memory idle      median {idle['median']:.0f} MiB, peak median {peak['median']:.0f} MiB")
    labels = list(summary)
    if len(labels) == 2 and all(summary[l]["targets_ms"]["C1_lite"]["n"] for l in labels):
        a, b = (summary[l]["targets_ms"]["C1_lite"]["median"] for l in labels)
        print(f"{labels[1]} vs {labels[0]}: C1-lite median {100 * (b - a) / a:+.1f}%")


# ---------------------------------------------------------------- main


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def machine() -> dict:
    def sysctl(name: str) -> str:
        return subprocess.run(["sysctl", "-n", name], capture_output=True, text=True).stdout.strip()
    build = subprocess.run(["sw_vers", "-buildVersion"], capture_output=True, text=True).stdout.strip()
    return {"model": sysctl("hw.model"), "chip": sysctl("machdep.cpu.brand_string"),
            "ram_gib": int(sysctl("hw.memsize") or 0) // 2**30, "cpus": int(sysctl("hw.ncpu") or 0),
            "os": platform.mac_ver()[0], "os_build": build}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--build", action="append", required=True, metavar="LABEL=APP",
                        help="a build to measure; give two to alternate them")
    parser.add_argument("--state", choices=["process-cold", "true-cold", "kept-loaded"], default="process-cold")
    parser.add_argument("--runs", type=int, default=10, help="runs per build (default 10)")
    parser.add_argument("--mode", choices=["polish", "transcribe"], default="polish",
                        help="polish: clean-up on, the default (config A); transcribe: clean-up off (config B)")
    parser.add_argument("--speed", choices=["accurate", "fast"], default="accurate",
                        help="fast: the 4-bit speech model (config D)")
    parser.add_argument("--services", default="asr,asr_fast,llm",
                        help="model servers the build starts and the run waits for (default asr,asr_fast,llm)")
    parser.add_argument("--fixture", help="16 kHz WAV; default: generated with say from --say")
    parser.add_argument("--say", help="what the generated fixture says (default: --expect)")
    parser.add_argument("--expect", default=DEFAULT_TEXT,
                        help="the correct result, compared ignoring case, spaces and punctuation")
    parser.add_argument("--until-correct", action="store_true",
                        help="send a wrong first result again (once the text model answers, then every 0.5 s) "
                             "and record the first correct one too")
    parser.add_argument("--timeout", type=float, default=180, help="seconds for every server to answer (default 180)")
    parser.add_argument("--dictate-timeout", type=float, default=60)
    parser.add_argument("--idle-wait", type=float, default=30,
                        help="seconds after the last server is ready before the idle memory sample (default 30)")
    parser.add_argument("--kill-listeners", action="store_true",
                        help="also kill a process on an OpenVoice port that isn't an OpenVoice build's")
    parser.add_argument("--out", default="cold-start-runs", help="output folder (default cold-start-runs)")
    args = parser.parse_args()

    builds = []
    for spec in args.build:
        label, sep, app = spec.partition("=")
        if not sep or not label or not app:
            parser.error(f"--build {spec}: expected LABEL=APP")
        builds.append(Build(label, app))
    if len({b.label for b in builds}) != len(builds):
        parser.error("build labels must differ")
    args.services = [s for s in args.services.split(",") if s]
    unknown = [s for s in args.services if s not in MODEL_PORTS]
    if unknown:
        parser.error(f"unknown services {unknown}; known: {list(MODEL_PORTS)}")
    args.speech_services = ["asr_fast" if args.speed == "fast" else "asr"]
    if args.speech_services[0] not in args.services:
        parser.error(f"--services must include {args.speech_services[0]}")
    args.options = {"mode": args.mode, "speed": args.speed}

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    fixture = Path(args.fixture) if args.fixture else out / "fixture.wav"
    if not fixture.exists():
        subprocess.run(["say", "-o", str(fixture), "--data-format=LEI16@16000", args.say or args.expect], check=True)
    wav = fixture.read_bytes()

    kept_before = defaults_read("keepModelsLoaded")
    (out / "run.json").write_text(json.dumps({
        "machine": machine(), "state": args.state, "runs_per_build": args.runs,
        "options": args.options, "services": args.services, "timeout_s": args.timeout,
        "idle_wait_s": args.idle_wait, "until_correct": args.until_correct, "fixture": {"path": str(fixture), "sha256": sha256(fixture), "says": args.say or args.expect,
                    "expect": args.expect},
        "builds": [b.describe() for b in builds],
        "started_at": datetime.now(timezone.utc).isoformat(timespec="seconds")}, indent=2) + "\n")

    rows: List[dict] = []
    defaults_write_bool("keepModelsLoaded", "true" if args.state == "kept-loaded" else "false")
    try:
        with open(out / "runs.jsonl", "a") as log:
            for run in range(1, args.runs + 1):
                order = builds if run % 2 else list(reversed(builds))
                for build in order:
                    print(f"-- {build.label} run {run}/{args.runs} ({args.state})", flush=True)
                    row = measure(build, args.state, run, wav, args)
                    rows.append(row)
                    log.write(json.dumps(row, ensure_ascii=False) + "\n")
                    log.flush()
                    shown = f"first dictation {row['first_dictation_ms']} ms" if "first_dictation_ms" in row else ""
                    print(f"   {row['status']} {shown} {row.get('detail', '')}".rstrip(), flush=True)
                    if row["status"] == "setup_failed" and "purge" in row.get("detail", ""):
                        sys.exit(row["detail"])
    finally:
        defaults_write_bool("keepModelsLoaded", kept_before)
        stop_everything(kill_listeners=False)

    summary = summarize(rows, builds)
    (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(f"==> {out}/runs.jsonl, {out}/summary.json")
    print_summary(summary)


if __name__ == "__main__":
    main()
