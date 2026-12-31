"""Join trusted, local C4 projections to the same whole moves supplied by C7.
No authorization is derived from a receipt. The host must revalidate all
original bindings and read grants on each current() call. Never accept phone
payloads here. A missing or conflicting snapshot cannot authorize a report.
"""

from copy import deepcopy
from dataclasses import asdict, dataclass
import json
import math

from . import team_rollup


@dataclass(frozen=True)
class Origin:
    device: str
    registration: str
    record: dict  # CacheMetricReceipt from the original authenticated ledger


@dataclass(frozen=True)
class Decision:
    """Independent authenticated D3 evidence including the confirmed completion.
    Times must match the original seconds (including fractions). Both sequence
    numbers must be attested on the same device timeline as the C4 host stamps.
    """

    device: str
    registration: str
    phone: str
    offer: str
    selection: int
    move_seq: int
    index: int
    volume: str
    decision: str
    operation: str
    approved: bool
    decided_at: float
    decision_seq: int
    completed_at: float
    completion_seq: int


@dataclass(frozen=True)
class Feed:
    device: str
    registration: str
    phone: str
    receipts: tuple[Origin, ...]
    decisions: tuple[Decision, ...]
    events: tuple[dict, ...] = ()  # optional cache_followup.resume events only


def _require(ok):
    if not ok:
        raise ValueError("ambiguous receipt")


def _same(a, b):
    return json.dumps(a, sort_keys=True, allow_nan=False) == json.dumps(
        b, sort_keys=True, allow_nan=False
    )


def _stamp(t):
    return (
        set(t) == {"at", "seq"}
        and type(t["at"]) is int
        and -(2**63) <= t["at"] < 2**63
        and type(t["seq"]) is int
        and 0 < t["seq"] < 2**63 - 1
    )


def _check_order(events, restored):
    # Restores do not count as creations but still occupy original sequence
    # numbers. A delayed retransmission cannot reorder this device's ledger.
    stamps = [(e["seq"], e["at"]) for e in events]
    stamps.extend(
        (t["seq"], t["at"])
        for completed in restored.values()
        for t in completed.values()
    )
    stamps.sort()
    _require(all(i < j and a <= b for (i, a), (j, b) in zip(stamps, stamps[1:])))


def _observations(feed, moves, proposals, as_of):
    seen, watches = {}, {}
    for event in feed.events:
        k, key = event["kind"], event["id"]
        _require(
            event["device"] == feed.device
            and event["registration"] == feed.registration
            and team_rollup._text(key)
            and event["source"] == team_rollup.SOURCES[k]
            and _stamp({field: event[field] for field in ("at", "seq")})
            and event["at"] <= as_of
            and _same(seen.setdefault((k, key), event), event)
        )
    for (k, key), event in seen.items():
        if k == "proposal":
            _require(_same(event, proposals[key]) and ("move", key) in seen)
        elif k == "move":
            m = moves[key]
            _require(
                ("proposal", key) in seen
                and type(event["observation_invalid"]) is bool
                and _same(
                    event, dict(m, observation_invalid=event["observation_invalid"])
                )
            )
            m["observation_invalid"] |= event["observation_invalid"]
        else:
            _require(k in ("coverage", "regen") and event["reliable"] is True)
            offer = event["move"]
            _require(("move", offer) in seen and (offer, k) not in watches)
            watches[offer, k] = event

    for (offer, k), event in watches.items():
        m = moves[offer]
        cover = watches[offer, "coverage"]
        _require(
            not m["observation_invalid"]
            and cover["continuous"] is True
            and m["seq"] < event["seq"]
            and (k == "coverage" or event["seq"] < cover["seq"])
        )
    return list(watches.values())


def _followup(feed, move, record, as_of):
    """Return only a separately approved pair, never a second move."""
    e = record["empty"]
    s = record["sample"]
    ident = move["id"]
    target = (ident, e["decision"], e["operation"])
    proofs = [
        p
        for p in feed.decisions
        if p.offer == ident
        or p.decision == e["decision"]
        or p.operation == e["operation"]
    ]
    if not proofs:
        return None
    p = proofs[0]
    if not (
        type(e["index"]) is int
        and all(
            type(v) in (int, float) and math.isfinite(v)
            for v in (e["decidedAt"], e["completedAt"], e["measuredAt"])
        )
        and all(team_rollup._text(v) for v in (*target, e["volume"]))
        and len(set(target)) == 3
        and all(
            isinstance(x, Decision)
            and x == p
            and x.approved is True
            and all(
                type(k) is int
                for k in (
                    x.index,
                    x.move_seq,
                    x.selection,
                    x.decision_seq,
                    x.completion_seq,
                )
            )
            and all(type(k) in (int, float) for k in (x.decided_at, x.completed_at))
            for x in proofs
        )
        and (p.device, p.registration, p.phone)
        == (feed.device, feed.registration, feed.phone)
        and (p.offer, p.decision, p.operation) == target
        and p.selection == s["selectionRevision"]
        and p.index == e["index"] == 0
        and s["rows"] == 1
        and record.get("secondState") == "completed"
        and not record.get("restored")
        and s["interrupted"] is True
        and p.volume == e["volume"]
        and p.decided_at == e["decidedAt"]
        and p.completed_at == e["completedAt"]
        and move["at"] <= p.decided_at <= p.completed_at <= e["measuredAt"] <= as_of
        and move["seq"] == p.move_seq < p.decision_seq < p.completion_seq < 2**63 - 1
        and all(
            team_rollup._count(e[k]) and e[k] < 2**63
            for k in ("beforeBytes", "afterBytes")
        )
    ):
        return None
    # Only the single original row can use the existing item fold. Enrich
    # the one canonical event in place on this private copy, keeping its ID.
    del move["receipt_rows"]
    move.update(item=str(p.index), volume=p.volume)
    item = dict(
        device=p.device,
        registration=p.registration,
        move=ident,
        item=move["item"],
        volume=p.volume,
    )
    return (
        dict(
            item,
            kind="d3",
            source="empty_consent",
            phone=p.phone,
            id=p.decision,
            approved=True,
            empty=p.operation,
            seq=p.decision_seq,
            at=math.floor(p.decided_at),
        ),
        dict(
            item,
            kind="empty",
            source="empty_receipt",
            id=p.operation,
            completed=True,
            separate_approval=p.decision,
            seq=p.completion_seq,
            at=math.floor(p.completed_at),
            before_volume=e["volume"],
            after_volume=e["volume"],
            before_bytes=e["beforeBytes"],
            after_bytes=e["afterBytes"],
        ),
    )


