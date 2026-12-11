# Bug sweep, December 2026

A systematic read of the whole repository for correctness, boundary, concurrency, error-handling
and resource bugs, documentation that does not match the code, and CI blind spots. Ask-first:
this report only proposes; nothing here changes behaviour, and each accepted fix would land as
its own small PR after the proposal is reviewed.

## How this was scanned

- Every module under `host/` read end to end (app, VAD, segmenter, notes index, prompts and
  guards, MCP client and example server, router, eval, worker scripts), against its tests
  (206 test functions in 7 files under `host/`) and `docs/reference.md`.
- The macOS app read end to end (`apps/macos/Sources/OpenVoice/`, all 34 files), with attention
  to the session state machines (`DictationController`, `HostListenSession`, `AgentChat`),
  process supervision (`HostSupervisor`), and the injection and permission paths.
- CI workflows, release workflow, `docs/openapi.yaml` against the served routes, and the
  subsystem docs against the code they describe.
- Suspicious spots were verified before being written down; several initial suspects turned out
  to be sound and are listed at the end so nobody re-litigates them.

## Findings

### 1. The API contract documents two warnings the host never emits (`dictionary_truncated`, `context_truncated`)

- **Symptom:** a client written against the contract waits for `dictionary_truncated` /
  `context_truncated` in `warnings`; they can never arrive. An oversized dictionary, history or
  selected text does not warn and truncate — the request is rejected with 400 `bad_request`.
- **Root cause:** the limits became hard validation (`host/sessions/options.py`: dictionary
  `max_length=500`, history `max_length=20`, `selected_text` `max_length=8000`), but the warning
  names stayed in the docs.
- **Evidence:** `docs/reference.md` (the `warnings` list) and `docs/openapi.yaml` (the
  `warnings` enum) both name them; no occurrence anywhere under `host/`, and `git log -S
  dictionary_truncated -- host/` is empty across the whole history — no version of this
  repository ever emitted them.
- **Suggested fix:** pick one: (a) drop the two values from `docs/reference.md` and the
  `openapi.yaml` enum, and document that over-limit dictionary/history/context is a 400
  `bad_request`; or (b) truncate and warn as documented. (a) matches the code and the app
  (the app pre-trims to the same limits, `Vocabulary.maxWords` / `.maxLength`).
- **Risk:** low. Docs/contract only. A contract test could pin this: `host/sessions/test_contract.py`
  already asserts served routes against the spec; it does not check schemas or enums, which is
  how this drifted.

### 2. `start_local.sh` starts an optional translation server that the host never calls

- **Symptom:** `MT_MODEL=... ./start_local.sh` loads a 5.4 GB translation model on port 8102 and
  waits for it; translation still runs on the text model (8101), so the memory and the wait buy
  nothing.
- **Root cause:** the provider router sends `mt` to the `llm` route unless `OPENVOICE_MT_URL`
  is set (`host/router/__init__.py`); nothing in `docs/subsystems/model-workers.md` (the table
  that advertises 8102) or in `docs/reference.md`'s environment table says to set
  `OPENVOICE_MT_URL=http://127.0.0.1:8102` alongside `MT_MODEL`.
- **Evidence:** `host/workers/start_local.sh` (the `MT_MODEL` branch, port 8102);
  `host/router/__init__.py` (`mt` defaults to the text-model route); the docs named above.
- **Suggested fix:** one sentence in `model-workers.md` and the `reference.md` env table; a
  printed hint from `start_local.sh` when it starts 8102 would also do.
- **Risk:** low. Docs plus an optional log line.

### 3. macOS app: a confirmation can leave the silence auto-stop disarmed, so a session stays listening

- **Symptom:** in Agent mode with Mac actions on, after the host asks for confirmation, the
  session's 8-second silence auto-stop is cancelled. If the user answers by clicking OK in the
  Agent window — or says nothing until the host's 60-second decline — no speech event follows,
  and nothing re-arms the timer: the session keeps listening (microphone streaming) until the
  user taps the hotkey or Esc.
- **Root cause:** `.confirmRequest` cancels the timer while listening
  (`apps/macos/Sources/OpenVoice/DictationController.swift`, the `.confirmRequest` case). The
  timer is re-armed only by `.speechEnd` / `.speechDropped` and by `.confirmAnswered` (`.speechStart`
  cancels it). The respond-mode `.transcript` case (which is what arrives after a
  click-answered or timed-out confirmation) does not re-arm it.
- **Suggested fix:** in the respond `.transcript` case, re-arm the silence timer when
  `status == .listening` (one line, mirroring `.confirmAnswered`).
- **Risk:** low. No data loss; the cost is an open session and a live microphone.

### 4. macOS app: `targetLanguage`'s doc comment is attached to `respondHotkey`

- **Symptom:** reading `apps/macos/Sources/OpenVoice/AppSettings.swift`, the two lines that
  document `targetLanguage` ("What Translate translates into …") sit above `respondHotkey`,
  merged into its own comment; `targetLanguage` has none.
- **Suggested fix:** move the two comment lines to `targetLanguage` (comment-only change).
- **Risk:** none. Trivial.

### 5. CI blind spot: nothing ties the documented API enum to the code

- **Symptom:** finding 1 happened because the contract test asserts served routes against
  `openapi.yaml` but not schemas or enum values, and the docs job does not read the code.
- **Suggested fix:** extend `host/sessions/test_contract.py` with a test that the spec's
  `warnings` enum equals the set of warning strings the host emits (collectable from
  `app.py`), so a future warning or doc edit cannot drift silently.
- **Risk:** low. One small test.

## Checked and found sound

Suspicions raised during the sweep that did not survive verification, kept here with the
evidence so they are not re-reported:

- `prompts.numbers()` calls `scale.lower()` on a regex group that can be unfilled — unfilled
  groups come back as `""` in `findall`, not `None`; `SCALE.get("", 1)` is 1. Verified by
  running it: `numbers("3 apples")` → `{3.0}`.
- Notes lookups are best-effort everywhere: `Index.query` wraps the embedding call in a
  2-second timeout and returns `[]` on any failure (covered by `test_embedding_down_still_answers`
  and `test_listen_embedding_down_still_transcribes`).
- The result cache (`keep`/`kept`) evicts by insertion order, which is also expiry order
  because `KEEP_SECONDS` is constant; bounded at `KEEP_MAX` however many ids arrive.
- The `pending` deduplication in `finish()` pops and sets its `Event` in a `finally` with no
  await in between; a cancelled or faulted first attempt lets the retry re-run exactly once.
- WebSocket audio frames are length-checked (`% 2`, 64 000-byte cap) and buffered to exact
  32 ms chunks; the sub-chunk tail at `stop` is scored padded but kept at its real length.
- `docx_text` bounds the unpacked XML at 64 MB (zip bomb), `note_files` never follows symbolic
  links or hidden entries, and `read_note` treats binary content as "no text".
- `Keys.auth_flow` matches route prefixes longest-first with a trailing slash, so one route's
  key cannot leak to a different server whose URL merely shares a prefix.
- The app's language list (`LanguagePreset`) is a subset of the host's `output_languages`;
  every code the app can send validates on the host.

## Process

Ask-first, per the sweep's brief: the candidate list above is the deliverable. Nothing in this
PR changes behaviour. Fixes, where confirmed, go one per PR, smallest risk first: 1a and 2 are
docs, 4 is a comment, 3 and 5 are a one-line UI fix and one small test.
