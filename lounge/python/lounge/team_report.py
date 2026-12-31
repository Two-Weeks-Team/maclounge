"""Launch-check reports from one separate MacLounge test build (ML06.2).

A researcher and a reviewer answer the same question on the same build. The report counts as verified only when the
build on disk is the one both answers name, neither answer is a mock, they agree, and the team.v1 receipt for the case
carries an independent readback. The report is saved to the ledger's own private folder and read back from there on
its own. Nothing here sends anything: no card, no phone frame, no network.
"""

import hashlib
import json
import os
import plistlib
import unicodedata
from pathlib import Path
from xml.parsers.expat import ExpatError

from cottage.core import canonical, sha, stamp

from .graph.nodes import write_private
from .team_bridge import readback

NS = "team_reports"
ROLES = ("researcher", "reviewer")
# The one document the team.v1 contract registers (AgentCottage team_wire::validate).
TARGET = "schedule.md"


def text(v):
    """A non-blank string: an absent, empty or whitespace-only value is missing, not a match."""
    return isinstance(v, str) and v.strip() != ""


def given(v):
    """An answer that is there: not absent, not None, not a blank string and not an empty list or object.
    False and 0 are answers."""
    if v is None or (isinstance(v, str) and v.strip() == ""):
        return False
    return not (isinstance(v, (list, dict)) and not v)


def who(v):
    """One person however they are written: spacing, width and case do not make another person."""
    return " ".join(unicodedata.normalize("NFKC", v).split()).casefold() if text(v) else ""


def identifier(v):
    """An ID the team.v1 contract accepts (AgentCottage team_wire::identifier): 1-128 ASCII letters, digits, '_' or
    '-', starting with a letter or digit. Only such a case ID is ever a folder name under the ledger home, and only
    such an executor and observer can make an independent readback."""
    return (
        isinstance(v, str)
        and 1 <= len(v) <= 128
        and v.isascii()
        and v[0].isalnum()
        and all(ch.isalnum() or ch in "_-" for ch in v)
    )


def status_request(envelope, case_id):
    """The case's own team.v1 status request for the registered document: never a prepare, another schema or
    another target."""
    return (
        isinstance(envelope, dict)
        and envelope.get("schema") == "team.v1"
        and envelope.get("action") == "status"
        and identifier(case_id)
        and envelope.get("case_id") == case_id
        and envelope.get("target_id") == TARGET
        and identifier(envelope.get("operation_id"))
        and identifier(envelope.get("actor_id"))
    )


def seen(reply, envelope):
    """The independent readback, or None: the executor and the observer must both be valid team.v1 IDs, and the
    observer not the executor written another way."""
    if not isinstance(envelope, dict) or not identifier(envelope.get("actor_id")):
        return None
    effect = readback(reply, envelope)
    if effect is None or not identifier(effect.get("observer")):
        return None
    if who(effect["observer"]) == who(envelope.get("actor_id")):
        return None
    return effect


def cited(v):
    """A list of evidence with at least one item, every one of them a non-blank string."""
    return isinstance(v, list) and bool(v) and all(text(e) for e in v)


def safe_answer(value):
    """Only retain answers that round-trip through the UTF-8 report unchanged."""
    try:
        if json.loads(canonical(value).encode("utf-8")) == value:
            return value
    except (TypeError, ValueError, OverflowError, RecursionError):
        pass
    return None


def parts(answers):
    """The answers as dicts; anything else in the list counts as an answer with nothing in it."""
    rows = answers if isinstance(answers, list) else []
    return [
        dict(a, answer=safe_answer(a.get("answer"))) if isinstance(a, dict) else {}
        for a in rows
    ]


def build_id(app):
    """The identity of a built MacLounge.app: bundle ID, version and build, and the executable's SHA-256."""
    app = Path(app)
    info = plistlib.loads((app / "Contents" / "Info.plist").read_bytes())
    fields = ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion", "CFBundleExecutable")
    if not isinstance(info, dict) or not all(text(info.get(k)) for k in fields):
        raise ValueError("invalid build metadata")
    name = info["CFBundleExecutable"]
    if Path(name).name != name or name == "..":
        raise ValueError("invalid executable name")
    exe = app / "Contents" / "MacOS" / name
    digest = hashlib.sha256(exe.read_bytes()).hexdigest()
    return (
        f"{info['CFBundleIdentifier']}/{info['CFBundleShortVersionString']}"
        f"+{info['CFBundleVersion']}/{digest}"
    )


