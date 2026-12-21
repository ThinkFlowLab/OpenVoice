# End-to-end performance: Python host vs Rust host

**Run:** 2026-12-20, 19:40:31–19:49:56 (scenarios to 19:45:39, then throughput rounds). The power log shows
no sleep during the run.
**Machine:** Mac18,1 (Apple M6, 12 cores, 32 GB), macOS 27.3, on AC power.
**Code:**
- Rust host at commit `3bead46` (#314), release build. This includes connection reuse (`7a8eccc`) and the
  vectorized Silero (`3bead46`);
- Python host from the same checkout (`dev` plus the 204 fix), Python 3.12.16;
- real speech model: Qwen3-ASR 1.7B Q8_0 on llama-server 1.2.0 (GPU via Metal).

Method and scripts: [README.md](README.md), [bench.py](bench.py), [stub_asr.py](stub_asr.py). Every sample is in
`out/results.json`; `out/tables.md` holds the generated tables.

## Summary

1. **End to end with the real model, the two hosts are equally fast.** Dictation, push-to-talk, hands-free and
   jobs all fall within 1% of each other. Recognition takes 120 ms to 2.6 s, and either host adds 1–4 ms. Both
   hosts produced identical text in every scenario.
2. **Measured alone (instant fake model), the Rust host adds less latency:**
   - push-to-talk stop to result: 0.2 vs 0.9 ms;
   - a short dictation: 0.8 vs 1.4 ms;
   - hands-free speech end to result: 0.3 vs 3.2 ms.

   Users won't notice the difference.
3. **Startup and memory are where Rust clearly wins:**
   - startup to first answer: 10 ms vs 209 ms (21×);
   - memory at idle: 6.3 vs 67 MiB (11×);
   - memory at peak: about 9–10× lower.
4. **Rust uses less CPU everywhere, Silero included:**
   - hands-free Silero: 8.5 vs 22.9 ms per second of audio (2.7× less; under 1% of one core);
   - CPU over the whole real-model run: 0.40 vs 1.30 s.
5. **Throughput with 4 parallel clients and the fake model:** Rust handles 2,339 requests a second against
   Python's 1,214 (1.9×), using about a sixth of the CPU per request (0.10 vs 0.66 ms). Neither host failed a
   request, in the 2 s rounds or in the 15 s soak round.

No finding against the Rust host is left from this run. The two from the first run are fixed (see
"Changes since the first run").

## Results

Times are median / p95 in milliseconds. "Python ÷ Rust" above 1 means Rust is faster or uses less.

### With the real speech model (what a user experiences)

| Scenario | Python | Rust | Python ÷ Rust | n |
|---|---|---|---|---|
| Dictation, 1.18 s clip | 122.0 / 123.7 | 120.8 / 121.8 | 1.01× | 20 |
| Dictation, 3.82 s clip | 228.9 / 230.2 | 228.3 / 231.3 | 1.00× | 20 |
| Dictation, 45 s clip | 2,608.0 / 2,626.8 | 2,604.5 / 2,631.9 | 1.00× | 10 |
| Push-to-talk, stop → final | 122.2 / 123.3 | 121.2 / 122.7 | 1.01× | 20 |
| Hands-free, `speech_end` → final (partials on) | 158.5 / 182.2 | 157.6 / 180.4 | 1.01× | 10 |
| Hands-free, `speech_end` delay after its audio | 2.3 / 2.5 | 2.0 / 18.2 | 1.13× | 10 |
| Durable job, 66.8 s, POST → done | 3,050.7 / 3,068.4 | 3,023.3 / 3,043.5 | 1.01× | 3 |

Output was identical: the same text for every dictation, the same hands-free transcripts, 5 partials per run
on both hosts, and 182 words per job on both. (The model hears "bill" for "build" on both hosts.)

### Host overhead alone (instant fake model)

| Scenario | Python | Rust | Python ÷ Rust | n |
|---|---|---|---|---|
| Startup to first 200 | 209.3 / 211.9 | 9.8 / 11.5 | 21.4× | 5 |
| Dictation, 1.18 s clip | 1.4 / 1.6 | 0.8 / 0.9 | 1.66× | 100 |
| Dictation, 45 s clip (1.4 MB upload) | 3.8 / 4.5 | 2.7 / 2.8 | 1.38× | 20 |
| `/v1/listen` connect → ready | 0.6 / 0.6 | 0.4 / 0.5 | 1.33× | 100 |
| Push-to-talk, stop → final | 0.9 / 1.1 | 0.2 / 0.2 | 5.09× | 100 |
| Hands-free, `speech_end` → final | 3.2 / 18.0 | 0.3 / 0.9 | 12.8× | 10 |
| Hands-free, `speech_end` delay after its audio | 2.3 / 3.2 | 2.0 / 16.4 | 1.16× | 10 |
| 4 parallel clients, latency per request | 3.1 / 4.0 | 1.7 / 2.0 | 1.87× | 7,236 |

The `speech_end` delay is the time from the audio position where speech ended to the event's arrival, while
streaming at microphone pace. Both hosts take about 2 ms at the median. Rust's p95 of 16–18 ms is one or two
of the 10 samples; the first run had p95s of 15–17 ms on both hosts. It isn't Silero's compute (34 µs a
chunk) and is most likely event-loop and client timing, but 10 samples can't tell.

### Resources

| Resource | Python | Rust | Python ÷ Rust |
|---|---|---|---|
| Memory at idle, 1 s after start | 67.0 MiB | 6.3 MiB | 10.7× |
| Peak memory over the run, real-model host | 138.7 MiB | 15.4 MiB | 9.0× |
| Peak memory over the run, fake-model host | 133.9 MiB | 13.6 MiB | 9.8× |
| CPU time over the run, real-model host | 1.30 s | 0.40 s | 3.2× |
| CPU time over the run, fake-model host | 14.18 s | 4.12 s | 3.4× |
| CPU per audio second, hands-free Silero, partials off | 22.9 ms | 8.5 ms | 2.7× |
| CPU per audio second, hands-free Silero, partials on | 24.2 ms | 8.8 ms | 2.7× |
| Throughput, 4 clients (req/s; median of 3 two-second rounds) | 1,214 (1,217, 1,214, 1,213) | 2,339 (2,341, 2,339, 2,339) | Rust 1.93× higher |
| CPU per request under throughput | 0.66 ms | 0.10 ms | 6.6× |
| Single 15 s soak round: served / errors | 16,699 / 0 | 32,661 / 0 | |

## Changes since the first run

The first clean run (16:50–17:00 the same day, Rust at `1ec062c`, on battery) found two problems in the Rust
host. Both are fixed in #314, and this run measures the fixes:

1. **Silero used more CPU in Rust:** 30.1 vs 22.9 ms per audio second (a separate 20 s check gave 40.5 vs
   26.4). The port computed the STFT, convolutions and LSTM with plain loops, about 1.2–1.3 ms per 32 ms chunk
   in the running host. **`3bead46`** vectorizes them: dot products in 16 independent lanes (which the
   compiler turns into SIMD), one contiguous dot product per convolution output, and the LSTM's two
   matrix-vector products joined into one. A warm loop now takes 33.5 µs per chunk, against onnxruntime's
   54 µs. Its output matches onnxruntime's to within 5e-6. In this run Rust's Silero CPU fell from 30.1 to
   8.5 ms per audio second, and the real-model host's total CPU from 1.16 to 0.40 s. The joined LSTM weights
   cost about 0.5 MiB, which matches the idle memory going from 5.7 to 6.3 MiB.
2. **No connection reuse to the model server.** The first 15 s round served 12,654 requests and then failed
   16,546 with 503, because the closed connections filled the ephemeral port range with TIME_WAIT.
   **`7a8eccc`** keeps up to 20 idle connections (as httpx does) and drops them after 4 s, before
   llama-server closes them at 5 s. The 15 s round now serves 32,661 requests with no errors.

Throughput also rose from 2,019 to 2,339 req/s, and CPU per request fell from 0.13 to 0.10 ms. That's
probably the reused connections, though the change to AC power may contribute. Python's numbers moved by
1–2% between the runs.

## How far these results go

- One Mac, on AC power. The ratios are more meaningful than the absolute values.
- Transcribe mode only. No language model is installed, so polish, translate and summary weren't measured.
  The Rust host also accepts only WAV and PCM, so compressed uploads (m4a, mp3) weren't compared.
- The Python host is run from `.venv`, not the bundled app runtime. The macOS app wasn't part of the run.
- Not measured: long sessions (hours), many simultaneous sessions, and memory growth over time.
- **Discarded runs.** Two earlier full runs (15:44 and 16:39) overlapped macOS sleep, so I threw them away.
  The script records the start and end times and any sleep or wake events from `pmset -g log`, and warns when
  any fall inside the run. This run had none.
