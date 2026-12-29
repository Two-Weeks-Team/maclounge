"""Only the public ledger intake and product functions write these synthetic cases."""

import pytest
from cottage.core import Core
from lounge.cache_assignment import propose, recipients
from lounge.cache_observer import read_back

MIB = 1024**2
T = 1700000000000


@pytest.fixture(params=["ref", "rust"])
def case(request, tmp_path, monkeypatch):
    c = Core(tmp_path / "db", request.param)

    def event(task):
        return c.ingest(dict(source="paste", kind="user_share", subject=task))[1]["id"]

    plan = dict(
        event=event("K"),
        registration="P",
        mac="M",
        volume="V",
        task="K",
        revision=2,
        target="X",
        fingerprint="F",
        basis="B",
        seq=40,
    )
    next_task = dict(
        event=event("K2"),
        registration="P",
        mac="M",
        task="K2",
        revision=1,
        kind="cache-review",
        at=T + 10,
        roles=dict(owner=["A1", "A2"], advisor=["J1", "J2"]),
        denied=[],
    )
    return c, plan, next_task


def writer(plan, review=False):
    return dict(
        plan=plan,
        phase="planning",
        seenBasis=plan.get("basis"),
        allowed=True,
        role="reviewer" if review else "researcher",
        actor="J1" if review else "A1",
        session="sj" if review else "sa",
    )


def submit(c, plan, review=False, *, value=None, grant=None, at=T):
    from lounge.cache_contribution import contribute

    if value is None:
        value = (
            dict(vote="agree", reason="Disposable build output", prediction="moved")
            if review
            else dict(forecastBytes=100 * MIB)
        )
    g = writer(plan, review) if grant is None else grant
    return contribute(c, plan, value, current=lambda: g, now=lambda: at)


def moved(plan):
    ref = {
        k: plan[k]
        for k in (
            "registration",
            "mac",
            "volume",
            "task",
            "revision",
            "target",
            "fingerprint",
        )
    }
    move = dict(
        **ref,
        execution="U",
        receipt="R",
        seq=41,
        finishedAt=T + 2,
        actor="E",
        source="S",
        destination="D",
        movedBytes=8 * MIB,
        beforeBytes=100 * MIB,
        afterBytes=100 * MIB,
        emptied=False,
    )
    return dict(
        plan=plan,
        event=plan["event"],
        approved=True,
        outcome="moved",
        receipt=move,
        observer="O",
        through=41,
        reuse=["A1", "J1"],
    )


class Probe:
    mac = "M"
    actor = "O"

    def fingerprint(self, alias):
        return {"S": "absent", "D": "F"}[alias]

    def free_bytes(self, volume):
        assert volume == "V"
        return 104 * MIB


def observe(c, grant, monkeypatch, probe=None):
    from lounge.cache_contribution import record_move

    eid = record_move(c, current=lambda: grant)
    assert eid
    r = grant["receipt"]
    ref = {
        k: r[k]
        for k in (
            "registration",
            "mac",
            "volume",
            "task",
            "revision",
            "execution",
            "receipt",
            "target",
            "fingerprint",
        )
    }
    # The signal's ledger write time is distinct from the measurement.
    with monkeypatch.context() as mock:
        mock.setattr("cottage.core.stamp", lambda *a, **kw: "2023-11-14T22:13:20.005Z")
        result = read_back(
            c,
            dict(ref=ref, lookup="R", seq=42),
            observer=probe or Probe(),
            current=lambda: dict(grant, evidence=eid),
            now=lambda: T + 3,
        )
    return result


def decision(c, grant, task):
    from lounge.cache_contribution import history

    def current():
        return dict(task, history=history(c, current=lambda: grant))

    signal = propose(c, current=current)
    return signal["detail"], recipients(c, signal["id"], current=current)


