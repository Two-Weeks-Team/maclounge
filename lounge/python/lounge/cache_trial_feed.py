"""Read local CacheTrialLink.Entry values into the paired C7 observation step.

Parsing never grants access or establishes membership. The parent must already
have authenticated the move manifests and in-memory inputs. Serialize with
revocation on the cache_inputs thread. No path, app command or socket input.
"""

import json
import math
from copy import deepcopy
from dataclasses import asdict, dataclass
from uuid import UUID

from cottage.core import canonical
from . import cache_followup as followup
from . import cache_trial_host as host
from .cache_trial import DAY, WEEK, Trial, require


def _fields(value, names):
    require(type(value) is dict and value.keys() == set(names.split()))


def _unique(pairs):
    result = dict(pairs)
    require(len(result) == len(pairs))
    return result


def _invalid(_):
    raise ValueError("invalid observation number")


def _number(value):
    require(not value.startswith("-"))
    number = int(value)
    require(number < 2**63)
    return number


def _alias(value):
    return host._alias(value) and "@" not in value


def _reference(value):
    return _alias(value) and not any(c.isspace() for c in value)


def _stamp(n):
    return type(n) is int and 0 <= n < 2**63


def _watch(w, entry, now):
    if w is None:
        return None
    _fields(
        w,
        "device registration offer move_seq rows start through seq ref continuous first",
    )
    record = entry["record"]
    sample, moved = record["sample"], record["moved"]
    require(
        w["continuous"] is True
        and not sample["interrupted"]
        and all(_stamp(w[k]) for k in ("move_seq", "rows", "start", "through", "seq"))
        and (w["device"], w["registration"], w["offer"])
        == (entry["device"], entry["registration"], sample["offer"])
        and w["rows"] == sample["rows"]
        and w["move_seq"] == moved["seq"] < w["seq"]
        and w["start"] == moved["at"] <= w["through"] <= now
        and _reference(w["ref"])
    )
    first = w["first"]
    if first is not None:
        require(type(first) is list and len(first) == 3)
        at, seq, ref = first
        require(
            _stamp(at)
            and _stamp(seq)
            and w["start"] <= at <= w["through"]
            and w["move_seq"] < seq < w["seq"]
            and _reference(ref)
            and ref != w["ref"]
        )
        w["first"] = (at, seq, ref)
    return followup.Watch(**w)


def decode(raw, *, now):
    """Validate one unmodified Swift encoding. The result has no authority."""
    require(type(raw) is bytes and _stamp(now))
    obj = json.loads(
        raw.decode("utf-8"),
        object_pairs_hook=_unique,
        parse_int=_number,
        parse_float=_invalid,
        parse_constant=_invalid,
    )
    _fields(obj, "device registration grant audit record watch")
    require(all(_alias(obj[k]) for k in ("device", "registration", "grant")))
    audit, record = obj["audit"], obj["record"]
    _fields(
        audit,
        "offer selectionRevision proposedAt proposalSeq version allocatedBytes idleSeconds",
    )
    _fields(record, "sample proposed moved through")
    sample, proposed, moved = record["sample"], record["proposed"], record["moved"]
    _fields(sample, "offer selectionRevision rows allocatedBytes interrupted")
    _fields(proposed, "seq at")
    _fields(moved, "seq at")
    require(
        type(audit["offer"]) is str
        and str(UUID(audit["offer"])).upper() == audit["offer"] == sample["offer"]
        and all(_stamp(value) for k, value in audit.items() if k != "offer")
        and all(
            _stamp(sample[k]) for k in ("selectionRevision", "rows", "allocatedBytes")
        )
        and type(sample["interrupted"]) is bool
        and sample["rows"] > 0
        and sample["selectionRevision"] == audit["selectionRevision"]
        and sample["allocatedBytes"] == audit["allocatedBytes"]
        and audit["version"] in (1, 2)
        and audit["idleSeconds"] >= (7 if audit["version"] == 1 else 3) * DAY
        and all(
            _stamp(n) for n in (*proposed.values(), *moved.values(), record["through"])
        )
        and audit["proposedAt"] == proposed["at"] <= moved["at"] <= now
        and 0 < audit["proposalSeq"] == proposed["seq"] < moved["seq"]
        and moved["seq"] <= record["through"] < 2**63 - 1
    )
    obj["watch"] = _watch(obj["watch"], obj, now)
    return host.Entry(**obj)


# Private in-process evidence only. No wire types, votes or grants are added.
@dataclass(frozen=True)
class _Period:
    start: int
    end: int
    complete: bool  # complete list as of the parent's check, not a watch
    # Offer, opaque ReadableProject.id and committed C4 through.
    offers: tuple[tuple[str, str, int], ...]


@dataclass(frozen=True)
class _Manifest:
    scope: host.Scope
    current: int
    proposal_source: str
    review_source: str
    checked_at: int
    expires: int
    through: int  # independent common device sequence, including observations
    before: _Period
    after: _Period
    # Independently verified proposal, move, coverage and regeneration stamps
    # for this cohort, in the existing ordered_events shape and device order.
    events: tuple[dict, ...]


@dataclass(frozen=True)
class _Original:
    scope: host.Scope
    project: str
    approved: bool
    checked_at: int
    expires: int
    survey: dict  # CacheTrialLink.Original, obtained locally, not in the JSON


def _current(value, scope, now):
    return (
        value.scope == scope
        and type(value.scope.selection) is int
        and _stamp(value.checked_at)
        and _stamp(value.expires)
        and value.checked_at == now < value.expires
    )


