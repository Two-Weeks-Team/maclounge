"""Rooms where the user, ChatGPT, Claude and Muse work on the same goals.

The user owns every room. An app joins as an account identity and sees only what a live grant in that room allows:
Muse the due date and status, Claude the excerpt to review, ChatGPT the draft context. A grant ends when it is
revoked, when it expires, or when the app's account changes. Assignments carry only the granted fields, and a result
counts only from the app it was sent to, for the room and revision it was asked for.
"""

import hashlib
import json

from cottage.core import canonical, require, stamp, uid
from cottage.revisions import OWNER

# The fields each role may ever see. A grant can narrow this, never widen it.
ROLE_FIELDS = {
    "care": {"due_at", "status"},
    "leader": {"review_excerpt"},
    "primary": {"draft_context"},
}
ROLE_OF = {"chatgpt": "primary", "claude": "leader", "muse": "care"}
NAMES = {"chatgpt": "ChatGPT", "claude": "Claude", "muse": "Muse"}


def one(c, sql, *args):
    rows = c.q(sql, *args)
    return tuple(rows[0]) if rows else None


def identity(c, app, account, owner=OWNER):
    """The account an app joins with. A different account is a new principal: every earlier grant ends."""
    require(app in ROLE_OF, "app")
    row = one(
        c, "SELECT id,account,epoch FROM identities WHERE owner=? AND app=?", owner, app
    )
    if row is None:
        id = uid()
        c.q(
            "INSERT INTO identities(id,owner,app,account,role,epoch,created_at) VALUES(?,?,?,?,?,1,?)",
            id,
            owner,
            app,
            account,
            ROLE_OF[app],
            stamp(),
        )
        return id
    id, current, epoch = row
    if current != account:
        c.q(
            "UPDATE identities SET account=?,epoch=? WHERE id=?", account, epoch + 1, id
        )
        c.q(
            "UPDATE grants SET revoked_at=? WHERE identity_id=? AND revoked_at IS NULL",
            stamp(),
            id,
        )
    return id


def room(c, name, members, owner=OWNER):
    id = uid()
    c.q(
        "INSERT INTO rooms(id,owner,name,created_at) VALUES(?,?,?,?)",
        id,
        owner,
        name,
        stamp(),
    )
    for m in members:
        c.q("INSERT INTO members VALUES(?,?)", id, m)
    return id


def grant(c, room_id, identity_id, fields, purpose, hours=24):
    require(
        one(
            c,
            "SELECT 1 FROM members WHERE room_id=? AND identity_id=?",
            room_id,
            identity_id,
        ),
        "member",
    )
    (role, epoch) = one(c, "SELECT role,epoch FROM identities WHERE id=?", identity_id)
    fields = sorted(set(fields))
    require(set(fields) <= ROLE_FIELDS[role], "fields")
    id = uid()
    c.q(
        "INSERT INTO grants(id,room_id,identity_id,fields,purpose,until,epoch,created_at) VALUES(?,?,?,?,?,?,?,?)",
        id,
        room_id,
        identity_id,
        json.dumps(fields),
        purpose,
        stamp(hours=hours),
        epoch,
        stamp(),
    )
    return id


def revoke(c, grant_id):
    c.q(
        "UPDATE grants SET revoked_at=? WHERE id=? AND revoked_at IS NULL",
        stamp(),
        grant_id,
    )


def live_grant(c, grant_id, now=None):
    """The grant if it still holds now: not revoked, not expired, and for the account the app uses now."""
    row = one(
        c,
        "SELECT g.room_id,g.identity_id,g.fields,g.until,g.epoch,g.revoked_at,i.epoch FROM grants g"
        " JOIN identities i ON i.id=g.identity_id WHERE g.id=?",
        grant_id,
    )
    if row is None:
        return None
    room_id, who, fields, until, epoch, revoked, current = row
    if revoked or until <= (now or stamp()) or epoch != current:
        return None
    return dict(
        room_id=room_id, identity_id=who, fields=set(json.loads(fields)), epoch=epoch
    )


