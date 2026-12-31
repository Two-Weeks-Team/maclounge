"""C8 local source checks. The caller may replay a row, never supply its order."""

from dataclasses import replace

import pytest

from test_cache_metric_receipts import OFFER, RIGHT, feed, run


def observation():
    scope = dict(device="A", registration="P")
    return (
        dict(scope, kind="proposal", source="proposal_log", id=OFFER, at=100, seq=9),
        dict(
            scope,
            kind="move",
            source="cache_receipt",
            id=OFFER,
            proposal=OFFER,
            at=110,
            seq=10,
            receipt_rows=1,
            completed=True,
            interrupted=False,
            observation_invalid=False,
            allocated_bytes=800,
        ),
        dict(
            scope,
            kind="regen",
            source="regeneration",
            id="first",
            move=OFFER,
            at=110,
            seq=11,
            reliable=True,
        ),
        dict(
            scope,
            kind="coverage",
            source="continuous_observation",
            id="covered",
            move=OFFER,
            at=86510,
            seq=12,
            reliable=True,
            continuous=True,
        ),
    )


def test_reordered_same_source_keeps_measured_single_creation():
    rows = observation()
    result = run(feed("move", (), rows[::-1] + rows))
    assert result["spent"] == {"regenerated_proposals_observed": 1}
    assert result["evidence"]["moved_bytes"] == 800


@pytest.mark.parametrize(
    "mode",
    [
        "unrelated coverage",
        "no proposal",
        "no coverage",
        "late creation",
        "duplicated watch",
        "same instant backfill",
        "missing continuous",
        "new reference",
        "future proof",
        "wrong origin",
        "false sequence",
    ],
)
def test_partial_or_changed_followup_is_never_counted_as_a_day(mode):
    proposal, move, regen, coverage = observation()
    rows = {
        "unrelated coverage": (coverage,),
        "no proposal": (move, coverage),
        "no coverage": (proposal, move, regen),
        "late creation": (proposal, move, dict(regen, at=86511), coverage),
        "duplicated watch": (
            proposal,
            move,
            coverage,
            dict(coverage, id="other", seq=13),
        ),
        "same instant backfill": (proposal, move, dict(regen, seq=8), coverage),
        "missing continuous": (
            proposal,
            move,
            {k: v for k, v in coverage.items() if k != "continuous"},
        ),
        "new reference": (proposal, move, dict(move, seq=5), coverage),
        "future proof": (proposal, move, dict(coverage, at=604801)),
        "wrong origin": (proposal, move, dict(coverage, source="other")),
        "false sequence": (proposal, move, dict(coverage, seq=True)),
    }[mode]
    assert run(feed("move", (), rows)) is None


@pytest.mark.parametrize(
    "mode",
    [
        "other offer",
        "stamp extra",
        "wrong order",
        "reused seq",
        "too early",
        "mixed type",
        "gap",
    ],
)
def test_original_move_order_and_d3_completeness(mode):
    f = feed()
    row = f.receipts[0].record
    other = replace(
        RIGHT, offer="not-in-this-book", operation="orphan", decision="unbound"
    )
    if mode == "other offer":
        r = run(replace(f, decisions=f.decisions + (other,)))
        assert r is None or "empty_delta_bytes" not in r["earned"]
        return
    if mode == "stamp extra":
        row["proposed"]["experience_refs"] = []
    elif mode == "mixed type":
        copied = feed()
        copied.receipts[0].record["empty"]["index"] = False
        f = replace(f, receipts=f.receipts + copied.receipts)
    elif mode == "gap":
        f = feed("move", ())
        f.receipts[0].record["unresolved"] = "false"
    else:
        second = feed("restored", ())
        s = second.receipts[0].record
        s["sample"]["offer"] = "second"
        s["proposed"].update(at=95, seq=5)
        s["moved"].update(at=96, seq=6)
        s["restored"]["0"].update(at=115, seq=11 if mode == "reused seq" else 7)
        if mode == "too early":
            s["sample"]["interrupted"] = False
            s["restored"]["0"].update(at=98)
        f = replace(f, receipts=f.receipts + second.receipts)
    assert run(f) is None


def test_proven_late_return_does_not_invalidate_a_full_day():
    f = feed("restored", (), observation())
    r = f.receipts[0].record
    r["sample"]["interrupted"] = False
    r["restored"]["0"].update(at=86510, seq=13)
    assert run(f)["spent"]["regenerated_proposals_observed"] == 1


@pytest.mark.parametrize("seq", [2**63 - 1, 2**63, 2**90])
def test_saturated_d3_order_is_never_evidence(seq):
    result = run(feed(proofs=(replace(RIGHT, completion_seq=seq),)))
    assert "empty_delta_bytes" not in result["earned"]


def test_individually_impossible_readings_do_not_cancel_out_to_zero():
    f = feed()
    f.receipts[0].record["empty"].update(beforeBytes=2**63, afterBytes=2**63)
    assert "empty_delta_bytes" not in run(f)["earned"]


@pytest.mark.parametrize("when", [120.125, 120.25, 120.5])
def test_fractional_decision_time_cannot_disagree_with_original_order(when):
    first = feed()
    second = feed()
    item = second.receipts[0].record
    item["sample"]["offer"] = "second"
    item["proposed"].update(at=97, seq=7)
    item["moved"].update(at=98, seq=8)
    item["empty"].update(
        decision="second-choice",
        operation="second-operation",
        decidedAt=when,
        completedAt=131.75,
        measuredAt=132,
    )
    proof = replace(
        RIGHT,
        offer="second",
        decision="second-choice",
        operation="second-operation",
        move_seq=8,
        decision_seq=12,
        completion_seq=14,
        decided_at=when,
        completed_at=131.75,
    )
    joined = replace(
        first,
        receipts=first.receipts + second.receipts,
        decisions=(replace(RIGHT, completion_seq=13), proof),
    )
    result = run(joined)
    if when < RIGHT.decided_at:
        assert result is None or "empty_delta_bytes" not in result["earned"]
    else:
        assert result["earned"] == {"empty_delta_bytes": 20}
