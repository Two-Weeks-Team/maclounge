"""T07 storage comparison: scoring of the Mac's policies on the synthetic disk records and the lounge's follow-up on a
raised alert with and without the extra job-record lookup, on both ledgers. Kept apart from the six cleanup cases."""

import pytest
from lounge import storage_compare as sc


def case(id):
    return next(c for c in sc.cases() if c["id"] == id)


def test_the_records_are_synthetic_and_labelled():
    rows = sc.cases()
    assert [c["id"] for c in rows] == [
        "plenty",
        "found",
        "decline",
        "small_disk",
        "dip",
        "oscillate",
        "huge_low",
    ]
    assert all("alert" in c["expect"] for c in rows)


def test_follow_up_keeps_the_policy_version_read_on_the_mac():
    mark = dict(stage="warning", free=19_960_000_000, policy=2)
    assert "정책 판본 2" in sc.pressure_text(case("found"), mark)
    del mark["policy"]
    assert "정책 판본 1" in sc.pressure_text(case("found"), mark)


def test_scoring_counts_a_miss_a_false_alarm_a_repeat_lead_and_forecast():
    decline = case("decline")
    marks = [
        dict(t=1620, change="raised", stage="caution", runsOut=None, free=1),
        dict(t=2700, change="raised", stage="warning", runsOut=1300, free=1),
        dict(t=2800, change="raised", stage="warning", runsOut=1100, free=1),
    ]
    s = sc.score(decline, marks)
    assert (
        s["correct"],
        s["lead_s"],
        s["raises"],
        s["same_stage_repeats"],
        s["forecast_error_s"],
    ) == (True, 1980, 3, 1, 0)
    assert s["stages"] == ["caution", "warning", "warning"]
    assert sc.score(case("found"), [])["correct"] is False
    dip = sc.score(
        case("dip"),
        [
            dict(t=600, change="raised", stage="urgent", free=1),
            dict(t=755, change="ended", free=1),
        ],
    )
    assert (dip["correct"], dip["retracted"]) == (False, True)


@pytest.mark.parametrize("backend", ["ref", "rust"])
@pytest.mark.parametrize(
    "id,variant,decision,drafts",
    [
        ("found", "lookup", "act", 1),
        ("found", "no_lookup", "hold", 0),
        ("small_disk", "lookup", "hold", 0),
    ],
)
def test_the_follow_up_names_a_cause_only_after_reading_the_job_record(
    tmp_path, backend, id, variant, decision, drafts
):
    mark = dict(
        t=5, change="raised", stage="warning", runsOut=None, free=19_960_000_000
    )
    r = sc.follow_up(tmp_path, backend, case(id), mark, variant)
    assert (r["decision"], r["drafts"], r["receipts"]) == (decision, drafts, 0)
    assert ("read_storage_jobs" in r["calls"]) == (variant == "lookup")
    assert all(
        status == "success"
        for name, status in r["returns"].items()
        if name.startswith("read_")
    )


def test_every_stage_raise_is_followed_up_not_only_the_first(tmp_path):
    # The decline case raises caution, warning and urgent; the Mac tells the lounge each time.
    marks = [
        dict(
            t=1620, change="raised", stage="caution", runsOut=None, free=40_000_000_000
        ),
        dict(
            t=2700, change="raised", stage="warning", runsOut=1300, free=25_000_000_000
        ),
        dict(t=3500, change="raised", stage="urgent", runsOut=500, free=10_000_000_000),
    ]
    swift = [
        dict(id=c["id"], fixed=[], stepwise=marks if c["id"] == "decline" else [])
        for c in sc.cases()
    ]
    out = sc.compare(swift, tmp_path)
    runs = [f for f in out["follow_up"] if f["case"] == "decline"]
    assert sorted({(f["at"], f["stage"]) for f in runs}) == [
        (1620, "caution"),
        (2700, "warning"),
        (3500, "urgent"),
    ]
    assert len(runs) == 3 * 2 * 2
    assert sum(f["first"] for f in runs) == 4
    assert out["stepwise"]["raises"] == 3
    assert out["lookup"] == dict(correct=6, runs=6, first_raise_runs=2)
    assert "실제 기기 측정 아님" in out["sample"]
