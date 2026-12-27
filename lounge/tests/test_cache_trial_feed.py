"""Static Swift-shaped inputs, synthetic authorization and a temporary ref Core only."""

from dataclasses import replace
import json

import pytest

from cottage.core import Core
from lounge import cache_host, cache_trial_host as bridge, cache_trial_feed as feed
from lounge.cache_trial import DAY, WEEK, Trial


T = 1_800_000_000
END = T + WEEK
S = bridge.Scope("A", "reg", "epoch", 9, "plan", "basis", "writer", "peer")


def wire(
    index=1, *, moved=T - 3 * DAY, version=1, first=None, span=DAY, interrupted=False
):
    offer = f"00000000-0000-0000-0000-{index:012d}"
    seq = 10 * index
    audit = dict(
        offer=offer,
        selectionRevision=9,
        version=version,
        proposedAt=moved - 2,
        proposalSeq=seq - 1,
        allocatedBytes=800,
        idleSeconds=(7 if version == 1 else 3) * DAY,
    )
    record = dict(
        proposed=dict(at=moved - 2, seq=seq - 1),
        moved=dict(at=moved, seq=seq),
        through=seq,
        sample=dict(
            offer=offer,
            selectionRevision=9,
            allocatedBytes=800,
            rows=2,
            interrupted=interrupted,
        ),
    )
    watch = None
    if span is not None:
        watch = dict(
            device="A",
            registration="reg",
            offer=offer,
            move_seq=seq,
            rows=2,
            start=moved,
            through=moved + span,
            seq=seq + (2 if span < DAY else 4),
            ref=f"seal-{seq}-{span}",
            continuous=True,
            first=None if first is None else [moved + first, seq + 1, f"new-{seq}"],
        )
    return dict(
        device="A",
        registration="reg",
        grant="epoch",
        audit=audit,
        record=record,
        watch=watch,
    )


def body(row):
    return json.dumps(row, separators=(",", ":")).encode()


def test_projection_keeps_null_coverage_and_zero_delay_distinct():
    empty = feed.decode(body(wire(span=None)), now=T)
    observed = feed.decode(body(wire()), now=T)
    created = feed.decode(body(wire(first=0)), now=T)
    assert isinstance(empty, bridge.Entry) and empty.watch is None
    assert observed.watch.first is None
    assert created.watch.first == (T - 3 * DAY, 11, "new-10")
    assert created.record["through"] == 10 < created.watch.seq


@pytest.mark.parametrize(
    "field",
    [
        "watch",
        "watch.first",
        "watch.continuous",
        "record.through",
        "record.sample.interrupted",
        "audit.version",
        "grant",
    ],
)
def test_no_defaults(field):
    row = wire()
    parts = field.split(".")
    current = row
    for key in parts[:-1]:
        current = current[key]
    del current[parts[-1]]
    with pytest.raises(ValueError):
        feed.decode(body(row), now=T)


@pytest.mark.parametrize(
    ("key", "value"),
    [
        ("device", "other"),
        ("registration", "new"),
        ("grant", ""),
        ("outside", 1),
        ("audit.selectionRevision", True),
        ("audit.allocatedBytes", 801),
        ("audit.version", True),
        ("audit.idleSeconds", WEEK - 1),
        ("audit.proposalSeq", 10),
        ("audit.proposedAt", T),
        ("record.proposed.seq", 9.0),
        ("record.moved.seq", True),
        ("record.through", 9),
        ("record.sample.rows", 0),
        ("record.sample.interrupted", 1),
        ("record.sample.interrupted", True),
        ("record.sample.selectionRevision", 8),
        ("record.sample.offer", "bad"),
        ("watch.rows", 1),
        ("watch.move_seq", 9),
        ("watch.seq", 10),
        ("watch.start", 0),
        ("watch.continuous", 1),
        ("watch.ref", "/a/path"),
        ("watch.through", T + 1),
        ("watch.first", []),
        ("watch.first", [T - 3 * DAY, 10, "hit"]),
        ("watch.first", [T - 3 * DAY, 14, "hit"]),
        ("watch.first", [T - 3 * DAY, 11, "seal-10-86400"]),
        ("watch.first", [T - 3 * DAY, 11, ""]),
        ("watch.first", [T, 11, "hit"]),
        ("watch.first", [1, 2, 3, 4]),
        ("watch.first", [T - 3 * DAY, 11.0, "hit"]),
        ("watch.first", [T - 3 * DAY, 11, "x@y"]),
        ("watch.extra", "not included"),
    ],
)
def test_strict_json(key, value):
    row = wire()
    fields = key.split(".")
    item = row
    for sub in fields[:-1]:
        item = item[sub]
    item[fields[-1]] = value
    with pytest.raises(ValueError):
        feed.decode(body(row), now=T)


