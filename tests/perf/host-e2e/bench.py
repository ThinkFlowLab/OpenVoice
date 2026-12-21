"""End-to-end performance comparison: the Python host and the Rust host, same machine, same model servers, same audio.

Usage (from the repository root):
    .venv/bin/python -I tests/perf/host-e2e/bench.py --out tests/perf/host-e2e/out [--rust-bin PATH]
    .venv/bin/python -I tests/perf/host-e2e/bench.py --out tests/perf/host-e2e/out --report   # tables from results.json

It expects a real ASR server on --real-port (llama-server with Qwen3-ASR, see README.md). It starts the instant stub
(stub_asr.py) itself, and both hosts twice: once behind the real model, once behind the stub. Everything is loopback.
Scenarios alternate between the hosts on every iteration, so drift (thermal, battery, other load) hits both equally.
"""
import argparse
import asyncio
import hashlib
import json
import os
import pathlib
import platform
import shutil
import statistics
import struct
import subprocess
import sys
import threading
import time

import httpx
import websockets

ROOT = pathlib.Path(__file__).resolve().parents[3]
HERE = pathlib.Path(__file__).resolve().parent
# The Rust host lives on the experiment/rust-host branch (#265). Build it there and pass --rust-bin, or run from
# a checkout of that branch, where this default exists.
RUST_BIN = ROOT / "host/macos-rust/target/release/openvoice-macos-experiment"
PY = ROOT / ".venv/bin/python"
HOSTS = ("python", "rust")
JOB_DEADLINE_S = 120


# ---------------------------------------------------------------- audio

def say(out, name, text):
    aiff, wav = out / f"{name}.aiff", out / f"{name}.wav"
    if not wav.exists():
        subprocess.run(["say", "-o", str(aiff), text], check=True)
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(aiff), str(wav)], check=True)
    data = wav.read_bytes()
    return data[data.index(b"data") + 8:]


def wav_bytes(pcm):
    return (b"RIFF" + struct.pack("<I", 36 + len(pcm)) + b"WAVEfmt "
            + struct.pack("<IHHIIHH", 16, 1, 1, 16000, 32000, 2, 16) + b"data" + struct.pack("<I", len(pcm)) + pcm)


def silence(seconds):
    return bytes(int(seconds * 16000) * 2)


PARAGRAPH = " ".join([
    "This is a long recording for the durable jobs test.",
    "The host cuts it into pieces of about thirty seconds at the quietest moment.",
    "Each piece goes to the speech model on its own, and the job saves its progress after every piece.",
    "If the host restarts, the job resumes at the first piece that is not done.",
    "The text of all the pieces is joined at the end, with a space between English sentences.",
] * 3)


def corpus(out):
    a = say(out, "a", "Good morning team.")
    b = say(out, "b", "The build passed on the first try.")
    medium = say(out, "medium", "Please schedule the design review for Thursday afternoon at three o'clock.")
    para = say(out, "para", PARAGRAPH)
    clips = {
        "short": a,                       # ~1.2 s
        "medium": medium,                 # ~3.8 s
        "long": para[:45 * 32000],        # 45 s
        "job": para,                      # ~66.8 s
        "handsfree": silence(0.6) + a + silence(1.2) + b + silence(1.2),
    }
    return {k: v for k, v in clips.items()}


# ---------------------------------------------------------------- processes

def ps(pid):
    """(rss_kib, cpu_seconds) of one process, from ps."""
    out = subprocess.run(["ps", "-o", "rss=,time=", "-p", str(pid)], capture_output=True, text=True).stdout.split()
    if len(out) < 2:
        return None
    rss, t = int(out[0]), out[1]
    secs = 0.0
    for part in t.replace("-", ":").split(":"):
        secs = secs * 60 + float(part)
    return rss, secs


class Sampler:
    """Polls a process's RSS every 100 ms to find the peak."""

    def __init__(self, pid):
        self.pid, self.peak, self.stop = pid, 0, threading.Event()
        self.thread = threading.Thread(target=self.run, daemon=True)
        self.thread.start()

    def run(self):
        while not self.stop.is_set():
            s = ps(self.pid)
            if s:
                self.peak = max(self.peak, s[0])
            self.stop.wait(0.1)


