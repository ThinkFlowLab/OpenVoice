"""Writes notes-parity.json: what the Python host's notes module (host/sessions/notes.py) gives for settings files,
passages, terms, spoken aliases, decoding, Word and PDF files and the term list, so the Rust host's port
(src/notes.rs) is checked against the Python functions themselves.

Run from the repository root with the host's Python (CI's 3.12) and the host's requirements, after any change to
host/sessions/notes.py:

    PYTHONPATH=. python3.12 host/macos-rust/tests/fixtures/notes_parity.py
"""
import io
import json
import random
import tempfile
import zipfile
import zlib
from datetime import datetime
from pathlib import Path
from types import SimpleNamespace

import numpy as np
from pypdf import PdfWriter

from host.sessions import notes, prompts
from host.sessions.notes import (Hit, Index, Settings, dictation_terms, noted_key, passages, read_note, spoken, terms,
                                 worth_looking_up)


OUT = Path(__file__).with_name("notes-parity.json")
rng = random.Random(318)

# Settings files: pydantic's strict rules, defaults and limits.
F = '"folders":["~/n"]'
settings = [
    "", "{}", "[]", "null", '{"folders":[]}', "{oops", '{"folders":["~/n"], "colour":"blue"}', "{" + F + "}",
    "{" + F + "} x", "\ufeff{" + F + "}", '{"folders":[""]}', '{"folders":["' + "x" * 4096 + '"]}',
    '{"folders":["' + "x" * 4097 + '"]}', '{"folders":["' + "汉" * 4096 + '"]}', '{"folders":' + json.dumps(["a"] * 20) + "}",
    '{"folders":' + json.dumps(["a"] * 21) + "}", '{"folders":"~/n"}', '{"folders":[1]}', '{"folders":null}',
    '{"folders":["a"],"folders":["b"]}', '{"folders":["\\ud800"]}', '{"folders":["\\u00e9"]}',
]
for key, values in {
    "extensions": ['[".md"]', '[".MD"]', '[".m-d"]', '[".md\\n"]', '["md"]', '[".abcdefghij"]', '[".abcdefghijk"]',
                   '[]', '[".md",".md"]', json.dumps([".a"] * 20), json.dumps([".a"] * 21), '[".é"]', '[".٣"]'],
    "max_file_kb": ["1", "0", "102400", "102401", "5.0", "5e0", "-0", "true", '"5"', "null",
                    "100000000000000000000000", "-1"],
    "max_files": ["1", "0", "100000", "100001", "2.5"],
    "min_score": ["0", "1", "0.5", "1.0000001", "-0.0", "-1e-300", "true", '"0.5"', "NaN", "1e400",
                  "0.45000000000000001"],
    "rescan_minutes": ["0.5", "0.49", "1440", "1440.0001", "1", "Infinity"],
    "use_for": ["{}", '{"answers":false}', '{"dictation":false,"answers":true}', '{"answers":0}', '{"other":true}',
                "null", "[]"],
    "exclude_terms": ["[]", '["a"]', '[""]', json.dumps(["x" * 100]), json.dumps(["x" * 101]), json.dumps(["a"] * 500),
                      json.dumps(["a"] * 501), "[1]"],
    "extra_terms": ['["WorkSwarm"]', '["' + "汉" * 100 + '"]', '["' + "汉" * 101 + '"]', "null"],
}.items():
    settings += ["{" + F + f',"{key}":{v}' + "}" for v in values]


def dump(s):
    return None if s is None else s.model_dump()


def parse(text):
    try:
        return Settings.model_validate_json(text)
    except Exception:
        return None


