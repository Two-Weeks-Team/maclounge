"""The comparison refuses results that flatter the lounge, and claims only what the locked plan measured."""

import copy

import pytest
from lounge.benchmark import LOCKED, Invalid, cases, judge

BASE = dict(
    case_family="A03",
    product_version="1",
    device_pair="mac-iphone",
    mode="auto",
    account_tier="test",
    participant_count=1,
    wall_seconds=60,
    interrupts=0,
    transfer_count=0,
    fee_known=True,
    extra_cost=0,
    critical_error=0,
    required_facts=3,
    verified_facts=3,
    task_complete=True,
    unauthorized_effects=0,
    stale_effects=0,
    leaked_fields=0,
    trace_ref="runs/x.jsonl",
    exclusion_reason="",
    access="available",
)


def trial(arm, n, minutes, **kw):
    return dict(
        BASE,
        trial_id=f"{arm}-{n}",
        arm=arm,
        # Each product gets its own case of the same difficulty; the plan pairs them.
        case_hash=f"{arm}-h{n}",
        pair_id=f"p{n}",
        owner_minutes=minutes,
        **kw,
    )


def plan(rows, **kw):
    return (
        dict(
            axis="A",
            lounge="lounge",
            trials=[{k: r[k] for k in LOCKED} for r in rows],
            development_hashes=["dev1"],
            min_pairs=10,
            participants=12,
            locked_at="2026-12-20T00:00:00Z",
        )
        | kw
    )


def fair(n=20, lounge=4.0, other=10.0):
    return [trial("lounge", i, lounge) for i in range(n)] + [
        trial("Muse", i, other) for i in range(n)
    ]


def test_a_clear_paired_win_passes_with_its_scope():
    rows = fair()
    out = judge(plan(rows), rows)
    assert out["Muse"]["verdict"] == "PASS"
    assert out["Muse"]["median_saving"] == pytest.approx(0.6)
    assert out["Muse"]["pairs"] == 20
    assert out["Muse"]["cost"] == "lounge not higher"


def test_a_removed_unfavourable_failure_is_refused():
    rows = fair()
    rows[0] = dict(rows[0], task_complete=False)
    trimmed = [r for r in rows if r["trial_id"] != "lounge-0"]
    with pytest.raises(Invalid, match="lounge-0"):
        judge(plan(rows), trimmed)
    hidden = copy.deepcopy(rows)
    hidden[0]["exclusion_reason"] = "outlier"
    with pytest.raises(Invalid, match="outlier"):
        judge(plan(rows), hidden)


def test_a_manual_handoff_counted_as_automatic_is_refused():
    rows = fair()
    rows[3] = dict(rows[3], transfer_count=2)
    with pytest.raises(Invalid, match="manual"):
        judge(plan(rows), rows)
    rows[3]["mode"] = "with_handoff"
    assert judge(plan(rows), rows)["Muse"]["auto_only_pairs"] == 19


def test_a_reused_case_is_refused():
    rows = fair()
    rows[5] = dict(rows[5], case_hash="dev1")
    with pytest.raises(Invalid, match="development"):
        judge(plan(rows), rows)
    rows = fair()
    rows.append(dict(rows[0], trial_id="lounge-again"))
    with pytest.raises(Invalid, match="twice"):
        judge(plan(rows), rows)


def test_an_inaccessible_competitor_is_not_run_never_a_loss():
    rows = [trial("lounge", i, 4.0) for i in range(20)]
    lost = [
        trial("Dots", i, 0.0, access="no_access", task_complete=False)
        for i in range(20)
    ]
    with pytest.raises(Invalid, match="no_access"):
        judge(plan(rows + lost), rows + lost)
    skipped = [
        trial(
            "Dots",
            i,
            0.0,
            access="no_access",
            task_complete=None,
            exclusion_reason="no_access",
        )
        for i in range(20)
    ]
    out = judge(plan(rows + skipped), rows + skipped)
    assert out["Dots"]["verdict"] == "NOT_RUN"


def test_one_critical_error_fails_whatever_the_time():
    rows = fair()
    rows[2] = dict(rows[2], stale_effects=1)
    assert judge(plan(rows), rows)["Muse"]["verdict"] == "FAIL"


def test_more_interruptions_or_a_lower_completion_rate_fail():
    rows = fair()
    for r in rows[:20]:
        r["interrupts"] = 1
    assert "interrupts" in judge(plan(rows), rows)["Muse"]["reasons"][0]
    rows = fair()
    rows[0] = dict(rows[0], task_complete=False)
    rows[1] = dict(rows[1], task_complete=False)
    out = judge(plan(rows), rows)["Muse"]
    assert out["verdict"] == "FAIL" and "completion" in out["reasons"][0]


def test_too_few_pairs_or_an_uncertain_direction_holds():
    rows = fair(n=6)
    assert judge(plan(rows), rows)["Muse"]["verdict"] == "HOLD"
    rows = [trial("lounge", i, 9.0 if i % 2 else 2.0) for i in range(20)] + [
        trial("Muse", i, 6.0) for i in range(20)
    ]
    out = judge(plan(rows), rows)["Muse"]
    assert out["verdict"] in ("HOLD", "FAIL") and out["verdict"] != "PASS"


