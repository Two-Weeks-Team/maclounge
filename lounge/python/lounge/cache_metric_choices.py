"""Private, in-process C8 evidence. Never accept these objects from the wire.

The owner serializes these reads with revocation. It independently pins the
original publication, user and paired approval phone, and authenticates the
complete cohort of first saved C4 choices for this request. Reopen the same
phone observations and Mac receipts locally. Missing providers are normal.
"""

from __future__ import annotations

import base64
from collections.abc import Callable
from copy import deepcopy
from dataclasses import asdict, dataclass
from fractions import Fraction
from typing import TYPE_CHECKING
from uuid import UUID

from cottage.core import canonical, sha

from . import cache_metric_receipts as receipt
from .cache_trial import WEEK, require
from .team_rollup import bad_proposals

if TYPE_CHECKING:
    from .cache_metrics import Scope


@dataclass(frozen=True, repr=False)
class Binding:
    scope: Scope
    user: str
    tag: str
    role: str
    purpose: str
    timer: str
    origin_ms: int
    issuer: str  # independently verified common event order, not poll order


@dataclass(frozen=True, repr=False)
class Card:
    binding: Binding
    offer: str
    target: str
    proposal: str
    id: str
    generation: str
    digest: str
    edition: str


@dataclass(frozen=True, repr=False)
class Publication:
    """Authenticated original offer, proposal stamp and pinned source ID."""

    card: Card
    source: str
    proposed_at: int  # UTC seconds on the original C4 order
    seq: int
    expires_ms: int


@dataclass(frozen=True, repr=False)
class Access:
    """This exact question. The timestamps of the query are UTC seconds."""

    binding: Binding
    request: str
    start: int
    as_of: int
    through: int  # common verified upper bound including the phone points
    authorized_from_ms: int
    authorized_until_ms: int
    retained_until_ms: int
    shared: bool
    cache_shared: bool
    active: bool
    may_decide: bool
    may_measure: bool
    may_retain: bool
    complete: bool
    choices: tuple[Publication, ...]
    # Independently pinned links for observed regenerations, if available.
    moves: tuple[Publication, ...] = ()


@dataclass(frozen=True, repr=False)
class Point:
    timer: str
    utc_ms: int
    uptime_ms: int
    seq: int


@dataclass(frozen=True, repr=False)
class Observation:
    """The saved PhoneCacheTime.Observation, including its first display gap."""

    card: Card
    source: str
    first: Point | None
    saved: Point
    rejected: bool


@dataclass(frozen=True, repr=False)
class Answer:
    offer: str
    target: str
    revision: int
    approve: bool


@dataclass(frozen=True, repr=False)
class Confirmation:
    """Owner lookup of the original Mac decision, never the last poll outcome."""

    card: Card
    source: str
    as_of: int
    original: Answer
    result: str  # kept or accepted, only for an independently verified C4 answer


@dataclass(frozen=True, repr=False)
class Records:
    phone: tuple[Observation, ...]
    mac: tuple[Confirmation, ...]
    moves: tuple[Publication, ...] = ()


class Source:
    """Pin expected independently of both current and the reopened records.

    current must return None after expiry, replacement, loss of visibility
    authority or any revocation of this request, even after reconnecting.
    No I/O to another device or service during the owner's transaction.
    """

    def __init__(
        self,
        expected: Access | None,
        current: Callable[[], Access | None],
        read: Callable[[], Records | None],
        clock: Callable[[], int],
    ):
        self._expected = expected
        self.current = current
        self.read = read
        self.clock = clock  # verified UTC milliseconds at this read
        self._last_ms = -1
        self._fingerprint = None

    @property
    def expected(self):
        return self._expected

    def invalidate(self):
        """End this request on revocation, including while disconnected."""
        self._expected = None
        self._fingerprint = None
        self.read = self.current = lambda: None
        self.clock = lambda: -1

    def _remember(self, samples):
        # A retry can reorder/repeat records. Even two consistent reads
        # may not replace this request's first answer or its display time.
        require(self.expected is not None)
        digest = sha(
            canonical([[asdict(rows[key]) for key in sorted(rows)] for rows in samples])
        )
        require(self._fingerprint in (None, digest))
        self._fingerprint = digest

    def verify(self, pinned):
        require(self.expected is not None)
        require(_same(self.current(), pinned))
        now = self.clock()
        require(
            _same(self.expected, pinned)
            and _number(now)
            and max(self._last_ms, pinned.as_of * 1000) <= now
            and now < min(pinned.authorized_until_ms, pinned.retained_until_ms)
        )
        self._last_ms = now


