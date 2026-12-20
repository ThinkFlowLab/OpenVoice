# Python host vs Rust host: end-to-end performance

Compares the Python host (`python -m host.sessions`) with the experimental Rust host
(`host/macos-rust`, #265). Both run on the same Mac, behind the same model servers, with the same audio. Only
the host differs.

## Files

- `bench.py` starts both hosts, runs every scenario, writes `out/results.json` (every sample), and prints
  `out/tables.md`. `--report` rebuilds the tables from an existing `results.json`.
- `stub_asr.py` is an instant ASR server. It reads the whole upload and answers at once with a fixed
  transcript, so the time measured is the host's own.
- `out/` holds the audio made by `say`, the host logs, `results.json` and `tables.md`.

## Setup

1. Real ASR: Qwen3-ASR 1.7B, Q8_0 GGUF, served by Homebrew llama-server on loopback port 18100. The model
   uses the Mac's GPU (Metal):

   ```sh
   G=~/Library/Caches/OpenVoice/experiments/qwen3-asr-1.7b-gguf
   llama-server --host 127.0.0.1 --port 18100 --model $G/Qwen3-ASR-1.7B-Q8_0.gguf \
     --mmproj $G/mmproj-Qwen3-ASR-1.7B-Q8_0.gguf --alias Qwen/Qwen3-ASR-1.7B --parallel 1 \
     --ctx-size 8192 --no-webui --offline --jinja --n-predict 1024 --temp 0
   ```

2. Rust host release build. The host isn't on `dev` yet; it lives on the `experiment/rust-host` branch (#314):
   `cargo build --release --locked --manifest-path host/macos-rust/Cargo.toml` in a checkout of that branch.
   Pass the binary with `--rust-bin`, unless you run from that checkout.
3. Run from the repository root. Keep the Mac awake (an earlier run was spoiled by idle sleep in the middle):

   ```sh
   caffeinate -dim sh -c '.venv/bin/python -I tests/perf/host-e2e/bench.py --out tests/perf/host-e2e/out &&
     .venv/bin/python -I tests/perf/host-e2e/bench.py --out tests/perf/host-e2e/out --throughput-only --round-s 2 --rounds 3'
   pmset -g log | grep -E "Entering Sleep|DarkWake"   # nothing should fall inside the run
   ```

   The second command reruns throughput in 2 s rounds (see "Throughput" below) and rewrites the tables.

The script starts the stub on port 18101, then two instances of each host: one behind the real model and one
behind the stub. Host settings:

| | Python | Rust |
|---|---|---|
| ASR | `OPENVOICE_ASR_URL`, `OPENVOICE_ASR_FAST_URL=none` | `OPENVOICE_EXPERIMENTAL_ASR_PORT` |
| Other | `OPENVOICE_WARM_UP=0`; LLM URL points at an unused port (no language model is installed) | none |
| Both | `OPENVOICE_JOBS=1`, a fresh `OPENVOICE_DATA_DIR`, default `OPENVOICE_MAX_AUDIO_SECONDS` (600) | |

Only transcribe mode is measured. Without a language model, polish, translate and summary can't run for real.

## Fairness

- Same machine, model server and audio. The audio is generated once with `say` and reused; its length is in
  the results.
- In every scenario the two hosts **alternate on each iteration**, and the first host swaps every iteration.
  Drift from heat, battery or background load therefore hits both hosts equally.
- Warm-up iterations (2 for request scenarios, 1 for real-time ones) are discarded.
- The clients (httpx and websockets in one Python process) are the same for both hosts, and their overhead is
  included equally.
- With the real model, the host is a small part of the total. The stub scenarios measure the host alone.

## Scenarios

| Scenario | What is timed | n per host |
|---|---|---|
| Startup | Process spawn to the first 200 from `/v1/capabilities` (stub backend). Memory is read 1 s later. | 5 |
| `dictate/real/{short,medium,long}` | Client wall time of `POST /v1/dictate`, transcribe mode, WAV of 1.18 s, 3.82 s and 45 s | 20, 20, 10 |
| `dictate/stub/{short,long}` | Same through the instant stub: host overhead, including upload parsing and the call to the model | 100, 20 |
| `push_to_talk/*` | `/v1/listen` with `vad: off`: connect to `ready`, and `stop` sent to `final` received (1.18 s clip sent at once) | 20 real, 100 stub |
| `hands_free/*` | `/v1/listen` with Silero, streamed at microphone pace (each 32 ms chunk sent when its last sample would be recorded). 0.6 s silence, sentence, 1.2 s silence, sentence, 1.2 s silence (6.12 s). Timed: how long after its audio position `speech_end` arrives, and `speech_end` to `final`. Also CPU per audio second. The stub run has partials off; the real-model run has them on. | 5 runs, 2 utterances each |
| `job/real/66.8s` | `POST /v1/jobs` to status `done`, polled every 50 ms. The recording is cut into 2 pieces. | 3 |
| Throughput | 4 clients sending 1.18 s dictations back to back through the stub, one host at a time. First one 15 s round, kept as evidence; then three 2 s rounds per host, alternating, each after a 30 s pause | all requests |
| Resources | Peak RSS (sampled every 100 ms with `ps`) and CPU time (`ps -o time`) of each host over the whole run | |

Each table row gives the median and p95 (nearest rank). "Python ÷ Rust" is the ratio of medians: above 1
means the Rust host took less time, or used less memory.

## Throughput and connection reuse

The Rust host opens a new TCP connection to the model server for every request, and keeps no idle
connections. At about 2,000 requests a second, the connections it closes (in TIME_WAIT for about 15–30 s on
macOS) fill the 16,384 ephemeral ports (49152–65535) in about 8 s. After that, new requests fail with
`503 backend_unavailable`. The single 15 s round shows this. Measured from the shell after it: 16,334
loopback sockets in TIME_WAIT, and 15,813 of the requests that followed got 503. Python's httpx client reuses
connections, so it never hits this. The 2 s rounds stay under the limit, so they compare the hosts themselves.
At real dictation rates (a few requests a second) the limit can't be reached.

## Limits of this comparison

- One Mac (M6, 32 GB) **on battery power**. Absolute numbers will differ on AC power and on other Macs. The
  ratios matter more than the absolute values.
- The Python host is the one from this repository (`dev` plus the 204 fix), run from `.venv`. It isn't the
  bundled app runtime.
- `ps` reports CPU time in 10 ms steps, so CPU figures for short phases are rough. The real-time Silero CPU was
  also checked separately over 20 s streams (see the report).
- Partials with the real model call the model about every 0.6 s, so the real-model hands-free run also loads
  the model server.
- Not measured: compressed audio (the Rust host takes only WAV and PCM), language-model modes, the macOS app,
  long sessions, and memory under many simultaneous sessions.
