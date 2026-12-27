"""Synthetic host input. Use the actual Core transactions, schema and both query engines."""

import json
from dataclasses import replace

import pytest

from cottage.core import Core
from cottage.persistence import CottageStore
from lounge import cache_trial as rule

CHANGE = '{"cache.min_idle_days":3}'
WEEK = 604800
HISTORY = [
    rule.Past("h1", "A", WEEK, 100, True, 86399, complete=True),
    rule.Past("h2", "A", 691200, 200, True, 86401, complete=True),
    rule.Past("h3", "A", 259200, 400, True, 60, complete=True),
]
BASE = [
    rule.Move("a", "A", 1, 1, -432000, -345601, -345600),
    rule.Move("b", "A", 2, 1, -259200, -172799, -172799),
    rule.Move("x", "A", 3, 2, 0, 86399, 86400),
    rule.Move("y", "A", 4, 2, 86400, None, 172800),
]
LAST = rule.Move("last", "A", 5, 2, 604799, None, WEEK)
MATURE = replace(LAST, first=608400, through=691199)
OUTSIDE = rule.Move("outside", "A", 6, 2, WEEK, None, WEEK)


@pytest.fixture(params=["ref", "rust"])
def db(request, tmp_path):
    return Core(tmp_path / "trial.db", request.param)


def reopened(db):
    return Core(db.path, db.backend)


def begin(db, device="A"):
    t = rule.Trial(db, device)
    assert t.propose(CHANGE, "p", "research", "history", -300)
    with pytest.raises(ValueError):
        t.review("p", 2, "research", True, -250)
    t.review("p", 2, "review", True, -240)
    rows = [replace(r, device=device) for r in HISTORY]
    assert [x["candidates"] for x in t.simulate("p", "history", 1, rows, -120)] == [
        2,
        3,
    ]
    t.activate("p", 1, 0)
    return t


def test_general_search_and_list_do_not_expose_private_rows(db):
    store = CottageStore(db)
    store.put(("general", "prefs"), "k", {"n": 3})
    trial = begin(db)
    first = trial.read()
    assert [(i.key, i.value) for i in store.search(())] == [("k", {"n": 3})]
    assert store.list_namespaces() == [("general", "prefs")]
    assert store.get(("general", "prefs"), "k").value == {"n": 3}
    assert trial.read() == first


def test_namespaces_after_activation_without_general_items(db):
    begin(db)
    assert CottageStore(db).list_namespaces() == []


def test_mature_gap_at_close_cannot_be_healed_by_a_replay(db):
    t = begin(db)
    gap = replace(LAST, moved=172800, through=176400)
    first = t.assess(2, WEEK, [*BASE, gap], complete=True)
    assert first["after"]["missing"] == ["last"]
    later = replace(gap, through=259200, first=200000)
    report = rule.Trial(reopened(db), "A").assess(2, 691199, [later], complete=True)
    assert report["decision"] is None
    assert report["after"]["missing"] == ["last"]


def test_activate_retry_never_moves_the_start(db):
    t = begin(db)
    saved = t.read()
    again = rule.Trial(reopened(db), "A")
    assert again.activate("p", 1, 50) is False
    assert again.read() == saved
    with pytest.raises(ValueError):
        again.activate("other", 1, 50)


def observation(*rows, **overrides):
    def inspect(core, device):
        assert core.depth >= 1 and device == "A"
        data = rule.Observation("A", "p", "history", 2, rows, complete=True)
        return replace(data, **overrides)

    return inspect


def pending(t):
    other = replace(LAST, device="B")
    result = t.resume(WEEK, observation(other, *BASE, LAST, LAST, OUTSIDE))
    assert result["report"]["decision"] is None and not result["rolled_back"]
    assert result["report"]["before"]["rate"] == [1, 2]
    assert result["report"]["after"]["rate"] == [1, 2]
    assert result["report"]["after"]["unripe"] == ["last"]
    assert result["survey"]["days"] == 7 and result["version"] == 2
    state = t.read()
    assert state["sealed"] and "verdict" not in state
    assert set(state["members"]) == {"a", "b", "x", "y", "last"}
    return state


def test_mature_same_receipt_then_lost_response_and_retry(db):
    other = begin(db, "B").read()
    t = begin(db)
    assert t.resume(0, observation())["survey"]["days"] == 3
    saved = pending(t)
    again = rule.Trial(reopened(db), "A")
    assert again.read() == saved
    result = again.resume(691199, observation(MATURE, MATURE, complete=False))
    assert result["rolled_back"] and result["version"] == 1
    assert result["report"]["after"]["rate"] == [2, 3]
    assert result["survey"]["days"] == 7
    final = again.read()
    assert final["end"] == WEEK
    assert sum(e["action"] == "rollback" for e in final["events"]) == 1
    replay = rule.Trial(reopened(db), "A")
    for version in (2, 1, 3):
        retry = replay.resume(691200, observation(MATURE, current=version))
        assert retry["report"] == result["report"]
        assert not retry["rolled_back"]
        assert (retry["survey"] is not None) == (version == 1)
    assert not replay.activate("p", 1, 691201)
    assert not replay.propose(CHANGE, "other", "replacement", "history", 691202)
    assert replay.read() == final and rule.Trial(db, "B").read() == other


