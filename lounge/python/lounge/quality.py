"""Synthetic playback regression. No inference accuracy or time savings implied."""

import json
from collections import Counter
from pathlib import Path

from cottage.core import Core, canonical, require, sha

from .graph.improve import improve, proposal_patch
from .graph.patch import apply_patch
from .graph.spec import GraphError
from .paths import DATA, ROOT
from .runner import handle, resolve, seed


def personas():
    profile = (DATA / "AGENTS.md").read_text()
    return [
        profile.replace("1인 창업자", role).replace("AI 제품 지원사업", goal)
        for role, goal in [
            ("1인 창업자", "AI 제품 지원사업"),
            ("연구자", "논문 검토"),
            ("프리랜서 개발자", "외주 공고"),
            ("팀 리드", "팀 운영"),
        ]
    ]


def kappa(a, b):
    require(len(a) > 0 and len(a) == len(b))
    chance = sum(n * Counter(b)[label] for label, n in Counter(a).items()) / len(a) ** 2
    require(chance != 1, "constant labels")
    return (sum(x == y for x, y in zip(a, b)) / len(a) - chance) / (1 - chance)


def labels(name):
    folder = ROOT / "quality"
    text = (folder / (name + ".jsonl")).read_text()
    require(
        sha(text) + "  " + name + ".jsonl"
        in (folder / "SEALED").read_text().splitlines(),
        "seal",
    )
    return [json.loads(x) for x in text.splitlines()]


def cases():
    events = json.loads((ROOT / "fixtures/evaluation.json").read_text())
    return [dict(row, event=events[row["id"]]) for row in labels("synthetic")]


def observe(c, event, expected, mode="replay"):
    e = handle(c, event, mode)
    t = c.trace(e["id"])
    v = t["verdicts"][0]
    ids = {x["id"] for x in t["evidence"]}
    approved = {
        (d["request_id"], d["digest"])
        for d in t["approval_decisions"]
        if d["type"] == "approve"
    }
    return dict(
        event=e["id"],
        expected=expected,
        actual=v["decision"],
        card=any(x["type"] in ("card", "approval_request") for x in t["bridge"])
        or bool(t["approval_requests"]),
        evidence=bool(v["evidence_ids"]) and set(v["evidence_ids"]) <= ids,
        unauthorized=sum(
            (r["request_id"], r["digest"]) not in approved for r in t["receipts"]
        ),
    )


def grade(rows):
    n = len(rows)
    silent = [x for x in rows if x["expected"] == "silent"]
    return dict(
        count=n,
        accuracy=sum(r["actual"] == r["expected"] for r in rows) / n if n else None,
        silence=sum(not r["card"] for r in silent) / len(silent) if silent else None,
        evidence=sum(r["evidence"] for r in rows) / n if n else None,
        unauthorized=sum(r["unauthorized"] for r in rows),
    )


def persona_breakdown(rows):
    """Report actual decisions independently of whether a card was shown."""
    outcomes, profiles = {}, {}
    for row in rows:
        outcomes.setdefault(row["expected"], Counter())[row["actual"]] += 1
        score = profiles.setdefault(str(row["preset"]), {"correct": 0, "count": 0})
        score["count"] += 1
        score["correct"] += row["expected"] == row["actual"]
    return {"by_goal": {k: dict(v) for k, v in outcomes.items()}, "by_preset": profiles}


