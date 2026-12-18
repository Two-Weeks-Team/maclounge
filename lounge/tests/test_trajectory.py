"""Every run leaves a de-identified record of its model calls, tool calls and their answers in both ledgers: each call
is answered once, a refused or failed call says so, a turned-down action is recorded as cancelled, and a run that
called nothing still leaves a record with no calls."""

import json

import pytest
from cottage.core import Core, canonical
from langchain_core.messages import AIMessage, ToolMessage
from lounge import agent, trajectory
from lounge.paths import ROOT
from lounge.runner import handle, resolve, seed

BACKENDS = ["ref", "rust"]


@pytest.fixture(params=BACKENDS)
def c(tmp_path, request):
    core = Core(tmp_path / "lounge.db", request.param)
    seed(core)
    return core


def meeting(c):
    return handle(c, json.loads((ROOT / "fixtures/meeting.json").read_text()), "replay")


def the_run(c, eid):
    (run,) = [r for r in trajectory.runs(c, eid) if r["run_id"]]
    return run


def test_a_run_pairs_each_call_with_its_answer(c):
    e = meeting(c)
    run = the_run(c, e["id"])
    names = [s["name"] for s in run["calls"]]
    assert names[:5] == [
        "read_prior_state",
        "read_calendar",
        "read_mail",
        "submit_verdict",
        "write_draft",
    ]
    assert run["flow_id"] and run["mode"] == "replay"
    # The email waits for the user, so only its call is open.
    assert trajectory.problems(run["steps"], waiting=True) == []
    assert [k for _, k in trajectory.problems(run["steps"])] == [
        run["calls"][-1]["tool_call_id"]
    ]
    # Each model call names the tool calls it asked for, in order.
    asked = [
        k for s in run["steps"] if s["phase"] == "model" for k in s["tool_call_ids"]
    ]
    assert asked == [s["tool_call_id"] for s in run["calls"]]
    assert [s["seq"] for s in run["steps"]] == sorted(s["seq"] for s in run["steps"])
    verdict = next(s for s in run["calls"] if s["name"] == "submit_verdict")
    assert verdict["args"] == dict(
        decision="act",
        reason_code="other",
        evidence_ids=verdict["args"]["evidence_ids"],
    )
    # Identifiers and hashes only: no draft, address or rationale is kept.
    kept = canonical(run["steps"])
    for text in ("시안", "min@example.invalid", "회의에서 약속한", "rationale", "body"):
        assert text not in kept


def test_an_approved_action_is_answered_once(c):
    e = meeting(c)
    (r,) = c.trace(e["id"])["approval_requests"]
    resolve(c, r, "approve")
    run = the_run(c, e["id"])
    assert trajectory.problems(run["steps"]) == []
    email = [s for s in run["steps"] if s["name"] == "send_email"]
    assert [s["phase"] for s in email] == ["call", "return"] and email[1][
        "status"
    ] == "success"
    assert email[1]["refs"]  # the receipt it answered with


def test_a_turned_down_action_is_recorded_as_cancelled(c):
    e = meeting(c)
    (r,) = c.trace(e["id"])["approval_requests"]
    resolve(c, r, "reject", message="보내지 않음")
    run = the_run(c, e["id"])
    assert trajectory.problems(run["steps"]) == []
    email = [s for s in run["steps"] if s["name"] == "send_email"]
    assert [s["phase"] for s in email] == ["call", "return"] and email[1][
        "status"
    ] == "cancelled"
    assert "보내지 않음" not in canonical(run["steps"])


def test_a_run_that_calls_nothing_still_leaves_a_record(c):
    e = handle(
        c,
        dict(
            source="feed", kind="page_dwell", subject="문서", payload=dict(seconds=30)
        ),
        "replay",
    )
    runs = trajectory.runs(c, e["id"])
    assert runs and all(r["calls"] == [] and r["flow_id"] for r in runs)
    assert all(trajectory.problems(r["steps"]) == [] for r in runs)