def _join(feed, as_of):
    scope = dict(device=feed.device, registration=feed.registration)
    records, proposals, moves, restored = {}, {}, {}, {}
    events = []
    unknown = set()
    states = {}
    for origin in feed.receipts:
        _require(
            (origin.device, origin.registration) == (feed.device, feed.registration)
        )
        r = origin.record
        s = r["sample"]
        key = s["offer"]
        _require(team_rollup._text(key) and _same(records.setdefault(key, r), r))
        _require(type(r["unresolved"]) is bool)
        _require(
            type(s["rows"]) is int
            and s["rows"] > 0
            and team_rollup._count(s["allocatedBytes"])
            and team_rollup._count(s["selectionRevision"])
            and type(s["interrupted"]) is bool
        )
        m, p = r.get("moved"), r.get("proposed")
        if not m:
            _require(not r.get("empty"))
            continue
        _require(_stamp(m) and m["at"] <= as_of)
        if p:
            _require(_stamp(p) and p["seq"] < m["seq"] and p["at"] <= m["at"])
            proposals[key] = dict(
                scope, kind="proposal", source="proposal_log", id=key, **p
            )
        moves[key] = dict(
            scope,
            kind="move",
            source="cache_receipt",
            id=key,
            proposal=key,
            completed=True,
            receipt_rows=s["rows"],
            allocated_bytes=s["allocatedBytes"],
            interrupted=s["interrupted"],
            observation_invalid=s["interrupted"],
            **m,
        )
        if r.get("secondState"):
            _require(
                r["secondState"]
                in ("cancelled", "expired", "blocked", "unknown", "completed")
            )
            states[key] = r["secondState"]
        if r.get("restored"):
            for index, stamp in r["restored"].items():
                _require(
                    str(int(index)) == index
                    and 0 <= int(index) < s["rows"]
                    and _stamp(stamp)
                    and stamp["seq"] > m["seq"]
                    and m["at"] <= stamp["at"] <= as_of
                    and (s["interrupted"] or stamp["at"] >= m["at"] + team_rollup.DAY)
                )
            restored[key] = r["restored"]
        if (
            r["unresolved"] is not False
            or states.get(key) == "unknown"
            or (states.get(key) == "completed" and not r.get("empty"))
        ):
            unknown.add(key)

    # Never append two versions of a C7 move. Keep its observation reliability.
    events.extend(_observations(feed, moves, proposals, as_of))
    for proof in feed.decisions:
        if not records.get(proof.offer, {}).get("empty"):
            unknown.add(proof.offer)
    precise = []
    for key, m in moves.items():
        r = records[key]
        if key not in unknown and "empty" in r:
            pair = _followup(feed, m, r, as_of)
            if pair:
                events.extend(pair)
                # C4 host stamps have only second precision. D3 keeps exact
                # instants, so preserve their relative order within a second.
                precise.append((pair[0]["seq"], r["empty"]["decidedAt"]))
                precise.append((pair[1]["seq"], r["empty"]["completedAt"]))
            else:
                unknown.add(key)
    precise.sort()
    _require(all(a <= b for (_, a), (_, b) in zip(precise, precise[1:])))
    events.extend(proposals.values())
    events.extend(moves.values())
    _check_order(events, restored)
    return events, restored, states, unknown


def _snapshot(feed):
    # Reordering or retransmission does not change authority. Compare all
    # source fields, including unselected evidence, without persisting them.
    def distinct(rows):
        return frozenset(json.dumps(r, sort_keys=True, allow_nan=False) for r in rows)

    return (
        feed.device,
        feed.registration,
        feed.phone,
        distinct(map(asdict, feed.receipts)),
        distinct(map(asdict, feed.decisions)),
        distinct(feed.events),
    )


def report(*, current, device, registration, phone, start, as_of, end=None):
    """None means hold. Missing recovery evidence never becomes a numeric zero."""
    try:
        feed = deepcopy(current())
        if not isinstance(feed, Feed) or (
            feed.device,
            feed.registration,
            feed.phone,
        ) != (device, registration, phone):
            return None
        events, restored, states, unknown = _join(feed, as_of)
        result = team_rollup.rollup(
            events,
            device=device,
            registration=registration,
            phone=phone,
            start=start,
            as_of=as_of,
            end=end,
        )
        if result["conflicts"]:
            return None
        if unknown:
            result["earned"].pop("empty_delta_bytes", None)
        result["evidence"]["restored"] = restored
        result["evidence"]["second_states"] = states
        result["evidence"]["unconfirmed_followup"] = sorted(unknown)
        return result if _snapshot(current()) == _snapshot(feed) else None
    except (ValueError, TypeError, KeyError, AttributeError, OverflowError, OSError):
        return None
