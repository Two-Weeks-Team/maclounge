"""Exercise the live CacheHost input pump with a synthetic, temporary Core only."""

from dataclasses import replace

import pytest

from cottage.core import Core
from lounge import cache_host
from lounge.cache_trial import DAY, WEEK, Trial
from test_cache_followup import history, receipt


@pytest.fixture(params=["ref", "rust"])
def book(request, tmp_path):
    return Core(tmp_path / "trial.db", request.param)


def test_live_input_pump_has_no_default_rule_and_no_authority_from_a_replay(book):
    seen = []

    def pump(host):
        seen.append(host)

    cache_host.connect(book, pump)
    host = cache_host.CacheHost.start(book)
    host.poll()
    assert seen == [host]
    assert not Trial(book, "A").read()
    assert callable(getattr(host, "cache_rule", None))
    assert host.cache_rule("project", now=0, current=lambda _: None) is None
    assert not book.q("SELECT * FROM store_items")


@pytest.fixture
def paired(book):
    from lounge import cache_trial_host as bridge

    class Paired:
        api = bridge
        scope = bridge.Scope("A", "P", "epoch", 9, "p", "basis", "research", "review")
        version = 1
        allowed = True

        def reopen(self):
            self.db = Core(book.path, book.backend)
            self.trial = Trial(self.db, "A")
            cache_host.connect(self.db, self.pump)
            self.host = cache_host.CacheHost.start(self.db)

        def pump(self, host):
            self.result.append(host.cache_rule(**self.request))

        def current(self, action):
            actor = {"propose": "research", "review": "review"}.get(action)
            return bridge.Access(self.scope, self.version, self.allowed, actor)

        def call(self, action, now, value=None, **changes):
            read = None if value is None else lambda: value
            self.request = dict(action=action, now=now, current=self.current, read=read)
            self.request.update(changes)
            self.result = []
            self.host.poll()
            (answer,) = self.result
            return answer

        def statement(self, agree=None):
            proposer = agree is None
            return bridge.Statement(
                self.scope,
                "research" if proposer else "review",
                "plan-source" if proposer else "review-source",
                2,
                '{"cache.min_idle_days":3}' if proposer else agree,
            )

        def entry(self, row, idle=WEEK):
            audit = dict(
                offer=row.offer,
                version=row.version,
                selectionRevision=row.selection,
                proposedAt=row.proposed,
                proposalSeq=row.proposal_seq,
                allocatedBytes=row.sample["allocatedBytes"],
                idleSeconds=idle,
            )
            record = dict(
                sample=row.sample,
                proposed=dict(at=row.proposed, seq=row.proposal_seq),
                moved=dict(at=row.finished, seq=row.seq),
                through=row.seq,
            )
            return bridge.Entry("A", "P", "epoch", audit, record, row.watch)

        def feed(self, *rows, complete=True):
            return bridge.Feed(self.scope, tuple(rows), complete)

        def past(self):
            # A pre-window C4 history record, independently observed before
            # the 7-day baseline. Older surveys were not filtered by C7.
            row = receipt(8, -9 * DAY, 1)
            original = replace(
                row, seq=2, proposal_seq=1, watch=replace(row.watch, seq=3, move_seq=2)
            )
            return self.feed(
                self.entry(history()[0]),
                self.entry(original, 3 * DAY),
            )

        def review(self):
            assert self.call("propose", -300, self.statement()) is True
            assert self.call("review", -240, self.statement(True)) is True

        def start(self):
            self.review()
            result = self.call("simulate", -120, self.past())
            assert [
                (r["days"], r["candidates"], r["bytes"], r["regenerated"])
                for r in result
            ] == [(7, 1, 800, 1), (3, 2, 1600, 1)]
            assert self.call("activate", 0, self.past()) is True
            self.version = 2

        def observed(self, last):
            return self.feed(*(self.entry(r) for r in [*history(), last]))

    pair = Paired()
    pair.reopen()
    return pair


def test_source_records_pin_real_preview_and_independent_writers(paired):
    p = paired
    p.start()
    p.reopen()
    assert p.call("project", 1)["survey"]["days"] == 3
    state = p.trial.read()
    assert state["start"] == 0 and state["end"] == WEEK
    assert state["proposer"] == "research" and state["review"]["agent"] == "review"
    assert state["authority"]["proposal_source"] == "plan-source"
    assert state["review"]["source"] == "review-source"
    assert p.call("activate", 2, p.past()) is None
    assert p.trial.read() == state


