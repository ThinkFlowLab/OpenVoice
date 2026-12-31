# Speaker Labels

Status: Listen milestone (meetings). An early version is on `main` behind Labs (`OPENVOICE_LABS=1`, off by default). Code: `host/sessions/diarizer.py`, and `host/macos-rust/src/diarizer.rs` in the Rust host. API: the speaker fields of `/v1/listen` in [reference.md](../reference.md). Setup: "Labs: speaker labels" in [host/README.md](../../host/README.md).

**Owns:** telling speakers apart in a listening session. **Depends on:** [voice-sessions](voice-sessions.md), which feeds it the session's audio and attaches each label to its utterance.

## Today (Labs)

- **Model:** Nemotron-3-Diarization (Q8 GGUF, SHA-256 checked) through the NeMo-Speech.cpp C library. Neither is bundled or in `requirements.txt`; without them `speakers: true` gets `400 unsupported_option`.
- **Streaming:** the diarizer hears all of the session's audio in one stream, on its own thread (the C stream is single-threaded), and labels each utterance by its time span. Speakers are `S1`–`S8` in order of appearance; `also` names anyone who spoke over them.
- **Never delays or drops a transcript:** an utterance waits for its label at most 1.5 s, the measured lag plus one model step; a late or failed label is left out. Labelling jobs across sessions are capped at the session limit.
- **Respond mode:** the model sees `[Speaker S1] …` so it can keep track of who said what; `raw` and `text` stay untagged.

## Rules

- Labels are advisory: for display, notes and the conversation. They never authorise an action ([mcp-tools](mcp-tools.md)).
- No voiceprints are stored ([storage](storage.md)): labels are per session.

## Not built yet

Opt-in voiceprint enrolment (names instead of `S1`), and turning on by default when meetings work in Listen starts.
