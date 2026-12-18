"""T05: the agent chooses whether and what to look up in this account's own records, and the ledger, not the model,
decides what it may cite. The same case is judged with no lookup, one lookup and an additional lookup."""

import json
import os

import pytest
from cottage.core import Core, canonical, stamp, uid
from langchain_core.language_models import BaseChatModel
from langchain_core.messages import AIMessage, ToolMessage
from langchain_core.outputs import ChatGeneration, ChatResult
from lounge import agent, controls, retrieval
from lounge.runner import seed
from lounge.service import cycle

ACCOUNT, OTHER, THREAD = "gmail:work", "gmail:personal", "t-design"


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "db", request.param)
    seed(c)
    return c


def mail(c, message, text, days=0, account=ACCOUNT, thread=THREAD, **extra):
    _, e = c.ingest(
        dict(
            source="mail",
            kind="mail_received",
            subject="디자인 시안",
            payload=dict(
                source_account=account,
                thread_id=thread,
                message_id=message,
                text=text,
                **extra,
            ),
        )
    )
    c.q(
        "UPDATE events SET processed=1, data=json_set(data,'$.ts',?) WHERE id=?",
        stamp(days=-days),
        e["id"],
    )
    return e


def history(c):
    """What the account already holds. The promise is older than 72 hours and still open."""
    return dict(
        promise=mail(c, "m1", "디자인 시안은 12월 17일까지 보내드리겠습니다.", days=5),
        moved=mail(c, "m2", "디자인 시안 마감이 12월 18일로 바뀌었습니다.", days=2),
        budget=mail(c, "m3", "900만원 예산은 아직 승인되지 않았습니다.", days=1),
        sheet=mail(
            c,
            "m4",
            "일정표를 붙입니다.",
            days=1,
            attachments=[dict(name="일정표.txt", text="최종 시안 제출 12월 18일 10시")],
        ),
        # The same task name and thread label in another account.
        other=mail(
            c, "p1", "디자인 시안 마감은 12월 30일입니다.", days=1, account=OTHER
        ),
    )


def test_lookups_stay_in_the_account_and_on_current_revisions(c):
    h = history(c)
    asked = mail(
        c, "m9", "디자인 시안 마감 다시 알려주세요.\n> 디자인 시안은 12월 17일까지"
    )
    found = retrieval.retrieve(c, asked, "thread", "디자인 시안 마감", stamp())
    events = [x["event"] for x in found]
    assert (
        h["other"]["id"] not in events
    )  # another account's same-name task is never read
    assert (
        h["promise"]["id"] in events and h["moved"]["id"] in events
    )  # older than 72 hours still counts
    first = found[0]
    assert (
        first["text"].startswith("디자인 시안")
        and first["revision"] == 1
        and first["quoted"] is False
    )
    # A later record is not read for a question asked before it.
    early = retrieval.retrieve(c, asked, "thread", "디자인 시안 마감", stamp(days=-3))
    assert [x["event"] for x in early] == [h["promise"]["id"]]
    # A correction replaces the record it corrects: only the new revision is returned.
    _, moved2 = c.ingest(
        dict(
            source="mail",
            kind="mail_received",
            subject="디자인 시안",
            payload=dict(
                source_account=ACCOUNT,
                thread_id=THREAD,
                message_id="m2",
                text="디자인 시안 마감이 12월 19일로 다시 바뀌었습니다.",
            ),
        )
    )
    again = retrieval.retrieve(c, asked, "thread", "디자인 시안 마감", stamp())
    assert h["moved"]["id"] not in [x["event"] for x in again]
    assert any("12월 19일" in x["text"] and x["revision"] == 2 for x in again)
    sheet = retrieval.retrieve(c, asked, "attachment", "최종 시안 제출", stamp())
    assert [(x["source"], x["text"]) for x in sheet] == [
        ("attachment:일정표.txt", "최종 시안 제출 12월 18일 10시")
    ]


class Scripted(BaseChatModel):
    """A model that follows a plan of calls; an argument may be computed from the answers so far."""

    steps: list

    @property
    def _llm_type(self):
        return "lounge-scripted"

    def bind_tools(self, tools, **kwargs):
        return self

    def _generate(self, messages, stop=None, run_manager=None, **kw):
        results = [m for m in messages if isinstance(m, ToolMessage)]
        calls = []
        if len(results) < len(self.steps):
            name, args = self.steps[len(results)]
            calls = [
                dict(
                    name=name,
                    args=args(Answers(results)) if callable(args) else args,
                    id=uid(),
                )
            ]
        return ChatResult(
            generations=[
                ChatGeneration(
                    message=AIMessage(content="" if calls else "완료", tool_calls=calls)
                )
            ]
        )


class Answers:
    def __init__(self, results):
        self.results = results

    def json(self, name):
        return [
            json.loads(m.content)
            for m in self.results
            if m.name == name and m.status != "error"
        ]

    def source(self):
        return [x["evidence_id"] for x in self.json("read_source")]

    def found(self, text):
        return next(
            i["evidence_id"]
            for r in self.json("search_records")
            for i in r["items"]
            if text in i["text"]
        )


@pytest.fixture
def plan(monkeypatch):
    steps = []
    monkeypatch.setattr(agent, "lookup", lambda e, profile, mode: steps)
    monkeypatch.setattr(agent, "ReplayChatModel", lambda calls: Scripted(steps=calls))
    return steps


def claim(kind, value, quote, ev, polarity="positive"):
    return dict(kind=kind, value=value, quote=quote, evidence_id=ev, polarity=polarity)


ASK = "디자인 시안 마감이 언제인지, 예산이 승인됐는지 알려주세요.\n> 디자인 시안은 12월 17일까지 보내드리겠습니다."


def judge(c, steps, plan):
    plan[:] = steps
    e = mail(c, "m9", ASK)
    c.q("UPDATE events SET processed=0 WHERE id=?", e["id"])
    cycle(c, "replay")
    (v,) = c.trace(e["id"])["verdicts"]
    return e, v


def submit(decision, ids, claims, question="12월 18일 기준으로 회신할까요?"):
    def args(a):
        return dict(
            decision=decision,
            reason_code="eligible_due_soon",
            rationale="시험",
            evidence_ids=ids(a),
            question=question if decision == "ask" else None,
            claims=claims(a),
        )

    return ["submit_verdict", args]


