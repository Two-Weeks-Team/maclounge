"""cross-02-1 (scope-I): a public post restated whole as one claim, two sentences at once, was refused because no
single sentence holds both. Each sentence is now read on its own and all of them must pass the usual checks."""

import pytest
from cottage.core import Core
from test_retrieval import Scripted

TEXT = "AI 영상 인식 논문의 심사 의뢰입니다. 비교군의 자료 편향을 평가해 주세요."


def run(
    tmp_path,
    monkeypatch,
    backend,
    text,
    value,
    kind="other",
    polarity="positive",
    source="feed",
):
    from lounge import agent
    from lounge.runner import handle, seed

    def verdict(a):
        ev = a.source()[0]
        return dict(
            decision="act",
            reason_code="eligible_due_soon",
            rationale="A peer-review request in the research field.",
            evidence_ids=[ev],
            claims=[
                dict(
                    kind=kind,
                    value=value,
                    evidence_id=ev,
                    quote=value,
                    polarity=polarity,
                )
            ],
        )

    steps = [
        ["read_prior_state", {}],
        ["read_source", {}],
        ["submit_verdict", verdict],
        [
            "write_draft",
            dict(
                kind="checklist",
                content="- Obtain the paper\n- Check the comparison groups",
            ),
        ],
    ]
    monkeypatch.setattr(agent, "live_model", lambda *a: Scripted(steps=steps))
    c = Core(tmp_path / "db", backend)
    seed(c)
    post = dict(
        source=source, kind="posting", subject="공개 게시물", payload=dict(text=text)
    )
    e = handle(c, post, "live")
    return c.trace(e["id"])


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_whole_post_restated_word_for_word_stands(monkeypatch, tmp_path, backend):
    t = run(tmp_path, monkeypatch, backend, TEXT, TEXT)
    v = t["verdicts"][-1]
    assert v["decision"] == "act" and not v["claim_problems"]
    assert [d["type"] for d in t["drafts"]] == ["checklist"]
    assert not t["approval_requests"] and not t["receipts"]


@pytest.mark.parametrize("backend", ["ref", "rust"])
@pytest.mark.parametrize(
    "text,value,kind,polarity,why",
    [
        # One sentence denies what the claim, as a whole, asserts.
        (
            "AI 논문 심사 의뢰입니다. 이번에는 평가를 받지 않습니다.",
            None,
            "other",
            "positive",
            "quote says otherwise",
        ),
        # Not the post's own words in order: the value is rearranged.
        (
            TEXT,
            "비교군의 자료 편향을 평가해 주세요. AI 영상 인식 논문의 심사 의뢰입니다.",
            "other",
            "positive",
            "quote not in evidence",
        ),
        # A claimed approval is never read sentence by sentence.
        ("심사 의뢰입니다. 승인되었습니다.", None, "approval", "positive", None),
    ],
    ids=["negated-sentence", "reordered", "approval-kind"],
)
def test_the_whole_post_rule_relaxes_nothing_else(
    monkeypatch, tmp_path, backend, text, value, kind, polarity, why
):
    t = run(
        tmp_path,
        monkeypatch,
        backend,
        text,
        value or text,
        kind=kind,
        polarity=polarity,
    )
    v = t["verdicts"][-1]
    assert v["decision"] == "hold" and not t["drafts"]
    if why:
        assert why in v["claim_problems"]
