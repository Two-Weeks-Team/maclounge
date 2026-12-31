"""Synthetic committed records only. C8_SWIFT compares the actual local Swift export too."""

import json
import os
from copy import deepcopy
from dataclasses import replace
from pathlib import Path

import pytest

from cottage.core import Core
from lounge import cache_followup as c7, cache_trial as rule
from lounge.cache_metric_receipts import Decision, Feed, Origin, report

OFFER = "11111111-2222-4333-8444-5555555555AB"
VOLUME = "21111111-2222-4333-8444-5555555555AB"
DECISION = "41111111-2222-4333-8444-5555555555AB"
OP = "51111111-2222-4333-8444-5555555555AB"
RIGHT = Decision(
    "A", "P", "I", OFFER, 9, 10, 0, VOLUME, DECISION, OP, True, 120.25, 11, 130.5, 12
)
SCOPE = dict(device="A", registration="P", phone="I", start=0, as_of=604800)


def sample(name):
    if os.getenv("C8_SWIFT"):
        return json.loads(
            (Path(os.environ["C8_SWIFT"]) / (name + ".json")).read_bytes()
        )
    s = dict(
        offer=OFFER,
        selectionRevision=9,
        rows=2 if name == "two" else 1,
        allocatedBytes=800,
        interrupted=name not in ("move", "legacy", "noProposal"),
    )
    r = dict(
        sample=s,
        unresolved=name
        in (
            "unknown",
            "wrongVolume",
            "wrongItem",
            "changed",
            "overlap",
            "pending",
            "missing",
            "two",
        ),
    )
    if name != "legacy":
        r["moved"] = dict(at=110, seq=10)
        if name != "noProposal":
            r["proposed"] = dict(at=100, seq=9)
    if name in ("done", "zero", "missing"):
        r["secondState"] = "completed"
    elif name == "cancelled":
        r["secondState"] = "cancelled"
    elif r["unresolved"]:
        r["secondState"] = "unknown"
    if name == "restored":
        r["restored"] = {"0": dict(at=115, seq=11)}
    if name in ("done", "zero"):
        r["empty"] = dict(
            index=0,
            volume=VOLUME,
            decision=DECISION,
            operation=OP,
            decidedAt=120.25,
            completedAt=130.5,
            measuredAt=131,
            beforeBytes=100,
            afterBytes=100 if name == "zero" else 110,
        )
    return r


def feed(name="done", proofs=(RIGHT,), events=()):
    return Feed("A", "P", "I", (Origin("A", "P", sample(name)),), proofs, events)


def run(f, **kw):
    return report(current=lambda: f, **dict(SCOPE, **kw))


@pytest.mark.parametrize(
    "mode",
    [
        "move",
        "cancelled",
        "unknown",
        "restored",
        "pending",
        "changed",
        "wrongVolume",
        "missing",
        "two",
        "wrongItem",
        "overlap",
        "noProposal",
    ],
)
def test_not_reclaimed(mode):
    r = run(feed(mode))
    assert r["earned"] == {} and r["evidence"]["moved_bytes"] == 800
    if mode == "restored":
        assert r["evidence"]["restored"][OFFER] == {"0": {"at": 115, "seq": 11}}
    if mode in ("missing", "cancelled", "unknown"):
        assert r["evidence"]["second_states"][OFFER] == (
            "completed" if mode == "missing" else mode
        )
    if mode == "noProposal":
        assert r["evidence"]["missing_moves"] == [OFFER]


@pytest.mark.parametrize(
    "change",
    [
        dict(approved=False),
        dict(device="B"),
        dict(registration="Q"),
        dict(phone="J"),
        dict(index=1),
        dict(volume="other"),
        dict(offer="different"),
        dict(selection=10),
        dict(move_seq=9),
        dict(decision=OFFER),
        dict(operation="different"),
        dict(decided_at=120),
        dict(completed_at=129),
        dict(decision_seq=10),
        dict(completion_seq=11),
        dict(index=False),
    ],
)
def test_wrong_proof(change):
    f = feed(proofs=(replace(RIGHT, **change),))
    assert not run(f)["earned"]


def test_current_and_replay():
    f = feed()
    assert not run(feed(proofs=()))["earned"]
    assert "moved_bytes" not in run(feed("legacy"))["evidence"]
    assert run(feed("zero"))["earned"] == dict(empty_delta_bytes=0)
    expected = run(f)
    assert expected["earned"] == dict(empty_delta_bytes=10)
    assert expected["evidence"]["empty_links"] == {OP: [OFFER, DECISION]}
    assert (
        run(replace(f, receipts=f.receipts * 2, decisions=f.decisions * 2)) == expected
    )
    assert not run(replace(f, decisions=(RIGHT, replace(RIGHT, approved=False))))[
        "earned"
    ]
    assert not run(f, end=130)["earned"]
    assert not run(f, end=131, as_of=131, start=130)["evidence"]["move_ids"]
    assert run(f, end=131, as_of=131, start=130)["earned"] == expected["earned"]
    assert report(current=iter([f, None]).__next__, **SCOPE) is None
    assert run(replace(f, registration="Q")) is None
    assert run(replace(f, receipts=(replace(f.receipts[0], device="B"),))) is None
    assert run(replace(f, receipts=f.receipts + feed("move").receipts)) is None


