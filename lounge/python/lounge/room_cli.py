"""lounge room: a room the user runs by hand, with apps the user carries tasks to.

No app account is linked here. Each app joins as the user's own relay ("relay" account), so every answer shows as
passed on by the user. A real link to ChatGPT, Claude or Muse would join with its own account instead.
"""

from pathlib import Path

from cottage.core import require
from cottage.revisions import OWNER

from . import rooms
from .adapters import guest, handoff
from .role_router import APPS

# What each app may see when the user starts a room. Shown before anything is shared.
DEFAULT_GRANTS = dict(
    chatgpt=(["draft_context"], "draft"),
    claude=(["review_excerpt"], "review"),
    muse=(["due_at", "status"], "follow_up"),
)


def parser(sub):
    p = sub.add_parser("room", help="run a room with ChatGPT, Claude and Muse by hand")
    p.add_argument(
        "op",
        choices=[
            "new",
            "list",
            "ask",
            "handoff",
            "paste",
            "stop",
            "share",
            "collect",
            "unshare",
            "show",
            "renew",
        ],
    )
    p.add_argument("args", nargs="*")
    p.add_argument("--apps", default="chatgpt,claude,muse")
    p.add_argument("--to", action="append", default=[])
    p.add_argument("--team", action="store_true")
    p.add_argument("--key", help="the promise this message is about")
    p.add_argument("--relay", help="room-guest URL, for share, collect and unshare")
    p.add_argument("--relay-token", help="file holding the room-guest host token")


def execute(c, a):
    out = run(c, a)
    if a.op not in ("list", "show"):
        # The Mac and the phone show each room's promises and tasks; a change made here shows there too.
        from .room_feed import publish

        for (room,) in c.q("SELECT id FROM rooms WHERE owner=?", OWNER):
            publish(c, room)
    return out


def run(c, a):
    if a.op == "new":
        (name,) = a.args
        apps = [x for x in a.apps.split(",") if x]
        require(set(apps) <= set(APPS), "apps")
        ids = {x: rooms.identity(c, x, "relay") for x in apps}
        room = rooms.room(c, name, ids.values())
        shared = {}
        for x, who in ids.items():
            fields, purpose = DEFAULT_GRANTS[x]
            rooms.grant(c, room, who, fields, purpose)
            shared[x] = dict(fields=fields, purpose=purpose, hours=24)
        return dict(room=room, shares=shared)
    if a.op == "renew":
        (room,) = a.args
        return dict(room=room, renewed=rooms.renew(c, room))
    if a.op == "list":
        return [
            dict(room=r, name=n)
            for r, n in c.q(
                "SELECT id,name FROM rooms WHERE owner=? ORDER BY created_at", OWNER
            )
        ]
    if a.op == "ask":
        room, message_id, text = a.args
        require(a.key, "--key")
        return rooms.ask(c, room, message_id, text, a.key, mentions=a.to, team=a.team)
    if a.op == "handoff":
        (assignment,) = a.args
        return handoff.export(c, assignment)
    if a.op == "stop":
        (assignment,) = a.args
        return dict(call=handoff.stop(c, assignment))
    if a.op in ("share", "collect", "unshare"):
        require(a.relay and a.relay_token, "--relay")
        relay = guest.Relay(a.relay, Path(a.relay_token).read_text().strip())
        if a.op == "share":
            (assignment,) = a.args
            return guest.share(c, assignment, relay)
        if a.op == "collect":
            # Close what the ledger no longer allows before taking anything in.
            return dict(closed=guest.sync(c, relay), results=guest.collect(c, relay))
        return guest.disconnect(c, relay)
    if a.op == "paste":
        assignment, text = a.args
        return dict(result=handoff.paste(c, assignment, text))
    (room,) = a.args
    lines = rooms.messages(c, room)
    answers = c.q(
        "SELECT i.app,r.answer,r.via,r.status,a.goal_id,r.revision,r.result_id FROM results r"
        " JOIN assignments a ON a.id=r.assignment_id JOIN identities i ON i.id=r.author_id"
        " WHERE a.room_id=? ORDER BY r.at",
        room,
    )
    return dict(
        messages=lines,
        answers=[
            dict(
                who=rooms.NAMES[app]
                + (" · Manual handoff" if via == "user_relay" else "")
                + (" · Relay" if result_id.startswith("guest:") else ""),
                answer=text,
                # An answer counts only while the promise is still at the revision it answered.
                counts=status == "current"
                and rev == rooms.ledger_revision(c, room, goal),
                goal=goal,
                revision=rev,
            )
            for app, text, via, status, goal, rev, result_id in answers
        ],
    )
