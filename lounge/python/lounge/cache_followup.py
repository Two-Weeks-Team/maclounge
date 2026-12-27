"""Local C4 whole receipts for Trial.resume and the regeneration part of rollup.

A trusted reader supplies one authorized snapshot under Core.tx, not phone
payloads. All times are exact seconds on the same clock. No sampling, approvals,
settings writes or execution here. Do not send the same moves as item rows.
"""

from dataclasses import asdict, dataclass

from .cache_trial import Move, Observation, WEEK, require, text


@dataclass(frozen=True)
class Watch:
    """Continuous observation of *all* receipt rows from completion.
    first must be explicit: None attests no new creation through this point.
    A creation is (time, original device sequence, source reference).
    """

    device: str
    registration: str
    offer: str
    move_seq: int
    rows: int
    start: int
    through: int
    seq: int
    ref: str
    continuous: bool
    first: tuple[int, int, str] | None


@dataclass(frozen=True)
class Receipt:
    """Verified original offer and completion, plus Swift CacheReceiptSample.
    selection is C4's folder choice revision; version is C7's survey revision.
    """

    device: str
    registration: str
    offer: str
    selection: int
    version: int
    seq: int
    finished: int
    proposal_seq: int
    proposed: int
    sample: dict
    watch: Watch | None
    audit_ref: str | None = None


@dataclass(frozen=True)
class Snapshot:
    device: str
    registration: str
    proposal: str
    evidence: str
    current: int
    receipts: tuple[Receipt, ...]
    complete: bool


@dataclass(frozen=True, kw_only=True)
class _Member(Move):
    # Existing Trial membership is the only persistence. Keep the original
    # references alongside the coverage actually accepted by merge.
    origin: dict
    interrupted: bool = False
    coverage: dict | None = None
    creation: dict | None = None


def _member(r, now):
    s = r.sample
    require(isinstance(s, dict) and text(r.offer) and s.get("offer") == r.offer)
    require(
        all(
            type(n) is int
            for n in (
                r.finished,
                r.seq,
                r.proposed,
                r.proposal_seq,
                r.version,
                r.selection,
                s.get("selectionRevision"),
                s.get("allocatedBytes"),
                s.get("rows"),
            )
        )
    )
    require(
        0 <= r.selection == s["selectionRevision"]
        and type(s.get("interrupted")) is bool
        and s["rows"] > 0
        and s["allocatedBytes"] >= 0
        and 0 < r.proposal_seq < r.seq
        and r.proposed <= r.finished <= now
    )
    origin = dict(
        registration=r.registration,
        selection=r.selection,
        rows=s["rows"],
        allocated=s["allocatedBytes"],
        proposed=r.proposed,
        proposal_seq=r.proposal_seq,
    )
    if r.audit_ref is not None:
        origin["audit"] = r.audit_ref
    args = (r.offer, r.device, r.seq, r.version, r.finished)
    w = r.watch
    if w is None and s.get("interrupted") is False:
        return _Member(*args, None, None, origin=origin)
    if (
        s.get("interrupted") is not False
        or not isinstance(w, Watch)
        or w.continuous is not True
        or not text(w.ref)
        or not all(
            type(n) is int for n in (w.move_seq, w.rows, w.start, w.through, w.seq)
        )
        or (w.device, w.registration, w.offer, w.move_seq, w.rows, w.start)
        != (r.device, r.registration, r.offer, r.seq, s["rows"], r.finished)
        or not (r.finished <= w.through <= now and r.seq < w.seq)
    ):
        return _Member(
            *args,
            None,
            None,
            origin=origin,
            reliable=False,
            interrupted=s["interrupted"],
        )
    at = creation = None
    if w.first is not None:
        if not isinstance(w.first, tuple) or len(w.first) != 3:
            return _Member(*args, None, None, origin=origin, reliable=False)
        at, seq, ref = w.first
        if (
            type(at) is not int
            or type(seq) is not int
            or not text(ref)
            or not (r.seq < seq < w.seq and r.finished <= at <= w.through)
        ):
            return _Member(*args, None, None, origin=origin, reliable=False)
        creation = dict(id=ref, seq=seq)
    return _Member(
        *args,
        at,
        w.through,
        ordered=at == r.finished,
        origin=origin,
        coverage=dict(id=w.ref, seq=w.seq),
        creation=creation,
    )


