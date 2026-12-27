"""One C4 success is a whole receipt, not a D3 item or one sample per folder."""

import sqlite3
from dataclasses import replace

import pytest

from cottage.core import Core
from lounge import cache_trial as rule
from lounge import cache_followup as source


W = 604800
D = 86400


@pytest.fixture(params=["ref", "rust"])
def trial(request, tmp_path):
    db = Core(tmp_path / "trial.db", request.param)
    assert isinstance(db.db, sqlite3.Connection) == (request.param == "ref")
    t = rule.Trial(db, "A")
    t.propose('{"cache.min_idle_days":3}', "p", "agent", "basis", -4)
    t.review("p", 2, "peer", True, -3)
    t.simulate(
        "p", "basis", 1, [rule.Past("h", "A", W, 800, True, 20, complete=True)], -2
    )
    t.activate("p", 1, 0)
    return t


def receipt(n, at, version, delay=None, span=D, *, encoded=None):
    offer = f"00000000-0000-0000-0000-{n:012d}"
    sample = dict(
        offer=offer, selectionRevision=9, rows=2, allocatedBytes=800, interrupted=False
    )
    if encoded is not None:
        sample = encoded
        offer = sample["offer"]
    seq = 10 * n
    hit = None if delay is None else (at + delay, seq + 3, f"first{n}")
    watch = source.Watch(
        "A",
        "P",
        offer,
        seq,
        2,
        at,
        at + span,
        seq + (1 if span < 3601 else 4),
        f"watch{n}-{span}",
        True,
        hit,
    )
    return source.Receipt(
        "A", "P", offer, 9, version, seq, at, seq - 1, at, sample, watch
    )


def run(t, now, rows, **changes):
    feed = source.Snapshot("A", "P", "p", "basis", 2, tuple(rows), True)

    def read(c, device):
        assert c.depth >= 1 and device == "A"
        return replace(feed, **changes)

    return source.resume(t, now, read)


def history():
    return [
        receipt(1, -432000, 1, D - 1),
        receipt(2, -259200, 1, D + 1, span=D + 1),
        receipt(3, 0, 2, D - 1),
        receipt(4, D, 2),
    ]


def reopened(t):
    return rule.Trial(Core(t.db.path, t.db.backend), "A")


def test_frozen_members_and_same_late_receipt_after_reopen(trial):
    last = receipt(5, W - 1, 2, span=1)
    outside = receipt(6, W, 2, span=0)
    rows = history() + [last, outside]
    r, events = run(trial, W, list(reversed(rows)) + rows)
    assert r["report"]["decision"] is None
    assert r["report"]["before"]["rate"] == r["report"]["after"]["rate"] == [1, 2]
    assert r["report"]["after"]["unripe"] == [last.offer]
    moves = [e for e in events if e["kind"] == "move" and e["at"] >= 0]
    assert [(e["receipt_rows"], e["allocated_bytes"]) for e in moves] == [(2, 800)] * 3
    assert not any("volume" in e or "item" in e for e in moves)
    assert [e["seq"] for e in events if e["kind"] == "regen" and e["at"] >= 0] == [33]
    assert len(trial.read()["members"]) == 5
    late = receipt(5, W - 1, 2, 3601)
    t = reopened(trial)
    again = history() + [late]
    r, events = run(t, W + D - 1, again)
    assert r["report"]["after"]["rate"] == [2, 3] and r["rolled_back"]
    assert not r["report"]["after"]["unripe"]
    assert [e["id"] for e in events if e.get("move") == last.offer] == [
        "first5",
        "watch5-86400",
    ]
    state = t.read()
    duplicate, report = run(reopened(t), W + D - 1, again + again, current=1)
    assert not duplicate["rolled_back"] and events == report and t.read() == state
    for table in [
        "approval_requests",
        "approval_decisions",
        "receipts",
        "preferences",
        "node_runs",
        "tools",
        "bridge_queue",
    ]:
        assert t.db.q(f"SELECT count(*) FROM {table}")[0][0] == 0


@pytest.mark.parametrize(("delay", "n"), [(0, 1), (86399, 1), (86400, 0), (None, 0)])
def test_half_open_window(trial, delay, n):
    r, events = run(trial, W, [receipt(1, -W, 1), receipt(2, 0, 2, delay)])
    assert r["report"]["after"]["rate"] == [n, 1]
    assert [e["at"] for e in events if e["kind"] == "coverage"] == [-518400, 86400]
    assert [e["at"] for e in events if e["kind"] == "regen"] == (
        [] if delay is None else [delay]
    )


