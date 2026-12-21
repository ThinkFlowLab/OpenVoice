# Python host vs Rust host: end-to-end performance

> **Archived, not merged.** This lives on the `test/266-host-perf` branch (#315) as the instructions for
> benchmarking the two hosts, with the last results. To run it again, check out this branch, merge `dev` into it
> so it measures the current Python host, and follow [Setup](#setup).

Compares the Python host (`python -m host.sessions`) with the experimental Rust host
(`host/macos-rust`, #265). Both run on the same Mac, behind the same model servers, with the same audio. Only
the host differs.

## Files

- `bench.py` starts both hosts, runs every scenario, writes `out/results.json` (every sample), and prints
  `out/tables.md`. `--report` rebuilds the tables from an existing `results.json`.
- `stub_asr.py` is an instant ASR server. It reads the whole upload and answers at once with a fixed
  transcript, so the time measured is the host's own.
- `out/` holds the audio made by `say`, the host logs, `results.json` and `tables.md`. Only the last two are
  committed.

## Setup

You need an Apple Silicon Mac on AC power, the repository's `.venv` (Python 3.12 with `host/requirements.txt`),
Rust, and Homebrew's `llama.cpp`. A full run takes about 10 minutes.

1. Real ASR: Qwen3-ASR 1.7B, Q8_0 GGUF, served by Homebrew llama-server on loopback port 18100. The model
   uses the Mac's GPU (Metal). Get both files from
   [ggml-org/Qwen3-ASR-1.7B-GGUF](https://huggingface.co/ggml-org/Qwen3-ASR-1.7B-GGUF) (about 2.5 GB) into `$G`:

   ```sh
   G=~/Library/Caches/OpenVoice/experiments/qwen3-asr-1.7b-gguf
   llama-server --host 127.0.0.1 --port 18100 --model $G/Qwen3-ASR-1.7B-Q8_0.gguf \
     --mmproj $G/mmproj-Qwen3-ASR-1.7B-Q8_0.gguf --alias Qwen/Qwen3-ASR-1.7B --parallel 1 \
     --ctx-size 8192 --no-webui --offline --jinja --n-predict 1024 --temp 0
   ```

2. Rust host release build. The host isn't on `dev` yet; it's in #314 (`feat/265-rust-host`), for the
   `experiment/rust-host` branch:
   `cargo build --release --locked --manifest-path host/macos-rust/Cargo.toml` in a checkout of that branch.
   Pass the binary with `--rust-bin` to both commands below, unless you run from that checkout.
3. Run from the repository root. Keep the Mac awake (an earlier run was spoiled by idle sleep in the middle):

   ```sh
   caffeinate -dim sh -c '.venv/bin/python -I tests/perf/host-e2e/bench.py --out tests/perf/host-e2e/out &&
     .venv/bin/python -I tests/perf/host-e2e/bench.py --out tests/perf/host-e2e/out --throughput-only --round-s 2 --rounds 3'
   pmset -g log | grep -E "Entering Sleep|DarkWake"   # nothing should fall inside the run
   ```

   The second command reruns throughput in 2 s rounds (see "Throughput" below) and rewrites the tables. In `out/tables.md`, look for `WARNING` (the two
   steps measured different code) and `DIFFERENT` (the hosts' texts don't match) before using the numbers.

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

The script runs one 15 s throughput round, then (with `--throughput-only`) short 2 s rounds with a 30 s pause
between them. The 15 s round is a soak check: before `7a8eccc` the Rust host opened a new TCP connection to
the model server for every request. At about 2,000 requests a second, the closed connections (in TIME_WAIT
for about 15–30 s on macOS) filled the 16,384 ephemeral ports in about 8 s, and new requests failed with
`503 backend_unavailable`. The host now keeps idle connections, as Python's httpx does, and the 15 s round
has no errors. The 2 s rounds are the ones compared, because they don't depend on how quickly the kernel
frees ports.

## Limits of this comparison

- One Mac (M6, 32 GB) on AC power. Absolute numbers will differ on other Macs and on battery. The ratios
  matter more than the absolute values.
- The Python host is the one from this repository (`dev`; it needs #311, or the client breaks after a job is deleted), run from `.venv`. It isn't the
  bundled app runtime.
- `ps` reports CPU time in 10 ms steps, so CPU figures for short phases are rough. Each real-time
  Silero figure covers 5 runs of 6.12 s, about 30 s of audio.
- Partials with the real model call the model about every 0.6 s, so the real-model hands-free run also loads
  the model server.
- Not measured: compressed audio (the Rust host takes only WAV and PCM), language-model modes, the macOS app,
  long sessions, and memory under many simultaneous sessions.
