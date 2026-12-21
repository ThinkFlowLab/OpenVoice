# D-012: Migrate the macOS runtime to Rust

**Status:** Draft proposal; not accepted. Crate, runtime and license choices and measurements below remain open.

## Context

[#265](https://github.com/ThinkFlowLab/OpenVoice/issues/265) proposes removing Python from the macOS stack below the Swift app. HarmonyOS retains its Python host and workers. The issue review recommends this full migration (Option A), rather than retaining Python model workers indefinitely or optimizing the Python stack first.

D-011 is already assigned to Open Factory on this branch; this draft uses the next number. The shared black-box suite in [#266](https://github.com/ThinkFlowLab/OpenVoice/issues/266) and performance targets in [#264](https://github.com/ThinkFlowLab/OpenVoice/issues/264) are prerequisites, not yet satisfied by this draft.

## Proposed direction

Move the macOS host, model workers and runtimes, Mac MCP server, evaluation and release tooling to Rust or a native runtime without Python. Keep the HarmonyOS implementation in Python. Both hosts serve the contract in `docs/reference.md` and `docs/openapi.yaml`; a change to that API must update both hosts or explicitly identify the follow-up. Contract tests exercise both without importing either implementation.

Preserve the OpenAI-compatible worker boundary, including models, transcription, chat, embeddings and speech where supported. The decision must explicitly account for each model offered by the app, including the optional translation and notes embedding models, and for Labs speech. A model may be retained, migrated or dropped only with its reason and compatibility impact recorded.

## Optional workers in #265

### Documented behavior

- [Notes](../reference.md#notes-folders) is off by default. With `OPENVOICE_NOTES`, the [local pooling worker](../subsystems/model-workers.md) serves `Qwen/Qwen3-Embedding-0.6B` on loopback port 8106 by default. Respond retrieves passages and eligible listening sessions learn terms after a final. A failed or slow lookup must let answers continue without notes after at most two seconds.
- [Labs speech output](../subsystems/tts-director.md#speech-output-labs) requires `OPENVOICE_LABS=1` and a configured `OPENVOICE_TTS_URL`. Preserve `POST /v1/speak` (otherwise `409 speak_off`) and compatibility with an external `POST /v1/audio/speech` server. The [API](../reference.md#post-v1speak-labs) promises one complete WAV or an error. This scope requires no new local Mac TTS engine.
- [Off-device TTS](../reference.md#post-v1speak-labs) requires stage-specific opt-in. The [client writing the settings](../subsystems/cloud-provider.md#consent) must disclose the text sent and the destination, and ask again if the server changes. The host trusts those settings.

### Current implementation observations

- The [Mac supervisor](../../apps/macos/Sources/OpenVoice/HostSupervisor.swift#L237-L249) launches the downloaded Notes model offline with a 2,048-token limit and 512 MiB allocated to the KV cache. Total worker memory can be higher.
- For worker readiness, [Swift](../../apps/macos/Sources/OpenVoice/HostSupervisor.swift#L781-L790) accepts HTTP 200 from `GET /v1/models`. [Python host health](../../host/sessions/app.py#L399-L415) also checks that `data[].id` includes the configured model ID.
- When a [newly launched Notes worker becomes ready](../../apps/macos/Sources/OpenVoice/HostSupervisor.swift#L332-L340), Swift [awaits a best-effort reindex request](../../apps/macos/Sources/OpenVoice/NotesAndTools.swift#L198-L204). [HTTP 202](../../host/sessions/app.py#L896-L901) acknowledges the request. The [scan runs asynchronously](../../host/sessions/app.py#L242-L253). [Adopting a kept worker](../../apps/macos/Sources/OpenVoice/HostSupervisor.swift#L292-L302) skips that request.
- [Python](../../host/sessions/app.py#L230-L233) sends `model` and a string array `input` via `POST /v1/embeddings`, sorting `data[].embedding` by `index`. [Indexing and retrieval](../../host/sessions/notes.py#L385-L422) use heading plus text, [batches of 32 and an instruction-prefixed query](../../host/sessions/notes.py#L225-L228), and normalized float32 vectors.
- The [router](../../host/router/__init__.py#L68-L73) defaults to `Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice` when enabled. The [Python adapter](../../host/sessions/speech.py#L41-L70) sends `model`, `input`, `response_format: wav`, optional voice and mapped language. It accepts HTTP 200 with identity encoding and checks WAV structure within 120 seconds and 32 MiB. The [host](../../host/sessions/app.py#L779-L801) maps flagged truncation to 413, bad replies to 502 and transport failures or timeouts to 503.
- [WAV structure checks](../../host/sessions/speech.py#L21-L38) cannot prove that synthesis covered all the text. Without `X-Audio-Truncated: true`, a valid but cut-off clip [can return HTTP 200](../reference.md#post-v1speak-labs).

### Evidence still needed

- Resolve whether off-device embedding is allowed and how stage-specific consent would be enforced before sending passages or queries. The [router](../../host/router/__init__.py#L48-L73) accepts URL overrides while the [knowledge base](../subsystems/knowledge-base.md#notes-folders) describes local indexing.
- Verify how clients enforce the documented TTS opt-in on initial configuration and server changes.
- Python [keys index reuse by model ID](../../host/sessions/notes.py#L319-L331). Keeping that ID after conversion cannot establish that vector geometry or [retrieval scores and rankings](../../host/sessions/notes.py#L403-L411) remain compatible with stored vectors.
- Investigation leads only. [Qwen embedding GGUF](https://huggingface.co/Qwen/Qwen3-Embedding-0.6B-GGUF) documents llama.cpp last-token pooling. [MLX Audio Swift](https://github.com/Neywa-Labs/mlx-audio-swift) lists Qwen3-TTS family support. Both [llama.cpp](https://github.com/ggml-org/llama.cpp) and MLX Audio Swift report MIT and the GGUF and [CustomVoice](https://huggingface.co/Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice) cards report Apache-2.0. Verify exact artifacts, conversions, dependency licenses, integration, retrieval ranking and [index reuse](../../host/sessions/notes.py#L317-L333). For any proposed synthesis change, check voice and language fidelity, short numbers and truncation.
- Extend #266 with synthetic loopback stubs for both hosts. Cover disabled gates, capabilities, [model ID health](../../host/sessions/app.py#L399-L435), shuffled and malformed vectors, reindex and timeout fallback, speech request mapping, whole and truncated WAVs, limits and error codes. Reconcile `409 notes_off` with the [error enum](../openapi.yaml#L536-L542). Separately exercise the [Mac supervisor](../../apps/macos/Sources/OpenVoice/HostSupervisor.swift#L286-L386) with fake workers for missing weights, occupied ports, wrong IDs, readiness, reindex, restart limits, disable, [quit and adoption](../../apps/macos/Sources/OpenVoice/HostSupervisor.swift#L163-L201).

## Evidence needed before acceptance

- Name the version and license of each selected crate and native dependency for server, client, serialization, audio/VAD, storage, tooling and distribution; verify transitive and model licenses.
- Measure candidate native inference runtimes and formats for each model on the reference 16 GB Apple-silicon Mac. Record hardware, OS, model revision, fixtures, cold/warm sample counts, latency, memory and accuracy; do not infer a winner from a server starting successfully.
- Resolve the #264 targets and baseline, #266 coverage and quality-fixture licensing/judge policy, and a reproducible runner. Identify missing models, endpoints and deliberate platform differences.
- Define macOS build, signing, verification and release-gate replacements; clarify that HarmonyOS tests and unrelated repository tooling may still use Python.

## Switch and consequences

Keep the existing macOS Python stack until the Rust host passes the complete #266 suite and native workers meet the agreed #264 performance and quality bars. Switch the app only after those checks; retain a rollback path and remove macOS Python bundling one release later. Verify the shipped app, build and release jobs start no Python process or runtime. This introduces two host implementations and ongoing parity and dependency-maintenance costs.

## Source

- [#265: macOS Rust migration](https://github.com/ThinkFlowLab/OpenVoice/issues/265)
- [#266: cross-host contract and regression suite](https://github.com/ThinkFlowLab/OpenVoice/issues/266)
- [#264: macOS performance targets](https://github.com/ThinkFlowLab/OpenVoice/issues/264)
- [#307: CI/CD rollout, macOS first](https://github.com/ThinkFlowLab/OpenVoice/issues/307) (proposed)
- [Model workers](../subsystems/model-workers.md) (current layout, not a migration decision)

## Runtime candidates (not selected)

[llama.cpp](https://github.com/ggml-org/llama.cpp/blob/master/LICENSE) and [MLX Swift](https://github.com/ml-explore/mlx-swift/blob/main/LICENSE) report MIT at the repository level (checked 2026-12-20). This is not a transitive or model-license audit. Neither is selected: verify pinned versions, model and endpoint coverage, integration, quality, latency and memory before acceptance. Source references to Qwen3-ASR do not establish macOS parity.

For exploration only, the [ggml-org Qwen3-ASR GGUF model card](https://huggingface.co/ggml-org/Qwen3-ASR-1.7B-GGUF) reports Apache-2.0 and requires a llama.cpp build including [PR #32571](https://github.com/ggml-org/llama.cpp/pull/32571). The PR was merged; source tag v1.2.0 is ahead of the merge. The Q8 weights and matching audio projector total about 2.5 GB. This is a candidate, not evidence of full endpoint compatibility or acceptance-quality performance.

Exploratory smoke (2026-12-20, macOS 27.3, 32 GiB): Homebrew `llama-server` 1.2.0 (build 13368, commit `7b923e60a`) loaded the Q8_0 weights and matching mmproj from model revision `3b2c29585c2180452ccb14d3b6b58127f352400d`; their SHA-256s matched the revision's LFS pointers. With `-c 2048 --parallel 1` on loopback, `/health` returned 200. One 3.244 s synthetic English phrase generated by macOS `say` and converted to 16 kHz mono WAV returned HTTP 200 from `/v1/audio/transcriptions` in 0.614 s: “OpenVoice is testing speech recognition on this Mac.” (source: “Open Voice is testing speech recognition on this Mac.”). The server warned that audio input is experimental and quality may be reduced. This single synthetic result is not a #264 benchmark, real-audio quality result, realtime or cross-host parity, license audit, or runtime selection; representative fixtures, reference hardware, repeated measurements and the rest of the endpoints remain open.

In a separate exploratory probe, the local agent reused one synthetic English clip on the 32 GiB Mac with `llama-server` 1.2.0. No independent rerun was performed. By default, `/v1/models` listed the GGUF path. `--alias Qwen/Qwen3-ASR-1.7B` exposed the ID the host expects, but a wrong `model` still returned 200 where the Python worker returns 404.

Unlike the Python worker, the server omitted `language` even with an explicit hint. Hints including `en-US` and `zh` produced no observable change in the rendered prompt or transcript. The dictionary `prompt` reached the system message and changed “OpenVoice” to “Open Voice” without producing either suggested spelling. Dictionary accuracy and multilingual quality remain unverified.

A read-only review of the tagged `soniqo/speech-swift` v0.0.30 manifest found multiple dependencies. ASR support remains unverified. No runtime or converted weights were installed for this candidate.

Text-model lead (not selected): the [Qwen3-4B-Instruct-2507 model card](https://huggingface.co/Qwen/Qwen3-4B-Instruct-2507) labels the upstream BF16 model Apache-2.0 and lists llama.cpp and MLX-LM among local Qwen3 applications. The [mlx-swift-lm integration test helper](https://github.com/ml-explore/mlx-swift-lm/blob/dd9d655/Libraries/IntegrationTestHelpers/IntegrationTestHelpers.swift#L244) names `mlx-community/Qwen3-4B-Instruct-2507-4bit`. The license for the 4-bit conversion still needs review.

On 2026-12-20, an isolated Swift debug executable on macOS 27.3 (Apple M6, 32 GiB) loaded the cached `mlx-community/Qwen3-4B-Instruct-2507-4bit` revision `50d427756c6b1b2fe0c0a10f67fbda1fc8e82c1b` with `mlx-swift-lm` 3.33.0. The inference sandbox denied network access and writes to the Hugging Face cache. The tokenizer and chat template handled only the synthetic prompt “Hello”. Greedy generation capped at eight tokens printed “Hello! How can I assist you today”. An independent source review and rerun confirmed the result.

This smoke demonstrates local generation for one fixed input. General tokenization, app and Rust host integration, tool behavior, quality and performance parity remain unverified. The 32 GiB Mac differs from the #264 reference machine. Runtime selection and all acceptance gates remain open.

## Host crate candidates (not selected)

Registry metadata checked 2026-12-20: [axum 0.8.9](https://crates.io/crates/axum) (HTTP routing, MIT, MSRV 1.80), [tokio 1.54.2](https://crates.io/crates/tokio) (async runtime, MIT, MSRV 1.85), and [reqwest 0.13.5](https://crates.io/crates/reqwest) (HTTP client, MIT OR Apache-2.0, MSRV 1.85) are candidates for evaluation, not selections.

[ort 2.0.0-rc.15](https://crates.io/crates/ort) is a release-candidate Rust wrapper for ONNX Runtime 1.31 (MIT OR Apache-2.0, MSRV 1.92). It is a possible Silero VAD integration, not proof of parity. Compare it with the existing native scorer; establish the native runtime version, linking and distribution strategy, model and transitive licenses, offline build behavior, and macOS contract and performance results before selection. The registry metadata alone does not audit any dependency graph or choose features, TLS, storage, audio, tooling, or release dependencies.