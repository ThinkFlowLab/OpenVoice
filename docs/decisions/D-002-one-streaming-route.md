# D-002: One streaming route, `/v1/listen`

**Status:** Accepted, 2026-12-07

## Context

The first host had two streaming WebSocket routes, `/v1/dictate/stream` and `/v1/listen`, and neither was documented.
The macOS client already used `/v1/listen`. Two streaming contracts would let clients diverge for good.

## Decision

Audio streams to the host only over the `/v1/listen` WebSocket. New streaming needs extend it instead of adding a
route: push-to-talk, for example, is its `vad: {"model": "off"}` option. `POST /v1/dictate` and `/v1/jobs` stay for
recordings that aren't streamed.

## Consequences

- One contract to document and test: `host/sessions/test_contract.py` fails if another WebSocket appears.
- New features (partials, speaker labels, modes) are options and events on `/v1/listen`.

## Source

[#47](https://github.com/ThinkFlowLab/OpenVoice/issues/47); the rule in [AGENTS.md](../../AGENTS.md).
