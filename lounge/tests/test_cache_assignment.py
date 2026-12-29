"""Local C5 proposal tests. Stable device/agent ids, synthetic history, no dispatch."""

import pytest
from cottage.core import Core, canonical
from lounge.cache_observer import read_back

MIB = 1024**2


@pytest.fixture(params=["ref", "rust"])
def ledger(request, tmp_path):
    return Core(tmp_path / "test.db", request.param)


def event(c, task):
    return c.ingest(
        dict(source="paste", kind="user_share", subject=f"Synthetic {task}")
    )[1]["id"]


class Probe:
    mac = "M"

    def __init__(self, actor, free):
        self.actor = actor
        self.free = free

    def fingerprint(self, alias):
        return {"S": "absent", "D": "F"}[alias]

    def free_bytes(self, volume):
        assert volume == "V"
        return self.free


def history(
    c,
    role,
    author,
    *,
    free=104 * MIB,
    forecast=100 * MIB,
    state="moved",
    task=None,
    seq=None,
    measured=None,
    observer=None,
):
    owner = role == "owner"
    task = task or ("K" if owner else "K0")
    seq = seq or (42 if owner else 39)
    measured = measured or (22 if owner else 17)
    observer = observer or ("O" if owner else "O0")
    eid = event(c, task)
    common = dict(registration="P", mac="M", task=task, revision=2, target="X")
    contribution = dict(
        **common, kind="cache-review", role=role, author=author, at=measured - 2
    )
    if owner:
        contribution.update(forecastBytes=forecast)
    else:
        contribution.update(vote="agree", prediction=state)
    prior = c.add_evidence(
        dict(
            event_id=eid,
            source_ref="cache-contribution",
            excerpt=canonical(contribution),
        )
    )
    ref = dict(
        **common, execution="U" + task, receipt="R" + task, volume="V", fingerprint="F"
    )
    move = dict(
        **ref,
        actor="E",
        source="S",
        destination="D",
        seq=seq - 1,
        finishedAt=measured - 1,
        movedBytes=8 * MIB,
        beforeBytes=100 * MIB,
        afterBytes=100 * MIB,
        emptied=False,
    )
    proof = c.add_evidence(
        dict(event_id=eid, source_ref="cache-move", excerpt=canonical(move))
    )
    grant = dict(
        event=eid,
        receipt=move,
        evidence=proof["id"],
        observer=observer,
        approved=True,
        through=seq - 1,
        outcome="moved",
    )
    result = read_back(
        c,
        dict(ref=ref, lookup=ref["receipt"], seq=seq),
        observer=Probe(observer, free),
        current=lambda: grant,
        now=lambda: measured,
    )
    assert result
    return dict(
        mac="M",
        kind="cache-review",
        contribution=prior["id"],
        result=result["id"],
        recordedAt=measured + 1,
        body=contribution,
        receipt=move,
    )


def proposal(c, a="A1", j="J1"):
    h2 = history(c, "advisor", j)
    h1 = history(c, "owner", a)
    return dict(
        event=event(c, "K2"),
        mac="M",
        registration="P",
        kind="cache-review",
        task="K2",
        revision=1,
        at=30,
        roles=dict(owner=["A1", "A2"], advisor=["J1", "J2"]),
        denied=[],
        models=dict(A1="m1", A2="m2", J1="m2", J2="m1"),
        history=dict(H1=h1, H2=h2),
    )


def choose(c, scope):
    from lounge.cache_assignment import propose

    return propose(c, current=lambda: scope)


@pytest.mark.parametrize("owner,advisor", [("A1", "J1"), ("A2", "J1"), ("A1", "J2")])
def test_swapping_one_contributor_changes_only_that_recipient(ledger, owner, advisor):
    scope = proposal(ledger, owner, advisor)
    signal = choose(ledger, scope)
    d = signal["detail"]
    assert d["owner"]["selected"] == owner
    assert d["advisor"]["selected"] == advisor
    assert d["owner"]["errorBytes"] == 4 * MIB
    assert d["advisor"]["prediction"] == d["advisor"]["actual"] == "moved"
    for role, key in (("owner", "H1"), ("advisor", "H2")):
        h = scope["history"][key]
        assert d[role]["cite"] == key
        assert d[role]["contribution"] == h["contribution"]
        assert d[role]["result"] == h["result"]
        assert d[role]["selected"] == h["body"]["author"]
    assert d["proposalsUsingExperience"] == 1
    scope["models"].update(A1="m3", J1="m4")
    for ids in scope["roles"].values():
        ids.reverse()
    assert choose(Core(ledger.path, ledger.backend), scope) == signal
    trace = ledger.trace(scope["event"])
    assert trace["signals"] == [signal]
    assert not any(
        trace[k]
        for k in (
            "approval_requests",
            "approval_decisions",
            "receipts",
            "tools",
            "bridge",
        )
    )


