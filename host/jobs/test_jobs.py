import asyncio
import json
import stat
import threading
import time

import httpx
import numpy as np
import pytest
from fastapi.testclient import TestClient

from . import Jobs, cuts, joined
from ..sessions import app as app_module
from ..sessions.app import create_app, wav


def speech(seconds, quiet_at=()):
    """Loud noise, with 200 ms of silence at each of `quiet_at` (seconds)."""
    x = np.random.default_rng(0).integers(-8000, 8000, seconds * 16000, dtype=np.int16)
    for at in quiet_at:
        x[int(at * 16000) - 1600:int(at * 16000) + 1600] = 0
    return x.tobytes()


@pytest.fixture
def two_piece_recording():
    pcm = speech(40)
    return pcm[:29900 * 32] + bytes(3200) + pcm[30000 * 32:]  # one quiet frame, centered at 29.95 s


def test_a_recording_is_cut_in_its_quiet_moments():
    assert cuts(speech(34)) == []  # short enough for one piece
    found = [c / 16000 for c in cuts(speech(95, quiet_at=(28, 61)))]
    assert len(found) == 2 and abs(found[0] - 28) < 0.1 and abs(found[1] - 61) < 0.1


def test_pieces_are_joined_with_spaces_except_next_to_chinese():
    assert joined(["Hello there.", "", " See you. "]) == "Hello there. See you."
    assert joined(["你好。", "明天见。"]) == "你好。明天见。"
    assert joined(["OpenVoice", "很好用。"]) == "OpenVoice很好用。"


@pytest.fixture
def host(tmp_path, monkeypatch):
    for k in ("TOKEN", "HOST", "ASR_URL", "ASR_KEY", "NOTES", "MCP", "LABS"):
        monkeypatch.delenv("OPENVOICE_" + k, raising=False)
    monkeypatch.setenv("OPENVOICE_DATA_DIR", str(tmp_path))
    monkeypatch.setenv("OPENVOICE_JOBS", "1")
    monkeypatch.setenv("OPENVOICE_WARM_UP", "0")
    monkeypatch.setenv("OPENVOICE_ASR_FAST_URL", "none")
    return tmp_path


def recognizer(heard):
    """A speech model that hears "piece 1", "piece 2", ... in turn; `heard` counts its requests."""
    def serve(req):
        if req.url.path != "/v1/audio/transcriptions":
            return httpx.Response(200, json={"data": []})
        heard.append(req)
        return httpx.Response(200, json={"text": f"language English<asr_text>piece {len(heard)}."})
    return httpx.MockTransport(serve)


def wait_for(client, jid, *statuses):
    for _ in range(200):
        job = client.get(f"/v1/jobs/{jid}").json()
        if job["status"] in statuses:
            return job
        time.sleep(0.02)
    raise AssertionError(job)


def submit(client, pcm, **opts):
    return client.post("/v1/jobs", files={"audio": ("long.wav", wav(pcm))},
                       data={"options": json.dumps(dict(mode="transcribe") | opts)})


def test_a_long_recording_is_worked_through_piece_by_piece(host):
    heard = []
    with TestClient(create_app(recognizer(heard)), base_url="http://127.0.0.1") as c:
        assert c.get("/v1/capabilities").json()["jobs"] == dict(enabled=True, modes=["transcribe", "polish", "translate"],
                                                                max_seconds=14400)
        r = submit(c, speech(70, quiet_at=(29, 58)))
        assert r.status_code == 202 and r.json()["status"] in ("queued", "running")
        job = wait_for(c, r.json()["id"], "done")
        assert job["text"] == "piece 1. piece 2. piece 3." and job["progress"] == dict(done_ms=70000, total_ms=70000)
        assert [j["id"] for j in c.get("/v1/jobs").json()["jobs"]] == [job["id"]]
    folder = host / "jobs" / job["id"]
    assert not (folder / "audio.pcm").exists()  # the recording goes once the job ends; the text stays
    assert stat.S_IMODE(folder.stat().st_mode) == 0o700 and stat.S_IMODE((folder / "job.json").stat().st_mode) == 0o600


