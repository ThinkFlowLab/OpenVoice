# Translation

Status: Listen milestone, on `main`. Code: `translate` in `host/sessions/app.py`, prompts in `host/sessions/prompts/`. API: `mode: "translate"` and `POST /v1/translate` in [reference.md](../reference.md).

**Owns:** turning a transcript or typed text into another language. **Depends on:** the `mt` route ([provider-router](provider-router.md)), and for spoken self-corrections the clean-up model and guard ([asr-pipeline](asr-pipeline.md)).

- **Spoken:** `mode: "translate"` with `output_language` (the set is `prompts.LANGUAGES`; `GET /v1/capabilities` lists it). The **raw** transcript is translated, because cleaning it with the LLM first risked answering it or changing its language. Before translating, for English and Chinese speech only:
  - hesitations (`prompts.FILLER`) are dropped by a fixed rule, with no model and no added time (only English and Chinese, because "er" is a German word);
  - a spoken self-correction ("2 p.m. No, 3 p.m.", "不对，三点"; cue words in `prompts.CORRECTION`) sends the sentence through the clean-up model and its guard first (~0.2–0.3 s more), so only what was meant is translated.

  `"clean_up": false` turns both off. Replacements are applied to the source, and what they write is kept untranslated like a dictionary term (an address must not be translated). `raw` keeps what was said. About 0.2 s after recognition with Qwen3-4B.
- **Paired translation:** the Rust host's [target selector](../../host/macos-rust/src/translate.rs)
  chooses a target per utterance before clean-up and replacements. The first
  language is the fallback for uncertain speech or a third language. The same
  [pair option](../reference.md#paired-translation) works for typed text.
- **Typed or selected text:** `POST /v1/translate`, the same model and prompt without audio.
- **Model:** the clean-up LLM by default, so there is no extra memory. Any OpenAI-compatible translation model can be routed in with `OPENVOICE_MT_URL` / `OPENVOICE_MT_MODEL`; the prompt is Hy-MT2's documented one, with its terminology form for dictionary terms. On 30 real transcripts (zh, mixed → en; en → zh):

| Model, on the Mac (4-bit) | Median | Extra memory | Notes |
|---|---:|---:|---|
| Qwen3-4B-Instruct (default) | 192 ms | 0 | Literal; one meaning error (蛙泳 → "freestyle") |
| Hy-MT2-1.8B | 181 ms | 2.5 GB | Sometimes adds words |
| Hy-MT2-7B | 376 ms | 5.4 GB | Best zh → en; may finish unfinished fragments |

The Qwen3-4B row was measured again after the prompt gained its documented line breaks (between dictionary terms, and before the text): 191 ms median, the same checks passed and the same meaning error. The Hy-MT2 rows are from the earlier prompt.

- **Failure:** `text = raw` plus the warning `translate_failed` (speech), or `502 mt_failed` (`/v1/translate`).
- **Long text:** the output budget grows with the text (about 2 tokens per character), up to the model server's context (`--max-model-len` for vLLM; the host reads it from `/v1/models`). A translation the model cuts off is a failure, never returned in part, so text longer than the server's context allows fails as above. The budget does not subtract the prompt's own tokens yet, so a server that checks prompt plus output against its context may refuse text that would have fit.

## HarmonyOS target language

The configuration window saves the target language locally. A new translation
session can read the confirmed language from AppStorage when session integration
lands. See the [client settings](../../apps/harmonyos/README.md#translation-language-preferences).
