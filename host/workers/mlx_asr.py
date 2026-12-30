"""Speech worker on mlx-audio (Apple silicon): Qwen3-ASR, Cohere Transcribe 2 and Transcribe 2 Nano.

Serves what the host's speech route calls: GET /v1/models and POST /v1/audio/transcriptions
(form fields `file`, `model`, optional `language`, `prompt` and `transcript_mode`), answering {"text", "language"}.
Needs mlx-audio 0.6.10 or later, fastapi, uvicorn and python-multipart. The macOS app's bundled runtime has them.
The app runs Qwen3-ASR here by default (Model tab → Run speech models with: MLX), on port 8100, and the fast model
on port 8103 from the same files with `--bits 4`; a Cohere model always runs here
(docs/subsystems/asr-pipeline.md, "Choosing a speech model"). By hand:

    python host/workers/mlx_asr.py <Qwen3-ASR-1.7B folder> --name Qwen/Qwen3-ASR-1.7B --port 8100
    python host/workers/mlx_asr.py <Qwen3-ASR-1.7B folder> --name Qwen3-ASR-1.7B-4bit --bits 4 --port 8103
    python host/workers/mlx_asr.py <model folder> --name cohere-transcribe-2.0-nano --port 8100

with the model from `hf download mlx-community/cohere-transcribe-2.0-nano-8bit` (565 MB) or
`hf download nativ-community/cohere-transcribe-2.0-8bit` (2.6 GB). Then start the host with
OPENVOICE_ASR_MODEL=cohere-transcribe-2.0-nano and OPENVOICE_ASR_FAST_URL=none.
`--mode clean` (Cohere) leaves out fillers ("uh", "um") and repeated words; the default, verbatim, keeps them.
Qwen3-ASR takes the host's `prompt` (dictionary terms) as its context, as it does on vLLM.

One transcription runs at a time. A host can say what a request is for in `X-OpenVoice-Work`: `final` (the default),
`partial` or `warm`. When the model is free, a waiting final goes first, then a partial, then a warm-up, so a final
never waits behind queued partials. A request whose caller has hung up before its turn is not run. The answer's
`timings_ms` gives `asr_queue` (waiting for the model) and `asr_infer` (recognition), and `asr_tokens` counts the
tokens written when the model reports them.
"""
import argparse
import asyncio
import heapq
import inspect
import io
import itertools
import time
import wave

import numpy as np
import uvicorn
from fastapi import FastAPI, File, Form, HTTPException, Request, UploadFile
from starlette.concurrency import run_in_threadpool

KINDS = ("final", "partial", "warm")  # what a request is for, most urgent first
POLL = 0.05  # how often a waiting request checks that its caller is still there

LANGUAGES = {"ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"}


def language_code(hint):
    """A BCP-47 hint ("en-US", "zh") as the model's code, or "auto" for none or one it does not know."""
    code = (hint or "").split("-")[0].lower()
    return code if code in LANGUAGES else "auto"


def decode(data):
    """16 kHz mono 16-bit WAV as float32 samples; ValueError for anything else. Run in a thread, as a long recording
    would otherwise hold the event loop, and with it the queue's turns and hang-up checks."""
    try:
        with wave.open(io.BytesIO(data)) as w:
            if (w.getframerate(), w.getnchannels(), w.getsampwidth()) != (16000, 1, 2):
                raise ValueError
            pcm = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16)
    except (wave.Error, EOFError) as e:
        raise ValueError from e
    return pcm.astype(np.float32) / 32768


class Turns:
    """One transcription at a time, as MLX shares one GPU stream. When the model is free, the most urgent waiting
    request has it next: a final before a partial before a warm-up, each kind in the order it came."""

    def __init__(self):
        self.busy, self.waiting, self.order = False, [], itertools.count()

    async def take(self, kind, gone):
        """Waits for the model and holds it. False, without it, once `gone()` says the caller hung up."""
        if not self.busy and not self.waiting:
            self.busy = True
            return True
        ticket = [KINDS.index(kind), next(self.order), asyncio.get_running_loop().create_future()]
        heapq.heappush(self.waiting, ticket)
        held = False
        try:
            while not (await asyncio.wait([ticket[2]], timeout=POLL))[0]:
                if await gone():
                    return False
            held = True
            return True
        finally:
            if not held:
                if ticket[2].done():
                    self.give()  # it came our way just as we left: pass it on
                else:
                    self.waiting.remove(ticket)
                    heapq.heapify(self.waiting)

    def give(self):
        """Frees the model, for the most urgent waiting request if there is one."""
        if self.waiting:
            heapq.heappop(self.waiting)[2].set_result(None)
        else:
            self.busy = False