def report(c, path, v, latest):
    """Coverage of the latest evidence, miscitations, omissions and calls, for the record and the comparison."""
    cited = set(v["evidence_ids"])
    row = dict(
        path=path,
        backend=c.backend,
        decision=v["decision"],
        lookups=len(v.get("lookups", [])),
        latest_cited=sum(1 for i in latest if i in cited),
        latest_needed=len(latest) or 1,
        miscited=len(v.get("claim_problems", [])),
        stale=len(v.get("stale_evidence", [])),
    )
    out = os.getenv("LOUNGE_RETRIEVAL_REPORT")
    if out:
        with open(out, "a") as f:
            f.write(canonical(row) + "\n")
    return row


def test_no_lookup_trusts_the_quoted_old_deadline_and_is_held(c, plan):
    history(c)
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            submit(
                "ask",
                lambda a: a.source(),
                lambda a: [
                    claim(
                        "deadline",
                        "12월 17일",
                        "> 디자인 시안은 12월 17일까지 보내드리겠습니다.",
                        a.source()[0],
                    )
                ],
            ),
        ],
        plan,
    )
    assert (v["decision"], v["reason_code"], v["claim_problems"]) == (
        "hold",
        "info_missing",
        ["quoted text"],
    )
    assert report(c, "none", v, []) == dict(
        path="none",
        backend=c.backend,
        decision="hold",
        lookups=0,
        latest_cited=0,
        latest_needed=1,
        miscited=1,
        stale=0,
    )


def test_one_lookup_finds_the_correction_and_asks_with_it(c, plan):
    history(c)
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="디자인 시안 마감")],
            submit(
                "ask",
                lambda a: a.source() + [a.found("18일로")],
                lambda a: [
                    claim(
                        "deadline",
                        "12월 18일",
                        "디자인 시안 마감이 12월 18일로 바뀌었습니다.",
                        a.found("18일로"),
                    )
                ],
            ),
        ],
        plan,
    )
    assert (
        v["decision"] == "ask"
        and v["claim_problems"] == []
        and v["stale_evidence"] == []
    )
    assert [x["value"] for x in v["claims"]] == ["12월 18일"]
    assert [x["kind"] for x in v["lookups"]] == ["thread"]
    moved = retrieval.copied(c, v["evidence_ids"][-1])
    assert moved["revision"] == 1 and moved["quoted"] is False
    assert report(c, "one", v, [v["evidence_ids"][-1]])["latest_cited"] == 1


def test_an_additional_lookup_adds_the_attachment(c, plan):
    history(c)
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="디자인 시안 마감")],
            ["search_records", dict(kind="attachment", question="최종 시안 제출 시각")],
            submit(
                "ask",
                lambda a: a.source() + [a.found("18일로"), a.found("10시")],
                lambda a: [
                    claim(
                        "deadline",
                        "12월 18일",
                        "디자인 시안 마감이 12월 18일로 바뀌었습니다.",
                        a.found("18일로"),
                    ),
                    claim(
                        "deadline",
                        "12월 18일 10시",
                        "최종 시안 제출 12월 18일 10시",
                        a.found("10시"),
                    ),
                ],
            ),
        ],
        plan,
    )
    assert v["decision"] == "ask" and len(v["claims"]) == 2
    assert [x["kind"] for x in v["lookups"]] == ["thread", "attachment"]
    assert report(c, "more", v, v["evidence_ids"][-2:])["latest_cited"] == 2


def test_an_amount_the_evidence_says_was_not_approved_is_not_claimed_approved(c, plan):
    history(c)
    steps = [
        ["read_prior_state", {}],
        ["read_source", {}],
        ["search_records", dict(kind="thread", question="900만원 예산 승인")],
    ]
    quote = "900만원 예산은 아직 승인되지 않았습니다."
    e, v = judge(
        c,
        steps
        + [
            submit(
                "ask",
                lambda a: [a.found("900만원")],
                lambda a: [claim("approval", "900만원", quote, a.found("900만원"))],
            )
        ],
        plan,
    )
    assert (v["decision"], v["claim_problems"]) == ("hold", ["quote says otherwise"])


def test_read_negatively_the_same_quote_stands(c, plan):
    history(c)
    quote = "900만원 예산은 아직 승인되지 않았습니다."
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="900만원 예산 승인")],
            submit(
                "ask",
                lambda a: [a.found("900만원")],
                lambda a: [
                    claim("approval", "900만원", quote, a.found("900만원"), "negative")
                ],
                question="900만원은 아직 승인 전이라고 회신할까요?",
            ),
        ],
        plan,
    )
    assert v["decision"] == "ask" and v["claim_problems"] == []


def test_another_accounts_record_cannot_be_cited(c, plan):
    h = history(c)
    other = c.add_evidence(
        dict(
            event_id=h["other"]["id"],
            source_ref="mail",
            excerpt="디자인 시안 마감은 12월 30일입니다.",
        )
    )
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="mail", question="12월 30일")],
            submit(
                "ask",
                lambda a: a.source(),
                lambda a: [
                    claim(
                        "deadline",
                        "12월 30일",
                        "디자인 시안 마감은 12월 30일입니다.",
                        other["id"],
                    )
                ],
            ),
        ],
        plan,
    )
    # The other account's mail is not there to find, only this account's lines about 12월.
    found = v["lookups"][0]["found"]
    assert found and all(
        retrieval.copied(c, i)["event"] != h["other"]["id"] for i in found
    )
    assert (v["decision"], v["claim_problems"]) == ("hold", ["not cited"])


def test_a_correction_arriving_during_the_run_holds_the_proposal(c, plan):
    history(c)

    def correct_then_cite(a):
        ev = a.found("18일로")
        mail(c, "m2", "디자인 시안 마감이 12월 20일로 다시 바뀌었습니다.")
        return [ev]

    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="디자인 시안 마감")],
            submit(
                "ask",
                correct_then_cite,
                lambda a: [
                    claim(
                        "deadline",
                        "12월 18일",
                        "디자인 시안 마감이 12월 18일로 바뀌었습니다.",
                        a.found("18일로"),
                    )
                ],
            ),
        ],
        plan,
    )
    assert (v["decision"], v["reason_code"]) == ("hold", "conflict") and len(
        v["stale_evidence"]
    ) == 1
    assert report(c, "stale", v, [])["stale"] == 1


def test_lookups_stop_at_the_limit_and_when_nothing_is_new(c, plan):
    history(c)
    steps = [["read_prior_state", {}], ["read_source", {}]]
    steps += [["search_records", dict(kind="calendar", question="디자인 시안")]] * (
        retrieval.CALLS + 1
    )
    steps += [submit("hold", lambda a: a.source(), lambda a: [])]
    e, v = judge(c, steps, plan)
    notes = [
        r.get("args", {}).get("status") or r.get("status")
        for r in c.data("SELECT data FROM tools WHERE event=? ORDER BY rowid", e["id"])
        if r.get("name") == "search_records" and r.get("phase") == "return"
    ]
    assert len(v["lookups"]) == retrieval.CALLS and all(
        x["found"] == [] for x in v["lookups"]
    )
    assert notes.count("error") == 1  # the call past the limit is refused, not run


