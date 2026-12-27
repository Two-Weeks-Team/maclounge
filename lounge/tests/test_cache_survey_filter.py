"""Read C7 through the real ledger. The live grant is a synthetic host fact."""

from dataclasses import replace
import sqlite3

import pytest
from cottage.core import Core
from lounge.cache_survey import Binding, project
from lounge.cache_trial import Trial
from test_cache_followup import D, W, history, receipt, reopened, run, trial as begun


trial = begun


def scope(t, version=2):
    return Binding("A", "P", "epoch", 9, "p", "basis", version, len(t.read()["events"]))


def inspect(t, at, binding, origin="P"):
    def live(db, device):
        assert db is t.db and db.depth and device == "A"
        return binding, origin

    before = t.read()
    data = project(t, at, live)
    assert before == t.read()
    return data


def test_end_and_waiting_are_read_only(trial):
    assert isinstance(trial.db.db, sqlite3.Connection) == (trial.db.backend == "ref")
    for now, days in [(0, 3), (W - 1, 3), (W, 7), (W + 1, 7)]:
        data = inspect(trial, now, scope(trial))
        assert data["binding"]["current"] == 2 and data["survey"]["days"] == days
    assert not trial.read()["sealed"]


@pytest.mark.parametrize(
    "delay, decision, version, days", [(3601, "rollback", 1, 7), (D, "keep", 2, 3)]
)
def test_only_committed_conclusion_survives_reopen(
    trial, delay, decision, version, days
):
    rows = history() + [receipt(5, W - 1, 2, span=1)]
    run(trial, W, rows)
    waiting = scope(trial)
    assert inspect(trial, W, waiting)["survey"]["days"] == 7
    now = W + D - 1
    rows[-1] = receipt(5, W - 1, 2, delay)
    r, _ = run(trial, now, rows)
    assert r["report"]["decision"] == decision
    t = reopened(trial)
    assert inspect(t, now, waiting) is None
    valid = scope(t, version)
    for tick in (now, now + 1):
        p = inspect(t, tick, valid)
        assert p["survey"]["days"] == days
        assert p["decision"] == decision
    assert inspect(t, now, replace(valid, current=3)) is None
    assert inspect(t, now, replace(valid, registration="Q"), "Q") is None
    again, _ = run(t, now, rows, current=version)
    assert not again["rolled_back"]
    assert sum(e["action"] == decision for e in t.read()["events"]) == 1
    for table in (
        "events",
        "preferences",
        "approval_requests",
        "approval_decisions",
        "receipts",
    ):
        assert t.db.q(f"SELECT count(*) FROM {table}")[0][0] == 0


def test_no_inferred_authority_or_identity(trial):
    b = scope(trial)
    assert project(trial, 1, lambda *_: None) is None
    assert inspect(trial, 1, b, "old") is None
    for at in (None, True, -1, 0.1):
        assert inspect(trial, at, b) is None
    for key, value in [
        ("device", "B"),
        ("registration", "Q"),
        ("proposal", "q"),
        ("evidence", "other"),
        ("grant", ""),
        ("current", True),
        ("current", 1),
        ("selection", -1),
        ("sequence", 1),
    ]:
        assert inspect(trial, 1, replace(b, **{key: value})) is None
    assert project(Trial(trial.db, "B"), 1, lambda *_: (b, "P")) is None


def test_before_activation_requires_a_bound_baseline(tmp_path):
    t = Trial(Core(tmp_path / "c7.db", "ref"), "A")
    t.propose('{"cache.min_idle_days":3}', "p", "agent", "basis", 0)
    assert inspect(t, 1, scope(t, 1))["survey"]["days"] == 7
    assert inspect(t, 1, scope(t, 2)) is None
