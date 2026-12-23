"""Writes summary-parity.json: what the Python host's summary steps (host/sessions/prompts) give for a set of texts,
so the Rust host's port (src/summary.rs, src/summary/*.rs) is checked against the Python functions themselves:
hesitations removed before a summary or a translation (unfill), whether a text is long enough to summarize, the
request, the tidied answer, the numbers in a text and the guard that keeps or drops a summary.

Run from the repository root with the host's Python environment (CI's 3.12), after any change to those functions:

    python host/macos-rust/tests/fixtures/summary_parity.py

Numbers are written as text so JSON keeps them exact: an integer value as its digits, any other as Python's repr
("2.5", "inf").
"""
import json
import math
import random
from pathlib import Path

from host.sessions import prompts
from host.sessions.options import Term

OUT = Path(__file__).with_name("summary-parity.json")
rng = random.Random(318)


def number(value):
    if isinstance(value, float) and not (math.isfinite(value) and value.is_integer()):
        return repr(value)
    return str(int(value))


def mix(pieces, n, longest):
    return ["".join(rng.choice(pieces) for _ in range(rng.randint(1, longest))) for _ in range(n)]


# unfill: hesitations, their commas and the spaces and marks they leave.
fills = ["um", "Um", "UMM", "uh", "uhm", "uhhh", "ah", "Ahh", "er", "erm", "hmm", "Hm", "mm", "mmm", "m", "呃", "嗯",
         "嗯嗯", "额", "umbrella", "hum", "ümm", "mmü", "e\u0301mm", "mm\u0301", "um_", "_um", "um2", "2um", "um呃",
         "呃um", "ｕｍ", "Kmm"]
glue = [" ", "  ", "\t", "\n", ",", ", ", " ,", "，", "、", "，  ", ".", ". ", " .", "。", " 。", "!", "?", "！", "？",
        "...", ";", "-", "'"]
words = ["hello", "Hello", "world", "see you", "at three", "我们", "明天见", "OK", "42", "café", "it’s", "Er", "kommt"]
unfill_texts = [
    "", " ", "um", "Um.", "um, uh", "嗯，明天见。", "明天呃见", "Hello,", "Hello   world.", "Well , hello.",
    "Again. . Can we?", "Um, hello,", "um hello  world", "hello !", ".leading", ",leading", "tab\tword",
    "line\nnext", "Hello., um, world", "Again. Hmm. Later.", "Again.。Later.", "Again！。Later.", "ümm, hi",
    "e\u0301mm hi", "Hi, um\u3000, there", "Hi,\x1cum, there", "um\x1c\x1cok", "  ,， ok", "ok ,，、 ", "呃呃，好。",
    "Hallo, äh, morgen.", "So, um, the plan is, uh, Friday.",
]
unfill_texts += mix(fills + glue + words, 2500, 9)

# worth_summarizing: 40 words or 80 Han characters, on either side of each.
worth_texts = [" ".join(["word"] * n) for n in (39, 40, 41)] + ["字" * n for n in (79, 80, 81)]
worth_texts += ["it's " * 40, "a-b " * 20, "x_y " * 40, "café " * 40, "１ " * 40, "鿿" * 80, "〇" * 80]
worth_texts += mix(["word ", "it's ", "a,b ", "字", "，", "123 ", "é ", "_ ", "\n"], 400, 60)

# summary: the request, with and without dictionary terms and English words in Chinese.
summary_cases = []
for text in ["We meet on Friday.", "我们用 vLLM 和 Qwen3 跑 GPU 推理，vLLM 很快。", "今天的 PDF 和 API 文档。",
             "Ship the PDF API today 好", "我们在 o'clock 和 e-mail 还有 Rock'n-Roll 上讨论了很久很久很久很久的话题",
             "Ａｐｐｌｅ 和 Ｂａｎａｎａ 还有 Ｃｈｅｒｒｙ 都在", "café, naïve and résumé 都是外来词啊啊啊啊啊啊"]:
    for form in ("paragraph", "bullets"):
        for terms in ([], [Term(term="OpenVoice"), Term(term=""), Term(term="sam@example.com")]):
            summary_cases.append({"text": text, "form": form, "terms": [t.term for t in terms],
                                  "messages": prompts.summary(text, form, terms)})

# tidy: intro lines, quotes and line-end spaces.
tidy_answers = [
    "Meeting on Friday.", "  Meeting on Friday.  ", "Here is a summary:\nMeeting Friday.",
    "Here is a summary:\n\"Meeting Friday.\"", "here's the summary:\n\n“Meeting Friday.”", "以下是摘要：\n「明天见面」",
    "Sure! Here it is:\nMeeting.", "Of course: \n\nMeeting.", "Certainly, the summary follows:\nOK", "Other:\nMeeting.",
    "Here is a summary:", "Here is a summary:\n\"\"", "Here is a summary:\n\"a\"", "Here is a summary:\n\"ab\"",
    "Here is a summary:\r\nMeeting.", "Line one  \nLine two\t\nLine three", "- a  \n- b", "Here is" + "x" * 61 + ":\nY",
    "Here is" + "x" * 53 + ":\nY", "HERE IS:\nY", "ſure:\nY", "Here are:\n\n\n  Indented.", "好的：\n\n明天见。",
    "当然，下面是摘要：\n- 一\n- 二", "以下是:\n“引用”", "Here's:\n'single'", "\n\nHere is:\nX\n\n",
    # Python's re.I also matches "i" with "İ" and "ı", and "s" with "ſ".
    "Here İs:\nY", "Here ıs:\nY", "CERTAİNLY:\nY", "Certaınly:\nY", "ſURE:\nY", "Of courſe:\nY", "HERE'S:\nY",
]
tidy_answers += mix(["Here is", "Sure", "以下是", ": ", "：", "\n", "\n\n", "\r\n", " ", "\t", "\"", "“", "”",
                     "「", "」", "Meeting", "明天", "x"], 1500, 8)

