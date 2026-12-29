"""Synthetic host only. No device, filesystem probe or move."""

from copy import deepcopy

import pytest
from cottage.core import Core
from lounge.cache_contribution import close_plan, history, record_move
from lounge.cache_observer import FIELDS, read_back

from test_cache_contribution import T, closing, seal, submit

OFFER = "11111111-2222-4333-8444-5555555555ab"


def phone(plan, selection="a" * 64):
    return dict(closing(plan), phoneRow=dict(offer=OFFER, index=1, selection=selection))


def draft(c):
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
    return p


def prepare(c, selection="a" * 64):
    p = draft(c)
    closed = close_plan(c, current=lambda: phone(p, selection), now=lambda: T + 1)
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
        selection="a" * 64,
        offer=OFFER.upper(),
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
        selection="b" * 64,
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


def test_same_wrong_row_on_both_sides(sample):
    c, h = sample
    before = c.trace(h["plan"]["event"])
    for fields in (dict(index=0), dict(offer=h["plan"]["event"])):
        assert ingest(c, dict(h, **fields, row=dict(h["row"], **fields))) is None
    assert c.trace(h["plan"]["event"]) == before


@pytest.mark.parametrize("engine", ["ref", "rust"])
def test_no_retrofit_of_legacy_close(engine, tmp_path):
    c = Core(tmp_path / "db", engine)
    p = draft(c)
    legacy = seal(c, p)
    assert legacy
    assert not close_plan(c, current=lambda: phone(p), now=lambda: T + 1)
    assert not ingest(
        c,
        host(
            p,
            dict(
                closeID=legacy,
                selection="a" * 64,
                offer=OFFER,
                index=1,
                movedBytes=1,
                beforeBytes=2,
                afterBytes=3,
            ),
        ),
    )
    assert len(c.trace(p["event"])["evidence"]) == 2


@pytest.mark.parametrize("engine", ["ref", "rust"])
def test_cannot_reassign_offer(engine, tmp_path):
    c = Core(tmp_path / "fresh", engine)
    p, _ = prepare(c)
    for changes in (
        dict(index=0),
        dict(index=True),
        dict(index=-1),
        dict(offer=p["event"]),
        dict(selection="b" * 64),
        dict(selection=""),
    ):
        g = phone(p)
        g["phoneRow"].update(changes)
        assert not close_plan(c, current=lambda: g, now=lambda: T + 1)
    assert not seal(c, p)
    other = c.ingest(dict(source="paste", kind="user_share", subject="Else"))[1]["id"]
    g = phone(dict(p, event=other, mac="N", task="J"))
    assert not close_plan(c, current=lambda: g, now=lambda: T + 1)
    assert not c.trace(other)["signals"]
    g["phoneRow"]["offer"] = OFFER.upper()
    g["phoneRow"]["index"] = 0
    assert not close_plan(c, current=lambda: g, now=lambda: T + 1)
    assert not c.trace(other)["signals"]


@pytest.mark.parametrize("engine", ["ref", "rust"])
def test_commit_failure_reopen_and_live_checks(engine, tmp_path, monkeypatch):
    from lounge.cache_move_bridge import committed_row

    c = Core(tmp_path / "db", engine)
    p = draft(c)
    g = phone(p)
    expected = g["phoneRow"]
    before = c.trace(p["event"])
    query = c.q

    def failure(sql, *args):
        if sql == "COMMIT":
            raise OSError("synthetic commit failure")
        return query(sql, *args)

    with monkeypatch.context() as m:
        m.setattr(c, "q", failure)
        with pytest.raises(OSError):
            close_plan(c, current=lambda: g, now=lambda: T + 1)
    db = Core(c.path, engine)
    assert db.trace(p["event"]) == before
    assert not committed_row(db, current=lambda: g)
    with db.tx():
        closed = close_plan(db, current=lambda: g, now=lambda: T + 1)
        assert closed and not committed_row(db, current=lambda: g)
    db = Core(c.path, engine)
    trace = db.trace(p["event"])
    assert close_plan(db, current=lambda: g, now=lambda: T + 99) == closed
    assert committed_row(db, current=lambda: g) == dict(expected, closeID=closed)
    assert not ingest(db, host(p, dict(expected, closeID=closed)))
    assert db.trace(p["event"]) == trace
    for change in (
        dict(phase="done"),
        dict(allowed=False),
        dict(session="new"),
        dict(actor="not-E"),
        dict(execution="V"),
        dict(plan=dict(p, revision=3)),
        dict(plan=dict(p, basis="new")),
        dict(phoneRow=dict(expected, index=0)),
    ):
        assert not committed_row(db, current=lambda: dict(g, **change))
    states = iter([g, None])
    assert not committed_row(db, current=lambda: next(states))
    assert db.trace(p["event"]) == trace
    assert not any(
        trace[k]
        for k in (
            "receipts",
            "approval_requests",
            "approval_decisions",
            "tools",
            "bridge",
        )
    )