def _events(state):
    for offer, m in state["members"].items():
        a = m["origin"]
        scope = dict(device=m["device"], registration=a["registration"])
        yield dict(
            scope,
            kind="proposal",
            source="proposal_log",
            id=offer,
            at=a["proposed"],
            seq=a["proposal_seq"],
        )
        yield dict(
            scope,
            kind="move",
            source="cache_receipt",
            id=offer,
            proposal=offer,
            at=m["moved"],
            seq=m["seq"],
            completed=True,
            receipt_rows=a["rows"],
            allocated_bytes=a["allocated"],
            observation_invalid=not m["reliable"],
            interrupted=m["interrupted"],
        )
        if not m["reliable"] or m["through"] is None:
            continue
        yield dict(
            scope,
            kind="coverage",
            source="continuous_observation",
            move=offer,
            at=m["through"],
            continuous=True,
            reliable=True,
            **m["coverage"],
        )
        if m["first"] is not None:
            yield dict(
                scope,
                kind="regen",
                source="regeneration",
                move=offer,
                at=m["first"],
                reliable=True,
                **m["creation"],
            )


def ordered_events(state):
    events = tuple(_events(state))
    require(len({e["seq"] for e in events}) == len(events))
    require(len({(e["kind"], e["id"]) for e in events}) == len(events))
    ordered = sorted(events, key=lambda e: e["seq"])
    require(all(a["at"] <= b["at"] for a, b in zip(ordered, ordered[1:])))
    return tuple(ordered)


def resume(trial, now, read):
    """Return Trial's report and read-only C8 inputs, using the same sealed cohort.
    read must reauthorize every original receipt, even when only the last watch
    changed. Abort on withdrawal, missing identity or conflicting snapshots.
    """

    def inspect(core, device):
        feed = read(core, device)
        require(
            isinstance(feed, Snapshot)
            and feed.device == device
            and text(feed.registration)
        )
        state = trial.read()
        rows, seen = {}, {}
        for r in feed.receipts:
            require(r.device == device and r.registration == feed.registration)
            m = _member(r, now)
            require(seen.setdefault(m.id, m) == m)
            if not state["start"] - WEEK <= m.moved < state["end"]:
                require(m.id not in state["members"])
                continue
            require(m.version == (1 if m.moved < state["start"] else 2))
            rows[m.id] = m
        if "verdict" in state:
            require(rows.keys() == state["members"].keys())
        for key, old in state["members"].items():
            require(
                key in rows
                and rows[key].origin == old.get("origin")
                and (rows[key].seq, rows[key].moved) == (old["seq"], old["moved"])
            )
            if "verdict" in state:
                # A closed decision is history. Never republish a prior
                # observation as current when its source is now unavailable.
                require(asdict(rows[key]) == old)
            # A longer watch needs fresh proof. A first creation newly
            # observed in the extension must follow the previous watermark.
            row = rows[key]
            a, b = old["through"], row.through
            if a is not None and row.reliable:
                # This path reads a whole, reauthorized snapshot. A missing
                # watch is not permission to reuse a saved one on its own.
                require(b is not None and b >= a)
            if a is not None and b is not None:
                prior = old["coverage"]
                if b > a:
                    require(
                        row.coverage["seq"] > prior["seq"]
                        and row.coverage["id"] != prior["id"]
                    )
                    if row.first is not None and row.first > a:
                        require(row.creation["seq"] > prior["seq"])
                if a == b:
                    require(prior == row.coverage)
                if old["first"] is not None and row.first == old["first"]:
                    require(row.creation == old["creation"])
        return Observation(
            device,
            feed.proposal,
            feed.evidence,
            feed.current,
            tuple(rows.values()),
            feed.complete,
        )

    with trial.db.tx():
        result = trial.resume(now, inspect)
        return result, ordered_events(trial.read())