@pytest.mark.parametrize(
    "case",
    [
        "no-contribution",
        "missing-signal",
        "foreign",
        "future",
        "other-work",
        "wrong-target",
        "wrong-registration",
        "self",
        "edited",
        "spliced",
        "missing-forecast",
        "wrong-receipt",
        "late-contribution",
        "wrong-role",
    ],
)
def test_unusable_owner_history_is_held_without_breaking_advice(ledger, case):
    scope = proposal(ledger)
    h = scope["history"]["H1"]
    if case == "no-contribution":
        h.pop("contribution")
    elif case == "missing-signal":
        h["result"] = "missing"
    elif case == "foreign":
        h["mac"] = "N"
    elif case == "future":
        h["recordedAt"] = 31
    elif case == "other-work":
        h["kind"] = "another-kind"
    elif case == "wrong-target":
        h["body"]["target"] = "other"
    elif case == "wrong-registration":
        h["receipt"]["registration"] = "changed"
    elif case == "self":
        h["body"]["author"] = "O"
        scope["roles"]["owner"].append("O")
    elif case == "edited":
        h["body"]["author"] = "A2"
    elif case == "spliced":
        h["result"] = scope["history"]["H2"]["result"]
    elif case == "missing-forecast":
        h["body"]["forecastBytes"] = None
    elif case == "wrong-receipt":
        h["receipt"]["afterBytes"] = 7
    elif case == "late-contribution":
        h["body"]["at"] = 22
    elif case == "wrong-role":
        h["body"]["role"] = "advisor"
    detail = choose(ledger, scope)["detail"]
    assert detail["owner"] == dict(
        selected=None, cite=None, reason="no_relevant_experience", hold="no_default"
    )
    assert detail["advisor"]["selected"] == "J1"
    assert detail["proposalsUsingExperience"] == 1


def test_no_history_and_no_grants_are_distinct_holds(ledger):
    scope = proposal(ledger)
    scope.update(history={}, denied=["J2", "J1"])
    d = choose(ledger, scope)["detail"]
    assert d["owner"]["hold"] == "no_default"
    assert d["advisor"]["hold"] == "no_eligible_agent"
    assert d["excluded"] == ["J1", "J2"]
    assert d["proposalsUsingExperience"] == 0
    for role in ["owner", "advisor"]:
        assert d[role]["selected"] is None and d[role]["cite"] is None
        assert d[role]["reason"] == "no_relevant_experience"


def test_same_proposal_cannot_reveal_revoked_evidence_or_reassign(ledger):
    scope = proposal(ledger)
    original = choose(ledger, scope)
    for change in [
        dict(denied=["A1"]),
        dict(history={}),
        dict(registration="different", history={}),
        dict(roles=dict(owner=["A2"], advisor=["J1"])),
    ]:
        assert choose(ledger, scope | change) is None
    assert ledger.trace(scope["event"])["signals"] == [original]


def test_missing_or_changing_authority_writes_nothing(ledger):
    from lounge.cache_assignment import propose

    scope = proposal(ledger)
    for key in (
        "denied",
        "roles",
        "registration",
        "mac",
        "at",
        "event",
        "task",
        "history",
        "revision",
    ):
        broken = scope.copy()
        broken.pop(key)
        assert choose(ledger, broken) is None
    assert choose(ledger, None) is None
    for altered in (None, scope | dict(denied=["J1"])):
        snapshots = iter([scope, altered])
        assert propose(ledger, current=lambda: next(snapshots)) is None
    assert not ledger.trace(scope["event"])["signals"]


def test_tie_without_policy_never_uses_candidate_order_or_model(ledger):
    scope = proposal(ledger)
    scope["history"]["H3"] = history(
        ledger, "owner", "A2", task="K3", seq=45, measured=25
    )
    d = choose(ledger, scope)["detail"]
    assert d["owner"]["selected"] is None and d["owner"]["cite"] is None
    assert d["owner"]["hold"] == "multiple_candidates"
    assert d["advisor"]["selected"] == "J1"


