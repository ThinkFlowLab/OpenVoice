import json
from datetime import datetime

import pytest

from ..options import Context, Options, Replacement, Term, Turn
from . import (APPS, accepted, chinese, corrected, destuttered, literal, messages, needs_polish, numbers, replaced, respond, spoken_language,
               style_for, summarized, summary, text_call, tidy, unfill, user_styles, worth_summarizing)


@pytest.mark.parametrize("raw, clean", [
    ("Um, I uh think we should, uh, meet tomorrow at, ah, ten.", "I think we should meet tomorrow at ten."),
    ("So, um, the build is broken, uh.", "So the build is broken."),
    ("Hmm, errm, where is Ahmed?", "where is Ahmed?"),  # names and words that start like a filler stay
    ("呃，那个，我们明天，嗯，开会吧。", "那个，我们明天开会吧。"),
    ("嗯", "嗯"),  # nothing left: keep what was said
    ("So, um, the build is, ah, broken again. Hmm. Can you, ah, check it?", "So the build is broken again. Can you check it?"),
    ("Hmm. 我们走吧。", "我们走吧。"),
    ("好了。嗯。走吧。", "好了。走吧。"),
    ("Wait... um, okay.", "Wait... okay."),
    ("Uhm, the umbrella is in the hmmm hall.", "the umbrella is in the hall."),
])
def test_unfill_drops_only_clear_fillers(raw, clean):
    assert unfill(raw) == clean


@pytest.mark.parametrize("answer,clean", [
    ('当然可以，以下是一个简洁得体的回复，你可以直接发送：\n\n"好的，我们把会议改到周五。"', "好的，我们把会议改到周五。"),
    ("Sure, here's a reply:\n\nCount me in for Friday.", "Count me in for Friday."),
    ("可以，我来帮你写个回复：\n\n会议改到周五。", "会议改到周五。"),
    ("1. Boil water.  \n2. Add tea.", "1. Boil water.\n2. Add tea."),
    ("好的，会议改到周五。", "好的，会议改到周五。"),          # no colon line: an answer, kept
    ("Here is why: it rains.", "Here is why: it rains."),  # colon but no line break: kept
])
def test_tidy_removes_only_an_intro_line(answer, clean):
    assert tidy(answer) == clean


def test_language_hint():
    assert chinese("我们明天的 meeting 要 reschedule 吗？") and chinese("那我专业是那个ISM，Information Systems Management。")
    assert not chinese("Please email the 鼎泰丰 team about Friday.") and not chinese("Um, translate this into Chinese.")


def test_the_date_is_given_only_for_time_questions():
    today = f"Today is {datetime.now():%A %d %B %Y}."
    ask = lambda q, history=(): respond(q, Options(mode="respond", history=list(history)))[0]["content"]  # noqa: E731
    assert today in ask("what's the date today") and today in ask("今天星期几") and today in ask("how many days until Friday")
    assert today not in ask("What's 15% of 80?")  # a date in the prompt made the model answer 10.4
    assert today in ask("Is the review on May 5 or in May?") and today in ask("How old am I if I was born in 1990?")
    for request in ("May I ask you something?", "Do it now.", "How old is this code?", "Rewrite this for the current team.",
                    "Make it a one-day trip plan.", "现在帮我写一封邮件。"):
        assert today not in ask(request), request
    assert today in ask("And after that?", [Turn(role="user", content="What day is it?"), Turn(role="assistant", content="Monday.")])


def test_without_action_tools_the_model_is_told_it_cant_act():
    system = lambda actions: respond("Remind me to stretch.", Options(mode="respond"), actions=actions)[0]["content"]  # noqa: E731
    # Without it the model answered "Reminder added" with no tool to add one
    assert "never claim it is done" in system(False) and "never claim it is done" not in system(True)
    assert "call the tool right away" in system(True)


URL = {"open_url": {"type": "object", "properties": {"url": {"type": "string"}}}}


