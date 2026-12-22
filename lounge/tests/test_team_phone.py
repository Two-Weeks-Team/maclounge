"""A phone choice opens a revocable review. Only a fresh answer can start it."""

import json
from pathlib import Path

import pytest

from lounge import phone_confirm

DATA = Path(__file__).resolve().parents[1] / "fixtures" / "team"
PREPARE = json.loads((DATA / "team-v1.json").read_bytes())["valid"][0]


def test_phone_revision():
    now = [100.25]
    current = [PREPARE.copy(), "phone", "session"]
    calls = []

    def submit(message, proof):
        calls.append((message, proof))
        if proof:
            return {"status": "verifying"}
        return {
            "status": {
                "approve": "pending_undo",
                "reject": "denied",
                "revoke": "cancelled",
            }[message["decision"]]
        }

    def start():
        calls.clear()
        now[0] = 100.25
        current[:] = [PREPARE.copy(), "phone", "session"]
        return phone_confirm.TeamPhone(lambda: tuple(current), submit, lambda: now[0])

    def writes():
        return sum(proof is not None for _, proof in calls)

    for change in ({"revision": 1}, {"request_id": "old"}, {"digest": "wrong"}):
        phone = start()
        phone.choose(dict(phone.review, **change), "approve")
        assert not calls and phone.status == "held"

    for field, changed in (
        (0, dict(PREPARE, revision=3)),
        (1, "other"),
        (2, "replacement"),
    ):
        phone = start()
        phone.choose(phone.review, "approve")
        assert phone.status == "pending_undo"
        now[0] += 10
        nonce = phone.gate()
        current[field] = changed
        phone.reply(nonce)
        assert phone.status == "held" and writes() == 0

    for choice, expected in (("reject", "denied"), ("revoke", "cancelled")):
        phone = start()
        if choice == "revoke":
            phone.choose(phone.review, "approve")
            now[0] += 9.9
        phone.choose(phone.review, choice)
        now[0] += 10
        assert phone.gate() is None and writes() == 0 and phone.status == expected

    phone = start()
    phone.choose(phone.review, "approve")
    now[0] += 9.999
    assert phone.gate() is None and writes() == 0
    phone.reply(None)
    assert writes() == 0
    now[0] = 110.25
    nonce = phone.gate()
    assert nonce and phone.gate() == nonce
    now[0] += 5
    phone.reply(nonce)
    assert phone.status == "held" and writes() == 0

    phone = start()
    phone.choose(phone.review, "approve")
    phone.choose(phone.review, "approve")
    now[0] += 10
    nonce = phone.gate()
    now[0] += 1
    phone.reply(nonce)
    phone.reply(nonce)
    assert len(calls) == 2 and writes() == 1 and phone.status == "verifying"
    assert calls[0][0] == calls[1][0]
    assert calls[1][1] == {
        "decision_id": calls[0][0]["request_id"],
        "session_id": "session",
        "confirmed_at": 111,
        "valid": True,
    }


@pytest.mark.parametrize(
    "cause", ["disconnect", "cancel", "correct", "nonce", "late", "clock"]
)
def test_abandoned_review_never_restarts(cause):
    now = [10]
    current = PREPARE.copy()
    calls = []

    def submit(message, proof):
        calls.append(proof)
        return {"status": "pending_undo"}

    phone = phone_confirm.TeamPhone(
        lambda: (current, "phone", "s"), submit, lambda: now[0]
    )
    phone.choose(phone.review, "approve")
    now[0] = 20
    nonce = phone.gate()
    if cause in ("disconnect", "cancel"):
        phone.invalidate(cause)
    if cause == "correct":
        current["source_digest"] = "0" * 64
    if cause == "clock":
        now[0] -= 1
    if cause == "late":
        now[0] = 26
    phone.reply("other" if cause == "nonce" else nonce)
    now[0] = 21
    phone.reply(nonce)
    assert phone.status == "held" and calls == [None]


@pytest.mark.parametrize(
    "change", ["none", "expiry", "device", "session", "stopped", "scope", "start"]
)
def test_lost_approval_can_only_restore_revocation(change):
    now = [100]
    current = [PREPARE, "phone", "session"]
    calls = []

    def submit(message, proof):
        calls.append((message["decision"], proof))
        if message["decision"] == "revoke":
            return {"status": "cancelled", "replay": False}
        return {"status": "held", "reason": "connection"}

    phone = phone_confirm.TeamPhone(lambda: tuple(current), submit, lambda: now[0])
    phone.choose(phone.review, "approve")
    query = dict(PREPARE, action="status", request_id="lookup")
    result = {"status": "pending_undo", "replay": False}
    now[0] += 9
    if change == "expiry":
        now[0] += 1
    elif change == "device":
        current[1] = "other"
    elif change == "session":
        current[2] = "other"
    elif change == "stopped":
        phone.invalidate("disconnect")
    elif change == "scope":
        query["operation_id"] = "other"
    elif change == "start":
        result["start"] = {}
    assert phone.recover_revocation(query, result) is (change == "none")
    phone.choose(phone.review, "approve")
    phone.choose(phone.review, "revoke")
    phone.choose(phone.review, "revoke")
    now[0] += 2
    assert phone.gate() is None
    assert phone.reply("stale") is None
    assert calls == [("approve", None)] + (
        [("revoke", None)] if change == "none" else []
    )


def test_recovered_revocation_never_restores_the_challenge():
    now = [100]
    calls = []
    query = dict(PREPARE, action="status", request_id="lookup")
    pending = {"status": "pending_undo", "replay": False}

    def submit(message, proof):
        calls.append((message["decision"], proof))

    phone = phone_confirm.TeamPhone(
        lambda: (PREPARE, "phone", "session"), submit, lambda: now[0]
    )
    phone.choose(phone.review, "approve")
    assert phone.recover_revocation(query, pending)
    now[0] += 10
    assert phone.gate() is None
    assert not phone.recover_revocation(query, pending)
    phone.choose(phone.review, "revoke")
    assert calls == [("approve", None)]


def test_paired_parent_supplies_only_a_confirmed_decision(monkeypatch, tmp_path):
    from lounge import team_bridge

    calls = []

    def request(self, message):
        header, frame = self.parent()
        assert header["device_id"] == message["device_id"] == "phone"
        assert frame["expected"] == message and frame["session_id"] == "s"
        calls.append(frame)
        return {"status": "verifying" if "confirmation" in frame else "pending_undo"}

    monkeypatch.setattr(team_bridge.TeamBridge, "request", request)
    tick = [20]
    session = {"device_id": "phone", "session_id": "s", "paired": True}
    phone = phone_confirm.TeamPhone.paired(
        tmp_path / "cli",
        "test",
        tmp_path,
        lambda: (PREPARE, session),
        lambda: tick[0],
        lambda: "2026-12-22T00:00:00Z",
    )
    phone.choose(phone.review, "approve")
    tick[0] += 10
    phone.reply(phone.gate())
    assert len(calls) == 2 and "confirmation" not in calls[0]
    assert calls[1]["confirmation"]["valid"] is True
    assert calls[0]["expected"] == calls[1]["expected"]