def test_mismatched_or_missing_host_binding_does_not_write(db):
    t = begin(db)
    saved = pending(t)
    for change in (
        dict(device="B"),
        dict(proposal="q"),
        dict(evidence="other"),
        dict(current=None),
        dict(current=True),
    ):
        with pytest.raises(ValueError):
            t.resume(691199, observation(MATURE, **change))
    assert t.read() == saved


def test_current_version_checked_in_transaction_no_owner_settings_written(db):
    t = begin(db)
    saved = pending(t)
    fixed = '{"revision":3,"owner":"fixed"}'
    db.q("INSERT INTO store_items VALUES (?,?,?)", "owner", "A", fixed)

    def inspect(core, device):
        row = core.data(
            "SELECT data FROM store_items WHERE ns='owner' AND key=?", device
        )[0]
        return observation(MATURE, current=row["revision"])(core, device)

    for inspect_now in (inspect, observation(MATURE)):
        result = rule.Trial(reopened(db), "A").resume(691199, inspect_now)
        assert result["report"]["superseded"] and not result["rolled_back"]
        assert result["survey"] is None and result["version"] is None
        assert result["report"]["decision"] is None
    assert t.read()["members"] == saved["members"]
    assert db.q("SELECT data FROM store_items WHERE ns='owner'")[0][0] == fixed


@pytest.mark.parametrize(
    "delta",
    [{"seq": 9}, {"id": "new"}, {"moved": 604798}, {"version": 1}, {"reliable": False}],
)
def test_cannot_replace_last_receipt_or_repair_gap(db, delta):
    t = begin(db)
    pending(t)
    for item in (replace(MATURE, **delta), MATURE):
        result = rule.Trial(reopened(db), "A").resume(691199, observation(item))
        assert result["report"]["decision"] is None
        assert result["survey"]["days"] == 7 and not result["rolled_back"]
    assert len(t.read()["members"]) == 5 and "verdict" not in t.read()


def test_outer_abort_rolls_back_ledger_decision_and_survey_together(db):
    t = begin(db)
    saved = pending(t)
    with pytest.raises(RuntimeError, match="abort"):
        with db.tx():
            assert t.resume(691199, observation(MATURE))["rolled_back"]
            raise RuntimeError("abort")
    new = rule.Trial(reopened(db), "A")
    assert new.read() == saved
    assert new.resume(691199, observation(MATURE))["rolled_back"]


def test_boundary_keep_survives_restart(db):
    t = begin(db)
    edge = replace(LAST, moved=172800, first=259200, through=259200)
    result = t.resume(WEEK, observation(*BASE, edge))
    assert result["report"]["decision"] == "keep"
    assert result["report"]["after"]["rate"] == [1, 3]
    assert result["survey"]["days"] == 3 and not result["rolled_back"]
    assert rule.Trial(reopened(db), "A").resume(WEEK, observation()) == result


def test_lost_review_and_preview_responses_cannot_change_prior_steps(db):
    t = begin(db)
    saved = t.read()
    fresh = rule.Trial(reopened(db), "A")
    assert fresh.review("p", 2, "review", True, 10) is False
    assert fresh.simulate("p", "history", 1, reversed(HISTORY), 11) == saved["preview"]
    with pytest.raises(ValueError):
        fresh.review("p", 2, "review", False, 12)
    with pytest.raises(ValueError):
        fresh.simulate("p", "history", 1, HISTORY[:1], 13)
    assert fresh.read() == saved


def test_sealed_receipt_cannot_move_outside_period_and_then_come_back(db):
    t = begin(db)
    pending(t)
    conflict = replace(OUTSIDE, id="last", seq=5)
    report = t.resume(691199, observation(conflict, MATURE))["report"]
    assert report["conflict"] and report["decision"] is None


def test_pre_increment_sealed_gap_stays_unknown_on_upgrade(db):
    t = begin(db)
    gap = replace(LAST, moved=172800, through=176400)
    t.assess(2, WEEK, [*BASE, gap], complete=True)
    # The original policy persisted a short observation without marking it unreliable.
    state = t.read()
    state["members"]["last"]["reliable"] = True
    db.q(
        "UPDATE store_items SET data=? WHERE ns=? AND key=?",
        json.dumps(state),
        rule.NS,
        "A",
    )
    result = rule.Trial(reopened(db), "A").resume(
        691199, observation(replace(gap, through=259200, first=200000))
    )
    assert result["report"]["decision"] is None
    assert result["report"]["after"]["missing"] == ["last"]