def test_live_r8_r9_resume_and_replay_return_a_single_rollback(paired):
    p = paired
    p.start()
    pending = p.observed(receipt(5, WEEK - 1, 2, span=1))
    result, events = p.call("observe", WEEK, pending)
    assert result["report"]["before"]["rate"] == [1, 2]
    assert result["report"]["after"]["rate"] == [1, 2]
    assert len(result["report"]["after"]["unripe"]) == 1
    assert not result["rolled_back"] and result["report"]["decision"] is None
    assert len([e for e in events if e["kind"] == "move"]) == 5
    p.reopen()
    saved = p.trial.read()
    waiting = p.call("project", WEEK)
    assert waiting["survey"]["days"] == 7 and waiting["binding"]["current"] == 2
    assert p.trial.read() == saved
    mature = p.observed(receipt(5, WEEK - 1, 2, 3601))
    result, events = p.call("observe", WEEK + DAY - 1, mature)
    assert result["report"]["after"]["rate"] == [2, 3]
    assert result["rolled_back"] and result["report"]["decision"] == "rollback"
    p.reopen()
    final = p.trial.read()
    assert [e["action"] for e in final["events"]].count("rollback") == 1
    assert p.call("project", WEEK + DAY) is None  # stale service revision
    p.version = 1
    replay, later = p.call("observe", WEEK + DAY, mature)
    assert not replay["rolled_back"] and events == later
    projection = p.call("project", WEEK + DAY)
    assert projection["binding"]["sequence"] > waiting["binding"]["sequence"]
    assert projection["survey"]["days"] == 7 and projection["decision"] == "rollback"
    assert p.trial.read() == final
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
        assert p.db.q(f"SELECT count(*) FROM {table}")[0][0] == 0


def test_r10_keeps_rule_and_exact_boundary_is_not_a_hit(paired):
    p = paired
    p.start()
    feed = p.observed(receipt(5, 2 * DAY, 2, DAY))
    result, _ = p.call("observe", WEEK, feed)
    assert result["report"]["after"]["rate"] == [1, 3]
    assert result["report"]["decision"] == "keep" and not result["rolled_back"]
    p.reopen()
    assert p.call("project", WEEK + 1)["survey"]["days"] == 3
    final = p.trial.read()
    p.version = 3
    assert p.call("project", WEEK + 2) is None
    assert p.trial.read() == final


def test_no_authority_or_independence_cannot_create_a_trial(paired):
    p = paired
    grant = p.current("propose")
    for bad in (
        replace(grant, allowed=False),
        replace(grant, allowed=1),
        replace(grant, current=2),
        replace(grant, current=True),
        replace(grant, actor="review"),
        replace(grant, scope=replace(p.scope, reviewer="research")),
    ):
        assert p.call("propose", -300, p.statement(), current=lambda _: bad) is None
    for bad in (
        replace(p.statement(), actor="review"),
        replace(p.statement(), revision=3),
        replace(p.statement(), value='{"cache.min_idle_days":3,"budget":0}'),
        replace(p.statement(), scope=replace(p.scope, evidence="other")),
    ):
        assert p.call("propose", -300, bad) is None
    assert p.trial.read() is None
    assert p.call("propose", -300, p.statement()) is True
    before = p.trial.read()
    for bad in (
        replace(p.statement(True), actor="research"),
        replace(p.statement(True), source="plan-source"),
        replace(p.statement(True), revision=1),
        replace(p.statement(True), scope=replace(p.scope, device="B")),
    ):
        assert p.call("review", -240, bad) is None
    assert p.trial.read() == before
    assert p.call("review", -240, p.statement(False)) is True
    assert p.call("simulate", -120, p.past()) is None
    assert p.call("activate", 0, p.past()) is None
    assert "start" not in p.trial.read()


def test_preview_rechecks_the_exact_past_even_if_counts_would_be_equal(paired):
    p = paired
    p.review()
    original = p.past()
    one, two = original.rows
    before = p.trial.read()
    for wrong in (
        replace(one, device="B"),
        replace(one, registration="Q"),
        replace(one, grant="later"),
        replace(one, watch=None),
        replace(one, watch=replace(one.watch, continuous=False)),
        replace(one, audit=dict(one.audit, version=2)),
        replace(one, audit=dict(one.audit, offer=two.audit["offer"])),
        replace(one, audit=dict(one.audit, idleSeconds=None)),
        replace(one, record=dict(one.record, moved=None)),
        replace(one, record=dict(one.record, through=9)),
        replace(
            one,
            record=dict(
                one.record, sample=dict(one.record["sample"], interrupted=True)
            ),
        ),
    ):
        assert p.call("simulate", -120, p.feed(wrong, two)) is None
    assert p.call("simulate", -120, replace(original, complete=False)) is None
    assert p.trial.read() == before
    assert p.call("simulate", -120, original)
    saved = p.trial.read()
    for wrong in (
        replace(one, watch=replace(one.watch, ref="other")),
        replace(one, audit=dict(one.audit, idleSeconds=WEEK + 1)),
    ):
        assert p.call("activate", 0, p.feed(wrong, two)) is None
    assert p.trial.read() == saved
    assert p.call("activate", 0, p.feed(two, one, two)) is True


