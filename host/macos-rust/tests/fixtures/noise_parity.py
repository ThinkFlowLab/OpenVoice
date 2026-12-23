"""Writes noise-parity.json: what the Python host's noise filter (host/sessions/noise.py) gives for a set of
transcripts, so the Rust host's port (src/noise.rs) is checked against the Python function itself. Also writes
src/casefold.rs, the characters whose str.casefold differs from Rust's lowercase.

Run from the repository root with the host's Python (CI's 3.12), after any change to host/sessions/noise.py; it needs
no dependencies:

    PYTHONPATH=. python3.12 host/macos-rust/tests/fixtures/noise_parity.py

With --full PATH it also writes every assigned code point, alone and beside noise, to PATH for the ignored
`noise_removal_matches_python_everywhere` test (NOISE_PARITY_FULL=PATH cargo test -- --ignored).
"""
import ast
import json
import random
import sys
import unicodedata
from pathlib import Path

from host.sessions.noise import without_noise

OUT = Path(__file__).with_name("noise-parity.json")
CASEFOLD = Path(__file__).parents[2] / "src" / "casefold.rs"
TESTS = Path(__file__).parents[3] / "sessions" / "test_sessions.py"

# The Python host's own cases, read from its test's source (importing the tests needs the host's dependencies).
raws = []
for node in ast.walk(ast.parse(TESTS.read_text(encoding="utf-8"))):
    if isinstance(node, ast.FunctionDef) and node.name == "test_noise_words_and_tags_are_removed":
        rows = next(d for d in node.decorator_list if isinstance(d, ast.Call)).args[1]
        raws += [ast.literal_eval(row)[0] for row in rows.elts]
assert raws, "test_noise_words_and_tags_are_removed has no cases"
# Edge cases for each step: the word split, case folding, tags, clauses, spaces, the end mark and the capital.
raws += [
    "", " ", "\t", "...", "。", "!?", "(coughs)", "[laughs]", "（咳嗽）", "【笑声】", "(Clears throat) Hello.",
    "(coughs] Hello.", "[laughs) ok", "( coughs ) Hi.", "(  ) Hi.", "() Hi.", "(coughs", "coughs)", "((coughs)) Hi.",
    "(coughs)(laughs) Hi.", "(coughs) (please) Hi.", "(" + "cough " * 7 + ") Hi.", "(" + "cough " * 6 + ") Hi.",
    "(" + "x" * 40 + ") Hi.", "(" + "x" * 41 + ") Hi.", "(\u3000coughs\u3000) 好。", "(coughs)\n\nHi.",
    "Hi (coughs), there.", "Hi, (coughs).", "Hi. (coughs)", "(coughs) hi.", "(COUGHS) Hi.", "(coughs_) Hi.",
    "(cough2) Hi.", "(咳) 你好", "(咳咳咳) 你好", "(咳嗽声) 你好", "(阿嚏) 你好", "(啊嚏啊嚏) 你好",
    "Cough", "COUGH!", "cOuGh.", "Coughs; coughing.", "Koff koff.", "Achoo! Bless you.", "Ahem.", "Ahem ahem, hello",
    "Um", "um.", "Uh", "Uhm.", "Uhhh.", "Ummm.", "Ah.", "Ahh, ok.", "Er.", "Erm.", "Errr.", "Hm.", "Hmm.", "Mm.",
    "Mmm.", "M.", "Umh.", "Hum.", "额。", "嗯呃额。", "嗯 嗯。", "Um 嗯 uh.", "Um, cough.", "Cough, um, 嗯。",
    "Hello, cough", "Hello, cough,", "Hello; cough;", "Hello、cough、", "Hello，cough，", "Hello. Cough,",
    "Hello! Cough,", "Hello? Cough,", "Hello 。Cough，", "hello, cough,", "Hello cough", "Hello cough.",
    "Cough cough hello.", "Cough, hello.", "Cough. hello.", "cough. hello.", "Cough... Hello...", "Hi.. cough..",
    "  Cough.  Hello.  ", "Cough.\nHello.", "Hello.\tCough.", "Hello  world", "Hello \t world", "Hello\u3000\u3000world",
    "Hello\u00a0world.", "Cough.\u2003Hi.", "Cough.\x1cHi.", "Hi\x1c\x1dthere", "Hi\x85\x85there", "\u200bCough.",
    "Cough_ hello.", "cough_cough.", "Cough-cough.", "Cough's.", "Cough’s here.", "3 coughs.", "Cough 3.",
    "Café, cough.", "Éclair. Cough.", "ÉCLAIR, cough,", "über, cough", "Über. Cough.", "ß, cough,", "ẞ. Cough.",
    "ǅ, cough", "ǆ. Cough.", "Ⓐ cough, hi.", "Ⓐ. Cough.", "ǰ, cough,", "İstanbul, cough", "ﬁne. Cough.",
    "coﬀ.", "ſneeze.", "Ｃｏｕｇｈ．", "ｃｏｕｇｈ.", "Ｃough.", "COFF.", "Σ cough", "ΣΑΣ. Cough.", "Ωmega, cough,",
    "naïve, cough,", "e\u0301clair, cough", "E\u0301clair, cough", "cough\u0301.", "咳嗽一下。", "我咳嗽。", "咳。咳。",
    "咳，帮我订会议室。", "阿嚏！帮我关灯。", "啊嚏啊嚏。", "咳嗽咳嗽。", "咳咳咳咳咳。", "你好，咳嗽，", "你好，咳嗽。",
    "１２３。", "٣. Cough.", "Ⅻ. Cough.", "½, cough", "Cough. ²", "x² cough", "💡 Cough.", "Cough 💡.", "💡",
    "Cough. 💡 Hi.", "Hi 💡, cough,", "a" * 300 + ", cough,", "Cough. " * 50, ("Hi, cough. " * 30).strip(),
    "日本語、咳。", "Привет, cough.", "Привет. Cough,", "مرحبا. Cough.", "שלום, cough,", "नमस्ते, cough",
    "สวัสดี. Cough.", "Hello\r\nCough.", "Cough!!! Hello???", "Hello;;; cough;;;", "Cough？你好？", "你好！咳！",
    "aẖ", "Aẖ.", "uẖ, cough.", "ͅ, cough,", "Cough. ͅ", "(coughͅ) hi", "ǰ cough", "Ꭰ, cough,", "ᏸ. Cough.",
]
# Random mixes of the pieces above, so the steps meet each other in ways no list foresees.
pieces = ["Cough", "cough", "Um", "uh", "嗯", "咳", "咳嗽", "阿嚏", "Hello", "hi", "Book a room", "我们开会", "42",
          "(coughs)", "[laughs]", "（笑）", "(please)", "(", ")", "【", "】", ". ", ", ", "; ", "! ", "? ", "。", "，",
          "、", "；", "！", "？", " ", "  ", "\t", "\u3000", "\x1c", "é", "Σ", "ß", "_", "-", "'", "💡", "ﬀ", "ſ"]