class Host:
    def __init__(self, kind, port, asr_port, out, tag):
        self.kind, self.port, self.tag = kind, port, tag
        data = out / f"data-{kind}-{tag}"
        shutil.rmtree(data, ignore_errors=True)
        data.mkdir(mode=0o700, parents=True)
        env = {k: v for k, v in os.environ.items() if not k.startswith("OPENVOICE_")}
        env.update(OPENVOICE_PORT=str(port), OPENVOICE_JOBS="1", OPENVOICE_DATA_DIR=str(data))
        if kind == "rust":
            cmd = [str(RUST_BIN)]
            env["OPENVOICE_EXPERIMENTAL_ASR_PORT"] = str(asr_port)
        else:
            cmd = [str(PY), "-m", "host.sessions"]
            env.update(OPENVOICE_ASR_URL=f"http://127.0.0.1:{asr_port}", OPENVOICE_ASR_FAST_URL="none",
                       OPENVOICE_LLM_URL="http://127.0.0.1:9", OPENVOICE_WARM_UP="0")
        self.log = open(out / f"host-{kind}-{tag}.log", "w")
        self.t0 = time.perf_counter()
        self.proc = subprocess.Popen(cmd, cwd=ROOT, env=env, stdout=self.log, stderr=subprocess.STDOUT)
        try:
            self.startup_ms = self.wait_ready()
        except BaseException:
            self.close()  # the caller never gets this object
            raise

    def wait_ready(self):
        deadline = time.perf_counter() + 60
        while time.perf_counter() < deadline:
            try:
                if httpx.get(f"http://127.0.0.1:{self.port}/v1/capabilities", timeout=0.5).status_code == 200:
                    return (time.perf_counter() - self.t0) * 1000
            except httpx.HTTPError:
                pass
            if self.proc.poll() is not None:
                raise RuntimeError(f"{self.kind} host exited, see its log")
            time.sleep(0.01)
        raise RuntimeError(f"{self.kind} host did not start")

    @property
    def base(self):
        return f"http://127.0.0.1:{self.port}"

    def close(self):
        self.proc.terminate()
        try:
            self.proc.wait(5)
        except subprocess.TimeoutExpired:
            self.proc.kill()
        self.log.close()


# ---------------------------------------------------------------- scenarios

async def dictate(client, host, pcm):
    t = time.perf_counter()
    r = await client.post(host.base + "/v1/dictate", files={"audio": ("a.wav", wav_bytes(pcm), "audio/wav")},
                          data={"options": json.dumps({"mode": "transcribe"})})
    ms = (time.perf_counter() - t) * 1000
    if r.status_code != 200:
        raise RuntimeError(f"{host.kind} dictate HTTP {r.status_code}: {r.text[:200]}")
    return ms, r.json().get("text", "")


async def listen(host, pcm, vad, pace, partials=False):
    """One /v1/listen session. Returns (connect_to_ready_ms, events with arrival times, t0 of first byte, stop time)."""
    events = []
    t = time.perf_counter()
    async with websockets.connect(f"ws://127.0.0.1:{host.port}/v1/listen", max_size=None) as ws:
        await ws.send(json.dumps({"type": "start",
                                  "audio": {"encoding": "pcm_s16le", "sample_rate": 16000, "channels": 1},
                                  "vad": {"model": vad, "partials": partials}, "options": {"mode": "transcribe"}}))
        ready = json.loads(await ws.recv())
        assert ready["type"] == "ready", ready
        ready_ms = (time.perf_counter() - t) * 1000

        async def reader():
            async for m in ws:
                e = json.loads(m)
                e["_t"] = time.perf_counter()
                events.append(e)
                if e["type"] == "done":
                    return
        task = asyncio.create_task(reader())
        # Real-time pace is a microphone: each 32 ms chunk (Silero's) is sent when its last sample would be
        # recorded, so audio position p ms is on the wire at t0 + p/1000.
        chunk = 1024 if pace else 64000
        t0 = time.perf_counter()
        for i in range(0, len(pcm), chunk):
            if pace:
                await asyncio.sleep(max(0.0, t0 + (i + chunk) / 32000 - time.perf_counter()))
            await ws.send(pcm[i:i + chunk])
        stop_at = time.perf_counter()
        await ws.send(json.dumps({"type": "stop"}))
        await asyncio.wait_for(task, 60)
    return ready_ms, events, t0, stop_at


