"""Synthetic host only. No device, filesystem probe or move."""

from copy import deepcopy

import pytest
from cottage.core import Core
from lounge.cache_contribution import history, record_move
from lounge.cache_observer import FIELDS, read_back

from test_cache_contribution import T, seal, submit

OFFER = "11111111-2222-4333-8444-555555555555"


def prepare(c):
    event = c.ingest(dict(source="paste", kind="user_share", subject="K"))[1]["id"]
    p = dict(
        event=event,
        registration="P",
        mac="M",
        volume="V",
        task="K",
        revision=2,
        target="X",
        fingerprint="F",
        basis="B",
        seq=40,
    )
    assert submit(c, p) and submit(c, p, True, at=T + 1)
    closed = seal(c, p)
    assert closed
    return p, closed


def host(plan, row):
    return dict(
        plan=plan,
        approved=True,
        canRead=True,
        offer=OFFER,
        index=1,
        execution="U",
        session="se",
        actor="E",
        source="S",
        destination="D",
        finishedAt=T + 2,
        seq=41,
        through=41,
        observer="O",
        row=row,
    )


@pytest.fixture(params=["ref", "rust"])
def sample(request, tmp_path):
    c = Core(tmp_path / "db", request.param)
    p, closed = prepare(c)
    row = dict(
        closeID=closed.upper(),
        offer=OFFER,
        index=1,
        movedBytes=500,
        beforeBytes=30,
        afterBytes=31,
    )
    return c, host(p, row)


def grant(c, h):
    from lounge.cache_move_bridge import move_grant

    return move_grant(c, current=lambda: h)


def ingest(c, h):
    return record_move(c, current=lambda: grant(c, h))


class Observer:
    actor = "O"
    mac = "M"

    def __init__(self, free):
        self.free = free
        self.calls = []

    def fingerprint(self, ref):
        self.calls.append(ref)
        return {"S": "absent", "D": "F"}[ref]

    def free_bytes(self, volume):
        self.calls.append(volume)
        assert volume == "V"
        return self.free


def measure(c, h, proof, observer, live=None):
    r = grant(c, h)["receipt"]
    request = dict(
        ref={k: r[k] for k in (*FIELDS, "revision")}, seq=42, lookup=r["receipt"]
    )

    def current():
        result = grant(c, h if live is None else live())
        return dict(result, evidence=proof) if result else None

    return read_back(c, request, current=current, observer=observer, now=lambda: T + 3)


def test_only_import_then_separate_read_after_restart(sample):
    c, h = sample
    event = h["plan"]["event"]
    before = c.trace(event)
    assert record_move(c, current=lambda: h["row"]) is None
    assert c.trace(event) == before
    proof = ingest(c, h)
    assert proof
    db = Core(c.path, c.backend)
    assert ingest(db, h) == proof
    saved = db.trace(event)
    assert saved["signals"] == before["signals"]
    assert len(saved["evidence"]) == len(before["evidence"]) + 1
    assert not history(db, current=lambda: dict(grant(db, h), reuse=["A1", "J1"]))
    observer = Observer(25)
    result = measure(db, h, proof, observer)
    detail = result["detail"]
    assert (
        detail["complete"]
        and detail["deltaBytes"] == -5
        and detail["creditedBytes"] == 0
    )
    assert observer.calls == ["S", "D", "V"]
    trace = db.trace(event)
    assert ingest(db, h) == proof
    assert measure(db, h, proof, observer) is None
    assert observer.calls == ["S", "D", "V"] and db.trace(event) == trace


def test_changed_or_missing_host_and_row(sample):
    c, h = sample
    p = h["plan"]
    other = c.ingest(dict(source="paste", kind="user_share", subject="Other"))[1]["id"]
    before = c.trace(p["event"]), c.trace(other)
    for key, value in dict(
        event=other,
        mac="M2",
        registration="Q",
        revision=3,
        volume="V2",
        target="Y",
        fingerprint="G",
        basis="other",
    ).items():
        assert not ingest(c, dict(h, plan=dict(p, **{key: value}))), key
    for key, value in dict(
        execution="U2",
        session="new-session",
        actor="another",
        approved=False,
        canRead=False,
        finishedAt=T,
        seq=42,
        through=42,
        index=0,
        offer="other",
        row=None,
        source="/local",
    ).items():
        assert not ingest(c, dict(h, **{key: value})), key
    for key, value in dict(
        closeID=other,
        index=True,
        offer=other,
        afterBytes=None,
        beforeBytes=-1,
        movedBytes=False,
        original="/private",
    ).items():
        assert not ingest(c, dict(h, row=dict(h["row"], **{key: value}))), key
    for key in h:
        incomplete = deepcopy(h)
        del incomplete[key]
        assert not ingest(c, incomplete), key
    assert before == (c.trace(p["event"]), c.trace(other))


def test_withdrawal_before_commit_or_during_observation(sample):
    c, h = sample
    event = h["plan"]["event"]
    before = c.trace(event)
    states = iter([h, None])
    assert not record_move(c, current=lambda: grant(c, next(states)))
    assert c.trace(event) == before
    proof = ingest(c, h)
    assert proof
    saved = c.trace(event)
    observer = Observer(100)
    states = iter([h, h, None])
    assert not measure(c, h, proof, observer, lambda: next(states))
    assert observer.calls == ["S"]
    assert not ingest(c, None)
    assert not ingest(c, dict(h, row=None))
    assert c.trace(event) == saved


def test_missing_observer_bytes_never_confirm(sample):
    c, h = sample
    proof = ingest(c, h)
    detail = measure(c, h, proof, Observer(None))["detail"]
    assert detail["state"] == "moved" and not detail["complete"]
    assert detail["deltaBytes"] is None and detail["creditedBytes"] == 0
    assert not history(c, current=lambda: dict(grant(c, h), reuse=["A1", "J1"]))


def test_conflicting_replay_and_real_zero(sample):
    c, h = sample
    h["row"].update(beforeBytes=0, afterBytes=0, movedBytes=0)
    proof = ingest(c, h)
    saved = c.trace(h["plan"]["event"])
    assert proof and not ingest(c, dict(h, row=dict(h["row"], movedBytes=7)))
    assert c.trace(h["plan"]["event"]) == saved
    detail = measure(c, h, proof, Observer(0))["detail"]
    assert (
        detail["complete"]
        and detail["deltaBytes"] == 0
        and detail["creditedBytes"] == 0
    )
