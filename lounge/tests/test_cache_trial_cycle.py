"""One authenticated C7 case, using temporary ref and Rust ledgers and local input doubles."""

from copy import deepcopy
from dataclasses import replace

import pytest

from lounge import cache_trial_parent as parent, team_bridge
from lounge import cache_trial_cycle as cycle, cache_trial_feed as feed
from lounge.cache_trial import DAY, WEEK
from lounge.cache_trial_host import Access, Feed
from test_cache_trial_feed import body, wire
from test_cache_trial_parent import SCOPE, START, Service, answer, originals


def test_inspection_can_check_active_revision_but_receive_remains_baseline_only(
    tmp_path, monkeypatch
):
    desk = Service(tmp_path)
    monkeypatch.setattr(team_bridge, "exchange", desk.exchange)
    desk.next_live = lambda _, p: replace(p, access=replace(p.access, current=2))
    try:
        assert desk.run() is None and not desk.sent and desk.read() is None

        def check(owner):
            with desk:
                gate = parent._live_checks(
                    owner, desk.origin, SCOPE, desk.ticket, desk.current, revision=2
                )
                return parent._authorized(gate).access.current

        desk.task = check
        desk.result = []
        desk.host.poll()
        assert desk.result == [2] and not desk.sent and desk.read() is None
    finally:
        desk.book.db.close()


class Case(Service):
    def __init__(self, root, backend):
        super().__init__(root, backend)
        self.utc = START + 20
        self.now = 60
        self.version = 1
        self.live = deepcopy(self.origin)
        self.query = 0
        self.project = "chosen"
        self.granted = True
        self.called = []
        self.history_row = wire(1, moved=START - WEEK - 100)
        row = self.history_row
        for obj in (row, row["watch"]):
            obj.update(device=SCOPE.device, registration=SCOPE.registration)
        row["grant"] = SCOPE.grant
        for obj in (row["audit"], row["record"]["sample"]):
            obj["selectionRevision"] = SCOPE.selection

    def current(self, action):
        assert self.depth == 1
        self.called.append((action, self.book.depth))
        actor = {"propose": SCOPE.proposer, "review": SCOPE.reviewer}.get(action)
        live = parent.Current(
            deepcopy(self.live),
            Access(SCOPE, self.version, self.granted, actor),
            deepcopy(self.header),
            self.ticket,
            self.now,
            self.utc,
            self.utc + 5,
        )
        return self.next_live(action, live)

    def basis(self):
        assert self.depth == 1
        return cycle.Basis(
            SCOPE,
            self.project,
            self.live.context["project"],
            self.live.body,
            True,
            True,
            self.utc,
            self.utc + 9,
        )

    def history(self):
        assert self.depth == 1 and self.book.depth == 1
        item = feed.decode(body(self.history_row), now=self.utc)
        return cycle.History(
            self.project, True, self.utc, self.utc + 8, Feed(SCOPE, (item,), True)
        )

    def step(self, action, **changes):
        self.query += 1
        self.ticket = "query-" + str(self.query)
        kwargs = dict(
            origin=self.origin,
            request=self.ticket,
            current=self.current,
            guard=self,
            program=self.binary,
            sha256=self.digest,
            workspace=self.root,
            clock=lambda: self.utc,
            project="chosen",
            basis=self.basis,
            history=self.history,
        )
        self.result = []
        self.task = lambda host: cycle.advance(host, action, **(kwargs | changes))
        self.host.poll()
        assert self.depth == 0 and self.book.depth == 0
        (value,) = self.result
        return value

    def agreed(self):
        assert self.step("receive") == parent.Result(2, True)
        assert [row["action"] for row in self.read()["events"]] == ["propose", "agree"]

    def simulate(self):
        self.agreed()
        self.utc += 1
        assert [item["days"] for item in self.step("simulate")] == [7, 3]
        assert "start" not in self.read()
        self.utc += 1

    def active(self):
        self.simulate()
        assert self.step("activate") is True
        self.version = 2


@pytest.fixture(params=["ref", "rust"])
def case(tmp_path, monkeypatch, request):
    desk = Case(tmp_path, request.param)
    monkeypatch.setattr(team_bridge, "exchange", desk.exchange)
    yield desk
    if desk.backend == "ref":
        desk.book.db.close()


def test_project_checks_pair_again_on_revision_two_and_never_restarts(case):
    case.active()
    original = case.read()
    assert original["start"] == case.utc and original["end"] == case.utc + WEEK
    case.reopen()
    case.utc += 1
    sent = len(case.sent)
    projection = case.step("project")
    assert len(case.sent) == sent + 2
    assert projection["binding"]["current"] == 2
    assert projection["survey"]["days"] == 3
    assert projection["binding"]["sequence"] == 4
    assert projection["survey"]["at"] == case.utc
    for action in ("receive", "activate", "simulate"):
        assert case.step(action) is None
    assert case.read() == original


