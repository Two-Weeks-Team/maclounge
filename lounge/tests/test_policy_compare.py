"""T08: R06-R08 before and after plan 7's improvement, on both ledgers, replay only."""

import pytest
from lounge import policy_compare


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_before_and_after_the_improvement_side_by_side(tmp_path, backend):
    out = policy_compare.compare(tmp_path, backend)
    rows = {r["case"]: r for r in out["rows"]}
    # R07: a small internal meeting becomes a memo only after the approval; R08: the one with a customer promise and the
    # unclear one stay as they were; R06: a preference keeps the customer meeting's address.
    assert rows["internal"]["before"]["drafts"] == ["email"]
    assert (
        rows["internal"]["after"]["drafts"] == ["note"]
        and not rows["internal"]["after"]["asks_to"]
    )
    assert (
        rows["internal_customer"]["after"]["asks_to"]
        == rows["internal_customer"]["before"]["asks_to"]
    )
    assert rows["unclear"]["after"]["decisions"] == ["ask"]
    assert rows["customer"]["preference"]["asks_to"] == ["client@example.invalid"]
    assert rows["internal"]["preference"]["drafts"] == ["note"]
    # Each row names its flow and skill versions and cites evidence.
    for r in out["rows"]:
        for side in ("before", "after"):
            assert r[side]["status"] == "실행"
            assert r[side]["skills"] and r[side]["evidence"]
    # Every after column ran the approved flow, and the preview behind it held promises it kept.
    assert out["approved_version"] == 2
    assert {r["after"]["flow_version"] for r in out["rows"]} == {2}
    assert {r["before"]["flow_version"] for r in out["rows"]} == {1}
    assert out["proposal"]["commitments_kept"] == 2
    assert out["proposal"]["commitments_lost"] == 0
    assert out["checks"] == dict(
        rejection_changes_nothing=True,
        asked_once=True,
        restore_gives_the_original=True,
        promise_kept=True,
        after_is_the_approved_flow=True,
    )