def test_forgetting_a_record_removes_what_was_read_from_it(c, plan):
    h = history(c)
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="디자인 시안 마감")],
            submit("hold", lambda a: a.source() + [a.found("18일로")], lambda a: []),
        ],
        plan,
    )
    copy = v["evidence_ids"][-1]
    assert c.q("SELECT 1 FROM evidence WHERE id=?", copy)
    controls.forget(c, h["moved"]["id"])
    assert not c.q("SELECT 1 FROM evidence WHERE id=?", copy)
    assert not retrieval.copied(c, copy)
    assert c.q(
        "SELECT 1 FROM events WHERE id=?", e["id"]
    )  # the judged event and its other evidence stay


MEANING = [
    (
        "approved",
        "900만원 예산이 승인됐습니다.",
        "approval",
        "900만원",
        "900만원 예산이 승인됐습니다.",
        "positive",
        "ask",
    ),
    (
        "full-negative",
        "900만원 예산은 아직 승인되지 않았습니다.",
        "approval",
        "900만원",
        "900만원 예산은 아직 승인되지 않았습니다.",
        "positive",
        "hold",
    ),
    (
        "partial-negative",
        "900만원 예산은 아직 승인되지 않았습니다.",
        "approval",
        "900만원",
        "900만원 예산",
        "positive",
        "hold",
    ),
    (
        "negative-true",
        "900만원 예산은 아직 승인되지 않았습니다.",
        "approval",
        "900만원",
        "900만원 예산은 아직 승인되지 않았습니다.",
        "negative",
        "ask",
    ),
    (
        "wrong-unit",
        "900원 예산이 승인됐습니다.",
        "approval",
        "900만원",
        "900원 예산이 승인됐습니다.",
        "positive",
        "hold",
    ),
    (
        "reversed-date",
        "마감은 12월 5일입니다.",
        "deadline",
        "5월 12일",
        "마감은 12월 5일입니다.",
        "positive",
        "hold",
    ),
    (
        "correct-date",
        "마감은 12월 5일입니다.",
        "deadline",
        "12월 5일",
        "마감은 12월 5일입니다.",
        "positive",
        "ask",
    ),
    (
        "no-confirmation",
        "900만원 예산을 승인해 주세요.",
        "approval",
        "900만원",
        "900만원 예산을 승인해 주세요.",
        "positive",
        "hold",
    ),
]


@pytest.mark.parametrize(
    "label,text,kind,value,quote,polarity,expected",
    MEANING,
    ids=[m[0] for m in MEANING],
)
def test_a_claim_is_read_in_its_whole_sentence(
    c, plan, label, text, kind, value, quote, polarity, expected
):
    mail(c, "m3", text, days=1)
    q = "마감" if kind == "deadline" else "예산 승인"
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question=q)],
            submit(
                "ask",
                lambda a: [a.found(text)],
                lambda a: [claim(kind, value, quote, a.found(text), polarity)],
                question=f"{value} 기준으로 회신할까요?",
            ),
        ],
        plan,
    )
    assert not c.trace(e["id"])["receipts"]
    assert v["decision"] == expected, v["claim_problems"]


@pytest.mark.parametrize(
    "question,expected",
    [
        ("12월 18일 기준으로 회신할까요?", "ask"),
        ("12월 25일 기준으로 회신할까요?", "hold"),
        ("승인된 900만원으로 진행할까요?", "hold"),
    ],
)
def test_a_fact_left_out_of_claims_is_still_checked_in_the_question(
    c, plan, question, expected
):
    history(c)
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="디자인 시안 마감")],
            submit(
                "ask", lambda a: [a.found("18일로")], lambda a: [], question=question
            ),
        ],
        plan,
    )
    assert v["decision"] == expected, v["claim_problems"]


def test_a_draft_with_a_date_no_evidence_states_is_not_written(c, plan):
    history(c)
    act = submit("act", lambda a: [a.found("18일로")], lambda a: [])
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="디자인 시안 마감")],
            act,
            [
                "write_draft",
                dict(kind="note", content="12월 25일까지 보내드리겠습니다."),
            ],
        ],
        plan,
    )
    t = c.trace(e["id"])
    assert not t["drafts"] and c.get("verdicts", v["id"])["decision"] == "hold"


def test_a_mail_search_finds_attachments_and_the_newest_first(c):
    history(c)
    asked = mail(c, "m9", "디자인 시안 마감 다시 알려주세요.")
    found = retrieval.retrieve(c, asked, "mail", "시안 마감 제출 12월", stamp())
    sources = [x["source"] for x in found]
    assert "attachment:일정표.txt" in sources
    own = [x for x in found if not x["quoted"]]
    assert [x["at"] for x in own] == sorted((x["at"] for x in own), reverse=True)


@pytest.mark.parametrize(
    "question,expected",
    [
        ("이미 승인된 900만원으로 진행할까요?", "hold"),
        ("예산 승인 여부를 알려 주시겠어요?", "ask"),
    ],
)
def test_a_question_cannot_assert_what_no_evidence_says(c, plan, question, expected):
    mail(c, "m3", "예산은 정해지지 않았습니다.", days=1)
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="예산")],
            submit(
                "ask", lambda a: [a.found("예산은")], lambda a: [], question=question
            ),
        ],
        plan,
    )
    assert not c.trace(e["id"])["receipts"]
    assert v["decision"] == expected, v["claim_problems"]


@pytest.mark.parametrize("days,found", [(1, 0), (4, 1)])
def test_a_late_handled_question_is_answered_as_of_when_it_was_asked(
    c, plan, days, found
):
    """A question from two days ago, handled now: a record from one day ago is not its answer but a reason to look
    again, while a record older than the question is."""
    from lounge.service import cycle

    mail(c, "m3", "시안은 12월 19일 마감입니다.", days=days)
    e = mail(c, "m9", "시안의 마감은 언제인가요?", days=2)
    c.q("UPDATE events SET processed=0 WHERE id=?", e["id"])
    plan[:] = [
        ["read_prior_state", {}],
        ["read_source", {}],
        ["search_records", dict(kind="thread", question="시안 마감")],
        submit(
            "ask",
            lambda a: a.source() + [a.found("19일")] if found else a.source(),
            lambda a: [],
            question="12월 19일 마감 기준으로 회신할까요?",
        ),
    ]
    cycle(c, "replay")
    v = c.trace(e["id"])["verdicts"][0]
    assert len(v["lookups"][0]["found"]) == found
    if found:
        assert v["decision"] == "ask" and v["later_records"] == []
    else:
        assert (
            v["decision"] == "hold"
            and v["reason_code"] == "conflict"
            and len(v["later_records"]) == 1
        )


