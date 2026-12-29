"""Independent cache read-back. Local host inputs only, never a phone-supplied grant.

current() returns None unless this exact C4 move is still readable and latest.
It provides the committed receipt, its event and evidence, authenticated observer
and contiguous device watermark. Locations and registration are opaque aliases.
The observer exposes only fingerprint(alias) and free_bytes(volume) on that Mac.
"""

from copy import deepcopy

from cottage.core import canonical, sha


KIND = "cache_readback"
FIELDS = (
    "registration",
    "mac",
    "volume",
    "task",
    "execution",
    "receipt",
    "target",
    "fingerprint",
)


def _id(value):
    return isinstance(value, str) and bool(value.strip())


def _count(value):
    return type(value) is int and 0 <= value < 2**63


def _receipt(r, outcome):
    if not isinstance(r, dict):
        return False
    if not all(_id(r.get(k)) for k in (*FIELDS, "source", "destination", "actor")):
        return False
    if not all(
        _count(r.get(k)) for k in ("revision", "seq", "finishedAt", "movedBytes")
    ):
        return False
    # No proof on an uncommitted claim, a keep, or an ambiguous recovery.
    if outcome == "partial":
        if not all(
            isinstance(r.get(k), list) for k in ("planned", "unrestored", "failed")
        ):
            return False
        if (
            r["target"] not in r["planned"]
            or r["target"] not in r["unrestored"]
            or r["target"] in r["failed"]
        ):
            return False
    elif outcome != "moved" or any(k in r for k in ("planned", "unrestored", "failed")):
        return False
    return (
        r["revision"] > 0
        and r["source"] != r["destination"]
        and r["fingerprint"] != "absent"
        and r.get("emptied") is False
        and (r.get("beforeBytes") is None or _count(r["beforeBytes"]))
    )


def _scope(grant, request, observer):
    if (
        observer is None
        or not isinstance(grant, dict)
        or grant.get("approved") is not True
    ):
        return False
    r = grant.get("receipt")
    if not _receipt(r, grant.get("outcome")) or not isinstance(request, dict):
        return False
    if not all(_id(grant.get(k)) for k in ("event", "evidence", "observer")):
        return False
    ref = {k: r[k] for k in (*FIELDS, "revision")}
    return (
        getattr(observer, "mac", None) == r["mac"]
        and getattr(observer, "actor", None) == grant["observer"] != r["actor"]
        and _count(grant.get("through"))
        and grant["through"] == r["seq"]
        and _count(request.get("seq"))
        and request["seq"] == r["seq"] + 1
        and isinstance(request.get("ref"), dict)
        and _count(request["ref"].get("revision"))
        and request == dict(ref=ref, lookup=r["receipt"], seq=request["seq"])
    )


def _pending(c, grant):
    r = grant["receipt"]
    # Even a different executor cannot make a contributor an independent observer.
    if c.q(
        """SELECT 1 FROM signals WHERE event=? AND json_extract(data,'$.kind')='cache_contribution'
           AND json_extract(data,'$.detail.author')=? LIMIT 1""",
        grant["event"],
        grant["observer"],
    ):
        return False
    # Event membership alone cannot distinguish two executions of the same task.
    proof = c.data(
        "SELECT data FROM evidence WHERE event=? AND id=?",
        grant["event"],
        grant["evidence"],
    )
    if (
        not proof
        or proof[0].get("source_ref") != "cache-move"
        or proof[0].get("revision") != sha(canonical(r))
    ):
        return False
    return not c.q(
        """SELECT 1 FROM signals WHERE json_extract(data,'$.kind')=?
           AND json_extract(data,'$.detail.ref.mac')=?
           AND (json_extract(data,'$.detail.seq')>=? OR json_extract(data,'$.ref_id')=?
                OR json_extract(data,'$.detail.ref.execution')=?) LIMIT 1""",
        KIND,
        r["mac"],
        r["seq"] + 1,
        r["receipt"],
        r["execution"],
    )


def _state(r, source, destination):
    if "unrestored" in r:
        return "partial"
    if source == "absent" and destination == r["fingerprint"]:
        return "moved"
    if source == r["fingerprint"] and destination == "absent":
        return "restored"
    if source == destination == "absent":
        return "missing"
    if source not in ("absent", r["fingerprint"]) and destination == r["fingerprint"]:
        return "occupied-unknown-origin"
    return "mismatch"


def read_back(c, request, *, observer, current, now):
    """Record one fresh reading or return None. now() uses the same Mac UTC ticks as finishedAt."""
    grant = deepcopy(current())
    if not _scope(grant, request, observer) or not _pending(c, grant):
        return None
    r = grant["receipt"]

    def allowed():
        live = current()
        return live == grant and _scope(live, request, observer)

    # No I/O on the filesystem while holding the ledger write lock.
    start = now()
    if not _count(start) or start <= r["finishedAt"] or not allowed():
        return None
    source = observer.fingerprint(r["source"])
    if not _id(source) or not allowed():
        return None
    destination = observer.fingerprint(r["destination"])
    if not _id(destination) or not allowed():
        return None
    free = observer.free_bytes(r["volume"])
    measured = now()
    if (
        not _count(measured)
        or measured < start
        or (free is not None and not _count(free))
    ):
        return None
    state = _state(r, source, destination)
    before = r.get("beforeBytes")
    detail = dict(
        ref={k: r[k] for k in (*FIELDS, "revision")},
        seq=r["seq"] + 1,
        readBy=grant["observer"],
        measuredAt=measured,
        sourceFingerprint=source,
        destinationFingerprint=destination,
        state=state,
        beforeBytes=before,
        freeBytes=free,
        deltaBytes=free - before if None not in (free, before) else None,
        creditedBytes=0,  # A move alone did not empty the trash.
        complete=state == "moved" and None not in (free, before),
    )
    with c.tx():
        if not allowed() or not _pending(c, grant):
            return None
        event = grant["event"]
        evidence = c.add_evidence(
            dict(event_id=event, source_ref=KIND, excerpt=canonical(detail))
        )
        return c.record_signal(
            dict(
                kind=KIND,
                event_id=event,
                ref_id=r["receipt"],
                evidence_ids=[grant["evidence"], evidence["id"]],
                detail=detail,
            )
        )
