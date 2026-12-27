"""Local cache-review proposals. Never dispatch, grant permissions or approve work.

current() is the trusted host's current snapshot for one proposal. Its role
lists contain eligible agent IDs on this Mac. Its history contains only links
the host may still use, with original bodies for checking ledger revisions.
Model names are never principals. A missing snapshot means no authority.
"""

import json
from copy import deepcopy

from cottage.core import canonical, sha
from . import cache_observer as obs

KIND = "cache_assignment"
ROLES = ("owner", "advisor")
SCOPE = ("registration", "mac", "task", "revision", "kind")


def _ids(values):
    return isinstance(values, list) and all(map(obs._id, values))


def _valid(p):
    return (
        isinstance(p, dict)
        and p.get("kind") == "cache-review"
        and all(obs._id(p.get(k)) for k in ("event", "mac", "registration", "task"))
        and obs._count(p.get("revision"))
        and p["revision"] > 0
        and obs._count(p.get("at"))
        and isinstance(p.get("roles"), dict)
        and all(_ids(p["roles"].get(role)) for role in ROLES)
        and _ids(p.get("denied"))
        and isinstance(p.get("history"), dict)
    )


def _proof(c, event, key, source, body, *, before=None):
    # Local insertion order rejects backfills. Measurement time is checked independently.
    sql = "SELECT data FROM evidence WHERE event=? AND id=?"
    args = [event, key]
    if before is not None:
        sql += " AND rowid < (SELECT rowid FROM evidence WHERE event=? AND id=?)"
        args.extend((event, before))
    rows = c.data(sql, *args)
    return (
        rows
        and rows[0].get("source_ref") == source
        and rows[0].get("revision") == sha(canonical(body))
    )


def _match(c, p, h, role, eligible):
    if (
        not isinstance(h, dict)
        or h.get("mac") != p["mac"]
        or h.get("kind") != p["kind"]
    ):
        return None
    b, r = h.get("body"), h.get("receipt")
    if not isinstance(b, dict) or not isinstance(r, dict):
        return None
    author = b.get("author")
    if not (
        b.get("role") == role
        and obs._id(author)
        and author in eligible
        and b.get("kind") == p["kind"]
        and b.get("task") != p["task"]
        and obs._count(b.get("revision"))
        and b.get("registration") == p["registration"]
        and b.get("mac") == p["mac"]
        and all(
            b.get(k) == r.get(k)
            for k in ("registration", "mac", "task", "revision", "target")
        )
        and obs._id(h.get("contribution"))
        and obs._id(h.get("result"))
        and all(
            obs._count(t)
            for t in (b.get("at"), r.get("finishedAt"), h.get("recordedAt"))
        )
    ):
        return None
    return _basis(c, h, author, b, r, p["at"])


def _basis(c, h, author, b, r, proposed_at):
    """Reopen the exact observer signal and all three local evidence records."""
    role = b["role"]
    rows = c.q(
        "SELECT event,data FROM signals WHERE id=? AND json_extract(data,'$.kind')=?",
        h["result"],
        obs.KIND,
    )
    if not rows:
        return None
    event, raw = rows[0]
    signal = json.loads(raw)
    d = signal.get("detail")
    ids = signal.get("evidence_ids")
    if not (
        isinstance(d, dict)
        and _ids(ids)
        and len(ids) == 2
        and signal.get("id") == h["result"]
        and signal.get("event_id") == event
        and signal.get("ref_id") == r.get("receipt")
        and all(k in r for k in (*obs.FIELDS, "revision"))
        and d.get("ref") == {k: r[k] for k in (*obs.FIELDS, "revision")}
        and d.get("complete") is True
        and d.get("state") == "moved"
        and obs._id(d.get("readBy"))
        and d["readBy"] not in (author, r.get("actor"))
        and obs._count(d.get("freeBytes"))
        and obs._count(r.get("seq"))
        and d.get("seq") == r["seq"] + 1
        and obs._count(d.get("measuredAt"))
        and b["at"] < r["finishedAt"] < d["measuredAt"] <= h["recordedAt"] < proposed_at
        and _proof(c, event, h["contribution"], "cache-contribution", b, before=ids[1])
        and _proof(c, event, ids[0], "cache-move", r)
        and _proof(c, event, ids[1], obs.KIND, d)
    ):
        return None

    basis = dict(
        selected=author,
        task=b["task"],
        revision=b["revision"],
        recordedAt=h["recordedAt"],
        contribution=h["contribution"],
        result=h["result"],
        seq=d["seq"],
        measuredAt=d["measuredAt"],
        readBy=d["readBy"],
    )
    if role == "owner" and obs._count(b.get("forecastBytes")):
        return dict(
            **basis,
            reason="forecast_compared",
            forecastBytes=b["forecastBytes"],
            freeBytes=d["freeBytes"],
            errorBytes=d["freeBytes"] - b["forecastBytes"],
        )
    if (
        role == "advisor"
        and b.get("vote") in ("agree", "disagree")
        and b.get("prediction") == d["state"]
    ):
        return dict(
            **basis,
            reason="review_matched",
            prediction=b["prediction"],
            actual=d["state"],
            vote=b["vote"],
        )
    return None


