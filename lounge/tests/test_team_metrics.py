"""ML06.3: ten crossed pairs pass only with 20% less intervention, no fewer correct completions and no higher cost."""

from lounge.team_metrics import evaluate


def arm(seconds, completed=1, cost=1.0, wait=0, **extra):
    split = dict(explain=seconds - 3, approve=1, recover=1, rework=1)
    return dict(
        seconds=split,
        wait=wait,
        completed=completed,
        claimed=completed,
        cost=cost,
        evidence=["log"],
        **extra,
    )


def pairs(n=10, manual=None, team=None, **change):
    out = []
    for i in range(n):
        row = dict(
            id=f"p{i}",
            order="manual_first" if i % 2 else "team_first",
            model="m1",
            device="mac-1",
            manual=manual(i) if manual else arm(100),
            team=team(i) if team else arm(80, wait=600),
        )
        row.update(change)
        out.append(row)
    return out


def test_team_metrics():
    # Waiting is kept apart: ten minutes of it does not count against the team.
    ok = evaluate(pairs())
    assert ok["verdict"] == "pass" and ok["reasons"] == []
    assert (
        ok["reduction"] == 0.2
        and ok["manual_median"] == 100
        and ok["team_median"] == 80
    )

    # Time, quality and cost must all hold.
    assert evaluate(pairs(team=lambda i: arm(81)))["reasons"] == ["time"]
    assert evaluate(pairs(team=lambda i: arm(80, completed=0 if i == 0 else 1)))[
        "reasons"
    ] == ["quality"]
    assert evaluate(pairs(team=lambda i: arm(80, cost=1.5)))["reasons"] == ["cost"]
    for got in (evaluate(pairs(team=lambda i: arm(81))),):
        assert got["verdict"] == "fail" and got["stopped"] is False

    # Missing cost, too few pairs, an uncrossed order or another model is not judged.
    unjudged = [
        (pairs(team=lambda i: arm(80, cost=None)), "cost"),
        (pairs(9), "sample"),
        (pairs(order="manual_first"), "order"),
        (pairs()[:9] + [dict(pairs()[9], model="m2")], "conditions"),
        (pairs(team=lambda i: dict(arm(80), evidence=[])), "evidence"),
        (pairs(team=lambda i: dict(arm(80), seconds=dict(explain=77))), "time_parts"),
        (pairs()[:9] + [pairs()[0]], "sample"),
        (pairs(team=lambda i: dict(arm(80), claimed=None)), "completion"),
    ]
    for rows, reason in unjudged:
        got = evaluate(rows)
        assert got["verdict"] == "inconclusive" and reason in got["reasons"], reason
    zero = [
        dict(
            r,
            manual=dict(
                r["manual"], seconds=dict(explain=0, approve=0, recover=0, rework=0)
            ),
        )
        for r in pairs()
    ]
    assert (
        evaluate(zero)["verdict"] == "inconclusive"
        and "denominator" in evaluate(zero)["reasons"]
    )

    # A false completion or work outside the scope stops the comparison at once.
    false_done = pairs(team=lambda i: dict(arm(80), claimed=2) if i == 3 else arm(80))
    out_of_scope = pairs(team=lambda i: arm(80, out_of_scope=1) if i == 0 else arm(80))
    for rows, reason in (
        (false_done, "false_completion"),
        (out_of_scope, "out_of_scope"),
    ):
        got = evaluate(rows)
        assert got == dict(got, verdict="fail", stopped=True, reasons=[reason])