@pytest.mark.parametrize("text,call", [
    ('open_url("https://a.org")', ("open_url", {"url": "https://a.org"})),
    ('open_url{"url": "https://a.org"}', ("open_url", {"url": "https://a.org"})),
    ("open_url(url='https://a.org')", ("open_url", {"url": "https://a.org"})),
    ('Sure: open_url("https://a.org")', None),            # prose around it: an answer, not a call
    ('delete_all("x")', None),                              # not an offered tool
])
def test_text_call(text, call):
    assert text_call(text, URL) == call


def test_a_recorded_answer_is_rejected():
    # Recorded on an M1 Max: the clean-up model answered a dictated question instead of copying it.
    raw = "What's your major and your hobbies?"
    assert accepted(raw, raw)
    assert not accepted(raw, "My major is artificial intelligence. My hobbies include playing chess, reading, and coding.")


@pytest.mark.parametrize("raw,clean,answer", [
    ("um can you check the build", "Can you check the build?", "Yes, I can check the build."),
    ("你明天去吗", "你明天去吗？", "我明天去。"),
    ("你会去 gym 吗？", "你会去 gym 吗？", "你会去 gym 吗？我会。"),
    ("What's your major?", "What's your major?", "What's your major? I study math."),
])
def test_questions_remain_dictation(raw, clean, answer):
    assert accepted(raw, clean)
    assert not accepted(raw, answer)


def test_an_alias_replaced_by_its_term_is_not_a_change():
    from ..options import Term
    terms = [Term(term="OpenVoice", aliases=["open voice"])]
    assert accepted("what is open voice", "What is OpenVoice?", terms)
    assert not accepted("what is open voice", "What is OpenVoice?")


@pytest.mark.parametrize("candidate", [None, {}, "", " \n\t"])
def test_guard_rejects_unusable_candidates(candidate):
    assert not accepted("Um, can we meet tomorrow?", candidate)


def test_guard_ignores_empty_dictionary_alias():
    terms = [Term(term="OpenVoice", aliases=["", "open voice"])]
    assert accepted("Um, what is open voice?", "What is OpenVoice?", terms)


@pytest.mark.parametrize("raw", ["Um. Actually, I found a job.", "I I think so", "And I don't, I don't do it.", "呃，更具有一点。",
                                 "我们专业专业课", "我这个，我这个车", "那个你们那个专业的", "就是很多人",
                                 "Book it at 2 p.m. No, 3 p.m.", "两点的会，不对，三点"])
def test_the_gate_sends_what_needs_fixing(raw):
    assert needs_polish(raw, Options())


def test_the_gate_skips_clean_text_unless_asked_for_more():
    assert not needs_polish("What's your major and your hobbies?", Options())
    assert not needs_polish("我想做 robotics 相关的事情。", Options())
    assert needs_polish("clean text", Options(style="formal")) and needs_polish("clean text", Options(instructions="Bullets."))
    assert needs_polish("call open voice now", Options(dictionary=[Term(term="OpenVoice", aliases=["open voice"])]))


@pytest.mark.parametrize("raw,cue", [
    ("Book me a meeting at 2 p.m. No, 3 p.m.", True), ("book me a meeting at 2pm no 3pm", True),
    ("Book me a meeting at 2 p.m., no wait, 3 p.m.", True), ("Book me a meeting at 2 p.m. Make it 3 p.m.", True),
    ("Book me a meeting at 2 p.m., or rather 3 p.m.", True), ("Send the report to John. Sorry, I mean Jake.", True),
    ("能，呃，我想要买一张明天晚上七点钟的电影票。哎呀，不对，不对，明天晚上八点钟。", True), ("帮我定两点的会，哦不，三点。", True),
    ("帮我定两点的会，不是，三点。", True), ("把这个报告发给王总我说错了是发给刘总", True), ("帮我订明天下午两点的会 不对 三点", True),
    ("There's no milk left.", True),  # a look-alike: the model sees it and keeps it as it is
    ("Please send the report to Jake.", False), ("我想买一张明天晚上八点的电影票。", False)])
def test_self_correction_cue(raw, cue):
    assert corrected(raw) is cue