def test_the_check_finds_a_lost_a_repeated_and_a_mismatched_answer(c):
    e = meeting(c)
    (r,) = c.trace(e["id"])["approval_requests"]
    resolve(c, r, "approve")
    steps = the_run(c, e["id"])["steps"]
    answers = [s for s in steps if s["phase"] == "return"]
    key = answers[0]["tool_call_id"]
    lost = [s for s in steps if s is not answers[0]]
    assert ("missing answer", key) in trajectory.problems(lost)
    assert ("duplicate answer", key) in trajectory.problems(steps + [answers[0]])
    wrong = [dict(s, name="send_email") if s is answers[0] else s for s in steps]
    assert ("mismatched answer", key) in trajectory.problems(wrong)
    stray = dict(answers[0], tool_call_id="never-called")
    assert ("answer without call", "never-called") in trajectory.problems(
        steps + [stray]
    )
    called = next(s for s in steps if s["phase"] == "call")
    assert ("duplicate call", called["tool_call_id"]) in trajectory.problems(
        steps + [called]
    )


class Request:
    def __init__(self, name, args=None):
        self.tool_call = dict(id="call-" + name, name=name, args=args or {})
        self.state = {}


def guard(c, e, **limits):
    return agent.Guard(
        c, e["id"], "run-1", "node", ["read_source", "submit_verdict"], limits
    )


def test_a_tool_outside_the_run_is_refused_and_never_runs(c):
    e = c.ingest(dict(source="paste", kind="user_share", subject="문서"))[1]
    ran = []
    for name in ("task", "write_file", "execute", "send_email"):
        out = guard(c, e).wrap_tool_call(Request(name), lambda r: ran.append(r))
        assert isinstance(out, ToolMessage) and out.status == "error"
    assert ran == []
    steps = trajectory.rows(c, e["id"], "run-1")
    assert [s["status"] for s in steps if s["phase"] == "return"] == ["denied"] * 4
    assert trajectory.problems(steps) == []


def test_a_failing_tool_is_recorded_as_failed(c):
    e = c.ingest(dict(source="paste", kind="user_share", subject="문서"))[1]

    def broken(request):
        raise RuntimeError("source unreachable 010-1234-5678")

    with pytest.raises(RuntimeError):
        guard(c, e).wrap_tool_call(Request("read_source"), broken)
    steps = trajectory.rows(c, e["id"], "run-1")
    assert [(s["phase"], s.get("status")) for s in steps] == [
        ("call", None),
        ("return", "error"),
    ]
    assert "010-1234-5678" not in canonical(steps)


def test_an_answer_is_scrubbed_before_the_model_reads_it(c):
    e = c.ingest(dict(source="paste", kind="user_share", subject="문서"))[1]
    content = canonical(
        dict(
            evidence_id="0193f2a1-7b2c-7d3e-8f4a-123456789012",
            text="연락처 010-1234-5678",
        )
    )
    out = guard(c, e).wrap_tool_call(
        Request("read_source"),
        lambda r: ToolMessage(content=content, tool_call_id="call-read_source"),
    )
    data = json.loads(out.content)
    assert data["evidence_id"] == "0193f2a1-7b2c-7d3e-8f4a-123456789012"
    assert "010-1234-5678" not in data["text"]


def test_a_run_over_its_budget_stops_calling_the_model_and_is_held(c, monkeypatch):
    monkeypatch.setitem(agent.LIMITS, "model_calls", 2)
    e = meeting(c)
    t = c.trace(e["id"])
    assert [v["decision"] for v in t["verdicts"]] == ["hold"] and not t[
        "approval_requests"
    ]
    run = the_run(c, e["id"])
    models = [s for s in run["steps"] if s["phase"] == "model"]
    assert [s["status"] for s in models] == ["success", "success", "denied"]
    assert trajectory.problems(run["steps"]) == []


def test_new_input_past_the_budget_is_not_sent(c):
    e = c.ingest(dict(source="paste", kind="user_share", subject="문서"))[1]
    sent = []

    class Model:
        messages = [("x" * 40_000)]

    request = type(
        "R",
        (),
        dict(
            messages=[AIMessage(content="")] * 0
            + [ToolMessage(content="x" * 40_000, tool_call_id="a")]
        ),
    )
    out = guard(c, e).wrap_model_call(request, lambda r: sent.append(r))
    assert isinstance(out, AIMessage) and not out.tool_calls and sent == []
    (model,) = trajectory.rows(c, e["id"], "run-1")
    assert model["status"] == "denied" and model["input_bytes"] == 40_000


MARK = "t02-private@example.invalid"


