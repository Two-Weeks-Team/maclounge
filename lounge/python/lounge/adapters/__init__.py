"""Calls from a room to the apps in it.

Two kinds of path exist. A **handoff** is real today: the user carries a task to the app themselves and pastes the
answer back, and the room shows it as the user's to pass on. A **local** call goes to an app on this Mac through a
transport that says what it can do. No transport for ChatGPT, Claude or Muse is verified yet, so every probe without one
reads unsupported and the room offers the handoff or waits. Tests drive a local call with a synthetic transport only.

The ledger reserves every call before anything leaves: one call per task, at most six per goal in a room and two at a
time. No path may cost money. A reply that is lost is looked up, never sent again.
"""

from cottage.core import require, stamp, uid

from lounge import rooms

CAPS = ("read", "wake", "reply", "cancel", "query_result")
PER_GOAL = 6
AT_ONCE = 2
OPEN = ("reserved", "sent", "waiting")


class RateLimited(Exception):
    def __init__(self, retry_after):
        super().__init__("rate limited")
        self.retry_after = retry_after


class Unavailable(Exception):
    """The account cannot take work now: signed out, subscription ended, or the app is closed."""


def probe(transport):
    """What one app can do here, each verified, unsupported or unknown. No transport means nothing is supported."""
    if transport is None:
        return {k: "unsupported" for k in CAPS}
    told = transport.capabilities()
    return {k: told.get(k, "unknown") for k in CAPS}


def call_of(c, call_id):
    row = rooms.one(
        c,
        "SELECT id,assignment_id,room_id,goal_id,adapter,status,remote_ref,reason,retry_after FROM calls WHERE id=?",
        call_id,
    )
    require(row is not None, "call")
    keys = (
        "id",
        "assignment_id",
        "room_id",
        "goal_id",
        "adapter",
        "status",
        "remote_ref",
        "reason",
        "retry_after",
    )
    return dict(zip(keys, row))


def set_call(c, call_id, **fields):
    for k, v in fields.items():
        c.q(f"UPDATE calls SET {k}=?,updated_at=? WHERE id=?", v, stamp(), call_id)


def reserve(c, assignment_id, adapter):
    """One call per task, inside the budget, decided in one transaction before anything is sent."""
    with c.tx():
        row = rooms.one(c, "SELECT id FROM calls WHERE assignment_id=?", assignment_id)
        if row:
            return row[0], False
        a = rooms.one(
            c,
            "SELECT room_id,goal_id,recipient_id FROM assignments WHERE id=?",
            assignment_id,
        )
        require(a is not None, "assignment")
        room_id, goal_id, who = a
        # Corrected, withdrawn, expired or no longer granted: nothing leaves, however late the app comes back.
        require(rooms.project_for(c, who, assignment_id) is not None, "grant")
        (total,) = rooms.one(
            c,
            "SELECT count(*) FROM calls WHERE room_id=? AND goal_id=?",
            room_id,
            goal_id,
        )
        require(total < PER_GOAL, "budget")
        (busy,) = rooms.one(
            c,
            "SELECT count(*) FROM calls WHERE room_id=? AND goal_id=? AND status IN ('reserved','sent','waiting')",
            room_id,
            goal_id,
        )
        require(busy < AT_ONCE, "busy")
        id = uid()
        c.q(
            "INSERT INTO calls(id,assignment_id,room_id,goal_id,adapter,status,created_at,updated_at)"
            " VALUES(?,?,?,?,?,?,?,?)",
            id,
            assignment_id,
            room_id,
            goal_id,
            adapter,
            "reserved",
            stamp(),
            stamp(),
        )
        return id, True