@pytest.mark.parametrize("engine", ["ref", "rust"])
@pytest.mark.parametrize("mode", ["move", "restored", "done"])
def test_whole_receipt_survives_c7_and_restart(tmp_path, engine, mode):
    f = feed(mode)
    r = f.receipts[0].record
    s, m, p = r["sample"], r["moved"], r["proposed"]
    watch = c7.Watch(
        "A", "P", OFFER, m["seq"], s["rows"], m["at"], 86510, 16, "end", True, None
    )
    row = c7.Receipt(
        "A", "P", OFFER, 9, 2, m["seq"], m["at"], p["seq"], p["at"], s, watch
    )
    db = Core(tmp_path / "book", engine)
    t = rule.Trial(db, "A")
    t.propose('{"cache.min_idle_days":3}', "trial", "agent", "basis", -4)
    t.review("trial", 2, "peer", True, -3)
    t.simulate(
        "trial",
        "basis",
        1,
        [rule.Past("old", "A", 604800, 800, True, 20, complete=True)],
        -2,
    )
    t.activate("trial", 1, 0)

    def source(*_):
        return c7.Snapshot("A", "P", "trial", "basis", 2, (row, row), True)

    _, events = c7.resume(t, 604800, source)
    original = deepcopy(events)
    state = t.read()
    out = run(replace(f, events=events + events[::-1]))
    assert (
        out["evidence"]["move_ids"] == [OFFER] and out["evidence"]["moved_bytes"] == 800
    )
    assert not out["conflicts"]
    assert out["earned"] == (dict(empty_delta_bytes=10) if mode == "done" else {})
    assert out["evidence"]["mature_move_ids"] == ([OFFER] if mode == "move" else [])
    assert original == events and t.read() == state
    assert (
        run(replace(f, events=events + (dict(events[1], allocated_bytes=900),))) is None
    )
    assert (
        run(replace(f, events=events + (dict(events[1], id="alias", seq=13),))) is None
    )
    reopened = rule.Trial(Core(tmp_path / "book", engine), "A")
    _, again = c7.resume(reopened, 604800, source)
    assert (
        reopened.read() == state and run(replace(feed(mode), events=again[::-1])) == out
    )
    if os.getenv("C8_CASES"):
        (Path(os.environ["C8_CASES"]) / (mode + "-" + engine + ".json")).write_text(
            json.dumps(dict(events=events, result=out), sort_keys=True, indent=2)
        )


def test_combined_order_and_incomplete_total():
    f = feed()
    second = sample("zero")
    second["sample"]["offer"] = "other"
    second["moved"]["seq"] = 21
    second["proposed"]["seq"] = 20
    second["moved"]["at"] = 150
    second["proposed"]["at"] = 140
    second["empty"].update(
        decision="another",
        operation="op2",
        decidedAt=151,
        completedAt=152,
        measuredAt=153,
        beforeBytes=110,
        afterBytes=100,
    )
    proof = replace(
        RIGHT,
        offer="other",
        decision="another",
        operation="op2",
        move_seq=21,
        decision_seq=22,
        completion_seq=23,
        decided_at=151,
        completed_at=152,
    )
    batch = replace(
        f, receipts=f.receipts + (Origin("A", "P", second),), decisions=(RIGHT, proof)
    )
    out = run(batch)
    assert out["earned"] == {"empty_delta_bytes": 0}
    assert out["evidence"]["empty_delta_bytes"] == {OP: 10, "op2": -10}
    assert out["evidence"]["moved_bytes"] == 1600
    assert (
        run(
            replace(
                batch,
                receipts=batch.receipts[::-1] * 2,
                decisions=batch.decisions[::-1] * 2,
            )
        )
        == out
    )
    partial = run(replace(batch, decisions=(RIGHT,)))
    assert partial["earned"] == {} and partial["evidence"]["empty_delta_bytes"] == {
        OP: 10
    }
    assert partial["evidence"]["unconfirmed_followup"] == ["other"]


def test_fresh_recheck_ignores_duplicate_delivery_but_not_withdrawal():
    f = feed()
    duplicate = replace(f, receipts=f.receipts * 2, decisions=f.decisions * 2)
    assert report(current=iter([f, duplicate]).__next__, **SCOPE) == run(f)
    assert report(current=iter([f, feed(proofs=())]).__next__, **SCOPE) is None
    assert report(current=iter([f, feed("restored")]).__next__, **SCOPE) is None


def test_measurement_after_snapshot_cannot_be_counted():
    r = feed()
    r.receipts[0].record["empty"]["measuredAt"] = 132
    assert run(r, end=131, as_of=131)["earned"] == {}
    assert run(r, end=131, as_of=132)["earned"] == dict(empty_delta_bytes=10)