def visible_fields(c, identity_id, room_id):
    """Every field some live grant lets this identity see in this room."""
    out = set()
    for (gid,) in c.q(
        "SELECT id FROM grants WHERE room_id=? AND identity_id=?", room_id, identity_id
    ):
        if g := live_grant(c, gid):
            out |= g["fields"]
    return out


def post(
    c,
    room_id,
    author_id,
    client_message_id,
    body,
    reply_to=None,
    goal_id=None,
    revision=None,
):
    """Adds a message once. The same client ID with the same body returns the first sequence number."""
    row = one(
        c,
        "SELECT seq,body FROM messages WHERE room_id=? AND author_id=? AND client_message_id=?",
        room_id,
        author_id,
        client_message_id,
    )
    if row:
        require(row[1] == body, "conflict")
        return row[0]
    with c.tx():
        (seq,) = one(c, "SELECT next_seq FROM rooms WHERE id=?", room_id)
        c.q("UPDATE rooms SET next_seq=? WHERE id=?", seq + 1, room_id)
        c.q(
            "INSERT INTO messages VALUES(?,?,?,?,?,?,?,?,?)",
            room_id,
            seq,
            author_id,
            client_message_id,
            reply_to,
            goal_id,
            revision,
            body,
            stamp(),
        )
    return seq


def messages(c, room_id, after=0):
    return [
        dict(seq=s, author_id=a, body=b, goal_id=g, revision=r)
        for s, a, b, g, r in c.q(
            "SELECT seq,author_id,body,goal_id,revision FROM messages WHERE room_id=? AND seq>? ORDER BY seq",
            room_id,
            after,
        )
    ]


def assign(c, room_id, identity_id, goal_id, revision, purpose, fields, hours=24):
    """A task for one app with only the fields a live grant allows. Nothing outside the grant is stored with it."""
    granted = [
        (gid, live_grant(c, gid))
        for (gid,) in c.q(
            "SELECT id FROM grants WHERE room_id=? AND identity_id=? ORDER BY created_at DESC",
            room_id,
            identity_id,
        )
    ]
    gid, g = next(((gid, g) for gid, g in granted if g), (None, None))
    require(g is not None, "no grant")
    shown = {k: v for k, v in fields.items() if k in g["fields"]}
    id = uid()
    c.q(
        "INSERT INTO assignments VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
        id,
        room_id,
        goal_id,
        revision,
        identity_id,
        gid,
        g["epoch"],
        purpose,
        canonical(shown),
        hashlib.sha256(canonical(shown).encode()).hexdigest(),
        "open",
        stamp(hours=hours),
        stamp(),
    )
    return id


def project_for(c, identity_id, assignment_id):
    """What this identity may read of an assignment now. A revoked or changed grant shows nothing."""
    row = one(
        c,
        "SELECT recipient_id,grant_id,fields,status FROM assignments WHERE id=?",
        assignment_id,
    )
    if row is None or row[0] != identity_id or row[3] == "withdrawn":
        return None
    g = live_grant(c, row[1])
    if g is None:
        return None
    return {k: v for k, v in json.loads(row[2]).items() if k in g["fields"]}


def withdraw(c, assignment_id):
    c.q("UPDATE assignments SET status='withdrawn' WHERE id=?", assignment_id)