def test_ambiguous_encoding_and_integer_forms():
    data = body(wire())
    for raw in [
        data.replace(b'"device":"A"', b'"device":"A","device":"A"'),
        data.replace(b'"rows":2', b'"rows":2,"rows":2'),
        data.replace(b'"through":10', b'"through":1e1'),
        data.replace(b'"through":10', b'"through":NaN'),
        data.replace(b'"through":10', b'"through":9223372036854775808'),
        data.replace(b'"selectionRevision":9', b'"selectionRevision":-0'),
        data.decode().encode("utf-16"),
        b"[]",
        b"not JSON",
        b"\xff",
    ]:
        with pytest.raises(ValueError):
            feed.decode(raw, now=T)


class Pair:
    """No product access. An isolated fixture like test_cache_trial_host, in ref only."""

    def __init__(self, path):
        self.path = path
        self.version = 1
        self.allowed = True
        self.log = []
        self.reopen()

    def reopen(self):
        if hasattr(self, "db"):
            self.db.db.close()
        self.db = Core(self.path, "ref")
        cache_host.connect(self.db, self.pump)
        self.host = cache_host.CacheHost.start(self.db)
        self.trial = Trial(self.db, S.device)

    def pump(self, owner):
        self.log.append(self.operation(owner))

    def call(self, operation):
        self.operation = operation
        before = len(self.log)
        self.host.poll()
        assert len(self.log) == before + 1
        return self.log[-1]

    def current(self, action):
        actor = {"propose": S.proposer, "review": S.reviewer}.get(action)
        return bridge.Access(S, self.version, self.allowed, actor)

    def setup_trial(self):
        # These four inputs are test doubles in the temporary Core only.
        # No actual statement, timer, grant or prior history is imported.
        prior = wire(90, moved=T - 10 * DAY)
        prior["audit"]["proposalSeq"] = prior["record"]["proposed"]["seq"] = 1
        prior["record"]["moved"]["seq"] = prior["record"]["through"] = 2
        prior["watch"].update(move_seq=2, seq=3)
        old = feed.decode(body(prior), now=T)
        history = bridge.Feed(S, (old,), True)
        for action, at, value in (
            (
                "propose",
                T - WEEK - 5,
                bridge.Statement(
                    S, S.proposer, "proposal-item", 2, '{"cache.min_idle_days":3}'
                ),
            ),
            (
                "review",
                T - WEEK - 4,
                bridge.Statement(S, S.reviewer, "review-item", 2, True),
            ),
            ("simulate", T - 1, history),
            ("activate", T, history),
        ):

            def operation(host):
                return host.cache_rule(
                    action, now=at, current=self.current, read=lambda: value
                )

            assert self.call(operation)
        self.version = 2
        assert self.trial.read()["start"] == T

    def observe(self, binding, *, current=None, manifest=None, read=None):
        return self.call(
            lambda owner: feed.observe(
                owner,
                now=binding.now,
                current=current or self.current,
                manifest=manifest or binding.manifest,
                read=read or binding.read,
            )
        )


@pytest.fixture
def pair(tmp_path):
    p = Pair(tmp_path / "synthetic.db")
    p.setup_trial()
    yield p
    p.db.db.close()


