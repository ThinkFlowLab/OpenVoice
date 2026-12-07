# Translation

Status: Listen milestone, arriving in the host PRs split from #3 (see [reference.md](../reference.md)).

- **Spoken:** `mode: "translate"` with `output_language` (35 languages; see `GET /v1/capabilities`). The **raw** transcript is translated, because cleaning it with the LLM first risked answering or changing the language. Only hesitations (um, uh, ah, er, hmm, 呃, 嗯) are dropped first, by a fixed rule with no model and no added time. A spoken self-correction ("2 p.m. No, 3 p.m.", "不对，三点") is the exception: a correction word anywhere, with or without punctuation ("no", "sorry", "I mean", "actually", "wait", "make it", "rather", "不对", "不是", "哦不", "说错"…), sends the sentence through the clean-up model and its guard first (~0.2–0.3 s more), so only the corrected version is translated. `"clean_up": false` turns both off. `raw` keeps what was said. About 0.2 s after recognition with Qwen3-4B.
- **Typed or selected text:** `POST /v1/translate`.
- **Model:** the clean-up LLM by default, so there is no extra memory. Any OpenAI-compatible translation model can be routed in with `OPENVOICE_MT_URL` / `OPENVOICE_MT_MODEL`; the prompt is Hy-MT2's documented one, with its terminology form for dictionary terms. On 30 real transcripts (zh, mixed → en; en → zh):

| Model, on the Mac (4-bit) | Median | Extra memory | Notes |
|---|---:|---:|---|
| Qwen3-4B-Instruct (default) | 192 ms | 0 | Literal; one meaning error (蛙泳 → "freestyle") |
| Hy-MT2-1.8B | 181 ms | 2.5 GB | Sometimes adds words |
| Hy-MT2-7B | 376 ms | 5.4 GB | Best zh → en; may finish unfinished fragments |

- **Failure:** `text = raw` plus the warning `translate_failed` (speech), or `502 mt_failed` (`/v1/translate`).
