"""cross-02-1: a researcher was asked whether they were focusing instead of getting a checklist. Focus is the Mac's
to know and is applied at delivery; the decision is made on the content."""

import pytest
from cottage.core import Core
from test_retrieval import Scripted

POST = dict(
    source="feed",
    kind="posting",
    subject="공개 게시물",
    payload=dict(text="AI 영상 인식 논문의 심사 의뢰입니다. 비교군의 자료 편향을 평가해 주세요."),
)


def plan(second):
    def ask(a):
        return dict(
            decision="ask",
            reason_code="user_pref",
            rationale="Fits the review goal, but I cannot tell whether you are focusing.",
            evidence_ids=[a.source()[0]],
            question="Are you currently in a focus session?",
            claims=[],
        )

    return [
        ["read_prior_state", {}],
        ["read_source", {}],
        ["submit_verdict", ask],
        ["submit_verdict", second],
        ["write_draft", dict(kind="checklist", content="- Obtain the paper\n- Check the comparison groups")],
    ]


@pytest.mark.parametrize("backend", ["ref", "rust"])
@pytest.mark.parametrize("second", ["act", "ask_again"])
def test_focus_is_never_asked_and_the_content_decides(monkeypatch, tmp_path, backend, second):
    from lounge import agent
    from lounge.runner import handle, seed

    def follow(a):
        if second == "act":
            return dict(
                decision="act",
                reason_code="eligible_due_soon",
                rationale="A peer-review request in the research field.",
                evidence_ids=[a.source()[0]],
                claims=[],
            )
        return dict(
            decision="ask",
            reason_code="user_pref",
            rationale="Still unsure about focus.",
            evidence_ids=[a.source()[0]],
            question="Are you focusing right now?",
            claims=[],
        )

    seen = []

    def model(*a):
        seen.append(1)
        return Scripted(steps=plan(follow))

    monkeypatch.setattr(agent, "live_model", model)
    c = Core(tmp_path / "db", backend)
    seed(c)
    e = handle(c, POST, "live")
    t = c.trace(e["id"])
    refused = [
        x
        for x in t["tools"]
        if x.get("name") == "submit_verdict" and x.get("phase") == "return"
    ]
    # The first focus question is turned back once; the content decides.
    assert refused[0]["status"] != "success" and len(t["verdicts"]) == 1
    if second == "act":
        assert t["verdicts"][0]["decision"] == "act"
        assert [d["type"] for d in t["drafts"]] == ["checklist"]
    else:
        # Asked twice: the answer stands as the model gave it, once, with nothing done.
        assert t["verdicts"][0]["decision"] == "ask" and not t["drafts"]
    assert not t["approval_requests"] and not t["receipts"]


def test_only_public_posts_are_told_focus_is_handled_outside():
    from lounge.agent import FOCUS_NOTE, is_public_post

    assert "Never ask the owner whether they are focusing" in FOCUS_NOTE
    # A focus summary itself is still judged as focus: the note is for public posts only.
    assert is_public_post(POST)
    assert not is_public_post(dict(source="rhythm", kind="focus_summary"))
    assert not is_public_post(dict(source="mail", kind="mail_received"))