def proof(row):
    # Independent parent event shape used by the existing local C7 reader.
    record = row["record"]
    s, m, p = record["sample"], record["moved"], record["proposed"]
    key = s["offer"]
    origin = dict(device=S.device, registration=S.registration)
    events = [
        dict(origin, kind="proposal", source="proposal_log", id=key, **p),
        dict(
            origin,
            kind="move",
            source="cache_receipt",
            id=key,
            proposal=key,
            **m,
            completed=True,
            receipt_rows=s["rows"],
            allocated_bytes=s["allocatedBytes"],
            observation_invalid=s["interrupted"],
            interrupted=s["interrupted"],
        ),
    ]
    w = row["watch"]
    if w:
        if w["first"] is not None:
            at, seq, ref = w["first"]
            events.append(
                dict(
                    origin,
                    kind="regen",
                    source="regeneration",
                    id=ref,
                    move=key,
                    at=at,
                    seq=seq,
                    reliable=True,
                )
            )
        events.append(
            dict(
                origin,
                kind="coverage",
                source="continuous_observation",
                id=w["ref"],
                move=key,
                at=w["through"],
                seq=w["seq"],
                continuous=True,
                reliable=True,
            )
        )
    return events


class Binding:
    def __init__(self, *rows, now=END):
        self.now = now
        self.reads = []
        self.lookups = 0
        self.sources = {}
        windows = {1: [], 2: []}
        events = []
        for row in rows:
            audit = row["audit"]
            key, v = audit["offer"], audit["version"]
            project = "project-" + key[-1]
            survey = dict(
                phase="baseline" if v == 1 else "trial",
                measuredAt=float(audit["proposedAt"]),
                checkedAt=audit["proposedAt"] + 0.5,
                proposalSeq=audit["proposalSeq"],
                idleSeconds=audit["idleSeconds"],
                days=7 if v == 1 else 3,
                version=v,
                current=v,
                sequence=2 if v == 1 else 4,
            )
            original = feed._Original(S, project, True, now, now + 500, survey)
            self.sources[key] = (original, body(row))
            windows[v].append((key, project, row["record"]["through"]))
            events.extend(proof(row))
        self.snapshot = feed._Manifest(
            S,
            2,
            "proposal-item",
            "review-item",
            now,
            now + 500,
            100,
            feed._Period(T - WEEK, T, True, tuple(windows[1])),
            feed._Period(T, END, True, tuple(windows[2])),
            tuple(sorted(events, key=lambda e: e["seq"])),
        )

    def manifest(self):
        self.lookups += 1
        return self.snapshot

    def read(self, offer):
        self.reads.append(offer)
        return self.sources[offer]


def late(**changes):
    return wire(2, moved=END - 100, version=2, **changes)


def test_official_host_seals_and_reopens_without_replaying_decisions(pair):
    early = Binding(wire(), late(span=100))
    result, events = pair.observe(early)
    assert early.lookups == 2 and len(early.reads) == 4
    assert result["report"]["before"]["rate"] == [0, 1]
    assert result["report"]["after"]["rate"] is None
    assert len(result["report"]["after"]["unripe"]) == 1
    assert result["survey"]["days"] == 7 and result["report"]["decision"] is None
    assert [e["receipt_rows"] for e in events if e["kind"] == "move"] == [2, 2]
    assert pair.trial.read()["sealed"]
    pair.reopen()
    next_row = late(first=101)
    # A later watermark and first event issued after the earlier seal (seq 22).
    next_row["watch"]["first"][1] = 23
    full = Binding(wire(), next_row, now=END + DAY - 100)
    final, events = pair.observe(full)
    assert final["report"]["after"]["rate"] == [1, 1] and final["rolled_back"]
    state = pair.trial.read()
    pair.reopen()
    pair.version = 1
    assert pair.observe(full) is None  # the old manifest claims revision 2
    assert pair.trial.read() == state
    full.snapshot = replace(full.snapshot, current=1)
    replay, replay_events = pair.observe(full)
    assert (
        replay_events == events
        and replay["rolled_back"] is False
        and pair.trial.read() == state
    )
    assert sum(e["action"] == "rollback" for e in state["events"]) == 1
    for table in (
        "approval_requests",
        "approval_decisions",
        "receipts",
        "events",
        "node_runs",
        "preferences",
        "tools",
        "bridge_queue",
    ):
        assert pair.db.q(f"SELECT COUNT(*) FROM {table}")[0][0] == 0


