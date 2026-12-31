"""Synthetic inputs through the existing application pump on a temporary Core."""

import json
from copy import deepcopy
from dataclasses import asdict, replace
from pathlib import Path
import os

import pytest

from cottage.core import Core
from lounge import cache_host, cache_metrics as metrics
from lounge.cache_trial import DAY, WEEK
from test_cache_followup import receipt
from test_cache_metric_receipts import OFFER, RIGHT, sample
import test_cache_trial_host as c7_cases

book = c7_cases.book
paired = c7_cases.paired


SCOPE = metrics.Scope("A", "P", "I", "epoch", 9)


def inputs(*rows, scope=SCOPE, through=60, **kw):
    grant = metrics.Grant(
        scope, True, True, through, tuple(sorted({r["sample"]["offer"] for r in rows}))
    )
    batch = dict(scope=asdict(scope), through=through, receipts=list(rows), plans=[])
    return grant, metrics.Records(batch, **kw)


def query(
    core, grant, rows, *, current=None, read=None, start=0, as_of=WEEK, scope=SCOPE
):
    answers = []

    def pump(host):
        answers.append(
            metrics.summary(
                host,
                scope=scope,
                start=start,
                as_of=as_of,
                current=current or (lambda: grant),
                read=read or (lambda: rows),
            )
        )

    # Each run is an independent live service on the same synthetic ledger.
    reopened = Core(core.path, core.backend)
    cache_host.connect(reopened, pump)
    host = cache_host.CacheHost.start(reopened)
    before = reopened.db.total_changes if core.backend == "ref" else None
    host.poll()
    if before is not None:
        assert before == reopened.db.total_changes
    (result,) = answers
    if core.backend == "ref":
        reopened.db.close()
    if result is None:
        return None
    assert type(result) is bytes and len(result) <= 1024
    result = json.loads(result)
    assert result["version"] == 1 and result["fromUTC"] == start
    assert result["untilUTC"] == start + WEEK and result["asOfUTC"] == as_of
    return result


def save(name, result):
    if os.getenv("C8_CASES"):
        data = json.dumps(result, separators=(",", ":"), sort_keys=True).encode()
        (Path(os.environ["C8_CASES"]) / (name + ".wire")).write_bytes(data)


def test_one_moved_receipt_is_not_earned_or_a_zero_measurement(book):
    r = sample("move")
    result = query(book, *inputs(r, r))
    assert result == {
        "version": 1,
        "fromUTC": 0,
        "untilUTC": WEEK,
        "asOfUTC": WEEK,
        "observed": {"moves": 1, "movedBytes": 800, "unknown24h": 1},
    }
    assert OFFER not in json.dumps(result)
    save("move", result)
    assert query(book, *inputs()) is None
    for mode in ("legacy", "noProposal"):
        assert query(book, *inputs(sample(mode))) is None
    for mode in (
        "restored",
        "missing",
        "changed",
        "unknown",
        "overlap",
        "pending",
        "two",
        "done",
    ):
        assert query(book, *inputs(sample(mode))) == result


@pytest.mark.parametrize(
    ("mode", "after", "expected"),
    [
        ("done", 110, 10),
        ("zero", 100, 0),
        ("done", 90, -10),
    ],
)
def test_only_a_matched_emptying_has_a_signed_amount(book, mode, after, expected):
    row = sample(mode)
    row["empty"]["afterBytes"] = after
    grant, src = inputs(row, decisions=(RIGHT, RIGHT))
    result = query(book, grant, src)
    assert result["earned"] == {"emptyDeltaBytes": expected}
    assert result["observed"]["emptyings"] == 1
    assert "spent" not in result
    save("empty-" + str(expected), result)
    assert "earned" not in query(book, grant, replace(src, decisions=()))
    assert "earned" not in query(
        book, grant, replace(src, decisions=(replace(RIGHT, approved=False),))
    )
    # Period ownership follows completion, separately for the move and D3.
    later = query(book, grant, src, start=130, as_of=130 + WEEK)
    assert later["observed"] == {"emptyings": 1} and later["earned"] == result["earned"]
    assert query(book, grant, src, start=131, as_of=131 + WEEK) is None


