"""The comparison refuses results that flatter the lounge, and claims only what the locked plan measured."""

import copy

import pytest
from lounge.benchmark import Invalid, cases, judge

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
        case_hash=f"h{n}",
        owner_minutes=minutes,
        **kw,
    )


def plan(rows, **kw):
    return (
        dict(
            axis="A",
            lounge="lounge",
            assigned=sorted(r["trial_id"] for r in rows),
            development_hashes=["dev1"],
            min_pairs=10,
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