@pytest.mark.parametrize(
    "reason",
    [
        "wrong-grant",
        "disagree",
        "other-plan",
        "review-missing",
        "unavailable",
        "cancel",
        "owner-read",
        "wrong-second",
        "wrong-clock",
    ],
)
def test_no_projection_or_trial_from_invalidated_pair(case, reason):
    case.simulate()
    unchanged = case.read()
    if reason == "disagree":
        case.origin = case.live = originals(False)
    elif reason == "other-plan":
        case.origin.context["project"]["room_id"] = "changed"
        for claim in (case.origin.proposal, case.origin.review):
            claim.frame["context"] = deepcopy(case.origin.context)
        case.live = deepcopy(case.origin)
    elif reason == "unavailable":
        case.on_send = lambda: {"status": "unavailable"}
    elif reason == "wrong-second":

        def alternate():
            result = answer(case.origin)
            if len(case.sent) % 2 == 0:
                result["review"]["value"] = False
            return result

        case.on_send = alternate
    elif reason == "wrong-grant":
        case.live.consent["generation"] += 1
    elif reason == "review-missing":
        case.next_live = lambda action, v: None if action == "review" else v
    elif reason == "cancel":
        case.next_live = lambda action, v: (
            replace(v, ticket="cancel") if case.book.depth else v
        )
    elif reason == "owner-read":
        case.next_live = lambda action, v: (
            None if action == "inspect" and case.book.depth else v
        )
    else:
        case.next_live = lambda action, v: replace(v, utc=case.utc - 1)
    for action in ("activate", "project"):
        assert case.step(action) is None
        assert case.read() == unchanged


@pytest.mark.parametrize(
    "reason",
    [
        "missing",
        "same-source",
        "unapproved",
        "project",
        "receipt",
        "prior",
        "stale",
        "scope",
        "wrong-case",
    ],
)
def test_original_receipt_needs_a_separate_authenticated_local_match(case, reason):
    def source():
        value = case.basis()
        options = {
            "missing": None,
            "same-source": replace(value, independent=False),
            "unapproved": replace(value, approved=False),
            "project": replace(value, project=""),
            "receipt": replace(
                value, observation={**value.observation, "receipt": "elsewhere"}
            ),
            "prior": replace(value, checked_at=case.utc - 1),
            "stale": replace(value, expires=case.utc),
            "scope": replace(value, scope=replace(SCOPE, proposal="unrelated")),
            "wrong-case": replace(value, plan={**value.plan, "project_id": "other"}),
        }
        return options[reason]

    assert case.step("receive", basis=source) is None
    assert not case.sent and case.read() is None


@pytest.mark.parametrize(
    "reason",
    [
        "approval",
        "completeness",
        "project",
        "withdrawn",
        "changed",
        "missing",
        "expired",
    ],
)
def test_same_history_required_at_activation_and_readback(case, reason):
    case.simulate()
    unchanged = case.read()

    def historical():
        h = case.history()
        if reason == "changed":
            case.history_row["watch"]["ref"] = "other-source"
            return case.history()
        return {
            "approval": replace(h, approved=False),
            "completeness": replace(h, feed=replace(h.feed, complete=False)),
            "project": replace(h, project="other"),
            "withdrawn": replace(
                h, feed=replace(h.feed, scope=replace(SCOPE, grant="new"))
            ),
            "expired": replace(h, expires=case.utc),
            "missing": None,
        }[reason]

    assert case.step("activate", history=historical) is None
    assert case.step("project", history=historical) is None
    assert case.read() == unchanged


def test_no_private_local_reads_before_verified_purpose(case):
    case.granted = False
    calls = []

    def denied():
        calls.append("private")
        return case.basis()

    assert case.step("receive", basis=denied) is None
    assert not case.sent and calls == []


def test_project_rereads_approval_after_last_history_call(case):
    case.active()
    reads = []

    def history():
        reads.append(True)
        if len(reads) == 2:
            case.granted = False
        return case.history()

    state = case.read()
    assert case.step("project", history=history) is None
    assert len(reads) == 2 and case.read() == state


def test_project_must_still_match_original_mac_enrollment(case):
    case.active()
    state = case.read()
    case.reopen()
    case.project = "replacement"
    assert case.step("project") is None and case.read() == state


def test_permission_revoked_while_waiting_stops_before_second_read(case):
    case.simulate()
    count = len(case.sent)
    case.next_live = lambda action, v: (
        None if action == "activate" and len(case.sent) > count else v
    )
    state = case.read()
    assert case.step("activate") is None
    assert len(case.sent) == count + 1 and case.read() == state


def test_refused_vote_is_kept_without_a_trial_or_current_output(case):
    case.origin = case.live = originals(False)
    assert case.step("receive") == parent.Result(2, False)
    state = case.read()
    assert state["events"][-1]["action"] == "oppose"
    for action in ("project", "simulate", "activate", "observe"):
        assert case.step(action) is None and case.read() == state