def _cohort(snapshot, live, state, now):
    require(
        type(snapshot) is _Manifest
        and _current(snapshot, live.scope, now)
        and type(snapshot.current) is int
        and snapshot.current == live.current
        and snapshot.proposal_source == state["authority"]["proposal_source"]
        and snapshot.review_source == state["review"]["source"]
        and _stamp(snapshot.through)
        and type(snapshot.events) is tuple
    )
    expected = {}
    for version, period in enumerate((snapshot.before, snapshot.after), 1):
        start = state["start"] - WEEK if version == 1 else state["start"]
        require(
            type(period) is _Period
            and _stamp(period.start)
            and _stamp(period.end)
            and (period.start, period.end) == (start, start + WEEK)
            and period.complete is True
            and type(period.offers) is tuple
        )
        for offer, project, counter in period.offers:
            require(_alias(project) and str(UUID(offer)).upper() == offer)
            require(_stamp(counter) and 0 < counter <= snapshot.through)
            key = (version, project, counter)
            require(expected.setdefault(offer, key) == key)
    old = state["members"].keys()
    require(old <= expected.keys() and (not state["sealed"] or old == expected.keys()))
    moves = set()
    for event in snapshot.events:
        require(
            event["device"] == live.scope.device
            and event["registration"] == live.scope.registration
            and _stamp(event["at"])
            and event["at"] <= now
            and _stamp(event["seq"])
            and 0 < event["seq"] <= snapshot.through
        )
        if event["kind"] == "move":
            require(event["completed"] is True and event["id"] not in moves)
            moves.add(event["id"])
    require(expected.keys() == moves)
    return expected


def _survey(fact, entry, version, state):
    _fields(
        fact,
        "phase measuredAt checkedAt proposalSeq idleSeconds days version current sequence",
    )
    for name in ("measuredAt", "checkedAt"):
        value = fact[name]
        require(
            type(value) in (int, float) and math.isfinite(value) and 0 <= value < 2**63
        )
    for name in (
        "proposalSeq",
        "idleSeconds",
        "days",
        "version",
        "current",
        "sequence",
    ):
        require(_stamp(fact[name]))
    audit, moved = entry.audit, entry.record["moved"]
    baseline = version == 1
    seq, log = fact["sequence"], state["events"]
    require(
        fact["version"] == audit["version"] == version == fact["current"]
        and fact["phase"] == ("baseline" if baseline else "trial")
        and fact["days"] == (7 if baseline else 3)
        and fact["idleSeconds"] == audit["idleSeconds"]
        and fact["proposalSeq"] == audit["proposalSeq"]
        and int(fact["measuredAt"]) == audit["proposedAt"]
        and fact["measuredAt"] <= fact["checkedAt"] < moved["at"] + 1
        and 1 <= seq <= len(log)
        and log[seq - 1]["action"]
        in (("propose", "agree", "simulate") if baseline else ("activate", "observe"))
        and log[seq - 1]["at"] <= fact["measuredAt"]
        and (seq == len(log) or log[seq]["at"] >= int(fact["checkedAt"]))
    )


def _read(snapshot, live, state, now, read):
    cohort = _cohort(snapshot, live, state, now)
    entries, originals, members = [], [], {}
    for offer, (version, project, counter) in sorted(cohort.items()):
        original, raw = read(offer)
        require(
            type(original) is _Original
            and _current(original, live.scope, now)
            and original.approved is True
            and original.project == project
        )
        entry = decode(raw, now=now)
        receipt = host._receipt(live.scope, entry, historical=False)
        start = snapshot.before.start if version == 1 else snapshot.after.start
        require(
            receipt.offer == offer
            and start <= receipt.finished < start + WEEK
            and entry.record["through"] == counter
        )
        _survey(original.survey, entry, version, state)
        member = followup._member(receipt, now)
        require(member.reliable or member.interrupted)
        members[offer] = asdict(member)
        entries.append(entry)
        originals.append(deepcopy(original))
    ordered = followup.ordered_events({"members": members})
    require(canonical(ordered) == canonical(snapshot.events))
    # An open interval cannot certify future membership. Its current list
    # still needs the same independent check as a complete closed interval.
    return host.Feed(live.scope, tuple(entries), now >= state["end"]), originals


def observe(owner, *, now, current, manifest, read):
    """Call inside CacheHost.poll with authenticated local memory callbacks.

    current('observe') reauthorizes the existing Access. manifest() returns the
    two confirmed lists and their independent event references, never inferred
    from the rows. read(offer) rechecks that project's current permission, C4
    success and original survey, then returns (_Original, Swift bytes). The
    parent must pin the publication and project binding to this scope, retire
    replaced grants, and check the clock and retention on each call. No I/O
    to a remote issuer during Core.tx. Only the existing host can update the
    trial ledger. Missing evidence holds the observation.
    """
    live = previous = None

    def access(action):
        nonlocal live
        require(_stamp(now) and action == "observe")
        live = deepcopy(current(action))
        return live

    def checked():
        nonlocal previous
        state = Trial(owner.book, live.scope.device).read()
        snapshot = deepcopy(manifest())
        result, originals = _read(snapshot, live, state, now, read)
        # cache_rule checks Feed and Access twice. Also pin the facts it
        # intentionally excludes from storage, including the two deadlines.
        pair = (snapshot, originals)
        require(previous is None or previous == pair)
        previous = pair
        return result

    return owner.cache_rule("observe", now=now, current=access, read=checked)