def test_a_restart_resumes_from_the_first_piece_not_done(host):
    jobs = Jobs(host / "jobs")
    job = jobs.create(speech(70, quiet_at=(29, 58)), dict(mode="transcribe"))
    job.update(status="running", pieces=[dict(raw="before the restart.", text="before the restart.")])
    jobs.save(job)  # as a host that stopped after the first piece left it
    heard = []
    with TestClient(create_app(recognizer(heard)), base_url="http://127.0.0.1") as c:
        done = wait_for(c, job["id"], "done")
    assert len(heard) == 2 and done["text"] == "before the restart. piece 1. piece 2."


def test_cancel_stops_the_model_request_and_keeps_the_text_so_far(host):
    started, stopped = [], []

    async def serve(req):
        if req.url.path != "/v1/audio/transcriptions":
            return httpx.Response(200, json={"data": []})
        started.append(req)
        try:
            await asyncio.sleep(60)  # a model that takes its time
        except asyncio.CancelledError:
            stopped.append(req)
            raise
    with TestClient(create_app(httpx.MockTransport(serve)), base_url="http://127.0.0.1") as c:
        jid = submit(c, speech(40)).json()["id"]
        wait_for(c, jid, "running")
        for _ in range(100):
            if started:
                break
            time.sleep(0.02)
        t = time.monotonic()
        job = c.post(f"/v1/jobs/{jid}/cancel").json()
        assert job["status"] == "cancelled" and time.monotonic() - t < 2 and stopped
        deleted = c.delete(f"/v1/jobs/{jid}")
        assert deleted.status_code == 204 and deleted.content == b""
        assert c.get(f"/v1/jobs/{jid}").status_code == 404
    assert not (host / "jobs" / jid).exists()


def test_jobs_are_off_unless_turned_on_and_turning_them_off_deletes_them(host, monkeypatch):
    Jobs(host / "jobs").create(speech(5), dict(mode="transcribe"))
    monkeypatch.delenv("OPENVOICE_JOBS")
    with TestClient(create_app(recognizer([])), base_url="http://127.0.0.1") as c:
        assert submit(c, speech(5)).json()["error"]["code"] == "jobs_off"
        assert c.get("/v1/capabilities").json()["jobs"]["enabled"] is False
    assert not (host / "jobs").exists()


def test_a_job_only_transcribes_cleans_up_or_translates(host):
    with TestClient(create_app(recognizer([])), base_url="http://127.0.0.1") as c:
        assert submit(c, speech(5), mode="respond").json()["error"]["code"] == "unsupported_option"
        assert submit(c, b"").json()["error"]["code"] in ("bad_audio", "bad_request")
        assert c.get("/v1/jobs/../../etc").status_code == 404


def test_a_failed_job_keeps_its_recording_and_can_be_retried(host):
    key_ok = []

    def serve(req):  # a cloud model refusing the key until the user fixes it
        if req.url.path != "/v1/audio/transcriptions":
            return httpx.Response(200, json={"data": []})
        if not key_ok:
            return httpx.Response(401, json={"error": {"message": "bad key"}})
        return httpx.Response(200, json={"text": "language English<asr_text>fixed."})
    with TestClient(create_app(httpx.MockTransport(serve)), base_url="http://127.0.0.1") as c:
        jid = submit(c, speech(10)).json()["id"]
        assert wait_for(c, jid, "failed", "done")["status"] == "failed"
        assert (host / "jobs" / jid / "audio.pcm").exists()  # never lose what the user said
        key_ok.append(1)
        assert c.post(f"/v1/jobs/{jid}/retry").status_code == 202
        assert wait_for(c, jid, "done")["text"] == "fixed."
        assert not (host / "jobs" / jid / "audio.pcm").exists()
        assert c.post(f"/v1/jobs/{jid}/retry").json()["error"]["code"] == "not_failed"