def test_missing_identity_or_unbounded_values_are_not_judged():
    """Pairs without a model, device or id, blank evidence or values without a bound are never passed or raised."""

    def without(key):
        rows = pairs()
        for row in rows:
            row.pop(key)
        return rows

    def first_team(value):
        return pairs(team=lambda i: value if i == 0 else arm(80))

    endless = arm(80)["seconds"]
    first = pairs()
    first[0].pop("id")
    blank_id = pairs()
    blank_id[0]["id"] = ""
    cases = [
        (without("model"), "conditions"),
        (without("device"), "conditions"),
        (first, "sample"),
        (blank_id, "sample"),
        (first_team(dict(arm(80), evidence=[""])), "evidence"),
        (pairs(team=lambda i: dict(arm(80), evidence="log")), "evidence"),
        (first_team(arm(80, cost=float("inf"))), "cost"),
        (first_team(arm(80, cost=float("nan"))), "cost"),
        (first_team(dict(arm(80), seconds=dict(endless, explain=float("inf")))), "time_parts"),
        (first_team("bad"), "completion"),
        (pairs()[:9] + ["not a pair"], "sample"),
    ]
    for rows, reason in cases:
        got = evaluate(rows)
        assert got["verdict"] == "inconclusive" and reason in got["reasons"], reason
    assert evaluate(pairs())["verdict"] == "pass"


def test_an_order_that_is_not_a_name_is_not_judged():
    """An order given as a list, an object or nothing is inconclusive, never an error; a stop still comes first."""
    for value in (["manual_first", "team_first"], {}, None, 1):
        rows = pairs()
        rows[0]["order"] = value
        got = evaluate(rows)
        assert got["verdict"] == "inconclusive" and "order" in got["reasons"], value
    rows = pairs()
    rows[0]["order"] = ["team_first"]
    rows[1]["team"]["out_of_scope"] = 1
    assert evaluate(rows) == dict(verdict="fail", stopped=True, reasons=["out_of_scope"])
    assert evaluate(pairs())["verdict"] == "pass"


def test_exact_decimal_cutoff_and_equal_total_cost():
    rows = pairs(
        manual=lambda i: arm(100.1, cost=0.3 if i < 5 else 0),
        team=lambda i: arm(80.08, cost=[0.1, 0.2][i % 2]),
    )
    got = evaluate(rows)
    assert got["verdict"] == "pass" and got["reduction"] == 0.2
    assert got["cost"] == {"manual": 1.5, "team": 1.5}
    for row in rows:
        row["team"]["seconds"]["explain"] = 77.08000000000001
    assert evaluate(rows)["reasons"] == ["time"]
    rows[0]["team"]["cost"] = 0.10000000000000002
    assert evaluate(rows)["reasons"] == ["time", "cost"]


def test_overlarge_integer_inputs_and_safety_stops():
    for field, reason in (("cost", "cost"), ("seconds", "time_parts")):
        rows = pairs()
        if field == "cost":
            rows[0]["manual"][field] = 10**400
        else:
            rows[0]["manual"][field]["explain"] = 10**400
        assert evaluate(rows) == dict(
            verdict="inconclusive", stopped=False, reasons=[reason]
        )
        rows[-1]["team"].update(claimed=2, out_of_scope=1)
        assert evaluate(rows) == dict(
            verdict="fail", stopped=True, reasons=["false_completion", "out_of_scope"]
        )


def test_unrepresentable_aggregate_is_not_a_result():
    for case in ("cost", "median", "reduction"):
        rows = pairs()
        for row in rows:
            if case == "cost":
                row["team"]["cost"] = 1e308
            elif case == "median":
                row["team"]["seconds"].update(explain=1e308, approve=1e308)
            else:
                row["manual"]["seconds"].update(
                    explain=5e-324, approve=0, recover=0, rework=0
                )
                row["team"]["seconds"]["explain"] = 1e308
        assert evaluate(rows) == dict(
            verdict="inconclusive", stopped=False, reasons=["range"]
        )


def test_small_positive_reduction_must_not_be_reported_as_zero():
    rows = pairs()
    for row in rows:
        row["manual"]["seconds"].update(explain=1e308, approve=5e-324)
        row["team"]["seconds"].update(explain=1e308, approve=0)
    assert evaluate(rows) == dict(verdict="inconclusive", stopped=False, reasons=["range"])
