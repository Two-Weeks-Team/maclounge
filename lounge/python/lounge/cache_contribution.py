"""Trusted, local C5 inputs. One event per plan. No decision, execution or filesystem access.

current() must revalidate the exact plan and grant on every call, including
the authenticated agent, session and read/propose purpose when contributing.
'planning' ends before execution starts. All host times are UTC milliseconds.
Use opaque aliases for scope, session and source, never paths or credentials.
"""

from copy import deepcopy
from datetime import datetime

from cottage.core import canonical, scrub, sha
from . import cache_assignment as assignment
from . import cache_observer as obs

KIND = "cache_contribution"
SCOPE = ("registration", "mac", "volume", "task", "target", "fingerprint")


def _plan(p):
    return (
        isinstance(p, dict)
        and set(p) == {*SCOPE, "event", "revision", "basis", "seq"}
        and all(obs._id(p[k]) for k in (*SCOPE, "event", "basis"))
        and obs._count(p["revision"])
        and p["revision"] > 0
        and obs._count(p["seq"])
    )


def _rows(c, p):
    return c.data(
        "SELECT data FROM signals WHERE event=? AND json_extract(data,'$.kind')=?",
        p["event"],
        KIND,
    )


def _valid(row, p, c):
    ids = row.get("evidence_ids")
    b = row.get("detail")
    return (
        assignment._ids(ids)
        and len(ids) == 1
        and isinstance(b, dict)
        and obs._count(b.get("at"))
        and obs._id(b.get("author"))
        and all(p[k] == b.get(k) for k in p)
        and assignment._proof(c, p["event"], ids[0], "cache-contribution", b)
    )


def _value(role, value):
    if not isinstance(value, dict):
        return False
    if role == "owner":
        return set(value) == {"forecastBytes"} and obs._count(value["forecastBytes"])
    reason = value.get("reason")
    return (
        set(value) <= {"vote", "reason", "prediction"}
        and value.get("vote") in ("agree", "disagree")
        and obs._id(reason)
        and len(reason.splitlines()) == 1
        and reason == reason.strip()
        and not scrub(reason)[1]
        and (
            "prediction" not in value
            or value["prediction"]
            in (
                "moved",
                "restored",
                "mismatch",
                "missing",
                "occupied-unknown-origin",
                "partial",
            )
        )
    )


def contribute(c, plan, value, *, current, now):
    """Record the authenticated agent's own pre-move forecast or independent opinion once."""
    with c.tx():
        g = deepcopy(current())
        if not (
            _plan(plan)
            and isinstance(g, dict)
            and g.get("allowed") is True
            and g.get("phase") == "planning"
            and _plan(g.get("plan"))
            and plan == g["plan"]
            and obs._id(g.get("role"))
            and obs._id(g.get("actor"))
            and obs._id(g.get("session"))
        ):
            return None
        role = {"researcher": "owner", "reviewer": "advisor"}.get(g.get("role"))
        event = plan["event"]
        if (
            not role
            or not _value(role, value)
            or not c.q("SELECT 1 FROM events WHERE id=?", event)
            or c.q(
                "SELECT 1 FROM evidence WHERE event=? AND json_extract(data,'$.source_ref')='cache-move'",
                event,
            )
        ):
            return None
        rows = _rows(c, plan)
        if any(not _valid(row, plan, c) for row in rows):
            return None
        session = sha(g["session"])
        body = dict(
            plan,
            kind="cache-review",
            role=role,
            author=g["actor"],
            session=session,
            **value,
        )
        for row in rows:
            old = row["detail"]
            if old["role"] == role:
                return (
                    row if old == dict(body, at=old["at"]) and current() == g else None
                )
        at = now()
        if not obs._count(at):
            return None
        if role == "advisor":
            if len(rows) != 1:
                return None
            owner = rows[0]["detail"]
            if (
                owner["author"] == g["actor"]
                or owner["session"] == session
                or at < owner["at"]
            ):
                return None
        if current() != g:
            return None
        body["at"] = at
        proof = c.add_evidence(
            dict(
                event_id=event, source_ref="cache-contribution", excerpt=canonical(body)
            )
        )
        return c.record_signal(
            dict(event_id=event, kind=KIND, evidence_ids=[proof["id"]], detail=body)
        )


