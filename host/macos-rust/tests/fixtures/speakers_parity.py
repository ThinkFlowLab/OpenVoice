"""Writes speakers-parity.json: what the Python host's speaker-label steps give, so the Rust host's port
(src/diarizer.rs, src/respond.rs) is checked against the Python functions themselves: the label a sentence gets from
the diarizer's segments (diarizer.pick), the reply without its [To S1] tag (prompts.untag) and the respond prompt of
a labelled session.

Run from the repository root with the host's Python (CI's 3.12) and the host's requirements, after any change to
those functions:

    PYTHONPATH=. python3.12 host/macos-rust/tests/fixtures/speakers_parity.py
"""
import json
import random
from pathlib import Path

from host.sessions import diarizer, prompts
from host.sessions.app import spoken_by
from host.sessions.options import Options

OUT = Path(__file__).with_name("speakers-parity.json")
rng = random.Random(318)


def segments():
    out, t = [], rng.choice([0.0, 0.08, 0.5])
    for _ in range(rng.randint(0, 6)):
        start = t + rng.choice([0.0, 0.08, 0.16, 0.4, 1.0])
        end = start + rng.choice([0.08, 0.24, 0.3, 0.32, 0.5, 1.0, 1.6, 2.5])
        out.append((round(start, 2), round(end, 2), rng.randint(1, 4)))
        # overlapping talk: the next one may start before this one ends
        t = start if rng.random() < 0.4 else end
    return out


picks = [
    # The Python test's cases, then ties, a share exactly on a rounding edge and spans outside the talk.
    ([(0.0, 2.0, 1), (1.5, 1.9, 2), (5.0, 6.0, 3)], 0.0, 2.0),
    ([(0.0, 2.0, 1), (1.5, 1.9, 2), (5.0, 6.0, 3)], 0.0, 4.0),
    ([(0.0, 2.0, 1), (1.5, 1.9, 2), (5.0, 6.0, 3)], 3.0, 4.0),
    ([(0.0, 1.0, 2), (1.0, 2.0, 1)], 0.0, 2.0),
    ([(0.0, 1.0, 1), (1.0, 2.0, 2)], 0.0, 2.0),
    ([(0.0, 0.0625, 1), (0.0625, 1.0, 2)], 0.0, 1.0),
    ([(0.0, 0.3, 1), (0.3, 2.0, 2)], 0.0, 2.0),
    ([(0.0, 0.29, 1), (0.29, 2.0, 2)], 0.0, 2.0),
    ([(0.0, 1.0, 1)], 1.0, 2.0),
    ([], 0.0, 1.0),
]
for _ in range(400):
    segs = segments()
    start = round(rng.uniform(0, 4), 3)
    picks.append((segs, start, round(start + rng.uniform(0.2, 4), 3)))

tags = ["", "[To S1] ", "[To S2]", " [To S1] ", "[Speaker S3] ", "[To S", "[To S1", "[", " [", "[1] ", "[To ", "[to S1] ",
        "[To S1]\n", "[To \n] ", "[To " + "x" * 64 + "] ", "[To " + "x" * 65 + "] ", "[Speaker] ", "\n[To S2] ",
        "[" + "y" * 70, "[" + "y" * 71, "（To S1） ", "[To S1][To S2] "]
bodies = ["", "Hi", "You prefer sushi.", "  spaced", "[1] is a footnote", "你好。", "]", "S2 wants tea."]
untags = sorted({t + b for t in tags for b in bodies})

options = Options(mode="respond")
respond = []
for raw, speaker in [("hi there", {"id": "S1"}), ("你好，帮我写个回复", {"id": "S2"}), ("hello", None)]:
    tagged = spoken_by(raw, speaker)
    messages = prompts.respond(tagged, options, speakers=True)
    respond.append(dict(raw=raw, speaker=speaker and speaker["id"], messages=messages))

OUT.write_text(json.dumps(dict(
    pick=[dict(segments=s, start=a, end=b, label=diarizer.pick(s, a, b)) for s, a, b in picks],
    untag=[dict(text=t, untagged=prompts.untag(t)) for t in untags],
    respond=respond,
), ensure_ascii=False, indent=1) + "\n")
