"""Writes polish-parity.json: what the Python host's clean-up gate, guard and request give for a set of transcripts,
so the Rust host's port (src/polish.rs) is checked against the Python functions themselves.

Run from the repository root with the host's Python environment, after any change to host/sessions/prompts:

    python host/macos-rust/tests/fixtures/polish_parity.py
"""
import inspect
import json
from difflib import SequenceMatcher
from pathlib import Path

from host.sessions import prompts
from host.sessions.options import Options, Term
from host.sessions.prompts import test_prompts

OUT = Path(__file__).with_name("polish-parity.json")
CASES = Path(__file__).parents[3] / "eval" / "cases.jsonl"


def parametrized(test):
    """The parameter rows of one of test_prompts' parametrized tests."""
    for mark in getattr(test, "pytestmark", []):
        if mark.name == "parametrize":
            return [row if isinstance(row, tuple) else (row,) for row in mark.args[1]]
    return []


raws = []
pairs = []  # (raw, candidate)
for name, test in inspect.getmembers(test_prompts, inspect.isfunction):
    if name in ("test_questions_remain_dictation",):
        for raw, clean, answer in parametrized(test):
            raws.append(raw)
            pairs += [(raw, clean), (raw, answer)]
    elif name in ("test_guard_lets_a_correction_delete_but_not_add", "test_guard_lets_repeats_go"):
        for raw, edit, _ in parametrized(test):
            raws.append(raw)
            pairs.append((raw, edit))
    elif name in ("test_the_gate_sends_what_needs_fixing", "test_self_correction_cue",
                  "test_literal_drops_fillers_the_last_full_stop_and_the_added_capital"):
        raws += [row[0] for row in parametrized(test)]
for line in CASES.read_text(encoding="utf-8").splitlines():
    case = json.loads(line)
    if case.get("kind") == "polish":
        raws.append(case["raw"])
# Edge cases for the hand-written matchers: word boundaries, case, repeats, Chinese cues, punctuation.
raws += [
    "Ummm, okay.", "The umbrella is red.", "hmm", "Hmmm, let me think.", "Uhh I forgot.", "ahh right", "Ermm no.",
    "You know what I mean?", "youknow", "I meant it.", "The the cat.", "THE the cat.", "go now go now", "I don't, I don't",
    "a b, a b c", "x_y x_y", "co-op co-op", "我们我们去", "的的确确", "专业，专业课", "我这个，我这个车",
    "就是很多人", "他说，就是这样", "这就是答案", "那个", "说错了", "我是说明天", "不，不是这个", "不 去",
    "No.", "Nope, never mind.", "I can't do it.", "It isn't ready", "Nothing works.", "别走", "没事",
    "Wait for me.", "Make it so.", "Scratch that idea.", "instead of tea", "rather good", "sorry!",
    "Ｈｅｌｌｏ　ｗｏｒｌｄ", "Ｗｈａｔ？", "naïve café", "Straße", "it’s fine", "2 p.m. no 3 p.m.", "at 5 a.m.",
    "Who knows.", "So, what now", "Well um do you know", "um so is it", "Does it work", "doesn't matter", "吗", "你好吗",
    "什么时候", "如何做", "是不是你", "Why?", "", "   ", "...", "42", "Testing 1 2 3.", "I I I think so.",
    "here here here", "very very", "妈妈来了", "谢谢你", "um um hi there", "x" * 30,
]
raws = list(dict.fromkeys(raws))