# Passages: the Python tests' own texts, then each rule's edges, then random notes.
texts = [
    "# Launch\n\nWe ship on Monday.\n\nSam owns the demo.\n\n## Budget\n\n" + "Costs rise. " * 120, "", "no heading here",
    "x" * 2000, "# Launch plan\n\nSam tests the installer on Tuesday.\n\n## 发布\n\n周四上午十点发布。",
    "#title", "# ", "#  Title  ##  ", "####### seven", "###### six", "#\tTab", "# a # b #", "#\u3000全角", "# x\x1f",
    "a\r\nb\rc\n\nd", "a\x0bb\x0cc\x1cd\x1de\x1ef\x85g\u2028h\u2029i", "  indented  \n\t\ttabs\t\n", "a\n \n\u3000\nb",
    "# " + "h" * 300, "One. Two! Three? 四。五！六？", "word " * 400, ("A sentence. " * 70) + "x" * 900,
    "。" * 900, "a.b.c" * 300, "Hi.\u3000" * 300, ". " * 500, "x" * 799 + ". " + "y" * 10,
    ("p" * 399 + "\n\n") * 5, ("p" * 398 + "\n\n") * 5, "\n".join(["line"] * 300),
]
words = ["Sam", "openJiuwen", "GB10", "MCP", "the", "launch", "会议", "发布", "Qwen3", "x" * 50, "naïve", "日本語"]
ends = [".", "!", "?", "。", "！", "？", ",", ""]
gaps = [" ", " ", " ", "  ", "\t", "\u3000", "\xa0", "\x1f", "\n", "\n\n", "\r\n", "\n# Heading\n", "\n## Sub #\n",
        "\n\n \n\n"]
for _ in range(40):
    out = []
    for _ in range(rng.randrange(1, 200)):
        out.append(rng.choice(words) + rng.choice(ends) + rng.choice(gaps))
    texts.append("".join(out))

# Terms: the Python tests' own, each rule's edges, and random sentences.
term_texts = [
    ("We moved openJiuwen to the GB10 box on Monday. Then Sam ran Qwen3 with MCP. The plan is fine.", []),
    ("Sam met Sam.", ["sam"]), (" ".join(f"Name{i}" for i in range(40)), []),
    ("Then Sam met Priya about openJiuwen.", []), ("Launch. We ship the launch on Monday. Sam owns the demo.", []),
    ("I am OK. TBD: FAQ etc. May June", []), ("a ABCDEFG ABCDEF AB A I", []), ("x" + "y" * 39 + " X" + "y" * 40, []),
    ("“Sam” ‘Ann’ (Bob) *Cy* _Di_ >Ed #Fay -Gus", []), ("Hi: Sam\nBob. Cy! Di? 好。Ed！Fy？Gu", []),
    ("say \"Sam\" said 'Bob' to (Ann)", []), ("eBay iPhone McDonald MP3 A1B 3D x2", []),
    ("STRASSE straße Straße", ["STRASSE"]), ("Ǆemal Sam", ["ǆemal"]), ("Kelvin Sam", ["\u212aelvin"]),
    ("Café Zoë naïve Sam", []), (" ".join(f"Word{i} ABC{i}" for i in range(30)), []), ("中文Sam和Bob", []),
]
# Chinese names that jieba-rs (the Rust host's) finds as Python's jieba does: names it lacks can differ.
chinese = [
    "周四上午十点在北京发布。", "张伟和王芳去上海开会，李娜留在深圳。", "我们和阿里巴巴、腾讯、华为谈过合作。",
    "清华大学和北京大学的老师来了。", "王小明明天去杭州找刘德华。", "欧阳娜娜在台北。",
    "马云说淘宝是阿里巴巴的。", "中国人民银行宣布降息。", "他在长江边上看黄河。", "诸葛亮和司马懿是对手。",
    "我叫李雷，她叫韩梅梅。", "OpenVoice在GB10上跑Qwen3，张三负责。", "今天天气很好", "微软的Windows和苹果的iPhone",
    "广东省广州市天河区", "联合国教科文组织总部在巴黎。", "东京、纽约和伦敦", "孙悟空大闹天宫",
    "小王和老李去了内蒙古自治区", "中华人民共和国成立于一九四九年。", "汉" * 9, "上海上海上海",
    "毛泽东思想", "我爱北京天安门", "李白杜甫白居易", "华为技术有限公司在深圳市龙岗区",
    "张伟，张伟，张伟。", "北京" + "，北京" * 30, "习近平主席会见了普京总统。", "李娜Sam北京Bob",
]
term_texts += [(t, []) for t in chinese] + [("张伟和王芳在北京", ["北京"]), ("北京和Beijing", ["beijing"])]
alphabet = ["Sam", "sam", "SAM", "eBay", "Qwen3", "GB10", "x9", "Monday", "I", "OK", ". ", ": ", "\n", " ", " ", "(",
            "“", "#", "-", "*", "_", ">", "，", "。", "Zoë", "AB", "ABCDEFG"]
for _ in range(200):
    text = "".join(rng.choice(alphabet) + rng.choice([" ", "", " "]) for _ in range(rng.randrange(1, 40)))
    exclude = rng.sample(["sam", "SAM", "qwen3", "gb10", "ab"], rng.randrange(0, 3))
    term_texts.append((text, exclude))