def _choose(c, p, role):
    eligible = p["roles"][role] - p["denied"]
    by_agent = {}
    for key, h in p["history"].items():
        if not obs._id(key):
            continue
        basis = _match(c, p, h, role, eligible)
        if basis:
            by_agent.setdefault(basis["selected"], []).append(dict(**basis, cite=key))
    if not by_agent:
        return dict(
            selected=None,
            cite=None,
            reason="no_relevant_experience",
            hold="no_default" if eligible else "no_eligible_agent",
        )
    if len(by_agent) > 1:
        return dict(
            selected=None, cite=None, reason="no_tie_policy", hold="multiple_candidates"
        )
    # Only one agent qualifies. Choose which of their own sources to cite, never rank agents.
    return max(
        next(iter(by_agent.values())), key=lambda b: (b["measuredAt"], b["cite"])
    )


def _snapshot(current):
    snapshot = current()
    if not _valid(snapshot):
        return None
    p = deepcopy({k: v for k, v in snapshot.items() if k != "models"})
    p["roles"] = {role: set(p["roles"][role]) for role in ROLES}
    p["denied"] = set(p["denied"])
    return p


def _resolve(c, current, *, record):
    with c.tx():
        p = _snapshot(current)
        if p is None:
            return None
        detail = {k: p[k] for k in (*SCOPE, "at")}
        detail["excluded"] = sorted(p["denied"])
        for role in ROLES:
            detail[role] = _choose(c, p, role)
        if (
            detail["owner"]["selected"]
            and detail["owner"]["selected"] == detail["advisor"]["selected"]
        ):
            detail["advisor"] = dict(
                selected=None, cite=None, reason="independent_review", hold="same_agent"
            )
        detail["proposalsUsingExperience"] = int(any(detail[k]["cite"] for k in ROLES))
        prior = c.data(
            """SELECT data FROM signals WHERE json_extract(data,'$.kind')=?
                       AND (event=? OR (json_extract(data,'$.detail.mac')=?
                       AND json_extract(data,'$.detail.registration')=?
                       AND json_extract(data,'$.detail.task')=? AND json_extract(data,'$.detail.revision')=?))""",
            KIND,
            p["event"],
            p["mac"],
            p["registration"],
            p["task"],
            p["revision"],
        )
        if _snapshot(current) != p:
            return None
        if prior:
            old = prior[0]
            return (
                old
                if len(prior) == 1
                and old["event_id"] == p["event"]
                and old["detail"] == detail
                else None
            )
        if not record:
            return None
        return c.record_signal(
            dict(kind=KIND, event_id=p["event"], ref_id=p["task"], detail=detail)
        )


def propose(c, *, current):
    """One signal per proposal. A stale or conflicting replay cannot reveal the old selection."""
    return _resolve(c, current, record=True)


def recipients(c, proposal_id, *, current):
    """Resolve the exact recorded selection again under current grants. Never create or send a task."""
    signal = _resolve(c, current, record=False)
    if signal is None or signal["id"] != proposal_id:
        return None
    return {
        role: signal["detail"][role]["selected"]
        for role in ROLES
        if signal["detail"][role]["selected"]
    }