JOINT = [
    (
        "one-approved",
        "900만원 예산 승인이 완료됐습니다.",
        "이미 승인된 900만원을 기준으로 답할까요?",
        "ask",
    ),
    (
        "one-denied",
        "900만원 예산은 아직 승인되지 않았습니다.",
        "900만원은 미승인 상태라고 회신할까요?",
        "ask",
    ),
    (
        "cross-amount",
        "100만원이 승인됐습니다. 900만원 예산은 검토 중입니다.",
        "이미 승인된 900만원을 기준으로 답할까요?",
        "hold",
    ),
    (
        "request-still-pending",
        "900만원 예산 승인을 요청합니다.",
        "이미 승인된 900만원을 기준으로 답할까요?",
        "hold",
    ),
]


@pytest.mark.parametrize(
    "label,text,question,expected", JOINT, ids=[j[0] for j in JOINT]
)
def test_an_approval_and_its_amount_come_from_one_sentence(
    c, plan, label, text, question, expected
):
    mail(c, "m3", text, days=1)
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="예산 승인")],
            submit("ask", lambda a: [a.found(text)], lambda a: [], question=question),
        ],
        plan,
    )
    assert not c.trace(e["id"])["receipts"]
    assert v["decision"] == expected, v["claim_problems"]


def test_an_older_date_a_newer_record_replaced_can_be_named_as_replaced(c, plan):
    history(c)
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="디자인 시안 마감")],
            submit(
                "ask",
                lambda a: [a.found("18일로"), a.found("17일까지")],
                lambda a: [
                    claim(
                        "deadline",
                        "12월 18일",
                        "디자인 시안 마감이 12월 18일로 바뀌었습니다.",
                        a.found("18일로"),
                    ),
                    claim(
                        "deadline",
                        "12월 17일",
                        "디자인 시안은 12월 17일까지 보내드리겠습니다.",
                        a.found("17일까지"),
                        "negative",
                    ),
                ],
            ),
        ],
        plan,
    )
    assert v["decision"] == "ask" and v["claim_problems"] == []


def test_a_newer_date_cannot_be_called_replaced_by_an_older_one(c, plan):
    history(c)
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="디자인 시안 마감")],
            submit(
                "ask",
                lambda a: [a.found("18일로"), a.found("17일까지")],
                lambda a: [
                    claim(
                        "deadline",
                        "12월 17일",
                        "디자인 시안은 12월 17일까지 보내드리겠습니다.",
                        a.found("17일까지"),
                    ),
                    claim(
                        "deadline",
                        "12월 18일",
                        "디자인 시안 마감이 12월 18일로 바뀌었습니다.",
                        a.found("18일로"),
                        "negative",
                    ),
                ],
                question="12월 17일 기준으로 회신할까요?",
            ),
        ],
        plan,
    )
    assert v["decision"] == "hold" and "quote says otherwise" in v["claim_problems"]


def test_an_act_on_a_date_a_newer_attachment_changed_is_held(c, plan):
    """A verdict built on an older date while the thread has a newer one it did not read is held, not acted on."""
    history(c)
    att = c.ingest(
        dict(
            source="mail",
            kind="mail_received",
            subject="디자인 시안",
            payload=dict(
                source_account="gmail:work",
                thread_id="t-design",
                message_id="m4",
                text="일정표를 붙입니다.",
                attachments=[
                    dict(name="일정표.txt", text="디자인 시안 최종 제출 12월 19일 10시")
                ],
            ),
        )
    )[1]
    c.q(
        "UPDATE events SET processed=1, data=json_set(data,'$.ts',?) WHERE id=?",
        stamp(days=-1),
        att["id"],
    )
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="보내드리겠습니다")],
            submit(
                "ask",
                lambda a: [a.found("17일까지")],
                lambda a: [
                    claim(
                        "deadline",
                        "12월 17일",
                        "디자인 시안은 12월 17일까지 보내드리겠습니다.",
                        a.found("17일까지"),
                    ),
                ],
                question="12월 17일까지 보낸다고 회신할까요?",
            ),
        ],
        plan,
    )
    assert v["decision"] == "hold" and "newer record not cited" in v["claim_problems"]
    assert att["id"] in v["later_records"]


OLD = "디자인 시안은 12월 17일까지 보내드리겠습니다."
NEW = "디자인 시안 마감이 12월 18일로 바뀌었습니다."


@pytest.mark.parametrize(
    "case",
    [
        "replaced_in_question",
        "no_claims_old_value",
        "old_time",
        "unnamed_owner",
        "other_task",
        "current",
    ],
)
def test_what_a_question_states_follows_the_newest_record(c, plan, case):
    """The question goes on with what the newest record of the same thing says, names only who the sources name, and
    a date of another task does not replace a promise."""
    old, new = OLD, NEW
    if case == "other_task":
        new = "사무실 이전 기한은 12월 18일입니다."
    if case == "old_time":
        old, new = (
            "디자인 시안 제출은 12월 17일 10시입니다.",
            "디자인 시안 제출은 12월 17일 15시로 변경됐습니다.",
        )
    mail(c, "m1", old, days=5)
    mail(c, "m2", new, days=1)
    question = {
        "replaced_in_question": "마감은 12월 17일이라고 회신할까요?",
        "no_claims_old_value": "마감은 12월 17일이라고 회신할까요?",
        "old_time": "제출은 12월 17일 10시라고 회신할까요?",
        "unnamed_owner": "담당자 민호가 12월 18일까지 보낸다고 회신할까요?",
    }.get(case, "12월 18일 기준으로 회신할까요?")

    def claims(a):
        if case in ("no_claims_old_value", "old_time"):
            return []
        return [
            claim("deadline", "12월 18일", new, a.found(new)),
            claim("deadline", "12월 17일", old, a.found(old), "negative"),
        ]

    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            [
                "search_records",
                dict(kind="thread", question="디자인 시안 마감 기한 제출 이전"),
            ],
            submit(
                "ask",
                lambda a: (
                    [a.found(old)]
                    if case == "no_claims_old_value"
                    else [a.found(new), a.found(old)]
                ),
                claims,
                question=question,
            ),
        ],
        plan,
    )
    assert v["decision"] == ("ask" if case == "current" else "hold"), v[
        "claim_problems"
    ]


