"""A run approved on the phone goes ahead only after the same phone session confirms it, once the cancel wait is over.

The phone answers on its own when it still holds the approval it sent in this session; that answer is no new approval.
No answer within WINDOW seconds, or a Mac that reports the phone gone, holds the run. The user approves again, on the
latest material, when the phone is back. A run approved on the Mac, or by the CLI, never waits on the phone.
"""

from datetime import datetime

from cottage.core import canonical, require, sha, stamp, uid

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


class TeamPhone:
    """One prepared review on the paired Mac's serial event loop.

    current() supplies the live authorized prepare, device and session, or None.
    clock() is the parent's continuous ledger time in seconds, never phone time.
    submit sends only through the dedicated bridge. An initial approve records
    revocable intent in AC04. Only the second call can carry a start proof.
    """

    def __init__(self, current, submit, clock):
        self.current, self.submit, self.clock = current, submit, clock
        pair = current()
        require(pair is not None, "paired review required")
        prepared, self.device, self.session = pair
        require(
            prepared["schema"] == "team.v1"
            and prepared["action"] == "prepare"
            and prepared["role_id"] == "owner"
            and self.device
            and self.session,
            "paired review required",
        )
        self._prepared = prepared.copy()
        self._last = clock()
        self.status = "awaiting_decision"
        self.reason = None
        self.nonce = None
        self._decision = None
        self._undo_until = None

    @classmethod
    def paired(cls, program, digest, workspace, live, clock, utc):
        """Attach to an already prepared review. live() is supplied by the Mac,
        not by the phone. It returns (latest prepare, authenticated FD 3 header)
        or None once the grant, sharing or connection is lost.
        """
        from .team_bridge import TeamBridge

        def current():
            pair = live()
            if pair and pair[1].get("paired") is True:
                prepared, header = pair
                return prepared, header["device_id"], header["session_id"]

        def submit(message, proof):
            def parent():
                # Re-read after pinning the CLI, just before handing off authority.
                prepared, header = live()
                require(
                    canonical(prepared) == canonical(phone._prepared)
                    and header["session_id"] == phone.session
                    and header["device_id"] == phone.device,
                    "connection changed",
                )
                now = clock()
                require(now >= phone._last, "clock changed")
                phone._last = now
                frame = dict(
                    sequence=1,
                    session_id=phone.session,
                    expected=message,
                    now=int(now),
                    utc=utc(),
                )
                if proof:
                    require(now < phone._ready + WINDOW, "late")
                    frame["confirmation"] = proof
                return header, frame

            return TeamBridge(program, digest, workspace, parent).request(message)

        phone = cls(current, submit, clock)
        return phone

    @property
    def review(self):
        return {
            "request_id": self._prepared["request_id"],
            "revision": self._prepared["revision"],
            "digest": sha(canonical(self._prepared)),
        }

    def invalidate(self, reason):
        self._undo_until = None
        if self.status in ("awaiting_decision", "pending_undo"):
            self.status, self.reason = "held", reason
            self.nonce = self._decision = None

    def _check(self):
        now = self.clock()
        live = self.current()
        if (
            not live
            or live[1:] != (self.device, self.session)
            or canonical(live[0]) != canonical(self._prepared)
            or now < self._last
        ):
            self.invalidate("review_changed")
            return False
        self._last = now
        return True

    def _send(self, message, proof=None):
        # Consume the pending state before I/O. A lost reply is never a retry.
        self.status = "unknown" if proof else "held"
        self.nonce = self._decision = None
        self._undo_until = None
        result = self.submit(message, proof)
        if result is None:
            result = {"status": self.status, "reason": "connection"}
        self.status = result["status"]
        self.reason = result.get("reason")
        return result

    def recover_revocation(self, request, result):
        """Check a bound status reply on the original session. Never recreate start proof."""
        if (
            self._undo_until is None
            or self.status not in ("held", "pending_undo")
            or not self._check()
            or self._last >= self._undo_until
            or not isinstance(request, dict)
            or not request.get("request_id")
            or canonical(request)
            != canonical(
                dict(self._prepared, action="status", request_id=request["request_id"])
            )
            or not isinstance(result, dict)
            or result.get("status") != "pending_undo"
            or type(result.get("replay")) is not bool
            or result.get("start") is not None
            or result.get("effect") is not None
        ):
            return False
        self.status, self.reason = "pending_undo", None
        return True

    def choose(self, review, choice):
        if self.status not in ("awaiting_decision", "pending_undo"):
            return
        if not self._check() or canonical(review) != canonical(self.review):
            return self.invalidate("review_changed")
        if self.status == "pending_undo":
            if choice != "revoke":
                return
            if self._decision is None and (
                self._undo_until is None or self._last >= self._undo_until
            ):
                return self.invalidate("late")
        elif choice not in ("approve", "reject"):
            return self.invalidate("invalid_choice")
        message = dict(
            self._prepared,
            action="decide",
            device_id=self.device,
            request_id=uid(),
            decision=choice,
        )
        result = self._send(message)
        if choice == "approve" and self.status == "pending_undo":
            self._decision = message
            self._ready = self._undo_until = self._last + 10
        elif (
            choice == "approve"
            and self.status == "held"
            and self.reason == "connection"
        ):
            self._undo_until = self._last + 10
        return result

    def gate(self):
        if self.status != "pending_undo" or not self._decision or not self._check():
            return None
        if self._last < self._ready:
            return None
        if self._last >= self._ready + WINDOW:
            return self.invalidate("late")
        if self.nonce is None:
            self.nonce = uid()
        return self.nonce

    def reply(self, nonce):
        if not self.nonce or not self.gate():
            return
        if self.nonce != nonce:
            return self.invalidate("different_challenge")
        return self._send(
            self._decision,
            {
                "decision_id": self._decision["request_id"],
                "session_id": self.session,
                "confirmed_at": int(self._last),
                "valid": True,
            },
        )
