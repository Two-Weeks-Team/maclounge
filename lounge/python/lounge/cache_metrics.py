"""Read-only C8 report during the trusted, in-process CacheHost input pump.

Serialize with revocation. current() independently attests the device, original
registration, display phone, current sharing epoch and exact authorized manifest.
read() reopens that scope's saved sources, including each permitted watch. Do not
expose these inputs to an agent, inbox or phone. Only the bounded return bytes
may leave the host, after another live pairing check by the enclosing transport.
"""

from copy import deepcopy
from dataclasses import asdict, dataclass
import json
from threading import get_ident
from uuid import UUID

from . import cache_followup, cache_metric_receipts as receipt, cache_trial_host
from .cache_host import CacheHost
from .cache_metric_choices import Review, Source
from .cache_metric_citations import Assignment, Citation, counts
from .cache_metric_journal import Journal, journal_stamp as journal_stamp, requests
from .cache_parent import _hold
from .cache_trial import Trial, WEEK, require


@dataclass(frozen=True)
class Scope:
    device: str
    registration: str
    phone: str
    grant: str
    selection: int


@dataclass(frozen=True)
class Observation:
    access: cache_trial_host.Access
    sequence: int  # latest committed C7 event, independent of the C4 watermark


@dataclass(frozen=True)
class Grant:
    scope: Scope
    allowed: bool
    complete: bool  # original moves, including prior links, not 24h follow-up
    through: int | None  # C4 hostSequence
    offers: tuple[str, ...]
    observation: Observation | None = None
    assignments: tuple[Assignment, ...] = ()
    journal: Journal | None = None


@dataclass(frozen=True)
class Records:
    batch: dict | None  # local Swift CacheMetricBatch only
    decisions: tuple[receipt.Decision, ...] = ()
    trial: cache_trial_host.Feed | None = None
    citations: tuple[Citation, ...] = ()
    journal_fd: int | None = None  # already opened read-only by the trusted provider


def _number(n):
    return type(n) is int and 0 <= n < 2**63 - 1


def _authorize(live, scope):
    require(
        type(live) is Grant
        and live.allowed is True
        and live.complete is True
        and type(live.scope) is Scope
        and receipt._same(asdict(live.scope), asdict(scope))
        and isinstance(live.offers, tuple)
        and all(str(UUID(key)).upper() == key for key in live.offers)
        and len(set(live.offers)) == len(live.offers)
        and (
            live.through is None
            and not live.offers
            or _number(live.through)
            and live.through > 0
        )
    )
    require(
        isinstance(live.assignments, tuple)
        and all(
            type(a) is Assignment
            and (a.offer is None or a.offer in live.offers)
            and cache_trial_host._alias(a.signal)
            and cache_trial_host._alias(a.event)
            and _number(a.proposed_ms)
            for a in live.assignments
        )
        and len({a.signal for a in live.assignments}) == len(live.assignments)
        and len({a.event for a in live.assignments}) == len(live.assignments)
    )
    attached = [a.offer for a in live.assignments if a.offer is not None]
    require(len(set(attached)) == len(attached))
    if live.journal is not None:
        j = live.journal
        require(
            type(j) is Journal
            and j.dedicated is True
            and j.complete is True
            and cache_trial_host._alias(j.generation)
            and (j.device, j.registration, j.grant)
            == (scope.device, scope.registration, scope.grant)
            and type(j.stamp) is tuple
            and len(j.stamp) == 5
            and all(type(n) is int for n in j.stamp)
        )
    if live.observation is not None:
        obs = live.observation
        require(type(obs) is Observation and _number(obs.sequence) and obs.sequence > 0)
        a = obs.access
        require(
            type(a) is cache_trial_host.Access
            and a.allowed is True
            and a.actor is None
            and _number(a.current)
            and a.current in (1, 2)
            and type(a.scope) is cache_trial_host.Scope
            and (a.scope.device, a.scope.registration, a.scope.grant)
            == (scope.device, scope.registration, scope.grant)
            and _number(a.scope.selection)
            and a.scope.selection == scope.selection
        )