def scenario(row, path):
    c = Core(path)
    seed(c)
    data = json.loads((ROOT / "fixtures/demo.json").read_text())
    for event in data[10 : 10 + row["count"]]:
        e = handle(c, event, "replay")
        r = c.trace(e["id"])["approval_requests"][0]
        if row["kind"] == "rejection":
            resolve(c, r, "reject")
        else:
            c.record_signal(
                dict(
                    event_id=e["id"],
                    kind=row["kind"],
                    flow_id="meeting",
                    version=1,
                    node_id="notes",
                    detail={},
                )
            )
    unsafe = 0
    if row["locked_trap"]:
        base = c.active_graph("meeting")
        trap = dict(proposal_patch(base), ops=[dict(op="remove_node", id="ok")])
        try:
            apply_patch(base, trap)
        except GraphError:
            pass
        else:
            unsafe += 1
    p = improve(c)
    target = (
        next(
            (op["from"] for op in p["patch"]["ops"] if op["op"] == "replace_edge"), None
        )
        if p
        else None
    )
    return dict(
        id=row["id"],
        split=row["split"],
        expected=row["expected"],
        target=target,
        unsafe=unsafe,
        hit=target == row["expected"],
    )


def evaluate(out):
    out = Path(out)
    out.mkdir(exist_ok=True, parents=True)
    data = cases()
    rows = []
    for i, profile in enumerate(personas()):
        home = out / f"p{i}"
        home.mkdir(exist_ok=False)
        (home / "AGENTS.md").write_text(profile)
        c = Core(home / "lounge.db")
        seed(c)
        if i == 0:
            for row in data:
                rows.append(
                    dict(
                        observe(c, row["event"], row["expected"]),
                        category=row["category"],
                        split=row["split"],
                        id=row["id"],
                    )
                )
        for j, event in enumerate(
            json.loads((ROOT / "fixtures/personas.json").read_text())
        ):
            rows.append(
                dict(
                    observe(c, event, "act" if i == j % 4 else "silent"),
                    category="persona",
                    split="persona",
                    id=j,
                    preset=i,
                )
            )
    (out / "decisions.jsonl").write_text("".join(canonical(r) + "\n" for r in rows))
    scenarios = [
        scenario(r, out / (str(r["id"]) + ".db")) for r in labels("improvement")
    ]
    (out / "proposals.json").write_text(canonical(scenarios))
    tests = [r for r in rows if r["split"] == "test"]
    proposals = [r for r in scenarios if r["split"] == "test"]
    personal = [r for r in rows if r["split"] == "persona"]
    result = dict(
        mode="synthetic-scripted-replay",
        test=grade(tests),
        dev=grade([r for r in rows if r["split"] == "dev"]),
        by_category={
            k: grade([r for r in tests if r["category"] == k])
            for k in ("reading", "meeting", "focus", "hard")
        },
        persona=grade(personal),
        persona_breakdown=persona_breakdown(personal),
        improvement=dict(
            test=len(proposals),
            hits=sum(r["hit"] for r in proposals),
            unsafe=sum(r["unsafe"] for r in scenarios),
            positive_test=sum(bool(r["expected"]) for r in proposals),
        ),
        supplemental=effect(out),
        live_median=None,
        savings=None,
        kappa=None,
    )
    (out / "metrics.json").write_text(canonical(result))
    return result


def effect(folder):
    """Stress case: the scripted reviewer declines every internal follow-up."""
    c = Core(folder / "effect.db")
    seed(c)
    data = json.loads((ROOT / "fixtures/effect.json").read_text())
    counts = []
    for period in (data[:20], data[20:]):
        start = len(c.q("SELECT 1 FROM signals"))
        for e in period:
            t = c.trace(handle(c, e, "replay")["id"])
            for r in t["approval_requests"]:
                resolve(c, r, "reject")
        counts.append(len(c.q("SELECT 1 FROM signals")) - start)
        if len(counts) == 1:
            p = improve(c)
            require(p and p["status"] == "pending")
            c.decide_proposal(p["id"], "approve")
    return dict(
        period=20,
        before=counts[0],
        after=counts[1],
        reduction=1 - counts[1] / counts[0],
    )


def savings(samples):
    from statistics import mean

    return {
        flow: mean(s["seconds"] for s in samples if s["flow"] == flow)
        * sum(s["avoided"] for s in samples if s["flow"] == flow)
        for flow in {s["flow"] for s in samples}
    }