def test_replacement_does_not_resume_an_earlier_active_trial(case):
    case.active()
    case.utc += 1
    case.version = 3
    assert case.step("observe", history=None) is None
    saved = case.read()
    assert saved["superseded"] and "verdict" not in saved
    case.reopen()
    case.version = 2
    assert case.step("project") is None
    assert case.step("activate") is None
    assert case.step("observe") is None and case.read() == saved


def test_reject_new_or_expired_second_and_outside_poll(case):
    case.agreed()
    old = case.read()
    assert case.step("project", clock=lambda: case.utc + 1) is None
    assert case.step("project", clock=lambda: None) is None
    case.now = case.origin.proposal.frame["statement"]["retain_until"]
    assert case.step("project") is None and case.read() == old
    assert case.task(case.host) is None and case.read() == old


def test_first_request_may_not_change_between_revision_lookup_and_authorization(case):
    case.simulate()
    calls = 0

    def current(action, live):
        nonlocal calls
        calls += 1
        return (
            replace(live, access=replace(live.access, allowed=False))
            if calls == 1
            else live
        )

    case.next_live = current
    unchanged = case.read()
    assert case.step("activate") is None and calls > 0 and case.read() == unchanged


def test_one_host_cycle_publishes_only_committed_and_current_surveys(case):
    # Only ML uses these synthetic elapsed seconds. The stub AC clock is
    # separate. Real child readbacks use the independent Unix fixture.
    from test_cache_trial_feed import proof

    case.agreed()
    baseline = case.step("project")
    assert baseline["binding"]["sequence"] == 2 and baseline["survey"]["days"] == 7
    moved = case.utc + 2
    case.utc += 3
    assert case.step("simulate")
    case.utc += 1
    start = case.utc
    end = start + WEEK
    assert case.step("activate") is True
    case.version = 2
    case.reopen()
    case.utc = end - 3
    trial = case.step("project")
    assert trial["binding"]["sequence"] == 4 and trial["survey"]["days"] == 3
    before = wire(2, moved=moved)
    rows = {}
    pair = case.read()

    def snapshot(span, creation):
        after = wire(
            3, moved=end - 1, version=2, span=span, first=None if span == 1 else 2
        )
        if span == DAY:
            after["watch"]["first"][1] = creation
        items, stamps = [], []
        for row, projection in ((before, baseline), (after, trial)):
            row.update(
                device=SCOPE.device, registration=SCOPE.registration, grant=SCOPE.grant
            )
            row["watch"].update(device=SCOPE.device, registration=SCOPE.registration)
            audit = row["audit"]
            audit["selectionRevision"] = row["record"]["sample"][
                "selectionRevision"
            ] = SCOPE.selection
            survey = projection["survey"]
            key = audit["offer"]
            fact = dict(
                phase="baseline" if audit["version"] == 1 else "trial",
                measuredAt=survey["at"],
                checkedAt=survey["at"] + 0.5,
                proposalSeq=audit["proposalSeq"],
                idleSeconds=audit["idleSeconds"],
                days=survey["days"],
                version=survey["version"],
                current=projection["binding"]["current"],
                sequence=projection["binding"]["sequence"],
            )
            rows[key] = (
                feed._Original(SCOPE, case.project, True, case.utc, case.utc + 5, fact),
                body(row),
            )
            items.append((key, case.project, row["record"]["through"]))
            stamps.extend(
                dict(e, device=SCOPE.device, registration=SCOPE.registration)
                for e in proof(row)
            )
        return feed._Manifest(
            SCOPE,
            case.version,
            pair["authority"]["proposal_source"],
            pair["review"]["source"],
            case.utc,
            case.utc + 5,
            32 if span == 1 else 34,
            feed._Period(start - WEEK, start, True, (items[0],)),
            feed._Period(start, end, True, (items[1],)),
            tuple(stamps),
        )

    def step(action, span, creation=33):
        return case.step(
            action, manifest=lambda: snapshot(span, creation), read=rows.get
        )

    case.utc = end
    pending = step("observe", 1)
    assert not pending["rolled_back"] and pending["report"]["decision"] is None
    waiting = step("project", 1)
    assert waiting["binding"]["current"] == 2 and waiting["survey"]["days"] == 7
    assert waiting["decision"] is None
    case.reopen()
    case.utc = end + DAY - 1
    sealed = case.read()
    assert step("observe", DAY, 31) is None and case.read() == sealed
    result = step("observe", DAY)
    assert result["rolled_back"] and result["report"]["decision"] == "rollback"
    assert result["report"]["before"]["rate"] == [0, 1]
    assert result["report"]["after"]["rate"] == [1, 1]
    case.version = 1
    case.reopen()
    case.utc += 1
    state = case.read()
    assert case.step("project") is None
    current = step("project", DAY)
    assert current["binding"]["current"] == 1 and current["survey"]["days"] == 7
    assert current["decision"] == "rollback"
    assert not step("observe", DAY)["rolled_back"]
    assert state == case.read()
    assert [e["action"] for e in state["events"]] == [
        "propose",
        "agree",
        "simulate",
        "activate",
        "observe",
        "rollback",
    ]
