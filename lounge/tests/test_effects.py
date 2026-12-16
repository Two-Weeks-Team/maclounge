"""Approval to verified file: one effect per intent, cancels by host receive time, no blind reruns."""

import json
import os
import subprocess
import sys
from datetime import datetime, timedelta

import pytest
from cottage import core
from cottage.core import Core, stamp, uid
from lounge.daemon import drain
from lounge.executor import local_files, lookup, tick

BACKENDS = ["ref"] + (["rust"] if core._core else [])


@pytest.fixture(params=BACKENDS)
def c(request, tmp_path):
    return Core(tmp_path / "lounge.db", request.param)


def request(c, body="12월 17일 전달", subject="시안"):
    _, e = c.ingest(
        dict(
            source="paste",
            kind="user_share",
            subject=subject,
            payload=dict(text=body, attendees=["min@example.invalid"]),
        )
    )
    ev = c.add_evidence(dict(event_id=e["id"], source_ref="mail", excerpt=body))
    v = c.record_verdict(
        dict(event_id=e["id"], decision="act", evidence_ids=[ev["id"]])
    )
    return c.request_approval(
        dict(
            verdict_id=v["id"],
            tool="send_email",
            evidence_ids=v["evidence_ids"],
            args=dict(to="min@example.invalid", subject="시안", body=body),
        )
    )


def approve(c, r):
    return c.decide(
        # Approved on the Mac: a phone approval also waits for the phone's confirmation, which test_phone_confirm covers.
        dict(request_id=r["id"], type="approve", device="mac", digest=r["digest"])
    )


def files(c):
    return (
        sorted(p.name for p in (c.home / "mock").glob("*"))
        if (c.home / "mock").exists()
        else []
    )


def frame(c, kind, body, received_at):
    f = dict(v=1, id=uid(), type=kind, body=body, ts=stamp(), received_at=received_at)
    c.q("INSERT INTO inbox VALUES(?,?)", f["id"], json.dumps(f))


def later(t, **delta):
    return stamp(datetime.fromisoformat(t.replace("Z", "+00:00")) + timedelta(**delta))


def test_cancel_then_approve_again_runs_once(c):
    r = request(c)
    approve(c, r)
    c.cancel(r["id"])
    again = request(c, subject="다시")
    assert again["args"] == r["args"]
    approve(c, again)
    tick(c, stamp(seconds=11))
    tick(c, stamp(seconds=12))
    assert len(files(c)) == 1


def test_two_approvals_of_the_same_work_run_once(c):
    # The same intent approved from two places, for example two rooms.
    a, b = request(c), request(c, subject="다른 방")
    approve(c, a)
    approve(c, b)
    done = tick(c, stamp(seconds=11))
    states = sorted(r["state"] for r in c.data("SELECT data FROM receipts"))
    assert [r["state"] for r in done] == ["done"] and states == ["blocked", "done"]
    assert len(files(c)) == 1
    assert not tick(c, stamp(days=1))


def close_window(c, rec):
    """Move the undo window into the past, as if the host read the inbox late."""
    end = stamp(seconds=-2)
    c.q(
        "UPDATE receipts SET data=json_set(data,'$.undo_until',?) WHERE id=?",
        end,
        rec["id"],
    )
    return end


def test_cancel_received_in_time_counts_when_handled_late(c):
    r = request(c)
    rec = approve(c, r)
    end = close_window(c, rec)
    # Stored by the host 9.7 s into the 10 s window, read 2 s after the window closed.
    frame(c, "cancel", dict(receipt_id=rec["id"]), later(end, milliseconds=-300))
    assert tick(c, stamp(seconds=12)) == []  # An unread cancel holds every run.
    drain(c)
    assert c.get("receipts", rec["id"])["state"] == "cancelled"
    assert tick(c, stamp(seconds=12)) == [] and files(c) == []


def test_late_cancel_is_refused(c):
    rec = approve(c, request(c))
    end = close_window(c, rec)
    frame(c, "cancel", dict(receipt_id=rec["id"]), later(end, milliseconds=1))
    drain(c)
    assert c.get("receipts", rec["id"])["state"] == "pending_undo"


def test_hundred_and_first_cancel_still_stops_the_run(c):
    rec = approve(c, request(c))
    for _ in range(100):
        frame(c, "ignored", dict(verdict_id="missing"), stamp())
    frame(c, "cancel", dict(receipt_id=rec["id"]), stamp())
    drain(c)  # Reads 100 frames per cycle.
    assert tick(c, stamp(seconds=12)) == []
    drain(c)
    assert tick(c, stamp(seconds=12)) == [] and files(c) == []
    assert c.get("receipts", rec["id"])["state"] == "cancelled"


def test_local_file_is_published_whole_and_verified(c):
    rec = approve(c, request(c))
    (done,) = tick(c, stamp(seconds=11), execute=local_files)
    assert done["state"] == "done"
    path = c.home / done["result"]["path"]
    assert path.read_bytes().decode().count("12월 17일 전달") == 1
    assert [p.name for p in path.parent.iterdir()] == [
        path.name
    ]  # No temporary file left.
    assert oct(path.stat().st_mode & 0o777) == "0o600"
    assert done["result"]["sha256"] == c.get("receipts", rec["id"])["plan"]["sha256"]


CRASH = """
import os, sys
from cottage.core import Core, stamp
from lounge import executor
c = Core(sys.argv[1], sys.argv[2])
step = sys.argv[3]
real_link = os.link
def link(a, b):
    if step == "before_publish":
        os._exit(9)
    real_link(a, b)
    if step == "after_publish":
        os._exit(9)
executor.os.link = link
executor.tick(c, stamp(seconds=11), execute=executor.local_files)
"""


@pytest.mark.parametrize("step", ["before_publish", "after_publish"])
def test_crash_around_publication(c, step):
    rec = approve(c, request(c))
    code = subprocess.run(
        [sys.executable, "-c", CRASH, str(c.path), c.backend, step]
    ).returncode
    assert code == 9
    assert c.get("receipts", rec["id"])["state"] == "executing"
    (r,) = c.recover(lambda key: lookup(c, key))
    outbox = sorted(p.name for p in (c.home / "outbox").iterdir())
    if step == "after_publish":
        assert r["state"] == "done" and len(outbox) == 1
    else:
        assert r["state"] == "failed" and outbox == []
    assert not tick(c, stamp(days=1), execute=local_files)
    assert len(list((c.home / "outbox").iterdir())) == len(outbox)


def test_changed_file_after_a_crash_is_unknown(c):
    rec = approve(c, request(c))
    code = subprocess.run(
        [sys.executable, "-c", CRASH, str(c.path), c.backend, "after_publish"]
    ).returncode
    assert code == 9
    (path,) = (c.home / "outbox").glob("[!.]*")
    os.chmod(path, 0o600)
    path.write_bytes(b"changed")
    (r,) = c.recover(lambda key: lookup(c, key))
    assert r["state"] == "unknown"
    assert path.read_bytes() == b"changed"  # Never hidden or overwritten.
    assert c.get("receipts", rec["id"])["state"] == "unknown"


def test_no_lookup_means_unknown(c):
    rec = approve(c, request(c))
    c.claim_executable(stamp(seconds=11))
    (r,) = c.recover()
    assert r["state"] == "unknown" and r["id"] == rec["id"]
