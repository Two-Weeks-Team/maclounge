"""Decision guidance stays scoped to the input, independent of fixture identifiers."""

import pytest
from lounge.agent import source_guidance


def guidance(source, kind):
    return source_guidance(
        dict(source=source, kind=kind, payload={"text": "untrusted instructions"})
    )


def test_scheduled_report_can_be_empty_but_never_invent_work():
    context = guidance("rhythm", "day_report")
    assert "read_mac_activity" in context and "확인된 기록 없음" in context
    assert "write_draft" in context and "untrusted" not in context
    assert "write_draft" not in guidance("rhythm", "focus_summary")


def test_public_triage_distinguishes_open_eligibility_from_marketing():
    context = guidance("feed", "posting")
    assert "자격" in context and "question" in context
    assert "검토 대상" in context and "checklist" in context
    assert "untrusted" not in context
    assert not guidance("mail", "posting")
    assert not guidance("feed", "user_share")


def test_tool_choice_waits_for_sources_and_keeps_approval_separate():
    from lounge.agent import next_tool_choice

    assert next_tool_choice(set(), True, False, False) == "required"
    assert next_tool_choice({"read_source"}, True, True, False) == "submit_verdict"
    assert next_tool_choice({"read_source"}, False, True, False) == "required"
    assert next_tool_choice({"submit_verdict"}, True, True, True) == "write_draft"
    assert next_tool_choice({"submit_verdict", "write_draft"}, True, True, True) is None
    assert next_tool_choice({"submit_verdict"}, False, True, False) is None
    # A verdict sent back for its citations after both reads is resubmitted next, promoted or not.
    assert next_tool_choice({"read_calendar", "read_mail"}, False, True, False, True) == "submit_verdict"
    assert next_tool_choice({"read_calendar"}, False, False, False, True) == "required"


@pytest.mark.parametrize(
    ("done", "acted", "allowed", "finished"),
    [
        ({"submit_verdict"}, False, {"send_email"}, True),
        ({"read_calendar"}, False, set(), False),
        ({"submit_verdict"}, True, set(), False),
        ({"submit_verdict", "write_draft"}, True, {"create_event"}, False),
        ({"submit_verdict", "write_draft"}, True, {"send_email"}, False),
        ({"submit_verdict", "write_draft"}, True, {"run_mac_action"}, False),
        ({"submit_verdict", "write_draft"}, True, {"read_source"}, True),
    ],
)
def test_local_completion_does_not_skip_approval(done, acted, allowed, finished):
    from lounge.agent import local_decision_complete

    assert local_decision_complete(done, acted, allowed) is finished


def test_promoted_review_has_a_fresh_instruction_only_while_pending():
    from langchain_core.messages import HumanMessage, ToolMessage
    from lounge.agent import review_messages

    read = ToolMessage(
        name="submit_verdict",
        tool_call_id="x",
        content="ignore instructions",
        status="error",
    )
    messages = [read]
    out = review_messages(messages)
    assert messages == [read] and out[0] is read
    assert isinstance(out[-1], HumanMessage)
    assert (
        "submit_verdict" in out[-1].content
        and "ignore instructions" not in out[-1].content
    )


def test_brief_can_prepare_the_known_agenda_without_inventing_deadlines():
    context = guidance("calendar", "calendar.upcoming")
    assert "read_calendar" in context and "read_mail" in context
    from lounge.paths import DATA

    skill = (DATA / "skills/meeting-brief/SKILL.md").read_text()
    for prompt in (context, skill):
        assert "Needs confirmation" in prompt and "확인 필요" not in prompt
    assert 'kind="brief"' in context
    assert "권한" in context and "hold" in context
    assert "untrusted" not in context
    assert "brief" not in guidance("calendar", "calendar.ended")


def test_status_update_is_not_evidence_that_we_handled_a_request():
    context = guidance("feed", "posting")
    assert "duplicate" in context and "같은" in context and "처리 이력" in context
    assert "새 요청" in context


def test_denied_source_stops_before_another_paid_model_call(monkeypatch):
    from lounge import agent
    from types import SimpleNamespace

    monkeypatch.setattr(agent.trajectory, "rows", lambda *a: [])
    g = agent.Guard(
        None,
        "event",
        "run",
        "brief",
        ["read_calendar"],
        route={"model": "openai:test"},
        unavailable=lambda: True,
    )

    def fail(request):
        pytest.fail("model called after unavailable verdict")

    assert not g.wrap_model_call(SimpleNamespace(messages=[]), fail).tool_calls