@pytest.mark.parametrize("raw,edit,ok", [
    ("能，呃，我想要买一张明天晚上七点钟的电影票。哎呀，不对，不对，不对，不对，明天晚上八点钟，对，八点钟。",
     "能，我想要买一张明天晚上八点钟的电影票。", True),  # removing a lot is fine when nothing is added
    ("Can you book me a meeting with the design team tomorrow afternoon at 2pm no 3pm in the big conference room",
     "Can you book me a meeting with the design team tomorrow afternoon at 3 p.m. in the big conference room?", True),
    ("Set a timer for 10 minutes. No, 15.", "Set a timer for 15 minutes.", True),
    ("Book me a meeting on Monday at 2 p.m. No, Tuesday.", "Book me a meeting on Tuesday at 2 p.m.", True),
    ("Can we move the call to Friday? No. Thursday?", "Can we move the call to Thursday?", True),
    ("Can we move the call to Friday? No. Thursday?", "Yes, Thursday works for me.", False),  # an answer
    ("Why is the build not passing?", "Because a test is failing.", False),
    ("Book me a meeting at 2 p.m. No, 3 p.m.", "3 p.m.", False),  # too much gone
    ("帮我定两点的会，不对，三点。", "Book a meeting at three.", False),  # translated
    ("Do not delete the file. Sorry, the folder.", "Delete the folder.", False),  # a lost "not" flips the meaning
    ("Do not delete the file. Sorry, the folder.", "Do not delete the folder.", True),
    ("我不想七点去，不对，八点。", "我八点去。", False),
    ("I'd like the 2 p.m. slot, not the 3 p.m. one, because of the doctor.", "I'd like the 3 p.m. slot, because of the doctor.", False),
    ("Sorry I'm late, the train was delayed again this morning.", "I'm late, the train was delayed again this morning.", False),
    ("I finished the report. Actually, it was easier than I expected.", "I finished the report. It was easier than I expected.", False),
    ("Um, sorry I'm late, the train was delayed.", "Sorry I'm late, the train was delayed.", True),  # only the filler went
    ("I mean, the results are, um, honestly not great.", "The results are honestly not great.", True)])  # "I mean" as filler
def test_guard_lets_a_correction_delete_but_not_add(raw, edit, ok):
    assert accepted(raw, edit) is ok


@pytest.mark.parametrize("raw,edit,ok", [
    # Recorded with Qwen3-4B: a repeated 这个 removed, which the guard used to refuse.
    ("这个这个这个这种情况怎么处理。", "这种情况怎么处理。", True),  # a question
    ("这个这个这个。我们明天开会。", "我们明天开会。", True),  # a short sentence
    ("我们这个这个这个项目下周上线。", "我们这个项目下周上线。", True),
    ("I I think so.", "I think so.", True),
    ("这个这个这个这种情况怎么处理。", "这种情况可以先联系客服处理。", False),  # an answer
    ("这个这个这个。我们明天开会。", "好的，我会准时参加明天的会议。", False),  # a reply, not the dictation
    # A run said only twice may be a word: dropping it is not clean-up.
    ("妈妈明天来吗？", "明天来吗？", False),
    ("爸爸妈妈什么时候到？", "什么时候到？", False),
    ("你常常去那里吗？", "你去那里吗？", False),
    ("Is it very very cold?", "Is it cold?", False),
])
def test_guard_lets_repeats_go(raw, edit, ok):
    assert accepted(raw, edit) is ok


@pytest.mark.parametrize("text,out", [
    ("Btw, send it asap.", "By the way, send it ASAP."),
    ("请发到我的邮箱。", "请发到sam@example.com。"),
    ("Use open-voice today", "Use OpenVoice today"),
    ("My email: sam", "sam@example.com: sam"),  # a single token is never capitalised
    ("Bitwise ops", "Bitwise ops"),           # whole words only
])
def test_replacements(text, out):
    table = [Replacement(say=s, write=w) for s, w in [("btw", "by the way"), ("asap", "ASAP"), ("my email", "sam@example.com"),
                                                        ("我的邮箱", "sam@example.com"), ("open voice", "OpenVoice")]]
    assert replaced(text, table) == out