def test_real_contributions_survive_reopen_and_drive_both_recipients(case, monkeypatch):
    c, p, task = case
    a = submit(c, p)
    j = submit(c, p, True, at=T + 1)
    assert a and j
    assert seal(c, p)
    g = moved(p)
    observed = observe(c, g, monkeypatch)
    assert observed
    db = Core(c.path, c.backend)
    d, to = decision(db, g, task)
    assert to == dict(owner="A1", advisor="J1")
    assert d["owner"]["errorBytes"] == 4 * MIB
    assert d["advisor"]["vote"] == "agree"
    assert d["proposalsUsingExperience"] == 1
    for role, source in (("owner", a), ("advisor", j)):
        b = d[role]
        assert (
            b["result"] == observed["id"]
            and b["contribution"] == source["evidence_ids"][0]
        )
        assert (b["measuredAt"], b["recordedAt"]) == (T + 3, T + 5)
    assert decision(db, g, task) == (d, to)
    assert len(db.trace(task["event"])["signals"]) == 1
    trace = db.trace(p["event"])
    assert len(trace["evidence"]) == 4
    assert not any(
        trace[k]
        for k in (
            "receipts",
            "approval_requests",
            "approval_decisions",
            "tools",
            "bridge",
        )
    )


def test_missing_review_does_not_invent_a_vote_or_select_advisor(case, monkeypatch):
    from lounge.cache_contribution import opinion

    c, p, task = case
    assert submit(c, p)
    assert opinion(c, current=lambda: dict(plan=p, canRead=True)) is None
    assert seal(c, p)
    g = moved(p)
    assert observe(c, g, monkeypatch)
    d, to = decision(c, g, task)
    assert to == {"owner": "A1"}
    assert d["advisor"]["reason"] == "no_relevant_experience"


def test_dissent_is_visible_but_not_a_prediction_or_approval(case, monkeypatch):
    from lounge.cache_contribution import opinion

    c, p, task = case
    assert submit(c, p)
    assert submit(c, p, True, value=dict(vote="disagree", reason="Still needed"))
    assert opinion(c, current=lambda: dict(plan=p, canRead=True)) == dict(
        author="J1", vote="disagree", reason="Still needed"
    )
    assert opinion(c, current=lambda: dict(plan=p, canRead=False)) is None
    assert (
        opinion(c, current=lambda: dict(plan=p | dict(revision=3), canRead=True))
        is None
    )
    trace = c.trace(p["event"])
    assert not trace["approval_decisions"] and not trace["receipts"]
    assert {s["kind"] for s in trace["signals"]} == {"cache_contribution"}
    assert seal(c, p)
    g = moved(p)
    assert observe(c, g, monkeypatch)
    assert decision(c, g, task)[1] == {"owner": "A1"}


def test_old_or_self_review_and_wrong_source_leave_no_evidence(case):
    c, p, _ = case
    assert submit(c, p)
    for change in [
        dict(actor="A1"),
        dict(session="sa"),
        dict(role="observer"),
        dict(allowed=False),
        dict(phase="moving"),
    ]:
        assert submit(c, p, True, grant=writer(p, True) | change) is None
    for field in p:
        old = p | {field: "other" if isinstance(p[field], str) else p[field] + 1}
        assert submit(c, old, True, grant=writer(p, True)) is None
    for value in [
        dict(vote="agree", reason=""),
        dict(vote="approve", reason="yes"),
        dict(vote="agree", reason="a\nb"),
        dict(vote="agree", reason="ok", author="A2"),
        dict(vote="agree", reason="ok", at=1),
    ]:
        assert submit(c, p, True, value=value) is None
    assert len(c.trace(p["event"])["evidence"]) == 1


def test_replay_cannot_overwrite_or_backfill_between_move_and_observation(
    case, monkeypatch
):
    from lounge.cache_contribution import record_move

    c, p, task = case
    first = submit(c, p)
    assert first and submit(c, p, at=T + 1) == first
    assert submit(c, p, value=dict(forecastBytes=0)) is None
    assert seal(c, p)
    g = moved(p)
    proof = record_move(c, current=lambda: g)
    assert proof and record_move(c, current=lambda: g) == proof
    conflict = dict(g, receipt=g["receipt"] | dict(execution="another"))
    assert record_move(c, current=lambda: conflict) is None
    assert submit(c, p, True, at=T + 1) is None
    assert observe(c, g, monkeypatch)
    assert submit(c, p, True, at=T + 1) is None
    assert decision(c, g, task)[1] == {"owner": "A1"}
    trace = c.trace(p["event"])
    assert len(trace["evidence"]) == 3 and len(trace["signals"]) == 3


