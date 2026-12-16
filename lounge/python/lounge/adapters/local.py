"""A call to an app on this Mac through a transport that states what it supports.

transport.capabilities() -> {cap: "verified"|"unsupported"|"unknown"}
transport.cost() -> 0 for every allowed transport; anything else is refused
transport.send(app, task) -> remote_ref, or raises RateLimited / Unavailable
transport.lookup(remote_ref) -> None while working, or
    {"assignment_id", "app", "account", "room_id", "result_id", "revision", "answer"}
transport.cancel(remote_ref) -> True only when the app confirmed it stopped
"""

from cottage.core import require, stamp

from lounge import rooms

from . import RateLimited, Unavailable, call_of, probe, reserve, set_call


def dispatch(c, assignment_id, transport):
    """Sends one task once. A call already made for it is returned as it is, whatever happened to it."""
    require(
        transport is not None and probe(transport)["reply"] == "verified", "unsupported"
    )
    require(transport.cost() == 0, "cost")
    call_id, new = reserve(c, assignment_id, "local")
    if not new:
        call = call_of(c, call_id)
        # A task the user is carrying by hand is never sent to the app as well.
        require(call["adapter"] == "local", "handoff")
        return call
    return send(c, call_id, assignment_id, transport)


def refused_for_now(call, now=None):
    """A send the app turned away for now: it never took the task, so it may go again once the wait is over."""
    return (
        call["status"] == "waiting"
        and call["remote_ref"] is None
        and (call["retry_after"] is None or (now or stamp()) >= call["retry_after"])
    )


def retry(c, call_id, transport, now=None):
    """Sends a turned-away task again, once, and only while it may still go: the grant, the revision, the task and its
    time all as they were checked when it was first sent, and still for nothing."""
    if probe(transport)["reply"] != "verified" or transport.cost() != 0:
        set_call(c, call_id, status="failed", reason="unsupported", retry_after=None)
        return call_of(c, call_id)
    with c.tx():
        call = call_of(c, call_id)
        if not refused_for_now(call, now):
            return call  # Another caller took it, or it moved on.
        (who,) = rooms.one(
            c, "SELECT recipient_id FROM assignments WHERE id=?", call["assignment_id"]
        )
        if rooms.project_for(c, who, call["assignment_id"], now) is None:
            # Withdrawn, corrected, expired or no longer granted: the app is not asked again, and the call ends here.
            set_call(
                c,
                call_id,
                status="cancelled",
                reason="no_longer_valid",
                retry_after=None,
            )
            return call_of(c, call_id)
        # Taken before it leaves: until the app answers it reads unknown, so nothing else sends it, and a stop in the
        # middle leaves it as something that may have arrived, never as something to send again.
        set_call(c, call_id, status="unknown", reason="sending", retry_after=None)
    return send(c, call_id, call["assignment_id"], transport, now)


def send(c, call_id, assignment_id, transport, now=None):
    a = rooms.one(
        c,
        "SELECT recipient_id,room_id,revision,purpose FROM assignments WHERE id=?",
        assignment_id,
    )
    who, room_id, revision, purpose = a
    (app,) = rooms.one(c, "SELECT app FROM identities WHERE id=?", who)
    shown = rooms.project_for(c, who, assignment_id, now)
    if shown is None:
        set_call(
            c, call_id, status="cancelled", reason="no_longer_valid", retry_after=None
        )
        return call_of(c, call_id)
    task = dict(
        assignment_id=assignment_id,
        room_id=room_id,
        revision=revision,
        purpose=purpose,
        fields=shown,
    )
    try:
        ref = transport.send(app, task)
    except RateLimited as e:
        set_call(
            c,
            call_id,
            status="waiting",
            reason="rate_limited",
            retry_after=e.retry_after,
        )
    except Unavailable as e:
        set_call(c, call_id, status="failed", reason=str(e) or "unavailable")
    except Exception as e:  # noqa: BLE001 - a lost reply: it may or may not have arrived
        set_call(c, call_id, status="unknown", reason=type(e).__name__)
    else:
        set_call(
            c, call_id, status="sent", remote_ref=ref, reason=None, retry_after=None
        )
    return call_of(c, call_id)


def status(c, call_id, transport, now=None):
    """Looks the call up. It never sends again what may have arrived: a call left unknown, or sent and waiting, is
    only asked about. A send the app turned away before taking it goes again once its wait is over."""
    call = call_of(c, call_id)
    if refused_for_now(call, now):
        return retry(c, call_id, transport, now)
    if (
        call["status"] not in ("sent", "waiting", "unknown")
        or call["remote_ref"] is None
    ):
        return call
    if call["retry_after"] and (now or stamp()) < call["retry_after"]:
        return call
    # Ask again only while the app still says it can answer a lookup, for nothing.
    if probe(transport)["query_result"] != "verified" or transport.cost() != 0:
        set_call(c, call_id, reason="lookup_unsupported")
        return call_of(c, call_id)
    try:
        got = transport.lookup(call["remote_ref"])
    except RateLimited as e:
        set_call(c, call_id, status="waiting", retry_after=e.retry_after)
        return call_of(c, call_id)
    if got is None:
        return call
    who, app, account = rooms.one(
        c,
        "SELECT a.recipient_id,i.app,i.account FROM assignments a JOIN identities i ON i.id=a.recipient_id"
        " WHERE a.id=?",
        call["assignment_id"],
    )
    # The reply must name this very task and room, from the app and account it was sent to. Anything else, a missing
    # room included, is not stored.
    if (
        got.get("assignment_id"),
        got.get("app"),
        got.get("account"),
        got.get("room_id"),
    ) != (call["assignment_id"], app, account, call["room_id"]):
        set_call(c, call_id, status="failed", reason="refused:mismatch")
        return call_of(c, call_id)
    try:
        verdict = rooms.post_result(
            c,
            call["assignment_id"],
            got["result_id"],
            who,
            got["revision"],
            got["answer"],
            room_id=got.get("room_id"),
            now=now,
        )
    except ValueError as e:
        set_call(c, call_id, status="failed", reason=f"refused:{e}")
        return call_of(c, call_id)
    set_call(c, call_id, status="answered", reason=verdict)
    return call_of(c, call_id)


def cancel(c, call_id, transport):
    """Stops the task here at once. The call reads cancelled only when the app itself confirmed it."""
    call = call_of(c, call_id)
    require(call["adapter"] == "local", "handoff")
    rooms.withdraw(c, call["assignment_id"])
    if call["status"] in ("answered", "failed", "cancelled"):
        return call
    confirmed = (
        bool(call["remote_ref"])
        and probe(transport)["cancel"] == "verified"
        and transport.cost() == 0
        and transport.cancel(call["remote_ref"])
    )
    set_call(
        c,
        call_id,
        status="cancelled" if confirmed else call["status"],
        reason=None if confirmed else "withdrawn_here",
    )
    return call_of(c, call_id)