def test_permission_or_source_change_while_reading_rolls_back(paired):
    p = paired
    p.start()
    feed = p.observed(receipt(5, WEEK - 1, 2, span=1))
    saved = p.trial.read()
    for field, value in (
        ("device", "B"),
        ("registration", "Q"),
        ("grant", "new"),
        ("selection", 10),
        ("proposal", "else"),
        ("evidence", "different"),
        ("reviewer", "other"),
    ):
        grant = replace(p.current("project"), scope=replace(p.scope, **{field: value}))
        assert p.call("project", 1, current=lambda _: grant) is None
        assert (
            p.call(
                "observe",
                WEEK,
                replace(feed, scope=grant.scope),
                current=lambda _: grant,
            )
            is None
        )
    before = p.current("observe")
    for after in (None, replace(before, allowed=False), replace(before, current=3)):
        checks = iter((before, after))
        assert p.call("observe", WEEK, feed, current=lambda _: next(checks)) is None
    changed = iter((feed, replace(feed, complete=False)))
    assert p.call("observe", WEEK, read=lambda: next(changed)) is None
    with p.db.tx():
        assert p.call("observe", WEEK, feed) is None
    assert p.trial.read() == saved
    old = p.host
    cache_host.CacheHost.start(p.db)
    assert old.cache_rule("project", now=1, current=p.current) is None


@pytest.mark.parametrize("why", ["restore", "unknown", "gap", "row", "same_time"])
def test_restoration_and_unknown_inputs_cannot_certify_zero(paired, why):
    p = paired
    p.start()
    row = receipt(5, 2 * DAY, 2)
    if why == "restore":
        row = replace(row, sample=dict(row.sample, interrupted=True))
    if why == "unknown":
        row = replace(row, watch=None)
    if why == "gap":
        row = replace(row, watch=replace(row.watch, continuous=False))
    if why == "row":
        row = replace(row, watch=replace(row.watch, rows=1))
    if why == "same_time":
        row = replace(
            row, watch=replace(row.watch, first=(row.finished, row.seq, "unproved"))
        )
    result, _ = p.call("observe", WEEK, p.observed(row))
    assert result["report"]["decision"] is None
    assert result["report"]["after"]["missing"] == [row.offer]
    assert p.call("project", WEEK)["survey"]["days"] == 7


def test_actual_completion_and_sequence_must_match_the_approved_survey(paired):
    p = paired
    p.start()
    feed = p.observed(receipt(5, 2 * DAY, 2, 0))
    last = feed.rows[-1]
    saved = p.trial.read()
    for wrong in (
        replace(last, record=dict(last.record, moved=None)),
        replace(last, record=dict(last.record, moved=dict(at=2 * DAY - 1, seq=50))),
        replace(last, record=dict(last.record, proposed=dict(at=2 * DAY, seq=48))),
        replace(last, record=dict(last.record, proposed=dict(at=2 * DAY, seq=50))),
        replace(last, audit=dict(last.audit, allocatedBytes=99)),
        replace(last, audit=dict(last.audit, version=1)),
        replace(last, audit=dict(last.audit, idleSeconds=3 * DAY - 1)),
        replace(last, audit=dict(last.audit, selectionRevision=8)),
        replace(last, audit=dict(last.audit, proposedAt=10)),
        replace(last, record=dict(last.record, through=49)),
    ):
        assert p.call("observe", WEEK, p.feed(*feed.rows[:-1], wrong)) is None
    assert p.trial.read() == saved
    result, _ = p.call("observe", WEEK, feed)
    assert result["report"]["after"]["rate"] == [2, 3]


def test_newer_service_revision_is_never_overwritten(paired):
    p = paired
    p.start()
    p.version = 3
    feed = p.observed(receipt(5, 2 * DAY, 2, 5))
    assert p.call("observe", WEEK, feed) is None
    assert p.trial.read()["superseded"]
    p.version = 2
    assert p.call("project", WEEK + 1) is None
    assert "verdict" not in p.trial.read()