def create_app(model, name, mode):
    app, turns = FastAPI(), Turns()
    app.state.turns = turns
    takes = inspect.signature(model.generate).parameters
    cohere = "transcript_mode" in takes  # Cohere: verbatim or clean; Qwen3-ASR: a context prompt

    @app.get("/v1/models")
    def models():
        return {"object": "list", "data": [{"id": name, "object": "model"}]}

    @app.post("/v1/audio/transcriptions")
    async def transcribe(request: Request, file: UploadFile = File(...), model_name: str = Form("", alias="model"),
                         language: str = Form(""), prompt: str = Form(""), transcript_mode: str = Form("")):
        if model_name and model_name != name:
            raise HTTPException(404, f"This worker serves {name}.")
        transcript_mode = transcript_mode or mode
        if transcript_mode not in ("verbatim", "clean"):
            raise HTTPException(400, "transcript_mode must be verbatim or clean.")
        try:  # the host always sends 16 kHz mono 16-bit WAV
            audio = await run_in_threadpool(decode, await file.read())
        except ValueError:
            raise HTTPException(400, "Send 16 kHz mono 16-bit WAV.") from None
        if cohere:
            code = language_code(language)
            out = await run(request, lambda: model.generate(audio, language=code, transcript_mode=transcript_mode))
            # The model detects the language without naming it, so only a language the client chose is reported.
            return out | {"text": out["text"].strip()} | ({"language": code} if code != "auto" else {})
        code = (language or "").split("-")[0].lower()
        out = await run(request, lambda: model.generate(audio, language=language or None, system_prompt=prompt or None))
        # Only a language the client chose, as vLLM does: the host reads the rest from the transcript, which is
        # more reliable than the model's own guess (it named a Chinese dictation "English").
        return out | {"text": out["text"].strip()} | ({"language": code} if code else {})

    async def run(request, generate):
        """generate() in its turn, in a thread; its text, timings and token count."""
        kind = request.headers.get("x-openvoice-work", "final")
        asked = time.monotonic()
        if not await turns.take(kind if kind in KINDS else "final", request.is_disconnected):
            raise HTTPException(503, "The caller hung up before its turn.")  # nobody reads it
        if await request.is_disconnected():  # it left as its turn came, or before a free model took it at once
            turns.give()
            raise HTTPException(503, "The caller hung up before its turn.")
        started = time.monotonic()
        job = asyncio.ensure_future(run_in_threadpool(generate))
        job.add_done_callback(lambda _: turns.give())  # only once the model is done, even if this request is cancelled
        out = await asyncio.shield(job)
        timings = {"asr_queue": round((started - asked) * 1000), "asr_infer": round((time.monotonic() - started) * 1000)}
        tokens = getattr(out, "generation_tokens", None)
        return {"text": out.text, "timings_ms": timings} | ({"asr_tokens": tokens} if type(tokens) is int else {})

    return app


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("model_dir")
    ap.add_argument("--name", required=True, help="model id the host asks for (OPENVOICE_ASR_MODEL)")
    ap.add_argument("--port", type=int, default=8104)
    ap.add_argument("--mode", choices=("verbatim", "clean"), default="verbatim")
    ap.add_argument("--bits", type=int, choices=(4, 8), help="quantize the text decoder on load (the fast model)")
    args = ap.parse_args()
    import mlx.core as mx  # here, so the scheduling can be tested without MLX
    import mlx.nn as nn
    from mlx_audio.stt.utils import load_model
    assert language_code("en-US") == "en" and language_code("zh") == "zh" and language_code("auto") == "auto"
    assert language_code("sv") == "auto" and language_code(None) == "auto"
    model = load_model(args.model_dir)
    if args.bits:
        # Only the text decoder, as quantize_asr.py does for vLLM: the audio encoder stays in full precision.
        nn.quantize(model.model, group_size=64, bits=args.bits)
        mx.eval(model.parameters())
    uvicorn.run(create_app(model, args.name, args.mode), host="127.0.0.1", port=args.port, log_level="warning")


if __name__ == "__main__":
    main()
