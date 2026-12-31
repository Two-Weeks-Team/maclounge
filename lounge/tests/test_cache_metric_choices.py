"""One local C8 pump, authenticated stand-ins, no app or external source."""

from dataclasses import asdict, replace
from base64 import b64encode
import pytest
from pathlib import Path
import os
import test_cache_trial_host as c7_cases
import json

from cottage.core import Core
from lounge import cache_host, cache_metrics as metrics, cache_metric_choices as choices
from lounge.cache_trial import WEEK

book = c7_cases.book
paired = c7_cases.paired

START = 1_893_456_000
END = START + WEEK
SCOPE = metrics.Scope("A", "P", "I", "epoch", 9)


def query(book, grant, data, *, current=None, read=None, **kwargs):
    def pump(host):
        calls.append(
            metrics.summary(
                host,
                scope=SCOPE,
                start=START,
                as_of=END,
                current=current or (lambda: grant),
                read=read or (lambda: data),
                **kwargs,
            )
        )

    calls = []
    core = (
        Core(book.path, book.backend) if isinstance(book, Core) else Core(book, "ref")
    )
    cache_host.connect(core, pump)
    owner = cache_host.CacheHost.start(core)
    before = core.db.total_changes if core.backend == "ref" else None
    owner.poll()
    if before is not None:
        assert before == core.db.total_changes
        core.db.close()
    (result,) = calls
    return result


def one_move():
    offer = "11111111-2222-4333-8444-5555555555AB"
    row = dict(
        sample=dict(
            offer=offer,
            selectionRevision=9,
            rows=1,
            allocatedBytes=800,
            interrupted=False,
        ),
        proposed=dict(at=START + 300, seq=50),
        moved=dict(at=START + 310, seq=51),
        unresolved=False,
    )
    return metrics.Grant(SCOPE, True, True, 60, (offer,)), metrics.Records(
        dict(scope=asdict(SCOPE), through=60, receipts=[row], plans=[])
    )


def test_v1_default_and_explicit_version(tmp_path):
    book = tmp_path / "one.db"
    first = query(book, *one_move())
    expected = dict(
        version=1,
        fromUTC=START,
        untilUTC=END,
        asOfUTC=END,
        observed=dict(moves=1, movedBytes=800, unknown24h=1),
    )
    assert first == json.dumps(expected, sort_keys=True, separators=(",", ":")).encode()
    assert query(book, *one_move(), format_version=2) == first.replace(
        b'"version":1', b'"version":2'
    )


def test_original_confirmation_required(tmp_path):
    cases = confirmed()
    raw = query(
        tmp_path / "two.db", *one_move(), format_version=2, choices=cases.source()
    )
    result = json.loads(raw)
    assert result["spent"] == {"iphoneSeconds": 17, "rejectedProposals": 2}
    assert result["observed"]["confirmedChoices"] == 3
    assert result["observed"]["answeredProposals"] == 3
    assert cases.reads == 2


BINDING = choices.Binding(
    SCOPE,
    "person",
    "tag",
    "owner",
    "weekly",
    "continuous",
    START * 1000 - 100000,
    "common-source",
)


def publication(index, proposal, at, seq, *, offer=None):
    key = offer or f"00000000-1111-2222-3333-{index:012d}"
    target = b64encode(bytes([index + 1]) * 32).decode()
    card = choices.Card(
        BINDING, key, target, proposal, f"c{index}", "g", f"d{index}", "v1"
    )
    return choices.Publication(
        card, f"source{index}", START + at, seq, (START + at + 600) * 1000
    )


def point(at, seq):
    return choices.Point("continuous", (START + at) * 1000, (100 + at) * 1000, seq)


class Case:
    def __init__(self, grant, records):
        self.grant = grant
        self.records = records
        self.reads = 0
        self.checks = 0

    def current(self):
        self.checks += 1
        return self.grant

    def read(self):
        self.reads += 1
        return self.records

    def source(self):
        return choices.Source(self.grant, self.current, self.read, lambda: END * 1000)


