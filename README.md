# Open Voice

Agent-native voice personal agent, powered by vLLM-Omni.

Voice is the native modality, not a wrapper around a chatbot: Open Voice
listens, understands, and acts — running durable jobs, routing across
providers, and handing off across devices — while your voice preferences
and knowledge stay on your device.

Local First: voice preferences and knowledge stay on the device.
Cloud models are opt-in, per stage, chosen by the user.

## Phase 1

ASR + real-time translation. Emotional TTS and full-duplex
interruption come in later phases.

## Architecture

A local Personal Host owns voice sessions, durable jobs, provider
routing, device registry, local model workers, and storage (SQLite).
See `docs/subsystems/` for one doc per subsystem.

## Docs

- `docs/reference.md` — configuration / CLI / API reference
- `docs/integrating.md` — embed Open Voice as an input method or SDK
- `docs/subsystems/` — one doc per subsystem
- `docs/code-standards.md` — code standards

## Status

Empty skeleton. Docs layout follows yetone/magpie.
