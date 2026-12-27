"""What the iPhone may be told about the agents' part in one cache offer. Read-only.

Built only from this Mac's committed ledger rows: the two recorded opinions,
the separate reader's reading of a really moved row, and the following task's
recorded selection. The moved amount comes from a fresh ledger-only C4 row
(live_row with later=True): stored evidence text may be redacted and is never
parsed back. Nothing here approves, moves, reads a volume or asks a child. A
missing or doubtful row is left out, never filled in. The result matches
MacLoungeKit.CacheTeamNote and holds agent names only.
"""

from uuid import UUID

from . import cache_assignment as ca, cache_contribution as cc
from .cache_move_bridge import move_grant
from . import cache_observer as obs

_ROLE = {"owner": "researcher", "advisor": "reviewer"}
_REASON = {
    "forecast_compared": "forecastCompared",
    "review_matched": "reviewMatched",
    "no_relevant_experience": "noExperience",
}


def _answered(parent, part, consultation, reads, body):
    """The reviewer answered the researcher's own request about the same two reads."""
    w = parent.scope["writers"]
    if not (
        part["role"] == "reviewer"
        and isinstance(consultation, dict)
        and isinstance(reads, dict)
        and consultation.get("stage") == "replied"
        and isinstance(consultation.get("receipt"), dict)
    ):
        return None
    receipt = consultation["receipt"]
    if (
        all(type(reads.get(k)) is int and reads[k] > 0 for k in ("researcher", "reviewer"))
        and reads["researcher"] != reads["reviewer"]
        and type(receipt.get("id")) is int
        and receipt["id"] > 0
        and consultation.get("value")
        == {k: body[k] for k in ("vote", "reason", "prediction") if k in body}
        and receipt.get("research_read_id") == reads["researcher"]
        and receipt.get("review_read_id") == reads.get("reviewer")
        and part["agent"] == w["reviewer"]["actor_id"]
    ):
        return w["researcher"]["actor_id"]
    return None


def _reading(c, p, row):
    if not isinstance(row, dict) or not isinstance(row.get("row"), dict):
        return None
    try:
        receipt = f"{UUID(row['offer'])}:{row['index']}"
    except (KeyError, TypeError, ValueError):
        return None
    moved = row["row"].get("movedBytes")
    rows = c.data(
        """SELECT data FROM signals WHERE event=? AND json_extract(data,'$.kind')=?
                   AND json_extract(data,'$.ref_id')=?""",
        p["event"],
        obs.KIND,
        receipt,
    )
    if len(rows) != 1 or not obs._count(moved) or row.get("plan") != p:
        return None
    grant = move_grant(c, current=lambda: row, later=True)
    if not grant or grant["plan"] != p:
        return None
    d, ids = rows[0].get("detail"), rows[0].get("evidence_ids")
    # Only a complete reading of a really moved row. Partial, put back or unknown is never shown as one.
    if not (
        isinstance(d, dict)
        and d.get("complete") is True
        and d.get("state") == "moved"
        and isinstance(ids, list)
        and len(ids) == 2
        and d.get("readBy") == grant["observer"]
        and d.get("ref") == {k: grant["receipt"][k] for k in (*obs.FIELDS, "revision")}
        and ca._proof(c, p["event"], ids[0], "cache-move", grant["receipt"])
        and ca._proof(c, p["event"], ids[1], obs.KIND, d)
        and obs._count(d.get("freeBytes"))
        and obs._count(d.get("beforeBytes"))
        and type(d.get("deltaBytes")) is int
        and d["deltaBytes"] == d["freeBytes"] - d["beforeBytes"]
        and obs._count(d.get("creditedBytes"))
        and obs._id(d.get("readBy"))
        and d.get("seq") == row.get("seq", -1) + 1
    ):
        return None
    return dict(
        agent=d["readBy"],
        movedBytes=moved,
        freeBytes=d["freeBytes"],
        changeBytes=d["deltaBytes"],
        creditedBytes=d["creditedBytes"],
    )


def _pick(detail):
    if not isinstance(detail, dict):
        return None
    reason = _REASON.get(detail.get("reason"), "held")
    agent = detail.get("selected") if reason in ("forecastCompared", "reviewMatched") else None
    if reason in ("forecastCompared", "reviewMatched") and not obs._id(agent):
        return None
    pick = dict(agent=agent, reason=reason)
    if reason == "forecastCompared" and isinstance(detail.get("errorBytes"), int):
        pick["errorBytes"] = detail["errorBytes"]
    return pick


def explain(parent, *, row=None, assignment=None, consultation=None, reads=None):
    """parent: the CacheParent of the original offer. row: a fresh ledger-only
    live_row(parent, read=..., later=True) result, or None when it holds.

    assignment: the following task's recorded signal from AssignmentParent, or None
    when it held. consultation/reads: the reviewer's actual reply and the two read
    receipts the host committed; without both, opinions stay independent.
    """
    c, p = parent.book, parent.scope["target"]["plan"]
    parts = []
    for mark in cc._rows(c, p):
        if not cc._valid(mark, p, c):
            return None
        b = mark["detail"]
        role = _ROLE.get(b.get("role"))
        if role is None:
            return None
        part = dict(agent=b["author"], role=role)
        for key in ("forecastBytes", "vote", "prediction"):
            if key in b:
                part[key] = b[key]
        part["answered"] = _answered(parent, part, consultation, reads, b)
        if part["answered"] is None:
            del part["answered"]
        parts.append(part)
    parts.sort(key=lambda part: part["role"])
    detail = assignment.get("detail") if isinstance(assignment, dict) else None
    return dict(
        parts=parts,
        reading=_reading(c, p, row),
        owner=_pick(detail.get("owner")) if detail else None,
        advisor=_pick(detail.get("advisor")) if detail else None,
    )