@pytest.mark.parametrize("failures", [1, 2, 3])
def test_job_retries_only_the_unfinished_piece(host, monkeypatch, two_piece_recording, failures):
    monkeypatch.setattr(app_module, "WARM_TRIES", 3)
    monkeypatch.setattr(app_module, "WARM_RETRY", 0)
    pcm = two_piece_recording
    first, second = wav(pcm[:29950 * 32]), wav(pcm[29950 * 32:])
    calls = []

    def serve(req):
        assert req.url.path == "/v1/audio/transcriptions"
        body = req.read()
        if not calls:
            assert first in body
            calls.append(1)
            return httpx.Response(200, json={"text": "First piece."})
        assert second in body
        calls.append(2)
        if len(calls) <= failures + 1:
            return httpx.Response(503)
        return httpx.Response(200, json={"text": "Second piece."})

    with TestClient(create_app(httpx.MockTransport(serve)), base_url="http://127.0.0.1") as c:
        jid = submit(c, pcm).json()["id"]
        job = wait_for(c, jid, "failed", "done")
        recording = host / "jobs" / jid / "audio.pcm"
        if failures == 3:
            assert job["status"] == "failed" and job["text"] == job["raw"] == "First piece."
            assert job["progress"] == {"done_ms": 29950, "total_ms": 40000}
            assert recording.read_bytes() == pcm and calls == [1, 2, 2, 2]
            assert c.post(f"/v1/jobs/{jid}/retry").status_code == 202
            job = wait_for(c, jid, "done")
        assert job["status"] == "done" and job["error"] is None
        assert job["text"] == job["raw"] == "First piece. Second piece."
        assert job["progress"] == {"done_ms": 40000, "total_ms": 40000}
        assert not recording.exists()
    assert calls == [1] + [2] * (failures + 1)


@pytest.mark.parametrize("action", ["cancel", "delete"])
def test_queued_job_is_skipped(host, action):
    started, release = threading.Event(), threading.Event()
    audio = {n: bytes((n, 0)) * 16000 for n in (1, 2, 3)}
    calls = []

    async def serve(req):
        assert req.url.path == "/v1/audio/transcriptions"
        body = req.read()
        n = next(n for n, pcm in audio.items() if wav(pcm) in body)
        calls.append(n)
        if n == 1:
            started.set()
            assert await asyncio.to_thread(release.wait, 5)
        return httpx.Response(200, json={"text": f"Recording {n}."})

    with TestClient(create_app(httpx.MockTransport(serve)), base_url="http://127.0.0.1") as c:
        first = submit(c, audio[1]).json()["id"]
        try:
            assert started.wait(5)
            queued = submit(c, audio[2]).json()
            third = submit(c, audio[3]).json()
            assert queued["status"] == third["status"] == "queued"
            jid = queued["id"]
            if action == "cancel":
                response = c.post(f"/v1/jobs/{jid}/cancel")
                assert response.status_code == 200 and response.json()["status"] == "cancelled"
            else:
                response = c.delete(f"/v1/jobs/{jid}")
                assert response.status_code == 204 and response.content == b""
                assert c.get(f"/v1/jobs/{jid}").status_code == 404
        finally:
            release.set()
        assert wait_for(c, first, "done")["text"] == "Recording 1."
        assert wait_for(c, third["id"], "done")["text"] == "Recording 3."
        if action == "cancel":
            assert c.get(f"/v1/jobs/{jid}").json()["status"] == "cancelled"
        else:
            assert c.get(f"/v1/jobs/{jid}").status_code == 404
    assert calls == [1, 3] and not (host / "jobs" / jid / "audio.pcm").exists()


@pytest.mark.parametrize("method, suffix", [("GET", ""), ("POST", "/cancel"), ("POST", "/retry"), ("DELETE", "")])
@pytest.mark.parametrize("enabled", [True, False])
def test_job_route_rejects_missing_or_disabled_jobs(host, monkeypatch, method, suffix, enabled):
    monkeypatch.setenv("OPENVOICE_JOBS", "1" if enabled else "0")
    heard = []
    with TestClient(create_app(recognizer(heard)), base_url="http://127.0.0.1") as c:
        response = c.request(method, f"/v1/jobs/{'a' * 32}{suffix}")
    assert response.status_code == (404 if enabled else 409)
    assert response.json()["error"]["code"] == ("not_found" if enabled else "jobs_off")
    assert not heard


def test_jobs_list_is_disabled_with_jobs_off(host, monkeypatch):
    monkeypatch.setenv("OPENVOICE_JOBS", "0")
    with TestClient(create_app(recognizer([])), base_url="http://127.0.0.1") as c:
        response = c.get("/v1/jobs")
    assert response.status_code == 409 and response.json()["error"]["code"] == "jobs_off"


