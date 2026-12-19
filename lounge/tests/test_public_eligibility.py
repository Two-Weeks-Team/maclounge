"""Conditions on a public post are weighed after the activity's relevance, in either grammatical form."""

from lounge.agent import source_guidance

POST = dict(source="feed", kind="posting")


def steps():
    text = source_guidance(POST)
    return text, {n: text.index(f"\n{n}. ") for n in range(1, 7)}


def test_relevance_comes_before_a_named_activitys_conditions():
    text, at = steps()
    named = text[at[5] : at[6]]
    assert at[4] < at[5] < at[6]
    assert "4번으로 그 활동 자체가 목표와 직접 관련되는지 먼저" in named
    # Unrelated: no personal question, whatever the form.
    assert "관련이 없으면 조건이 질문이든 명령문이든 silent(ineligible)" in named
    assert "본인 정보를 묻지 않는다" in named


def test_an_unsettled_condition_of_a_related_activity_is_one_question_in_either_form():
    text, at = steps()
    named = text[at[5] : at[6]]
    assert "질문이든" in named and "명령문이든 ask로 그 조건 하나만" in named
    assert "체크리스트로 대신하지 않는다" in named
    assert "이미 확인되면 묻지 않고 6번" in named


def test_a_bare_condition_question_still_asks():
    text, at = steps()
    bare = text[at[3] : at[4]]
    assert "활동인지 밝히지 않고" in bare and "ask로 한 가지" in bare