def post_result(
    c, assignment_id, result_id, author_id, revision, answer, current_revision
):
    """Accepts an answer only from the app it was asked of, under the grant it was asked under.

    A wrong author is refused before anything is read. A withdrawn task or an ended grant stores nothing. An answer for
    an older revision is kept apart as stale and never counts for the current one. The same result ID with other
    content is a conflict.
    """
    row = one(
        c,
        "SELECT recipient_id,grant_id,grant_epoch,status,revision FROM assignments WHERE id=?",
        assignment_id,
    )
    require(row is not None and row[0] == author_id, "author")
    recipient, gid, epoch, state, asked = row
    require(state != "withdrawn", "withdrawn")
    g = live_grant(c, gid)
    require(g is not None and g["epoch"] == epoch, "grant")
    old = one(
        c,
        "SELECT answer FROM results WHERE assignment_id=? AND result_id=?",
        assignment_id,
        result_id,
    )
    if old:
        require(old[0] == answer, "conflict")
        return "duplicate"
    status = "current" if revision == current_revision == asked else "stale"
    c.q(
        "INSERT INTO results VALUES(?,?,?,?,?,?,?)",
        assignment_id,
        result_id,
        author_id,
        revision,
        answer,
        status,
        stamp(),
    )
    if status == "current":
        c.q("UPDATE assignments SET status='answered' WHERE id=?", assignment_id)
    return status


def results(c, room_id, goal_id, revision):
    """Current answers for one goal revision in one room. Another room's answers never appear here."""
    return [
        dict(assignment_id=a, author_id=w, answer=x)
        for a, w, x in c.q(
            "SELECT r.assignment_id,r.author_id,r.answer FROM results r JOIN assignments a ON a.id=r.assignment_id"
            " WHERE a.room_id=? AND a.goal_id=? AND r.revision=? AND r.status='current' ORDER BY r.at",
            room_id,
            goal_id,
            revision,
        )
    ]


def facts(c, object_key):
    """What a room may hand to an app about one commitment, before any grant narrows it."""
    from cottage.revisions import head

    h = head(c, object_key)
    if h is None:
        return {}
    e = c.get("events", h["event_id"])
    payload = e.get("payload", {})
    (state,) = c.q(
        "SELECT status FROM object_heads WHERE owner=? AND object_key=?",
        OWNER,
        object_key,
    )[0]
    request = next(
        (
            r
            for r in reversed(c.trace(h["event_id"])["approval_requests"])
            if not c.data("SELECT data FROM approval_decisions WHERE id=?", r["id"])
        ),
        None,
    )
    return dict(
        status=state,
        due_at=payload.get("due_at") or payload.get("end"),
        draft_context=(
            e.get("subject", "")
            + "\n"
            + str(payload.get("text") or payload.get("read_mail") or "")
        )[:400],
        review_excerpt=str((request or {}).get("args", {}).get("body", ""))[:400],
    )


def ask(
    c,
    room_id,
    client_message_id,
    text,
    object_key,
    mentions=(),
    team=False,
    connected=None,
):
    """The user writes in a room. The message is kept once, and each app the rule picks gets only its granted fields.

    An app that is not connected leaves one waiting line in the room instead of an answer from someone else.
    """
    from lounge.graph.goals import start
    from lounge.role_router import APPS, route

    connected = APPS if connected is None else connected
    seq = post(c, room_id, "user", client_message_id, text, goal_id=object_key)
    start(c, object_key, room=room_id)
    (revision,) = c.q(
        "SELECT revision FROM object_heads WHERE owner=? AND object_key=?",
        OWNER,
        object_key,
    )[0]
    known = facts(c, object_key)
    asked, missing = route(mentions, team, connected)
    sent = []
    for app in asked:
        row = one(c, "SELECT id FROM identities WHERE owner=? AND app=?", OWNER, app)
        if row is None or not one(
            c,
            "SELECT 1 FROM members WHERE room_id=? AND identity_id=?",
            room_id,
            row[0],
        ):
            missing.append(app)
            continue
        try:
            sent.append(
                assign(
                    c,
                    room_id,
                    row[0],
                    object_key,
                    revision,
                    "answer:" + str(seq),
                    known,
                )
            )
        except ValueError:
            missing.append(app)
    for app in missing:
        post(
            c,
            room_id,
            "lounge",
            f"wait:{seq}:{app}",
            f"{NAMES[app]} 연결을 기다리고 있어요",
        )
    return dict(seq=seq, assignments=sent, waiting=missing)
