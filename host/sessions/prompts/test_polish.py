"""Regression cases for the clean-up guard."""
import pytest

from . import accepted


def test_real_t1_answer_is_rejected():
    # Recorded on the M1 Max (T1): the clean-up model answered a dictated question instead of copying it.
    raw = "What's your major and your hobbies?"
    polished = "My major is artificial intelligence. My hobbies include playing chess, reading, and coding."
    assert accepted(raw, raw)
    assert not accepted(raw, polished)


@pytest.mark.parametrize("raw,clean,answer", [
    ("um can you check the build", "Can you check the build?", "Yes, I can check the build."),
    ("你明天去吗", "你明天去吗？", "我明天去。"),
    ("你会去 gym 吗？", "你会去 gym 吗？", "你会去 gym 吗？我会。"),
    ("What's your major?", "What's your major?", "What's your major? I study math."),
])
def test_questions_remain_dictation(raw, clean, answer):
    assert accepted(raw, clean)
    assert not accepted(raw, answer)
