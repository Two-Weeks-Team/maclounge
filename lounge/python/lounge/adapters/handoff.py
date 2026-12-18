"""The user carries a task to an app and its answer back. This works today without any account link.

export() gives the text to copy: the app, what it is asked to do and only the fields its grant allows. paste() takes
the answer back as the user's relay of it. The room shows it as passed on by the user, never as the app's own reply.
"""

import hashlib

from cottage.core import require

from lounge import rooms

from . import call_of, reserve, set_call


def local_call(c, assignment_id):
    """Refuses a task that went to the app itself: only the app can answer or stop that one."""
    row = rooms.one(c, "SELECT adapter FROM calls WHERE assignment_id=?", assignment_id)
    require(row is None or row[0] == "handoff", "local")


PURPOSE_TEXT = dict(
    draft="Please prepare a draft",
    review="Please review",
    follow_up="Suggest a time to follow up",
)


def export(c, assignment_id):
    (who,) = rooms.one(
        c, "SELECT recipient_id FROM assignments WHERE id=?", assignment_id
    ) or (None,)
    shown = rooms.project_for(c, who, assignment_id) if who else None
    require(shown is not None, "grant")
    call_id, new = reserve(c, assignment_id, "handoff")
    # A task already sent to the app is not carried by hand as well.
    require(call_of(c, call_id)["adapter"] == "handoff", "local")
    if new:
        set_call(c, call_id, status="sent")
    (app, purpose) = rooms.one(
        c,
        "SELECT i.app,a.purpose FROM assignments a JOIN identities i ON i.id=a.recipient_id WHERE a.id=?",
        assignment_id,
    )
    lines = [f"[To {rooms.NAMES[app]}] {PURPOSE_TEXT[purpose]}"]
    if shown.get(rooms.INSTRUCTION):
        lines.append(f"Request: {shown[rooms.INSTRUCTION]}")
    lines += [f"- {k}: {v}" for k, v in sorted(shown.items()) if k != rooms.INSTRUCTION]
    lines.append(f"(Task {assignment_id})")
    return dict(call=call_of(c, call_id), app=app, text="\n".join(lines))


def paste(c, assignment_id, answer):
    """Takes back what the user copied from the app, for the revision the task was made for."""
    local_call(c, assignment_id)
    row = rooms.one(
        c, "SELECT recipient_id,revision FROM assignments WHERE id=?", assignment_id
    )
    require(row is not None, "assignment")
    who, revision = row
    result_id = "relay:" + hashlib.sha256(answer.encode()).hexdigest()[:16]
    verdict = rooms.post_result(
        c, assignment_id, result_id, who, revision, answer, via="user_relay"
    )
    call = rooms.one(c, "SELECT id FROM calls WHERE assignment_id=?", assignment_id)
    if call:
        set_call(c, call[0], status="answered", reason=verdict)
    return verdict


def stop(c, assignment_id):
    """The user stops carrying a task. They are the only way it travels, so it is over: a later paste is refused and
    the room may give the next revision its own task."""
    local_call(c, assignment_id)
    rooms.withdraw(c, assignment_id)
    call = rooms.one(
        c, "SELECT id,status FROM calls WHERE assignment_id=?", assignment_id
    )
    if call and call[1] in ("reserved", "sent", "waiting"):
        set_call(c, call[0], status="cancelled", reason="stopped_by_user")
    return call_of(c, call[0]) if call else None