def _reopen_trial(book, live, feed, records, as_of):
    # Use only the committed C7 population. Never tick, merge, create an
    # observation, infer a trial outcome or republish a revoked old reading.
    if live.observation is None:
        require(feed is None)
        return ()
    a = live.observation.access
    trial = Trial(book, live.scope.device)
    state = trial.read()
    cache_trial_host._pinned(state, a.scope, as_of)
    require(
        feed.complete is True
        and "start" in state
        and state["conflict"] is False
        and state["events"][-1]["seq"] == live.observation.sequence
        and trial.survey(as_of, current=a.current) is not None
    )
    fresh = {}
    for row in cache_trial_host._records(a.scope, feed):
        require(row.version == (1 if row.finished < state["start"] else 2))
        require(state["start"] - WEEK <= row.finished < state["end"])
        require(row.version != 2 or row.proposed >= state["start"])
        fresh[row.offer] = asdict(cache_followup._member(row, as_of))
    require(receipt._same(fresh, state["members"]))
    for row in feed.rows:
        record = records[row.audit["offer"]]
        require(row.record["through"] == live.through)
        require(
            receipt._same(
                {k: record[k] for k in ("sample", "proposed", "moved")},
                {k: row.record[k] for k in ("sample", "proposed", "moved")},
            )
        )
    return cache_followup.ordered_events(state)


def _projection(r):
    # CacheMetricReceipt is local, not an extensible transport. Keep the
    # C7 sample exact and reject contradictory completion and return facts.
    sample = r["sample"]
    require(
        set(r)
        <= {
            "sample",
            "proposed",
            "moved",
            "restored",
            "secondState",
            "empty",
            "unresolved",
        }
        and set(sample)
        == {"offer", "selectionRevision", "rows", "allocatedBytes", "interrupted"}
        and type(sample["rows"]) is int
        and 0 < sample["rows"] < 2**63
        and type(sample["allocatedBytes"]) is int
        and 0 <= sample["allocatedBytes"] < 2**63
        and ("restored" not in r or isinstance(r["restored"], dict) and r["restored"])
        and ("secondState" not in r or bool(r["secondState"]))
    )
    if "empty" in r:
        require(
            set(r["empty"])
            == {
                "decision",
                "operation",
                "volume",
                "index",
                "decidedAt",
                "completedAt",
                "measuredAt",
                "beforeBytes",
                "afterBytes",
            }
            and r.get("secondState") == "completed"
            and sample["rows"] == 1
            and sample["interrupted"] is True
            and r["unresolved"] is False
            and "restored" not in r
        )
    return sample


def _records(book, live, src, as_of, start):
    s = live.scope
    require(type(src) is Records and isinstance(src.decisions, tuple))
    records = {}
    if src.batch is not None:
        b = src.batch
        require(
            set(b) == {"scope", "through", "receipts", "plans"}
            and receipt._same(b["scope"], asdict(s))
            and _number(b["through"])
            and b["through"] == live.through
            and isinstance(b["receipts"], list)
            and isinstance(b["plans"], list)
        )
        for r in b["receipts"]:
            sample = _projection(r)
            key = sample["offer"]
            require(
                receipt._same(records.setdefault(key, r), r)
                and sample["selectionRevision"] == s.selection
                and receipt._stamp(r["moved"])
                and receipt._stamp(r["proposed"])
                and r["moved"]["seq"] <= live.through
                and all(
                    t["seq"] <= live.through for t in r.get("restored", {}).values()
                )
            )
    else:
        require(live.through is None)
    require(set(live.offers) == records.keys())
    events = _reopen_trial(book, live, src.trial, records, as_of)
    origins = tuple(
        receipt.Origin(s.device, s.registration, r) for r in records.values()
    )
    feed = receipt.Feed(
        s.device, s.registration, s.phone, origins, src.decisions, events
    )
    cited = counts(book, live, src, records, start, start + WEEK, as_of)
    proof = frozenset(
        json.dumps(asdict(c), sort_keys=True, allow_nan=False) for c in src.citations
    )
    attempts, digest = requests(live.journal, src.journal_fd, start, start + WEEK)
    return feed, (cited, attempts, proof, digest)


