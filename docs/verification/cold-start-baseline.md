# Cold-start baseline (#245)

Release **macos-v0.1.256** (public DMG, sha256 `73d3cd66…a84bfa23`, full
value in the JSON), default settings: Qwen3-ASR-1.7B on MLX, the fast speech
model and Qwen3-4B-Instruct (4-bit) for clean-up, mode `polish`.
Mac Studio (Mac15,14), Apple M3 Ultra, 28 cores, 96 GiB, macOS 27.2.1
(26B131), 2026-12-18. Models already downloaded.

Method: [`measure-cold-start.py`](../../apps/macos/scripts/measure-cold-start.py),
ten launches per row. Each run stops every OpenVoice process and checks the
service ports are free, launches the app, polls the host and each model
server on the same monotonic clock, and sends a fixture utterance to the
host's `POST /v1/dictate` as soon as the host and the speech server answer.
A run counts only if the returned text matches the expected sentence;
failures stay in the JSON in their slots. Memory is `phys_footprint` per
process, grouped by role, sampled every 200 ms; idle is the median of five
samples taken 30 s after the dictation.

States:
- **process-cold**: every OpenVoice process stopped; files may still be in
  the OS cache.
- **true-cold**: as above, plus `sudo purge` before each launch.
- **kept-loaded**: the model servers kept running after quit ("keep models
  loaded"); only the app and host start.

## #264's cold-start targets

[#264](https://github.com/ThinkFlowLab/OpenVoice/issues/264) names three
cold-start targets. This baseline covers them as follows:

- **C1** stops at the first correct paste in TextEdit. The first-dictation
  column is a lighter version of it, **C1-lite**: launch to a correct result
  from the host's `/v1/dictate`, with no microphone and no paste.
- **C2** runs from the host process's spawn to `/v1/listen` accepting a
  session, and **C3** from a speech server's spawn to its first answered
  transcription. These runs predate the script measuring them: the stage
  columns here are times from launch until the host answers
  `/v1/capabilities` and each model server answers `/v1/models`, which come
  earlier than C2's and C3's stops. They are not C2 or C3.

The script now reports C1-lite, C2 and C3 under these names
(`targets_ms` in each row). It also sends the first dictation only after C2
and the C3 of its speech server, so it never shares that server with the C3
probe, which may add up to one transcription to C1-lite against the numbers
below. A rerun with this version, on this Mac, will replace the table.

| | ok | C1-lite: first dictation, median (min–max) | first cleaned result | host answers `/v1/capabilities` | speech server answers `/v1/models` | fast speech, same | clean-up model, same | idle memory | peak memory |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| process-cold | 10/10 | **1.88 s** (1.80–1.95) | — | 0.62 s | 1.68 s | 3.87 s | 11.2 s | 10.3 GiB | 10.6 GiB |
| true-cold | 9/10 ¹ | **3.77 s** (3.70–3.81) | — | 1.84 s | 3.54 s | 6.04 s | 14.3 s | 10.3 GiB | 10.6 GiB |
| kept-loaded | 10/10 | **0.87 s** (0.86–0.88) | — | 0.59 s | 0.04 s | 0.04 s | 0.04 s | 10.3 GiB | 11.8 GiB |
| process-cold, sentence needs clean-up ² | 10/10 | **1.91 s** (1.87–1.94) | 11.95 s (11.91–11.99) | 0.60 s | 1.68 s | 3.84 s | 11.3 s | 10.3 GiB | 11.3 GiB |
| process-cold, `speed: fast` | 10/10 | **4.35 s** (3.93–5.07) | — | 0.60 s | 1.70 s | 3.85 s | 11.3 s | 10.3 GiB | 10.6 GiB |

¹ Run 1 overlapped another measurement on the same Mac and is excluded; its
row is kept in the JSON, marked.
² `say "Book me a meeting at 2 p.m. No, 3 p.m."`, expected
"Book me a meeting at 3 p.m."; the request is repeated every 0.5 s once the
clean-up model answers, until the text is correct.

Raw per-run numbers, including stage timings, per-role memory and CPU, and
the returned text: [`cold-start-baseline.json`](cold-start-baseline.json).

## Findings

- **Process-cold to first dictation is 1.9 s; the disk adds 1.9 s more when
  nothing is cached.** Variation within each state is under ±5%.
- **Clean-up is silently skipped while its model loads.** The first result at
  1.9 s is the raw transcript ("Book me a meeting at two p.m. No, three
  p.m.") with the warning `polish_failed`; a cleaned result first arrives at
  11.95 s, about 0.7 s after the clean-up model is ready. Nothing in the
  result tells the user the text was not cleaned.
- **`speed: fast` is slower at cold start** (4.35 s against 1.88 s), because
  the first dictation waits for the fast speech model, which is ready at
  3.85 s. Its speech step is quicker once loaded (median 145 ms of total
  request time, against 197 ms).
- **Kept-loaded is bounded by host start-up (0.6 s).** The first dictation
  takes 278 ms against 197 ms process-cold, and peak memory is 1.2 GiB
  higher, which suggests the host's own warm-up competes with it.
- **Idle memory is 10.3 GiB in every state**: speech model 4.1 GiB, clean-up
  model 4.4 GiB, fast speech model 1.8 GiB, app and host under 0.1 GiB.
  All three model servers start at launch whatever the mode.
- **Cold-start CPU is about 15 s** in total, 9.3 s of it the clean-up model.

## What this does not cover

- **Real microphone input and OS paste.** This calls the host's
  `/v1/dictate` directly, not the Swift client's audio capture and paste
  into a focused app.
- **A 16 GiB Mac.** All numbers come from one Mac Studio; a smaller machine
  will load more slowly and may swap with 10 GiB of models resident.
- **Whether #212 can close.** This is a single-build baseline. The earlier
  release-against-`dev` comparison was taken on a different machine with the
  old shell script and is not repeated here.
- **The vLLM runtime.**

## Reproducing

```sh
gh release download macos-v0.1.256 -R ThinkFlowLab/OpenVoice -p '*.dmg' -D release
shasum -a 256 release/*.dmg
hdiutil attach -nobrowse -readonly -mountpoint /tmp/ov-release release/*.dmg
cp -R /tmp/ov-release/OpenVoice.app ./release.app
hdiutil detach /tmp/ov-release

S=apps/macos/scripts/measure-cold-start.py
$S --build 0.1.256=./release.app --state process-cold --runs 10 --out out/process-cold
sudo -v && $S --build 0.1.256=./release.app --state true-cold --runs 10 --out out/true-cold
$S --build 0.1.256=./release.app --state kept-loaded --runs 10 --out out/kept-loaded
$S --build 0.1.256=./release.app --state process-cold --runs 10 --until-correct \
    --say "Book me a meeting at 2 p.m. No, 3 p.m." --expect "Book me a meeting at 3 p.m." \
    --out out/cleanup
$S --build 0.1.256=./release.app --state process-cold --runs 10 --speed fast --out out/speed-fast
```