@pytest.mark.parametrize(
    ("first", "span", "rate"),
    [
        (0, DAY, [1, 1]),
        (DAY - 1, DAY, [1, 1]),
        (DAY, DAY, [0, 1]),
        (DAY + 1, DAY + 1, [0, 1]),
        (None, DAY, [0, 1]),
    ],
)
def test_exact_original_time_and_one_whole_receipt(pair, first, span, rate):
    source = Binding(
        wire(first=0), wire(2, moved=T + 2, version=2, first=first, span=span)
    )
    report, events = pair.observe(source)
    assert report["report"]["after"]["rate"] == rate
    assert report["report"]["decision"] == "keep"
    assert len([e for e in events if e["kind"] == "move"]) == 2
    assert len([e for e in events if e["kind"] == "regen"]) == 1 + int(
        first is not None
    )
    previous = pair.trial.read()
    assert pair.observe(source) == (report, events)
    assert pair.trial.read() == previous


@pytest.mark.parametrize(
    ("span", "interrupted"), [(None, False), (None, True), (200, False)]
)
def test_no_watch_or_interruption_or_unfinished_day_is_not_a_negative(
    pair, span, interrupted
):
    source = Binding(
        wire(span=span, interrupted=interrupted), wire(2, moved=T + 2, version=2)
    )
    report, _ = pair.observe(source)
    assert report["report"]["before"]["rate"] is None
    assert report["report"]["before"]["missing"] == [wire()["audit"]["offer"]]
    assert report["report"]["decision"] is None and report["survey"]["days"] == 7


def both():
    return Binding(wire(first=1), wire(2, moved=T + 2, version=2, first=0))


def held(p, binding, **changes):
    old = p.trial.read()
    assert p.observe(binding, **changes) is None
    assert p.trial.read() == old


@pytest.mark.parametrize(
    ("key", "value"),
    [
        ("scope", replace(S, selection=10)),
        ("scope", replace(S, device="B")),
        ("scope", replace(S, registration="other")),
        ("scope", replace(S, grant="reissued")),
        ("scope", replace(S, evidence="other-publication")),
        ("scope", replace(S, proposal="other-plan")),
        ("scope", replace(S, reviewer="other")),
        ("proposal_source", "new"),
        ("review_source", "old-publication"),
        ("checked_at", END - 1),
        ("expires", END),
        ("current", 1),
    ],
)
def test_manifest_must_be_reauthorized_before_any_entry(pair, key, value):
    source = both()
    source.snapshot = replace(source.snapshot, **{key: value})
    held(pair, source)
    assert source.reads == []


@pytest.mark.parametrize("which", ["before", "after"])
@pytest.mark.parametrize(
    "issue",
    ["not-complete", "missing", "duplicate-other-project", "other-start", "other-end"],
)
def test_two_exact_periods_are_independently_required(pair, which, issue):
    source = both()
    period = getattr(source.snapshot, which)
    defect = {
        "not-complete": {"complete": False},
        "missing": {"offers": ()},
        "duplicate-other-project": {
            "offers": period.offers
            + ((period.offers[0][0], "different", period.offers[0][2]),)
        },
        "other-start": {"start": period.start - 1},
        "other-end": {"end": period.end + 1},
    }
    source.snapshot = replace(
        source.snapshot, **{which: replace(period, **defect[issue])}
    )
    held(pair, source)
    assert source.reads == []


