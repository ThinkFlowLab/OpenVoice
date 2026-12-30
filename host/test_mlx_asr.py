"""The MLX speech worker's turns and answer, without MLX."""
import asyncio
import io
import threading
import time
import wave
from types import SimpleNamespace

import httpx
import pytest
import uvicorn
from fastapi.testclient import TestClient

from host.workers.mlx_asr import Turns, create_app


def wav(seconds=0.1):
    out = io.BytesIO()
    with wave.open(out, "wb") as w:
        w.setnchannels(1), w.setsampwidth(2), w.setframerate(16000)
        w.writeframes(b"\0\0" * int(16000 * seconds))
    return out.getvalue()


class Model:
    """Qwen3-ASR's generate(); each call writes its prompt down, and the one whose prompt is `hold` waits for `go`."""

    def __init__(self, hold=None):
        self.heard, self.hold, self.busy, self.go = [], hold, threading.Event(), threading.Event()

    def generate(self, audio, language=None, system_prompt=None):
        self.heard.append(system_prompt)
        if system_prompt == self.hold:
            self.busy.set()
            assert self.go.wait(10)
        return SimpleNamespace(text=f" {system_prompt} ", generation_tokens=3)


def until(done, seconds=5):
    """Waits for done(), failing the test instead of hanging when it never comes."""
    deadline = time.monotonic() + seconds
    while not done():
        assert time.monotonic() < deadline, "timed out"
        time.sleep(0.001)


def ask(client, prompt, kind=None):
    headers = {"X-OpenVoice-Work": kind} if kind else {}
    return client.post("/v1/audio/transcriptions", headers=headers, files={"file": ("a.wav", wav(), "audio/wav")},
                       data={"prompt": prompt, "language": "en"})


def test_the_answer_has_its_text_timings_and_token_count():
    with TestClient(create_app(Model(), "fixture/asr", "verbatim")) as c:
        for kind in (None, "partial", "warm", "something new"):
            body = ask(c, "hi", kind).json()
            timings = body.pop("timings_ms")
            assert body == {"text": "hi", "language": "en", "asr_tokens": 3}
            assert set(timings) == {"asr_queue", "asr_infer"} and all(type(v) is int and v >= 0 for v in timings.values())


def test_a_final_goes_before_waiting_partials_and_warm_ups():
    """A final queued behind partials and a warm-up is next once the model is free; the rest keep their order."""
    model = Model(hold="first")
    app = create_app(model, "fixture/asr", "verbatim")
    with TestClient(app) as c:
        calls = [threading.Thread(target=ask, args=(c, "first", "partial"))]
        calls[0].start()
        assert model.busy.wait(5)
        for prompt, kind in [("warm", "warm"), ("partial 1", "partial"), ("partial 2", "partial"), ("final", None)]:
            calls.append(threading.Thread(target=ask, args=(c, prompt, kind)))
            calls[-1].start()
            until(lambda: len(app.state.turns.waiting) == len(calls) - 1)  # in the queue, in this order
        model.go.set()
        for call in calls:
            call.join(10)
    assert model.heard == ["first", "final", "partial 1", "partial 2", "warm"]


def test_a_request_whose_caller_left_is_dropped_and_the_model_passed_on():
    async def go():
        turns, left = Turns(), asyncio.Event()

        async def gone():
            return left.is_set()

        async def never():
            return False
        assert await turns.take("final", never)
        partial = asyncio.ensure_future(turns.take("partial", gone))
        final = asyncio.ensure_future(turns.take("final", never))
        await asyncio.sleep(0.01)
        left.set()
        assert await asyncio.wait_for(partial, 2) is False and len(turns.waiting) == 1
        turns.give()
        assert await asyncio.wait_for(final, 2) is True and not turns.waiting
        turns.give()
        assert not turns.busy

        async def gone_as_its_turn_comes():  # the model reaches it while it checks: it must not keep it
            turns.give()
            return True
        assert await turns.take("final", never)
        assert await asyncio.wait_for(turns.take("partial", gone_as_its_turn_comes), 2) is False
        assert not turns.busy and not turns.waiting
    asyncio.run(go())


def test_a_caller_that_hangs_up_while_queued_is_never_transcribed():
    """Over a real connection: a partial the host dropped while it waited must not cost the model a transcription."""
    model = Model(hold="first")
    app = create_app(model, "fixture/asr", "verbatim")
    server = uvicorn.Server(uvicorn.Config(app, port=0, log_level="error"))
    threading.Thread(target=server.run, daemon=True).start()
    while not server.started:
        time.sleep(0.01)
    url = f"http://127.0.0.1:{server.servers[0].sockets[0].getsockname()[1]}/v1/audio/transcriptions"

    def post(prompt, kind, timeout=10):
        return httpx.post(url, headers={"X-OpenVoice-Work": kind}, files={"file": ("a.wav", wav(), "audio/wav")},
                          data={"prompt": prompt}, timeout=timeout)
    first = threading.Thread(target=post, args=("first", "final"))
    first.start()
    assert model.busy.wait(5)
    with pytest.raises(httpx.ReadTimeout):
        post("stale", "partial", timeout=0.3)
    until(lambda: not app.state.turns.waiting)
    model.go.set()
    first.join(10)
    assert post("next", "final").json()["text"] == "next"
    server.should_exit = True
    assert model.heard == ["first", "next"]


def test_a_caller_that_left_before_a_free_model_took_it_is_not_transcribed():
    """The model is free, so the request has it at once; its caller is already gone, so it hands the model back."""
    model = Model()
    app = create_app(model, "fixture/asr", "verbatim")
    sent = httpx.Request("POST", "http://worker/v1/audio/transcriptions", files={"file": ("a.wav", wav(), "audio/wav")},
                         data={"prompt": "stale"})
    body, out = sent.read(), []
    messages = iter([{"type": "http.request", "body": body, "more_body": False}])

    async def receive():
        return next(messages, {"type": "http.disconnect"})

    async def send(message):
        out.append(message)
    scope = {"type": "http", "asgi": {"version": "3.0"}, "http_version": "1.1", "method": "POST", "scheme": "http",
             "path": "/v1/audio/transcriptions", "raw_path": b"/v1/audio/transcriptions", "query_string": b"",
             "root_path": "", "headers": [(k.lower().encode(), v.encode()) for k, v in sent.headers.items()],
             "client": ("127.0.0.1", 1), "server": ("worker", 80)}
    asyncio.run(app(scope, receive, send))
    assert out[0]["status"] == 503
    assert model.heard == [] and not app.state.turns.busy


def test_audio_that_is_not_16_khz_mono_wav_is_refused():
    out = io.BytesIO()
    with wave.open(out, "wb") as w:
        w.setnchannels(2), w.setsampwidth(2), w.setframerate(16000)
        w.writeframes(b"\0\0\0\0" * 160)
    model = Model()
    with TestClient(create_app(model, "fixture/asr", "verbatim")) as c:
        for data in (out.getvalue(), b"not a wav"):
            r = c.post("/v1/audio/transcriptions", files={"file": ("a.wav", data, "audio/wav")})
            assert r.status_code == 400
    assert model.heard == []