def _number(value):
    return type(value) is int and 0 <= value < 2**63 - 1


def _alias(text):
    return (
        type(text) is str
        and bool(text)
        and all(33 <= ord(c) <= 126 and c not in "/\\@" for c in text)
    )


def _same(left, right):
    # Python equates True, 1 and 1.0. A source replacement must never do so.
    return (
        type(left) is type(right)
        and left == right
        and receipt._same(asdict(left), asdict(right))
    )


def _publication(value, access):
    require(type(value) is Publication and type(value.card) is Card)
    c = value.card
    require(
        _same(c.binding, access.binding)
        and type(c.offer) is str
        and c.offer == str(UUID(c.offer)).upper()
        and type(c.target) is str
        and all(
            map(
                _alias,
                (c.proposal, c.id, c.generation, c.digest, c.edition, value.source),
            )
        )
        and _number(value.seq)
        and 0 < value.seq <= access.through
        and _number(value.proposed_at)
        and value.proposed_at <= access.as_of
        and _number(value.expires_ms)
        and value.proposed_at * 1000 < value.expires_ms
    )
    raw = base64.b64decode(c.target, validate=True)
    require(len(raw) == 32 and base64.b64encode(raw).decode("ascii") == c.target)


def _index(rows, cls):
    require(type(rows) is tuple)
    found = {}
    for row in rows:
        require(type(row) is cls and type(row.card) is Card)
        require(_same(found.setdefault(row.card.offer, row), row))
    return found


def _authorize(a, live, start, as_of):
    require(type(a) is Access and type(a.binding) is Binding)
    b = a.binding
    require(
        _same(b.scope, live.scope)
        and all(
            map(
                _alias,
                (
                    b.scope.device,
                    b.scope.registration,
                    b.scope.phone,
                    b.scope.grant,
                    b.user,
                    b.tag,
                    b.role,
                    b.timer,
                    b.issuer,
                    a.request,
                ),
            )
        )
        and b.purpose == "weekly"
        and all(
            x is True
            for x in (
                a.active,
                a.shared,
                a.cache_shared,
                a.may_decide,
                a.may_measure,
                a.may_retain,
                a.complete,
            )
        )
        and all(
            map(
                _number,
                (
                    a.start,
                    a.as_of,
                    a.through,
                    b.origin_ms,
                    a.authorized_from_ms,
                    a.authorized_until_ms,
                    a.retained_until_ms,
                ),
            )
        )
        and (a.start, a.as_of) == (start, as_of)
        and a.authorized_from_ms
        <= as_of * 1000
        < min(a.authorized_until_ms, a.retained_until_ms)
        and a.through >= (live.through or 0)
        and a.choices
    )
    answers = _index(a.choices, Publication)
    links = _index(a.moves, Publication)
    for key in answers.keys() & links.keys():
        require(_same(answers[key], links[key]))
    originals = answers | links
    for row in originals.values():
        _publication(row, a)
    require(
        links.keys() <= set(live.offers)
        and len({x.source for x in originals.values()}) == len(originals)
        and len({x.card.id for x in originals.values()}) == len(originals)
        and len({x.seq for x in originals.values()}) == len(originals)
    )
    return answers, links


def _point(point, pub, access):
    b = access.binding
    require(
        type(point) is Point
        and point.timer == b.timer
        and all(map(_number, (point.seq, point.utc_ms, point.uptime_ms)))
        and pub.seq < point.seq <= access.through
        and access.authorized_from_ms <= point.utc_ms < pub.expires_ms
        and pub.proposed_at * 1000 <= point.utc_ms
        and point.utc_ms - b.origin_ms == point.uptime_ms
    )
    return point.seq, point.utc_ms


def _verified(pub, phone, mac, a):
    card = pub.card
    answer = mac.original
    require(
        _same(phone.card, card)
        and _same(mac.card, card)
        and phone.source == mac.source == pub.source
        and _number(mac.as_of)
        and mac.as_of == a.as_of
        and type(phone.rejected) is bool
        and type(answer) is Answer
        and answer.offer == card.offer
        and answer.target == card.target
        and _number(answer.revision)
        and answer.revision == a.binding.scope.selection
        and answer.approve is (not phone.rejected)
        and mac.result == ("kept" if phone.rejected else "accepted")
    )
    saved = _point(phone.saved, pub, a)
    require(a.start * 1000 <= saved[1] < (a.start + WEEK) * 1000)
    if phone.first is None:
        return [saved], None
    first = _point(phone.first, pub, a)
    require(first[0] < saved[0] and first[1] <= saved[1])
    # UTC milliseconds determine membership. Never round a partial display or
    # save to manufacture an integral second, even when the difference is whole.
    seconds = (
        None if first[1] % 1000 or saved[1] % 1000 else (saved[1] - first[1]) // 1000
    )
    return [first, saved], seconds