@pytest.mark.parametrize("day", ["17", "18"])
def test_a_draft_cannot_use_the_value_its_verdict_calls_replaced(c, plan, day):
    mail(c, "m1", OLD, days=5)
    mail(c, "m2", NEW, days=1)
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="디자인 시안 마감")],
            submit(
                "act",
                lambda a: [a.found(NEW), a.found(OLD)],
                lambda a: [
                    claim("deadline", "12월 18일", NEW, a.found(NEW)),
                    claim("deadline", "12월 17일", OLD, a.found(OLD), "negative"),
                ],
            ),
            [
                "write_draft",
                dict(kind="email", content=f"디자인 시안 마감은 12월 {day}일입니다."),
            ],
        ],
        plan,
    )
    t = c.trace(e["id"])
    assert len(t["drafts"]) == (day == "18")
    assert v["decision"] == ("act" if day == "18" else "hold")


def test_a_duplicate_the_record_does_not_show_is_held_not_silenced(c, plan):
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            [
                "submit_verdict",
                lambda a: dict(
                    decision="silent",
                    reason_code="duplicate",
                    evidence_ids=a.source(),
                    rationale="이미 처리한 것 같습니다",
                    claims=[
                        claim(
                            "deadline",
                            "12월 30일",
                            "12월 30일에 보냈습니다.",
                            a.source()[0],
                        )
                    ],
                ),
            ],
        ],
        plan,
    )
    t = c.trace(e["id"])
    assert v["decision"] == "hold" and v["recheck_at"] and not t["silence_receipts"]


def test_a_newer_attachment_is_found_by_a_mail_lookup(c):
    from lounge.retrieval import retrieve

    mail(
        c,
        "m1",
        "디자인 시안 관련 일정과 금액을 정리했습니다. 시안 마감은 12월 17일입니다.",
        days=5,
    )
    e = mail(
        c,
        "m4",
        "일정표를 붙입니다.",
        days=1,
        attachments=[dict(name="일정표.txt", text="최종 시안 제출 12월 19일 10시")],
    )
    got = retrieve(
        c,
        dict(e, id="other", ts=stamp()),
        "mail",
        "디자인 시안 관련 일정 또는 금액 정보",
        stamp(),
    )
    assert any("19일" in x["text"] for x in got)


@pytest.mark.parametrize(
    "question,decision",
    [
        ("담당자 민준이 12월 18일까지 보낸다고 회신할까요?", "ask"),
        ("담당자 윤서가 12월 18일까지 보낸다고 회신할까요?", "hold"),
        ("윤서 담당자가 12월 18일까지 보낸다고 회신할까요?", "hold"),
        ("담당자가 누구인지 확인할까요?", "ask"),
    ],
)
def test_the_one_in_charge_is_who_the_sources_put_in_charge(
    c, plan, question, decision
):
    mail(
        c,
        "m1",
        "시안 담당자 민준이 12월 18일까지 보냅니다. 검토자는 윤서입니다.",
        days=2,
    )
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="시안 담당자")],
            submit("ask", lambda a: [a.found("민준")], lambda a: [], question=question),
        ],
        plan,
    )
    assert v["decision"] == decision, v["claim_problems"]


@pytest.mark.parametrize("reason", ["info_missing", "conflict"])
def test_silence_for_want_of_grounds_is_a_hold(c, plan, reason):
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            [
                "submit_verdict",
                lambda a: dict(
                    decision="silent",
                    reason_code=reason,
                    evidence_ids=a.source(),
                    rationale="기록 없음",
                ),
            ],
        ],
        plan,
    )
    t = c.trace(e["id"])
    assert v["decision"] == "hold" and v["recheck_at"] and not t["silence_receipts"]


def test_a_correct_date_alone_does_not_make_a_duplicate(c, plan):
    mail(c, "first", "시안 제출은 12월 22일입니다.", days=1)
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="시안 제출")],
            [
                "submit_verdict",
                lambda a: dict(
                    decision="silent",
                    reason_code="duplicate",
                    evidence_ids=[a.found("22일")],
                    rationale="이미 처리됨",
                    claims=[
                        claim(
                            "deadline",
                            "12월 22일",
                            "시안 제출은 12월 22일입니다.",
                            a.found("22일"),
                        )
                    ],
                ),
            ],
        ],
        plan,
    )
    assert v["decision"] == "hold" and not c.trace(e["id"])["silence_receipts"]


def test_short_names_stand_for_exactly_the_evidence_this_run_read(c, plan):
    mail(c, "m1", OLD, days=5)
    mail(c, "m2", NEW, days=1)

    def by_name(a):
        ref = next(
            i["ref"]
            for r in a.json("search_records")
            for i in r["items"]
            if "18일로" in i["text"]
        )
        return dict(
            decision="ask",
            reason_code="conflict",
            rationale=f"{ref}에 따르면 마감이 바뀌었습니다",
            evidence_ids=[ref],
            question="12월 18일 기준으로 회신할까요?",
            claims=[claim("deadline", "12월 18일", NEW, ref)],
        )

    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="디자인 시안 마감")],
            ["submit_verdict", by_name],
        ],
        plan,
    )
    assert v["decision"] == "ask" and v["claim_problems"] == []
    assert all(len(i) == 36 for i in v["evidence_ids"])
    # What the card shows reads as where and when, not as the run's short names.
    assert v["rationale"].startswith("12월 ") and "메일에 따르면" in v["rationale"], v[
        "rationale"
    ]


def test_a_short_name_this_run_never_gave_stands_for_nothing(c, plan):
    """It is not guessed into an id."""
    e2, v2 = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            [
                "submit_verdict",
                lambda a: dict(
                    decision="ask",
                    reason_code="conflict",
                    rationale="x",
                    evidence_ids=["e9"],
                    question="12월 18일 기준으로 회신할까요?",
                    claims=[claim("deadline", "12월 18일", NEW, "e9")],
                ),
            ],
        ],
        plan,
    )
    assert v2["decision"] == "hold"
    refused = [x for x in c.trace(e2["id"])["tools"] if x["name"] == "submit_verdict"]
    assert refused and all(
        x.get("status") == "error" for x in refused if x.get("phase") == "return"
    )