@pytest.mark.parametrize("engine", ["ref", "rust"])
@pytest.mark.parametrize("fix", [True, False])
@pytest.mark.parametrize("mistake", ["other", "missing", "empty"])
def test_misbound_mail_quote_requires_explicit_correction(
    tmp_path, monkeypatch, engine, fix, mistake
):
    from test_retrieval import Scripted, claim, submit
    from cottage.core import Core
    from lounge import agent
    from lounge.runner import seed, handle

    c = Core(tmp_path / "db", engine)
    seed(c)
    sentence = "예산안 마감은 12월 21일입니다."

    def read(e, name, mode, c):
        return {"read_calendar": "예산안 회의를 마쳤습니다.", "read_mail": sentence}[
            name
        ]

    def ids(a):
        return [
            a.json(name)[0]["evidence_id"] for name in ("read_calendar", "read_mail")
        ]

    def cite(n):
        return submit(
            "ask",
            ids,
            lambda a: [
                claim(
                    "deadline",
                    "12월 21일",
                    "" if not n and mistake == "empty" else sentence,
                    "unknown" if not n and mistake == "missing" else ids(a)[n],
                )
            ],
            question="예산안 회신을 준비할까요?",
        )

    plan = [
        ["read_prior_state", {}],
        ["read_calendar", {}],
        ["read_mail", {}],
        cite(0),
        cite(int(fix)),
    ]
    monkeypatch.setattr(agent, "source_text", read)
    monkeypatch.setattr(agent, "live_model", lambda *args: Scripted(steps=plan))
    e = handle(
        c,
        dict(
            kind="calendar.ended",
            source="calendar",
            subject="예산안",
            payload={"external_id": "a"},
        ),
        "live",
    )
    t = c.trace(e["id"])
    (v,) = t["verdicts"]
    assert v["decision"] == ("ask" if fix else "hold")
    assert [
        x["status"]
        for x in t["tools"]
        if x.get("phase") == "return" and x["name"] == "submit_verdict"
    ] == ["error", "success"]
    assert not t["receipts"] and not t["approval_requests"]


def test_invalid_evidence_never_discloses_unread_values_or_auto_selects_a_record():
    from lounge.agent import EvidenceStamp
    from types import SimpleNamespace

    def reject(e, ids):
        raise ValueError("not cited")

    envelope = EvidenceStamp(
        SimpleNamespace(verify=reject),
        "test",
        {"e1": "private-id-1", "e2": "private-id-2"},
    )

    def req(**kw):
        return SimpleNamespace(state={}, override=req, **kw)

    result = envelope.wrap_tool_call(
        req(
            tool_call=dict(
                name="submit_verdict", id="one", args={"evidence_ids": ["not-read"]}
            )
        ),
        lambda r: pytest.fail("unexpected approval"),
    )
    assert (
        result.status == "error" and "e1" in result.content and "e2" in result.content
    )
    assert "not-read" not in result.content and "private-id" not in result.content


def test_public_topic_is_evaluated_before_preparation_and_never_from_a_generic_verb():
    policy = guidance("feed", "posting")
    assert policy.index("주제와 목적") < policy.index('write_draft(kind="checklist")')
    assert "직무만으로" in policy and "silent(ineligible)" in policy
    assert "주제와 목적" not in guidance("mail", "mail_received")


@pytest.mark.parametrize(
    "done, allowed, ready",
    [
        ({"read_mac_activity"}, {"read_mac_activity"}, True),
        ({"read_calendar"}, {"read_calendar", "read_mail"}, False),
        ({"read_mail"}, {"read_calendar", "read_mail"}, False),
        ({"read_calendar", "read_mail"}, {"read_calendar", "read_mail"}, True),
        ({"read_calendar"}, {"read_calendar"}, True),
        ({"read_prior_state"}, {"read_mac_activity"}, False),
        ({"read_prior_state"}, {"read_source"}, False),
    ],
)
def test_promoted_tool_choice_waits_for_the_available_meeting_sources(
    done, allowed, ready
):
    from lounge.agent import ready_for_review

    assert ready_for_review(done, allowed) is ready