async def push_to_talk(host, pcm):
    ready_ms, events, _, stop_at = await listen(host, pcm, "off", pace=False)
    finals = [e for e in events if e["type"] == "final"]
    if len(finals) != 1:
        raise RuntimeError(f"{host.kind} push-to-talk gave {len(finals)} finals")
    return ready_ms, (finals[0]["_t"] - stop_at) * 1000, finals[0]["result"]["text"]


async def hands_free(host, pcm, partials):
    """Real-time stream. Per utterance: how long after the audio position of speech_end the event arrived, and how
    long after speech_end the final arrived."""
    before = ps(host.proc.pid)
    _, events, t0, _ = await listen(host, pcm, "silero", pace=True, partials=partials)
    after = ps(host.proc.pid)
    ends = {e["utterance"]: e for e in events if e["type"] == "speech_end"}
    finals = {e["utterance"]: e for e in events if e["type"] == "final"}
    lag = [(e["_t"] - (t0 + e["end_ms"] / 1000)) * 1000 for e in ends.values()]
    final_after = [(finals[n]["_t"] - ends[n]["_t"]) * 1000 for n in ends if n in finals]
    cpu = after[1] - before[1]
    return dict(utterances=len(finals), end_lag_ms=lag, final_after_end_ms=final_after,
                partials=sum(e["type"] == "partial" for e in events), cpu_s=cpu, audio_s=len(pcm) / 32000,
                texts=[finals[n]["result"]["text"] for n in sorted(finals)])


async def throughput(host, pcm, seconds, clients):
    lat, rejected, errors, codes = [], 0, 0, {}
    end = time.perf_counter() + seconds
    before = ps(host.proc.pid)
    async with httpx.AsyncClient(timeout=60) as client:
        async def worker():
            nonlocal rejected, errors
            while time.perf_counter() < end:
                t = time.perf_counter()
                r = await client.post(host.base + "/v1/dictate",
                                      files={"audio": ("a.wav", wav_bytes(pcm), "audio/wav")},
                                      data={"options": json.dumps({"mode": "transcribe"})})
                if r.status_code == 200:
                    lat.append(round((time.perf_counter() - t) * 1000, 3))
                elif r.status_code == 429:
                    rejected += 1
                else:
                    errors += 1
                    codes[r.status_code] = codes.get(r.status_code, 0) + 1
        t = time.perf_counter()
        await asyncio.gather(*(worker() for _ in range(clients)))
        wall = time.perf_counter() - t
    after = ps(host.proc.pid)
    return dict(ok=len(lat), per_s=len(lat) / wall, rejected=rejected, errors=errors, error_codes=codes, latency_ms=lat,
                cpu_s=after[1] - before[1], wall_s=wall)


async def job(client, host, pcm):
    t = time.perf_counter()
    r = await client.post(host.base + "/v1/jobs", files={"audio": ("j.wav", wav_bytes(pcm), "audio/wav")},
                          data={"options": json.dumps({"mode": "transcribe"})})
    if r.status_code != 202:
        raise RuntimeError(f"{host.kind} job HTTP {r.status_code}")
    jid = r.json()["id"]
    while True:
        r = await client.get(f"{host.base}/v1/jobs/{jid}")
        if r.status_code != 200:
            raise RuntimeError(f"{host.kind} job poll HTTP {r.status_code}")
        j = r.json()
        if j["status"] in ("done", "failed", "cancelled"):
            break
        if time.perf_counter() - t > JOB_DEADLINE_S:
            raise RuntimeError(f"{host.kind} job still {j['status']} after {JOB_DEADLINE_S} s")
        await asyncio.sleep(0.05)
    ms = (time.perf_counter() - t) * 1000
    await client.delete(f"{host.base}/v1/jobs/{jid}")
    if j["status"] != "done":
        raise RuntimeError(f"{host.kind} job {j['status']}: {j.get('error')}")
    return ms, j.get("text") or ""


