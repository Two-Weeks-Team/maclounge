"""R05-E: the wording of an approved draft changes before it runs.

The old approval and its scheduled run end at once and never run, resent or after a restart. A rejected revision has
no effect; the revision approved under its own digest runs once. Kept apart from R05, which corrects the source.
"""

import json
from email import message_from_bytes

import pytest
from cottage.core import Core, uid

from lounge.daemon import drain
from lounge.runner import amend, resolve
from lounge.scenes import ledger, outbox, run


def later(c, seconds=60):
    from lounge.scenes import later as tick

    return tick(c, seconds)


@pytest.fixture(params=["rust", "ref"])
def c(request, tmp_path, monkeypatch):
    if request.param == "ref":
        monkeypatch.setenv("LOUNGE_REF", "1")
    else:
        monkeypatch.delenv("LOUNGE_REF", raising=False)
    return ledger(tmp_path / "r05e")


def approved(c):
    (r,) = run(c, "promise_17")["approval_requests"]
    receipt = resolve(c, r, "approve")
    assert receipt["state"] == "pending_undo"
    return r, receipt


def edited(r):
    args = dict(r["args"])
    key = next(k for k in ("body", "content", "text") if k in args)
    args[key] = args[key] + "\n확인 부탁드립니다."
    return args


def test_an_approved_draft_changed_before_it_runs_never_runs_as_approved(c, tmp_path):
    r, receipt = approved(c)
    new = amend(c, r["id"], edited(r))
    assert new["digest"] != r["digest"]
    assert c.get("receipts", receipt["id"])["state"] == "cancelled"
    # The old approval sent again is refused, before and after a restart, and nothing runs.
    with pytest.raises(Exception):
        c.decide(
            dict(
                request_id=r["id"], digest=r["digest"], device="iphone", type="approve"
            )
        )
    later(c)
    again = Core(c.home / "lounge.db")
    with pytest.raises(Exception):
        again.decide(
            dict(request_id=r["id"], digest=r["digest"], device="mac", type="approve")
        )
    later(again)
    assert outbox(again) == []
    # The revision turned down: still nothing.
    resolve(again, new, "reject")
    later(again)
    assert outbox(again) == []
    assert [
        x["state"]
        for x in again.trace(again.get("verdicts", r["verdict_id"])["event_id"])[
            "receipts"
        ]
    ] == ["cancelled"]


def test_the_revision_approved_under_its_own_digest_runs_once(c):
    r, receipt = approved(c)
    new = amend(c, r["id"], edited(r))
    # A decision carrying the old digest for the new request is refused.
    with pytest.raises(Exception):
        c.decide(
            dict(request_id=new["id"], digest=r["digest"], device="mac", type="approve")
        )
    done = resolve(c, new, "approve")
    later(c)
    later(c, 120)
    files = outbox(c)
    assert len(files) == 1
    sent = message_from_bytes(files[0].read_bytes()).get_payload(decode=True).decode()
    assert "확인 부탁드립니다" in sent
    assert c.get("receipts", done["id"])["state"] == "done"
    assert c.get("receipts", receipt["id"])["state"] == "cancelled"


def test_a_change_after_the_run_started_is_refused(c):
    r, receipt = approved(c)
    later(c)
    assert c.get("receipts", receipt["id"])["state"] == "done"
    with pytest.raises(Exception):
        amend(c, r["id"], edited(r))
    assert len(outbox(c)) == 1


def test_a_change_sent_from_the_mac_goes_through_the_host_inbox(c):
    r, receipt = approved(c)
    frame = dict(
        v=1,
        id=uid(),
        type="amend",
        body=dict(request_id=r["id"], args=edited(r)),
        ts=receipt["undo_until"],
    )
    c.q(
        "INSERT INTO inbox VALUES(?,?)",
        frame["id"],
        json.dumps(dict(frame, received_at=None)),
    )
    drain(c)
    assert c.get("receipts", receipt["id"])["state"] == "cancelled"
    pending = [
        x for x in c.data("SELECT data FROM approval_requests") if x["id"] != r["id"]
    ]
    assert len(pending) == 1 and pending[0]["digest"] != r["digest"]
    later(c)
    assert outbox(c) == []