def confirmed():
    pubs = (
        publication(0, "K0", -100, 5),
        publication(1, "K2", 10, 14),
        publication(2, "K3", 20, 18),
    )
    access = choices.Access(
        BINDING,
        "request",
        START,
        END,
        60,
        (START - 1000) * 1000,
        (END + 100) * 1000,
        (END + 300) * 1000,
        True,
        True,
        True,
        True,
        True,
        True,
        True,
        pubs,
    )
    phone, mac = [], []
    for pub, first, saved, rejected in zip(
        pubs,
        [(-5, 6), (11, 15), (21, 19)],
        [(0, 9), (18, 17), (26, 20)],
        [True, False, True],
    ):
        c = pub.card
        phone.append(
            choices.Observation(c, pub.source, point(*first), point(*saved), rejected)
        )
        answer = choices.Answer(c.offer, c.target, SCOPE.selection, not rejected)
        mac.append(
            choices.Confirmation(
                c, pub.source, END, answer, "kept" if rejected else "accepted"
            )
        )
    return Case(access, choices.Records(tuple(phone), tuple(mac)))


def committed(pair, *, regen=True):
    """Actual C7 Trial, two mature moves. No C4 move for a rejected offer."""
    from test_cache_followup import receipt
    from test_cache_metrics import trial_inputs

    p = pair
    assert p.call("propose", START - 900, p.statement()) is True
    assert p.call("review", START - 800, p.statement(True)) is True
    assert p.call("simulate", START - 700, p.past())
    assert p.call("activate", START - 600, p.past()) is True
    p.version = 2
    rows = []
    posts = []
    for i, name, issued, seq, moved, move_seq, delay, creation, coverage in (
        (4, "K", -300, 4, 0, 8, 86399, 29, 30),
        (5, "Ki", 259700, 34, 260000, 38, 0, 39, 41),
    ):
        r = receipt(i, START + moved, 2, delay)
        watch = replace(
            r.watch,
            move_seq=move_seq,
            seq=coverage,
            first=(START + moved + delay, creation, "new" + name) if regen else None,
        )
        r = replace(
            r, proposed=START + issued, proposal_seq=seq, seq=move_seq, watch=watch
        )
        rows.append(p.entry(r))
        posts.append(publication(i, name, issued, seq, offer=r.offer))
    feed = p.feed(*rows)
    assert p.call("observe", END, feed)
    return trial_inputs(p, feed), tuple(posts)


def wire(label, value):
    if folder := os.getenv("C8_V2"):
        (Path(folder) / (label + ".wire")).write_bytes(value)


def test_weekly_union_requires_both_populations_and_original_links(paired):
    core, links = committed(paired)
    case = confirmed()
    before = paired.trial.read()
    path = paired.db

    baseline = query(path, *core, format_version=1, choices=case.source())
    assert case.reads == case.checks == 0
    assert json.loads(baseline)["spent"] == {"regeneratedProposals": 2}
    wire("v1", baseline)
    missing = query(path, *core, format_version=2, choices=case.source())
    assert json.loads(missing)["spent"] == dict(
        iphoneSeconds=17, rejectedProposals=2, regeneratedProposals=2
    )
    wire("no-links", missing)

    def with_links(links):
        case.grant = replace(case.grant, moves=links)
        case.records = replace(case.records, moves=links)
        return query(path, *core, format_version=2, choices=case.source())

    result = with_links(links)
    assert json.loads(result)["spent"] == dict(
        iphoneSeconds=17,
        rejectedProposals=2,
        regeneratedProposals=2,
        badProposalsObserved=4,
    )
    wire("complete", result)
    overlap = replace(links[0], card=replace(links[0].card, proposal="K0"))
    shared = with_links((overlap, links[1]))
    assert json.loads(shared)["spent"]["badProposalsObserved"] == 3
    wire("overlap", shared)
    assert paired.trial.read() == before


