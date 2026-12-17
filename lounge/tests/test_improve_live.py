"""Plan 7 (P2 H·I): an improvement is only proposed, previewed on the past two weeks and applied after approval. No
change is a valid answer; a change that drops a customer promise is never applied; two devices deciding at once apply
it once; a preview made on another version is refused; a rejection changes nothing and a restore brings back the same
verdicts."""

import pytest
from cottage.core import Core
from lounge.graph.improve import improve
from lounge.runner import resolve, seed
from lounge.scenes import handle, rejected_three, renamed, run


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "lounge.db", request.param)
    seed(c)
    return c


def outcome(t):
    return (
        [v["decision"] for v in t["verdicts"]],
        [d["type"] for d in t["drafts"]],
        [r["args"].get("to") for r in t["approval_requests"]],
    )


def test_no_change_is_valid(c):
    # Two rejections are not a pattern: nothing is proposed and the flow stays as it is.
    for i in range(2):
        (r,) = run(c, f"small_{i}")["approval_requests"]
        resolve(c, r, "reject", message="사내 회의는 메모로 충분합니다.")
    assert improve(c) is None
    assert c.pending_proposals() == []
    assert c.active_graph("meeting")["version"] == 1


def test_protect_customer(c):
    rejected_three(c)
    p = improve(c)
    assert p["simulation"]["commitments_lost"] == []
    # The same proposal with a preview that drops a promise is never applied, approved or edited.
    lost = dict(p["simulation"], commitments_lost=["e-promise"])
    c.q(
        "UPDATE graph_proposals SET data=json_set(data,'$.simulation',json(?)) WHERE id=?",
        __import__("json").dumps(lost),
        p["id"],
    )
    for decision in ("approve", "edit"):
        with pytest.raises(ValueError, match="commitment lost"):
            c.decide_proposal(
                p["id"], decision, patch=p["patch"] if decision == "edit" else None
            )
    assert c.active_graph("meeting")["version"] == 1
    assert c.get("graph_proposals", p["id"])["status"] == "pending"


def test_two_device_policy_race(c, tmp_path):
    rejected_three(c)
    p = improve(c)
    other = Core(c.path, c.backend)
    v = c.decide_proposal(p["id"], "approve")
    with pytest.raises(ValueError, match="expired or settled"):
        other.decide_proposal(p["id"], "approve")
    with pytest.raises(ValueError, match="expired or settled"):
        other.decide_proposal(p["id"], "reject")
    assert v["version"] == 2 and c.active_graph("meeting")["version"] == 2
    assert len(c.q("SELECT 1 FROM graph_proposal_decisions")) == 1


def test_a_preview_made_on_another_version_is_refused_and_closed(c):
    rejected_three(c)
    p = improve(c)
    # The flow moved on after the preview (another device saved a version): what was compared is not what would change.
    base = c.active_graph("meeting")
    c.put_graph_version(
        "meeting", base["spec"], base["version"], "user", None, "manual"
    )
    with pytest.raises(ValueError, match="stale"):
        c.decide_proposal(p["id"], "approve")
    assert c.get("graph_proposals", p["id"])["status"] == "stale"
    assert c.active_graph("meeting")["version"] == 2
    assert not c.q("SELECT 1 FROM graph_proposal_decisions")


def test_restore_after_decline(c, tmp_path):
    plain = Core(tmp_path / "plain.db", c.backend)
    seed(plain)
    original = outcome(run(plain, "internal"))
    rejected_three(c)
    p = improve(c)
    c.decide_proposal(p["id"], "reject", reason="그대로 두세요")
    # A rejection changes nothing: the flow stays and the next meeting gets the same verdicts as without a proposal.
    assert c.active_graph("meeting")["version"] == 1
    assert outcome(run(c, "internal")) == original
    # The same change is not asked again after a rejection.
    assert improve(c) is None
    assert c.pending_proposals() == []


def test_restore_after_approval_gives_the_original_verdicts(c, tmp_path):
    plain = Core(tmp_path / "plain.db", c.backend)
    seed(plain)
    original = outcome(run(plain, "internal"))
    rejected_three(c)
    p = improve(c)
    c.decide_proposal(p["id"], "approve")
    memo = outcome(
        c.trace(handle(c, renamed("internal", "after-approval"), "replay")["id"])
    )
    assert memo != original and memo[1] == ["note"]
    c.rollback("meeting", 1)
    assert outcome(run(c, "internal")) == original
