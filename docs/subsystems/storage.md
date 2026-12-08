# Storage

Status: Listen milestone. On `main` the host stores nothing on disk; `host/storage/` is empty. The SQLite memory, job state and audio files this subsystem will own are not built yet.

**Owns (planned):** host-owned storage: SQLite memory, job state and audio files, in layers the user controls. **Today** the host follows principle 4 in [reference.md](../reference.md): no audio or text is kept after the response.

What the host does hold today lives in memory only, is bounded, and is gone on restart:

| What | Where | How long |
|---|---|---|
| Finished results, by `request_id`, so a client can retry safely | `app.py`, `keep` / `kept` | 10 minutes, at most 1,000 (`KEEP_SECONDS`, `KEEP_MAX`) |
| A listening session's conversation (respond mode) | `/v1/listen` | the life of the socket, the last 20 turns |
| Actions waiting for the user's yes or no | `confirmations` | until answered, or 60 s |
| Each model server's context length | `contexts` | the life of the process |

The client keeps an utterance's audio for retry (reference.md, `/v1/listen`); the host does not. The one file the host reads, the bundled Silero VAD model, is read-only (`host/sessions/models/`). Logs hold names, sizes, timings and error types, never content.

Anything that starts writing to disk (history, minutes, the [knowledge base](knowledge-base.md), [durable jobs](durable-jobs.md)) belongs here, opt-in, and must update this page.
