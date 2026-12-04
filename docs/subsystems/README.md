# Subsystems

**English** · [简体中文](README.zh-CN.md)

One doc per subsystem, grouped by the layers in the [architecture overview](../architecture-overview.svg). “Release” is the version where each one first ships.

## Endpoints

| Doc | Covers | Release |
| --- | --- | --- |
| [Voice Sessions](voice-sessions.md) | Capture, interrupt, return results | v0.1 |
| [Paired Executor](paired-executor.md) | Scoped actions on a paired device | v1.0 |

## Personal Host · voice processing

| Doc | Covers | Release |
| --- | --- | --- |
| [ASR Pipeline](asr-pipeline.md) | Recognize, clean up, insert | v0.1 |
| [Speaker Labels](speaker-labels.md) | Diarization and voiceprint enrolment | v0.2 |
| [TTS Director](tts-director.md) | Expressive TTS with an LLM director | v0.3 |
| [Full-Duplex](full-duplex.md) | Barge-in, rewind, resume | v1.0 |

## Personal Host · context & memory

| Doc | Covers | Release |
| --- | --- | --- |
| [Knowledge Base](knowledge-base.md) | Lexicon, local index and retrieval | v0.1 |
| [Storage](storage.md) | SQLite memory, job state, audio files | v0.1 |

## Personal Host · agent orchestration

| Doc | Covers | Release |
| --- | --- | --- |
| [Translation](translation.md) | Real-time translation | v0.1 |
| [MCP Tools](mcp-tools.md) | MCP tools that ask before acting | v0.1 |
| [Durable Jobs](durable-jobs.md) | Queue, resume, cancel | v0.1 |
| [Provider Router](provider-router.md) | Local or cloud, per-stage consent | v0.1 |
| [Device Registry](device-registry.md) | Pairing, grants, revocation | v1.0 |

## Inference

| Doc | Covers | Release |
| --- | --- | --- |
| [Model Workers](model-workers.md) | ASR, LLM, TTS and vision workers | v0.1 |
| [Cloud Provider](cloud-provider.md) | Optional cloud, selected content only | v0.1 |

The end-to-end design for handoff is in [cross-device-handoff](../cross-device-handoff.md) (v1.0).
