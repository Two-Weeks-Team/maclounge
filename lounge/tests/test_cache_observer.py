"""C5. Only synthetic aliases and an independent read-only probe. No filesystem action."""

from copy import deepcopy

import pytest

from cottage.core import Core, canonical, sha


MiB = 1024**2
REF = dict(
    registration="P",
    mac="M",
    volume="V",
    task="K",
    revision=2,
    execution="U",
    receipt="R",
    fingerprint="F",
    target="X",
)
MOVE = dict(
    **REF,
    seq=41,
    finishedAt=1,
    actor="E",
    model="m1",
    source="S",
    destination="D",
    movedBytes=8 * MiB,
    beforeBytes=100 * MiB,
    afterBytes=100 * MiB,
    emptied=False,
)
REQUEST = dict(ref=REF, lookup="R", seq=42)


class Observer:
    actor = "O"
    mac = "M"
    model = "m2"

    def __init__(self, free=104 * MiB):
        self.calls = []
        self.values = {"S": "absent", "D": "F", "V": free}

    def fingerprint(self, alias):
        self.calls.append(alias)
        return self.values[alias]

    def free_bytes(self, volume):
        self.calls.append(volume)
        return self.values[volume]


@pytest.fixture(params=["ref", "rust"])
def ledger(request, tmp_path):
    return Core(tmp_path / "test.db", request.param)


def authority(c, move=MOVE):
    _, event = c.ingest(
        dict(source="paste", kind="user_share", subject="synthetic C4 move")
    )
    proof = c.add_evidence(
        dict(event_id=event["id"], source_ref="cache-move", excerpt=canonical(move))
    )
    return dict(
        event=event["id"],
        evidence=proof["id"],
        receipt=deepcopy(move),
        observer="O",
        approved=True,
        through=41,
        outcome="moved",
    )


def read(c, grant, probe, request=REQUEST, now=lambda: 2):
    from lounge.cache_observer import read_back

    return read_back(c, request, observer=probe, current=lambda: grant, now=now)


def test_same_receipt_different_observer_measurements(ledger):
    grant = authority(ledger)

    # Branches share the exact same receipt and proof. Roll back each synthetic trial.
    class Reset(Exception):
        pass

    for free, change in [(104, 4), (97, -3), (100, 0)]:
        with pytest.raises(Reset), ledger.tx():
            probe = Observer(free * MiB)
            signal = read(ledger, grant, probe)
            assert probe.calls == ["S", "D", "V"]
            trace = ledger.trace(grant["event"])
            assert trace["signals"] == [signal]
            assert signal["kind"] == "cache_readback"
            detail = signal["detail"]
            assert detail["ref"] == REF and detail["readBy"] == "O"
            assert detail["seq"] == 42 and detail["measuredAt"] == 2
            assert detail["state"] == "moved" and detail["complete"]
            assert detail["freeBytes"] == free * MiB
            assert detail["deltaBytes"] == change * MiB
            assert detail["creditedBytes"] == 0
            assert signal["evidence_ids"] == [e["id"] for e in trace["evidence"]]
            assert trace["evidence"][1]["revision"] == sha(canonical(detail))
            assert not any(
                trace[k]
                for k in (
                    "approval_requests",
                    "approval_decisions",
                    "receipts",
                    "tools",
                    "bridge",
                )
            )
            assert grant["receipt"] == MOVE
            raise Reset


def empty(c, grant):
    trace = c.trace(grant["event"])
    assert not trace["signals"]
    assert len(trace["evidence"]) == 1


def test_only_a_current_authorized_other_agent_can_read(ledger):
    grant = authority(ledger)
    for change in [
        dict(approved=False),
        dict(through=40),
        dict(through=43),
        dict(observer="E"),
        dict(observer="unassigned"),
        dict(evidence="missing"),
        dict(event="wrong"),
    ]:
        probe = Observer()
        if change.get("observer") == "E":
            probe.actor = "E"  # same agent with a new model
        assert read(ledger, grant | change, probe) is None
        assert not probe.calls
    for key in REF:
        probe = Observer()
        wrong = REF | {key: 1 if key == "revision" else "other"}
        assert read(ledger, grant, probe, REQUEST | dict(ref=wrong)) is None
        assert not probe.calls
    for change in [
        dict(lookup="other"),
        dict(seq=41),
        dict(seq=43),
        dict(seq=42.0),
        dict(ref=REF | dict(revision=2.0)),
        dict(claimedFreeBytes=MOVE["afterBytes"]),
    ]:
        probe = Observer()
        assert read(ledger, grant, probe, REQUEST | change) is None
        assert not probe.calls
    for bad in [
        None,
        grant | dict(receipt=MOVE | dict(source="other")),
        grant | dict(receipt=MOVE | dict(actor="other")),
    ]:
        probe = Observer()
        assert read(ledger, bad, probe) is None
        assert not probe.calls
    probe = Observer()
    probe.mac = "N"
    assert read(ledger, grant, probe) is None
    assert not probe.calls
    empty(ledger, grant)
    peer = Observer()
    peer.model = "m1"
    assert read(ledger, grant, peer)["detail"]["readBy"] == "O"


def test_gap_duplicate_restart_and_conflict(ledger):
    grant = authority(ledger)
    probe = Observer()
    assert read(ledger, grant | dict(through=40), probe) is None
    assert probe.calls == []
    original = read(ledger, grant, probe)
    assert original and original["detail"]["freeBytes"] == 104 * MiB
    reopened = Core(ledger.path, ledger.backend)
    for c in (ledger, reopened):
        conflict = Observer(105 * MiB)
        assert read(c, grant, conflict) is None
        assert not conflict.calls
        trace = c.trace(grant["event"])
        assert trace["signals"] == [original]
        assert len(trace["evidence"]) == 2