def test_unexpected_job_failure_preserves_audio_and_worker_continues(host):
    calls = []

    def serve(req):
        assert req.url.path == "/v1/audio/transcriptions"
        calls.append(req.url.path)
        if len(calls) == 1:
            raise RuntimeError("private diagnostic")
        return httpx.Response(200, json={"text": "Second recording."})

    pcm = speech(1)
    with TestClient(create_app(httpx.MockTransport(serve)), base_url="http://127.0.0.1") as c:
        jid = submit(c, pcm).json()["id"]
        failed = wait_for(c, jid, "failed")
        assert failed["error"] == "Host error." and failed["text"] == "" and failed["raw"] == ""
        assert failed["progress"] == {"done_ms": 0, "total_ms": 1000}
        assert (host / "jobs" / jid / "audio.pcm").read_bytes() == pcm
        second = submit(c, pcm).json()["id"]
        assert wait_for(c, second, "done")["text"] == "Second recording."
    assert len(calls) == 2


def test_host_shutdown_resumes_the_running_job(host, two_piece_recording):
    started, cancelled = threading.Event(), threading.Event()
    pcm = two_piece_recording
    first, second = wav(pcm[:29950 * 32]), wav(pcm[29950 * 32:])
    calls = []

    async def serve(req):
        assert req.url.path == "/v1/audio/transcriptions"
        if not calls:
            assert first in req.read()
            calls.append(1)
            return httpx.Response(200, json={"text": "First piece."})
        assert second in req.read()
        calls.append(2)
        started.set()
        try:
            await asyncio.wait_for(asyncio.Event().wait(), timeout=5)
        except asyncio.CancelledError:
            cancelled.set()
            raise

    with TestClient(create_app(httpx.MockTransport(serve)), base_url="http://127.0.0.1") as c:
        jid = submit(c, pcm).json()["id"]
        assert started.wait(5)
        job = c.get(f"/v1/jobs/{jid}").json()
        assert job["status"] == "running" and job["text"] == "First piece."
    assert cancelled.is_set() and calls == [1, 2]
    assert Jobs(host / "jobs").load(jid)["status"] == "running"
    assert (host / "jobs" / jid / "audio.pcm").read_bytes() == pcm

    def resumed(req):
        assert req.url.path == "/v1/audio/transcriptions" and second in req.read()
        calls.append(2)
        return httpx.Response(200, json={"text": "Second piece."})

    with TestClient(create_app(httpx.MockTransport(resumed)), base_url="http://127.0.0.1") as c:
        done = wait_for(c, jid, "done")
        assert done["text"] == done["raw"] == "First piece. Second piece."
        assert done["progress"] == {"done_ms": 40000, "total_ms": 40000}
    assert calls == [1, 2, 2] and not (host / "jobs" / jid / "audio.pcm").exists()


@pytest.mark.parametrize("status", ["done", "failed", "cancelled"])
def test_cancel_preserves_a_terminal_job(host, status):
    jobs = Jobs(host / "jobs")
    pcm = speech(1)
    job = jobs.create(pcm, {"mode": "transcribe"})
    if status == "done":
        job["pieces"] = [{"raw": "Already finished.", "text": "Already finished."}]
    jobs.end(job, status, "Recognizer failed." if status == "failed" else None)
    jid = job["id"]
    heard = []
    with TestClient(create_app(recognizer(heard)), base_url="http://127.0.0.1") as c:
        original = c.get(f"/v1/jobs/{jid}").json()
        response = c.post(f"/v1/jobs/{jid}/cancel")
        assert response.status_code == 200 and response.json() == original
        assert response.json()["status"] == status
    recording = host / "jobs" / jid / "audio.pcm"
    if status == "failed":
        assert recording.read_bytes() == pcm
    else:
        assert not recording.exists()
    assert not heard


def test_cancel_keeps_a_job_that_finishes_while_being_stopped(host):
    started, finished = threading.Event(), threading.Event()

    async def serve(req):
        assert req.url.path == "/v1/audio/transcriptions"
        started.set()
        try:
            await asyncio.wait_for(asyncio.Event().wait(), timeout=5)
        except asyncio.CancelledError:
            finished.set()
            return httpx.Response(200, json={"text": "Already complete."})

    with TestClient(create_app(httpx.MockTransport(serve)), base_url="http://127.0.0.1") as c:
        jid = submit(c, speech(1)).json()["id"]
        assert started.wait(5)
        response = c.post(f"/v1/jobs/{jid}/cancel")
        assert finished.is_set() and response.status_code == 200
        job = response.json()
        assert job["status"] == "done" and job["text"] == job["raw"] == "Already complete."
        assert job["progress"] == {"done_ms": 1000, "total_ms": 1000}
        assert c.get(f"/v1/jobs/{jid}").json() == job
    assert not (host / "jobs" / jid / "audio.pcm").exists()