for raw in raws:
    pairs += [(raw, raw), (raw, prompts.unfill(raw)), (raw, raw.upper()), (raw, raw + " Yes, I can."),
              (raw, " ".join(raw.split()[: max(1, len(raw.split()) // 2)])), (raw, raw.rstrip(".?!。？！") + "?"),
              (raw, "")]
pairs = list(dict.fromkeys(pairs))

dictionaries = [
    [],
    [Term(term="OpenVoice", aliases=["open voice"]), Term(term="Qwen3", aliases=["qwen 3", "Q3"])],
]
alias_pairs = [
    ("what is open voice", "What is OpenVoice?"),
    ("call open voice now", "Call OpenVoice now."),
    ("um we run qwen 3 here", "We run Qwen3 here."),
    ("Open Voice and Q3", "OpenVoice and Qwen3."),
    ("um open voice", "Open voice."),
]

ratio_cases = []
for raw, candidate in pairs[:150]:
    a, b = prompts.words(raw), prompts.words(candidate)
    ratio_cases.append([a, b, SequenceMatcher(None, a, b).ratio()])
# Long lists, to exercise the autojunk heuristic (n >= 200).
long_a = ("the cat sat on the mat and the dog ran to the park " * 20).split()
long_b = ("the cat sat on a mat and a dog ran to the big park " * 20).split()
ratio_cases += [[long_a, long_b, SequenceMatcher(None, long_a, long_b).ratio()],
                [long_b, long_a, SequenceMatcher(None, long_b, long_a).ratio()],
                [long_a[:150], long_b, SequenceMatcher(None, long_a[:150], long_b).ratio()]]


def flow_options(given):
    """The options the clean-up model sees, as app.py's process() derives them for polish."""
    opts = Options(**given)
    if "style" not in opts.model_fields_set:
        style = prompts.style_for(opts.context, None)
        if style not in ("literal", opts.style):
            opts = opts.model_copy(update={"style": style})
    return opts


message_options = [
    {},
    {"mode": "polish", "language": "auto", "speed": "accurate"},
    {"context": {"app_id": "com.apple.mail"}},
    {"context": {"app_id": "com.tinyspeck.slackmacgap", "field_kind": "other"}},
    {"context": {"app_id": "com.example.notes", "field_kind": "document"}},
    {"dictionary": [{"term": "OpenVoice", "aliases": ["open voice"]}, {"term": "vLLM"}], "context": {"app_id": "x"}},
    {"dictionary": []},
    {"context": {"app_id": "com.apple.mail", "text_before": "Hi \"Sam\",\n\tthanks\u0001", "url_host": "mail.example"}},
]
messages = []
for raw in ["Um, so I think we should, uh, move the meeting to Thursday.", "呃，我们明天开会。", "我想做 robotics 相关的事情",
            "say \"hi\" \\ there\n"]:
    for given in message_options:
        messages.append({"raw": raw, "options": given, "messages": prompts.messages(raw, flow_options(given))})

# Translation (translate mode): the prompt for every target, with and without terms, and the hesitations
# removed before it.
translation = []
for i, target in enumerate(sorted(prompts.LANGUAGES)):
    terms = [Term(term="OpenVoice"), Term(term=""), Term(term="sam@example.com")] if i % 2 else []
    text = ["See you at three.", "我们明天开会。", 'say "hi" \\ now\n'][i % 3]
    translation.append({"text": text, "target": target, "terms": [t.term for t in terms],
                        "messages": prompts.translation(text, target, terms)})

out = {
    "languages": sorted(prompts.LANGUAGES),
    "translation": translation,
    "unfill": [{"text": r, "unfill": prompts.unfill(r)} for r in raws],
    "gate": [{"raw": r, "needs_polish": prompts.needs_polish(r, Options()), "corrected": prompts.corrected(r),
              "chinese": prompts.chinese(r), "words": prompts.words(r), "tokens": prompts.tokens(r)} for r in raws],
    "gate_dictionary": [{"raw": r, "needs_polish": prompts.needs_polish(r, Options(dictionary=dictionaries[1]))}
                        for r, _ in alias_pairs],
    "accept": [{"raw": r, "candidate": c, "ok": prompts.accepted(r, c)} for r, c in pairs],
    "accept_dictionary": [{"raw": r, "candidate": c, "ok": prompts.accepted(r, c, dictionaries[1])}
                          for r, c in alias_pairs],
    "dictionary": [t.model_dump() for t in dictionaries[1]],
    "ratio": ratio_cases,
    "messages": messages,
}


def one_case_per_line(fixture):
    """The fixture as JSON with one case per line, so a change shows as the cases it changes."""
    sections = []
    for key, cases in fixture.items():
        rows = ",\n".join("  " + json.dumps(case, ensure_ascii=False) for case in cases)
        sections.append(f" {json.dumps(key)}: [\n{rows}\n ]")
    return "{\n" + ",\n".join(sections) + "\n}\n"


OUT.write_text(one_case_per_line(out), encoding="utf-8")
print(f"{OUT}: {len(raws)} transcripts, {len(pairs)} edits, {len(messages)} requests")