def opinion(c, *, current):
    """A visible vote needs its own live permission. A vote never authorizes moving."""
    g = deepcopy(current())
    if (
        not isinstance(g, dict)
        or g.get("canRead") is not True
        or not _plan(g.get("plan"))
    ):
        return None
    p = g["plan"]
    for row in _rows(c, p):
        if not _valid(row, p, c):
            return None
        b = row["detail"]
        if b["role"] == "advisor" and current() == g:
            return {k: b[k] for k in ("author", "vote", "reason")}
    return None


def _moved(g):
    if not (
        isinstance(g, dict)
        and _plan(g.get("plan"))
        and g.get("approved") is True
        and g.get("outcome") == "moved"
        and obs._receipt(g.get("receipt"), "moved")
    ):
        return False
    p, r = g["plan"], g["receipt"]
    return (
        g.get("event") == p["event"]
        and all(p[k] == r[k] for k in (*SCOPE, "revision"))
        and r["seq"] == p["seq"] + 1
    )


def record_move(c, *, current):
    """Import only an already committed C4 move. The returned proof ID feeds read_back."""
    with c.tx():
        g = deepcopy(current())
        if not _moved(g):
            return None
        event, r = g["event"], g["receipt"]
        if any(not _valid(row, g["plan"], c) for row in _rows(c, g["plan"])):
            return None
        if not c.q("SELECT 1 FROM events WHERE id=?", event):
            return None
        rows = c.data(
            "SELECT data FROM evidence WHERE event=? AND json_extract(data,'$.source_ref')='cache-move'",
            event,
        )
        if current() != g:
            return None
        text = canonical(r)
        if rows:
            return (
                rows[0]["id"]
                if len(rows) == 1 and rows[0]["revision"] == sha(text)
                else None
            )
        return c.add_evidence(
            dict(event_id=event, source_ref="cache-move", excerpt=text)
        )["id"]


def history(c, *, current):
    """Resolve current, permitted links for cache_assignment. Never reconstruct a missing claim."""
    g = deepcopy(current())
    if not _moved(g) or not assignment._ids(g.get("reuse")):
        return {}
    p, r = g["plan"], g["receipt"]
    results = c.data(
        """SELECT data FROM signals WHERE event=? AND json_extract(data,'$.kind')=?
                   AND json_extract(data,'$.ref_id')=?""",
        p["event"],
        obs.KIND,
        r["receipt"],
    )
    if len(results) != 1:
        return {}
    result = results[0]
    d = result.get("detail")
    ids = result.get("evidence_ids")
    if not (
        isinstance(d, dict)
        and d.get("complete") is True
        and assignment._ids(ids)
        and len(ids) == 2
        and obs._id(d.get("readBy"))
        and d["readBy"] == g.get("observer")
        and assignment._proof(c, p["event"], ids[1], obs.KIND, d)
        and assignment._proof(c, p["event"], ids[0], "cache-move", r)
    ):
        return {}
    recorded = datetime.fromisoformat(result["at"])
    if recorded.tzinfo is None:
        return {}
    links = {}
    rows = _rows(c, p)
    for row in rows:
        if not _valid(row, p, c):
            return {}
        b = row["detail"]
        if b["author"] == d["readBy"]:
            return {}
        if b["author"] not in g["reuse"] or b["at"] >= r["finishedAt"]:
            continue
        links[row["id"]] = dict(
            mac=p["mac"],
            kind=b["kind"],
            contribution=row["evidence_ids"][0],
            result=result["id"],
            recordedAt=round(recorded.timestamp() * 1000),
            body=b,
            receipt=r,
        )
    return links if current() == g else {}