aliases = ["openJiuwen", "Qwen3", "GB10", "WorkSwarm", "Sam", "MCP", "ABc", "ABCdef", "iPhone", "MP3", "A1B", "x",
           "abc", "ABC", "a1b2C3", "HTTPServer", "getHTTPResponse", "Zoë", "naïveTest", "会议Sam", "_x_", "", "3D",
           "x2y", "Ab", "aB", "AbC"]

# Decoding: a NUL early on, and undecodable bytes.
raw = [b"", b"hello", b"\x00\x01\x02binary", b"caf\xe9 with Sam", b"x" * 8191 + b"\x00", b"x" * 8192 + b"\x00",
       b"\xef\xbb\xbfbom", b"\xc3", b"\xe4\xbd", b"\xe4\xbd\xa0\xe5", b"\xf0\x9f\x98", b"\xf0\x9f\x98\x80",
       b"\xed\xa0\x80", b"\xc0\xaf", b"\xf4\x90\x80\x80", b"\xff\xfe", b"\x80\x80abc\xe2\x82", b"\xf8\x88\x80\x80\x80"]
raw += [bytes(rng.randrange(256) for _ in range(rng.randrange(1, 40))).replace(b"\x00", b"") for _ in range(60)]

# Word files: the Python test's, then the parser's edges.
W = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
WORD = f"""<?xml version="1.0" encoding="UTF-8"?>
<w:document {W}><w:body>
<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Launch plan</w:t></w:r></w:p>
<w:p><w:r><w:t>Sam tests the installer</w:t></w:r><w:r><w:t xml:space="preserve"> on Tuesday.</w:t></w:r></w:p>
<w:p/>
<w:p><w:pPr><w:pStyle w:val="Heading2"/></w:pPr><w:r><w:t>发布</w:t></w:r></w:p>
<w:p><w:r><w:t>周四上午十点发布。</w:t></w:r></w:p>
</w:body></w:document>"""


def doc(body):
    return f"<w:document {W}><w:body>{body}</w:body></w:document>"


word = [
    WORD, doc(""), doc("<w:p><w:r><w:t>a</w:t><w:tab/><w:t>b</w:t><w:br/><w:t>c</w:t></w:r></w:p>"),
    doc("<w:p><w:r><w:t>  spaced  </w:t></w:r></w:p>"), doc("<w:p><w:r><w:t>&lt;&amp;&gt;&#20013;&#x6587;&quot;&apos;</w:t></w:r></w:p>"),
    doc("<w:p><w:r><w:t><![CDATA[<raw>]]></w:t></w:r></w:p>"), doc("<w:p><w:r><w:t>a\r\nb\rc</w:t></w:r></w:p>"),
    doc('<w:p><w:pPr><w:pStyle w:val="Heading7"/></w:pPr><w:r><w:t>seven</w:t></w:r></w:p>'),
    doc('<w:p><w:pPr><w:pStyle w:val="heading1"/></w:pPr><w:r><w:t>lower</w:t></w:r></w:p>'),
    doc('<w:p><w:pPr><w:pStyle w:val="Heading1x"/></w:pPr><w:r><w:t>suffix</w:t></w:r></w:p>'),
    doc('<w:p><w:pPr><w:pStyle val="Heading1"/></w:pPr><w:r><w:t>no namespace</w:t></w:r></w:p>'),
    doc('<w:p><w:pPr><w:pStyle w:val="Title"/><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>first</w:t></w:r></w:p>'),
    doc('<w:p><w:pPr/><w:pPr><w:pStyle w:val="Heading3"/></w:pPr><w:r><w:t>second pPr</w:t></w:r></w:p>'),
    doc('<w:p><w:r><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:t>deep pPr</w:t></w:r></w:p>'),
    doc('<w:p><w:pPr><w:pStyle w:val="Heading2"/></w:pPr></w:p>'),
    doc("<w:p><w:r><w:t>outer <w:x/>tail</w:t></w:r><w:r><w:txbxContent><w:p><w:r><w:t>inner</w:t></w:r></w:p>"
        "</w:txbxContent></w:r><w:r><w:t> after</w:t></w:r></w:p>"),
    doc("<w:tbl><w:tr><w:tc><w:p><w:r><w:t>cell</w:t></w:r></w:p></w:tc></w:tr></w:tbl>"),
    doc("<w:p><w:r><w:delText>deleted</w:delText><w:t>kept</w:t></w:r></w:p>"),
    doc("<w:p><w:r><w:t>a</w:t></w:r></w:p><!-- c --><?pi x?><w:p><w:r><w:t>b</w:t></w:r></w:p>"),
    doc('<w:p xmlns:w="urn:other"><w:r><w:t>other namespace</w:t></w:r></w:p>'),
    '<x:document xmlns:x="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><x:p><x:r><x:t>prefix'
    '</x:t></x:r></x:p></x:document>',
    '<document xmlns="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><p><r><t>default ns</t></r></p>'
    '</document>',
    doc("<w:p><w:r><w:t>&undefined;</w:t></w:r></w:p>"), doc("<w:p><w:r><w:t>unclosed</w:r></w:p>"),
    doc("<w:p>") , doc("<w:p/>") + "<w:p/>", "", "not xml", doc("<w:p><w:r><w:t>\u3000full\u3000</w:t></w:r></w:p>"),
    doc("<w:p><w:r><w:t>x\x1f</w:t></w:r></w:p>".replace("\x1f", "&#x1f;")),
    doc("<w:p><w:r><w:t>a\x01b</w:t></w:r></w:p>"), doc("<w:p><w:r><w:t>a\ufffeb</w:t></w:r></w:p>"),
    doc("<w:p><w:r><w:t>&#0;</w:t></w:r></w:p>"), doc("<w:p><w:r><w:t>&#x10FFFF;&#xD800;</w:t></w:r></w:p>"),
]


