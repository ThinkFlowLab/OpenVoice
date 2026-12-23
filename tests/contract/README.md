# Black-box host contract checks

This is partial coverage of [contract 0.9](../../docs/reference.md) for #266.
Passing it alone does not establish host parity or approve a host architecture for #265.

## Ubuntu CI

The [CI workflow](../../.github/workflows/ci.yml) defines a standalone
`experimental-python-contract` job on Ubuntu. It has its own checkout, Python
3.12 and host dependencies, and uses the image's rustup to set up stable Rust
with rustfmt and Clippy. CI may fetch locked crates. The current checks send
PCM and uncompressed mono 16 kHz PCM16 WAV, so this job omits FFmpeg.

The job checks formatting, runs Rust tests (including process cleanup), runs
Clippy with warnings denied and launches the Python host from the repository
root with `--host-cmd 'python -m host.sessions'`. A failure fails the workflow,
as for the Rust host below (#318). No step suppresses errors. The existing `host`
job runs independently. Whether either job is a required status check depends
on repository rules, which a maintainer sets.

A second job, `rust-host-contract`, checks the experimental Rust host in
`host/macos-rust` the same way: formatting, Clippy and its own tests, then this
runner against its debug build with every `--contract-*` flag. It has no
`continue-on-error`, so a failure fails the workflow. The host is portable
Rust, so it runs on Ubuntu rather than macOS.

On Ubuntu, CI reports the optional positive Silero speech case as skipped
because the recording is external. Silero silence and the other synthetic cases
still run there.

## Native macOS CI

The `app` job runs on macOS whenever the app or the Rust host changes. After
it builds the Rust host as a release does, it runs this runner against that
binary with every `--contract-*` flag and `--silero-pcm`, so real speech goes
through Silero on the platform the host ships for. The Actions cache keeps the
converted `hello.pcm` (below), so a cache hit needs neither the download nor
FFmpeg. On a miss the job fetches `hello.ogg` from Wikimedia Commons, checks its
SHA-256, converts it with FFmpeg (installed with Homebrew if the image lacks
it), and caches the PCM only when its SHA-256 matches the table. The runner then
checks the PCM's length and SHA-1 as usual. Nothing is committed.
This checks a subset of the Python API with loopback stubs. It does not
compare hosts or measure performance.

## Run offline

From the repository root with the locked crates already cached and the chosen host ready to run:

```sh
export CARGO_NET_OFFLINE=true
manifest=tests/contract/Cargo.toml
cargo fmt --manifest-path "$manifest" --check
cargo test --offline --locked --manifest-path "$manifest"
cargo clippy --offline --locked --manifest-path "$manifest" --all-targets -- -D warnings
pcm="$HOME/Library/Caches/OpenVoice/experiments/vad-public-domain-hello/hello.pcm"
cargo run --offline --locked --manifest-path "$manifest" -- \
  --host-cmd '.venv/bin/python -m host.sessions' --silero-pcm "$pcm"
```

The Rust runner uses the standard library, libc, serde_json, sha1 and tungstenite. Python belongs
only to the example host command. Supply a trusted foreground executable with arguments
interpreted by `sh -c` via `exec`. The runner exits nonzero on the first failed check.
Unit tests exercise runner helpers. The last command runs the actual API checks.

Use the local path to the verified PCM below. A missing or mismatched file supplied
with `--silero-pcm` fails before any host starts. Omitting the option runs the
previous suite and reports a skip for positive Silero speech. The runner never
fetches or converts audio.

Each run launches ten host processes in sequence for anonymous HTTP, authenticated
HTTP and WebSocket, model-backed API cases, ASR process exit, backpressure, jobs before and
after a crash, then notes on and off, and notes with a Chinese note and a PDF. Jobs' two
processes share a private temporary `OPENVOICE_DATA_DIR`, and so do notes on and off. The runner
removes each directory after its last host exits. It clears inherited `OPENVOICE_*`
settings, sets `OPENVOICE_HOST=127.0.0.1`, chooses ephemeral ports via `OPENVOICE_PORT`,
disables warm-up and sets `OPENVOICE_TOKEN` only for the authenticated process.
The API cases set `OPENVOICE_MAX_AUDIO_SECONDS=3`. Jobs use `OPENVOICE_JOBS=1`.
Both use `OPENVOICE_ASR_URL` and disable fast ASR. Both set
`OPENVOICE_LLM_URL` and `OPENVOICE_MT_URL` to the same loopback text stub.

## Covered

| Surface | Assertions |
| --- | --- |
| HTTP access | Capabilities returns 200 locally, 403 for a foreign Origin or Host without a token, 401 for missing or wrong credentials with auth enabled and 200 for a valid bearer token. Status only. |
| Listen lifecycle | JSON text events, nonempty ready request ID, authenticated empty start/stop, done then close 1000. Missing token gives unauthorized. An empty object instead of start, malformed JSON after ready, cancel, 3-byte PCM and 64,002-byte PCM give bad_request. These session errors require a message, no utterance, retryable false and close 1008. |
| Push-to-talk | PCM16 LE mono at 16 kHz. A 500 ms signal, a 64,000-byte silent frame and another 100 ms stay one 2,600 ms span. A 20 ms press survives. 100 ms silence gives an empty final without transcript. With partials enabled, a raw partial arrives before stop at 960 ms of input. Other audio cases disable partials. |
| Audio limit | 3,200 ms splits into two contiguous spans with ordered transcripts and finals, allowing capture of the next utterance during recognition. The first cut may be up to one 32 ms window early. A five-second WAV sent to dictate gives nonretryable 413 audio_too_long. |
| Level and Silero | Level ends each of four loud signals after trailing quiet before stop. Checks utterance numbering, bounded audio offsets and recovery below. One second of silence with Silero produces no speech events. Both silence cases together expect zero ASR calls. |
| Positive Silero with `--silero-pcm` | In a separate transcribe session, speech must start and end before stop, with a span overlapping the recording, a matching transcript and final, done and close 1000. |
| Recognition failures | ASR HTTP 500 gives asr_failed. ASR HTTP 503 and an incomplete HTTP 200 body give backend_unavailable. Listen emits retryable errors for utterances 1–3 and successfully transcribes utterance 4 on the same socket. Dictate checks the equivalent retryable HTTP 502 and 503 envelopes on one-second WAVs. |
| ASR process exit | A separate process exits during recognition without sending HTTP response bytes. Listen must send a retryable recognition error for utterance 1. After service returns at the same address, utterance 2 must produce a transcript and final on the original socket, then stop must yield done and close 1000. |
| Backpressure | A recognizer holds the first of ten level-detected utterances for 1.5 s while the client sends them all and stop. The session must not fail: as Python's `QUEUED_UTTERANCES`, it pauses reading instead. All ten end, are recognized once each and finish in order, then done and close 1000. |
| Mode results | Speech start/end, transcript then final, matching utterance, English language and raw speech, exact mode, output and warnings, nonempty result ID and object-shaped models and timings. Transcribe matches a shortcut case-insensitively while preserving a longer word. Default polish, French translation and paragraph summary return fixed text. |
| Warnings | Clean polish and short summary skip chat with polish_not_needed and summary_not_needed. Chat HTTP 500 gives polish_failed or translate_failed with raw text, or summarize_failed with the opening hesitation removed. The runner checks whether the text stub was called. |
| Jobs | Enabled flag, HTTP 400 unsupported_option for respond without recognition, HTTP 202 transcribe submissions, five-second completed recording and 45-second interrupted recording. Both must survive restart, appear oldest first with matching IDs, mode, raw, text, complete progress and null error, then return bodyless 204 on delete and 404 on lookup. |
| Notes | With `OPENVOICE_NOTES` and an embedding stub, three notes are indexed (files, passages, skipped and `indexing: "ready"` in capabilities), embedded one request each in path order with the heading leading its passage, and their terms listed with aliases, file counts, exclusions and extra terms. After an edit, reindex answers 202 and only the changed note is embedded again. A typed respond request is searched with the query instruction; the matching passage goes in the prompt under its folder's name, path and heading, and the result names its file, the embedding model and the lookup's time. A follow-up to that answer which matches no note is told so in the prompt. In a polish listen session, an utterance that matches a note is looked up after its final and the next utterance's recognizer prompt gets the note's terms after the user's dictionary; a two-letter utterance looks nothing up. A Chinese note and a one-page PDF are indexed: the PDF's text is embedded and the term list has the Chinese names jieba finds. Without `OPENVOICE_NOTES`, notes are off in capabilities, the index file is deleted, and both notes routes answer 409 notes_off. |
| Host logs | Each successful host run checks captured stdout and stderr separately for transcript and audio markers. The runner reports byte counts, including empty streams. |

## Public speech fixture

[En-us-hello.ogg on Wikimedia Commons](https://commons.wikimedia.org/wiki/File:En-us-hello.ogg)
is Dvortygirl's own recording of the American English word “hello”, dated
13 August 2005. The author released it worldwide into the public domain
(PD-self). The [Commons description and structured data](https://commons.wikimedia.org/w/index.php?title=File:En-us-hello.ogg&oldid=1229136883)
identify the source by byte count and SHA-1. The cached original matches both.
Keep both files outside the repository under the [no recordings rule](../../.github/workflows/ci.yml).
Only the converted PCM is needed at run time.

| Local file | Bytes | SHA-1 | SHA-256 |
| --- | ---: | --- | --- |
| `hello.ogg` | 9,036 | `4cda0527da53ae7534968dcba6ec986c243ff072` | `ade8485f1cfd454e27ec1bb93cc0234d3187b2507230f72e96f46ac686e82972` |
| `hello.pcm` | 15,604 | `eea14a1aa395e7f1dfd0af7daf6b4fd57ed4af19` | `c0185858e75d5d8076d03ef390cd210a78a54657ef04870af3d213f0156781bd` |

The original is mono Vorbis at 44,100 Hz. FFmpeg 9.1 reproduced all 7,802 samples
of headerless 16 kHz mono signed 16-bit little-endian PCM byte for byte. To
verify a local pair from its directory without changing either file, run

```sh
shasum -a 1 hello.ogg hello.pcm
shasum -a 256 hello.ogg hello.pcm
ffmpeg -nostdin -v error -i hello.ogg -ac 1 -ar 16000 -f s16le - | cmp - hello.pcm
```

The runner checks PCM length and SHA-1, then sends 400 ms of zeros, the
unchanged clip in frames of up to 100 ms, and 1,200 ms of zeros over
`/v1/listen` with `vad.model=silero` and partials disabled. It waits for
a matching speech start and end overlapping the clip before sending stop.
It checks ordered events per utterance, allowing interleaved results, dropped
blips and multiple spans. Padding or drops alone cannot pass. The loopback
ASR stub returns fixed text without inspecting the worker audio encoding.
The result checks event delivery and transcription plumbing. The reference
does not guarantee detection of this recording, exact offsets or a particular
number of utterances. This is a regression sample, not an ASR quality score
or proof of which detector ran internally.

## ASR process exit

The runner starts a copy of itself in a private process group. This child alone
binds the ephemeral loopback ASR port and reports it over a private Unix socket.
With partials and warm-up off, the child reads a complete marked transcription
POST. It acknowledges the upload on the control socket and waits for the runner
to observe speech_end and authorize exit. The child checks for pending TCP errors
and exits with status 73 while still holding the unanswered connection. The
runner verifies that exit status before checking the WebSocket error. It then
binds a healthy stub on the same port and checks that it receives audio.

The [Listen contract](../../docs/reference.md#websocket-get-v1listen-the-streaming-route)
names both `asr_failed` and `backend_unavailable` for recognition failures.
It leaves the choice open when a worker accepts audio and exits before replying.
This case reports the observed code and accepts only those two with a message,
retryable true and the correct utterance. It does not prescribe automatic retries,
a recovery latency target or an HTTP status for this failure.

Control I/O and the exit wait have three-second timeouts. The child stops
accepting after 25 seconds, including host startup. In-flight reads use the
existing bounded model request reader. The same group guard used for hosts
handles early failures. Failure to rebind the port fails the fixture.

## Restart and privacy evidence

The [durable-jobs guide](../../docs/subsystems/durable-jobs.md) promises resumption
at the first unfinished piece. The runner submits a synthetic WAV with a quiet
interval around 30 seconds and different PCM markers in the first and last pieces.
The stub recognizes the first piece and holds the second request open without
answering. Before sending SIGKILL the runner requires a running job, the first
transcript in both raw and text, 25–35 seconds completed and 45 seconds total.
It reaps the child, discards the held connection and starts the same command on
a fresh listener. There is no resubmission, retry call or access to job files.
Only one new recognition request is allowed. It must contain the tail marker and
exclude the first marker. Both transcripts must appear once in order, joined by
a space. This also catches replay of the completed five-second job.

The runner redirects both host streams to separate temporary files unlinked before
launch. It scans bytes after exit, including the crash, and fails on read errors
or more than 8 MiB per stream. This is a scan limit, not a disk quota during execution.
The scanner looks for the synthetic short-press and job transcripts, selected
other fixture phrases, and PCM markers in raw, contiguous hex or Base64 form.
Markers are repeated with different alignments in generated audio. The ASR stub
requires marked synthetic uploads. The public clip has no audio marker and only
its stub transcript is checked in logs. Unit tests inject leaks into both streams and check
that the failure names the stream without printing the captured content.

Empty output means no leak was observed on these streams. It cannot show how a
host logs at another verbosity. External log files, system logging, unflushed
buffers lost on crash, arbitrary transformations, fragments and unrelated
personal content are outside this check.

## Process and network bounds

Run on Unix with `sh` and normal SIGCHLD handling. Each foreground command starts
in a private session and process group with closed stdin. Normal shutdown gives
the leader up to three seconds after group SIGTERM. The crash test uses SIGKILL.
Startup and shutdown observe exits with `waitid(WNOWAIT)` so the leader's PID
stays reserved until the runner sends SIGKILL to the group, including any
surviving descendants. Only then does it reap the leader. Each reap attempt
waits up to two seconds. Drop handles early returns and never signals a reaped
group. On macOS a group signal can return EPERM for a lone exited leader.
The runner accepts that case only if the group list contains exactly that
leader and the exit has been observed. The runner cannot reap grandchildren
directly, catch descendants that leave the group or guarantee cleanup if the
runner itself is killed. Linux has no EPERM exception. A failed group signal
is reported even if the leader can already be reaped. Tests inject this error
for both live and exited leaders without changing OS permissions.

Local macOS checks and static review cannot verify Linux signal delivery,
orphan reaping or Ubuntu shell behavior. Confirm the cleanup tests and the
host run on Ubuntu before relying on the experimental job.

The `cleanup::` tests use a shell leader and a TERM-ignoring sleeper holding
a private socket. They require EOF within two seconds. The sleeper expires
after four seconds even if cleanup regresses. They also check that dropping
one host leaves an independently launched group alive.

Startup and job polls have 15-second budgets, with an in-flight request allowed
to finish. HTTP has a five-second deadline and a 4 MiB response limit. WebSocket
connections have a 15-second deadline and five-second idle timeouts. Unexpected
stub I/O failures fail the suite even if the host returns an expected error.

## Fixture assumptions and gaps

The Rust stubs serve fixed replies on POST `/v1/audio/transcriptions` and
`/v1/chat/completions`, with an empty model list on GET `/v1/models`.
They expect bounded HTTP/1.1 requests with Content-Length and close each connection.
Apart from the public speech sample, audio is synthesized in memory. These fixtures check observable results and selected
backend calls. They do not verify every forwarded sample, prompt contents, model
quality, chunked HTTP transport or a particular inference runtime. A future host
using a different worker protocol would need a fixture adapter. The truncated-body
mapping and silence call count reflect current host behavior and need agreement
before treating them as cross-host requirements. The public API does not specify
exact piece boundaries, wire encoding to workers, ASR request counts or English
join punctuation. The restart fixture assumes the subsystem guide's approximate
piece size, unchanged PCM markers, one recognition per piece and a single space
between sentences. A different worker strategy needs explicit review.

Remaining work includes

- Broader Silero speech, noise and accent coverage, deliberate dropped blips, fast ASR, partial cadence,
  additional start validation, query tokens, WebSocket origin rules, session limits,
  timeout, cancellation by disconnect and internal close 1011.
- Connection refusal, ASR process exit during HTTP dictate or a partial upload,
  text-worker death, queued-only and failed jobs
  across restart, multiple pending jobs, job cancellation, retry, long 503
  backoff, on-disk retention and power-loss durability.
- Successful dictate and idempotency, compressed uploads, streaming HTTP, typed
  endpoints, full health and capabilities, other options and warnings, respond,
  tools, speaker labels and speech output.
- Migration of remaining host tests, second-host and CI verification, performance
  baselines, real-model quality and release checks. No platform skips are encoded.
