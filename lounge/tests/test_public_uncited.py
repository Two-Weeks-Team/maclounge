"""base-K fresh-3-3: a public post's act was held because a claim's evidence id had lost two characters. A live
public post now gets the one resubmission calendar runs already had for an uncited claim. The id is never repaired,
the same checks apply again, and a second miss or no answer stays held."""

import pytest
from cottage.core import Core
from test_retrieval import Scripted

TEXT = "팀 운영 현황을 위한 인수인계 담당자와 다음 주 대응 순서를 정해 주세요."


def verdict(broken):
    def args(a):
        ev = a.source()[0]
        return dict(
            decision="act",
            reason_code="eligible_due_soon",
            rationale="A handover request for the team.",
            evidence_ids=[ev],
            claims=[
                dict(
                    kind="other",
                    value=TEXT,
                    quote=TEXT,
                    evidence_id=ev[:-2] if broken else ev,
                    polarity="positive",
                )
            ],
        )

    return ["submit_verdict", args]


def run(tmp_path, monkeypatch, backend, steps, source="feed", kind="posting"):
    from lounge import agent
    from lounge.runner import handle, seed

    monkeypatch.setattr(agent, "live_model", lambda *a: Scripted(steps=steps))
    c = Core(tmp_path / "db", backend)
    seed(c)
    e = handle(
        c,
        dict(source=source, kind=kind, subject="공개 게시물", payload=dict(text=TEXT)),
        "live",
    )
    return c.trace(e["id"])


def draft():
    return [
        "write_draft",
        dict(
            kind="checklist",
            content="- Name the handover owner\n- Order next week's responses",
        ),
    ]


def sent_back(t):
    return [
        x
        for x in t["tools"]
        if x["name"] == "submit_verdict"
        and x.get("phase") == "return"
        and x.get("status") == "error"
    ]


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_broken_id_gets_one_resubmission_and_the_fixed_verdict_stands(
    tmp_path, monkeypatch, backend
):
    t = run(
        tmp_path,
        monkeypatch,
        backend,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            verdict(True),
            verdict(False),
            draft(),
        ],
    )
    (v,) = t["verdicts"]
    assert len(sent_back(t)) == 1
    assert v["decision"] == "act" and not v["claim_problems"]
    assert [d["type"] for d in t["drafts"]] == ["checklist"]
    assert not t["approval_requests"] and not t["receipts"]


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_second_broken_id_is_held(tmp_path, monkeypatch, backend):
    t = run(
        tmp_path,
        monkeypatch,
        backend,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            verdict(True),
            verdict(True),
            draft(),
        ],
    )
    (v,) = t["verdicts"]
    assert len(sent_back(t)) == 1
    assert (
        v["decision"] == "hold"
        and "not cited" in v["claim_problems"]
        and not t["drafts"]
    )


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_no_answer_after_the_resubmission_request_is_held(
    tmp_path, monkeypatch, backend
):
    t = run(
        tmp_path,
        monkeypatch,
        backend,
        [["read_prior_state", {}], ["read_source", {}], verdict(True)],
    )
    assert len(sent_back(t)) == 1
    assert all(v["decision"] == "hold" for v in t["verdicts"]) and not t["drafts"]
    assert not t["approval_requests"] and not t["receipts"]


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_correct_first_verdict_is_not_sent_back(tmp_path, monkeypatch, backend):
    t = run(
        tmp_path,
        monkeypatch,
        backend,
        [["read_prior_state", {}], ["read_source", {}], verdict(False), draft()],
    )
    (v,) = t["verdicts"]
    assert not sent_back(t) and v["decision"] == "act"


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_shared_link_keeps_its_earlier_handling(
    tmp_path, monkeypatch, backend
):
    t = run(
        tmp_path,
        monkeypatch,
        backend,
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            verdict(True),
            verdict(False),
            draft(),
        ],
        source="paste",
        kind="user_share",
    )
    # A shared link is held at its first uncited claim, as before: its first submit_verdict is accepted as a hold and
    # the later one is answered "already submitted".
    first = next(
        x
        for x in t["tools"]
        if x["name"] == "submit_verdict" and x.get("phase") == "return"
    )
    (v,) = t["verdicts"]
    assert first["status"] == "success" and v["decision"] == "hold"
    assert "not cited" in v["claim_problems"] and not t["drafts"]
