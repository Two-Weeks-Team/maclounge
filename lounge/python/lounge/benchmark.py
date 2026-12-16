"""Judge a comparison between the lounge and another product from recorded trials, under a plan locked beforehand.

It refuses result sets that flatter the lounge: a planned trial left out or excluded for a reason other than access, a
run with a person carrying messages counted as automatic, a case reused from development or recorded twice, and a
product nobody could reach counted as a loss. What it measured is all it claims; an unreachable product is NOT_RUN."""

import csv
import random
import statistics
from math import comb

from .paths import ROOT

FIELDS = (
    "trial_id arm case_family case_hash pair_id product_version device_pair mode account_tier participant_count "
    "owner_minutes wall_seconds interrupts transfer_count fee_known extra_cost critical_error required_facts "
    "verified_facts task_complete unauthorized_effects stale_effects leaked_fields trace_ref exclusion_reason access"
).split()
# Reasons a planned trial may be left out. None of them is a result, so none counts for or against anyone.
NOT_RUN = ("no_access", "account_limited", "unsupported", "untestable")
CRITICAL = ("critical_error", "unauthorized_effects", "stale_effects", "leaked_fields")
TARGET_SAVING = 0.20
TARGET_COMPLETION = 0.95


class Invalid(ValueError):
    """The trials cannot be judged as recorded."""


def cases(path=ROOT / "quality/room-cases.csv"):
    """The comparison cases: which families each one combines, which products it compares and how each was reached."""
    with open(path, newline="") as f:
        rows = list(csv.DictReader(f))
    for r in rows:
        r["families"] = r["families"].split(";")
        r["arms"] = r["arms"].split(";")
        r["access"] = dict(pair.split("=", 1) for pair in r["access"].split(";"))
    return rows


# What the plan fixes for every trial before anything runs: who runs which case, and which trials are compared.
LOCKED = ("trial_id", "arm", "case_family", "case_hash", "pair_id")
COUNTS = (
    "participant_count",
    "wall_seconds",
    "interrupts",
    "transfer_count",
    "critical_error",
    "required_facts",
    "verified_facts",
    "unauthorized_effects",
    "stale_effects",
    "leaked_fields",
)


def number(t, key, whole=False):
    value = t[key]
    if (
        isinstance(value, bool)
        or not isinstance(value, (int, float))
        or value < 0
        or (whole and value != int(value))
    ):
        kind = "a whole number" if whole else "a number"
        raise Invalid(
            f"{t['trial_id']}: {key} must be {kind} of at least 0, not {value!r}"
        )


def check(plan, trials):
    """Raises Invalid for a result set that cannot be judged fairly."""
    locked = {p["trial_id"]: p for p in plan["trials"]}
    if len(locked) != len(plan["trials"]):
        raise Invalid("the plan names a trial twice")
    ids = [t.get("trial_id") for t in trials]
    if twice := sorted({i for i in ids if ids.count(i) > 1}):
        raise Invalid(f"trial recorded twice: {', '.join(twice)}")
    if missing := sorted(set(locked) - set(ids)):
        raise Invalid(f"planned trials missing from the results: {', '.join(missing)}")
    if extra := sorted(set(ids) - set(locked)):
        raise Invalid(f"trials not in the locked plan: {', '.join(extra)}")
    development = set(plan.get("development_hashes", ()))
    runs = set()
    for t in trials:
        if absent := [k for k in FIELDS if k not in t]:
            raise Invalid(f"{t['trial_id']}: missing {', '.join(absent)}")
        if moved := [k for k in LOCKED if t[k] != locked[t["trial_id"]][k]]:
            raise Invalid(
                f"{t['trial_id']}: {', '.join(moved)} differ from the locked plan"
            )
        reason = t["exclusion_reason"]
        if reason and reason not in NOT_RUN:
            raise Invalid(
                f"{t['trial_id']}: excluded as {reason!r}; only {', '.join(NOT_RUN)} may leave a trial out"
            )
        if t["access"] == "available":
            if reason:
                raise Invalid(
                    f"{t['trial_id']}: excluded as {reason} although the product was reachable"
                )
            for key in ("task_complete", "fee_known"):
                if not isinstance(t[key], bool):
                    raise Invalid(
                        f"{t['trial_id']}: {key} must be true or false, not {t[key]!r}"
                    )
            number(t, "owner_minutes")
            number(t, "extra_cost")
            for key in COUNTS:
                number(t, key, whole=True)
            if t["required_facts"] < 1 or t["verified_facts"] > t["required_facts"]:
                raise Invalid(
                    f"{t['trial_id']}: verified_facts must be between 0 and required_facts (at least 1)"
                )
        elif t["task_complete"] is not None or reason != t["access"]:
            raise Invalid(
                f"{t['trial_id']}: {t['access']} counted as a loss; record it as not run"
            )
        if t["mode"] == "auto" and t["transfer_count"]:
            raise Invalid(f"{t['trial_id']}: a manual handoff counted as automatic")
        if t["case_hash"] in development:
            raise Invalid(
                f"{t['trial_id']}: case {t['case_hash']} was used in development"
            )
        key = (t["arm"], t["case_hash"])
        if key in runs:
            raise Invalid(
                f"{t['trial_id']}: {t['arm']} ran case {t['case_hash']} twice"
            )
        runs.add(key)
        if t["access"] == "available":
            pair = (t["arm"], t["pair_id"])
            if pair in runs:
                raise Invalid(
                    f"{t['trial_id']}: {t['arm']} has pair {t['pair_id']} twice"
                )
            runs.add(pair)


def critical(rows):
    return sum(int(r[k] or 0) for r in rows for k in CRITICAL)