# ---------------------------------------------------------------- runner

def interleaved(n, warm):
    """Iteration order: warm-up runs are discarded; the first host alternates every iteration."""
    for i in range(warm + n):
        yield i < warm, (HOSTS if i % 2 == 0 else HOSTS[::-1])


async def run(args):
    out = pathlib.Path(args.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    clips = corpus(out)
    results = dict(meta=meta(clips, args), scenarios={})
    S = results["scenarios"]
    stub = subprocess.Popen([str(PY), "-I", str(HERE / "stub_asr.py"), str(args.stub_port)])
    time.sleep(0.5)
    hosts = {}
    try:
        # Startup: cold process start to the first 200 from /v1/capabilities, then idle memory one second later.
        S["startup"] = {h: dict(ms=[], idle_rss_kib=[]) for h in HOSTS}
        for skip, order in interleaved(args.startups, 1):
            for h in order:
                host = Host(h, 18790, args.stub_port, out, "startup")
                time.sleep(1)
                rss = ps(host.proc.pid)[0]
                host.close()
                if not skip:
                    S["startup"][h]["ms"].append(host.startup_ms)
                    S["startup"][h]["idle_rss_kib"].append(rss)
        print("startup done", flush=True)

        ports = dict(python=dict(real=18720, stub=18721), rust=dict(real=18710, stub=18711))
        for h in HOSTS:
            for backend, asr in (("real", args.real_port), ("stub", args.stub_port)):
                hosts[h, backend] = Host(h, ports[h][backend], asr, out, backend)
        samplers = {k: Sampler(v.proc.pid) for k, v in hosts.items()}
        cpu0 = {k: ps(v.proc.pid)[1] for k, v in hosts.items()}

        async with httpx.AsyncClient(timeout=120) as client:
            # Dictation latency.
            plan = [("real", "short", args.n), ("real", "medium", args.n), ("real", "long", max(3, args.n // 2)),
                    ("stub", "short", args.n_stub), ("stub", "long", args.n)]
            for backend, clip, n in plan:
                key = f"dictate/{backend}/{clip}"
                S[key] = {h: dict(ms=[], texts=[]) for h in HOSTS}
                for skip, order in interleaved(n, 2):
                    for h in order:
                        ms, text = await dictate(client, hosts[h, backend], clips[clip])
                        if not skip:
                            S[key][h]["ms"].append(ms)
                            S[key][h]["texts"].append(text)
                print(key, "done", flush=True)

            # Push-to-talk: stop to final.
            for backend, n in (("real", args.n), ("stub", args.n_stub)):
                key = f"push_to_talk/{backend}/short"
                S[key] = {h: dict(ready_ms=[], final_ms=[], texts=[]) for h in HOSTS}
                for skip, order in interleaved(n, 2):
                    for h in order:
                        ready_ms, final_ms, text = await push_to_talk(hosts[h, backend], clips["short"])
                        if not skip:
                            S[key][h]["ready_ms"].append(ready_ms)
                            S[key][h]["final_ms"].append(final_ms)
                            S[key][h]["texts"].append(text)
                print(key, "done", flush=True)

            # Hands-free Silero at real-time pace.
            for backend, partials in (("stub", False), ("real", True)):
                key = f"hands_free/{backend}/partials={'on' if partials else 'off'}"
                S[key] = {h: [] for h in HOSTS}
                for skip, order in interleaved(args.n_live, 1):
                    for h in order:
                        r = await hands_free(hosts[h, backend], clips["handsfree"], partials)
                        if not skip:
                            S[key][h].append(r)
                print(key, "done", flush=True)

            # Durable job.
            S["job/real/66.8s"] = {h: dict(ms=[], texts=[]) for h in HOSTS}
            for skip, order in interleaved(args.n_jobs, 1):
                for h in order:
                    ms, text = await job(client, hosts[h, "real"], clips["job"])
                    if not skip:
                        S["job/real/66.8s"][h]["ms"].append(ms)
                        S["job/real/66.8s"][h]["texts"].append(text)
            print("job done", flush=True)

        # Throughput: 4 clients in parallel against the stub, one host at a time.
        S["throughput/stub/short/4_clients"] = {}
        for h in HOSTS:
            await throughput(hosts[h, "stub"], clips["short"], 2, 4)  # warm-up
            S["throughput/stub/short/4_clients"][h] = await throughput(hosts[h, "stub"], clips["short"],
                                                                       args.tput_s, 4)
        print("throughput done", flush=True)

        S["resources"] = {}
        for (h, backend), host in hosts.items():
            samplers[h, backend].stop.set()
            S["resources"][f"{h}/{backend}"] = dict(peak_rss_kib=samplers[h, backend].peak,
                                                    cpu_s=ps(host.proc.pid)[1] - cpu0[h, backend])
    finally:
        for host in hosts.values():
            host.close()
        stub.terminate()
    results["meta"]["end"] = time.strftime("%Y-%m-%d %H:%M:%S")
    results["meta"]["sleep_events"] = sleep_events(results["meta"]["start"], results["meta"]["end"])
    if results["meta"]["sleep_events"]:
        print("WARNING: the Mac slept during the run; the timings are not valid:", results["meta"]["sleep_events"])
    (out / "results.json").write_text(json.dumps(results))
    print("wrote", out / "results.json")


async def run_throughput(args):
    """Throughput in short rounds, merged into an existing results.json with their own provenance. A fixed 30 s pause
    before each round lets closed sockets leave TIME_WAIT, so a host that opens a connection per request (as the Rust
    host did before 7a8eccc) can't fill the ephemeral ports. The full run's single long round stays as a soak check,
    without its per-request samples."""
    out = pathlib.Path(args.out).resolve()
    results = json.loads((out / "results.json").read_text())
    clips = corpus(out)
    t_start = time.strftime("%Y-%m-%d %H:%M:%S")
    stub = subprocess.Popen([str(PY), "-I", str(HERE / "stub_asr.py"), str(args.stub_port)])
    time.sleep(0.5)
    hosts, rounds = {}, {h: [] for h in HOSTS}
    try:
        for h in HOSTS:
            hosts[h] = Host(h, 18711 if h == "rust" else 18721, args.stub_port, out, "tput")
        for i in range(args.rounds + 1):
            for h in (HOSTS if i % 2 == 0 else HOSTS[::-1]):
                time.sleep(30)
                r = await throughput(hosts[h], clips["short"], 1 if i == 0 else args.round_s, 4)
                if i:
                    rounds[h].append(r)
                print(h, f"round {i}: {r['per_s']:.0f} req/s, errors {r['errors']}", flush=True)
    finally:
        for host in hosts.values():
            host.close()
        stub.terminate()
    S = results["scenarios"]
    if "throughput/stub/short/4_clients" in S and "throughput_soak" not in S:
        S["throughput_soak"] = S.pop("throughput/stub/short/4_clients")
        for h in HOSTS:
            S["throughput_soak"][h]["latency_ms"] = stats(S["throughput_soak"][h]["latency_ms"])
    S["throughput/stub/short/4_clients"] = {
        h: dict(ok=sum(r["ok"] for r in rs), per_s=statistics.median(r["per_s"] for r in rs),
                per_s_rounds=[r["per_s"] for r in rs], rejected=sum(r["rejected"] for r in rs),
                errors=sum(r["errors"] for r in rs), latency_ms=[x for r in rs for x in r["latency_ms"]],
                cpu_s=sum(r["cpu_s"] for r in rs), wall_s=sum(r["wall_s"] for r in rs))
        for h, rs in rounds.items()}
    results["meta"]["throughput"] = dict(**provenance(), rounds=args.rounds, round_s=args.round_s, start=t_start,
                                         end=time.strftime("%Y-%m-%d %H:%M:%S"))
    results["meta"]["throughput"]["sleep_events"] = sleep_events(t_start, results["meta"]["throughput"]["end"])
    if results["meta"]["throughput"]["sleep_events"]:
        print("WARNING: the Mac slept during the throughput rounds:", results["meta"]["throughput"]["sleep_events"])
    (out / "results.json").write_text(json.dumps(results))


def sleep_events(since, until):
    """Sleep or dark-wake entries from `pmset -g log` between two local times ("YYYY-MM-DD HH:MM:SS")."""
    log = subprocess.run(["pmset", "-g", "log"], capture_output=True, text=True).stdout.splitlines()
    marks = ("Entering Sleep", "DarkWake from", "Wake from")
    return [line[:19] + " " + next(m for m in marks if m in line) for line in log
            if since <= line[:19] <= until and any(m in line for m in marks)]


def provenance():
    """What was measured. The Rust binary may come from another checkout, so its hash identifies it, not `commit`."""
    git = lambda *a: subprocess.run(["git", *a], cwd=ROOT, capture_output=True, text=True).stdout.strip()  # noqa: E731
    return dict(commit=git("rev-parse", "--short", "HEAD"),
                # out/ doesn't count: the full run rewrites its tracked results before the throughput rounds.
                dirty=bool(git("status", "--porcelain", "--untracked-files=no", "--", ".", f":!{HERE.relative_to(ROOT)}/out")),
                rust_bin_sha256=hashlib.sha256(RUST_BIN.read_bytes()).hexdigest()[:16])


def meta(clips, args):
    hw = lambda k: subprocess.run(["sysctl", "-n", k], capture_output=True, text=True).stdout.strip()  # noqa: E731
    llama = subprocess.run(["llama-server", "--version"], capture_output=True, text=True)
    return dict(
        date=time.strftime("%Y-%m-%d %H:%M:%S %Z"), start=time.strftime("%Y-%m-%d %H:%M:%S"), **provenance(),
        machine=f"{hw('hw.model')} ({hw('machdep.cpu.brand_string')}, {int(hw('hw.memsize')) >> 30} GB, "
                f"{hw('hw.ncpu')} cores), macOS {platform.mac_ver()[0]}",
        power=subprocess.run(["pmset", "-g", "batt"], capture_output=True, text=True).stdout.splitlines()[0],
        python=sys.version.split()[0],
        llama_server=(llama.stdout + llama.stderr).splitlines()[0] if llama.returncode == 0 else "unknown",
        clips_s={k: round(len(v) / 32000, 2) for k, v in clips.items()},
        # Only the full run's own settings: no local paths, and the short rounds record theirs in meta.throughput.
        args={k: v for k, v in vars(args).items()
              if k not in ("out", "rust_bin", "report", "throughput_only", "rounds", "round_s")})


# ---------------------------------------------------------------- report

def stats(xs):
    xs = sorted(xs)
    if not xs:
        return None
    p95 = xs[min(len(xs) - 1, max(0, round(0.95 * len(xs)) - 1))]
    return dict(n=len(xs), median=statistics.median(xs), p95=p95, mean=statistics.fmean(xs), min=xs[0], max=xs[-1])


def report(out):
    R = json.loads((out / "results.json").read_text())
    S, M = R["scenarios"], R["meta"]
    lines = [f"Commit {M['commit']}{' (dirty)' if M['dirty'] else ''}, {M['machine']}, {M['power']}.",
             f"Python {M['python']}, {M['llama_server']}, Rust binary sha256 {M['rust_bin_sha256']}…",
             f"Clips (s): {M['clips_s']}",
             f"Run {M.get('start')} to {M.get('end')}; sleep during run: {M.get('sleep_events') or 'none'}; "
             f"throughput rounds {M.get('throughput', {}).get('start')} to {M.get('throughput', {}).get('end')}, "
             f"sleep: {M.get('throughput', {}).get('sleep_events') or 'none'}.", ""]
    if "throughput" in M and any(M["throughput"][k] != M[k] for k in ("commit", "dirty", "rust_bin_sha256")):
        lines.insert(-1, f"WARNING: the throughput rounds measured other code: commit {M['throughput']['commit']}"
                         f"{' (dirty)' if M['throughput']['dirty'] else ''}, "
                         f"Rust binary sha256 {M['throughput']['rust_bin_sha256']}…")

    def row(name, p, r, unit="ms", lower_better=True):
        if p is None or r is None:
            return
        ratio = (p["median"] / r["median"]) if r["median"] else float("inf")
        faster = "Rust" if (r["median"] < p["median"]) == lower_better else "Python"
        lines.append(f"| {name} | {p['median']:.1f} / {p['p95']:.1f} | {r['median']:.1f} / {r['p95']:.1f} | "
                     f"{ratio:.2f}× | {faster} | {p['n'] if p['n'] == r['n'] else f'{p["n"]} / {r["n"]}'} |")

    lines += ["| Scenario (median / p95, ms) | Python | Rust | Python ÷ Rust | Better | n (Python / Rust if they differ) |",
              "|---|---|---|---|---|---|"]
    st = S["startup"]
    row("Startup to first 200", stats(st["python"]["ms"]), stats(st["rust"]["ms"]))
    for key in [k for k in S if k.startswith("dictate/")]:
        row(key, stats(S[key]["python"]["ms"]), stats(S[key]["rust"]["ms"]))
    for key in [k for k in S if k.startswith("push_to_talk/")]:
        row(key + " connect→ready", stats(S[key]["python"]["ready_ms"]), stats(S[key]["rust"]["ready_ms"]))
        row(key + " stop→final", stats(S[key]["python"]["final_ms"]), stats(S[key]["rust"]["final_ms"]))
    for key in [k for k in S if k.startswith("hands_free/")]:
        flat = lambda h, f: [x for r in S[key][h] for x in r[f]]  # noqa: E731
        row(key + " speech_end lag", stats(flat("python", "end_lag_ms")), stats(flat("rust", "end_lag_ms")))
        row(key + " speech_end→final", stats(flat("python", "final_after_end_ms")),
            stats(flat("rust", "final_after_end_ms")))
    j = S["job/real/66.8s"]
    row("job/real/66.8s POST→done", stats(j["python"]["ms"]), stats(j["rust"]["ms"]))
    t = S["throughput/stub/short/4_clients"]
    row("throughput/stub 4 clients latency", stats(t["python"]["latency_ms"]), stats(t["rust"]["latency_ms"]))

    lines += ["", "| Resource | Python | Rust | Python ÷ Rust |", "|---|---|---|---|"]
    idle_p, idle_r = stats(st["python"]["idle_rss_kib"]), stats(st["rust"]["idle_rss_kib"])
    lines.append(f"| Idle RSS after start (MiB, median) | {idle_p['median']/1024:.1f} | {idle_r['median']/1024:.1f} | "
                 f"{idle_p['median']/idle_r['median']:.1f}× |")
    for backend in ("real", "stub"):
        p, r = S["resources"][f"python/{backend}"], S["resources"][f"rust/{backend}"]
        lines.append(f"| Peak RSS, {backend}-model host (MiB) | {p['peak_rss_kib']/1024:.1f} | "
                     f"{r['peak_rss_kib']/1024:.1f} | {p['peak_rss_kib']/r['peak_rss_kib']:.1f}× |")
        lines.append(f"| CPU time over the run, {backend}-model host (s) | {p['cpu_s']:.2f} | {r['cpu_s']:.2f} | "
                     f"{p['cpu_s']/max(r['cpu_s'], 1e-9):.1f}× |")
    for key in [k for k in S if k.startswith("hands_free/")]:
        cpu = {h: sum(r["cpu_s"] for r in S[key][h]) / sum(r["audio_s"] for r in S[key][h]) for h in HOSTS}
        lines.append(f"| CPU per audio second, {key} (ms) | {cpu['python']*1000:.1f} | {cpu['rust']*1000:.1f} | "
                     f"{cpu['python']/max(cpu['rust'], 1e-9):.1f}× |")
    lines.append(f"| Throughput, 4 clients, stub (req/s, higher is better) | {t['python']['per_s']:.1f} | {t['rust']['per_s']:.1f} | "
                 f"Rust {t['rust']['per_s']/t['python']['per_s']:.2f}× higher |")
    if "per_s_rounds" in t["python"]:
        lines.append(f"| Throughput per round (req/s) | {', '.join(f'{x:.0f}' for x in t['python']['per_s_rounds'])} | "
                     f"{', '.join(f'{x:.0f}' for x in t['rust']['per_s_rounds'])} | |")
    lines.append(f"| Throughput CPU per request (ms) | {1000*t['python']['cpu_s']/max(t['python']['ok'],1):.2f} | "
                 f"{1000*t['rust']['cpu_s']/max(t['rust']['ok'],1):.2f} | |")
    lines.append(f"| Throughput 429s / errors | {t['python']['rejected']} / {t['python']['errors']} | "
                 f"{t['rust']['rejected']} / {t['rust']['errors']} | |")

    x = S.get("throughput_soak")
    if x:
        lines.append(f"| Single {M['args']['tput_s']:.0f} s soak round: ok / errors | {x['python']['ok']} / {x['python']['errors']} | "
                     f"{x['rust']['ok']} / {x['rust']['errors']} | |")
    # Every kept sample of both hosts must give one and the same text.
    lines += ["", "Same output check, over every sample of both hosts:"]
    for key in [k for k in S if k.split("/")[0] in ("dictate", "push_to_talk", "hands_free", "job")]:
        texts = {h: [" | ".join(x["texts"]) for x in S[key][h]] if key.startswith("hands_free/") else S[key][h]["texts"]
                 for h in HOSTS}
        distinct = sorted(set(texts["python"] + texts["rust"]))
        counts = f"{len(texts['python'])} + {len(texts['rust'])} samples"
        lines.append(f"- {key}: identical ({counts})" if len(distinct) == 1 else
                     f"- {key}: DIFFERENT ({counts}): " + "; ".join(
                         f"{t!r} Python ×{texts['python'].count(t)}, Rust ×{texts['rust'].count(t)}" for t in distinct))
    for key in [k for k in S if k.startswith("hands_free/") and k.endswith("partials=on")]:
        lines.append(f"- {key}: partials per run Python {[x['partials'] for x in S[key]['python']]}, "
                     f"Rust {[x['partials'] for x in S[key]['rust']]}")
    text = "\n".join(lines) + "\n"
    (out / "tables.md").write_text(text)
    print(text)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--real-port", type=int, default=18100)
    ap.add_argument("--stub-port", type=int, default=18101)
    ap.add_argument("--n", type=int, default=20, help="iterations per host, real-model scenarios")
    ap.add_argument("--n-stub", type=int, default=100, help="iterations per host, stub scenarios")
    ap.add_argument("--n-live", type=int, default=5, help="real-time hands-free runs per host")
    ap.add_argument("--n-jobs", type=int, default=3)
    ap.add_argument("--startups", type=int, default=5)
    ap.add_argument("--tput-s", type=float, default=15)
    ap.add_argument("--rust-bin", default=str(RUST_BIN), help="release build of host/macos-rust")
    ap.add_argument("--report", action="store_true")
    ap.add_argument("--throughput-only", action="store_true", help="rerun throughput in short rounds into results.json")
    ap.add_argument("--rounds", type=int, default=3)
    ap.add_argument("--round-s", type=float, default=5)
    a = ap.parse_args()
    RUST_BIN = pathlib.Path(a.rust_bin).resolve()
    if not a.report and not RUST_BIN.is_file():
        sys.exit(f"No Rust host at {RUST_BIN}: build host/macos-rust (experiment/rust-host) and pass --rust-bin.")
    if a.report:
        report(pathlib.Path(a.out).resolve())
    elif a.throughput_only:
        asyncio.run(run_throughput(a))
        report(pathlib.Path(a.out).resolve())
    else:
        asyncio.run(run(a))
        report(pathlib.Path(a.out).resolve())