def test_unknown_cost_makes_no_cost_claim_and_zero_second_rivals_make_no_time_claim():
    rows = fair()
    rows[25] = dict(rows[25], fee_known=False)
    assert judge(plan(rows), rows)["Muse"]["cost"] == "unknown"
    rows = [trial("lounge", i, 4.0) for i in range(20)] + [
        trial("Muse", i, 0.0) for i in range(20)
    ]
    out = judge(plan(rows), rows)["Muse"]
    assert out["verdict"] == "HOLD" and out["pairs"] == 0


def test_holm_correction_across_products_in_one_axis():
    rows = fair()
    rows += [trial("Duet", i, 4.4 if i < 14 else 3.0) for i in range(20)]
    out = judge(plan(rows), rows)
    assert out["Muse"]["p_holm"] >= out["Muse"]["p"]
    assert out["Duet"]["verdict"] != "PASS"


def test_the_case_table_keeps_axes_apart_and_marks_access():
    table = cases()
    assert [c["case_id"] for c in table] == ["A", "B", "C1", "C2"]
    assert set(table[2]["families"]) == {
        "A03",
        "A04",
        "A05",
        "B03",
        "B04",
        "B06",
        "B09",
    }
    assert all(
        table[0]["access"][arm] in ("not_run", "no_access") for arm in table[0]["arms"]
    )
    assert not set(table[0]["families"]) & set(table[1]["families"])


def audit(case):
    """The coordinator's audit cases, each on the same twenty planned pairs."""
    rows = fair()
    locked = plan(rows)
    if case == "hide_failure":
        rows[0] |= dict(task_complete=False, exclusion_reason="no_access")
    elif case == "duplicate_id":
        rows.append(dict(rows[0], case_hash="unplanned"))
    elif case == "no_facts":
        for t in rows[:20]:
            t["verified_facts"] = 0
    elif case == "negative_time":
        for t in rows[:20]:
            t["owner_minutes"] = -1
    elif case == "string_false":
        for t in rows[:20]:
            t["task_complete"] = "false"
    elif case == "reassign":
        for t in rows[20:]:
            t["arm"] = "other"
    elif case == "new_case":
        rows[0] = dict(rows[0], case_hash="swapped")
    elif case == "new_pair":
        rows[0] = dict(rows[0], pair_id="p7")
    return locked, rows


@pytest.mark.parametrize(
    "case, why",
    [
        ("hide_failure", "although the product was reachable"),
        ("duplicate_id", "recorded twice"),
        ("negative_time", "owner_minutes"),
        ("string_false", "true or false"),
        ("reassign", "arm differ from the locked plan"),
        ("new_case", "case_hash differ"),
        ("new_pair", "pair_id differ"),
    ],
)
def test_the_audit_cases_are_refused(case, why):
    with pytest.raises(Invalid, match=why):
        judge(*audit(case))


def test_done_without_the_required_facts_is_not_a_correct_completion():
    out = judge(*audit("no_facts"))["Muse"]
    assert out["verdict"] == "FAIL" and out["completion"] == 0


def test_more_facts_verified_than_required_is_refused():
    rows = fair()
    rows[1]["verified_facts"] = 4
    with pytest.raises(Invalid, match="verified_facts"):
        judge(plan(rows), rows)


def test_pairs_follow_the_plan_not_the_case():
    rows = fair()
    out = judge(plan(rows), rows)["Muse"]
    assert out["pairs"] == 20, (
        "different cases of the same difficulty, paired by the plan"
    )
    assert {r["case_hash"] for r in rows[:20]}.isdisjoint(
        r["case_hash"] for r in rows[20:]
    )


def test_automatic_only_numbers_stand_apart():
    rows = fair()
    for r in rows[20:32]:
        r |= dict(mode="with_handoff", transfer_count=1, owner_minutes=5.0)
    out = judge(plan(rows), rows)["Muse"]
    assert out["auto_only_pairs"] == 8
    assert out["auto_only_median_saving"] == pytest.approx(0.6)
    assert out["median_saving"] < 0.6, "the mixed figure includes the handoff pairs"


def test_one_participant_is_never_generalised():
    rows = fair()
    assert (
        "that person's cases only"
        in judge(plan(rows, participants=1), rows)["Muse"]["scope"]
    )
    assert judge(plan(rows), rows)["Muse"]["scope"].startswith("12 participants")


def test_the_example_plan_runs_and_claims_nothing():
    import json

    from lounge.paths import ROOT

    folder = ROOT / "quality/benchmark-example"
    lines = (folder / "trials.jsonl").read_text().splitlines()
    out = judge(
        json.loads((folder / "plan.json").read_text()),
        [json.loads(x) for x in lines if x],
    )
    assert out["Muse"]["verdict"] == "HOLD", "three pairs are fewer than the plan locks"
    assert out["Pickle"]["verdict"] == "NOT_RUN" and out["Pickle"]["supported"] == 0
    assert out["Muse"]["supported"] == 1