def reasons_for(case_id, app, build, answers, reply, envelope):
    out = []
    if not isinstance(envelope, dict):
        envelope = {}
        out.append("receipt")
    if envelope.get("case_id") != case_id:
        out.append("case")
    elif not status_request(envelope, case_id):
        out.append("receipt")
    try:
        if build_id(app) != build:
            out.append("other_build")
    except (OSError, KeyError, ValueError, ExpatError, plistlib.InvalidFileException):
        out.append("other_build")
    rows = parts(answers)
    actors = [a.get("actor") for a in rows]
    if (
        sorted(r if isinstance(r, str) else "" for r in (a.get("role") for a in rows))
        != sorted(ROLES)
        or not all(text(x) for x in actors)
        or len({who(x) for x in actors}) != len(ROLES)
    ):
        out.append("roles")
    if any(a.get("build") != build for a in rows):
        out.append("other_build")
    if any(a.get("mock") is not False for a in rows):
        out.append("mock")
    if not all(text(a.get("question")) for a in rows) or len(
        {a.get("question") for a in rows}
    ) != 1:
        out.append("question")
    if not all(given(a.get("answer")) for a in rows):
        out.append("answer")
    elif len({canonical(a.get("answer")) for a in rows}) != 1:
        out.append("disagreement")
    if not all(cited(a.get("evidence")) for a in rows):
        out.append("evidence")
    if "receipt" in out or seen(reply, envelope) is None:
        out.append("readback")
    return sorted(set(out))


def report(c, case_id, *, app, build, answers, reply, envelope):
    """Save one case's report and return it: verified, or incomplete with every reason found.
    A case ID the team.v1 contract refuses is never saved."""
    if not identifier(case_id):
        raise ValueError("invalid case id")
    reasons = reasons_for(case_id, app, build, answers, reply, envelope)
    if not isinstance(envelope, dict):
        envelope = {}
    effect = (seen(reply, envelope) if "receipt" not in reasons else None) or {}
    rows = sorted(parts(answers), key=lambda a: str(a.get("role") or ""))
    body = dict(
        case_id=case_id,
        build=build,
        target=envelope.get("target_id"),
        question=rows[0].get("question") if rows else None,
        result=rows[0].get("answer")
        if rows and not {"answer", "disagreement"} & set(reasons)
        else None,
        answers=[{k: a.get(k) for k in ("role", "actor", "answer")} for a in rows],
        evidence=[
            e
            for a in rows
            for e in (a.get("evidence") if isinstance(a.get("evidence"), list) else [])
        ],
        observer=effect.get("observer"),
        status="incomplete" if reasons else "verified",
        reasons=reasons,
        at=stamp(),
    )
    content = canonical(body)
    path = write_private(c, ("reports", case_id, "report.json"), content)
    os.chmod(path, 0o600)
    c.q(
        "INSERT OR REPLACE INTO store_items(ns,key,data) VALUES(?,?,?)",
        NS,
        case_id,
        canonical(dict(sha256=sha(content), status=body["status"], at=body["at"])),
    )
    if read(c, case_id) != body:
        body = dict(body, status="incomplete", reasons=sorted({*reasons, "saved"}))
    return body


def read(c, case_id):
    """The saved report read again from its file, or None when it is missing or differs from what was saved."""
    if not identifier(case_id):
        return None
    rows = c.q("SELECT data FROM store_items WHERE ns=? AND key=?", NS, case_id)
    path = c.home / "reports" / case_id / "report.json"
    try:
        content = path.read_bytes().decode("utf-8")
    except (OSError, UnicodeDecodeError):
        return None
    if not rows or sha(content) != json.loads(rows[0][0])["sha256"]:
        return None
    return json.loads(content)