def test_revocation_or_restore_during_probe_stops_following_reads(ledger):
    grant = authority(ledger)
    for limit in (1, 2, 3):
        probe = Observer()

        def fingerprint(alias):
            probe.calls.append(alias)
            if len(probe.calls) == limit:
                grant["approved"] = False
            return probe.values[alias]

        probe.fingerprint = fingerprint

        def free_bytes(volume):
            probe.calls.append(volume)
            grant["through"] = 43
            return probe.values[volume]

        probe.free_bytes = free_bytes
        assert read(ledger, grant, probe) is None
        assert probe.calls == ["S", "D", "V"][:limit]
        empty(ledger, grant)
        grant.update(approved=True, through=41)


def test_missing_time_order_and_missing_fingerprints(ledger):
    grant = authority(ledger)
    for t in [None, False, 0, 1]:
        probe = Observer()
        assert read(ledger, grant, probe, now=lambda: t) is None
        assert not probe.calls
    times = iter([3, 2])
    assert read(ledger, grant, Observer(), now=lambda: next(times)) is None
    for location, bad in [("S", None), ("D", ""), ("V", -1), ("V", False)]:
        probe = Observer()
        probe.values[location] = bad
        assert read(ledger, grant, probe) is None
    empty(ledger, grant)


@pytest.mark.parametrize(
    "source,destination,state",
    [
        ("absent", "G", "mismatch"),
        ("G", "F", "occupied-unknown-origin"),
        ("F", "absent", "restored"),
        ("absent", "absent", "missing"),
    ],
)
def test_changed_locations_are_not_move_confirmation(
    ledger, source, destination, state
):
    grant = authority(ledger)
    probe = Observer()
    probe.values.update(S=source, D=destination)
    detail = read(ledger, grant, probe)["detail"]
    assert detail["state"] == state
    assert not detail["complete"] and detail["creditedBytes"] == 0


def test_missing_capacity_is_not_zero_or_completion(ledger):
    grant = authority(ledger)
    detail = read(ledger, grant, Observer(None))["detail"]
    assert detail["state"] == "moved"
    assert detail["freeBytes"] is detail["deltaBytes"] is None
    assert not detail["complete"]


def test_one_remaining_item_does_not_confirm_a_partial_move(ledger):
    grant = authority(
        ledger, MOVE | dict(planned=["X", "Y"], unrestored=["X"], failed=["Y"])
    )
    grant["outcome"] = "partial"
    detail = read(ledger, grant, Observer())["detail"]
    assert detail["state"] == "partial" and not detail["complete"]


def test_signal_write_failure_leaves_no_orphan_evidence(ledger, monkeypatch):
    grant = authority(ledger)

    def fail(row):
        raise RuntimeError("signal unavailable")

    monkeypatch.setattr(ledger, "record_signal", fail)
    with pytest.raises(RuntimeError, match="signal unavailable"):
        read(ledger, grant, Observer())
    empty(ledger, grant)


def test_absent_observer_approval_or_receipt_is_not_a_reading(ledger):
    grant = authority(ledger)
    for field in grant:
        incomplete = grant.copy()
        incomplete.pop(field)
        probe = Observer()
        assert read(ledger, incomplete, probe) is None
        assert not probe.calls
    for outcome in ("kept", "partial", "alreadyUsed", "unknown"):
        probe = Observer()
        assert read(ledger, grant | dict(outcome=outcome), probe) is None
        assert not probe.calls
    assert read(ledger, grant, None) is None
    empty(ledger, grant)


def test_proof_must_belong_to_the_exact_execution_even_in_one_event(ledger):
    grant = authority(ledger)
    move = MOVE | dict(execution="other", receipt="R2")
    proof = ledger.add_evidence(
        dict(event_id=grant["event"], source_ref="cache-move", excerpt=canonical(move))
    )
    probe = Observer()
    assert read(ledger, grant | dict(evidence=proof["id"]), probe) is None
    assert not probe.calls
    assert not ledger.trace(grant["event"])["signals"]


def test_sequence_is_device_scoped_and_cannot_rewind(ledger):
    def submit(mac, seq):
        actor = Observer()
        actor.mac = mac
        ref = REF | dict(mac=mac, receipt=f"R{seq}", execution=f"U{seq}")
        grant = authority(ledger, MOVE | ref | dict(seq=seq))
        return read(
            ledger,
            grant | dict(through=seq),
            actor,
            dict(seq=seq + 1, ref=ref, lookup=ref["receipt"]),
        )

    assert submit("M", 41)
    assert submit("N", 41)
    assert submit("M", 39) is None
    assert submit("M", 43)
    assert len(ledger.q("SELECT 1 FROM signals")) == 3


def test_concurrent_replay_between_sample_and_save_cannot_append_twice(ledger):
    grant = authority(ledger)
    other = Core(ledger.path, ledger.backend)
    probe = Observer(97 * MiB)

    def finish_first(volume):
        assert read(other, grant, Observer())
        return probe.values[volume]

    probe.free_bytes = finish_first
    assert read(ledger, grant, probe) is None
    trace = ledger.trace(grant["event"])
    assert len(trace["evidence"]) == 2 and len(trace["signals"]) == 1
    assert trace["signals"][0]["detail"]["freeBytes"] == 104 * MiB
