"""Rooms where the user, ChatGPT, Claude and Muse work on the same goals.

The user owns every room. An app joins as an account identity and sees only what a live grant in that room allows:
Muse the due date and status, Claude the excerpt to review, ChatGPT the draft context. A grant ends when it is
revoked, when it expires, or when the app's account changes. Assignments carry only the granted fields, and a result
counts only from the app it was sent to, for the room and revision it was asked for.
"""

import hashlib
import json
import re

from cottage.core import canonical, require, stamp, uid
from cottage.revisions import OWNER

# The fields each role may ever see. A grant can narrow this, never widen it.
ROLE_FIELDS = {
    "care": {"due_at", "status"},
    "leader": {"review_excerpt"},
    "primary": {"draft_context"},
}
# What each role may be asked to do. A task is made only under a live grant for that same purpose.
ROLE_PURPOSES = {"primary": {"draft"}, "leader": {"review"}, "care": {"follow_up"}}
ROLE_OF = {"chatgpt": "primary", "claude": "leader", "muse": "care"}
# The user's own message to an app. It always goes with the task the message made, and nothing else of theirs does.
INSTRUCTION = "instruction"
NAMES = {"chatgpt": "ChatGPT", "claude": "Claude", "muse": "Muse"}


def one(c, sql, *args):
    rows = c.q(sql, *args)
    return tuple(rows[0]) if rows else None


def one_all(c, sql, *args):
    return [tuple(r) for r in c.q(sql, *args)]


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


def member(c, room_id, identity_id):
    return bool(
        one(
            c,
            "SELECT 1 FROM members WHERE room_id=? AND identity_id=?",
            room_id,
            identity_id,
        )
    )


def grant(c, room_id, identity_id, fields, purpose, hours=24):
    require(member(c, room_id, identity_id), "member")
    (role, epoch) = one(c, "SELECT role,epoch FROM identities WHERE id=?", identity_id)
    fields = sorted(set(fields))
    require(set(fields) <= ROLE_FIELDS[role], "fields")
    require(purpose in ROLE_PURPOSES[role], "purpose")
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


def renew(c, room_id, hours=24):
    """Shares again, for another period, what each app was last allowed to see in this room once that ran out.
    Only a share that ended with time comes back: one the user revoked, or one given to an app account that
    changed since, stays ended."""
    renewed = []
    for who, purpose in c.q(
        "SELECT DISTINCT identity_id,purpose FROM grants WHERE room_id=?", room_id
    ):
        rows = c.q(
            "SELECT g.id,g.fields,g.revoked_at,g.epoch,i.epoch FROM grants g JOIN identities i ON i.id=g.identity_id"
            " WHERE g.room_id=? AND g.identity_id=? AND g.purpose=? ORDER BY g.created_at DESC",
            room_id,
            who,
            purpose,
        )
        if any(live_grant(c, gid) for gid, *_ in rows):
            continue
        _, fields, revoked, epoch, current = rows[0]
        if revoked or epoch != current:
            continue
        renewed.append(grant(c, room_id, who, json.loads(fields), purpose, hours=hours))
    return renewed