# numbers: digits, separators, scales, number words, Chinese numerals and the words that only look like numbers.
number_texts = [
    "1,500 and 1500", "fifteen hundred", "一千五", "2 million", "2 billion", "two hundred and forty", "twenty-five",
    "a dozen eggs", "first and second", "eleven thirty", "five and ten", "three point five", "3.5", "3.50", "0.1",
    "half past three", "三点半", "十五万", "二零二六", "一万万", "三亿五千万", "两百", "零", "〇〇七", "十分",
    "the one I sent", "1,000,000", "1,0000", "12,345,678", ",123", "1,23", "1,2345", "a hundred", "a thousand",
    "a million", "million", "hundred and one", "one hundred one", "ninety-nine", "ninety nine", "twentieth",
    "twentieth century", "thirtieth", "100 hundred", "5 百", "5百", "5 万", "3e5", "1/2", "-3", "+3", "$3", "3%",
    "١٢٣", "１２３", "１，２３４", "𝟏𝟐", "٣.٥", "1" * 30, "1" * 400, "一" * 30, "九" * 20 + "万", "四十二",
    "四十二亿", "百", "千千", "一百零五", "一千零五十", "一万零五", "九千九百九十九万九千九百九十九", "二十五点五",
    "five thousand two hundred", "thousand", "a hundred thousand", "two thousand and twenty-six", "Seven HUNDRED",
    "I'll be there at eleven thirty", "zero", "nineteen", "nineteenth", "one-hundred", "hundred-one", "a a dozen",
    "x-ray one", "İ one", "Kelvin one", "ONE", "One.", "one,two", "one-two", "one two three", "1.5 thousand",
    "0.5 dozen", "2.5 billion", "12百", "3万", "4亿", "1.5万", "2 bİllion", "2 bıllion", "2 MİLLİON", "2 thouſand",
    "2 DOZEN", "a bİllion", "half", "HALF", "halfway", "behalf", "_half", "half_", "half2", "½", "²", "3²",
]
number_pieces = ["1", "2", "15", "1,500", "3.5", " ", ",", ".", "-", "and", "a", "one", "five", "twenty", "ninety",
                 "first", "twelfth", "hundred", "thousand", "million", "billion", "dozen", "half", "一", "二", "两",
                 "十", "百", "千", "万", "亿", "零", "半", "点", "五", "九", "年", "x", "１", "٣"]
number_texts += mix(number_pieces, 2500, 8)
number_texts += mix([p + " " for p in number_pieces], 1500, 8)

# summarized: a summary kept or dropped against its source.
sources = [
    "We need three apples for the picnic this Friday, and blankets as well.",
    "We need 3 apples for the picnic.", "There were 3 millionaires in the room.",
    "The budget is 1,500 dollars for fifteen people in 2026.", "我们明天下午三点开会，讨论一千五百块的预算。",
    "我们用 vLLM 和 Qwen3 跑 GPU 推理，vLLM 很快，大概十五万个请求。", "Meet at half past three on the first.",
    "Um, the plan for next week is to move the delivery to Friday because the supplier needs more time.",
]
candidates = [
    "", " ", "Need 3 apples.", "Need three apples.", "Need four apples.", "Need 3 million.", "Need 3 and 3.",
    "There were 3.", "Budget 1500 dollars for 15 people.", "Budget fifteen hundred for 2026.", "Budget 2 thousand.",
    "明天三点开会，预算一千五。", "明天开会。", "明天四点开会。", "推理大约 15 万个请求。", "Meet at 3:30 on the 1st.",
    "Meet at half past three.", "Delivery moves to Friday.", "Delivery moves to Friday in 2 weeks.",
    "我们明天开会", "We meet tomorrow.", "- Need 3 apples.\n- Blankets.", "x" * 200,
]
summarized_cases = [{"source": s, "candidate": c, "ok": prompts.summarized(s, c)} for s in sources for c in candidates]
for _ in range(1500):
    s, c = rng.choice(number_texts + sources), rng.choice(number_texts + candidates)
    summarized_cases.append({"source": s, "candidate": c, "ok": prompts.summarized(s, c)})

out = {
    "unfill": [{"text": t, "unfill": prompts.unfill(t)} for t in dict.fromkeys(unfill_texts)],
    "worth": [{"text": t, "worth": prompts.worth_summarizing(t)} for t in dict.fromkeys(worth_texts)],
    "summary": summary_cases,
    "tidy": [{"answer": a, "tidy": prompts.tidy(a)} for a in dict.fromkeys(tidy_answers)],
    "numbers": [{"text": t, "numbers": sorted(number(v) for v in prompts.numbers(t))}
                for t in dict.fromkeys(number_texts)],
    "summarized": summarized_cases,
}


def one_case_per_line(fixture):
    sections = []
    for key, cases in fixture.items():
        rows = ",\n".join("  " + json.dumps(case, ensure_ascii=False) for case in cases)
        sections.append(f" {json.dumps(key)}: [\n{rows}\n ]")
    return "{\n" + ",\n".join(sections) + "\n}\n"


OUT.write_text(one_case_per_line(out), encoding="utf-8")
print(f"{OUT}: " + ", ".join(f"{len(v)} {k}" for k, v in out.items()))