def _measure(a, originals, links, data, feed, report):
    phone, mac, moved = data
    require(
        phone.keys() == mac.keys() == originals.keys() and moved.keys() == links.keys()
    )
    # Use the exact C4, D2, D3 and C7 event order of this report. No new reads.
    events, restored, _, _ = receipt._join(feed, a.as_of)
    issued = {item["id"]: item for item in events if item["kind"] == "proposal"}
    # D3 publishes integer seconds to the rollup but has precise original
    # instants. Use them for cross-source ordering without rounding either way.
    detail = {
        row.record["sample"]["offer"]: row.record["empty"]
        for row in feed.receipts
        if "empty" in row.record
    }
    precise = {"d3": "decidedAt", "empty": "completedAt"}
    stamps = []
    for event in events:
        field = precise.get(event["kind"])
        at = Fraction(detail[event["move"]][field]) if field else event["at"]
        stamps.append((event["seq"], at * 1000))
    stamps.extend(
        (t["seq"], t["at"] * 1000) for rows in restored.values() for t in rows.values()
    )
    for key, post in (originals | links).items():
        if key in links:
            require(_same(moved[key], post))
        if key in issued:
            p = issued[key]
            require((post.seq, post.proposed_at) == (p["seq"], p["at"]))
        else:
            require(key not in links)
            stamps.append((post.seq, post.proposed_at * 1000))

    durations, rejected = [], set()
    for key, post in originals.items():
        points, seconds = _verified(post, phone[key], mac[key], a)
        stamps.extend(points)
        durations.append(seconds)
        if phone[key].rejected:
            require(key not in issued)
            rejected.add(post.card.proposal)
        elif key in issued:
            move = next(e for e in events if e["kind"] == "move" and e["id"] == key)
            require(phone[key].saved.seq < move["seq"])
    stamps.sort()
    require(
        stamps[-1][0] <= a.through
        and all(n < m and t <= u for (n, t), (m, u) in zip(stamps, stamps[1:]))
    )
    observed = dict(
        confirmedChoices=len(phone),
        answeredProposals=len({p.card.proposal for p in originals.values()}),
    )
    spent = dict(rejectedProposals=len(rejected))
    if None not in durations:
        total = sum(durations)
        if _number(total):
            spent["iphoneSeconds"] = total
    # C4 keys name offers. Deduplication with rejections needs the independently
    # confirmed proposal behind each regenerated offer, never a guessed alias.
    hits = report["evidence"].get("regen")
    if hits is not None and set(hits) <= links.keys():
        regenerated = {links[key].card.proposal for key in hits}
        # Several C4 offers may refer to one original proposal. In the
        # negotiated format both counts use the same verified identities.
        spent["regeneratedProposals"] = len(regenerated)
        spent["badProposalsObserved"] = len(bad_proposals(rejected, regenerated))
    return observed, spent


class Review:
    """A single optional summary extension. Any loss is sticky for this request."""

    def __init__(self, source, live, start, as_of):
        self.source = None
        self.samples = []
        if type(source) is Source:
            try:
                self.access = deepcopy(source.expected)
                self.originals, self.links = _authorize(self.access, live, start, as_of)
                self.source = source
            except Exception:
                source.invalidate()

    def _retire(self):
        self.source.invalidate()
        self.source = None
        self.samples.clear()

    def check(self):
        if self.source is not None:
            try:
                self.source.verify(self.access)
                return True
            except Exception:
                self._retire()
        return False

    def capture(self, feed):
        if self.check():
            try:
                records = deepcopy(self.source.read())
                require(type(records) is Records)
                sample = (
                    _index(records.phone, Observation),
                    _index(records.mac, Confirmation),
                    _index(records.moves, Publication),
                )
                require(
                    all(item.result in ("kept", "accepted") for item in records.mac)
                )
                self.source._remember(sample)
                self.samples.append(sample)
                self.feed = feed
            except Exception:
                self._retire()

    def measurements(self, report):
        if self.check():
            try:
                first, second = self.samples
                for left, right in zip(first, second):
                    require(
                        left.keys() == right.keys()
                        and all(_same(left[key], right[key]) for key in left)
                    )
                return _measure(
                    self.access, self.originals, self.links, first, self.feed, report
                )
            except Exception:
                self._retire()
        return None