def test_revocation_at_save_and_reuse(case, monkeypatch):
    from lounge.cache_contribution import contribute, history, record_move

    c, p, task = case
    answers = iter([writer(p), None])
    assert (
        contribute(
            c, p, dict(forecastBytes=4), current=lambda: next(answers), now=lambda: T
        )
        is None
    )
    assert not c.trace(p["event"])["evidence"]
    assert submit(c, p) and submit(c, p, True, at=T + 1)
    assert seal(c, p)
    g = moved(p)
    for bad in [
        None,
        dict(g, approved=False),
        dict(g, outcome="kept"),
        dict(g, event="other"),
        dict(g, receipt=g["receipt"] | dict(target="Y")),
    ]:
        assert record_move(c, current=lambda: bad) is None
    assert observe(c, g, monkeypatch)
    assert not history(c, current=lambda: None)
    assert not history(c, current=lambda: g | dict(approved=False))
    assert not history(c, current=lambda: g | dict(reuse=[]))
    assert not history(
        c, current=lambda: g | dict(receipt=g["receipt"] | dict(source="other"))
    )
    g["reuse"] = ["J1"]
    assert decision(c, g, task)[1] == dict(advisor="J1")


def test_incomplete_host_input_is_not_a_fact(case):
    c, p, _ = case
    for field in writer(p):
        bad = writer(p)
        bad.pop(field)
        assert submit(c, p, grant=bad) is None
    for field in p:
        bad = p.copy()
        bad.pop(field)
        assert submit(c, bad) is None
    for value in [
        {},
        dict(forecastBytes=True),
        dict(forecastBytes=-1),
        dict(forecastBytes=None),
    ]:
        assert submit(c, p, value=value) is None
    assert not c.trace(p["event"])["signals"]


def test_failed_write_rolls_back_proof(case, monkeypatch):
    c, p, _ = case

    def fail(_):
        raise RuntimeError("write failed")

    monkeypatch.setattr(c, "record_signal", fail)
    with pytest.raises(RuntimeError, match="write failed"):
        submit(c, p)
    assert not c.trace(p["event"])["evidence"]


@pytest.mark.parametrize("actor", ["A1", "J1"])
def test_neither_contributor_can_be_the_independent_observer(case, monkeypatch, actor):
    c, p, _ = case
    assert submit(c, p) and submit(c, p, True, at=T + 1)

    class SelfProbe(Probe):
        def fingerprint(self, alias):
            pytest.fail("self-read started")

    probe = SelfProbe()
    probe.actor = actor
    assert seal(c, p)
    assert observe(c, moved(p) | dict(observer=actor), monkeypatch, probe) is None
    assert len(c.trace(p["event"])["signals"]) == 3


def test_switching_basis_before_move_cannot_bind_unrelated_work(case):
    from lounge.cache_contribution import record_move

    c, p, _ = case
    assert submit(c, p)
    assert seal(c, p)
    bad = moved(dict(p, basis="other"))
    assert record_move(c, current=lambda: bad) is None
    assert len(c.trace(p["event"])["evidence"]) == 1


def test_changed_session_or_vote_does_not_replace_first_opinion(case):
    c, p, _ = case
    assert submit(c, p)
    first = submit(c, p, True, at=T + 1)
    assert first and submit(c, p, True, at=T + 2) == first
    assert submit(c, p, True, grant=dict(writer(p, True), session="other")) is None
    assert (
        submit(c, p, True, value=dict(vote="disagree", reason="Different vote")) is None
    )
    assert len(c.trace(p["event"])["signals"]) == 2


def test_withdrawn_experience_no_longer_routes_the_old_proposal(case, monkeypatch):
    from lounge.cache_contribution import history

    c, p, task = case
    assert submit(c, p) and submit(c, p, True, at=T + 1)
    assert seal(c, p)
    g = moved(p)
    assert observe(c, g, monkeypatch)

    def current():
        return dict(task, history=history(c, current=lambda: g))

    original = propose(c, current=current)
    g["reuse"] = []
    assert recipients(c, original["id"], current=current) is None
    assert propose(c, current=current) is None
    assert c.trace(task["event"])["signals"] == [original]


def test_missing_actor_and_non_vote_prediction_cannot_create_a_claim(case):
    c, p, _ = case
    assert submit(c, p)
    assert (
        submit(
            c,
            p,
            True,
            value=dict(vote="agree", prediction="arbitrary text", reason="ok"),
        )
        is None
    )
    assert submit(c, p, True, grant=dict(writer(p, True), actor="")) is None


