"""Adapt a local CacheMoveBridge row for cache_contribution.record_move.

current() must revalidate the pre-move binding of the closed plan to offer/index,
executor session, registration and local aliases, the completion watermark and
both grants. Supply a fresh Swift row or None on change. Never take this host
snapshot from the phone. A projection is neither permission nor a read-back.
"""

from copy import deepcopy
from uuid import UUID

from cottage.core import sha

from . import cache_contribution as cc
from . import cache_observer as obs

_COUNTS = ("movedBytes", "beforeBytes", "afterBytes")


def _alias(value):
    return (
        obs._id(value)
        and value.isprintable()
        and "/" not in value
        and "\\" not in value
    )


def committed_row(c, *, current):
    """Read a committed close for a still-pending offer. Never write or authorize.
    Use the same trusted closing snapshot as close_plan. Return None on withdrawal.
    """
    with c.tx():
        if c.depth != 1:  # A nested close may still roll back.
            return None
        g = deepcopy(current())
        binding = cc._binding(g)
        if not binding or "phoneRow" not in binding:
            return None
        p = g["plan"]
        marks = cc._rows(c, p, cc.CLOSED, g["execution"])
        if (
            len(marks) != 1
            or not cc._same(
                marks[0], p, binding, g["execution"], cc._proofs(c, p, cc._rows(c, p))
            )
            or c.q(
                "SELECT 1 FROM evidence WHERE event=? AND json_extract(data,'$.source_ref')='cache-move'",
                p["event"],
            )
            or current() != g
        ):
            return None
        return dict(binding["phoneRow"], closeID=marks[0]["id"])


def move_grant(c, *, current, later=False):
    """Use as record_move's live callback. Recheck separately for read_back.

    later=True only when a following task cites an already recorded reading:
    newer offers may have taken later numbers. Never for importing or reading.
    """
    h = deepcopy(current())
    if (
        not isinstance(h, dict)
        or h.get("canRead") is not True
        or h.get("approved") is not True
        or not cc._plan(h.get("plan"))
    ):
        return None
    p, row = h["plan"], h.get("row")
    if (
        not isinstance(row, dict)
        or set(row) != {"closeID", "offer", "index", "selection", *_COUNTS}
        or not all(obs._count(row[k]) for k in ("index", *_COUNTS))
        or not all(
            obs._count(h.get(k)) for k in ("index", "seq", "through", "finishedAt")
        )
        or (h["through"] < h["seq"] if later else h["through"] != h["seq"])
        or row["index"] != h["index"]
        or not obs._id(row["offer"])
        or not obs._id(h.get("offer"))
        or row["offer"].lower() != h["offer"].lower()
        or not obs._id(row["closeID"])
        or not all(_alias(p[k]) for k in cc.SCOPE)
        or not all(
            _alias(h.get(k))
            for k in ("actor", "execution", "source", "destination", "observer")
        )
    ):
        return None
    try:
        offer = str(UUID(row["offer"]))
        close_id = str(UUID(row["closeID"]))
    except ValueError:
        return None
    # The committed close, not a caller-supplied event ID alone, names the execution.
    marks = cc._rows(c, p, cc.CLOSED, h["execution"])
    if (
        len(marks) != 1
        or marks[0]["id"] != close_id
        or marks[0]["detail"].get("phoneRow")
        != dict(offer=offer, index=row["index"], selection=row["selection"])
        or not obs._id(h.get("session"))
        or marks[0]["detail"].get("session") != sha(h["session"])
    ):
        return None
    receipt = {
        **{k: p[k] for k in (*cc.SCOPE, "revision")},
        **{
            k: h[k]
            for k in (
                "actor",
                "execution",
                "source",
                "destination",
                "seq",
                "finishedAt",
            )
        },
        **{k: row[k] for k in _COUNTS},
        "receipt": f"{offer}:{row['index']}",
        "emptied": False,
    }
    grant = dict(
        plan=p,
        event=p["event"],
        approved=h["approved"],
        outcome="moved",
        receipt=receipt,
        observer=h["observer"],
        through=h["through"],
    )
    if cc._moved(grant) and cc._closed_move(c, p, receipt):
        return grant
    return None