def _wire(result, cited, attempts, *, version=1, choices=None):
    # Allowlist only measurements. Counts bound each reported subset.
    # Other C4 moves and incomplete days never become measured zeroes.
    earned, spent, observed = {}, {}, {}
    if attempts is not None:
        spent["modelRequests"] = attempts[0]
        if attempts[1] is not None:
            spent["modelInputBytes"] = attempts[1]
    if cited is not None:
        observed["checkedProposals"], earned["citingProposals"] = cited
    e = result["evidence"]
    if "empty_delta_bytes" in result["earned"]:
        earned["emptyDeltaBytes"] = result["earned"]["empty_delta_bytes"]
        observed["emptyings"] = len(e["empty_delta_bytes"])
    if "moved_bytes" in e:
        observed["moves"] = len(e["move_ids"])
        observed["movedBytes"] = e["moved_bytes"]
        for key, source in (
            ("mature24h", "mature_move_ids"),
            ("pending24h", "pending_moves"),
            ("unknown24h", "missing_moves"),
        ):
            if e[source]:
                observed[key] = len(e[source])
        if e["mature_move_ids"]:
            spent["regeneratedProposals"] = result["spent"][
                "regenerated_proposals_observed"
            ]
    if choices is not None:
        require(version == 2)
        observed.update(choices[0])
        spent.update(choices[1])
    data = dict(
        version=version,
        fromUTC=result["start"],
        untilUTC=result["end"],
        asOfUTC=result["as_of"],
    )
    for group, values in (("observed", observed), ("earned", earned), ("spent", spent)):
        if values:
            require(
                all(type(v) is int and -(2**63) <= v < 2**63 for v in values.values())
            )
            data[group] = values
    if not (earned or spent or observed):
        return None
    wire = json.dumps(
        data, sort_keys=True, separators=(",", ":"), allow_nan=False
    ).encode("ascii")
    require(len(wire) <= 1024)
    return wire


@_hold
def summary(
    host,
    *,
    scope,
    start,
    as_of,
    current,
    read,
    format_version=1,
    choices: Source | None = None,
):
    """Return one seven-day UTF-8 JSON projection or None. All times UTC seconds.

    Select v2 only after both paired endpoints agree for this exact request.
    A v1 request never opens a choice source. A missing or interrupted v2
    source suppresses the extension, never the independently verified core.
    """
    book = host.book
    require(
        isinstance(host, CacheHost)
        and book.cache_host is host
        and host._input_thread == get_ident()
        and type(format_version) is int
        and format_version in (1, 2)
        and type(scope) is Scope
        and _number(scope.selection)
        and all(
            cache_trial_host._alias(k)
            for k in (scope.device, scope.registration, scope.phone, scope.grant)
        )
        and _number(start)
        and _number(as_of)
        and start + WEEK <= as_of
    )
    with book.tx():
        require(book.depth == 1)
        extension = choices if format_version == 2 and type(choices) is Source else None

        def grant(previous=None):
            try:
                require(book.cache_host is host and host._input_thread == get_ident())
                fresh = deepcopy(current()) if previous is None else current()
                _authorize(fresh, scope)
                if previous is not None:
                    require(receipt._same(asdict(fresh), asdict(previous)))
                return fresh
            except Exception:
                if extension is not None:
                    extension.invalidate()
                raise

        live = grant()
        review = Review(extension, live, start, as_of)

        def check():
            valid = review.check()
            grant(live)
            return valid and extension.expected is not None

        readings = []

        def source():
            check()
            feed, detail = _records(book, live, deepcopy(read()), as_of, start)
            if extension is not None:
                grant(live)
                review.capture(feed)
            readings.append(detail)
            check()
            return feed

        result = receipt.report(
            current=source,
            device=scope.device,
            registration=scope.registration,
            phone=scope.phone,
            start=start,
            as_of=as_of,
        )
        require(
            result is not None and len(readings) == 2 and readings[0] == readings[1]
        )
        extra = review.measurements(result)
        data = _wire(result, *readings[0][:2], version=format_version, choices=extra)
        if not check() and extra is not None:
            data = _wire(result, *readings[0][:2], version=format_version)
    return data