def test_old_or_unconnected_service_handles_cannot_supply_their_own_grant(paired):
    p = paired
    for host in (p.host, cache_host.CacheHost.start(p.db)):
        assert (
            host.cache_rule("propose", now=-300, current=p.current, read=p.statement)
            is None
        )
        assert not p.trial.read()


def test_repeated_host_polls_without_new_evidence_do_not_grow_the_ledger(paired):
    p = paired
    p.start()
    feed = p.observed(receipt(5, 2 * DAY, 2, 10))
    assert p.call("observe", 4 * DAY, feed)
    state = p.trial.read()
    for at in (4 * DAY + 1, 4 * DAY + 2, WEEK - 1):
        result, _ = p.call("observe", at, feed)
        assert result["report"]["decision"] is None
    assert p.trial.read() == state
    result, _ = p.call("observe", WEEK, feed)
    assert result["rolled_back"] is True


def test_delayed_response_does_not_republish_a_missing_or_changed_original(paired):
    p = paired
    p.start()
    feed = p.observed(receipt(5, 2 * DAY, 2, DAY))
    result, _ = p.call("observe", WEEK, feed)
    assert result["report"]["decision"] == "keep"
    saved = p.trial.read()
    last = feed.rows[-1]
    for watch in (
        None,
        replace(last.watch, first=None),
        replace(last.watch, continuous=False),
    ):
        replay = p.feed(*feed.rows[:-1], replace(last, watch=watch))
        assert p.call("observe", WEEK + 1, replay) is None
    assert p.trial.read() == saved


def test_changed_history_cannot_be_reused_as_a_different_baseline(paired):
    p = paired
    p.start()
    feed = p.observed(receipt(5, 2 * DAY, 2, DAY))
    one = feed.rows[0]
    saved = p.trial.read()
    for wrong in (
        replace(one, audit=dict(one.audit, idleSeconds=WEEK + 1)),
        replace(one, watch=replace(one.watch, first=None)),
        replace(one, watch=replace(one.watch, ref="other")),
    ):
        assert p.call("observe", WEEK, p.feed(wrong, *feed.rows[1:])) is None
    assert p.trial.read() == saved


def test_incomplete_or_corrupted_saved_comparison_does_not_select_three_days(paired):
    from cottage.core import canonical
    from lounge.cache_trial import NS

    p = paired
    p.start()
    state = p.trial.read()
    for broken in (
        dict(state, preview=[{}, {}]),
        dict(state, history_proof=None),
        dict(state, authority=dict(state["authority"], proposal_source="")),
        dict(state, events=state["events"][:-1]),
    ):
        p.db.q(
            "UPDATE store_items SET data=? WHERE ns=? AND key=?",
            canonical(broken),
            NS,
            "A",
        )
        assert p.call("project", 1) is None


def test_proposal_precedes_the_trial_or_carries_a_private_reference(paired):
    p = paired
    p.start()
    feed = p.observed(receipt(5, 2 * DAY, 2))
    first = feed.rows[2]
    early = replace(
        first,
        audit=dict(first.audit, proposedAt=-1),
        record=dict(first.record, proposed=dict(at=-1, seq=first.audit["proposalSeq"])),
    )
    wrong_ref = replace(first, watch=replace(first.watch, ref="/not-an-alias"))
    saved = p.trial.read()
    for wrong in (early, wrong_ref):
        assert (
            p.call("observe", WEEK, p.feed(*feed.rows[:2], wrong, *feed.rows[3:]))
            is None
        )
    assert p.trial.read() == saved


def test_missing_authorization_for_a_saved_watch_does_not_complete_the_trial(paired):
    p = paired
    p.start()
    feed = p.observed(receipt(5, 2 * DAY, 2))
    assert p.call("observe", WEEK - 1, feed)
    saved = p.trial.read()
    lost = replace(feed.rows[-1], watch=None)
    assert p.call("observe", WEEK, p.feed(*feed.rows[:-1], lost)) is None
    assert p.trial.read() == saved


def test_stale_service_cannot_consume_a_previous_verdict_or_a_different_cohort(paired):
    p = paired
    p.start()
    feed = p.observed(receipt(5, 2 * DAY, 2, 60))
    result, _ = p.call("observe", WEEK, feed)
    assert result["rolled_back"]
    saved = p.trial.read()
    assert p.call("observe", WEEK + 1, feed) is None
    p.version = 1
    extra = p.entry(receipt(6, 4 * DAY, 2))
    assert p.call("observe", WEEK + 2, p.feed(*feed.rows, extra)) is None
    assert p.trial.read() == saved