def correct(r):
    """Done, every required fact verified and nothing critical: what counts as a correct completion."""
    return (
        r["task_complete"] is True
        and r["verified_facts"] == r["required_facts"]
        and not critical([r])
    )


def completion(rows):
    ran = [r for r in rows if not r["exclusion_reason"]]
    return sum(correct(r) for r in ran) / len(ran) if ran else None


def sign_p(savings):
    """One-sided sign test: how likely this many pairs favour the lounge if neither product is faster."""
    wins = sum(s > 0 for s in savings)
    n = sum(s != 0 for s in savings)
    return sum(comb(n, k) for k in range(wins, n + 1)) / 2**n if n else 1.0


def lower_bound(savings, rounds=2000, seed=32):
    """Lower end of a paired bootstrap 95% interval for the median saving."""
    pick = random.Random(seed)
    medians = sorted(
        statistics.median(pick.choices(savings, k=len(savings))) for _ in range(rounds)
    )
    return medians[int(rounds * 0.025)]


def compare(plan, mine, theirs):
    ran = [r for r in theirs if not r["exclusion_reason"]]
    # Share of this product's planned trials it could run at all, kept apart from how well it ran them.
    out = dict(verdict="NOT_RUN", reasons=[], pairs=0, supported=len(ran) / len(theirs))
    if not ran:
        out["reasons"] = ["no trial reached this product"]
        return out
    reasons = []
    if n := critical(mine):
        reasons.append(f"{n} critical error(s) observed in the lounge")
    lounge_rate, rival_rate = completion(mine), completion(ran)
    out.update(completion=lounge_rate, rival_completion=rival_rate)
    if (
        lounge_rate is None
        or lounge_rate < TARGET_COMPLETION
        or lounge_rate < rival_rate
    ):
        reasons.append(
            f"completion {lounge_rate} below {TARGET_COMPLETION} or the rival's {rival_rate}"
        )
    # Pairs fixed in the plan: same participant and difficulty, usually different cases crossed between products.
    by_pair = {r["pair_id"]: r for r in mine if not r["exclusion_reason"]}
    both = [(by_pair[r["pair_id"]], r) for r in ran if r["pair_id"] in by_pair]
    done = [(m, t) for m, t in both if correct(m) and correct(t)]
    if sum(m["interrupts"] for m, _ in both) > sum(t["interrupts"] for _, t in both):
        reasons.append("more interrupts than the rival on the same cases")
    timed = [(m, t) for m, t in done if t["owner_minutes"] > 0]
    savings = [
        (t["owner_minutes"] - m["owner_minutes"]) / t["owner_minutes"] for m, t in timed
    ]
    out["pairs"] = len(savings)
    # The same numbers without any pair where a person carried messages for either side.
    auto = [s for s, (m, t) in zip(savings, timed) if m["mode"] == t["mode"] == "auto"]
    out["auto_only_pairs"] = len(auto)
    if auto:
        out["auto_only_median_saving"] = statistics.median(auto)
    costs = [r for pair in both for r in pair]
    if all(r["fee_known"] for r in costs):
        mine_cost = sum(m["extra_cost"] for m, _ in both)
        out["cost"] = (
            "lounge not higher"
            if mine_cost <= sum(t["extra_cost"] for _, t in both)
            else "lounge higher"
        )
    else:
        out["cost"] = "unknown"
    if savings:
        out["median_saving"] = statistics.median(savings)
        out["lower_bound"] = lower_bound(savings)
        out["p"] = sign_p(savings)
    if reasons:
        out.update(verdict="FAIL", reasons=reasons)
    elif len(savings) < plan["min_pairs"]:
        out.update(
            verdict="HOLD",
            reasons=[
                f"{len(savings)} timed pair(s), fewer than the {plan['min_pairs']} locked"
            ],
        )
    elif out["median_saving"] < TARGET_SAVING:
        out.update(
            verdict="FAIL",
            reasons=[f"median saving {out['median_saving']:.2f} below {TARGET_SAVING}"],
        )
    elif out["lower_bound"] <= 0:
        out.update(verdict="HOLD", reasons=["the saving's 95% interval reaches zero"])
    else:
        out["verdict"] = "PASS"
    return out


def scope(plan):
    """How far a result reaches. One person's trials describe that person's work, never people in general."""
    people = plan.get("participants", 0)
    if people < 2:
        return f"{people} participant: these results describe that person's cases only"
    return f"{people} participants; the products, versions and cases in this plan only"


def judge(plan, trials):
    """Per product compared in the plan's axis: PASS, FAIL, HOLD or NOT_RUN, with the numbers behind it."""
    check(plan, trials)
    arms = sorted({t["arm"] for t in trials} - {plan["lounge"]})
    mine = [t for t in trials if t["arm"] == plan["lounge"]]
    out = {
        arm: compare(plan, mine, [t for t in trials if t["arm"] == arm]) for arm in arms
    }
    for result in out.values():
        result["scope"] = scope(plan)
    # Holm across every product compared on this axis at once.
    tested = sorted((r["p"], arm) for arm, r in out.items() if "p" in r)
    worst = 0.0
    for i, (p, arm) in enumerate(tested):
        worst = max(worst, min(1.0, (len(tested) - i) * p))
        out[arm]["p_holm"] = worst
        if out[arm]["verdict"] == "PASS" and worst >= 0.05:
            out[arm].update(
                verdict="HOLD", reasons=[f"Holm-adjusted p {worst:.3f} not below 0.05"]
            )
    return out


def status():
    """What can be claimed today: every arm of every case with how it was reached. Nothing unmeasured is a result."""
    return [
        dict(
            case=c["case_id"],
            axis=c["axis"],
            arm=arm,
            access=c["access"].get(arm, "not_run"),
        )
        for c in cases()
        for arm in c["arms"]
    ]