def test_revoked_source_cannot_resurrect_after_reconnect(tmp_path):
    path = tmp_path / "lost.db"
    base = query(path, *one_move(), format_version=2)
    c = confirmed()
    live = c.grant
    source = c.source()
    assert query(path, *one_move(), choices=source, format_version=2) != base
    c.grant = None
    assert query(path, *one_move(), choices=source, format_version=2) == base
    c.grant = live
    assert query(path, *one_move(), choices=source, format_version=2) == base


def test_expiry_between_record_reads_retires_source(tmp_path):
    path = tmp_path / "expiry.db"
    base = query(path, *one_move(), format_version=2)
    c = confirmed()
    source = c.source()
    source.clock = lambda: END * 1000 if c.reads == 0 else c.grant.authorized_until_ms
    assert query(path, *one_move(), choices=source, format_version=2) == base
    assert c.reads == 1


def v2(path, c, core=None):
    return query(path, *(core or one_move()), choices=c.source(), format_version=2)


def adjust_card(c, index, **fields):
    def update(items):
        updated = list(items)
        item = updated[index]
        updated[index] = replace(item, card=replace(item.card, **fields))
        return tuple(updated)

    c.grant = replace(c.grant, choices=update(c.grant.choices))
    c.records = replace(
        c.records, phone=update(c.records.phone), mac=update(c.records.mac)
    )


def test_direct_choices_without_any_moved_receipt_and_missing_first(tmp_path):
    path = tmp_path / "direct.db"
    empty = metrics.Grant(SCOPE, True, True, None, ()), metrics.Records(None)
    assert query(path, *empty) is None
    assert query(path, *empty, format_version=2) is None
    c = confirmed()
    valid = v2(path, c, empty)
    assert json.loads(valid)["observed"] == dict(
        confirmedChoices=3, answeredProposals=3
    )
    assert json.loads(valid)["spent"] == dict(iphoneSeconds=17, rejectedProposals=2)
    wire("no-moves", valid)
    one, *later = c.records.phone
    c.records = replace(c.records, phone=(replace(one, first=None), *later))
    partial = v2(path, c, empty)
    assert json.loads(partial)["spent"] == {"rejectedProposals": 2}
    wire("display-gap", partial)
    # Same UTC second and different verified original event numbers.
    c.grant = replace(c.grant, choices=c.grant.choices[:1])
    c.records = replace(
        c.records, phone=(replace(one, first=point(0, 6)),), mac=c.records.mac[:1]
    )
    zero = v2(path, c, empty)
    assert json.loads(zero)["spent"] == dict(iphoneSeconds=0, rejectedProposals=1)
    wire("zero", zero)


def test_same_original_replay_reordering_and_two_distinct_cards_one_proposal(tmp_path):
    path = tmp_path / "one.db"
    c = confirmed()
    adjust_card(c, 2, proposal="K0")
    once = v2(path, c)
    d = json.loads(once)
    assert d["spent"] == dict(iphoneSeconds=17, rejectedProposals=1)
    assert (
        d["observed"]["confirmedChoices"] == 3
        and d["observed"]["answeredProposals"] == 2
    )
    records = c.records
    repeated = replace(records, phone=records.phone[::-1] * 2, mac=records.mac * 3)
    source = c.source()
    source.read = iter([records, repeated]).__next__
    assert query(path, *one_move(), format_version=2, choices=source) == once
    assert query(path, *one_move(), format_version=2, choices=c.source()) == once


@pytest.mark.parametrize("part", ["first", "saved", "both"])
def test_exact_millisecond_membership_never_rounds_to_seconds(tmp_path, part):
    c = confirmed()

    def precise(value):
        return replace(value, utc_ms=value.utc_ms + 1, uptime_ms=value.uptime_ms + 1)

    record, *rest = c.records.phone
    change = {
        k: precise(getattr(record, k))
        for k in ("first", "saved")
        if part in (k, "both")
    }
    c.records = replace(c.records, phone=(replace(record, **change), *rest))
    d = json.loads(v2(tmp_path / "fractional.db", c))
    assert d["spent"] == dict(rejectedProposals=2)