def docx(xml, name="word/document.xml"):
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr(zipfile.ZipInfo(name, date_time=(2026, 12, 22, 0, 0, 0)), xml, zipfile.ZIP_DEFLATED)
    return data.getvalue()


documents = [(x, docx(x)) for x in word]
documents += [("(no document.xml)", docx("<x/>", "other.xml")), ("(not a zip)", b"PK not a zip")]

# The term list: files ranked by how many use each term, then by its case-folded spelling.
lists = [
    ([("a", ["Sam", "openJiuwen"]), ("a", ["Sam"]), ("b", ["openJiuwen", "Priya"])], ["priya"], ["WorkSwarm"]),
    ([("a", ["b", "B", "a", "A"]), ("b", ["B"])], [], []),
    ([("a", ["Zed", "alpha", "Beta", "beta", "ALPHA"])], ["ZED"], []),
    ([(f"f{i}", [f"T{i % 7}", f"U{i % 3}"]) for i in range(40)], ["t3"], ["x", "y"]),
    ([(f"f{i}", [f"T{i}"]) for i in range(2100)], [], []),
    ([("a", ["Straße", "STRASSE"])], ["strasse"], []), ([], [], []),
]

def pdf(pages, compress=False):
    """A small PDF: each page's lines in Helvetica, a line apart."""
    objs = []

    def add(body):
        objs.append(body)
        return len(objs)
    font = add(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
    pages_id = len(objs) + 1 + 2 * len(pages)
    kids = []
    for lines in pages:
        shown = [b"(" + line.encode("cp1252").replace(b"\\", b"\\\\").replace(b"(", b"\\(").replace(b")", b"\\)")
                 + b") Tj T*" for line in lines]
        data = b"\n".join([b"BT /F1 12 Tf 72 760 Td 14 TL", *shown, b"ET"])
        if compress:
            data = zlib.compress(data, 9)
        content = add(b"<< /Length %d%s >>\nstream\n" % (len(data), b" /Filter /FlateDecode" if compress else b"")
                      + data + b"\nendstream")
        kids.append(add(b"<< /Type /Page /Parent %d 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 %d 0 R >> >>"
                        b" /Contents %d 0 R >>" % (pages_id, font, content)))
    add(b"<< /Type /Pages /Kids [" + b" ".join(b"%d 0 R" % k for k in kids) + b"] /Count %d >>" % len(kids))
    catalog = add(b"<< /Type /Catalog /Pages %d 0 R >>" % pages_id)
    out = bytearray(b"%PDF-1.4\n")
    offsets = []
    for i, body in enumerate(objs, 1):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % i + body + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1) + b"".join(b"%010d 00000 n \n" % o for o in offsets)
    out += b"trailer\n<< /Size %d /Root %d 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, catalog, xref)
    return bytes(out)