@pytest.mark.parametrize(
    ("kind", "field", "value"),
    [
        ("move", "completed", False),
        ("move", "completed", 1),
        ("move", "receipt_rows", 1),
        ("move", "allocated_bytes", 801),
        ("move", "at", T),
        ("move", "interrupted", True),
        ("proposal", "seq", 7),
        ("proposal", "at", T - 99),
        ("regen", "at", T),
        ("regen", "id", "other"),
        ("coverage", "continuous", False),
        ("coverage", "reliable", 1),
        ("coverage", "seq", 101),
    ],
)
def test_common_ledger_stamps_must_match_all_events(pair, kind, field, value):
    source = both()
    row = next(e for e in source.snapshot.events if e["kind"] == kind)
    row[field] = value
    held(pair, source)
    if field == "completed":
        assert not source.reads


@pytest.mark.parametrize(
    "case", ["missing", "reorder", "duplicate", "alias", "low-bound", "crossed"]
)
def test_independent_device_order_and_coverage_are_required(pair, case):
    source = both()
    events = source.snapshot.events
    if case == "missing":
        events = events[:-1]
    elif case == "reorder":
        events = events[::-1]
    elif case == "duplicate":
        events = events + events[:1]
    elif case == "alias":
        # Both individual records seem sound. A common source reference was reused.
        old = wire(first=1)
        new = wire(2, moved=T + 2, version=2, first=0)
        new["watch"]["ref"] = old["watch"]["ref"]
        source = Binding(old, new)
        events = source.snapshot.events
    elif case == "low-bound":
        source.snapshot = replace(source.snapshot, through=23)
    else:
        # Sequences of the same device must agree with original time across offers.
        source = Binding(wire(3), wire(2, moved=T + 2, version=2))
        events = source.snapshot.events
    source.snapshot = replace(source.snapshot, events=events)
    held(pair, source)


@pytest.mark.parametrize(
    ("key", "value"),
    [
        ("scope", replace(S, grant="new")),
        ("scope", replace(S, proposal="new")),
        ("scope", replace(S, registration="new")),
        ("approved", False),
        ("approved", 1),
        ("project", "another"),
        ("expires", END),
        ("checked_at", END + 1),
    ],
)
def test_current_project_and_successful_approval_are_independent(pair, key, value):
    source = both()
    offer = next(iter(source.sources))
    original, raw = source.sources[offer]
    source.sources[offer] = (replace(original, **{key: value}), raw)
    held(pair, source)


@pytest.mark.parametrize(
    ("key", "value"),
    [
        ("phase", "pending"),
        ("measuredAt", T - 123),
        ("measuredAt", float("nan")),
        ("checkedAt", T),
        ("checkedAt", True),
        ("proposalSeq", 8),
        ("idleSeconds", WEEK + 1),
        ("days", 3),
        ("version", True),
        ("current", 2),
        ("sequence", 0),
        ("sequence", 4),
    ],
)
def test_original_selection_reason_must_match_receipt_and_rule_history(
    pair, key, value
):
    source = both()
    offer = next(iter(source.sources))
    original, _ = source.sources[offer]
    original.survey[key] = value
    held(pair, source)


@pytest.mark.parametrize(
    "case",
    [
        "no-manifest",
        "read-missing",
        "project-rebind",
        "expired",
        "lease-shortened",
        "raw-replaced",
        "current-revoked",
        "unauthorized",
        "membership-change",
    ],
)
def test_second_read_cannot_commit_new_membership_or_permissions(pair, case):
    source = both()

    def manifest():
        current = source.manifest()
        if case == "no-manifest":
            return None
        if source.lookups == 2:
            if case == "expired":
                return replace(current, expires=END)
            if case == "lease-shortened":
                return replace(current, expires=END + 1)
            if case == "project-rebind":
                key = current.before.offers[0][0]
                side, raw = source.sources[key]
                source.sources[key] = (replace(side, project="rebound"), raw)
                return replace(
                    current,
                    before=replace(
                        current.before,
                        offers=((key, "rebound", current.before.offers[0][2]),),
                    ),
                )
            if case == "membership-change":
                return replace(current, after=replace(current.after, offers=()))
        return current

    def read(key):
        side, raw = source.read(key)
        if source.lookups == 2:
            if case == "raw-replaced":
                val = json.loads(raw)
                val["record"]["through"] += 1
                return side, body(val)
            if case == "read-missing":
                return None
            if case == "current-revoked":
                pair.allowed = False
        return side, raw

    if case == "unauthorized":
        pair.allowed = False
    held(pair, source, manifest=manifest, read=read)
    if case in ("no-manifest", "unauthorized"):
        assert not source.reads
    else:
        assert source.lookups == 2


