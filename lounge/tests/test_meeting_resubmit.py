"""granted-J sealed-meeting-21: both meeting sources were read, the verdict cited one of them and was sent back, and
the model then reread refused sources five times until the run was held with no verdict. A verdict sent back after
both reads is now the next call; what it decides is still the model's, and the same checks and retry limit apply."""

import pytest
from cottage.core import Core
from langchain_core.messages import ToolMessage
from test_retrieval import Scripted


CHOICES = []


class Wandering(Scripted):
    """After a verdict is sent back it rereads, unless the next call is bound to submit_verdict."""

    def bind_tools(self, tools, **kwargs):
        CHOICES.append(kwargs.get("tool_choice"))
        return self

    def _generate(self, messages, stop=None, run_manager=None, **kw):
        results = [m for m in messages if isinstance(m, ToolMessage)]
        sent_back = (
            results
            and results[-1].name == "submit_verdict"
            and results[-1].status == "error"
        )
        if (
            sent_back
            and CHOICES
            and CHOICES[-1] != "submit_verdict"
            and not self.wandered
        ):
            self.wandered = True
            self.steps.insert(
                len([m for m in messages if isinstance(m, ToolMessage)]),
                ["read_prior_state", {}],
            )
        return super()._generate(messages, stop, run_manager, **kw)

    wandered: bool = False


@pytest.mark.parametrize("engine", ["ref", "rust"])
@pytest.mark.parametrize("second", ["both", "one-again"])
def test_a_meeting_verdict_sent_back_is_the_next_call(
    tmp_path, monkeypatch, engine, second
):
    from lounge import agent
    from lounge.runner import seed, handle

    monkeypatch.setenv("OPENAI_API_KEY", "only-for-unit-tests")
    monkeypatch.setenv("LOUNGE_MODEL", "openai:unit")
    monkeypatch.setenv("LOUNGE_MODEL_ROUTES", "{}")
    monkeypatch.setenv("LOUNGE_MODEL_COSTS", '{"openai:unit":0.01}')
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

    def verdict(both):
        def args(a):
            calendar = a.json("read_calendar")[0]["evidence_id"]
            mail = a.json("read_mail")[0]["evidence_id"]
            return dict(
                decision="act",
                reason_code="eligible_due_soon",
                rationale="Design meeting.",
                evidence_ids=[calendar, mail] if both else [calendar],
                claims=[],
            )

        return ["submit_verdict", args]

    plan = [
        ["read_prior_state", {}],
        ["read_calendar", {}],
        ["read_mail", {}],
        verdict(False),
        verdict(second == "both"),
        [
            "write_draft",
            dict(kind="brief", content="디자인 회의에서 시안을 검토합니다."),
        ],
    ]
    CHOICES.clear()
    model = Wandering(steps=plan)
    monkeypatch.setattr(agent, "live_model", lambda *a: model)
    e = handle(
        c,
        dict(
            kind="calendar.upcoming",
            source="calendar",
            subject="디자인 회의",
            payload={"external_id": "resubmit"},
        ),
        "live",
    )
    t = c.trace(e["id"])
    calls = [
        x["name"]
        for x in t["tools"]
        if x.get("phase") == "call" and x.get("role") != "system"
    ]
    # The sent-back verdict is followed by the verdict itself, never by another read.
    after = calls[calls.index("submit_verdict") + 1]
    assert after == "submit_verdict" and not model.wandered
    assert "submit_verdict" in CHOICES
    (v,) = t["verdicts"]
    if second == "both":
        assert v["decision"] == "act" and [d["type"] for d in t["drafts"]] == ["brief"]
    else:
        # Wrong again: held, nothing prepared, within the same retry limit.
        assert v["decision"] == "hold" and not t["drafts"]
        assert calls.count("submit_verdict") == 2
    assert not t["approval_requests"] and not t["receipts"]