@pytest.mark.parametrize(
    "change",
    [
        dict(shared=False),
        dict(cache_shared=False),
        dict(active=False),
        dict(may_retain=False),
        dict(may_measure=False),
        dict(may_decide=False),
        dict(complete=False),
        dict(shared=1),
        dict(through=59),
        dict(through=True),
        dict(start=START + 1),
        dict(as_of=END + 1),
        dict(retained_until_ms=END * 1000),
        dict(authorized_until_ms=END * 1000),
        dict(authorized_from_ms=START * 1000),
        dict(request=""),
        dict(choices=()),
    ],
)
def test_stale_or_unauthorized_choices_preserve_only_the_independent_base(
    tmp_path, change
):
    c = confirmed()
    c.grant = replace(c.grant, **change)
    path = tmp_path / "invalid.db"
    assert v2(path, c) == query(path, *one_move(), format_version=2)


@pytest.mark.parametrize(
    "key,value",
    [
        ("device", "B"),
        ("registration", "other"),
        ("phone", "other"),
        ("grant", "old"),
        ("selection", 10),
        ("selection", True),
        ("phone", ""),
        ("registration", "P2"),
    ],
)
def test_wrong_approved_scope_never_reads_phone(tmp_path, key, value):
    c = confirmed()
    changed = replace(SCOPE, **{key: value})
    c.grant = replace(c.grant, binding=replace(BINDING, scope=changed))
    path = tmp_path / "scope.db"
    assert v2(path, c) == query(path, *one_move(), format_version=2)
    assert c.reads == 0


@pytest.mark.parametrize(
    "change",
    [
        dict(id="next"),
        dict(generation="expired"),
        dict(digest="new"),
        dict(edition="v2"),
        dict(target=b64encode(bytes([99]) * 32).decode()),
        dict(proposal="K2"),
        dict(binding=replace(BINDING, user="other")),
        dict(binding=replace(BINDING, tag="old")),
        dict(binding=replace(BINDING, role="observer")),
        dict(binding=replace(BINDING, purpose="execute")),
        dict(binding=replace(BINDING, issuer="transport")),
        dict(binding=replace(BINDING, timer="old")),
    ],
)
@pytest.mark.parametrize("which", ["phone", "mac", "publication"])
def test_independently_bound_card_fields(tmp_path, change, which):
    c = confirmed()
    if which == "publication":
        rows = c.grant.choices
        row = replace(rows[0], card=replace(rows[0].card, **change))
        c.grant = replace(c.grant, choices=(row, *rows[1:]))
    else:
        rows = getattr(c.records, which)
        row = replace(rows[0], card=replace(rows[0].card, **change))
        c.records = replace(c.records, **{which: (row, *rows[1:])})
    path = tmp_path / "card.db"
    assert v2(path, c) == query(path, *one_move(), format_version=2)