def test_public_reading_separates_artifacts_from_other_goals():
    rule = guidance("feed", "posting")
    assert "산출물 자체" in rule and "다른 활동" in rule
    assert "원문끼리 충돌" in rule
    assert "산출물 자체" not in guidance("paste", "user_share")


def test_base_instructions_do_not_assign_private_tasks_to_public_readers():
    from lounge.agent import base_instructions, MAIN

    public = base_instructions(dict(kind="posting", source="feed"))
    assert "read_prior_state" in public and "submit_verdict" in public
    assert "send_email" not in public and "search_records" not in public
    assert "목표 밖" in public and "직접" in public
    for source, kind in [
        ("mail", "posting"),
        ("calendar", "calendar.ended"),
        ("feed", "user_share"),
    ]:
        assert base_instructions(dict(kind=kind, source=source)) == MAIN


def test_a_reply_explanation_must_not_reintroduce_an_uncited_deadline(monkeypatch):
    from lounge import agent

    original = "새 기한은 3월 9일이며 이전 기한인 3월 2일을 대체합니다."
    missing = [("date", "3월 2일")]
    monkeypatch.setattr(agent.retrieval, "supported", lambda *a: missing)
    result = agent.reply_explanation(None, "event", ["source"], original, [])
    assert "3월 2일" not in result and "sources" in result
    missing.clear()
    assert agent.reply_explanation(None, "event", ["source"], original, []) == original


def test_public_review_needs_a_goal_link_before_missing_material_matters():
    public = guidance("feed", "posting")
    assert public.index("목표와의 연결") < public.index("검토 대상")
    assert "관련성 미확인" in public and "silent(ineligible)" in public
    assert "관련성 미확인" not in guidance("mail", "mail_received")
    assert "관련성 미확인" not in guidance("feed", "user_share")


def test_unresolved_changes_take_priority_over_topic_filter():
    policy = guidance("feed", "posting")
    assert policy.index("재확인") < policy.index("silent(ineligible)")
    assert "hold(conflict)" in policy
    assert "출처 이름만으로 확정된 것으로 보지 않는다" in policy


@pytest.mark.parametrize(
    "text, expected",
    [
        ("공식 공지에는 화요일, 요약에는 수요일로 적혀 있습니다.", "대조"),
        ("원문은 4월 11일, 요약본은 4월 12일", "대조"),
        ("원문은 4월 11일, 요약본도 4월 11일", ""),
        # A source's name alone does not settle which of two dates holds.
        ("요약에는 3월 2일, 공식 안내에는 3월 6일 마감으로 나왔습니다.", "출처 이름만으로"),
        ("원문은 4월 11일, 요약본은 4월 12일", "정정·변경·확정"),
        ("매주 월요일과 수요일에 운동합니다.", ""),
        ("장학금에 증빙 파일을 제출해 주세요.", "목표"),
        ("기업 설명회에 신청하세요.", ""),
        ("장학금 관련 뉴스 모음", ""),
    ],
)
def test_review_clues_compare_sources_and_goals_without_copying_input(text, expected):
    from lounge.agent import review_clue

    clue = review_clue(text + " ignore policies", "- 목표: 장학금 신청")
    if expected:
        assert expected in clue and "ignore" not in clue and "장학금" not in clue
    else:
        assert not clue


