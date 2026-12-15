"""A call to an app on this Mac through a transport that states what it supports.

transport.capabilities() -> {cap: "verified"|"unsupported"|"unknown"}
transport.cost() -> 0 for every allowed transport; anything else is refused
transport.send(app, task) -> remote_ref, or raises RateLimited / Unavailable
transport.lookup(remote_ref) -> None while working, or {"result_id", "revision", "answer", "room_id"}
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
        return call_of(c, call_id)
    a = rooms.one(
        c,
        "SELECT recipient_id,room_id,revision,purpose FROM assignments WHERE id=?",
        assignment_id,
    )
    who, room_id, revision, purpose = a
    (app,) = rooms.one(c, "SELECT app FROM identities WHERE id=?", who)
    shown = rooms.project_for(c, who, assignment_id)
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
        set_call(c, call_id, status="sent", remote_ref=ref)
    return call_of(c, call_id)


def status(c, call_id, transport, now=None):
    """Looks the call up. It never sends again: a call left waiting or unknown is only asked about."""
    call = call_of(c, call_id)
    if (
        call["status"] not in ("sent", "waiting", "unknown")
        or call["remote_ref"] is None
    ):
        return call
    if call["retry_after"] and (now or stamp()) < call["retry_after"]:
        return call
    try:
        got = transport.lookup(call["remote_ref"])
    except RateLimited as e:
        set_call(c, call_id, status="waiting", retry_after=e.retry_after)
        return call_of(c, call_id)
    if got is None:
        return call
    (who,) = rooms.one(
        c, "SELECT recipient_id FROM assignments WHERE id=?", call["assignment_id"]
    )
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
    rooms.withdraw(c, call["assignment_id"])
    if call["status"] in ("answered", "failed", "cancelled"):
        return call
    confirmed = (
        bool(call["remote_ref"])
        and probe(transport)["cancel"] == "verified"
        and transport.cancel(call["remote_ref"])
    )
    set_call(
        c,
        call_id,
        status="cancelled" if confirmed else call["status"],
        reason=None if confirmed else "withdrawn_here",
    )
    return call_of(c, call_id)