def test_only_current_pair_and_existing_trial_can_read(tmp_path):
    p = Pair(tmp_path / "no-trial.db")
    source = both()
    assert p.observe(source) is None and not source.reads and not source.lookups
    assert (
        feed.observe(
            p.host,
            now=END,
            current=p.current,
            manifest=source.manifest,
            read=source.read,
        )
        is None
    )
    assert not source.reads and not source.lookups
    assert not p.db.q("SELECT * FROM store_items")
    p.db.db.close()


def test_retry_whole_receipt_and_empty_second_period(pair):
    source = Binding(wire())
    old = source.snapshot.before
    source.snapshot = replace(
        source.snapshot, before=replace(old, offers=old.offers * 2)
    )
    result, _ = pair.observe(source)
    assert result["report"]["before"]["rate"] == [0, 1]
    assert result["report"]["after"]["rate"] is None
    assert result["report"]["decision"] is None
    assert len(source.reads) == 2 and len(pair.trial.read()["members"]) == 1


def test_late_replacements_and_no_backfill_after_reopen(pair):
    original = Binding(wire(span=200), late(span=100))
    first, _ = pair.observe(original)
    assert first["report"]["before"]["missing"]
    pair.reopen()
    held(pair, Binding(wire(span=200)))
    held(pair, Binding(wire(span=200), wire(3, moved=T + DAY, version=2)))
    held(pair, Binding(wire(span=200), late(span=None)))
    # Even a later complete observation cannot fill a pre-close gap.
    matured = Binding(wire(), late(), now=END + DAY)
    result, _ = pair.observe(matured)
    assert (
        result["report"]["before"]["missing"] and result["report"]["decision"] is None
    )


def test_start_end_and_pending_not_yet_closed(pair):
    first = wire(moved=T - WEEK)
    new = wire(2, moved=T + 2, version=2)
    interim = Binding(first, new, now=T + DAY + 2)
    result, _ = pair.observe(interim)
    assert result["report"]["before"]["rate"] == [0, 1]
    assert result["report"]["decision"] is None and not pair.trial.read()["sealed"]
    held(pair, Binding(first, wire(2, moved=END, version=2, span=0)))
    held(
        pair, Binding(first, wire(2, moved=T, version=2))
    )  # proposed before activation
    new["audit"]["proposedAt"] = new["record"]["proposed"]["at"] = T
    new["record"]["moved"]["at"] = new["watch"]["start"] = T
    # Changing an existing receipt's completion at the boundary is not allowed.
    held(pair, Binding(first, new))


def test_new_window_starts_at_completion_including_same_second(pair):
    row = wire(2, moved=T, version=2, first=0)
    row["audit"]["proposedAt"] = row["record"]["proposed"]["at"] = T
    source = Binding(wire(moved=T - WEEK), row)
    report, events = pair.observe(source)
    assert report["report"]["after"]["rate"] == [1, 1]
    assert [(e["kind"], e["seq"]) for e in events if e["at"] == T] == [
        ("proposal", 19),
        ("move", 20),
        ("regen", 21),
    ]


def test_untrusted_event_before_reopening_and_expired_access(pair):
    source = both()
    pair.allowed = False
    held(pair, source)
    assert source.lookups == 0
    pair.allowed = True
    result, _ = pair.observe(source)
    assert result["report"]["decision"] == "keep"
    pair.reopen()
    source.snapshot = replace(source.snapshot, expires=END)
    held(pair, source)
    source.snapshot = replace(source.snapshot, expires=END + 500)
    pair.allowed = False
    held(pair, source)


