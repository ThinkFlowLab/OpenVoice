# End-to-end performance: Python host vs Rust host

**Run:** 2026-12-20, 16:50:46–17:00:21. The power log shows no sleep during the run.
**Machine:** Mac18,1 (Apple M6, 12 cores, 32 GB), macOS 27.3, on battery.
**Code:**
- Rust host at commit `1ec062c`, release build;
- Python host from the same checkout (`dev` plus the 204 fix), Python 3.12.16;
- real speech model: Qwen3-ASR 1.7B Q8_0 on llama-server 1.2.0 (GPU via Metal).

Method and scripts: [README.md](README.md), [bench.py](bench.py), [stub_asr.py](stub_asr.py). Every sample is in
`out/results.json`; `out/tables.md` holds the generated tables.

## Summary

1. **End to end with the real model, the two hosts are equally fast.** Dictation, push-to-talk, hands-free and
   jobs all fall within 1% of each other. Recognition takes 120 ms to 2.6 s, and either host adds 1–4 ms. Both
   hosts produced identical text in every scenario.
2. **Measured alone (instant fake model), the Rust host adds less latency:**
   - push-to-talk stop to result: 0.3 vs 0.9 ms;
   - a short dictation: 0.9 vs 1.3 ms;
   - hands-free speech end to result: 0.7 vs 2.4 ms.

   Users won't notice the difference.
3. **Startup and memory are where Rust clearly wins:**
   - startup to first answer: 10 ms vs 210 ms (21×);
   - memory at idle: 5.7 vs 67 MiB (12×);
   - memory at peak: about 9–11× lower.
4. **Throughput with 4 parallel clients and the fake model:** Rust handles 2,019 requests a second against
   Python's 1,196 (1.7×), using about a fifth of the CPU per request (0.13 vs 0.66 ms).
5. **Two findings against the Rust host:**
   - **Silero uses more CPU in Rust:** 30 vs 23 ms per second of audio (1.3×; a separate 20 s check gave 40 vs
     26 ms). Python's onnxruntime kernels beat the Rust port's plain loops. It's about 3–4% of one core.
   - **No connection reuse to the model server.** Under sustained load of about 2,000 requests a second, the
     Rust host runs out of local ports after about 8 s, and then fails requests with 503. Python reuses
     connections and doesn't. At real dictation rates this can't happen. Fixed since, in `7a8eccc` (see
     Findings).

## Results

Times are median / p95 in milliseconds. "Python ÷ Rust" above 1 means Rust is faster or uses less.

### With the real speech model (what a user experiences)

| Scenario | Python | Rust | Python ÷ Rust | n |
|---|---|---|---|---|
| Dictation, 1.18 s clip | 122.9 / 124.8 | 121.7 / 124.3 | 1.01× | 20 |
| Dictation, 3.82 s clip | 229.4 / 231.1 | 228.5 / 233.2 | 1.00× | 20 |
| Dictation, 45 s clip | 2,608.8 / 2,619.5 | 2,606.6 / 2,621.1 | 1.00× | 10 |
| Push-to-talk, stop → final | 121.9 / 122.8 | 121.4 / 123.6 | 1.00× | 20 |
| Hands-free, `speech_end` → final (partials on) | 160.1 / 182.8 | 159.2 / 182.4 | 1.01× | 10 |
| Hands-free, `speech_end` delay after its audio | 2.4 / 5.6 | 2.7 / 11.7 | 0.89× | 10 |
| Durable job, 66.8 s, POST → done | 3,069.0 / 3,085.1 | 3,063.3 / 3,070.6 | 1.00× | 3 |

Output was identical: the same text for every dictation, the same hands-free transcripts, 5 partials per run
on both hosts, and 182 words per job on both. (The model hears "bill" for "build" on both hosts.)

### Host overhead alone (instant fake model)

| Scenario | Python | Rust | Python ÷ Rust | n |
|---|---|---|---|---|
| Startup to first 200 | 209.7 / 213.5 | 9.8 / 14.3 | 21.3× | 5 |
| Dictation, 1.18 s clip | 1.3 / 1.6 | 0.9 / 1.0 | 1.46× | 100 |
| Dictation, 45 s clip (1.4 MB upload) | 3.9 / 4.4 | 3.2 / 3.5 | 1.23× | 20 |
| `/v1/listen` connect → ready | 0.6 / 0.6 | 0.4 / 0.5 | 1.33× | 100 |
| Push-to-talk, stop → final | 0.9 / 1.1 | 0.3 / 0.3 | 3.25× | 100 |
| Hands-free, `speech_end` → final | 2.4 / 4.3 | 0.7 / 1.0 | 3.34× | 10 |
| Hands-free, `speech_end` delay after its audio | 2.1 / 15.2 | 2.4 / 17.4 | 0.88× | 10 |
| 4 parallel clients, latency per request | 3.2 / 4.1 | 1.9 / 2.3 | 1.63× | 7,086 |

