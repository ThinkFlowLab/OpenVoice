# D-001: Local First

**Status:** Accepted, 2026-12-03

## Context

OpenVoice hears everything a user dictates: private messages, names, work documents. A voice tool that sends audio to
a server by default asks users to trust that server with all of it.

## Decision

No voice data or personal knowledge leaves the device unless the user opts in to a cloud provider for that stage.
Model routes default to loopback, and the host ignores environment proxy settings for model requests.

## Consequences

- Recognition, clean-up and translation must run well on a Mac: the models, the runtime (vllm-metal) and their
  download size are part of the product.
- Every off-device data path is documented in the API reference, and a cloud stage needs its own consent.
- No recordings in the repository (CI checks this), and logs carry no transcripts.

## Source

[AGENTS.md](../../AGENTS.md) since the first version of the repository; [product-definition.md](../product-definition.md).
