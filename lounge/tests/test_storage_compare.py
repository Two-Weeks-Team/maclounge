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


def test_scoring_counts_a_miss_a_false_alarm_a_repeat_lead_and_forecast():
    decline = case("decline")
    marks = [
        dict(t=1620, change="raised", stage="caution", runsOut=None, free=1),
        dict(t=2700, change="raised", stage="warning", runsOut=1300, free=1),
        dict(t=2800, change="raised", stage="warning", runsOut=1100, free=1),
    ]
    s = sc.score(decline, marks)
    assert (s["correct"], s["lead_s"], s["repeats"], s["forecast_error_s"]) == (
        True,
        1980,
        1,
        0,
    )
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