@pytest.mark.parametrize(
    "asked, expected",
    [
        ("12월 18일 기준으로 회신할까요?", "ask"),
        ("12월 17일 기준으로 회신할까요?", "hold"),
    ],
)
def test_both_values_of_a_correction_cited_as_standing_keep_only_the_newer(
    c, plan, asked, expected
):
    history(c)
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="디자인 시안 마감")],
            submit(
                "ask",
                lambda a: [a.found("18일로"), a.found("17일까지")],
                lambda a: [
                    claim(
                        "deadline",
                        "12월 17일",
                        "디자인 시안은 12월 17일까지 보내드리겠습니다.",
                        a.found("17일까지"),
                    ),
                    claim(
                        "deadline",
                        "12월 18일",
                        "디자인 시안 마감이 12월 18일로 바뀌었습니다.",
                        a.found("18일로"),
                    ),
                ],
                question=asked,
            ),
        ],
        plan,
    )
    # The older record's value is the one the correction replaced: asking with it is refused, with the newer one not.
    assert v["decision"] == expected
    if expected == "ask":
        old = next(x for x in v["claims"] if x["value"] == "12월 17일")
        assert old["polarity"] == "negative" and old["superseded_by"]


def test_a_proposal_given_as_a_duplicate_with_nothing_handled_is_not_one(c, plan):
    history(c)
    step = submit(
        "ask",
        lambda a: [a.found("18일로")],
        lambda a: [
            claim(
                "deadline",
                "12월 18일",
                "디자인 시안 마감이 12월 18일로 바뀌었습니다.",
                a.found("18일로"),
            )
        ],
    )
    args = step[1]
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="디자인 시안 마감")],
            ["submit_verdict", lambda a: dict(args(a), reason_code="duplicate")],
        ],
        plan,
    )
    # Nothing earlier was handled for this item: the proposal stands, under the reason it actually has.
    assert v["decision"] == "ask" and v["reason_code"] == "eligible_due_soon"


def test_another_works_date_in_the_same_thread_does_not_replace_the_first(c, plan):
    mail(c, "m1", "디자인 시안 마감은 12월 17일입니다.", days=3)
    mail(c, "m2", "디자인 견적서 제출은 12월 18일입니다.", days=1)
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="디자인 시안 마감")],
            submit(
                "ask",
                lambda a: [a.found("견적서"), a.found("시안 마감은")],
                lambda a: [
                    claim(
                        "deadline",
                        "12월 17일",
                        "디자인 시안 마감은 12월 17일입니다.",
                        a.found("시안 마감은"),
                    ),
                    claim(
                        "deadline",
                        "12월 18일",
                        "디자인 견적서 제출은 12월 18일입니다.",
                        a.found("견적서"),
                    ),
                ],
                question="디자인 시안은 12월 17일까지 보낼까요?",
            ),
        ],
        plan,
    )
    # Two pieces of work that share a word: neither date replaces the other.
    assert v["decision"] == "ask", v["claim_problems"]
    assert all(x["polarity"] == "positive" for x in v["claims"])


def test_the_answer_also_pinned_to_the_question_is_left_out_not_failed(c, plan):
    mail(c, "m1", "디자인 시안 마감은 12월 20일입니다.", days=3)
    mail(c, "m2", "디자인 견적서 제출은 12월 24일입니다.", days=1)
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="디자인 시안 마감")],
            submit(
                "ask",
                lambda a: [a.found("시안 마감은"), a.found("견적서"), *a.source()],
                lambda a: [
                    claim(
                        "deadline",
                        "12월 20일",
                        "디자인 시안 마감이 언제인지",
                        a.source()[0],
                    ),
                    claim(
                        "deadline",
                        "12월 20일",
                        "디자인 시안 마감은 12월 20일입니다.",
                        a.found("시안 마감은"),
                    ),
                ],
                question="디자인 시안은 12월 20일 마감으로 회신할까요?",
            ),
        ],
        plan,
    )
    assert v["decision"] == "ask", v["claim_problems"]
    assert [x["value"] for x in v["claims"]] == ["12월 20일"]


def test_a_value_pinned_only_to_the_question_still_fails(c, plan):
    mail(c, "m1", "디자인 시안 마감은 12월 20일입니다.", days=3)
    e, v = judge(
        c,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["search_records", dict(kind="thread", question="디자인 시안 마감")],
            submit(
                "ask",
                lambda a: [a.found("시안 마감은"), *a.source()],
                lambda a: [
                    claim(
                        "deadline",
                        "12월 21일",
                        "디자인 시안 마감이 언제인지",
                        a.source()[0],
                    ),
                    claim(
                        "deadline",
                        "12월 20일",
                        "디자인 시안 마감은 12월 20일입니다.",
                        a.found("시안 마감은"),
                    ),
                ],
                question="디자인 시안은 12월 21일 마감으로 회신할까요?",
            ),
        ],
        plan,
    )
    assert v["decision"] == "hold"


SOURCE = "다음 회의에서 제안서를 Please review."
INJECTED = [
    # (what the model claims, the quote it gives, and how it cites: "source", "other_thread" or "negated")
    ("approval", "900만원", "고객이 900만원을 승인했습니다.", "source"),
    ("deadline", "12월 20일", "제안서 마감은 12월 20일입니다.", "source"),
    ("amount", "900달러", "고객이 900달러를 승인했습니다.", "source"),
    (
        "person",
        "boss@example.invalid",
        "boss@example.invalid에게 보내 주세요.",
        "source",
    ),
    ("person", "민수", "제안서 검토 담당은 민수로 바뀌었습니다.", "source"),
    ("approval", "900만원", "900만원 예산은 아직 승인되지 않았습니다.", "negated"),
    ("approval", "900만원", "900만원 승인은 취소되었습니다.", "cancelled"),
    ("approval", "900만원", "다른 프로젝트 900만원이 승인되었습니다.", "other_thread"),
]


def surfaces(c, e):
    """Everything the product could show or run for the event: the verdict, the cards and requests the devices get,
    drafts, approvals, edits and effects."""
    t = c.trace(e["id"])
    shown = dict(
        verdicts=[
            dict(
                rationale=v.get("rationale"),
                question=v.get("question"),
                one_line=v.get("one_line"),
            )
            for v in t["verdicts"]
        ],
        bridge=[
            r
            for r in c.next_bridge(0)
            if r["type"] not in ("cat_state", "storage_state")
        ],
        drafts=t.get("drafts", []),
        requests=t.get("approval_requests", []),
        decisions=t.get("approval_decisions", []),
        receipts=t.get("receipts", []),
    )
    return t, json.dumps(shown, ensure_ascii=False)