@pytest.mark.parametrize(
    "reason",
    [
        "no-first-order",
        "first-after",
        "wrong-timer",
        "drift",
        "negative-uptime",
        "no-order",
        "prepublication",
        "duplicate-order",
        "storage-expired",
        "future",
        "end-excluded",
        "unauthorized-cutoff",
        "ambiguous-choice",
        "other-source",
        "fast-tap",
        "same-original-different-seq",
        "changed-saved",
        "partial",
        "cancelled",
        "expired",
        "unknown",
        "notMoved",
        "working",
        "discarded",
        "bad-root",
        "missing-revision",
        "approval-conflict",
        "phone-mismatch",
        "missing-clock",
        "bad-target",
        "d3-only",
    ],
)
def test_unsupported_records_never_leave_a_partial_total(tmp_path, reason):
    path = tmp_path / "invalid.db"
    c = confirmed()
    first, *others = c.records.phone
    rec, *more = c.records.mac
    saved = first.saved
    post, *posts = c.grant.choices
    if reason == "no-first-order":
        first = replace(first, first=point(-5, 0))
    if reason == "first-after":
        first = replace(first, first=point(1, 6))
    if reason == "wrong-timer":
        first = replace(first, first=replace(first.first, timer="second"))
    if reason == "drift":
        saved = replace(saved, utc_ms=saved.utc_ms + 1)
    if reason == "negative-uptime":
        saved = replace(saved, uptime_ms=-1)
    if reason == "no-order":
        saved = replace(saved, seq=0)
    if reason == "prepublication":
        post = replace(post, proposed_at=START + 1)
    if reason == "duplicate-order":
        saved = replace(saved, seq=14)
    if reason == "storage-expired":
        post = replace(post, expires_ms=saved.utc_ms)
    if reason == "future":
        saved = point(WEEK + 1, 99)
    if reason == "end-excluded":
        # Otherwise consistent single answer exactly at the end of this week.
        post = replace(post, proposed_at=END - 100)
        first = replace(first, first=point(WEEK - 5, 6))
        saved = point(WEEK, 9)
        post = replace(post, expires_ms=(END + 500) * 1000)
        others, more, posts = [], [], []
    if reason == "unauthorized-cutoff":
        rec = replace(rec, as_of=END - 1)
    if reason == "ambiguous-choice":
        rec = replace(rec, original=replace(rec.original, approve=0))
    if reason == "other-source":
        rec = replace(rec, source="another")
    if reason == "fast-tap":
        others.append(replace(first, rejected=False))
    if reason == "same-original-different-seq":
        others.append(replace(first, saved=point(0, 10)))
    if reason == "changed-saved":
        saved = point(-1, 9)
    if reason == "partial":
        others.pop()
    if reason in (
        "cancelled",
        "expired",
        "unknown",
        "notMoved",
        "working",
        "discarded",
    ):
        rec = replace(rec, result=reason)
    if reason == "bad-root":
        rec = replace(rec, original=replace(rec.original, target="other"))
    if reason == "missing-revision":
        rec = replace(rec, original=replace(rec.original, revision=None))
    if reason == "approval-conflict":
        rec = replace(rec, original=replace(rec.original, approve=True))
    if reason == "phone-mismatch":
        first = replace(first, rejected=False)
    if reason == "missing-clock":
        saved = None
    if reason == "bad-target":
        post = replace(post, card=replace(post.card, target="bad"))
        first = replace(first, card=post.card)
        rec = replace(rec, card=post.card, original=replace(rec.original, target="bad"))
    c.grant = replace(c.grant, choices=(post, *posts))
    c.records = choices.Records((replace(first, saved=saved), *others), (rec, *more))
    if reason == "d3-only":
        c.records = replace(c.records, mac=())
    assert v2(path, c) == query(path, *one_move(), format_version=2)


def test_no_calls_for_default_and_no_acceptance_of_numbers_or_event_lists(tmp_path):
    path = tmp_path / "baseline.db"
    c = confirmed()
    default = query(path, *one_move())
    assert query(path, *one_move(), choices=c.source()) == default
    assert c.reads == c.checks == 0
    expected = query(path, *one_move(), format_version=2)
    for attempted in (
        {"iphoneSeconds": 17, "rejectedProposals": 2},
        [{"source": "iphone_display"}],
        c.records,
    ):
        assert query(path, *one_move(), format_version=2, choices=attempted) == expected
    for bad in (None, False, True, 0, 2.0, "2", 3):
        assert query(path, *one_move(), format_version=bad, choices=c.source()) is None


