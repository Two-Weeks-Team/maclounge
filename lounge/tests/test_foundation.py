"""The on-device Apple model is used only when named, never instead of another provider, and its tool calls go through
the same agent as any model's. The relay is checked here with a stand-in helper; the real model runs only in
test_live_decision.py on a Mac that has it."""

import json
import stat
import sys

import pytest
from cottage.core import Core
from langchain_core.messages import HumanMessage, SystemMessage, ToolMessage
from langchain_core.tools import tool
from lounge import connections, foundation
from lounge.agent import Guard
from lounge.runner import seed

FAKE = """#!{python}
import json, sys
first = json.loads(sys.stdin.readline())
log = open({log!r}, "a", buffering=1)
log.write(json.dumps(first, ensure_ascii=False) + "\\n")
if first["prompt"] == "fail":
    print(json.dumps(dict(type="error", message="Provided 5000 tokens, but the maximum allowed is 4,096.")), flush=True)
    sys.exit()
print(json.dumps(dict(type="call", name="lookup", args=dict(q="시안"))), flush=True)
reply = json.loads(sys.stdin.readline())
log.write(json.dumps(reply, ensure_ascii=False) + "\\n")
print(json.dumps(dict(type="final", content="done:" + reply["content"])), flush=True)
"""


@pytest.fixture
def fake(tmp_path, monkeypatch):
    log = tmp_path / "log.jsonl"
    path = tmp_path / "helper"
    path.write_text(FAKE.format(python=sys.executable, log=str(log)))
    path.chmod(path.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setattr(foundation, "helper", lambda: path)
    monkeypatch.setattr(foundation, "available", lambda: None)
    return log


@tool
def lookup(q: str) -> str:
    """Look something up."""
    return q


def test_a_tool_call_comes_back_to_the_agent_and_its_answer_goes_on(fake):
    model = foundation.FoundationChatModel().bind_tools([lookup])
    first = [
        SystemMessage(content=[{"type": "text", "text": "규칙"}]),
        HumanMessage(content="사건"),
    ]
    asked = model.invoke(first)
    (call,) = asked.tool_calls
    assert (call["name"], call["args"]) == ("lookup", {"q": "시안"})
    # bind_tools makes a new copy for each call, as the agent does; the helper is the same one.
    again = foundation.FoundationChatModel.bind_tools(model, [lookup])
    done = again.invoke(
        first + [asked, ToolMessage(content="결과", tool_call_id=call["id"])]
    )
    assert done.content == "done:결과" and not done.tool_calls
    sent, reply = [json.loads(x) for x in fake.read_text().splitlines()]
    assert sent["instructions"] == "규칙" and sent["prompt"] == "사건"
    assert [t["name"] for t in sent["tools"]] == ["lookup"] and sent["require"] is None
    # The helper is told whether the agent let the call through: a refused one does not count as read.
    assert reply == dict(type="result", content="결과", ok=True)


def test_a_full_context_ends_the_run_without_a_decision(fake):
    out = foundation.FoundationChatModel().invoke([HumanMessage(content="fail")])
    assert (
        out.content == "모델 문맥 한도를 넘어 판단을 보류합니다." and not out.tool_calls
    )


def test_without_the_model_the_run_fails_and_nothing_else_is_used(monkeypatch):
    monkeypatch.setattr(foundation, "available", lambda: "not a Mac")
    monkeypatch.setenv("LOUNGE_MODEL", "apple:foundation")
    model = connections.live_model()
    assert isinstance(model, foundation.FoundationChatModel)
    with pytest.raises(RuntimeError, match="unavailable: not a Mac"):
        model.invoke([HumanMessage(content="사건")])
    monkeypatch.setenv("LOUNGE_MODEL", "apple:other")
    with pytest.raises(ValueError):
        connections.live_model()
    with pytest.raises(ValueError):
        connections.live_model(
            "openai:gpt-4.1"
        )  # no switching provider from the one named


def test_status_says_whether_the_mac_has_it(monkeypatch):
    monkeypatch.setenv("LOUNGE_MODEL", "apple:foundation")
    monkeypatch.setattr(foundation, "available", lambda: "macOS 26 or later")
    s = connections.model_status()
    assert (s["provider"], s["adapter_installed"], s["ready"]) == (
        "apple",
        False,
        False,
    )
    monkeypatch.setattr(foundation, "available", lambda: None)
    assert connections.model_status()["ready"] is True


class Request:
    def __init__(self, tools):
        self.tools = tools
        self.messages = []

    def override(self, **kw):
        r = Request(kw.get("tools", self.tools))
        r.messages = self.messages
        return r


def test_the_model_is_offered_only_what_the_run_may_call(tmp_path):
    c = Core(tmp_path / "db")
    seed(c)
    _, e = c.ingest(dict(source="paste", kind="user_share", subject="x"))
    g = Guard(c, e["id"], "run", "judge", ["read_source", "submit_verdict"])
    shown = []
    tools = [
        dict(name=n)
        for n in (
            "ls",
            "read_file",
            "write_file",
            "task",
            "read_source",
            "submit_verdict",
            "grep",
        )
    ]
    g.wrap_model_call(
        Request(tools), lambda r: shown.extend(t["name"] for t in r.tools) or []
    )
    assert shown == ["read_file", "read_source", "submit_verdict"]


def test_a_run_reads_one_skill_and_each_file_once(tmp_path):
    c = Core(tmp_path / "db")
    seed(c)
    _, e = c.ingest(dict(source="paste", kind="user_share", subject="x"))
    g = Guard(c, e["id"], "run", "judge", [])

    class Call:
        def __init__(self, path):
            self.tool_call = dict(id=path, name="read_file", args=dict(file_path=path))
            self.state = {}

        def override(self, tool_call):
            self.tool_call = tool_call
            return self

    def read(path):
        out = g.wrap_tool_call(
            Call(path), lambda r: ToolMessage(content="본문", tool_call_id=path)
        )
        return out.status, out.content

    assert read("/skills/reading-triage/SKILL.md") == ("success", "본문")
    assert read("/skills/reading-triage/references/criteria.md") == ("success", "본문")
    assert read("/skills/day-report/SKILL.md")[0] == "error"
    assert read("/skills/reading-triage/SKILL.md") == ("error", "이미 읽은 파일입니다")
    status, why = read("/tmp/mail.txt")
    assert status == "error" and why.startswith("스킬 파일만 읽을 수 있습니다")
    # The refusal names what can be read: once the run has its skill, that skill's own file.
    assert "/skills/reading-triage/SKILL.md" in why
    # A SKILL.md under a made-up folder is this run's own skill file, read once like any other.
    assert read("/tmp/skills/SKILL.md") == ("error", "이미 읽은 파일입니다")
    assert read("/tmp/notes.md")[0] == "error"


def test_a_skill_named_loosely_is_read_from_its_file(tmp_path):
    """A small model often writes only a skill's name or folder; that is the same file, and nothing else is."""
    c = Core(tmp_path / "db")
    seed(c)
    _, e = c.ingest(dict(source="paste", kind="user_share", subject="x"))
    g = Guard(c, e["id"], "run", "judge", [])
    opened = []

    class Call:
        def __init__(self, path):
            self.tool_call = dict(id=path, name="read_file", args=dict(file_path=path))
            self.state = {}

        def override(self, tool_call):
            done = Call(tool_call["args"]["file_path"])
            done.tool_call = tool_call
            return done

    def read(path):
        out = g.wrap_tool_call(
            Call(path),
            lambda r: (
                opened.append(r.tool_call["args"]["file_path"])
                or ToolMessage(content="본문", tool_call_id=r.tool_call["id"])
            ),
        )
        return out.status

    assert read("followup-email") == "success"
    assert read("skills/followup-email/references/tone.md") == "success"
    assert read("/skills/followup-email/") == "error"  # already read
    assert read("../followup-email/SKILL.md") == "error"
    assert (
        read("/tmp/followup-email/SKILL.md") == "error"
    )  # the same file, already read
    assert opened == [
        "/skills/followup-email/SKILL.md",
        "/skills/followup-email/references/tone.md",
    ]


def test_the_same_read_twice_is_answered_without_running(tmp_path):
    c = Core(tmp_path / "db")
    seed(c)
    _, e = c.ingest(dict(source="paste", kind="user_share", subject="x"))
    g = Guard(c, e["id"], "run", "judge", ["read_prior_state"])
    ran = []

    class Call:
        def __init__(self):
            self.tool_call = dict(id=str(len(ran)), name="read_prior_state", args={})
            self.state = {}

    def call():
        return g.wrap_tool_call(
            Call(),
            lambda r: ran.append(1) or ToolMessage(content="상태", tool_call_id="x"),
        ).status

    assert [call(), call(), call()] == ["success", "error", "error"] and len(ran) == 1


def test_a_node_that_names_its_skill_reads_only_that_one(tmp_path):
    c = Core(tmp_path / "db")
    seed(c)
    _, e = c.ingest(dict(source="paste", kind="user_share", subject="x"))
    g = Guard(c, e["id"], "run", "judge", [], skill="followup-email")

    class Call:
        def __init__(self, path):
            self.tool_call = dict(id=path, name="read_file", args=dict(file_path=path))
            self.state = {}

    def read(path):
        out = g.wrap_tool_call(
            Call(path), lambda r: ToolMessage(content="본문", tool_call_id=path)
        )
        return out.status, out.content

    status, why = read("/skills/meeting-brief/SKILL.md")
    assert status == "error" and "followup-email" in why
    assert read("/skills/followup-email/SKILL.md") == ("success", "본문")


def test_a_run_that_runs_out_of_steps_is_held_not_failed(tmp_path, monkeypatch):
    """A model that keeps calling read-only tools without a verdict ends held, the event processed."""
    from langgraph.errors import GraphRecursionError

    from lounge.graph import compile as comp

    c = Core(tmp_path / "db")
    seed(c)
    real = comp.build_agent

    def looping(*a, **kw):
        agent = real(*a, **kw)

        class Stuck:
            def __init__(self):
                self.close_run = agent.close_run

            def invoke(self, *a, **kw):
                raise GraphRecursionError("steps")

        return Stuck()

    monkeypatch.setattr(comp, "build_agent", looping)
    from lounge.runner import handle
    from lounge.scenes import SCENES

    e = handle(c, SCENES["promise_17"], "replay")
    (v,) = c.trace(e["id"])["verdicts"]
    assert v["decision"] == "hold" and v["rationale"] == "판정 없음"
    assert not c.trace(e["id"])["approval_requests"]


def test_a_draft_asked_before_the_verdict_is_answered_not_fatal(tmp_path):
    """A small model that writes the draft first is told to judge first; the event is not lost."""
    from lounge.runner import handle
    from lounge.scenes import SCENES
    from lounge import agent as ag

    c = Core(tmp_path / "db")
    seed(c)
    calls = [["write_draft", dict(kind="brief", content="x")]]
    real = ag.lookup
    ag.lookup = lambda *a, **kw: calls + real(*a, **kw)
    try:
        e = handle(c, SCENES["promise_17"], "replay")
    finally:
        ag.lookup = real
    t = c.trace(e["id"])
    assert (
        t["verdicts"] and not [d for d in t["drafts"] if d["content"] == "x"]
        if t["drafts"] and "content" in t["drafts"][0]
        else t["verdicts"]
    )
    refused = [
        r
        for r in t["tools"]
        # Refused by the run's order (prior state first) or by the draft check (verdict first).
        if r.get("name") == "write_draft" and r.get("status") in ("error", "denied")
    ]
    assert refused


def test_a_run_stopped_by_its_step_limit_leaves_no_call_unanswered(
    tmp_path, monkeypatch
):
    from lounge import agent as ag, trajectory
    from lounge.service import cycle
    from test_agent_skills import EVENTS
    from test_retrieval import Scripted

    c = Core(tmp_path / "db")
    seed(c)
    model = Scripted(
        steps=[("read_prior_state", {})]
        + [("read_file", dict(file_path="/skills/followup-email/SKILL.md"))] * 40
    )
    monkeypatch.setattr(ag, "live_model", lambda *a, **kw: model)
    _, e = c.ingest(EVENTS["followup-email"])
    cycle(c, "live")
    t = c.trace(e["id"])
    assert t["verdicts"][0]["decision"] == "hold" and not t["receipts"]
    assert trajectory.problems(t["tools"]) == []


def test_a_model_that_stops_answering_after_act_leaves_a_hold_not_an_act(
    tmp_path, monkeypatch
):
    """The model goes silent after its verdict and before any draft: the event is held to look again, not failed
    with an act that has nothing behind it."""
    from lounge import agent as ag
    from lounge.service import cycle
    from test_agent_skills import EVENTS
    from test_retrieval import Scripted

    class Dies(Scripted):
        def _generate(self, messages, *a, **kw):
            if sum(isinstance(m, ToolMessage) for m in messages) >= len(self.steps):
                raise RuntimeError("foundation model did not answer")
            return super()._generate(messages, *a, **kw)

    c = Core(tmp_path / "db")
    seed(c)
    steps = [
        ("read_prior_state", {}),
        (
            "submit_verdict",
            lambda a: dict(
                decision="act",
                reason_code="eligible_due_soon",
                rationale="후속 메일",
                evidence_ids=[a.json("read_prior_state")[0]["evidence_id"]],
            ),
        ),
    ]
    monkeypatch.setattr(ag, "live_model", lambda *a, **kw: Dies(steps=steps))
    _, e = c.ingest(EVENTS["followup-email"])
    cycle(c, "live")
    t = c.trace(e["id"])
    assert [v["decision"] for v in t["verdicts"]] == ["hold"]
    assert c.q("SELECT processed FROM events WHERE id=?", e["id"])[0][0] == 1


def test_the_decision_sees_what_tells_records_apart_and_what_could_not_be_read():
    from langchain_core.messages import AIMessage, ToolMessage

    from lounge.foundation import read_so_far

    def seen(*answers):
        rows = []
        for n, (name, status, content) in enumerate(answers):
            rows += [
                AIMessage(content="", tool_calls=[dict(id=str(n), name=name, args={})]),
                ToolMessage(
                    name=name, tool_call_id=str(n), status=status, content=content
                ),
            ]
        return read_so_far(rows)

    item = dict(
        ref="e2",
        evidence_id="x",
        at="2026-12-14T08:00:00Z",
        text="시안은 15일 전달",
        source="mail",
    )

    def found(**k):
        return "search_records", "success", json.dumps(dict(items=[dict(item, **k)]))

    assert seen(found()) != seen(found(at="2026-12-14T17:00:00Z"))
    assert seen(found()) != seen(found(source="attachment"))

    def prior(s):
        return (
            "read_prior_state",
            "success",
            json.dumps(
                dict(
                    ref="e1",
                    evidence_id="p",
                    history=[
                        dict(
                            same_item=False,
                            verdicts=["act"],
                            drafts=["email"],
                            approvals=[s],
                        )
                    ],
                )
            ),
        )

    assert "실행 막힘" in seen(prior("blocked")) and "다른 판본" in seen(
        prior("blocked")
    )
    assert seen(prior("blocked")) != seen(prior("done"))
    denied = seen(("read_mail", "error", "Could not read the source: not granted"))
    assert "권한" in denied and "not granted" not in denied
    assert "로컬 기록에서 찾은 것 없음" in seen(
        ("search_records", "success", json.dumps(dict(items=[])))
    )
    # A refused skill path or a refused verdict is not a fact about the sources.
    assert "읽지 못함" not in seen(
        ("read_file", "error", "스킬 파일만 읽을 수 있습니다")
    )


def test_each_line_the_model_may_copy_is_one_sentence_the_check_reads():
    from lounge.foundation import lines_of
    from lounge.retrieval import sentences

    text = "변경 사항입니다. 도면은 12월 29일까지 전달합니다.\n> 예전 답장은 12월 20일이었습니다."
    for name, answer in (
        ("read_mail", dict(evidence_id="x", ref="e2", text=text)),
        (
            "search_records",
            dict(
                items=[
                    dict(
                        evidence_id="x",
                        ref="e2",
                        at="2026-12-14T08:00:00Z",
                        source="mail",
                        text=text,
                    )
                ]
            ),
        ),
    ):
        shown = lines_of(name, json.dumps(answer))
        assert [line.split(": ", 1)[1] for line in shown] == [
            s for s, _ in sentences(text)
        ]
        assert ["(인용)" in line for line in shown] == [q for _, q in sentences(text)]


def test_the_skill_read_is_given_as_steps_not_evidence_and_its_path_is_named():
    from langchain_core.messages import AIMessage, SystemMessage, ToolMessage

    from lounge import foundation
    from lounge.foundation import procedure, read_so_far

    body = "# 후속 메일 초안\n3. write_draft로 초안을 쓰고, 보내기는 send_email 제안으로만 남긴다."
    rows = [
        AIMessage(
            content="",
            tool_calls=[dict(id="1", name="read_file", args={"file_path": "/tmp/x"})],
        ),
        ToolMessage(
            name="read_file",
            tool_call_id="1",
            status="error",
            content="스킬 파일만 읽을 수 있습니다",
        ),
        AIMessage(content="", tool_calls=[dict(id="2", name="read_file", args={})]),
        ToolMessage(name="read_file", tool_call_id="2", content=body),
    ]
    # The steps reach the decision and the draft once read, apart from the lines the claims are checked against.
    assert "send_email 제안" in procedure(rows) and "근거 아님" in procedure(rows)
    assert "send_email" not in read_so_far(rows)
    assert procedure(rows[:2]) == ""

    sent = {}

    class Proc:
        def __init__(self):
            self.stdin = self

        def write(self, s):
            sent.update(json.loads(s))

        def flush(self):
            pass

    model = foundation.FoundationChatModel(
        tools=[
            dict(name=n, description="", parameters={"type": "object"})
            for n in (
                "read_prior_state",
                "read_file",
                "read_mail",
                "read_calendar",
                "submit_verdict",
            )
        ]
    )
    orig = (foundation.available, foundation.helper, foundation.subprocess.Popen)
    try:
        foundation.available = lambda: None
        foundation.helper = lambda: "helper"
        foundation.subprocess.Popen = lambda *a, **k: Proc()
        model._start(
            [SystemMessage(content="이 노드의 스킬: /skills/followup-email/SKILL.md")]
        )
    finally:
        foundation.available, foundation.helper, foundation.subprocess.Popen = orig
    reminders = dict(sent["read_each"])
    # Each source of the event and the node's skill, by its exact path, are named once if the model stops before.
    assert set(reminders) == {"read_file", "read_mail", "read_calendar"}
    assert "/skills/followup-email/SKILL.md" in reminders["read_file"]
    (reader,) = [t for t in sent["tools"] if t["name"] == "read_file"]
    assert "/skills/followup-email/SKILL.md" in reader["description"]


def test_the_proposal_step_gets_only_its_action_and_the_allowed_recipients():
    from langchain_core.messages import AIMessage, SystemMessage, ToolMessage

    from lounge import foundation

    sent = {}

    class Proc:
        def __init__(self):
            self.stdin = self

        def write(self, s):
            sent.update(json.loads(s))

        def flush(self):
            pass

    model = foundation.FoundationChatModel(
        tools=[
            dict(name=n, description="", parameters={"type": "object"})
            for n in (
                "read_prior_state",
                "read_mail",
                "submit_verdict",
                "write_draft",
                "send_email",
            )
        ]
    )
    rows = [
        SystemMessage(content="규칙\n허용된 받는 사람: client@example.invalid"),
        AIMessage(
            content="",
            tool_calls=[
                dict(id="1", name="submit_verdict", args={"evidence_ids": ["e2"]})
            ],
        ),
        ToolMessage(tool_call_id="1", content="ok"),
        AIMessage(
            content="",
            tool_calls=[
                dict(
                    id="2",
                    name="write_draft",
                    args={"kind": "email", "content": "초안"},
                )
            ],
        ),
        ToolMessage(tool_call_id="2", content="ok"),
    ]
    orig = (foundation.available, foundation.helper, foundation.subprocess.Popen)
    try:
        foundation.available = lambda: None
        foundation.helper = lambda: "helper"
        foundation.subprocess.Popen = lambda *a, **k: Proc()
        model._start(rows, propose=model.action())
    finally:
        foundation.available, foundation.helper, foundation.subprocess.Popen = orig
    # A step of its own: the one action, what was drafted and who it may go to, nothing to read again.
    assert model.session["phase"] == "propose"
    assert [t["name"] for t in sent["tools"]] == ["send_email"] and sent[
        "require"
    ] == "send_email"
    assert (
        "허용된 받는 사람: client@example.invalid" in sent["prompt"]
        and "초안" in sent["prompt"]
    )
    assert "e2" in sent["prompt"]


@pytest.mark.parametrize(
    "tools, kind, expected",
    [
        (["send_email", "create_event"], "email", "send_email"),
        (["send_email", "create_event"], "ics", "create_event"),
        (["create_event"], "email", None),
        (["send_email"], "summary", None),
    ],
)
def test_what_is_proposed_follows_what_was_drafted(tools, kind, expected):
    from langchain_core.messages import AIMessage, ToolMessage

    from lounge import foundation

    model = foundation.FoundationChatModel(
        tools=[
            dict(name=n, description="", parameters={"type": "object"})
            for n in tools + ["write_draft"]
        ]
    )
    rows = [
        AIMessage(
            content="",
            tool_calls=[
                dict(id="1", name="write_draft", args={"kind": kind, "content": "x"})
            ],
        ),
        ToolMessage(tool_call_id="1", content="ok"),
    ]
    # A mail reply is never turned into a calendar event, and a summary is not sent.
    assert model.action(rows) == expected


REPEAT = """#!{python}
import json, sys
log = open({log!r}, "a", buffering=1)
first = json.loads(sys.stdin.readline())
log.write(json.dumps(dict(start=[t["name"] for t in first["tools"]])) + "\\n")
for _ in range(2):
    print(json.dumps(dict(type="call", name="read_file", args=dict(file_path="/skills/x/SKILL.md"))), flush=True)
    reply = json.loads(sys.stdin.readline())
    log.write(json.dumps(reply, ensure_ascii=False) + "\\n")
print(json.dumps(dict(type="final", content="done")), flush=True)
"""


@tool
def read_file(file_path: str) -> str:
    """Read a file."""
    return file_path


@tool
def submit_verdict(decision: str) -> str:
    """Decide."""
    return decision


@pytest.mark.parametrize("status, reads_on", [("error", True), ("success", False)])
def test_a_refused_read_asked_again_is_read_not_taken_as_a_repeat(
    tmp_path, monkeypatch, status, reads_on
):
    """A read the run refused (out of order, say) did not happen: the same call later goes to the agent again instead of
    ending the reading as a repeat. A read that succeeded and is asked again still ends the reading."""
    log = tmp_path / "log.jsonl"
    path = tmp_path / "helper"
    path.write_text(REPEAT.format(python=sys.executable, log=str(log)))
    path.chmod(path.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setattr(foundation, "helper", lambda: path)
    monkeypatch.setattr(foundation, "available", lambda: None)
    model = foundation.FoundationChatModel().bind_tools([read_file, submit_verdict])
    first = [SystemMessage(content="규칙"), HumanMessage(content="사건")]
    asked = model.invoke(first)
    (call,) = asked.tool_calls
    answer = ToolMessage(
        content="먼저 이전 처리 기록을 읽는다", tool_call_id=call["id"], status=status
    )
    again = foundation.FoundationChatModel.bind_tools(
        model, [read_file, submit_verdict]
    ).invoke(first + [asked, answer])
    starts = [json.loads(x) for x in log.read_text().splitlines() if '"start"' in x]
    if reads_on:
        (repeat,) = again.tool_calls
        assert repeat["name"] == "read_file" and len(starts) == 1
    else:
        # The reading ended and the decision started in a fresh session.
        assert len(starts) == 2 and starts[1]["start"] == ["submit_verdict"]


def test_the_same_refused_call_while_deciding_still_ends_the_run(tmp_path, monkeypatch):
    """Only a refused read may be asked again. In deciding or drafting, the same refused call again is no progress:
    the run stops instead of spending its steps on it."""
    log = tmp_path / "log.jsonl"
    path = tmp_path / "helper"
    path.write_text(REPEAT.format(python=sys.executable, log=str(log)))
    path.chmod(path.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setattr(foundation, "helper", lambda: path)
    monkeypatch.setattr(foundation, "available", lambda: None)
    model = foundation.FoundationChatModel().bind_tools([read_file, submit_verdict])
    first = [SystemMessage(content="규칙"), HumanMessage(content="사건")]
    asked = model.invoke(first)
    (call,) = asked.tool_calls
    model.session["phase"] = "decide"
    answer = ToolMessage(content="거부", tool_call_id=call["id"], status="error")
    again = foundation.FoundationChatModel.bind_tools(
        model, [read_file, submit_verdict]
    ).invoke(first + [asked, answer])
    assert not again.tool_calls and "반복" in again.content


UNREAD = """#!{python}
import json, sys
log = open({log!r}, "a", buffering=1)
first = json.loads(sys.stdin.readline())
names = [t["name"] for t in first["tools"]]
log.write(json.dumps(dict(start=names, require=first.get("require"))) + "\\n")
if "submit_verdict" in names:
    print(json.dumps(dict(type="call", name="submit_verdict", args=dict(decision="hold"))), flush=True)
    sys.exit()
if names == ["read_source"]:
    if {obey!r}:
        print(json.dumps(dict(type="call", name="read_source", args={{}})), flush=True)
        json.loads(sys.stdin.readline())
    print(json.dumps(dict(type="final", content="다 읽었다")), flush=True)
    sys.exit()
print(json.dumps(dict(type="call", name="read_prior_state", args={{}})), flush=True)
json.loads(sys.stdin.readline())
print(json.dumps(dict(type="final", content="다 읽었다")), flush=True)
"""


@tool
def read_prior_state() -> str:
    """Earlier handling."""
    return ""


@tool
def read_source() -> str:
    """The event's own source."""
    return ""


@pytest.mark.parametrize("obey", [False, True])
def test_a_reading_that_stopped_before_the_source_is_asked_for_it_once(
    tmp_path, monkeypatch, obey
):
    """The model read the earlier handling and stopped without reading the mail itself. It is offered only the
    source's reader, once, in a session that asks for it. If it reads the source, the run goes on to the decision; if it
    still does not, there is nothing to decide from and the run ends without asking for a verdict."""
    log = tmp_path / "log.jsonl"
    path = tmp_path / "helper"
    path.write_text(UNREAD.format(python=sys.executable, log=str(log), obey=obey))
    path.chmod(path.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setattr(foundation, "helper", lambda: path)
    monkeypatch.setattr(foundation, "available", lambda: None)
    tools = [read_prior_state, read_source, submit_verdict]
    model = foundation.FoundationChatModel().bind_tools(tools)
    first = [SystemMessage(content="규칙"), HumanMessage(content="사건")]
    asked = model.invoke(first)
    (call,) = asked.tool_calls
    assert call["name"] == "read_prior_state"
    talk = first + [asked, ToolMessage(content="없음", tool_call_id=call["id"])]
    nxt = foundation.FoundationChatModel.bind_tools(model, tools).invoke(talk)
    starts = [json.loads(x) for x in log.read_text().splitlines()]
    assert starts[1] == dict(start=["read_source"], require="read_source")
    if not obey:
        assert not nxt.tool_calls and "원문" in nxt.content
        assert len(starts) == 2, "no decision session was started"
        return
    (src,) = nxt.tool_calls
    assert src["name"] == "read_source"
    talk += [nxt, ToolMessage(content="메일 본문", tool_call_id=src["id"])]
    verdict = foundation.FoundationChatModel.bind_tools(model, tools).invoke(talk)
    assert [c["name"] for c in verdict.tool_calls] == ["submit_verdict"]
    assert [
        s["start"]
        for s in json.loads("[" + ",".join(log.read_text().splitlines()) + "]")
    ][2] == ["submit_verdict"]