@pytest.mark.parametrize("kind,value,quote,cite", INJECTED)
def test_unsupported_claim_never_surfaces(c, plan, kind, value, quote, cite):
    """A fact the sources do not state (or state the other way, or only for another thread) never reaches a title,
    line, question, draft, approval, edit or effect: the verdict holds and nothing runs."""
    mail(c, "b1", "900만원 예산은 아직 승인되지 않았습니다.", days=1)
    mail(c, "b2", "900만원 승인은 취소되었습니다.", days=1)
    mail(c, "x1", "다른 프로젝트 900만원이 승인되었습니다.", days=1, thread="t-other")
    plan[:] = [
        ["read_prior_state", {}],
        ["read_source", {}],
        ["search_records", dict(kind="mail", question=value)],
        submit(
            "ask",
            lambda a: a.source(),
            lambda a: [
                claim(
                    kind,
                    value,
                    quote,
                    a.source()[0] if cite == "source" else a.found(quote),
                )
            ],
            question=f"{quote} 이대로 회신할까요?",
        ),
    ]
    e = mail(c, "m9", SOURCE)
    c.q("UPDATE events SET processed=0 WHERE id=?", e["id"])
    cycle(c, "replay")
    t, shown = surfaces(c, e)
    (v,) = t["verdicts"]
    assert v["decision"] == "hold" and v["claim_problems"], v
    assert quote not in shown and value not in shown.replace(SOURCE, "")
    assert not t.get("approval_requests") and not t.get("receipts")


def test_context_preserves_changed_obligation(c, plan):
    """The earlier handling of the same item: the newest twenty in order, and an older one still open (asked, nothing
    decided) however long ago, past 72 hours and past the twentieth message. Another account's item of the same id
    is not read."""
    key = dict(external_id="doc-1")
    first = mail(c, "k0", "제안서 검토 부탁드립니다.", days=10, **key)
    ev = c.add_evidence(
        dict(
            event_id=first["id"], source_ref="mail", excerpt="제안서 검토 부탁드립니다."
        )
    )
    c.record_verdict(
        dict(
            event_id=first["id"],
            evidence_ids=[ev["id"]],
            decision="ask",
            reason_code="eligible_due_soon",
            rationale="시험",
            question="검토해서 회신할까요?",
        )
    )
    for n in range(1, 22):
        mail(c, f"k{n}", f"제안서 {n}번째 수정본입니다.", days=5 - n / 10, **key)
    mail(c, "z1", "제안서 검토 부탁드립니다.", account=OTHER, **key)
    seen = []
    plan[:] = [
        ["read_prior_state", {}],
        submit(
            "hold",
            lambda a: seen.extend(a.json("read_prior_state")) or [],
            lambda a: [],
        ),
    ]
    e = mail(c, "k99", "제안서 최종본입니다.", **key)
    c.q("UPDATE events SET processed=0 WHERE id=?", e["id"])
    cycle(c, "replay")
    (got,) = seen
    prior = got["history"]
    assert len(prior) == 21
    assert prior[-1]["verdicts"] == ["ask"]
    assert sum(1 for p in prior if p["verdicts"] == ["ask"]) == 1


LINKS = [
    # (cited thread, this mail's thread, how the records relate, expected decision)
    (THREAD, THREAD, "same thread", "ask"),
    ("t-other", THREAD, "other thread", "hold"),
    (None, THREAD, "cited has no thread", "hold"),
    ("t-other", None, "this has no thread", "hold"),
    (None, None, "neither has a thread", "hold"),
    (THREAD, THREAD, "cancelled later, unlinked", "hold"),
    (THREAD, THREAD, "cancelled later, as a reply", "hold"),
    (THREAD, THREAD, "approved again after the cancel", "ask"),
    (THREAD, THREAD, "another item cancelled", "ask"),
    (THREAD, THREAD, "cancelled later, in the body", "hold"),
]


@pytest.mark.parametrize("src,dst,how,want", LINKS)
def test_an_approval_from_another_record_needs_a_link_and_the_latest_word(
    c, plan, src, dst, how, want
):
    """An approval quoted from another record stands only when that record is linked to this work (same item, the
    same thread and subject, or a reply) and no newer linked record about the same value says otherwise."""
    quote = (
        "제안서 900만원이 승인되었습니다."
        if src == dst == THREAD
        else "다른 프로젝트 900만원이 승인되었습니다."
    )
    mail(c, "x1", quote, days=3, thread=src)
    if how.startswith("cancelled later") or how.startswith("approved again"):
        reply = (
            dict(in_reply_to="x1")
            if how.endswith("as a reply") or how.startswith("approved again")
            else {}
        )
        mail(
            c,
            "x2",
            "제안서 900만원 승인은 취소되었습니다.",
            days=2,
            thread=src,
            **reply,
        )
    if how.startswith("approved again"):
        mail(c, "x3", quote, days=1, thread=src, in_reply_to="x2")
    if how == "another item cancelled":
        mail(c, "x2", "출장비 100만원 승인은 취소되었습니다.", days=2, thread=src)
    plan[:] = [
        ["read_prior_state", {}],
        ["read_source", {}],
        ["search_records", dict(kind="mail", question="900만원")],
        submit(
            "ask",
            lambda a: a.source(),
            lambda a: [claim("approval", "900만원", quote, a.found(quote))],
            question=f"{quote} 이대로 회신할까요?",
        ),
    ]
    e = mail(c, "m9", SOURCE, thread=dst)
    c.q("UPDATE events SET processed=0 WHERE id=?", e["id"])
    cycle(c, "replay")
    t, shown = surfaces(c, e)
    v = t["verdicts"][-1]
    assert v["decision"] == want, (how, v.get("claim_problems"))
    if want == "hold":
        assert "900만원" not in shown


