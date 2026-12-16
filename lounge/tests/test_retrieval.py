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