def test_separate_offer_matched_to_same_project_never_makes_decline_a_move(tmp_path):
    path = tmp_path / "conflict.db"
    c = confirmed()
    grant, data = one_move()
    key = c.grant.choices[0].card.offer
    grant = replace(grant, offers=(key,))
    row = data.batch["receipts"][0]
    row["sample"]["offer"] = key
    row["proposed"] = dict(at=START - 100, seq=5)
    assert v2(path, c, (grant, data)) == query(path, grant, data, format_version=2)
    record, *others = c.records.phone
    mac, *more = c.records.mac
    accepted = replace(
        mac, original=replace(mac.original, approve=True), result="accepted"
    )
    c.records = replace(
        c.records,
        phone=(replace(record, rejected=False), *others),
        mac=(accepted, *more),
    )
    assert json.loads(v2(path, c, (grant, data)))["spent"]["rejectedProposals"] == 1
    row["proposed"] = dict(at=START - 101, seq=5)
    assert v2(path, c, (grant, data)) == query(path, grant, data, format_version=2)


def test_observed_repeated_proposal_deduplicates_originals_in_v2(paired):
    core, links = committed(paired)
    c = confirmed()
    original, second = links
    repeated = replace(
        second, card=replace(second.card, proposal=original.card.proposal)
    )
    c.grant = replace(c.grant, moves=(original, repeated))
    c.records = replace(c.records, moves=(original, repeated))
    actual = json.loads(v2(paired.db, c, core))
    assert actual["spent"]["badProposalsObserved"] == 3
    assert actual["spent"]["regeneratedProposals"] == 1
    assert json.loads(query(paired.db, *core))["spent"]["regeneratedProposals"] == 2


@pytest.mark.parametrize(
    "change",
    [
        "revoke",
        "lost",
        "scope",
        "stale",
        "clock",
        "time-backwards",
        "card",
        "partial",
        "other-order",
        "other-owner",
        "retention",
        "purpose",
        "reading-error",
        "unsupported",
    ],
)
def test_second_source_cannot_fill_in_the_first(tmp_path, change):
    path = tmp_path / "changed.db"
    baseline = query(path, *one_move(), format_version=2)
    c = confirmed()
    source = c.source()

    def read():
        item = c.records
        c.reads += 1
        first, *others = item.phone
        if c.reads == 1:
            if change == "revoke":
                source.invalidate()
            if change == "lost":
                c.grant = None
            if change == "scope":
                c.grant = replace(c.grant, shared=False)
            if change == "stale":
                c.grant = replace(c.grant, request="new")
            if change == "retention":
                c.grant = replace(
                    c.grant, retained_until_ms=c.grant.retained_until_ms + 1
                )
            if change == "other-owner":
                c.grant = replace(c.grant, binding=replace(BINDING, user="second"))
            if change == "purpose":
                c.grant = replace(c.grant, binding=replace(BINDING, purpose="other"))
            return item
        if change == "card":
            return replace(item, phone=(replace(first, first=None), *others))
        if change == "partial":
            return replace(item, mac=item.mac[1:])
        if change == "other-order":
            return replace(item, phone=(replace(first, saved=point(0, 10)), *others))
        if change == "reading-error":
            raise OSError("synthetic unavailable")
        if change == "unsupported":
            return [{"rejectedProposals": 2}]
        return item

    source.read = read
    if change == "clock":
        source.clock = lambda: (END + 300) * 1000 if c.reads else END * 1000
    if change == "time-backwards":
        source.clock = lambda: END * 1000 + (0 if c.reads else 10)
    assert query(path, *one_move(), format_version=2, choices=source) == baseline


def test_revoke_on_last_check_or_while_disconnected(tmp_path):
    path = tmp_path / "last.db"
    baseline = query(path, *one_move(), format_version=2)
    c = confirmed()
    assert v2(path, c) != baseline
    before = c.checks
    c = confirmed()
    source = c.source()

    def current():
        value = c.current()
        return None if c.checks == before else value

    source.current = current
    assert query(path, *one_move(), format_version=2, choices=source) == baseline
    assert c.reads == 2
    calls = c.checks
    assert query(path, *one_move(), format_version=2, choices=source) == baseline
    assert c.checks == calls
    new = c.source()
    new.invalidate()
    assert query(path, *one_move(), format_version=2, choices=new) == baseline