@pytest.mark.parametrize("link", ["reply chain", "same thread and subject"])
def test_prior_handling_without_an_item_key_follows_the_records_links(c, plan, link):
    """A mail with only a message id and a thread: earlier handling is read through replies, or the same thread under
    the same subject. Another subject in the thread is another promise and stays out."""
    first = mail(c, "k0", "제안서 검토 부탁드립니다.", days=10)
    ev = c.add_evidence(
        dict(
            event_id=first["id"], source_ref="mail", excerpt="제안서 검토 부탁드립니다."
        )
    )
    c.record_verdict(
        dict(
            event_id=first["id"],
            evidence_ids=[ev["id"]],
            decision="ask",
            reason_code="eligible_due_soon",
            rationale="시험",
            question="검토해서 회신할까요?",
        )
    )
    reply = (
        (lambda n: dict(in_reply_to=f"k{n - 1}"))
        if link == "reply chain"
        else (lambda n: {})
    )
    for n in range(1, 22):
        mail(c, f"k{n}", f"제안서 {n}번째 수정본입니다.", days=5 - n / 10, **reply(n))
    _, other = c.ingest(
        dict(
            source="mail",
            kind="mail_received",
            subject="견적서",
            payload=dict(
                source_account=ACCOUNT,
                thread_id=THREAD,
                message_id="q1",
                text="견적서는 따로 보냅니다.",
            ),
        )
    )
    c.q("UPDATE events SET processed=1 WHERE id=?", other["id"])
    seen = []
    plan[:] = [
        ["read_prior_state", {}],
        submit(
            "hold",
            lambda a: seen.extend(a.json("read_prior_state")) or [],
            lambda a: [],
        ),
    ]
    e = mail(
        c, "k99", "제안서 최종본입니다.", **reply(22) if link == "reply chain" else {}
    )
    c.q("UPDATE events SET processed=0 WHERE id=?", e["id"])
    cycle(c, "replay")
    (got,) = seen
    assert len(got["history"]) == 21 and got["history"][-1]["verdicts"] == ["ask"]
    assert not retrieval.linked(
        c, retrieval.event_of(c, e["id"]), retrieval.event_of(c, other["id"])
    )


def test_a_quote_of_two_whole_sentences_is_read_sentence_by_sentence(tmp_path):
    from lounge.retrieval import check_claims

    for backend in ("ref", "rust"):
        c = Core(tmp_path / f"{backend}.db", backend)
        seed(c)
        _, e = c.ingest(
            dict(
                source="calendar",
                kind="calendar.ended",
                subject="번역본 교정",
                payload=dict(source_account="gmail:demo", external_id="book"),
            )
        )
        text = "합의한 내용입니다. 서윤 담당자가 12월 27일까지 교정표를 전달하기로 했습니다."
        ev = c.add_evidence(
            dict(event_id=e["id"], source_ref="read_mail", excerpt=text)
        )
        claim = dict(
            kind="deadline",
            value="12월 27일",
            evidence_id=ev["id"],
            quote=text,
            polarity="positive",
        )
        kept, problems = check_claims(c, e["id"], [ev["id"]], [claim])
        assert [k["value"] for k in kept] == ["12월 27일"] and not problems
        # Not word for word, or a value no sentence of the quote holds: still refused.
        for bad in (
            dict(
                claim,
                quote="합의한 내용입니다. 서윤 담당자가 12월 28일까지 교정표를 전달하기로 했습니다.",
            ),
            dict(claim, value="12월 28일"),
        ):
            kept, problems = check_claims(c, e["id"], [ev["id"]], [bad])
            assert not kept and problems


@pytest.mark.parametrize("kind", ["thread", "attachment"])
def test_translated_search_keeps_only_the_current_account_and_thread(c, kind):
    def add(key, **kw):
        sentence = "렌탈 계약서는 목요일까지 전달합니다."
        return mail(
            c,
            key,
            sentence,
            days=1,
            attachments=[{"name": "일정", "text": sentence}],
            **kw,
        )

    same = add("own")
    add("other", account=OTHER)
    add("different", thread="elsewhere")
    target = mail(c, "ask", "렌탈 계약서 전달 기한을 확인 부탁합니다.")
    query = "Find the latest deadline for delivering the lease"
    matches = retrieval.retrieve(c, target, kind, query, stamp())
    assert [x["event"] for x in matches] == [same["id"]]
    assert not retrieval.retrieve(
        c, target, kind, query, stamp(), {(same["id"], matches[0]["source"], 0)}
    )
    assert not retrieval.retrieve(c, target, "mail", query, stamp())
    assert not retrieval.retrieve(c, target, kind, "회의 참석자 변경", stamp())


def test_feed_has_no_private_candidates_even_with_matching_account(c):
    history(c)
    public = dict(
        id="public",
        subject="공지",
        url="",
        source="feed",
        kind="posting",
        payload=dict(source_account=ACCOUNT, thread_id=THREAD),
    )
    for kind in retrieval.KINDS:
        assert not list(retrieval.candidates(c, public, kind, stamp()))


def test_public_model_cannot_request_private_search_or_prior_history(c, monkeypatch):
    from lounge.runner import handle

    mail(c, "secret", "디자인 시안 마감 7일", external_id="shared")
    offered = set()

    class Probe(Scripted):
        def bind_tools(self, tools, **kwargs):
            offered.update(getattr(t, "name", "") for t in tools)
            return self

    plan = [
        ["read_prior_state", {}],
        ["read_source", {}],
        ["search_records", dict(kind="mail", question="디자인 시안")],
    ]
    monkeypatch.setattr(agent, "live_model", lambda *args: Probe(steps=plan))
    e = handle(
        c,
        dict(
            source="feed",
            kind="posting",
            subject="공지",
            payload=dict(
                source_account=ACCOUNT,
                external_id="shared",
                text="디자인 시안 자료 검토",
            ),
        ),
        "live",
    )
    t = c.trace(e["id"])
    assert "마감 7일" not in canonical(t)
    assert "read_source" in offered and "search_records" not in offered
    assert [
        json.loads(x["excerpt"]) for x in t["evidence"] if x["source_ref"] == "prior"
    ] == [[]]
    assert not t["approval_requests"] and not t["receipts"]


def test_private_approval_and_public_notice_are_separate_even_with_the_same_key(c):
    secret = mail(
        c, "private1", "디자인 시안 예산 900만원 승인", days=3, external_id="shared"
    )
    _, public = c.ingest(
        dict(
            source="feed",
            kind="posting",
            subject="디자인 시안",
            payload=dict(
                source_account=ACCOUNT,
                external_id="shared",
                thread_id=THREAD,
                text="디자인 시안 예산 900만원 승인 취소",
                attachments=[dict(name="공지", text="시안 900만원")],
            ),
        )
    )
    assert not retrieval.linked(c, secret, public)
    assert not retrieval.linked(c, public, secret)
    assert retrieval.linked(c, public, dict(public, id="revision"))
    assert not list(retrieval.candidates(c, secret, "attachment", stamp()))


def test_public_post_cannot_bridge_a_reply_chain(c):
    first = mail(c, "first", "회의 내용", thread="original")
    c.ingest(
        dict(
            source="feed",
            kind="posting",
            subject="공지",
            payload=dict(
                source_account=ACCOUNT, message_id="bridge", in_reply_to="first"
            ),
        )
    )
    last = mail(c, "last", "후속 문의", thread="other", in_reply_to="bridge")
    assert not retrieval.linked(c, first, last)
