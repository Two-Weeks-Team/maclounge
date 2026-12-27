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
    assert len(trace["evidence"]) == 3 and len(trace["signals"]) == 2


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
    assert observe(c, moved(p) | dict(observer=actor), monkeypatch, probe) is None
    assert len(c.trace(p["event"])["signals"]) == 2


def test_switching_basis_before_move_cannot_bind_unrelated_work(case):
    from lounge.cache_contribution import record_move

    c, p, _ = case
    assert submit(c, p)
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
    g = moved(p)
    result = observe(c, g, monkeypatch)
    assert result["detail"]["freeBytes"] == 104 * MIB
    assert result["detail"]["creditedBytes"] == 0
    assert opinion(c, current=lambda: dict(plan=p, canRead=True)) is None
    assert history(c, current=lambda: g) == {}
    d, to = decision(c, g, task)
    assert not to and d["proposalsUsingExperience"] == 0
    assert "errorBytes" not in d["owner"]
