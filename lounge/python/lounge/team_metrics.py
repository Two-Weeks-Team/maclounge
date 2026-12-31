"""Whether team work helps on repeated tasks (ML06.3): ten crossed pairs, one verdict.

Each pair runs the same task once by hand and once with the team, on the same model and device, half of them with the
team first. Intervention is what a person spends explaining, approving, recovering and redoing; waiting is kept apart
and never counted. Pass needs all three at once: the team's median intervention at least 20% below the manual one,
no fewer verified completions and no higher total cost. Missing cost, evidence or time parts, fewer than ten pairs, an
uncrossed order or mixed conditions leave it inconclusive. One false completion or work outside the scope stops the
comparison: fail, stopped. This measures these pairs only; comparing role value across three conditions is separate.
"""

import math
from fractions import Fraction
from statistics import median

PAIRS = 10
PARTS = ("explain", "approve", "recover", "rework")
ARMS = ("manual", "team")


def whole(v):
    return isinstance(v, int) and not isinstance(v, bool) and v >= 0


def number(v):
    """A finite count of seconds or cost: infinity and NaN are not measurements."""
    if type(v) not in (int, float) or v < 0:
        return False
    try:
        return math.isfinite(v)
    except OverflowError:
        return False


def display(value):
    """Reject overflow and nonzero measurements that would be reported as zero."""
    result = float(value)
    if not math.isfinite(result) or (result == 0 and value != 0):
        raise OverflowError
    return result


def text(v):
    """A non-blank string: an absent, empty or whitespace-only id, model or device is missing."""
    return isinstance(v, str) and v.strip() != ""


def cited(v):
    """A list of evidence with at least one item, every one of them a non-blank string."""
    return isinstance(v, list) and bool(v) and all(text(e) for e in v)


def arm_of(r, k):
    """One arm of a pair as a dict; anything else counts as an arm with nothing measured."""
    return r.get(k) if isinstance(r.get(k), dict) else {}


def intervention(a):
    """Seconds a person spent on one arm, waiting excluded, or None when a part is missing."""
    s = a.get("seconds")
    if (
        not isinstance(s, dict)
        or set(s) != set(PARTS)
        or not all(number(s[k]) for k in PARTS)
    ):
        return None
    # Compare the decimal measurements, not their binary floating-point expansions.
    return sum(Fraction(str(s[k])) for k in PARTS)


def evaluate(pairs):
    """pass, fail or inconclusive, with every reason found and the measured medians."""
    rows = pairs if isinstance(pairs, list) else []
    rows = [r if isinstance(r, dict) else {} for r in rows]
    arms = [(r, arm_of(r, k)) for r in rows for k in ARMS]
    stop = []
    counted = [
        (a["claimed"], a["completed"])
        for _, a in arms
        if whole(a.get("claimed")) and whole(a.get("completed"))
    ]
    if any(claimed > completed for claimed, completed in counted):
        stop.append("false_completion")
    if any(a.get("out_of_scope", 0) != 0 for _, a in arms):
        stop.append("out_of_scope")
    if stop:
        return dict(verdict="fail", stopped=True, reasons=stop)

    reasons = []
    if (
        len(rows) < PAIRS
        or not all(text(r.get("id")) for r in rows)
        or len({r.get("id") for r in rows}) != len(rows)
    ):
        reasons.append("sample")
    if (
        not all(text(r.get("model")) and text(r.get("device")) for r in rows)
        or len({(r.get("model"), r.get("device")) for r in rows}) != 1
    ):
        reasons.append("conditions")
    orders = [r.get("order") for r in rows]
    if (
        not all(isinstance(o, str) for o in orders)
        or set(orders) - {"manual_first", "team_first"}
        or orders.count("manual_first") != orders.count("team_first")
    ):
        reasons.append("order")
    if len(counted) != len(arms):
        reasons.append("completion")
    if any(not number(a.get("cost")) for _, a in arms):
        reasons.append("cost")
    if any(not cited(a.get("evidence")) for _, a in arms):
        reasons.append("evidence")
    spent = {k: [intervention(arm_of(r, k)) for r in rows] for k in ARMS}
    if any(v is None for k in ARMS for v in spent[k]) or not rows:
        reasons.append("time_parts")
    if reasons:
        return dict(verdict="inconclusive", stopped=False, reasons=reasons)

    manual, team = median(spent["manual"]), median(spent["team"])
    if manual == 0:
        return dict(verdict="inconclusive", stopped=False, reasons=["denominator"])
    reduction = 1 - team / manual
    total = {k: sum(r[k]["completed"] for r in rows) for k in ARMS}
    cost = {k: sum(Fraction(str(r[k]["cost"])) for r in rows) for k in ARMS}
    if reduction < Fraction(1, 5):
        reasons.append("time")
    if total["team"] < total["manual"]:
        reasons.append("quality")
    if cost["team"] > cost["manual"]:
        reasons.append("cost")
    try:
        manual, team = display(manual), display(team)
        reduction = display(reduction)
        cost = {k: display(v) for k, v in cost.items()}
    except OverflowError:
        return dict(verdict="inconclusive", stopped=False, reasons=["range"])
    return dict(
        verdict="fail" if reasons else "pass",
        stopped=False,
        reasons=reasons,
        reduction=reduction,
        manual_median=manual,
        team_median=team,
        completed=total,
        cost=cost,
        pairs=len(rows),
    )