@pytest.mark.parametrize("forecast_at", [None, T + 2])
def test_no_prior_forecast_preserves_measurement_without_experience(
    case, monkeypatch, forecast_at
):
    from lounge.cache_contribution import history, opinion

    c, p, task = case
    if forecast_at is not None:
        # Even if the host reports planning, equal times do not prove precedence.
        assert submit(c, p, at=forecast_at)
    assert seal(c, p, T + 2)
    g = moved(p)
    result = observe(c, g, monkeypatch)
    assert result["detail"]["freeBytes"] == 104 * MIB
    assert result["detail"]["creditedBytes"] == 0
    assert opinion(c, current=lambda: dict(plan=p, canRead=True)) is None
    assert history(c, current=lambda: g) == {}
    d, to = decision(c, g, task)
    assert not to and d["proposalsUsingExperience"] == 0
    assert "errorBytes" not in d["owner"]


def closing(plan):
    return dict(
        plan=plan,
        phase="closing",
        allowed=True,
        role="executor",
        actor="E",
        session="se",
        execution="U",
    )


def seal(c, plan, at=T + 1):
    from lounge.cache_contribution import close_plan

    return close_plan(c, current=lambda: closing(plan), now=lambda: at)


def test_receipt_needs_a_prior_close_even_with_valid_plan(case):
    from lounge.cache_contribution import record_move

    c, p, _ = case
    assert submit(c, p)
    assert record_move(c, current=lambda: moved(p)) is None
    assert len(c.trace(p["event"])["evidence"]) == 1


def test_cannot_claim_an_unseen_basis(case):
    c, p, _ = case
    for role in (False, True):
        g = writer(p, role)
        g.pop("seenBasis")
        assert submit(c, p, role, grant=g) is None
        assert submit(c, p, role, grant=dict(g, seenBasis="other")) is None
        assert submit(c, p, role)
    assert len(c.trace(p["event"])["evidence"]) == 2


def test_late_review_after_close_before_receipt_is_not_experience(case, monkeypatch):
    from lounge.cache_contribution import opinion

    c, p, task = case
    first = submit(c, p)
    assert first
    mark = seal(c, p)
    assert mark
    db = Core(c.path, c.backend)
    assert seal(db, p, T + 8) == mark
    assert submit(db, p, True, at=T) is None
    assert opinion(db, current=lambda: dict(plan=p, canRead=True)) is None
    trace = db.trace(p["event"])
    assert len(trace["evidence"]) == 1
    assert [s["kind"] for s in trace["signals"]] == [
        "cache_contribution",
        "cache_plan_closed",
    ]
    assert trace["signals"][1]["evidence_ids"] == first["evidence_ids"]
    assert not any(
        trace[k]
        for k in (
            "receipts",
            "approval_requests",
            "approval_decisions",
            "tools",
            "bridge",
        )
    )
    g = moved(p)
    assert observe(db, g, monkeypatch)
    d, to = decision(db, g, task)
    assert to == {"owner": "A1"} and d["advisor"]["reason"] == "no_relevant_experience"


def test_close_replays_once_and_never_moves_to_other_event(case, monkeypatch):
    from lounge.cache_contribution import close_plan, history, opinion, record_move

    c, p, task = case
    a = submit(c, p)
    j = submit(c, p, True, at=T + 1)
    mark = seal(c, p)
    assert a and j and mark
    db = Core(c.path, c.backend)
    assert seal(db, p, T + 20) == mark
    assert seal(db, dict(p, event=task["event"])) is None
    assert seal(db, dict(p, basis="changed")) is None
    assert submit(db, dict(p, event=task["event"])) is None
    grant = closing(p)
    for key in ("session", "actor", "execution"):
        assert (
            close_plan(db, current=lambda: grant | {key: "other"}, now=lambda: T + 1)
            is None
        )
    g = moved(p)
    for field in (
        "event",
        "registration",
        "mac",
        "task",
        "target",
        "volume",
        "fingerprint",
        "basis",
        "revision",
        "seq",
    ):
        changed = dict(p)
        changed[field] = (
            task["event"]
            if field == "event"
            else (p[field] + 1 if type(p[field]) is int else "changed")
        )
        assert record_move(db, current=lambda: moved(changed)) is None
    for part in (dict(actor="other"), dict(execution="other"), dict(finishedAt=T)):
        assert (
            record_move(db, current=lambda: g | dict(receipt=g["receipt"] | part))
            is None
        )
    assert not db.trace(task["event"])["evidence"]
    assert len(db.trace(p["event"])["evidence"]) == 2
    eid = record_move(db, current=lambda: g)
    assert eid
    again = Core(c.path, c.backend)
    assert record_move(again, current=lambda: g) == eid
    assert seal(again, p, T + 20) == mark
    assert opinion(again, current=lambda: dict(canRead=True, plan=p))["author"] == "J1"
    assert observe(again, g, monkeypatch)
    assert observe(again, g, monkeypatch) is None
    d, to = decision(again, g, task)
    assert to == {"owner": "A1", "advisor": "J1"}
    assert (d["owner"]["cite"], d["advisor"]["cite"]) == (a["id"], j["id"])
    trace = again.trace(p["event"])
    assert [s["kind"] for s in trace["signals"]].count("cache_plan_closed") == 1
    assert len(trace["signals"]) == 4 and len(trace["evidence"]) == 4
    selected = again.trace(task["event"])["signals"][0]
    for change in [
        dict(plan=dict(p, basis="changed")),
        dict(plan=dict(p, revision=3)),
        dict(canRead=False, reuse=[]),
    ]:
        live = dict(g, canRead=True) | change
        assert opinion(again, current=lambda: live) is None

        def current():
            return dict(task, history=history(again, current=lambda: live))

        assert current()["history"] == {}
        assert recipients(again, selected["id"], current=current) is None
        assert propose(again, current=current) is None
    assert again.trace(task["event"])["signals"] == [selected]