rng = random.Random(318)
for _ in range(1500):
    raws.append("".join(rng.choice(pieces) for _ in range(rng.randint(1, 9))))
# Single characters across the code points both hosts' Unicode tables assign the same way, beside a cough.
for cp in range(0x20, 0x3000):
    c = chr(cp)
    if unicodedata.category(c) not in ("Cn", "Cs", "Co") and rng.random() < 0.08:
        raws += [f"{c}, cough,", f"Cough. {c}", f"(cough{c}) hi"]
raws = list(dict.fromkeys(raws))



def write(path, raws):
    cases = [{"raw": raw, "kept": without_noise(raw)} for raw in raws]
    path.write_text("[\n" + ",\n".join(" " + json.dumps(c, ensure_ascii=False) for c in cases) + "\n]\n",
                    encoding="utf-8")
    print(f"{path}: {len(cases)} transcripts, {sum(c['raw'] != c['kept'] for c in cases)} changed")


def assigned():
    return [chr(cp) for cp in range(sys.maxunicode + 1)
            if unicodedata.category(chr(cp)) not in ("Cn", "Cs", "Co")]


write(OUT, raws)

# Where str.casefold is not plain lowercase: Rust looks these up first.


def rust(text):
    return "".join(f"\\u{{{ord(c):x}}}" for c in text)


rows = [f"    ('{rust(c)}', \"{rust(c.casefold())}\")," for c in assigned() if c.casefold() != c.lower()]
version = f"{sys.version_info.major}.{sys.version_info.minor}, Unicode {unicodedata.unidata_version}"
CASEFOLD.write_text(f"// Generated by tests/fixtures/noise_parity.py (Python {version}): the characters whose\n"
                    "// str.casefold is not their lowercase, in code point order.\n"
                    "pub const EXCEPTIONS: &[(char, &str)] = &[\n" + "\n".join(rows) + "\n];\n", encoding="utf-8")
print(f"{CASEFOLD}: {len(rows)} characters")

if "--full" in sys.argv:
    full = []
    for c in assigned():
        full += [c, f"a{c}h", f"{c}, cough,", f"Cough. {c}", f"(cough{c}) hi", f"Hi{c}{c}there"]
    write(Path(sys.argv[sys.argv.index("--full") + 1]), full)
