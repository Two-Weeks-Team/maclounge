"""Read a committed C5 assignment, with or without a subsequent C4 move.

The local owner supplies the reauthorized following plan, current roles and
references, and its earlier ledger-only live_row(..., later=True) result.
Never call a child, infer grants, propose an assignment or take a new reading.
A recorded assignment is itself a proposal. Never infer a user decision from it.
"""

from dataclasses import asdict, dataclass
from datetime import datetime, timedelta, timezone
from uuid import UUID

from . import cache_assignment as assignment, cache_contribution as contributions
from .cache_metric_receipts import _same
from .cache_move_bridge import move_grant
from .cache_trial import require


@dataclass(frozen=True)
class Assignment:
    """Independently reauthorized original C5 event, signal and UTC millisecond."""

    signal: str
    event: str
    proposed_ms: int
    offer: str | None  # optional C4 association, never a decision


@dataclass(frozen=True)
class Citation:
    offer: str | None
    signal: str
    plan: dict
    roles: dict
    denied: list
    prior: dict | None  # live, ledger-only C5 mapping for the earlier task
    references: tuple[dict, ...]  # () means confirmed no permitted history


def _closed(book, scope, record, pin, plan):
    """The saved C4 attachment identifies a C5 close, never an assignment by time alone."""
    s = record["sample"]
    require(
        contributions._plan(plan)
        and plan["mac"] == scope.device
        and plan["registration"] == scope.registration
        and s["rows"] == 1
        and s["offer"] == pin["offer"]
        and type(pin["index"]) is int
        and pin["index"] == 0
        and plan["seq"] == record["proposed"]["seq"]
        and record["moved"]["seq"] == plan["seq"] + 1
    )
    (closed,) = contributions._rows(book, plan, contributions.CLOSED)
    proofs = contributions._proofs(book, plan, contributions._rows(book, plan))
    at = closed["detail"]["closedAt"]
    require(
        contributions._matches(closed, plan, proofs)
        and closed["id"] == str(UUID(pin["closeID"]))
        and _same(
            closed["detail"]["phoneRow"],
            dict(offer=pin["offer"].lower(), selection=pin["selection"], index=0),
        )
        and record["proposed"]["at"] * 1000 <= at < record["moved"]["at"] * 1000
    )
    return closed


def _history(book, live, records, pins, citation, auth):
    h = citation.prior
    if h is None:
        require(citation.references == ())
        return {}
    key = h["row"]["offer"].upper()
    row = records[key]
    pin = pins[key]
    _closed(book, live.scope, row, pin, h["plan"])
    require(
        key != citation.offer
        and h["through"] == live.through
        and row["sample"]["interrupted"] is False
        and row["unresolved"] is False
        and not row.get("restored")
        and not row.get("empty")
        and row["moved"]["at"] * 1000 == h["finishedAt"]
        and row["moved"]["seq"] == h["seq"]
        and h["finishedAt"] < auth.proposed_ms
        and (citation.offer is None or h["seq"] < citation.plan["seq"])
        and row["sample"]["allocatedBytes"] == h["row"]["movedBytes"]
        and _same({k: h["row"][k] for k in pin}, pin)
    )
    grant = move_grant(book, current=lambda: h, later=True)
    require(grant and isinstance(citation.references, tuple))
    if not citation.references:
        return {}
    proof = {r["ml_evidence_id"]: r for r in citation.references}
    require(len(proof) == len(citation.references))
    history = contributions.history(
        book, current=lambda: dict(grant, reuse=[r["author"] for r in proof.values()])
    )
    require({link["contribution"] for link in history.values()} == proof.keys())
    for link in history.values():
        ref = proof[link["contribution"]]
        b = link["body"]
        require(
            book.q(
                "SELECT 1 FROM signals a JOIN signals b ON a.rowid<b.rowid "
                "WHERE a.id=? AND b.id=? AND a.event=? AND b.event=?",
                link["result"],
                auth.signal,
                h["plan"]["event"],
                auth.event,
            )
            and ref["event"] == b["event"] == h["plan"]["event"]
            and ref["author"] == b["author"]
            and ref["role"] == {"owner": "researcher", "advisor": "reviewer"}[b["role"]]
        )
    return history


def _read(book, live, records, pins, c, auth, as_of):
    plan = c.plan
    fields = ("event", "registration", "mac", "task", "revision")
    proposed = auth.proposed_ms
    require(
        auth.offer == c.offer
        and auth.event == plan["event"]
        and plan["mac"] == live.scope.device
        and plan["registration"] == live.scope.registration
        and book.q("SELECT 1 FROM events WHERE id=?", auth.event)
    )
    closed = None
    if c.offer is None:
        # C5 has its own immutable task, publication time and assignment ID.
        # There need not have been a move or even an answer on the phone.
        require(set(plan) == set(fields))
    else:
        r = records[c.offer]
        closed = _closed(book, live.scope, r, pins[c.offer], plan)
        require(
            r["proposed"]["at"] == proposed // 1000
            and book.q(
                "SELECT 1 FROM signals a JOIN signals b ON a.event=b.event "
                "WHERE a.id=? AND b.id=? AND b.event=? AND a.rowid<b.rowid",
                c.signal,
                closed["id"],
                auth.event,
            )
        )
    request = dict(
        **{k: plan[k] for k in fields},
        kind="cache-review",
        at=proposed,
        roles=c.roles,
        denied=c.denied,
        history=_history(book, live, records, pins, c, auth),
    )
    # record=False rechecks both actual roles, the prior contributions and
    # measurement IDs against the immutable assignment. It cannot write one.
    signal = assignment._resolve(book, lambda: request, record=False)
    require(
        signal
        and signal["id"] == c.signal
        and signal["ref_id"] == plan["task"]
        and type(signal["detail"]["at"]) is int
        and signal["detail"]["at"] == proposed
    )
    stamp = datetime.fromisoformat(signal["at"])
    require(stamp.tzinfo is not None and stamp.microsecond % 1000 == 0)
    recorded = (stamp - datetime(1970, 1, 1, tzinfo=timezone.utc)) // timedelta(
        milliseconds=1
    )
    require(
        proposed <= recorded <= as_of * 1000
        and (closed is None or recorded <= closed["detail"]["closedAt"])
    )
    actual = signal["detail"]["proposalsUsingExperience"]
    require(type(actual) is int and actual in (0, 1))
    return actual


def counts(book, live, src, records, start, end, as_of):
    """A proposal counts once, regardless of how many contributors were cited."""
    pins = {}
    for item in src.batch["plans"] if src.batch is not None else ():
        require(set(item) == {"offer", "index", "selection", "closeID"})
        require(_same(pins.setdefault(item["offer"], item), item))
    matched = {}
    used = set()
    bindings = {a.signal: a for a in live.assignments}
    require(isinstance(src.citations, tuple))
    for c in src.citations:
        require(type(c) is Citation and c.signal in bindings)
        if c.offer is not None:
            used.add(c.offer)
        if c.prior is not None:
            used.add(c.prior["row"]["offer"].upper())
        if c.signal in matched:
            require(_same(asdict(matched[c.signal][0]), asdict(c)))
            continue
        value = _read(book, live, records, pins, c, bindings[c.signal], as_of)
        matched[c.signal] = (c, value)
    require(used == pins.keys() and matched.keys() == bindings.keys())
    chosen = [
        value
        for key, (_, value) in matched.items()
        if start * 1000 <= bindings[key].proposed_ms < end * 1000
    ]
    return (len(chosen), sum(chosen)) if chosen else None