The `speech_end` delay is the time from the audio position where speech ended to the event's arrival, while
streaming at microphone pace. Both hosts take about 2 ms. The difference is within noise: 10 samples, and a
p95 set by event-loop timing.

### Resources

| Resource | Python | Rust | Python ÷ Rust |
|---|---|---|---|
| Memory at idle, 1 s after start | 67.0 MiB | 5.7 MiB | 11.7× |
| Peak memory over the run, real-model host | 139.2 MiB | 15.6 MiB | 8.9× |
| Peak memory over the run, fake-model host | 130.9 MiB | 12.2 MiB | 10.7× |
| CPU time over the run, real-model host | 1.35 s | 1.16 s | 1.2× |
| CPU time over the run, fake-model host | 14.16 s | 7.23 s | 2.0× |
| CPU per audio second, hands-free Silero, partials off | 22.9 ms | 30.1 ms | 0.76× |
| CPU per audio second, hands-free Silero, partials on | 24.5 ms | 29.4 ms | 0.83× |
| Throughput, 4 clients (req/s; median of 3 two-second rounds) | 1,196 (1,203, 1,196, 1,169) | 2,019 (2,019, 2,049, 1,982) | Rust 1.69× higher |
| CPU per request under throughput | 0.66 ms | 0.13 ms | 5.1× |

A separate check, streaming 20 s at microphone pace through the fake model: idle CPU was 0 (Rust) vs 2 ms/s
(Python), push-to-talk 2 vs 8 ms/s, and Silero 40.5 vs 26.4 ms/s.

## Findings

1. **Silero costs more CPU in Rust (1.3–1.5×).** A stack sample of the Rust host during Silero streaming put
   about 92% of its busy time in `Silero::probability`, about 1.2–1.3 ms per 32 ms chunk. The port computes
   the STFT, convolutions and LSTM with plain loops. onnxruntime uses vectorized kernels. It doesn't affect
   latency here (both detect speech end within about 2 ms), but it does affect battery during long hands-free
   sessions. Possible fixes are SIMD-friendly loops or Apple's Accelerate framework for the matrix work. The
   host README's earlier figure of 0.2 ms per chunk was wrong and is corrected in `b83a978` (#314).
2. **The Rust host opens a new connection to the model server for every request.** Its HTTP client keeps no
   idle connections. In the first, 15 s throughput round, it served 12,654 requests, then failed 16,546 with
   503 `backend_unavailable`. Checked from the shell after a repeat: 16,334 loopback sockets in TIME_WAIT,
   which is the whole ephemeral port range (49152–65535). Python served 16,730 with no errors. It takes about
   2,000 requests a second to trigger, far above real dictation rates, but a busy job queue or a future
   multi-client setup shouldn't depend on that.
   **Fixed in `7a8eccc`:** the client keeps up to 20 idle connections (as httpx does) and drops them after
   4 s, before llama-server closes them at 5 s. The same 15 s round then served 34,976 requests with no errors,
   and TIME_WAIT stayed at about 100. Against the real llama-server, 21 dictations with gaps from 0.2 s to
   10 s all succeeded. The tables above were measured before this fix, on `1ec062c`.
3. **The rest of the host's own time favours Rust.** That covers the HTTP and WebSocket stack, multipart
   parsing, WAV handling and the event path. The savings are fractions of a millisecond against model times
   of 120 ms and more, so the user-visible benefit is startup, memory and CPU, not latency.

## How far these results go

- One Mac, on battery. The ratios are more meaningful than the absolute values. A rerun on AC power is worth
  doing before quoting any number.
- Transcribe mode only. No language model is installed, so polish, translate and summary weren't measured.
  The Rust host also accepts only WAV and PCM, so compressed uploads (m4a, mp3) weren't compared.
- The Python host is run from `.venv`, not the bundled app runtime. The macOS app wasn't part of the run.
- Not measured: long sessions (hours), many simultaneous sessions, and memory growth over time.
- **Discarded runs.** The first full run (15:44) and a rerun (16:39) overlapped macOS sleep (Mac idle or in a
  maintenance wake), so I threw them away. The script now records the start and end times and any sleep or
  wake events from `pmset -g log`, and warns when any fall inside the run. This run had none.
