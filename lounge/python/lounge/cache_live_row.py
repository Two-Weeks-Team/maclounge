"""Read a pinned, successful local Swift row for observe_move and AssignmentParent.

current("live_row", "owner") must authenticate the same plan and unrevoked
original C4 approval, current read permission, aliases and independent reader.
read(pin, challenge) resolves only that prebound local mapping, synchronously.
Never accept a phone payload, cached response or latest matching offer.
"""

from uuid import uuid4

from .cache_observer import _count
from .cache_parent import _require


def live_row(parent, *, read, later=False):
    """Pass as a zero-argument callback inside the parent's existing hold boundary.

    No child request, execution, approval or new transaction. Invalid scope
    raises to abort even a surrounding write. The caller serializes revocation.

    The first reading (observe_move) keeps later=False: nothing may have been
    offered since the move. A following task citing the recorded experience
    passes later=True with a ledger-only read(), so newer offers are allowed
    but the row itself must still be the same successful, unreturned move.
    """
    _require(not parent.legacy_version_only)
    start = parent._live("live_row", "owner")
    _require(start["phase"] == "closed" and start["pending"] is False)
    close = parent._committed()
    plan, binding = close["plan"], close["binding"]
    grant, access = start["scope"]["closing"], start["row_access"]
    pin = dict(binding["phone_row"], closeID=close["id"])
    _require(
        access["canRead"] is True
        and access["approved"] is True
        and access["physical_id"] == start["header"]["physical_id"]
        and access["plan"] == plan
        and access["pin"] == pin
        and access["execution"] == grant["execution"]
        and access["observer"]
        not in {grant["actor"], *(w["actor_id"] for w in parent.scope["writers"].values())}
    )
    challenge = str(uuid4())
    reply = read(dict(pin), challenge)
    _require(isinstance(reply, dict) and reply["challenge"].lower() == challenge)
    row = reply["row"]
    _require(
        row["offer"].lower() == pin["offer"]
        and row["closeID"].lower() == pin["closeID"]
        and row["selection"] == pin["selection"]
        and row["index"] == pin["index"]
    )
    # v1 host stamps have whole-second precision. Do not infer subsecond order.
    _require(
        all(
            _count(reply[k])
            for k in ("proposedSeq", "proposedAt", "startedAt", "finishedAt", "seq", "through")
        )
        and 0 < plan["seq"] == reply["proposedSeq"]
        and plan["seq"] + 1 == reply["seq"]
        and (reply["seq"] <= reply["through"] if later else reply["seq"] == reply["through"])
        and reply["through"] < 2**63 - 1
        and reply["proposedAt"] <= close["closed_at_ms"] <= reply["startedAt"]
        and reply["startedAt"] < reply["finishedAt"] + 1000 <= start["now_ms"]
        and close["closed_at_ms"] < reply["finishedAt"]
        and reply["finishedAt"] % 1000 == reply["proposedAt"] % 1000 == 0
    )
    parent._check(start, "live_row")
    return dict(
        plan=plan,
        row=row,
        offer=pin["offer"],
        index=pin["index"],
        **{k: grant[k] for k in ("execution", "actor", "session")},
        **{k: access[k] for k in ("source", "destination", "observer", "approved", "canRead")},
        **{k: reply[k] for k in ("finishedAt", "seq", "through")},
    )