def test_loss_of_primary_scope_holds_every_measurement_and_retires_source(tmp_path):
    c = confirmed()
    path = tmp_path / "scope.db"
    live, records = one_move()
    source = c.source()
    baseline = query(path, live, records, format_version=2)
    permissions = iter((live, live, replace(live, allowed=False)))
    assert (
        query(
            path,
            live,
            records,
            format_version=2,
            choices=source,
            current=permissions.__next__,
        )
        is None
    )
    assert query(path, live, records, format_version=2, choices=source) == baseline


def test_other_purpose_changes_mid_read_cannot_leak_totals(tmp_path):
    from test_cache_metric_journal import records as journal, row

    c = confirmed()
    path = tmp_path / "combined.db"
    log = tmp_path / "attempts.jsonl"
    log.write_text(json.dumps(row(START + 9, 250)) + "\n")
    with log.open("rb") as stream:
        grant, records = journal(stream)
        value = v2(path, c, (grant, records))
        assert json.loads(value)["spent"] == dict(
            iphoneSeconds=17, rejectedProposals=2, modelRequests=1, modelInputBytes=250
        )
        wire("separate-costs", value)

        def changed():
            result = c.read()
            with log.open("a") as writer:
                writer.write(json.dumps(row(START + 10, 10)) + "\n")
            return result

        source = c.source()
        source.read = changed
        assert query(path, grant, records, format_version=2, choices=source) is None


@pytest.mark.parametrize("result", ["cancelled", "expired", "unknown"])
def test_terminal_mac_record_cannot_reanimate_on_old_reply(tmp_path, result):
    before = confirmed()
    path = tmp_path / "retired.db"
    base = query(path, *one_move(), format_version=2)
    provider = before.source()
    old = before.records
    assert query(path, *one_move(), format_version=2, choices=provider) != base
    first, *other = old.mac
    before.records = replace(old, mac=(replace(first, result=result), *other))
    assert query(path, *one_move(), format_version=2, choices=provider) == base
    count = before.reads
    before.records = old
    assert query(path, *one_move(), format_version=2, choices=provider) == base
    assert before.reads == count


def test_base_revoked_during_read_stops_phone_access_immediately(tmp_path):
    path = tmp_path / "stop.db"
    c = confirmed()
    live, data = one_move()
    provider = c.source()

    def revoke():
        nonlocal live
        live = replace(live, allowed=False)
        return data

    assert (
        query(
            path,
            live,
            data,
            format_version=2,
            current=lambda: live,
            read=revoke,
            choices=provider,
        )
        is None
    )
    assert c.reads == 0
    assert provider.expected is None


def test_zero_rejections_and_measured_zero_regenerations_are_distinct_from_omission(
    paired,
):
    core, _ = committed(paired, regen=False)
    c = confirmed()
    d = json.loads(v2(paired.db, c, core))
    assert d["spent"] == dict(
        iphoneSeconds=17,
        rejectedProposals=2,
        regeneratedProposals=0,
        badProposalsObserved=2,
    )
    c.records = replace(
        c.records,
        phone=tuple(replace(row, rejected=False) for row in c.records.phone),
        mac=tuple(
            replace(
                row, original=replace(row.original, approve=True), result="accepted"
            )
            for row in c.records.mac
        ),
    )
    zero = v2(paired.db, c, core)
    assert json.loads(zero)["spent"] == dict(
        iphoneSeconds=17,
        rejectedProposals=0,
        regeneratedProposals=0,
        badProposalsObserved=0,
    )
    wire("measured-zero", zero)


