"""What a room shows on the Mac and the phone besides its lines: the promises it can follow, and each task's real
state with the next thing the user can do. Sent as a room_info bridge frame whenever it may have changed.

Nothing here decides for the user. A room that follows several promises does not guess which one a message is about.
"""

import json

from cottage.core import require, uid
from cottage.revisions import OWNER

from . import rooms
from .adapters import handoff


class CaseFeed:
    """One private, ordered subscription. No excerpts in the shared bridge history."""

    def __init__(self, room, principal, project_id, case_id):
        self.room = room
        self.principal = principal
        self.project_id = project_id
        self.case_id = case_id
        self.session = None

    def reconnect(self):
        """Send this first, even when no current assignment is available."""
        self.session = uid()
        self.seq = 0
        return {"event": {"session": self.session, "seq": 0, "kind": "reset"}}

    def sync(self, c, assignment_id, *, wire=None):
        """Frame the current projection for RoomSync.CaseFrame.

        Only a visible card carries the host's original JSON string. Decoding
        it here would lose duplicate keys or normalize integer tokens.
        """
        require(self.session is not None, "reset required")
        event = rooms.project_case(c, self.room, self.principal, assignment_id)
        if event["kind"] == "show":
            card = event["card"]
            if card["project_id"] != self.project_id or card["case_id"] != self.case_id:
                event = {"kind": "remove"}
            elif not isinstance(wire, str) or not wire.strip():
                event = {"kind": "held"}
        self.seq += 1
        frame = {"event": {"session": self.session, "seq": self.seq, **event}}
        if event["kind"] == "show":
            frame["wire"] = wire
        return frame


def title(c, object_key):
    row = rooms.one(
        c,
        "SELECT h.revision,json_extract(e.data,'$.subject') FROM object_heads h JOIN events e ON e.id=h.event_id"
        " WHERE h.owner=? AND h.object_key=?",
        OWNER,
        object_key,
    )
    return (row[1] or object_key, row[0]) if row else (object_key, None)


OTHERS = 30


def goals(c, room_id):
    """The promises this room follows first, then the most recent other open ones it could start following."""
    followed = [
        k
        for (k,) in c.q(
            "SELECT object_key FROM room_goals WHERE room_id=? ORDER BY created_at",
            room_id,
        )
    ]
    others = [
        k
        for (k,) in c.q(
            "SELECT object_key FROM object_heads WHERE owner=? AND status='open' ORDER BY updated_at DESC",
            OWNER,
        )
        if k not in followed
    ][:OTHERS]
    out = []
    for k in followed + others:
        name, revision = title(c, k)
        out.append(
            dict(key=k, title=name[:80], revision=revision, followed=k in followed)
        )
    return out


def revision_event(c, key, revision):
    row = rooms.one(
        c,
        "SELECT e.data FROM revisions r JOIN events e ON e.id=r.event_id WHERE r.owner=? AND r.object_key=? AND r.revision=?",
        OWNER,
        key,
        revision,
    )
    return json.loads(row[0]) if row else {}


def changes(c, key, old, new):
    """What differs between two revisions of a promise, in words the user can check."""
    a, b = revision_event(c, key, old), revision_event(c, key, new)
    pa, pb = a.get("payload") or {}, b.get("payload") or {}
    out = []
    for label, x, y in (
        ("Subject", a.get("subject"), b.get("subject")),
        ("Due", pa.get("due_at") or pa.get("end"), pb.get("due_at") or pb.get("end")),
        ("Start", pa.get("start"), pb.get("start")),
    ):
        if x != y and (x or y):
            out.append(f"{label} {x or 'none'} → {y or 'none'}")
    return f"Version {old} → {new}" + (": " + ", ".join(out) if out else "")


def state(c, assignment_id, room_id, goal_id, revision, status):
    """The task's state in words, and what the user can do next."""
    call = rooms.one(
        c, "SELECT adapter,status FROM calls WHERE assignment_id=?", assignment_id
    )
    if status == "withdrawn" or (call and call[1] == "cancelled"):
        return "Stopped", ""
    if revision != rooms.ledger_revision(c, room_id, goal_id):
        return "Previous version", "Request the latest version"
    if status == "answered":
        return "Reply received", ""
    if call is None:
        return "Awaiting handoff", "Copy Handoff"
    adapter, s = call
    if adapter == "handoff":
        return "Waiting for reply", "Paste Reply or Stop"
    if adapter == "guest":
        return (
            ("Shared via relay", "Wait for the app to reply")
            if s == "sent"
            else ("Check relay", "Share again")
        )
    return (
        ("Sent to app", "Wait for the app to reply")
        if s == "sent"
        else ("Check app connection", "")
    )


def info(c, room_id):
    (name,) = rooms.one(c, "SELECT name FROM rooms WHERE id=?", room_id)
    tasks = []
    for aid, app, goal_id, revision, status in c.q(
        "SELECT a.id,i.app,a.goal_id,a.revision,a.status FROM assignments a JOIN identities i ON i.id=a.recipient_id"
        " WHERE a.room_id=? ORDER BY a.created_at DESC LIMIT 12",
        room_id,
    ):
        words, next_step = state(c, aid, room_id, goal_id, revision, status)
        tasks.append(
            dict(
                id=aid,
                app=rooms.NAMES[app],
                goal=title(c, goal_id)[0],
                revision=revision,
                state=words,
                next=next_step,
            )
        )
    return dict(room_id=room_id, room=name, goals=goals(c, room_id), tasks=tasks)