def expired(c, room_id, identity_id, purpose):
    """Whether this app's share in the room ran out with time, as opposed to never having been given."""
    return bool(
        c.q(
            "SELECT 1 FROM grants WHERE room_id=? AND identity_id=? AND purpose=? AND revoked_at IS NULL",
            room_id,
            identity_id,
            purpose,
        )
    )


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
        "SELECT g.room_id,g.identity_id,g.fields,g.purpose,g.until,g.epoch,g.revoked_at,i.epoch FROM grants g"
        " JOIN identities i ON i.id=g.identity_id WHERE g.id=?",
        grant_id,
    )
    if row is None:
        return None
    room_id, who, fields, purpose, until, epoch, revoked, current = row
    if revoked or until <= (now or stamp()) or epoch != current:
        return None
    return dict(
        room_id=room_id,
        identity_id=who,
        fields=set(json.loads(fields)),
        purpose=purpose,
        until=until,
        epoch=epoch,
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


def speaker(c, author_id):
    """The name a person sees for an author. An app is named by its app, never by a label it sends."""
    if author_id == "lounge":
        return "Lounge"
    row = one(c, "SELECT app FROM identities WHERE id=?", author_id)
    return NAMES[row[0]] if row else "Me"


def post(
    c,
    room_id,
    author_id,
    client_message_id,
    body,
    reply_to=None,
    goal_id=None,
    revision=None,
    route="",
    label="",
):
    """Adds a message once. A resend must match what was first sent, or it is a conflict.

    Each new message also goes to the Mac as a room line, in the room's own order, so both devices show the same
    conversation. label says how an answer arrived (passed on by the user, through the relay, for an old revision).
    """
    row = one(
        c,
        "SELECT seq,body,goal_id,route FROM messages WHERE room_id=? AND author_id=? AND client_message_id=?",
        room_id,
        author_id,
        client_message_id,
    )
    if row:
        require(row[1:] == (body, goal_id, route), "conflict")
        return row[0]
    with c.tx():
        (seq,) = one(c, "SELECT next_seq FROM rooms WHERE id=?", room_id)
        c.q("UPDATE rooms SET next_seq=? WHERE id=?", seq + 1, room_id)
        c.q(
            "INSERT INTO messages(room_id,seq,author_id,client_message_id,reply_to,goal_id,revision,body,at,route)"
            " VALUES(?,?,?,?,?,?,?,?,?,?)",
            room_id,
            seq,
            author_id,
            client_message_id,
            reply_to,
            goal_id,
            revision,
            body,
            stamp(),
            route,
        )
        (name,) = one(c, "SELECT name FROM rooms WHERE id=?", room_id)
        c.enqueue_bridge(
            "room_line",
            dict(
                room_id=room_id,
                room=name,
                seq=seq,
                author=speaker(c, author_id),
                text=body,
                label=label,
            ),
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


def ledger_revision(c, room_id, goal_id):
    """The commitment's revision as the ledger holds it now. Nobody outside the ledger may say which one is current."""
    row = one(
        c,
        "SELECT h.revision FROM object_heads h JOIN rooms r ON r.owner=h.owner WHERE r.id=? AND h.object_key=?",
        room_id,
        goal_id,
    )
    return row[0] if row else None


def assign(
    c,
    room_id,
    identity_id,
    goal_id,
    revision,
    purpose,
    fields,
    hours=24,
    message_seq=None,
):
    """A task for one app under a live grant for this very purpose, with only the fields that grant allows.

    It ends no later than the grant does. One message gives one app at most one task: asking again returns it.
    """
    if message_seq is not None:
        row = one(
            c,
            "SELECT id,goal_id,purpose FROM assignments WHERE room_id=? AND message_seq=? AND recipient_id=?",
            room_id,
            message_seq,
            identity_id,
        )
        if row:
            require(row[1:] == (goal_id, purpose), "conflict")
            return row[0]
    granted = [
        (gid, live_grant(c, gid))
        for (gid,) in c.q(
            "SELECT id FROM grants WHERE room_id=? AND identity_id=? AND purpose=? ORDER BY created_at DESC",
            room_id,
            identity_id,
            purpose,
        )
    ]
    gid, g = next(((gid, g) for gid, g in granted if g), (None, None))
    require(g is not None, "no grant")
    shown = {k: v for k, v in fields.items() if k in g["fields"]}
    if fields.get(INSTRUCTION):
        # What the user wrote to this app goes with it. Nothing else outside the grant does.
        shown[INSTRUCTION] = fields[INSTRUCTION]
    id = uid()
    c.q(
        "INSERT INTO assignments(id,room_id,goal_id,revision,recipient_id,grant_id,grant_epoch,purpose,fields,"
        "fields_hash,status,expires_at,created_at,message_seq) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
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
        min(stamp(hours=hours), g["until"]),
        stamp(),
        message_seq,
    )
    return id


def usable(c, assignment_id, identity_id, now=None):
    """The assignment row if this identity may still act on it now, else None."""
    row = one(
        c,
        "SELECT recipient_id,grant_id,grant_epoch,fields,status,revision,room_id,goal_id,purpose,expires_at"
        " FROM assignments WHERE id=?",
        assignment_id,
    )
    if row is None or row[0] != identity_id:
        return None
    recipient, gid, epoch, fields, state, asked, room_id, goal_id, purpose, expires = (
        row
    )
    if state == "withdrawn" or expires <= (now or stamp()):
        return None
    g = live_grant(c, gid, now)
    if g is None or g["epoch"] != epoch or g["purpose"] != purpose:
        return None
    return dict(
        fields=json.loads(fields),
        grant=g,
        revision=asked,
        room_id=room_id,
        goal_id=goal_id,
    )


def project_for(c, identity_id, assignment_id, now=None):
    """What this identity may read of an assignment now. An expired, corrected or withdrawn task, or an ended grant, shows nothing."""
    a = usable(c, assignment_id, identity_id, now)
    # A task made for an older revision is never handed over, even when the app comes back later.
    if a is None or ledger_revision(c, a["room_id"], a["goal_id"]) != a["revision"]:
        return None
    return {
        k: v
        for k, v in a["fields"].items()
        if k in a["grant"]["fields"] or k == INSTRUCTION
    }


def project_case(c, room, principal, case):
    """Read a single review assignment by ID, never by title or cached text.

    This projection is private to the connected principal. A missing grant
    removes the card. A surviving reference without its source only shows a hold.
    """
    remove = {"kind": "remove"}
    held = {"kind": "held"}
    with c.tx():
        task = usable(c, case, principal)
        if not task or task["room_id"] != room or not member(c, room, principal):
            return remove
        grant = task["grant"]
        key = task["goal_id"]
        revision = task["revision"]
        if (
            grant["identity_id"] != principal
            or grant["room_id"] != room
            or grant["purpose"] != "review"
            or "review_excerpt" not in grant["fields"]
            or ledger_revision(c, room, key) != revision
        ):
            return remove
        excerpt = task["fields"].get("review_excerpt")
        if not isinstance(excerpt, dict):
            return held
        # A digest or an old excerpt alone cannot substitute for the current body.
        row = one(
            c,
            "SELECT json_extract(e.data,'$.payload.text') FROM object_heads h"
            " JOIN rooms r ON r.owner=h.owner JOIN events e ON e.id=h.event_id"
            " WHERE r.id=? AND h.object_key=? AND h.revision=? AND h.status='open'",
            room,
            key,
            revision,
        )
        source = excerpt.get("source")
        if (
            not isinstance(source, str)
            or not source.strip()
            or row != (source,)
            or hashlib.sha256(source.encode()).hexdigest()
            != excerpt.get("source_digest")
        ):
            return held
        allowed = (
            "project_id",
            "source",
            "source_digest",
            "source_name",
            "quote",
            "interpretation",
            "previous",
            "question",
        )
        if any(not isinstance(excerpt.get(k), str) for k in allowed):
            return held
        card = {k: excerpt[k] for k in allowed}
        card.update(room_id=room, case_id=key, revision=revision)
        return {"kind": "show", "card": card}


def withdraw(c, assignment_id):
    c.q("UPDATE assignments SET status='withdrawn' WHERE id=?", assignment_id)


def post_result(
    c,
    assignment_id,
    result_id,
    author_id,
    revision,
    answer,
    *,
    room_id=None,
    via="app",
    now=None,
):
    """Accepts an answer only from the app it was asked of, under the grant it was asked under, before it expires.

    A wrong author is refused before anything is read. A withdrawn or expired task, or an ended grant, stores nothing.
    Which revision is current comes from the ledger: an answer for an older one is kept apart as stale and never counts
    for the current one. The same result ID with other content is a conflict.
    """
    row = one(
        c, "SELECT recipient_id,room_id FROM assignments WHERE id=?", assignment_id
    )
    require(row is not None and row[0] == author_id, "author")
    # A reply that names another room is not an answer to this task.
    require(room_id is None or room_id == row[1], "room")
    require(via in ("app", "user_relay"), "via")
    a = usable(c, assignment_id, author_id, now)
    require(a is not None, "grant")
    old = one(
        c,
        "SELECT answer FROM results WHERE assignment_id=? AND result_id=?",
        assignment_id,
        result_id,
    )
    if old:
        require(old[0] == answer, "conflict")
        return "duplicate"
    current = ledger_revision(c, a["room_id"], a["goal_id"])
    status = "current" if revision == current == a["revision"] else "stale"
    c.q(
        "INSERT INTO results(assignment_id,result_id,author_id,revision,answer,status,at,via) VALUES(?,?,?,?,?,?,?,?)",
        assignment_id,
        result_id,
        author_id,
        revision,
        answer,
        status,
        stamp(),
        via,
    )
    if status == "current":
        c.q("UPDATE assignments SET status='answered' WHERE id=?", assignment_id)
    # The answer joins the room's conversation, marked with how it came and whether it is for an old revision.
    label = " · ".join(
        x
        for x in (
            "Manual handoff" if via == "user_relay" else "",
            "Relay" if result_id.startswith("guest:") else "",
            "Previous version" if status == "stale" else "",
        )
        if x
    )
    post(
        c,
        a["room_id"],
        author_id,
        f"result:{assignment_id}:{result_id}",
        answer,
        goal_id=a["goal_id"],
        revision=revision,
        label=label,
    )
    if status == "current":
        disagreement(c, a["room_id"], a["goal_id"], revision)
    return status


KIND_NAMES = dict(date="date", money="amount", time="time")
CLAUSE = re.compile(r"(?:이고|이며|그리고|,(?!\d)|;|\.\s|\n)")
DATE_V = re.compile(
    r"(?:(\d{4})\s*년\s*)?(\d{1,2})\s*월\s*(\d{1,2})\s*일|(\d{4})-(\d{1,2})-(\d{1,2})"
)
TIME_V = re.compile(
    r"(오전|오후|새벽|아침|낮|저녁|밤)?\s*(\d{1,2})(?::(\d{2})|\s*시(?:\s*(\d{1,2})\s*분|\s*(반))?)"
)
LATE = ("오후", "저녁", "밤", "낮")
VALUE_WORDS = re.compile(
    r"^(?:\d|만원|천원|억|원|달러|시|분|오전|오후|새벽|아침|낮|저녁|밤)"
)


def values(text):
    """Each clause's values and the words naming what they are about: (kind, issue, value). A time keeps its
    morning or afternoon (오후 3시 is 15:00, 오전 3시 is 3:00) and a date keeps its year when one is given."""
    from .retrieval import MONEY, UNITS, subject

    out = []
    for clause in CLAUSE.split(text):
        if not clause.strip():
            continue
        issue = frozenset(w for w in subject(clause) if not VALUE_WORDS.match(w))
        rest = clause
        for m in DATE_V.finditer(clause):
            y, mo, d = (
                (m.group(1), m.group(2), m.group(3))
                if m.group(2)
                else (m.group(4), m.group(5), m.group(6))
            )
            if 1 <= int(mo) <= 12 and 1 <= int(d) <= 31:
                out.append(
                    (
                        "date",
                        issue
                        | (
                            {"마감"}
                            if clause[m.end() :].lstrip().startswith("까지")
                            else set()
                        ),
                        (int(y) if y else None, int(mo), int(d)),
                    )
                )
        rest = DATE_V.sub(" ", rest)
        for number, scale, currency in MONEY.findall(rest):
            unit = "KRW" if currency == "원" else "USD"
            out.append(
                (
                    "money",
                    issue,
                    (
                        unit,
                        round(float(number.replace(",", "")) * UNITS[scale or None]),
                    ),
                )
            )
        rest = MONEY.sub(" ", rest)
        for half_day, hour, colon, minute, half in TIME_V.findall(rest):
            h, mi = int(hour), int(colon or minute or (30 if half else 0))
            if half_day in LATE and h < 12:
                h += 12
            elif half_day in ("오전", "새벽", "아침") and h == 12:
                h = 0
            if h <= 24 and mi < 60:
                out.append(("time", issue, (h, mi)))
    return out


def same_value(kind, a, b):
    if kind == "date":
        return a[1:] == b[1:] and (a[0] is None or b[0] is None or a[0] == b[0])
    return a == b


def same_issue(a, b):
    return a == b or (a and b and (a <= b or b <= a))


def said(kind, value):
    if kind == "date":
        y, m, d = value
        month = "Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec".split()[m - 1]
        return f"{month} {d}" + (f", {y}" if y else "")
    if kind == "time":
        return f"{value[0]}:{value[1]:02d}"
    unit, amount = value
    return f"{unit} {amount:,}"


def disagreement(c, room_id, goal_id, revision):
    """Two different apps in this room, answering the same revision, give different values for the same thing (the
    same kind of value about the same words: 견적, 회의, 계약금). One app giving two values for two things is no
    disagreement, nor are equal values written differently (오후 3시 and 15:00, 900만원 and 9,000,000원). Every answer
    about one issue is weighed together with the commitment's current record: when the record states exactly one value
    for that same issue and an answer gives it, the record settles the issue and nothing is asked; a value the record
    gives for another issue settles nothing. Otherwise the room gets one neutral question per promise, revision and
    issue, however many answers or resends follow. Only this room's answers are read or named; nothing runs from here."""
    groups = []
    for r in results(c, room_id, goal_id, revision):
        for kind, issue, value in values(r["answer"]):
            g = next(
                (
                    g
                    for g in groups
                    if g["kind"] == kind and same_issue(g["issue"], issue)
                ),
                None,
            )
            if g is None:
                groups.append(g := dict(kind=kind, issue=issue, said=[]))
            g["said"].append((r["author_id"], value))
    source = facts(c, goal_id)
    known = values(str(source.get("draft_context") or ""))
    # The commitment's own deadline is about its deadline.
    known += [
        ("date", frozenset({"마감"}), v)
        for k, _, v in values(str(source.get("due_at") or ""))
        if k == "date"
    ]
    asked = []
    for g in groups:
        kind, said_ = g["kind"], g["said"]
        if not any(
            w != w2 and not same_value(kind, v, v2)
            for w, v in said_
            for w2, v2 in said_
        ):
            continue
        stated = {
            said(kind, v): v
            for k, i, v in known
            if k == kind and same_issue(i, g["issue"])
        }
        if len(stated) == 1 and any(
            same_value(kind, v, s) for _, v in said_ for s in stated.values()
        ):
            continue
        key = f"conflict:{goal_id}:{revision}:{kind}:{','.join(sorted(g['issue']))}"
        if (
            one(
                c,
                "SELECT seq FROM messages WHERE room_id=? AND author_id='lounge' AND client_message_id=?",
                room_id,
                key,
            )
            or key in asked
        ):
            continue
        shown = ", ".join(sorted({said(kind, v) for _, v in said_}))
        post(
            c,
            room_id,
            "lounge",
            key,
            f"The apps disagree on the {KIND_NAMES[kind]} ({shown}). Check the original.",
            goal_id=goal_id,
            revision=revision,
        )
        asked.append(key)
    return asked


def results(c, room_id, goal_id, revision):
    """Current answers for one goal revision in one room. Another room's answers never appear here."""
    return [
        dict(assignment_id=a, author_id=w, answer=x, via=v)
        for a, w, x, v in c.q(
            "SELECT r.assignment_id,r.author_id,r.answer,r.via FROM results r JOIN assignments a ON a.id=r.assignment_id"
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


def preview_intent(
    text,
    *,
    target,
    change,
    room,
    sender,
    case_id,
    revision,
    role=None,
    origin,
    pending_ids,
    previous_turn,
):
    """Return the complete TeamPrompt for a host-supplied target and change.

    Keep this separate from ask(): its team flag addresses all standalone
    apps. No message, assignment, permission or decision is written here.
    """
    from dataclasses import asdict
    from .team_intent import resolve

    require(
        all(
            isinstance(v, str) and v.strip()
            for v in (target, change, room, sender, case_id)
        ),
        "card scope",
    )
    require(type(revision) is int and revision > 0, "revision")
    scope = dict(
        room=room,
        sender=sender,
        case_id=case_id,
        revision=revision,
        pending_ids=pending_ids,
    )
    intent = resolve(
        text, dict(scope, role=role, origin=origin, previous_turn=previous_turn)
    )
    preview = dict(
        scope,
        role=role if isinstance(role, str) else None,
        pending_ids=pending_ids.copy()
        if isinstance(pending_ids, list)
        and all(isinstance(key, str) for key in pending_ids)
        else [],
        intent=asdict(intent),
    )
    return dict(target=target, change=change, preview=preview)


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
    """The user writes in a room. The message is kept once, and each app the rule picks gets one task with only its
    granted fields. Sending the same message again changes nothing. Sending it again to other apps is a conflict.

    An app that is not connected, not in the room or without a grant for its job leaves one waiting line instead of an
    answer from someone else.
    """
    from lounge.graph.goals import start
    from lounge.role_router import APPS, route

    connected = APPS if connected is None else connected
    # A name that is not an app is refused before the message or any task is kept.
    require(set(mentions) <= set(APPS), "mention")
    wanted = canonical(dict(mentions=sorted(set(mentions)), team=bool(team)))
    revision = ledger_revision(c, room_id, object_key)
    seq = post(
        c,
        room_id,
        "user",
        client_message_id,
        text,
        goal_id=object_key,
        revision=revision,
        route=wanted,
    )
    start(c, object_key, room=room_id)
    known = dict(facts(c, object_key), instruction=text)
    asked, missing = route(mentions, team, connected)
    sent, ended = [], []
    for app in asked:
        row = one(
            c, "SELECT id,role FROM identities WHERE owner=? AND app=?", OWNER, app
        )
        if row is None or not member(c, room_id, row[0]):
            missing.append(app)
            continue
        (purpose,) = ROLE_PURPOSES[row[1]]
        try:
            sent.append(
                assign(
                    c,
                    room_id,
                    row[0],
                    object_key,
                    revision,
                    purpose,
                    known,
                    message_seq=seq,
                )
            )
        except ValueError as e:
            if str(e) == "conflict":
                raise
            if str(e) == "no grant" and expired(c, room_id, row[0], purpose):
                ended.append(app)
            else:
                missing.append(app)
    for app in ended:
        post(
            c,
            room_id,
            "lounge",
            f"ended:{seq}:{app}",
            f"Sharing with {NAMES[app]} expired. Nothing was sent. Use 'lounge room renew' to renew access.",
        )
    for app in missing:
        post(
            c,
            room_id,
            "lounge",
            f"wait:{seq}:{app}",
            f"Waiting for {NAMES[app]} to connect",
        )
    return dict(seq=seq, assignments=sent, waiting=missing, ended=ended)