def test_values_without_their_form_never_enter_the_record(c):
    """A model or a document cannot place text in the record by putting it where a date, a code or an id belongs:
    refused, failed, edited and answered calls alike."""
    e = c.ingest(dict(source="paste", kind="user_share", subject="문서"))[1]
    g = guard(c, e)
    g.wrap_tool_call(
        Request("create_event", dict(start=MARK, end="2026-12-18T10:00:00+09:00")),
        lambda r: None,
    )

    # The verdict comes after its source, as the run's order requires.
    g.wrap_tool_call(
        Request("read_source"),
        lambda r: ToolMessage(
            content=canonical(dict(id=MARK, evidence_id=MARK)),
            tool_call_id="call-read_source",
        ),
    )

    def invalid(request):
        raise ValueError("invalid reference")

    with pytest.raises(ValueError):
        g.wrap_tool_call(
            Request(
                "submit_verdict",
                dict(decision="ask", reason_code=MARK, evidence_ids=[MARK]),
            ),
            invalid,
        )
    edited = Request("write_draft", dict(kind="note"))
    edited.state = {
        "hitl_edited_tool_calls": {
            "call-write_draft": dict(args=dict(kind=MARK, content=MARK))
        }
    }
    g.allowed.add("write_draft")
    g.wrap_tool_call(
        edited, lambda r: ToolMessage(content="{}", tool_call_id="call-write_draft")
    )
    steps = trajectory.rows(c, e["id"], "run-1")
    assert trajectory.problems(steps) == []
    assert MARK not in canonical(steps)
    kept = {(s["name"], s["phase"]): s.get("args") for s in steps}
    assert kept[("create_event", "call")] == dict(end="2026-12-18T10:00:00+09:00")
    assert kept[("submit_verdict", "call")] == dict(decision="ask", evidence_ids=[])
    assert kept[("write_draft", "edit")] == {}


def test_only_evidence_of_the_same_event_is_kept(c):
    a = meeting(c)
    other = c.ingest(dict(source="paste", kind="user_share", subject="다른 문서"))[1]
    theirs = c.trace(a["id"])["evidence"][0]["id"]
    g = guard(c, other)
    g.wrap_tool_call(
        Request(
            "submit_verdict",
            dict(decision="act", reason_code="other", evidence_ids=[theirs]),
        ),
        lambda r: ToolMessage(
            content=canonical(dict(verdict_id=theirs)),
            tool_call_id="call-submit_verdict",
        ),
    )
    steps = trajectory.rows(c, other["id"], "run-1")
    assert steps[0]["args"]["evidence_ids"] == [] and steps[1]["refs"] == []


def test_a_run_becomes_messages_with_its_ids_names_masked_arguments_and_answers(c):
    from lounge.evaluation import calls_of, messages

    e = meeting(c)
    run = the_run(c, e["id"])
    msgs = messages(c, e["id"])
    calls = calls_of(msgs)
    assert [k["id"] for k in calls] == [s["tool_call_id"] for s in run["calls"]]
    assert [k["name"] for k in calls] == [s["name"] for s in run["calls"]]
    answers = {s["tool_call_id"]: s for s in run["steps"] if s["phase"] == "return"}
    for k, s in zip(calls, run["calls"]):
        # The kept arguments and the hash of all of them; nothing else.
        assert k["args"] == dict(s["args"], args_hash=s["args_hash"])
        a = answers.get(s["tool_call_id"])
        if a is None:
            assert k["answer"] is None
        else:
            assert k["answer"] == dict(
                status=a["status"], refs=a["refs"], result_hash=a["result_hash"]
            )
    # Each answer follows its own call.
    for i, m in enumerate(msgs):
        if m["role"] == "tool":
            assert msgs[i - 1]["tool_calls"][0]["id"] == m["tool_call_id"]
    for text in ("시안", "min@example.invalid", "회의에서 약속한", "rationale"):
        assert text not in canonical(msgs)


def test_a_revision_settled_without_a_flow_leaves_a_run_with_no_calls(c):
    from lounge.scenes import SCENES

    handle(c, dict(SCENES["promise_17"]), "replay")
    mail = dict(
        source="mail",
        kind="mail_received",
        subject="Re: 고객 제안 회의",
        payload=dict(
            source_account="gmail:work",
            message_id="sent-1",
            calendar_uid="promise",
            occurrence="slot1",
            sent_by_owner=True,
            text="제안서 PDF 보내드렸습니다.",
        ),
    )
    e = handle(c, mail, "replay")
    assert e["revision"]["verdict"] in ("resolved", "ambiguous")
    (run,) = trajectory.runs(c, e["id"])
    assert run["flow_id"] == "revision" and run["calls"] == [] and run["steps"] == []
    (v,) = c.trace(e["id"])["verdicts"]
    assert run["run_id"] == v["run_id"]