def test_untrusted_input_or_stale_current_holds_without_reading(book):
    grant, data = inputs(sample("move"))
    host = cache_host.CacheHost.start(book)
    calls = []

    def read():
        calls.append(True)
        return data

    assert (
        metrics.summary(
            host, scope=SCOPE, start=0, as_of=WEEK, current=lambda: grant, read=read
        )
        is None
    )
    for bad in (
        None,
        replace(grant, allowed=False),
        replace(grant, complete=False),
        replace(grant, allowed=1),
        replace(grant, scope=replace(SCOPE, grant="renewed")),
        replace(grant, scope=replace(SCOPE, registration="foreign")),
        replace(grant, scope=replace(SCOPE, phone="other")),
    ):
        assert query(book, bad, data, read=read) is None
    assert not calls
    assert query(book, grant, data, as_of=WEEK - 1) is None
    assert query(book, grant, data, start=False) is None


def test_reauthorize_through_the_local_read_and_reject_partial_manifest(book):
    grant, data = inputs(sample("move"))
    assert query(book, grant, data, current=iter([grant, None]).__next__) is None
    assert query(book, grant, data, read=iter([data, None]).__next__) is None
    changed = deepcopy(data)
    changed.batch["receipts"][0]["sample"]["allocatedBytes"] += 1
    assert query(book, grant, data, read=iter([data, changed]).__next__) is None
    repeat = replace(data, batch=dict(data.batch, receipts=data.batch["receipts"] * 2))
    assert query(book, grant, data, read=iter([data, repeat]).__next__)
    for bad in (
        dict(through=9),
        dict(offers=()),
        dict(offers=(OFFER, "missing")),
        dict(through=2**63 - 1),
    ):
        assert query(book, replace(grant, **bad), data) is None
    for bad in (
        dict(device="B"),
        dict(grant="old"),
        dict(selection=8),
        dict(registration="R"),
    ):
        row = replace(data, batch=dict(data.batch, scope=asdict(replace(SCOPE, **bad))))
        assert query(book, grant, row) is None
    assert not book.q("SELECT * FROM store_items")


def trial_inputs(p, feed):
    records = []
    entries = []
    for entry in feed.rows:
        entry = replace(entry, record=dict(entry.record, through=60))
        entries.append(entry)
        records.append(
            dict(
                unresolved=False,
                **{k: v for k, v in entry.record.items() if k != "through"},
            )
        )
    grant, rows = inputs(*records, trial=replace(feed, rows=tuple(entries)))
    auth = metrics.Observation(
        p.current("project"), p.trial.read()["events"][-1]["seq"]
    )
    return replace(grant, observation=auth), rows


def test_only_committed_c7_r8_r9_without_another_tick(paired):
    p = paired
    p.start()
    pending = p.observed(receipt(5, WEEK - 1, 2, span=1))
    assert p.call("observe", WEEK, pending)[0]["report"]["decision"] is None
    saved = p.trial.read()
    grant, rows = trial_inputs(p, pending)
    r8 = query(p.db, grant, rows)
    assert r8["observed"] == {
        "moves": 3,
        "movedBytes": 2400,
        "mature24h": 2,
        "pending24h": 1,
    }
    assert r8["spent"] == {"regeneratedProposals": 1}
    assert "earned" not in r8
    assert p.trial.read() == saved
    save("R8", r8)
    late = p.observed(receipt(5, WEEK - 1, 2, 3601))
    mature_at = WEEK + DAY - 1
    assert query(p.db, *trial_inputs(p, late), as_of=mature_at) is None
    assert p.trial.read() == saved
    assert p.call("observe", mature_at, late)[0]["rolled_back"]
    assert query(p.db, *trial_inputs(p, late), as_of=mature_at) is None
    p.version = 1
    grant, rows = trial_inputs(p, late)
    state = p.trial.read()
    r9 = query(p.db, grant, rows, as_of=mature_at)
    assert r9["observed"] == {"moves": 3, "movedBytes": 2400, "mature24h": 3}
    assert r9["spent"] == {"regeneratedProposals": 2}
    save("R9", r9)
    p.reopen()
    assert query(p.db, grant, rows, as_of=mature_at) == r9
    assert p.trial.read() == state
    assert [r["action"] for r in state["events"]].count("rollback") == 1


