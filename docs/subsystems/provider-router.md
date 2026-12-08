# Provider Router

Status: Listen milestone, on `main`. Code: `host/router/__init__.py`.

**Owns:** which server and model serve each stage. **Used by:** [voice-sessions](voice-sessions.md), which calls the routes and probes them for `GET /v1/health`.

Each stage goes to one local OpenAI-compatible server, read from the environment so a model can be swapped without code changes:

| Stage | Settings | Default |
|---|---|---|
| `asr` | `OPENVOICE_ASR_URL`, `OPENVOICE_ASR_MODEL` | `http://127.0.0.1:8100`, Qwen/Qwen3-ASR-1.7B |
| `asr_fast` (`speed: "fast"`, live partials) | `OPENVOICE_ASR_FAST_URL`, `OPENVOICE_ASR_FAST_MODEL` | `http://127.0.0.1:8103` (the server `start_local.sh` starts), Qwen3-ASR-1.7B-4bit; `none` turns it off |
| `llm` (clean-up, respond) | `OPENVOICE_LLM_URL`, `OPENVOICE_LLM_MODEL` | `http://127.0.0.1:8101`, mlx-community/Qwen3-4B-Instruct-2507-4bit |
| `mt` (translation) | `OPENVOICE_MT_URL`, `OPENVOICE_MT_MODEL` | the `llm` route |

- **Health:** `asr` down makes the host `down`; `llm` down makes it `degraded`, because transcription still works. A separate `mt` route is probed too.
- **Local only:** model servers are called without any proxy (`trust_env=False`); only the opt-in built-in lookups go to the internet.

Every route is local; no cloud provider is wired in yet. Routing by language, capability or privacy, and per-stage cloud opt-in ([cloud-provider](cloud-provider.md)), will build on this table.
