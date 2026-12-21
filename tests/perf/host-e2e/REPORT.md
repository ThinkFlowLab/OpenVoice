# End-to-end performance: Python host vs Rust host

**Run:** 2026-12-21, 14:51:19–15:00:43 (scenarios to 14:56:26, then throughput rounds). The power log shows
no sleep during the run.
**Machine:** Mac18,1 (Apple M6, 12 cores, 32 GB), macOS 27.3, on AC power.
**Code:**
- Rust host at commit `3a65f98` (#314), release build. This includes connection reuse (`7a8eccc`) and the
  vectorized Silero (`3bead46`), but not #316;
- Python host at `0f33662` (this branch with `dev` merged in, so with #311), Python 3.12.16;
- real speech model: Qwen3-ASR 1.7B Q8_0 on llama-server 1.2.0 (GPU via Metal).

Method and scripts: [README.md](README.md), [bench.py](bench.py), [stub_asr.py](stub_asr.py). Every sample is in
`out/results.json`, except the 15 s soak round, which is a summary; `out/tables.md` holds the generated tables.

The tables warn that the throughput rounds ran on a "dirty" checkout. That is only the full run's own
`results.json`, rewritten a moment earlier: commit and Rust binary are the same. The script now ignores `out/`.

## Summary

1. **End to end with the real model, the two hosts are equally fast.** Dictation, push-to-talk, hands-free and
   jobs all fall within about 1% of each other. Recognition takes 120 ms to 2.6 s, and either host adds 1–4 ms.
   Both hosts produced identical text in every sample of every scenario.
2. **Measured alone (instant fake model), the Rust host adds less latency:**
   - push-to-talk stop to result: 0.2 vs 0.9 ms;
   - a short dictation: 0.8 vs 1.3 ms;
   - hands-free speech end to result: 0.4 vs 3.3 ms.

   Users won't notice the difference.
3. **Startup and memory are where Rust clearly wins:**
   - startup to first answer: 10 ms vs 213 ms (22×);
   - memory at idle: 6.3 vs 67 MiB (11×);
   - memory at peak: about 9–10× lower.
4. **Rust uses less CPU everywhere, Silero included:**
   - hands-free Silero: 8.8 vs 22.6 ms per second of audio (2.6× less; under 1% of one core);
   - CPU over the whole real-model run: 0.41 vs 1.31 s.
5. **Throughput with 4 parallel clients and the fake model:** Rust handles 2,296 requests a second against
   Python's 1,132 (2.0×), using about a sixth of the CPU per request (0.11 vs 0.68 ms). Neither host failed a
   request, in the 2 s rounds or in the 15 s soak round.

No finding against the Rust host is left from this run. The two from the first run are fixed (see
"Changes since the first run").

## Results

Times are median / p95 in milliseconds. "Python ÷ Rust" above 1 means Rust is faster or uses less.

### With the real speech model (what a user experiences)

| Scenario | Python | Rust | Python ÷ Rust | n |
|---|---|---|---|---|
| Dictation, 1.18 s clip | 121.9 / 128.6 | 121.8 / 125.7 | 1.00× | 20 |
| Dictation, 3.82 s clip | 227.8 / 230.1 | 227.4 / 230.1 | 1.00× | 20 |
| Dictation, 45 s clip | 2,614.5 / 2,624.1 | 2,611.1 / 2,619.8 | 1.00× | 10 |
| Push-to-talk, stop → final | 122.1 / 123.1 | 120.7 / 121.3 | 1.01× | 20 |
| Hands-free, `speech_end` → final (partials on) | 158.2 / 179.3 | 157.9 / 181.2 | 1.00× | 10 |
| Hands-free, `speech_end` delay after its audio | 2.5 / 14.0 | 2.0 / 2.1 | 1.25× | 10 |
| Durable job, 66.8 s, POST → done | 3,018.6 / 3,059.3 | 3,009.4 / 3,050.3 | 1.00× | 3 |

Output was identical: the script compares the text of every sample of both hosts, for dictation, push-to-talk,
hands-free and jobs. Both also sent 5 partials in each hands-free run. (The model hears "bill" for "build" on both hosts.)

### Host overhead alone (instant fake model)

| Scenario | Python | Rust | Python ÷ Rust | n |
|---|---|---|---|---|
| Startup to first 200 | 213.2 / 220.3 | 9.7 / 13.4 | 21.9× | 5 |
| Dictation, 1.18 s clip | 1.3 / 1.5 | 0.8 / 1.0 | 1.68× | 100 |
| Dictation, 45 s clip (1.4 MB upload) | 3.7 / 4.0 | 2.8 / 5.0 | 1.34× | 20 |
| `/v1/listen` connect → ready | 0.6 / 0.6 | 0.4 / 0.5 | 1.34× | 100 |
| Push-to-talk, stop → final | 0.9 / 1.5 | 0.2 / 0.2 | 5.07× | 100 |
| Hands-free, `speech_end` → final | 3.3 / 19.3 | 0.4 / 0.9 | 8.7× | 10 |
| Hands-free, `speech_end` delay after its audio | 2.4 / 2.8 | 2.0 / 2.5 | 1.21× | 10 |
| 4 parallel clients, latency per request | 3.3 / 4.3 | 1.7 / 2.3 | 1.92× | 6,800 / 13,316 |

The `speech_end` delay is the time from the audio position where speech ended to the event's arrival, while
streaming at microphone pace. Both hosts take about 2 ms at the median. A p95 of 14 ms or more is a single
slow sample of the 10. Such samples turned up on either host in earlier runs too, so they are most likely
event-loop and client timing, but 10 samples can't tell.

### Resources

| Resource | Python | Rust | Python ÷ Rust |
|---|---|---|---|
| Memory at idle, 1 s after start | 67.1 MiB | 6.3 MiB | 10.7× |
| Peak memory over the run, real-model host | 134.5 MiB | 15.6 MiB | 8.6× |
| Peak memory over the run, fake-model host | 132.5 MiB | 13.6 MiB | 9.7× |
| CPU time over the run, real-model host | 1.31 s | 0.41 s | 3.2× |
| CPU time over the run, fake-model host | 14.18 s | 4.12 s | 3.4× |
| CPU per audio second, hands-free Silero, partials off | 22.6 ms | 8.8 ms | 2.6× |
| CPU per audio second, hands-free Silero, partials on | 24.9 ms | 8.8 ms | 2.8× |
| Throughput, 4 clients (req/s; median of 3 two-second rounds) | 1,132 (1,169, 1,132, 1,124) | 2,296 (2,092, 2,296, 2,322) | Rust 2.03× higher |
| CPU per request under throughput | 0.68 ms | 0.11 ms | 6.4× |
| Single 15 s soak round: served / errors | 16,732 / 0 | 32,282 / 0 | |

## Changes since the first run

The first clean run (16:50–17:00 the same day, Rust at `1ec062c`, on battery) found two problems in the Rust
host. Both are fixed in #314. The figures below come from the second run (2026-12-20, Rust at `3bead46`), which
measured the fixes; the results above are from the third, which agrees with it:

1. **Silero used more CPU in Rust:** 30.1 vs 22.9 ms per audio second (a separate 20 s check gave 40.5 vs
   26.4). The port computed the STFT, convolutions and LSTM with plain loops, about 1.2–1.3 ms per 32 ms chunk
   in the running host. **`3bead46`** vectorizes them: dot products in 16 independent lanes (which the
   compiler turns into SIMD), one contiguous dot product per convolution output, and the LSTM's two
   matrix-vector products joined into one. A warm loop now takes 33.5 µs per chunk, against onnxruntime's
   54 µs. Its output matches onnxruntime's to within 5e-6. In that run Rust's Silero CPU fell from 30.1 to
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
- **Discarded runs.** The first attempt at the third run stopped at the job step, because the Python host didn't
  have #311 yet and its bad 204 broke the client. Two earlier full runs (15:44 and 16:39) overlapped macOS sleep, so I threw them away.
  The script records the start and end times and any sleep or wake events from `pmset -g log`, and warns when
  any fall inside the run. This run had none.