def test_replacements_use_longest_match_without_recursion():
    table = [Replacement(say="my email", write="personal@example.test"),
             Replacement(say="MY  EMAIL", write="wrong@example.test"),
             Replacement(say="my email address", write="my email"),
             Replacement(say="   ", write="ignored")]
    assert replaced("My email address, my email, my emailer.", table) == "My email, personal@example.test, my emailer."
    assert replaced("Keep this.", [table[-1]]) == "Keep this."


# --- summarize mode ---

def test_worth_summarizing_needs_40_words_or_80_han():
    assert not worth_summarizing("one two three " * 13)  # 39 words
    assert worth_summarizing("one two three four " * 10)  # 40 words
    assert not worth_summarizing("交" * 79) and worth_summarizing("交" * 80)


def test_summary_prompt_names_the_form_and_keeps_terms():
    m = summary("long text", "bullets", [Term(term="OpenVoice")])
    assert m[-1]["content"].endswith("long text") and "OpenVoice" in m[0]["content"] and "bullet" in m[0]["content"].lower()
    assert "bullet" not in summary("long text", "paragraph")[0]["content"].lower()
    assert "questions as questions" in m[0]["content"]  # a summary once answered "10 or 11?" with "10"
    # mixed speech once lost "deadline" to 截止日期; told about Chinese, English dictations came back in Chinese
    assert summary("这个 sprint 的 deadline 是周五，API 没 merge", "paragraph")[0]["content"].endswith(
        "as spoken: sprint, deadline, API, merge.")
    assert "English" not in summary("周五放假，导出 PDF 会崩溃。", "paragraph")[0]["content"]
    assert "Chinese" not in m[0]["content"]


SOURCE = "We moved delivery to Friday and the budget stays at 1,500 dollars, " * 3


def test_summarized_accepts_a_shorter_faithful_summary():
    assert summarized(SOURCE, "Delivery moves to Friday; budget stays 1500 dollars.")
    mixed = "我们把 delivery 改到周五，预算还是一千五百，" * 6
    assert summarized(mixed, "delivery 改到周五，预算不变。")  # Chinese with an English word stays Chinese


@pytest.mark.parametrize("candidate", [
    "Delivery moves to Friday; budget is 2000 dollars.",  # an invented number
    SOURCE + " Extra.",  # not shorter
    "交付改到周五，预算一千五百美元。",  # another language
    "", "   ", None])
def test_summarized_rejects(candidate):
    assert not summarized(SOURCE, candidate)


@pytest.mark.parametrize("source, candidate", [
    ("It ships on the first of March and costs fifteen hundred dollars.", "Ships March 1, costs 1500 dollars."),
    ("We need twenty-five chairs and two hundred and forty cups.", "25 chairs, 240 cups."),
    ("文件超过五十页会崩溃，预算十五万，下个月一号开始，两个客户反馈。", "超过50页崩溃，预算150000，1号开始，2个客户。"),
])
def test_numbers_count_spelled_out_numbers(source, candidate):
    assert numbers(candidate) <= numbers(source)


def test_numbers_still_catch_a_changed_number():
    assert not numbers("Budget 2000.") <= numbers("The budget is fifteen hundred.")
    assert not numbers("预算160000") <= numbers("预算十五万")
    assert numbers("costs 1,500, then 2,3") == {1500, 2, 3}  # only a thousands comma joins digits


@pytest.mark.parametrize("source, candidate", [
    ("The budget is 2 million dollars.", "Budget: 2 billion dollars."),
    ("预算是3万元。", "预算3亿元。"),
    ("We expect about fifty people.", "About a hundred people."),
    ("会议定在二零二六年。", "会议在二零一六年。"),
    ("Between five and ten people came.", "15 people came."),
])
def test_numbers_catch_a_changed_magnitude_or_a_sum(source, candidate):
    assert not numbers(candidate) <= numbers(source)