def test_c7_r10_excludes_exact_end_keeps_state_and_does_not_leak_evidence(paired):
    p = paired
    p.start()
    src = p.observed(receipt(5, 2 * DAY, 2, DAY))
    report, _ = p.call("observe", WEEK, src)
    assert report["report"]["decision"] == "keep"
    grant, rows = trial_inputs(p, src)
    original = p.trial.read()
    r10 = query(p.db, grant, rows)
    assert r10["spent"] == {"regeneratedProposals": 1}
    assert r10["observed"]["mature24h"] == 3
    assert p.trial.read() == original
    save("R10", r10)
    for hidden in (
        "trial",
        "keep",
        "basis",
        "research",
        "review",
        "0000-",
        "epoch",
        "watch",
        "offer",
        "device",
        "evidence",
    ):
        assert hidden not in json.dumps(r10)
    repeated = replace(rows, trial=replace(rows.trial, rows=rows.trial.rows[::-1] * 2))
    assert query(p.db, grant, repeated) == r10


def test_measured_zero_and_gap_are_distinct(paired):
    p = paired
    p.start()
    a = receipt(1, -5 * DAY, 1, DAY - 1)
    yes = receipt(3, 0, 2)
    gap = receipt(4, 2 * DAY, 2)
    missing = replace(gap, watch=None)
    feed = p.feed(*(p.entry(row) for row in (a, yes, missing)))
    assert p.call("observe", WEEK, feed)
    grant, rows = trial_inputs(p, feed)
    checked = query(p.db, grant, rows)
    assert checked["observed"] == {
        "moves": 2,
        "movedBytes": 1600,
        "mature24h": 1,
        "unknown24h": 1,
    }
    assert checked["spent"] == {"regeneratedProposals": 0}
    save("measured-zero", checked)
    # A previously sealed gap must never become a new observed negative here.
    repaired = replace(feed, rows=feed.rows[:-1] + (p.entry(gap),))
    assert query(p.db, *trial_inputs(p, repaired)) is None


@pytest.mark.parametrize(
    "mode",
    [
        "lost watch",
        "selection",
        "moved order",
        "stale sequence",
        "grant",
        "legacy",
        "authority",
        "version",
        "cross scope",
        "earlier",
        "partial",
        "omitted",
    ],
)
def test_no_backfill_or_cross_scope_reuse(paired, mode):
    p = paired
    p.start()
    src = p.observed(receipt(5, 2 * DAY, 2, DAY))
    assert p.call("observe", WEEK, src)
    grant, rows = trial_inputs(p, src)
    auth = grant.observation
    data = rows.trial
    if mode == "lost watch":
        data = replace(
            data, rows=data.rows[:-1] + (replace(data.rows[-1], watch=None),)
        )
    elif mode == "selection":
        data.rows[0].record["sample"]["selectionRevision"] = 8
    elif mode == "moved order":
        data.rows[0].record["moved"]["seq"] += 1
    elif mode == "stale sequence":
        grant = replace(grant, observation=replace(auth, sequence=auth.sequence - 1))
    elif mode == "grant":
        grant = replace(
            grant, observation=replace(auth, access=replace(auth.access, allowed=False))
        )
    elif mode == "legacy":
        data = None
    elif mode == "authority":
        grant = replace(grant, observation=None)
    elif mode == "version":
        grant = replace(
            grant, observation=replace(auth, access=replace(auth.access, current=1))
        )
    elif mode == "cross scope":
        data = replace(data, scope=replace(data.scope, registration="X"))
    elif mode == "earlier":
        data.rows[-1].audit["idleSeconds"] += 1
    elif mode == "partial":
        data = replace(data, complete=False)
    elif mode == "omitted":
        data = replace(data, rows=data.rows[:-1])
    assert query(p.db, grant, replace(rows, trial=data)) is None


@pytest.mark.parametrize(
    "mode",
    [
        "new sample",
        "unrecognized row",
        "extra bytes",
        "negative overflow",
        "false interrupted",
        "alternate proof",
        "bad empty state",
        "zero restore",
        "empty restore",
    ],
)
def test_projection_refuses_ambiguous_or_inconsistent_originals(book, mode):
    r = sample("done")
    if mode == "new sample":
        r["sample"]["regenerated"] = True
    elif mode == "unrecognized row":
        r["automatic_recovery"] = True
    elif mode == "extra bytes":
        r["sample"]["rows"] = 2**63
    elif mode == "negative overflow":
        r["proposed"]["at"] = -(2**80)
    elif mode == "false interrupted":
        r["sample"]["interrupted"] = False
    elif mode == "alternate proof":
        r["empty"]["verified"] = True
    elif mode == "bad empty state":
        r["secondState"] = "cancelled"
    elif mode == "zero restore":
        r["restored"] = 0
    elif mode == "empty restore":
        r["restored"] = {}
    assert query(book, *inputs(r, decisions=(RIGHT,))) is None