def publish(c, room_id):
    """Sends the room's promises and tasks when they differ from what the devices were last sent."""
    body = info(c, room_id)
    last = rooms.one(
        c,
        "SELECT body_json FROM bridge_queue WHERE kind='room_info' AND json_extract(body_json,'$.room_id')=?"
        " ORDER BY seq DESC LIMIT 1",
        room_id,
    )
    if last is None or json.loads(last[0]) != body:
        c.enqueue_bridge("room_info", body)


def refresh(c):
    """After anything that may change a promise or a task: every room shows the ledger as it is now."""
    for (room_id,) in c.q("SELECT id FROM rooms WHERE owner=?", OWNER):
        publish(c, room_id)


def resend(c):
    """After forgetting: the devices drop every room they hold, then take each room again as the ledger has it now,
    each line once as it was last sent, forgotten text included as forgotten, and its promises and tasks. What was
    queued for rooms before goes, so forgetting again never piles up copies."""
    with c.tx():
        latest = {}
        for (body,) in c.q(
            "SELECT body_json FROM bridge_queue WHERE kind='room_line' ORDER BY seq"
        ):
            line = json.loads(body)
            latest[(line["room_id"], line["seq"])] = line
        c.q(
            "DELETE FROM bridge_queue WHERE kind IN ('room_line','room_info','rooms_reset')"
        )
        c.enqueue_bridge("rooms_reset", dict(id=uid()))
        kept = {r for (r,) in c.q("SELECT id FROM rooms WHERE owner=?", OWNER)}
        for (room_id, _), line in sorted(
            latest.items(), key=lambda x: (x[0][0], x[0][1])
        ):
            if room_id in kept:
                c.enqueue_bridge("room_line", line)
        for room_id in sorted(kept):
            c.enqueue_bridge("room_info", info(c, room_id))


def room_of(c, assignment_id):
    row = rooms.one(c, "SELECT room_id FROM assignments WHERE id=?", assignment_id)
    require(row is not None, "assignment")
    return row[0]


def write(c, b):
    """The user writes in a room from the Mac or the phone, about the promise they chose, to the apps they named."""
    room_id = b["room_id"]
    require(rooms.one(c, "SELECT 1 FROM rooms WHERE id=?", room_id) is not None, "room")
    text = b["text"]
    require(isinstance(text, str) and 0 < len(text) <= 2000, "text")
    mentions = b.get("mentions") or []
    require(isinstance(mentions, list), "mention")
    choices = [g["key"] for g in goals(c, room_id)]
    key = b.get("goal")
    if key is None:
        followed = [g["key"] for g in goals(c, room_id) if g["followed"]]
        key = followed[0] if len(followed) == 1 else None
    if key is None:
        # Several promises, or none yet: the user chooses. Nothing is sent on a guess.
        rooms.post(c, room_id, "user", b["client_message_id"], text)
        rooms.post(
            c,
            room_id,
            "lounge",
            f"choose:{b['client_message_id']}",
            "Select a commitment first. Nothing is sent until you choose one.",
        )
        return dict(assignments=[], waiting=[])
    require(key in choices, "goal")
    # The user chose a promise as it read then. If it changed before the message arrived, nothing goes out on the old
    # reading: the room says what changed and the user chooses again.
    revision = b.get("revision")
    require(isinstance(revision, int) and not isinstance(revision, bool), "revision")
    current = rooms.ledger_revision(c, room_id, key)
    if revision != current:
        # Both lines are about this promise, so forgetting it forgets them too.
        rooms.post(
            c,
            room_id,
            "user",
            b["client_message_id"],
            text,
            goal_id=key,
            revision=revision,
        )
        rooms.post(
            c,
            room_id,
            "lounge",
            f"changed:{b['client_message_id']}",
            f"The commitment changed. No task was created. {changes(c, key, revision, current)}."
            " Check the changes and select it again.",
            goal_id=key,
            revision=current,
        )
        return dict(assignments=[], waiting=[], changed=True)
    out = rooms.ask(
        c,
        room_id,
        b["client_message_id"],
        text,
        key,
        mentions=mentions,
        team=bool(b.get("team")),
    )
    for aid in out["assignments"]:
        (app,) = rooms.one(
            c,
            "SELECT i.app FROM assignments a JOIN identities i ON i.id=a.recipient_id WHERE a.id=?",
            aid,
        )
        rooms.post(
            c,
            room_id,
            "lounge",
            f"task:{aid}",
            f"Task created for {rooms.NAMES[app]}. Use Copy Handoff to deliver it manually because no app is connected.",
        )
    return out


def incoming(c, kind, b):
    """Room frames from the Mac. Every change is published back, so both devices show the same state."""
    if kind == "room_post":
        write(c, b)
        publish(c, b["room_id"])
        return
    aid = b["assignment_id"]
    room_id = room_of(c, aid)
    if kind == "room_handoff":
        got = handoff.export(c, aid)
        c.enqueue_bridge(
            "room_handoff", dict(room_id=room_id, assignment_id=aid, text=got["text"])
        )
    elif kind == "room_paste":
        handoff.paste(c, aid, b["text"])
    elif kind == "room_stop":
        handoff.stop(c, aid)
    else:
        raise ValueError("unknown frame")
    publish(c, room_id)