@pytest.mark.parametrize(
    "case",
    [
        "scope",
        "selection",
        "missing-raw",
        "early-watch",
        "changed-order",
        "clock",
        "late-before",
        "wrong-version",
        "lost-watch",
        "lost-first",
        "extra-rows",
    ],
)
def test_incoherent_authorized_response_never_writes_a_verdict(pair, case):
    source = both()
    offer = next(iter(source.sources))
    original, data = source.sources[offer]
    entry = json.loads(data)
    if case == "scope":
        entry["grant"] = "another"
    elif case == "selection":
        entry["audit"]["selectionRevision"] = entry["record"]["sample"][
            "selectionRevision"
        ] = 10
    elif case == "missing-raw":
        del entry["record"]
    elif case == "early-watch":
        entry["watch"]["through"] = entry["record"]["moved"]["at"] - 1
    elif case == "changed-order":
        entry["record"]["through"] = source.snapshot.through + 1
    elif case == "clock":
        original.survey["checkedAt"] = END + 1
    elif case == "late-before":
        entry["record"]["moved"]["at"] = T
    elif case == "wrong-version":
        entry["audit"]["version"] = 2
    elif case == "lost-watch":
        entry["watch"] = None
    elif case == "lost-first":
        entry["watch"]["first"] = None
    else:
        entry["record"]["sample"]["rows"] = entry["watch"]["rows"] = 3
    source.sources[offer] = (original, body(entry))
    held(pair, source)


@pytest.mark.parametrize(
    "change", ["seal-space", "event-space", "blank", "private-path"]
)
def test_only_the_opaque_source_ids_accepted_by_swift_are_valid(change):
    row = wire(first=1)
    if change == "seal-space":
        row["watch"]["ref"] = "untrusted text"
    elif change == "event-space":
        row["watch"]["first"][2] = "text here"
    elif change == "blank":
        row["watch"]["ref"] = " "
    else:
        row["watch"]["ref"] = "private/path"
    with pytest.raises(ValueError):
        feed.decode(body(row), now=T)


def test_declared_whole_ledger_cannot_advance_mid_snapshot(pair):
    source = both()
    # Confirmed C4 through value is independent of the later common order.
    key = next(iter(source.sources))
    fact, raw = source.sources[key]
    row = json.loads(raw)
    row["record"]["through"] += 1
    source.sources[key] = (fact, body(row))
    held(pair, source)


def test_different_active_revision_stops_existing_trial_without_read_or_reactivation(
    pair,
):
    source = both()
    pair.version = 3
    assert pair.observe(source) is None
    stopped = pair.trial.read()
    assert stopped["superseded"] and "verdict" not in stopped
    assert not stopped["members"] and not source.reads and not source.lookups
    pair.reopen()
    pair.version = 2
    held(pair, source)
    assert not source.reads and not source.lookups


def test_restart_does_not_reuse_a_saved_complete_watch_when_input_disappears(pair):
    source = both()
    report, _ = pair.observe(source)
    assert report["report"]["decision"] == "keep"
    pair.reopen()
    held(pair, Binding(wire(span=None), wire(2, moved=T + 2, version=2, first=0)))
    held(
        pair,
        Binding(
            wire(first=1), wire(2, moved=T + 2, version=2, span=None, interrupted=True)
        ),
    )
    held(pair, source, manifest=lambda: None)
    held(pair, source, read=lambda _: None)
    assert pair.observe(source)[0]["report"] == report["report"]


def test_explicit_scope_change_mid_offer_and_sealed_member_admission(pair):
    source = Binding(wire(), late(span=100))
    original = pair.trial.read()
    calls = []

    def moved(action):
        calls.append(action)
        first = pair.current(action)
        return (
            first
            if len(calls) == 1
            else replace(first, scope=replace(S, grant="replaced"))
        )

    assert pair.observe(source, current=moved) is None
    assert calls == ["observe", "observe"] and pair.trial.read() == original
    assert pair.observe(source)
    pair.reopen()
    added = wire(3, moved=END - 50, version=2, span=None)
    held(pair, Binding(wire(), late(span=100), added))