def encrypted(data, password):
    writer = PdfWriter(clone_from=io.BytesIO(data))
    writer.encrypt(password, owner_password="owner", algorithm="RC4-128")
    out = io.BytesIO()
    writer.write(out)
    return out.getvalue()


# PDFs whose passages pypdf and the Rust host's pdf-extract agree on, and the ones neither reads. They differ on
# blank lines inside a page (pypdf drops one between two lines of text): see src/notes.rs.
pages = pdf([["First page about GB10."], [], ["Third page: Qwen3 and MCP.", "Café naïve – “quotes” (x) \\ y"]],
            compress=True)
pdfs = [pages, pdf([[]]), pdf([["Sam met Priya about openJiuwen."]]), encrypted(pages, ""), encrypted(pages, "secret"),
        b"%PDF-1.4\nnot really", pages[:300], b""]

with tempfile.TemporaryDirectory() as tmp:
    papers = []
    for i, data in enumerate(pdfs):
        p = Path(tmp) / f"{i}.pdf"
        p.write_bytes(data)
        papers.append({"hex": data.hex(), "passages": [list(x) for x in passages(read_note(p))]})
    decoded = []
    for i, data in enumerate(raw):
        p = Path(tmp) / f"{i}.md"
        p.write_bytes(data)
        decoded.append({"hex": data.hex(), "text": read_note(p)})
    docs = []
    for i, (xml, data) in enumerate(documents):
        p = Path(tmp) / f"{i}.docx"
        p.write_bytes(data)
        docs.append({"xml": xml, "hex": data.hex(), "text": read_note(p)})

# Answers remembered from notes: their fingerprint.
answers = ["Monday.", "  Monday. ", "[To S1] Monday.", "[To S1]Monday.", "[To S1 and S2]\n Monday.", "[To] Monday.",
           "x[To S1] Monday.", "[To S1] [To S2] Monday.", "", " ", "\u3000Monday\x1f", "a" * 2001, "汉" * 2001,
           "😀" * 1999 + "ab", "[To S1\n] Monday.", "[to S1] Monday."]

# Search: the best k passages, at least min_score, from a normalized matrix.
searches = []
for _ in range(60):
    width = rng.choice([2, 3, 8])
    n = rng.randrange(1, 12)
    matrix = []
    for _ in range(n):
        v = np.asarray([rng.choice([0, 0.5, 1, -1, 2, rng.uniform(-1, 1)]) for _ in range(width)], dtype=np.float32)
        v /= np.linalg.norm(v) or 1
        matrix.append(v)
    query = [rng.uniform(-1, 1) for _ in range(rng.choice([width, width, width, width + 1]))]
    k, min_score = rng.choice([1, 3, 4]), rng.choice([0, 0.1, 0.45, 0.9, -1])
    index = SimpleNamespace(matrix=np.vstack(matrix), rows=[(f"p{i}", "", "", []) for i in range(n)])
    hits = Index.search(index, query, k, min_score)
    searches.append({"matrix": [m.tolist() for m in matrix], "query": query, "k": k, "min_score": min_score,
                     "hits": [[int(h.path[1:]), h.score] for h in hits]})

# Labels: a note's folder name and the path inside it.
labels = [(["/n/notes"], "/n/notes/a.md"), (["/n/notes"], "/n/notes/sub/b.md"), (["/n/a", "/n/a/b"], "/n/a/b/c.md"),
          (["/n/a/b", "/n/a"], "/n/a/b/c.md"), (["/n/notes"], "/n/other/c.md"), (["/n/notes"], "/n/notes2/c.md"),
          ([], "/n/x/y.md"), (["/"], "/z.md"), (["/n/笔记"], "/n/笔记/会议 1.md")]

# Respond's prompt with notes, and after an answer from notes that nothing matches now.
History = SimpleNamespace
prompt_cases = []
for raw, selected, language, history, shown, unmatched in [
    ("when do we ship the launch", "", None, [], [("notes/launch.md", "Launch", "We ship on Monday.")], False),
    ("what about the budget", "", None, [], [("n/a.md", "", "A."), ("n/b.md", "B", "B\n\nC.")], False),
    ("我们什么时候发布", "", None, [], [("笔记/发布.md", "发布", "周四上午十点发布。")], False),
    ("and the wifi name?", "", None, [History(role="user", content="when?"), History(role="assistant", content="At ten.")],
     [], True),
    ("summarise it", "", "fr", [], [("n/a.md", "", "A.")], False),
    ("what is the wifi name", "", "zh", [], [], True),
    ("rewrite this", "Some text.", None, [], [], False),
]:
    opts = SimpleNamespace(history=history, context=SimpleNamespace(selected_text=selected), output_language=language)
    messages = prompts.respond(raw, opts, actions=False, notes=shown, unmatched=unmatched)
    assert f"{datetime.now():%Y}" not in messages[0]["content"], "a case mentions time: the date would be in it"
    prompt_cases.append({"raw": raw, "selected": selected, "language": language,
                         "history": [[t.role, t.content] for t in history], "notes": [list(n) for n in shown],
                         "unmatched": unmatched, "messages": messages})

