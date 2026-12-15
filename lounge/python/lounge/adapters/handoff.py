"""The user carries a task to an app and its answer back. This works today without any account link.

export() gives the text to copy: the app, what it is asked to do and only the fields its grant allows. paste() takes
the answer back as the user's relay of it. The room shows it as passed on by the user, never as the app's own reply.
"""

import hashlib

from cottage.core import require

from lounge import rooms

from . import call_of, reserve, set_call

PURPOSE_TEXT = dict(
    draft="초안을 써 주세요",
    review="검토해 주세요",
    follow_up="다음 확인 시점을 알려 주세요",
)


def export(c, assignment_id):
    (who,) = rooms.one(
        c, "SELECT recipient_id FROM assignments WHERE id=?", assignment_id
    ) or (None,)
    shown = rooms.project_for(c, who, assignment_id) if who else None
    require(shown is not None, "grant")
    call_id, new = reserve(c, assignment_id, "handoff")
    if new:
        set_call(c, call_id, status="sent")
    (app, purpose) = rooms.one(
        c,
        "SELECT i.app,a.purpose FROM assignments a JOIN identities i ON i.id=a.recipient_id WHERE a.id=?",
        assignment_id,
    )
    lines = [f"[{rooms.NAMES[app]}에게] {PURPOSE_TEXT[purpose]}"]
    lines += [f"- {k}: {v}" for k, v in sorted(shown.items())]
    lines.append(f"(과제 {assignment_id})")
    return dict(call=call_of(c, call_id), app=app, text="\n".join(lines))


def paste(c, assignment_id, answer):
    """Takes back what the user copied from the app, for the revision the task was made for."""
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