def test_observer_is_not_the_contributor_and_incomplete_reading_is_not_experience(
    ledger,
):
    scope = proposal(ledger)
    scope["history"]["H1"] = history(
        ledger, "owner", "A1", task="K3", seq=45, measured=25, observer="A1"
    )
    scope["history"]["H2"] = history(
        ledger, "advisor", "J1", task="K4", seq=48, measured=28, free=None
    )
    d = choose(ledger, scope)["detail"]
    assert not d["proposalsUsingExperience"]
    assert all(d[role]["selected"] is None for role in ["owner", "advisor"])


def test_recipients_are_the_recorded_choices_only_while_still_permitted(ledger):
    from lounge.cache_assignment import recipients

    scope = proposal(ledger, "A2", "J2")
    assert recipients(ledger, "absent", current=lambda: scope) is None
    assert not ledger.trace(scope["event"])["signals"]
    signal = choose(ledger, scope)
    key = signal["id"]
    assert recipients(ledger, key, current=lambda: scope) == {
        "owner": "A2",
        "advisor": "J2",
    }
    for change in (
        dict(denied=["A2"]),
        dict(history={}),
        dict(mac="N"),
        dict(revision=2),
    ):
        assert recipients(ledger, key, current=lambda: scope | change) is None
    assert ledger.trace(scope["event"])["signals"] == [signal]


def test_backfilled_contribution_cannot_rewrite_an_already_measured_result(ledger):
    scope = proposal(ledger)
    item = scope["history"]["H1"]
    item["body"]["author"] = "A2"
    event_id = ledger.get("signals", item["result"])["event_id"]
    late = ledger.add_evidence(
        dict(
            event_id=event_id,
            source_ref="cache-contribution",
            excerpt=canonical(item["body"]),
        )
    )
    item["contribution"] = late["id"]
    d = choose(ledger, scope)["detail"]
    assert d["owner"]["selected"] is None and d["advisor"]["selected"] == "J1"


def test_same_agent_cannot_advise_itself_and_no_duplicate_on_changed_proposal(ledger):
    scope = proposal(ledger, "A1", "A1")
    scope["roles"]["advisor"].append("A1")
    signal = choose(ledger, scope)
    d = signal["detail"]
    assert d["owner"]["selected"] == "A1"
    assert d["advisor"]["hold"] == "same_agent" and d["advisor"]["selected"] is None
    assert choose(ledger, scope | dict(event=event(ledger, "different"))) is None


def test_unmatched_prediction_cannot_select_an_advisor(ledger):
    scope = proposal(ledger)
    scope["history"]["H2"] = history(
        ledger, "advisor", "J2", state="restored", task="K3", seq=45, measured=25
    )
    d = choose(ledger, scope)["detail"]
    assert d["advisor"]["selected"] is None and d["owner"]["selected"] == "A1"


def test_model_change_during_selection_does_not_change_authority(ledger):
    from lounge.cache_assignment import propose

    scope = proposal(ledger)
    answers = iter([scope, scope | dict(models={"A1": "different"})])
    assert (
        propose(ledger, current=lambda: next(answers))["detail"]["owner"]["selected"]
        == "A1"
    )


def test_missing_forecast_keeps_real_measurement_without_a_forecast_claim(ledger):
    scope = proposal(ledger)
    h = history(ledger, "owner", "A1", task="K3", seq=45, measured=25, forecast=None)
    scope["history"]["H1"] = h
    assert choose(ledger, scope)["detail"]["owner"]["selected"] is None
    assert ledger.get("signals", h["result"])["detail"]["freeBytes"] == 104 * MIB


def test_copied_signal_with_edited_measurement_is_not_a_source(ledger):
    scope = proposal(ledger)
    h = scope["history"]["H1"]
    row = ledger.get("signals", h["result"])
    row["detail"]["freeBytes"] += 1
    h["result"] = ledger.add("signals", row["event_id"], row)["id"]
    assert choose(ledger, scope)["detail"]["owner"]["selected"] is None


def test_changing_list_order_during_check_is_not_a_change_of_scope(ledger):
    from lounge.cache_assignment import propose

    scope = proposal(ledger)
    reverse = {role: ids[::-1] for role, ids in scope["roles"].items()}
    replies = iter([scope, scope | dict(roles=reverse)])
    assert (
        propose(ledger, current=lambda: next(replies))["detail"]["advisor"]["selected"]
        == "J1"
    )