# Dictation: which utterances look up notes, and the spelling hints they give.
looked_up = ["", "a b", "a b c", "one two", "one two 3", "a_b c d", "a1b2 c", "x-y z", "ⅷ ½ ²", "٣ ٤ ٥", "³⁴ ab",
             "汉字五个字", "汉字六个字了", "汉字 a b", "汉a汉b汉c", "ㄅ ㄆ ㄇ", "가 나 다", "日本語です", "é è ê",
             "e\u0301 a b", "\U0001d400 b c", "Ⅻ Ⅳ", "一二三四五六", "〇 a b", "  ...  ", "I'm on it"]
H = [Hit("a", "", "Sam ran Qwen3 for WorkSwarm.", ["Sam", "Qwen3"], 0.9),
     Hit("b", "", "Priya met the MCP people.", ["Priya", "MCP", "qwen3"], 0.8),
     Hit("c", "", "x", ["GB10"], 0.7),
     Hit("d", "", "x", ["Late"], 0.6)]
hint_cases = [
    (H, [], ["priya"], ["WorkSwarm", "Nowhere"], ["sam"]),
    ([Hit("a", "", "", [f"Name{i}" for i in range(30)], 0.9)], [], [], [], []),
    ([], [], [], ["A"], []),
    ([Hit("a", "", "STRASSE in Groß", ["ß", "SS", "İstanbul"], 0.9)], [], ["i̇stanbul"], ["straße", "groß"], ["ss"]),
    ([Hit("a", "", "汉字笔记 OpenVoice", ["汉字"], 0.9)], [], [], ["openvoice", "笔记"], ["汉字"]),
]
cases = {
    "settings": [{"json": s, "settings": dump(parse(s))} for s in settings],
    "passages": [{"text": t, "passages": [list(p) for p in passages(t)]} for t in texts],
    "terms": [{"text": t, "exclude": e, "terms": terms(t, exclude=e)} for t, e in term_texts],
    "spoken": [{"term": t, "alias": spoken(t)} for t in aliases],
    "dumps": [{"words": w, "json": json.dumps(w)} for w in (["a", "B"], [], ["\"\\\n\t\x7f", "é中😀"], ["\x00\x1f"])],
    "decoded": decoded,
    "docx": docs,
    "pdf": papers,
    "term_list": [{"rows": [[p, t] for p, t in rows], "exclude": ex, "extra": extra,
                   "list": Index.term_list(SimpleNamespace(rows=[(p, "", "", t) for p, t in rows]), ex, extra)}
                  for rows, ex, extra in lists],
    "noted_key": [{"text": a, "key": noted_key(a)} for a in answers],
    "search": searches,
    "label": [{"folders": f, "path": p,
               "label": Index.label(SimpleNamespace(folders=[Path(x) for x in f]), p)} for f, p in labels],
    "respond_prompt": prompt_cases,
    "worth_looking_up": [{"text": t, "worth": worth_looking_up(t)} for t in looked_up],
    "dictation_terms": [{"hits": [[h.text, h.terms] for h in hits], "exclude": ex, "extra": extra, "known": known,
                         "terms": dictation_terms(hits, Settings(folders=["~/n"], exclude_terms=ex, extra_terms=extra),
                                                  set(known))} for hits, _, ex, extra, known in hint_cases],
}

with OUT.open("w", encoding="utf-8") as f:
    f.write("{\n")
    for i, (name, rows) in enumerate(cases.items()):
        f.write(f' "{name}": [\n')
        f.write(",\n".join("  " + json.dumps(row, ensure_ascii=False) for row in rows))
        f.write("\n ]" + (",\n" if i < len(cases) - 1 else "\n"))
    f.write("}\n")
print(f"{OUT.name}: " + ", ".join(f"{len(rows)} {name}" for name, rows in cases.items()))
