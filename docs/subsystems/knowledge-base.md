# Knowledge Base

Status: Listen milestone, partly on `main`. The personal lexicon exists as per-request lists the client sends; the local index and retrieval are not built yet. Code: `host/sessions/options.py` (`Term`, `Replacement`), `host/sessions/prompts/`.

**Owns:** the personal lexicon (recognizer hotwords and LLM glossary) and, later, the local knowledge base: indexing local notes, documents and approved minutes with embeddings, and retrieving context for the LLM. Everything stays on the device.

## Lexicon today

The client owns the lists and sends them with each request; the host keeps none of them ([storage](storage.md)). Fields and limits are in [reference.md](../reference.md) (`DictateOptions`).

- **`dictionary`** (terms with optional aliases, up to 500): goes into the recognizer's context prompt; the clean-up model replaces an alias with its term's exact spelling, and the guard does not count that as a change; translation keeps the terms as spelled (Hy-MT2's terminology prompt).
- **`replacements`** (say → write, up to 500): personal shortcuts ("btw" → "by the way"), applied by a fixed rule after clean-up, and before translation with the written text kept untranslated. Not used in respond mode.

## Not built yet

The local index, embeddings and retrieval, and any lexicon stored on the host. When they land, the index is written under [storage](storage.md) and its content never leaves the device unless the user opts in per stage ([cloud-provider](cloud-provider.md)).