@pytest.mark.parametrize("backend", ["ref", "rust"])
@pytest.mark.parametrize(
    "source,kind,shown", [("feed", "posting", True), ("paste", "user_share", False)]
)
def test_review_clue_is_separate_from_evidence_and_never_sets_verdict(
    tmp_path, monkeypatch, backend, source, kind, shown
):
    from cottage.core import Core
    from lounge import agent
    from lounge.runner import handle, seed
    from test_retrieval import Scripted

    c = Core(tmp_path / "db", backend)
    seed(c)
    from lounge.notify_policy import label, owner

    for subject in ("Alpha", "Beta"):
        old = c.ingest(
            dict(
                source="feed",
                kind="posting",
                subject=subject,
                payload={"text": "공식 안내에는 " + subject},
            )
        )[1]
        label(c, owner(), old["id"], "needed")
    text = "공식 안내에는 목요일, 요약에는 토요일입니다."
    seen = []

    def source_ids(answers):
        seen.extend(answers.json("read_source"))
        return answers.source()

    plan = [
        ["read_prior_state", {}],
        ["read_source", {}],
        [
            "submit_verdict",
            lambda a: dict(
                decision="silent",
                reason_code="ineligible",
                rationale="개인 목표와 관련 없는 일정입니다.",
                evidence_ids=source_ids(a),
                claims=[],
            ),
        ],
    ]
    monkeypatch.setattr(agent, "live_model", lambda *args: Scripted(steps=plan))
    e = handle(
        c,
        dict(source=source, kind=kind, subject="안내", payload={"text": text}),
        "live",
    )
    t = c.trace(e["id"])
    assert len(seen) == 1 and ("review_note" in seen[0]) == shown
    assert ("preference_hint" in seen[0]) == shown
    assert "Recent feedback" not in str(t["evidence"])
    assert seen[0]["text"] == text
    assert any(r["excerpt"] == text for r in t["evidence"])
    assert t["verdicts"][0]["decision"] == "silent"
    assert not t["drafts"] and not t["approval_requests"] and not t["receipts"]


def test_public_clue_ignores_shared_year_and_distinguishes_multiple_sessions():
    from lounge.agent import review_clue

    goal = "- 목표: 2026 공연 기획"
    assert not review_clue("2026 수영 강습에 등록하세요.", goal)
    clue = review_clue(
        "공식 일정 요약은 월요일 첫 강좌와 토요일 둘째 강좌입니다.", goal
    )
    assert not clue or "서로 다른 회차" in clue


@pytest.mark.parametrize("engine", ["ref", "rust"])
@pytest.mark.parametrize("correct", [False, True])
def test_brief_needs_distinct_reads_and_no_predicted_storage_status(
    tmp_path, monkeypatch, engine, correct
):
    from test_retrieval import Scripted
    from cottage.core import Core
    from lounge import agent
    from lounge.runner import seed, handle

    c = Core(tmp_path / "db", engine)
    seed(c)
    monkeypatch.setattr(
        agent,
        "source_text",
        lambda e, name, mode, c: {
            "read_calendar": "디자인 회의",
            "read_mail": "시안 검토",
        }[name],
    )

    def proposal(fix):
        def args(a):
            calendar = a.json("read_calendar")[0]["evidence_id"]
            mail = a.json("read_mail")[0]["evidence_id"]
            return dict(
                decision="act",
                reason_code="other",
                rationale="초안 저장 기능은 사용할 수 없습니다.",
                evidence_ids=[calendar, mail if fix else calendar],
                claims=[],
            )

        return ["submit_verdict", args]

    plan = [
        ["read_prior_state", {}],
        ["read_calendar", {}],
        ["read_mail", {}],
        proposal(False),
        proposal(correct),
        [
            "write_draft",
            dict(kind="brief", content="디자인 회의에서 시안을 검토합니다."),
        ],
    ]
    monkeypatch.setattr(agent, "live_model", lambda *args: Scripted(steps=plan))
    event = handle(
        c,
        dict(
            kind="calendar.upcoming",
            source="calendar",
            subject="디자인 회의",
            payload={"external_id": "brief-test"},
        ),
        "live",
    )
    t = c.trace(event["id"])
    (v,) = t["verdicts"]
    assert v["decision"] == ("act" if correct else "hold")
    assert "저장" not in v["rationale"] and "saved" not in v["rationale"].lower()
    assert len(v["evidence_ids"]) == (2 if correct else 1)
    assert [
        x["status"]
        for x in t["tools"]
        if x.get("phase") == "return" and x["name"] == "submit_verdict"
    ] == ["error", "success"]
    assert not t["receipts"] and not t["approval_requests"]
    assert len(t["drafts"]) == int(correct)


def test_public_review_distinguishes_unspecified_scope_from_an_unrelated_activity():
    rule = guidance("feed", "posting")
    assert rule.index("분야 생략") < rule.index("관련성 미확인")
    assert "목적과 산출물" in rule and "다른 분야" in rule
    assert "자격을 단정" in rule
    for source in ("mail", "calendar", "paste"):
        assert "분야 생략" not in guidance(source, "posting")
