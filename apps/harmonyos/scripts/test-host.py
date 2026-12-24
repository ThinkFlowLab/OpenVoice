"""Fixed-fixture integration client for an already running local Host (including HDC fport)."""
import argparse
import asyncio
import json
from pathlib import Path
import time
import wave

import httpx
from websockets.asyncio.client import connect


def pcm16(file):
    with wave.open(str(file), "rb") as source:
        if source.getparams()[:3] != (1, 2, 16000) or source.getcomptype() != "NONE":
            raise ValueError("Fixture must be 16 kHz mono PCM16 WAV")
        return source.readframes(source.getnframes())


async def listen(url, file, partials, realtime):
    pcm = pcm16(file) + b"\0" * 32000
    events = []
    started = time.monotonic()
    async with connect(url, proxy=None, max_size=1 << 22, ping_timeout=60) as socket:
        await socket.send(json.dumps({"type": "start", "audio": {
            "encoding": "pcm_s16le", "sample_rate": 16000, "channels": 1},
            "options": {"mode": "polish", "style": "formal"}, "vad": {"partials": partials}}))
        first = json.loads(await asyncio.wait_for(socket.recv(), 30))
        events.append(dict(seconds=round(time.monotonic() - started, 3), event=first))
        if first.get("type") != "ready":
            raise RuntimeError(f"Listen session did not initialize: {first}")

        async def send():
            deadline = time.monotonic()
            for offset in range(0, len(pcm), 6400):
                frame = pcm[offset:offset + 6400]
                await socket.send(frame)
                if realtime:
                    deadline += len(frame) / 32000
                    await asyncio.sleep(max(0, deadline - time.monotonic()))
            await socket.send('{"type":"stop"}')

        producer = asyncio.create_task(send())
        try:
            async with asyncio.timeout(300):
                async for message in socket:
                    event = json.loads(message)
                    events.append(dict(seconds=round(time.monotonic() - started, 3), event=event))
                    print(json.dumps(events[-1], ensure_ascii=True), flush=True)
                    if event["type"] == "error":
                        raise RuntimeError(f"Host error: {event['error']}")
                    if event["type"] == "done":
                        break
            await producer
        finally:
            producer.cancel()
            await asyncio.gather(producer, return_exceptions=True)
    types = [item["event"]["type"] for item in events]
    finals = [item["event"]["result"] for item in events if item["event"]["type"] == "final"]
    if "speech_end" not in types or "done" not in types or not finals or not any(r["text"].strip() for r in finals):
        raise RuntimeError("Missing speech_end, non-empty final or done")
    if not any("llm" in result["models"] and "polish_failed" not in result["warnings"] for result in finals):
        raise RuntimeError("Host cleanup did not complete successfully")
    if partials and "partial" not in types:
        raise RuntimeError("Real-time partial session emitted no partial result")
    return {"fixture": file.name, "partials": partials, "realtime": realtime,
            "seconds": round(time.monotonic() - started, 3), "events": events}


async def malformed(url):
    async with connect(url, proxy=None) as socket:
        await socket.send(json.dumps({"type": "start", "audio": {
            "encoding": "pcm_s16le", "sample_rate": 8000, "channels": 1}}))
        event = json.loads(await asyncio.wait_for(socket.recv(), 10))
        if event.get("type") != "error" or event["error"]["code"] != "bad_request":
            raise RuntimeError(f"Incorrect invalid-session response: {event}")
        return event


async def main(args):
    report = {"status": "running", "base_url": args.base_url, "sessions": []}
    def save():
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    save()
    try:
        async with httpx.AsyncClient(timeout=10, trust_env=False) as client:
            response = await client.get(args.base_url + "/v1/capabilities")
            response.raise_for_status()
            report["capabilities"] = response.json()
        websocket = args.base_url.replace("http://", "ws://", 1).replace("https://", "wss://", 1) + "/v1/listen"
        for filename, partials, realtime in (("speech-zh.wav", False, False),
                                            ("speech-en.wav", True, True),
                                            ("speech-zh.wav", False, False)):
            report["sessions"].append(await listen(websocket, args.fixtures / filename, partials, realtime))
            save()
        report["invalid_session"] = await malformed(websocket)
        report["status"] = "passed"
    except BaseException as error:
        report["status"] = "failed"
        report["error"] = type(error).__name__ + ": " + str(error)
        raise
    finally:
        save()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-url", required=True)
    parser.add_argument("--fixtures", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    asyncio.run(main(parser.parse_args()))