@pytest.mark.parametrize("source, candidate", [
    ("Between five and ten people came.", "5 to 10 people came."),
    ("Use rooms one, two and three.", "Rooms 1, 2 and 3."),
    ("We meet at eleven thirty.", "Meet at 11:30."),
    ("价格是一千五，另一个三百五，总共一万五。", "1500、350，共15000。"),
    ("一百零五个人。", "105人。"),
    ("Doors open at 09:00 and it costs 3.50.", "Opens 9:00, costs 3.5."),
    ("It costs two million dollars.", "Costs 2 million dollars."),
    ("a dozen eggs", "12 eggs"),
    ("周三下午三点半开会。", "周三下午3:30开会。"),
    ("We meet at half past three.", "Meet at 3:30."),
])
def test_numbers_accept_the_same_number_written_another_way(source, candidate):
    assert numbers(candidate) <= numbers(source)


@pytest.mark.parametrize("text, language", [
    ("Um, so we meet on Friday and the budget is fine.", "en"),
    ("嗯，我们周五见，预算不变。", "zh"),
    ("我们把 delivery 改到周五。", "zh"),
    ("Er kommt morgen und bringt das Buch mit.", None),  # German: "er" is "he", never a filler
    ("Voy a la casa con mi madre.", None),
    ("Er ist in Berlin, so wie immer.", None),  # German sharing "in" and "so" with English (review on #137)
    ("Er is een probleem in de code.", None),  # Dutch sharing "is" and "in"; "er" is "there"
    ("El problema no es grave, a veces pasa.", None),  # Spanish sharing "no" and "a"
    ("Was ist das? Er will an die See, so wie letztes Jahr.", None),  # German "was", "will", "an"
    ("Send it to me before Wednesday.", "en"),
    ("Let's meet at the café on Friday, it would be fine with me.", None),  # accented letters: not sure, so auto
    ("OK.", None),  # too short to tell
    ("", None),
])
def test_spoken_language_from_the_transcript(text, language):
    assert spoken_language(text) == language


@pytest.mark.parametrize("ctx, style", [
    ({}, "neutral"), ({"field_kind": "chat"}, "casual"), ({"field_kind": "email"}, "formal"),
    ({"field_kind": "document"}, "neutral"), ({"field_kind": "terminal"}, "literal"),
    ({"field_kind": "code"}, "literal"), ({"field_kind": "search"}, "literal"),
    ({"app_id": "com.apple.mail"}, "formal"), ({"app_id": "com.apple.Terminal"}, "literal"),
    ({"app_id": "com.apple.MobileSMS"}, "casual"), ({"app_id": "com.example.unknown"}, "neutral"),
    ({"field_kind": "document", "app_id": "com.apple.Terminal"}, "neutral"),  # an explicit kind wins over the app
])
def test_style_for_the_context(ctx, style):
    assert style_for(Context(**ctx)) == style


def test_style_for_matches_a_bundle_prefix():
    prefix = next(p for kind in json.loads(APPS.read_text()).values() for p in kind if p.endswith("."))
    assert style_for(Context(app_id=prefix + "anything")) != "neutral"


@pytest.mark.parametrize("ctx, user, style", [
    ({"field_kind": "chat"}, {"kinds": {"chat": "neutral"}}, "neutral"),
    ({"app_id": "com.example.notes", "field_kind": "document"}, {"apps": {"com.example.notes": "formal"}}, "formal"),
    ({"app_id": "com.example.ide.pro"}, {"apps": {"com.example.ide.": "literal"}}, "literal"),
    ({"app_id": "com.apple.Terminal"}, {"kinds": {"terminal": "as_is"}}, "as_is"),
])
def test_user_styles_override_the_built_in_table(ctx, user, style):
    assert style_for(Context(**ctx), user) == style


def test_user_styles_file_is_validated(tmp_path):
    f = tmp_path / "styles.json"
    assert user_styles(f) is None  # missing
    f.write_text('{"apps": {"x": "shouty"}}')
    assert user_styles(f) is None  # unknown style
    f.write_text("not json")
    assert user_styles(f) is None
    f.write_text('{"kinds": {"chats": "formal"}}')
    assert user_styles(f) is None  # unknown field kind
    f.write_text('{"kinds": {"chat": "formal"}}')
    assert user_styles(f) == {"kinds": {"chat": "formal"}, "apps": {}}
    assert user_styles(None) is None


