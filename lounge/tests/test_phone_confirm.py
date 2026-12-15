"""A phone approval runs only after the same phone session confirms it once the cancel wait is over."""

import json

import pytest
from cottage.core import Core, stamp, uid
from lounge.daemon import drain
from lounge.executor import tick
from lounge.phone_confirm import later
from lounge.runner import handle, seed
from lounge.scenes import SCENES


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "lounge.db", request.param)
    seed(c)
    handle(c, SCENES["promise_17"], "replay")
    return c


def request(c):
    (r,) = c.data(
        "SELECT a.data FROM approval_requests a LEFT JOIN approval_decisions d ON d.id=a.id WHERE d.id IS NULL"
        " ORDER BY a.rowid DESC LIMIT 1"
    )
    return r


def approve(c, device):
    r = request(c)
    return c.decide(
        dict(request_id=r["id"], digest=r["digest"], device=device, type="approve")
    )


def frame(c, kind, received_at=None, **body):
    f = dict(
        v=1,
        id=uid(),
        type=kind,
        body=body,
        ts=stamp(),
        received_at=received_at or stamp(),
    )
    c.q("INSERT INTO inbox VALUES(?,?)", f["id"], json.dumps(f))
    drain(c)


def out(c, kind):
    return [
        json.loads(b)
        for (b,) in c.q(
            "SELECT body_json FROM bridge_queue WHERE kind=? ORDER BY seq", kind
        )
    ]


def state(c, rec):
    return c.data("SELECT data FROM receipts WHERE id=?", rec["id"])[0]


def ran(c):
    return c.q(
        "SELECT count(*) FROM receipts WHERE json_extract(data,'$.state') IN ('executing','done')"
    )[0][0]


def test_a_phone_approval_runs_once_the_phone_confirms_in_time(c):
    rec = approve(c, "iphone")
    after = later(rec["undo_until"], 1)
    assert tick(c, now=after) == [] and ran(c) == 0
    (ask,) = out(c, "phone_confirm")
    assert ask["receipt_id"] == rec["id"] and ask["deadline"] == later(after, 5)
    # Asking again before the deadline sends nothing new.
    tick(c, now=later(after, 2))
    assert len(out(c, "phone_confirm")) == 1
    frame(
        c,
        "phone_confirm",
        received_at=later(after, 3),
        receipt_id=rec["id"],
        nonce=ask["nonce"],
        ok=True,
    )
    (done,) = tick(c, now=later(after, 4))
    assert done["state"] == "done" and ran(c) == 1


def test_no_answer_in_five_seconds_holds_the_run_and_asks_for_a_new_approval(c):
    rec = approve(c, "iphone")
    after = later(rec["undo_until"], 1)
    tick(c, now=after)
    (ask,) = out(c, "phone_confirm")
    tick(c, now=later(after, 6))
    held = state(c, rec)
    assert held["state"] == "blocked" and held["result"] == dict(
        reason="phone_unconfirmed", detail="no_reply"
    )
    assert ran(c) == 0
    fresh = request(c)
    assert (
        fresh["id"] != rec["request_id"]
        and fresh["args"] == c.get("approval_requests", rec["request_id"])["args"]
    )
    # The answer that comes after the hold changes nothing.
    frame(c, "phone_confirm", receipt_id=rec["id"], nonce=ask["nonce"], ok=True)
    assert out(c, "error") and ran(c) == 0
    # The user approves again on the Mac: no phone needed, it runs after its own cancel wait.
    again = approve(c, "mac")
    (done,) = tick(c, now=later(again["undo_until"], 1))
    assert done["state"] == "done" and ran(c) == 1


def test_a_late_or_wrong_answer_and_a_lost_phone_hold_the_run(c):
    rec = approve(c, "iphone")
    after = later(rec["undo_until"], 1)
    tick(c, now=after)
    (ask,) = out(c, "phone_confirm")
    frame(
        c,
        "phone_confirm",
        received_at=later(after, 1),
        receipt_id=rec["id"],
        nonce="other",
        ok=True,
    )
    assert out(c, "error") and state(c, rec)["state"] == "pending_undo"
    frame(
        c,
        "phone_confirm",
        received_at=later(after, 6),
        receipt_id=rec["id"],
        nonce=ask["nonce"],
        ok=True,
    )
    assert state(c, rec)["result"]["detail"] == "late" and ran(c) == 0

    other = approve(c, "iphone")
    after = later(other["undo_until"], 1)
    tick(c, now=after)
    ask = out(c, "phone_confirm")[-1]
    frame(
        c,
        "phone_confirm",
        received_at=after,
        receipt_id=other["id"],
        nonce=ask["nonce"],
        ok=False,
        reason="disconnected",
    )
    assert state(c, other)["result"] == dict(
        reason="phone_unconfirmed", detail="disconnected"
    )
    assert tick(c, now=later(after, 10)) == [] and ran(c) == 0


def test_a_mac_approval_never_waits_on_the_phone(c):
    rec = approve(c, "mac")
    (done,) = tick(c, now=later(rec["undo_until"], 1))
    assert done["state"] == "done" and out(c, "phone_confirm") == []


def test_a_confirmation_asked_before_a_restart_still_holds_after_it(c, tmp_path):
    rec = approve(c, "iphone")
    after = later(rec["undo_until"], 1)
    tick(c, now=after)
    again = Core(tmp_path / "lounge.db", c.backend)
    # The claim alone never takes an unconfirmed phone run, whatever calls it.
    assert again.claim_executable(later(after, 3)) == []
    tick(again, now=later(after, 7))
    assert state(again, rec)["state"] == "blocked" and ran(again) == 0