def test_close_requires_live_context_and_cannot_backdate(case):
    from lounge.cache_contribution import close_plan

    c, p, _ = case
    assert submit(c, p) and submit(c, p, True, at=T + 1)
    grant = closing(p)
    for key in grant:
        missing = grant.copy()
        del missing[key]
        assert close_plan(c, current=lambda: missing, now=lambda: T + 1) is None
    for change in (
        dict(allowed=False),
        dict(role="reviewer"),
        dict(phase="planning"),
        dict(plan=dict(p, basis="other")),
        dict(plan=dict(p, revision=3)),
    ):
        assert close_plan(c, current=lambda: grant | change, now=lambda: T + 1) is None
    replies = iter((grant, None))
    assert close_plan(c, current=lambda: next(replies), now=lambda: T + 1) is None
    assert seal(c, p, T) is None
    assert len(c.trace(p["event"])["signals"]) == 2
    with pytest.raises(RuntimeError):
        with c.tx():
            assert seal(c, p)
            raise RuntimeError("interrupt")
    assert len(c.trace(p["event"])["signals"]) == 2
    assert seal(Core(c.path, c.backend), p)


def test_first_claim_already_binds_task_revision_to_event(case):
    c, p, task = case
    assert submit(c, p)
    db = Core(c.path, c.backend)
    copy = dict(p, event=task["event"])
    assert submit(db, copy) is None
    assert seal(db, copy) is None
    assert not db.trace(task["event"])["signals"]
    assert submit(db, p, True, at=T + 1) and seal(db, p)


def test_close_freezes_references_after_a_last_concurrent_reply(case):
    from lounge.cache_contribution import close_plan, record_move

    c, p, _ = case
    assert submit(c, p)

    def clock():
        assert submit(c, p, True, at=T + 1)
        return T + 1

    key = close_plan(c, current=lambda: closing(p), now=clock)
    if key is None:
        assert seal(c, p)
    assert record_move(c, current=lambda: moved(p))
    assert len(c.trace(p["event"])["signals"]) == 3


def test_reviewer_overlapping_close_cannot_append_after_it(case):
    from lounge.cache_contribution import contribute, opinion

    c, p, _ = case
    assert submit(c, p)

    def clock():
        assert seal(c, p)
        return T

    assert (
        contribute(
            c,
            p,
            dict(vote="agree", reason="Supported"),
            current=lambda: writer(p, True),
            now=clock,
        )
        is None
    )
    assert opinion(c, current=lambda: dict(plan=p, canRead=True)) is None
    assert len(c.trace(p["event"])["evidence"]) == 1


def test_incomplete_close_is_not_a_receipt_binding(case):
    from lounge.cache_contribution import record_move

    c, p, _ = case
    # Simulate an incomplete persisted signal via the public Core API.
    c.record_signal(
        dict(
            event_id=p["event"],
            kind="cache_plan_closed",
            ref_id="U",
            detail=p,
            evidence_ids=[],
        )
    )
    assert record_move(c, current=lambda: moved(p)) is None
    assert seal(c, p) is None
    assert not c.trace(p["event"])["evidence"]
