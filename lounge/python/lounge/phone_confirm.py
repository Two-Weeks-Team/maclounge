"""A run approved on the phone goes ahead only after the same phone session confirms it, once the cancel wait is over.

The phone answers on its own when it still holds the approval it sent in this session; that answer is no new approval.
No answer within WINDOW seconds, or a Mac that reports the phone gone, holds the run. The user approves again, on the
latest material, when the phone is back. A run approved on the Mac, or by the CLI, never waits on the phone.
"""

from datetime import datetime

from cottage.core import canonical, require, stamp, uid

WINDOW = 5

PHONE_RUNS = (
    "SELECT r.data FROM receipts r JOIN approval_decisions d ON d.id=r.request_id"
    " WHERE json_extract(r.data,'$.state')='pending_undo' AND json_extract(r.data,'$.undo_until')<=?"
    " AND json_extract(d.data,'$.device')='iphone' AND json_extract(r.data,'$.phone.confirmed_at') IS NULL"
)


def later(now, seconds):
    return stamp(datetime.fromisoformat(now.replace("Z", "+00:00")), seconds=seconds)


def gate(c, now):
    """Asks the phone for each run whose cancel wait ended, and holds each one whose answer did not come in time."""
    # An answer may already wait in the inbox, received in time. Hold nothing until it is read.
    unread = bool(c.q("SELECT 1 FROM inbox WHERE data!='' LIMIT 1"))
    for r in c.data(PHONE_RUNS, now):
        phone = r.get("phone")
        if phone is None:
            ask(c, r, now)
        elif phone["deadline"] <= now and not unread:
            hold(c, r, "no_reply")
    # A run held just before the host stopped still gets its new request.
    for r in c.data(ORPHANS):
        again(c, r["id"])


def ask(c, r, now):
    with c.tx():
        phone = dict(nonce=uid(), asked_at=now, deadline=later(now, WINDOW))
        (event,) = c.q(
            "UPDATE receipts SET data=json_set(data,'$.phone',json(?)) WHERE id=? RETURNING event",
            canonical(phone),
            r["id"],
        )[0]
        c.enqueue_bridge(
            "phone_confirm",
            dict(
                request_id=r["request_id"],
                receipt_id=r["id"],
                nonce=phone["nonce"],
                deadline=phone["deadline"],
            ),
            event,
        )


def hold(c, r, why):
    """The run stops before any effect. A new request on the same material goes to both devices."""
    with c.tx():
        c.transition(
            r["id"],
            "pending_undo",
            "blocked",
            dict(reason="phone_unconfirmed", detail=why),
        )
    return again(c, r["id"])


def again(c, receipt_id):
    """Asks once more for a held run, on the latest material, and notes the new request on the held receipt so a goal
    waiting on the run follows it. Approving the same work twice still runs it once."""
    from cottage import revisions

    (r,) = c.data("SELECT data FROM receipts WHERE id=?", receipt_id)
    req = c.get("approval_requests", r["request_id"])
    v = c.get("verdicts", req["verdict_id"])
    if not revisions.current(c, v["event_id"]):
        # A correction already replaced this material: its own request is the one to approve.
        note(c, receipt_id, "stale", True)
        return None
    asked = dict(
        verdict_id=req["verdict_id"],
        tool=req["tool"],
        args=req["args"],
        evidence_ids=req["evidence_ids"],
    )
    # A host stopped after making the request but before noting it here made it already: link that one.
    new = successor(c, r["request_id"]) or c.request_approval(asked)
    note(c, receipt_id, "replacement", new["id"])
    return new


def successor(c, request_id):
    """The request made again for the same material after this one, decided or not, if there is one."""
    rows = c.data(
        "SELECT b.data FROM approval_requests a JOIN approval_requests b"
        " ON json_extract(b.data,'$.digest')=json_extract(a.data,'$.digest') AND b.rowid>a.rowid"
        " WHERE a.id=? ORDER BY b.rowid LIMIT 1",
        request_id,
    )
    return rows[0] if rows else None


def note(c, receipt_id, key, value):
    c.q(
        f"UPDATE receipts SET data=json_set(data,'$.result.{key}',json(?)) WHERE id=?",
        canonical(value),
        receipt_id,
    )


ORPHANS = (
    "SELECT data FROM receipts WHERE json_extract(data,'$.state')='blocked'"
    " AND json_extract(data,'$.result.reason')='phone_unconfirmed'"
    " AND json_extract(data,'$.result.replacement') IS NULL AND json_extract(data,'$.result.stale') IS NULL"
)


def reply(c, b, now=None):
    """What the Mac reports from the phone: ok with the nonce the host issued, or that the phone is gone."""
    now = now or stamp()
    rows = c.data("SELECT data FROM receipts WHERE id=?", b["receipt_id"])
    require(rows, "receipt")
    r = rows[0]
    phone = r.get("phone")
    require(r["state"] == "pending_undo" and phone is not None, "settled")
    require(b.get("nonce") == phone["nonce"], "nonce")
    if b.get("ok") is not True:
        return hold(c, r, str(b.get("reason") or "disconnected")[:40])
    if now > phone["deadline"]:
        return hold(c, r, "late")
    c.q(
        "UPDATE receipts SET data=json_set(data,'$.phone.confirmed_at',?) WHERE id=?",
        now,
        r["id"],
    )
    return dict(confirmed=r["id"])