@pytest.mark.parametrize("heard, out", [
    ("Git status.", "git status"), ("Um, git log.", "git log"), ("嗯，打开终端。", "打开终端"),
    ("README first.", "README first"), ("I think so.", "I think so"), ("iOS build.", "iOS build"),
    ("OK.", "OK"), ("npm run dev", "npm run dev"), ("Hello. World.", "hello. World"), ("GB10 is up.", "GB10 is up"),
])
def test_literal_drops_fillers_the_last_full_stop_and_the_added_capital(heard, out):
    assert literal(heard) == out


def test_user_styles_file_never_breaks_a_request(tmp_path, caplog):
    f = tmp_path / "styles.json"
    with caplog.at_level("WARNING"):
        assert user_styles(f) is None
    assert "OPENVOICE_STYLES" in caplog.text and str(tmp_path) not in caplog.text  # a typo in the path gets a hint
    f.write_text("[" * 200000 + "]" * 200000)
    assert user_styles(f) is None  # nesting too deep for the parser
    f.write_bytes(b'{"kinds": {"chat": "\xff"}}')
    assert user_styles(f) is None
    f.write_text('{"apps": {"' + "x" * 300000 + '": "formal"}}')
    assert user_styles(f) is None  # larger than a styles file can need
    assert user_styles(tmp_path) is None  # a directory


def test_user_styles_rereads_a_rewrite_with_the_same_mtime(tmp_path):
    import os
    f = tmp_path / "styles.json"
    f.write_text('{"kinds": {"chat": "formal"}}')
    stamp = f.stat().st_mtime_ns
    assert user_styles(f)["kinds"] == {"chat": "formal"}
    f.write_text('{"kinds": {"chat": "as_is", "email": "casual"}}')
    os.utime(f, ns=(stamp, stamp))
    assert user_styles(f)["kinds"] == {"chat": "as_is", "email": "casual"}


def test_literal_resolves_dictionary_aliases():
    kubectl = [Term(term="kubectl", aliases=["cube control"])]
    assert literal("Cube control get pods.", kubectl) == "kubectl get pods"
    assert literal("Um, run cube control apply.", kubectl) == "run kubectl apply"


@pytest.mark.parametrize("raw,clean", [
    ("My name is Joe, Joe, John, and I need help.", "My name is John, and I need help."),
    ("Please call Boo, Boo, Boo Bob tomorrow.", "Please call Bob tomorrow."),
    ("I w- w- want to go home.", "I want to go home."),
    ("Please call b-b-b-Bob tomorrow.", "Please call Bob tomorrow."),
    ("Let's meet on Th- Th- Thursday at 3.", "Let's meet on Thursday at 3."),
    ("S-s-so I wanted to ask.", "So I wanted to ask."),
    ("I w- want it.", "I want it."),
])
def test_destuttered_keeps_the_word_the_speaker_reached(raw, clean):
    assert destuttered(raw) == clean


@pytest.mark.parametrize("raw", ["I need to re-read the e-mail.", "A pre- and post-war plan.", "No, no, now listen.",
                                 "That is very very important.", "We had had enough.", "I, I, I want a table.",
                                 "我我我想要一杯咖啡。", "Call 5 5 5 1 2 3 4."])
def test_destuttered_leaves_words_and_meant_repeats(raw):
    assert destuttered(raw) == raw  # word repeats and Chinese are left to the model


def test_stutter_signs_send_more_to_the_model_only_when_asked():
    for raw in ["Ssssso I was thinking", "Mmmmmy flight is late.", "I want to... order", "We should — leave"]:
        assert needs_polish(raw, Options(stutter=True)) and not needs_polish(raw, Options())
    assert not needs_polish("The bookkeeper went to www.example.com.", Options(stutter=True))


def test_the_stutter_rules_are_added_only_when_asked():
    assert "The speaker stutters." in messages("hi", Options(stutter=True))[0]["content"]
    assert "The speaker stutters." not in messages("hi", Options())[0]["content"]
