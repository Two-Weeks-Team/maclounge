"""Trusted, local C5 inputs. One event per plan. No decision, execution or filesystem access.

current() must revalidate the exact plan and grant on every call, including
the authenticated agent, session and read/propose purpose when contributing.
seenBasis must attest that this author saw this exact basis. The host must
commit close_plan before execution. It never grants or starts a move.
All host times are UTC milliseconds.
Use opaque aliases for scope, session and source, never paths or credentials.
"""

from copy import deepcopy
from datetime import datetime
from uuid import UUID

from cottage.core import canonical, scrub, sha
from . import cache_assignment as assignment
from . import cache_observer as obs

KIND = "cache_contribution"
CLOSED = "cache_plan_closed"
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


def _rows(c, p, kind=KIND, execution=None):
    # A replay must not claim a second event for this task or this Mac execution.
    return c.data(
        """SELECT data FROM signals WHERE json_extract(data,'$.kind')=?
           AND (event=? OR (json_extract(data,'$.detail.mac')=? AND (
               json_extract(data,'$.ref_id')=? OR
               (json_extract(data,'$.detail.registration')=?
                AND json_extract(data,'$.detail.task')=?
                AND json_extract(data,'$.detail.revision')=?))))""",
        kind,
        p["event"],
        p["mac"],
        execution,
        p["registration"],
        p["task"],
        p["revision"],
    )


def _valid(row, p, c):
    ids = row.get("evidence_ids")
    b = row.get("detail")
    return (
        assignment._ids(ids)
        and len(ids) == 1
        and isinstance(b, dict)
        and b.get("seenBasis") == p["basis"]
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


def _proofs(c, p, rows):
    if any(not _valid(row, p, c) for row in rows):
        return None
    return sorted(row["evidence_ids"][0] for row in rows)


def _matches(mark, p, ids):
    d = mark.get("detail")
    return (
        isinstance(d, dict)
        and mark.get("event_id") == p["event"]
        and ids is not None
        and mark.get("evidence_ids") == ids
        and all(d.get(k) == v for k, v in p.items())
        and obs._id(mark.get("ref_id"))
        and obs._id(d.get("executor"))
        and obs._id(d.get("session"))
        and obs._count(d.get("closedAt"))
    )


def _binding(g):
    """Only a trusted local executor may supply the pending offer's exact row."""
    if not (
        isinstance(g, dict)
        and _plan(g.get("plan"))
        and g.get("allowed") is True
        and g.get("phase") == "closing"
        and g.get("role") == "executor"
        and all(obs._id(g.get(k)) for k in ("execution", "actor", "session"))
    ):
        return None
    binding = dict(g["plan"], executor=g["actor"], session=sha(g["session"]))
    if "phoneRow" in g:
        row = g["phoneRow"]
        if not (
            isinstance(row, dict)
            and set(row) == {"offer", "index", "selection"}
            and obs._count(row["index"])
            and obs._id(row["offer"])
            and isinstance(row["selection"], str)
            and len(row["selection"]) == 64
            and all(ch in "0123456789abcdef" for ch in row["selection"])
        ):
            return None
        try:
            offer = UUID(row["offer"])
        except ValueError:
            return None
        if not offer.int or str(offer) != row["offer"].lower():
            return None
        binding["phoneRow"] = dict(row, offer=str(offer))
    return binding


def _same(mark, p, binding, execution, ids):
    return (
        _matches(mark, p, ids)
        and mark["ref_id"] == execution
        and mark["detail"] == dict(binding, closedAt=mark["detail"]["closedAt"])
    )


def close_plan(c, *, current, now):
    """Freeze the exact contributors before the host starts an execution.
    The returned signal ID acknowledges a ledger write only, never permission to act.
    """
    with c.tx():
        g = deepcopy(current())
        binding = _binding(g)
        if binding is None:
            return None
        p, execution = g["plan"], g["execution"]
        at = now()
        # Resolve the frozen set after the final host callback, under the same Core lock.
        if current() != g:
            return None
        rows = _rows(c, p)
        ids = _proofs(c, p, rows)
        if ids is None or not c.q("SELECT 1 FROM events WHERE id=?", p["event"]):
            return None
        existing = _rows(c, p, CLOSED, execution)
        if existing:
            prior = existing[0]
            if len(existing) == 1 and _same(prior, p, binding, execution, ids):
                return prior["id"]
            return None
        # Serialize uniqueness with the close itself. A retry cannot add a
        # phone row to an older generic close or transfer an offer to another event.
        if "phoneRow" in binding and c.q(
            "SELECT 1 FROM signals WHERE json_extract(data,'$.kind')=? "
            "AND json_extract(data,'$.detail.phoneRow.offer')=?",
            CLOSED,
            binding["phoneRow"]["offer"],
        ):
            return None
        if (
            not obs._count(at)
            or any(row["detail"]["at"] > at for row in rows)
            or c.q(
                "SELECT 1 FROM evidence WHERE event=? AND json_extract(data,'$.source_ref')='cache-move'",
                p["event"],
            )
        ):
            return None
        return c.record_signal(
            dict(
                event_id=p["event"],
                kind=CLOSED,
                ref_id=execution,
                evidence_ids=ids,
                detail=dict(binding, closedAt=at),
            )
        )["id"]


def _closed_move(c, p, r):
    rows = _rows(c, p, CLOSED, r["execution"])
    if len(rows) != 1:
        return False
    mark = rows[0]
    if not _matches(mark, p, _proofs(c, p, _rows(c, p))):
        return False
    if "phoneRow" in mark["detail"]:
        phone = mark["detail"]["phoneRow"]
        if (
            not isinstance(phone, dict)
            or r["receipt"] != f"{phone.get('offer')}:{phone.get('index')}"
        ):
            return False
    return (
        mark["ref_id"] == r["execution"]
        and mark["detail"]["executor"] == r["actor"]
        and mark["detail"]["closedAt"] <= r["finishedAt"]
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
            and g.get("seenBasis") == plan["basis"]
            and obs._id(g.get("role"))
            and obs._id(g.get("actor"))
            and obs._id(g.get("session"))
        ):
            return None
        role = {"researcher": "owner", "reviewer": "advisor"}.get(g.get("role"))
        event = plan["event"]
        if (
            not role
            or _rows(c, plan, CLOSED)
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
            seenBasis=g["seenBasis"],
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
        if current() != g or _rows(c, plan, CLOSED) or _rows(c, plan) != rows:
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
    rows = _rows(c, p)
    ids = _proofs(c, p, rows)
    closed = _rows(c, p, CLOSED)
    if ids is None or (
        closed and (len(closed) != 1 or not _matches(closed[0], p, ids))
    ):
        return None
    for row in rows:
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
        if not _closed_move(c, g["plan"], r):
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
    if not _closed_move(c, p, r):
        return {}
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