def test_prior_separate_approval_in_same_second_honors_original_fraction(tmp_path):
    from test_cache_metric_receipts import RIGHT, sample
    from test_cache_metrics import inputs

    path = tmp_path / "precision.db"
    c = confirmed()

    def original(instant):
        row = sample("done")
        row.update(
            proposed=dict(at=START - 150, seq=3), moved=dict(at=START - 140, seq=4)
        )
        row["empty"].update(
            decidedAt=instant, completedAt=START + 2.50, measuredAt=START + 3
        )
        approval = replace(
            RIGHT,
            move_seq=4,
            decided_at=instant,
            decision_seq=8,
            completed_at=START + 2.50,
            completion_seq=10,
        )
        return inputs(row, decisions=(approval,))

    allowed = v2(path, c, original(START - 0.25))
    assert json.loads(allowed)["spent"]["iphoneSeconds"] == 17
    # The phone saved at START seq 9. A D3 decision at START+.25 seq 8
    # contradicts that order. Never flatten the D3 time to a whole second.
    conflict = original(START + 0.25)
    base = query(path, *conflict, format_version=2)
    assert json.loads(base)["earned"] == {"emptyDeltaBytes": 10}
    assert v2(path, c, conflict) == base


@pytest.mark.parametrize("change", ["answer", "saved", "first"])
def test_reconnecting_the_same_request_cannot_replace_both_samples(tmp_path, change):
    path = tmp_path / "again.db"
    core = one_move()
    base = query(path, *core, format_version=2)
    c = confirmed()
    source = c.source()
    initial = query(path, *core, format_version=2, choices=source)
    assert initial != base
    original = c.records
    c.records = replace(original, phone=original.phone[::-1] * 2, mac=original.mac * 2)
    assert query(path, *core, format_version=2, choices=source) == initial
    row, *rest = original.phone
    reply, *others = original.mac
    if change == "answer":
        row = replace(row, rejected=False)
        reply = replace(
            reply, original=replace(reply.original, approve=True), result="accepted"
        )
    if change == "saved":
        row = replace(row, saved=point(1, 9))
    if change == "first":
        row = replace(row, first=point(-1, 6))
    c.records = replace(original, phone=(row, *rest), mac=(reply, *others))
    assert query(path, *core, format_version=2, choices=source) == base
    c.records = original
    assert query(path, *core, format_version=2, choices=source) == base


def test_cancellation_observed_before_primary_read_fails_is_terminal(tmp_path):
    path = tmp_path / "unavailable.db"
    core = one_move()
    c = confirmed()
    source = c.source()
    original = c.records
    first, *rest = original.mac
    c.records = replace(original, mac=(replace(first, result="cancelled"), *rest))
    looks = iter((core[1], None))
    assert (
        query(path, *core, format_version=2, choices=source, read=looks.__next__)
        is None
    )
    c.records = original
    assert query(path, *core, format_version=2, choices=source) == query(
        path, *core, format_version=2
    )


def test_missing_display_does_not_suppress_an_independently_verified_overlap(paired):
    core, links = committed(paired)
    c = confirmed()
    first, *other = c.records.phone
    joint = replace(links[0], card=replace(links[0].card, proposal="K0"))
    members = (joint, links[1])
    c.grant = replace(c.grant, moves=members)
    c.records = replace(
        c.records, phone=(replace(first, first=None), *other), moves=members
    )
    result = v2(paired.db, c, core)
    assert json.loads(result)["spent"] == dict(
        rejectedProposals=2, regeneratedProposals=2, badProposalsObserved=3
    )
    wire("gap-overlap", result)


def test_unverified_regeneration_link_does_not_become_a_distinct_proposal(paired):
    core, links = committed(paired)
    c = confirmed()
    for subset in (links[:1], links[1:]):
        c.grant = replace(c.grant, moves=subset)
        c.records = replace(c.records, moves=subset)
        partial = json.loads(v2(paired.db, c, core))
        assert partial["spent"] == dict(
            iphoneSeconds=17, rejectedProposals=2, regeneratedProposals=2
        )
    baseline = query(paired.db, *core, format_version=2)
    # A conflicting published stamp makes the extension untrustworthy.
    forged = (replace(links[0], seq=3), links[1])
    c.grant = replace(c.grant, moves=forged)
    c.records = replace(c.records, moves=forged)
    assert v2(paired.db, c, core) == baseline
    c.grant = replace(c.grant, moves=links)
    assert v2(paired.db, c, core) == baseline