@pytest.mark.parametrize(
    "why",
    [
        "no watch",
        "gap",
        "return",
        "row missing",
        "same tick",
        "short",
        "other offer",
        "other registration",
        "late",
    ],
)
def test_missing_proof_never_becomes_zero(trial, why):
    row = receipt(2, 0, 2)
    watch = row.watch
    if why == "no watch":
        row = replace(row, watch=None)
    if why == "gap":
        row = replace(row, watch=replace(watch, continuous=False))
    if why == "return":
        row = replace(row, sample=dict(row.sample, interrupted=True))
    if why == "row missing":
        row = replace(row, watch=replace(watch, rows=1))
    if why == "same tick":
        row = replace(row, watch=replace(watch, first=(0, row.seq, "g")))
    if why == "short":
        row = replace(row, watch=replace(watch, through=D - 1))
    if why == "other offer":
        row = replace(row, watch=replace(watch, offer="wrong"))
    if why == "other registration":
        row = replace(row, watch=replace(watch, registration="old"))
    if why == "late":
        row = replace(row, watch=replace(watch, through=W + 1))
    r, events = run(trial, W, [receipt(1, -W, 1), row])
    assert r["report"]["decision"] is None and r["report"]["after"]["rate"] is None
    assert r["report"]["after"]["missing"] == [row.offer]
    assert not any(e["kind"] == "regen" for e in events)


def test_reject_conflict_mixed_or_unbound_before_sealing(trial):
    row = receipt(3, 0, 2)
    saved = trial.read()
    for bad in [
        replace(row, device="B"),
        replace(row, registration="Q"),
        replace(row, version=1),
        replace(row, seq=None),
        replace(row, finished=None),
        replace(row, selection=8),
        replace(row, sample=None),
        replace(row, sample=dict(row.sample, offer="other")),
        replace(row, sample=dict(row.sample, allocatedBytes=999)),
    ]:
        with pytest.raises(ValueError):
            run(trial, W, [*history(), bad])
        assert trial.read() == saved


def test_old_observation_sequence_cannot_attest_later_coverage(trial):
    last = receipt(5, W - 1, 2, span=1)
    run(trial, W, history() + [last])
    state = trial.read()
    later = receipt(5, W - 1, 2, 3601)
    for wrong in (
        replace(later.watch, ref=last.watch.ref),
        replace(later.watch, first=(W + 3600, last.watch.seq, "impossible")),
    ):
        with pytest.raises(ValueError):
            run(reopened(trial), W + D - 1, history() + [replace(later, watch=wrong)])
        assert trial.read() == state


def test_order_independent_outside_duplicate_rejected(trial):
    row = receipt(3, 0, 2, D - 1)
    for rows in ([replace(row, finished=W), row], [row, replace(row, finished=W)]):
        with pytest.raises(ValueError):
            run(trial, W, rows)
        assert not trial.read()["sealed"]


def test_permanent_coverage_gap_cannot_be_healed_by_replay(trial):
    last = receipt(5, W - 1, 2, span=1)
    gap = replace(last, watch=replace(last.watch, continuous=False))
    r, events = run(trial, W, history() + [gap])
    assert r["report"]["after"]["missing"] == [last.offer]
    assert not r["report"]["after"]["unripe"]
    assert not any(e.get("move") == last.offer for e in events)
    r, events = run(
        reopened(trial), W + D - 1, history() + [receipt(5, W - 1, 2, 3601)]
    )
    assert r["report"]["decision"] is None
    assert r["report"]["after"]["rate"] == [1, 2]
    assert r["report"]["after"]["missing"] == [last.offer]
    assert not any(e.get("move") == last.offer for e in events)


def test_same_receipt_requires_original_scope_on_restart(trial):
    last = receipt(5, W - 1, 2, span=1)
    run(trial, W, history() + [last])
    state = trial.read()
    for invalid in [
        replace(last, selection=4, sample=dict(last.sample, selectionRevision=4)),
        replace(last, seq=90),
        replace(last, version=1),
        replace(last, finished=W - 2),
    ]:
        with pytest.raises(ValueError):
            run(reopened(trial), W + D - 1, history() + [invalid])
        assert trial.read() == state
    with pytest.raises(ValueError):
        source.resume(reopened(trial), W + D - 1, lambda *_: None)
    assert trial.read() == state


def test_intervention_is_distinct_from_a_gap_and_an_unobserved_move(trial):
    a, b, c = history()[:3]
    a = replace(a, sample=dict(a.sample, interrupted=True))
    b = replace(b, watch=replace(b.watch, continuous=False))
    c = replace(c, watch=None)
    feed = source.Snapshot("A", "P", "p", "basis", 2, (a, b, c), True)
    result, events = source.resume(trial, W, lambda *_: feed)
    assert result["report"]["decision"] is None
    moves = {e["id"]: e for e in events if e["kind"] == "move"}
    assert moves[a.offer]["interrupted"] is True
    assert (
        moves[b.offer]["interrupted"] is False and moves[b.offer]["observation_invalid"]
    )
    assert (
        not moves[c.offer]["interrupted"] and not moves[c.offer]["observation_invalid"]
    )
    assert not any(e["kind"] in ("coverage", "regen") for e in events)


def test_device_sequence_reversal_rolls_back_both_outputs(trial):
    rows = history()
    rows[-1] = replace(rows[-1], proposal_seq=1)
    before = trial.read()
    with pytest.raises(ValueError):
        run(trial, W, rows)
    assert trial.read() == before


def test_newly_mature_watch_cannot_be_bound_to_another_approval(trial):
    last = receipt(5, W - 1, 2, span=1)
    run(trial, W, history() + [last])
    state = trial.read()
    later = receipt(6, W - 1, 2, D - 1)
    with pytest.raises(ValueError):
        run(trial, W + D - 1, history() + [later])
    assert trial.read() == state
