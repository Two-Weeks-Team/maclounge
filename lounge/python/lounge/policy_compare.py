"""T08: the R06-R08 meetings before and after the improvement of plan 7, side by side, with the evidence each verdict
cites and the flow, skill and preference versions behind it. Replay only: the verdicts come from the recorded model
calls, so a case the recording does not hold is marked not run, never filled in.

Also kept with the table: a rejection changes nothing, a preview that drops a promise is never applied, and the same
change is asked once."""

import json
from pathlib import Path

from cottage.core import Core

from . import skills
from .graph.improve import improve
from .runner import handle, seed
from .scenes import FIXTURE, SCENES, rejected_three

CASES = ("internal", "internal_customer", "unclear", "customer")


def ledger(path, backend, profile=None):
    path.mkdir(parents=True)
    if profile:
        (path / "AGENTS.md").write_text(profile)
    c = Core(path / "lounge.db", backend)
    seed(c)
    return c


def row(c, event):
    """One meeting under the active flow: what was decided, drafted and asked, citing which evidence, under which
    versions. A meeting the recording does not hold is not run."""
    try:
        t = c.trace(handle(c, event, "replay")["id"])
    except ValueError as error:
        if "cassette miss" not in str(error):
            raise
        return dict(status="미실시", why="재생 기록에 없는 사례")
    graph = c.active_graph("meeting")
    used = sorted(
        {
            n["params"]["skill"]
            for n in graph["spec"]["nodes"]
            if n["params"].get("skill")
        }
    )
    ready = skills.status(c)["ready"]
    return dict(
        status="실행",
        flow_version=graph["version"],
        skills={n: ready.get(n, {}).get("version") for n in used},
        decisions=[v["decision"] for v in t["verdicts"]],
        drafts=[d["type"] for d in t["drafts"]],
        asks_to=[r["args"].get("to") for r in t["approval_requests"]],
        evidence=sorted({e for v in t["verdicts"] for e in v["evidence_ids"]}),
    )


def compare(folder, backend="rust"):
    folder = Path(folder)
    out = dict(spec="lounge.policy_compare/v1", backend=backend, mode="replay", rows=[])
    # Before: the flow as installed. R06's preference is a profile, not a flow change: it is a column of its own.
    before = ledger(folder / "before", backend)
    prefer = ledger(folder / "prefer", backend, FIXTURE["prefer"])
    after = ledger(folder / "after", backend)
    rejected_three(after)
    # Meetings that hold a customer promise, in the window the preview replays: without them a preview that loses no
    # promise proves nothing.
    for name in ("internal_customer", "unclear"):
        handle(after, SCENES[name], "replay")
    proposal = improve(after)
    out["proposal"] = dict(
        title=proposal["title"],
        commitments_kept=len(proposal["simulation"]["commitments_kept"]),
        commitments_lost=len(proposal["simulation"]["commitments_lost"]),
        changed=len(proposal["simulation"]["changed"]),
        window_days=proposal["simulation"]["window_days"],
    )
    after.decide_proposal(proposal["id"], "approve")
    approved = after.active_graph("meeting")
    # The after column: the same meetings, on a fresh ledger running the approved flow, so each is decided once and
    # only by the new version.
    fresh = ledger(folder / "after-fresh", backend)
    fresh.put_graph_version(
        "meeting", approved["spec"], 1, "user", None, "approved flow"
    )
    for name in CASES:
        out["rows"].append(
            dict(
                case=name,
                before=row(before, SCENES[name]),
                preference=row(prefer, SCENES[name]),
                after=row(fresh, SCENES[name]),
            )
        )
    # A restore saves the first version's flow again as a new version: the verdicts are the first version's.
    after.rollback("meeting", 1)
    out["restored"] = row(after, SCENES["internal"])
    out["restored"]["same_flow_as"] = 1
    # Checks kept next to the table.
    declined = ledger(folder / "declined", backend)
    rejected_three(declined)
    p = improve(declined)
    declined.decide_proposal(p["id"], "reject", reason="그대로 두세요")
    out["checks"] = dict(
        rejection_changes_nothing=declined.active_graph("meeting")["version"] == 1,
        asked_once=improve(declined) is None,
        restore_gives_the_original=out["restored"].get("drafts")
        == out["rows"][0]["before"].get("drafts")
        and out["restored"].get("asks_to") == out["rows"][0]["before"].get("asks_to"),
        # Not empty: the preview held meetings with a promise, and kept every one.
        promise_kept=out["proposal"]["commitments_kept"] > 0
        and out["proposal"]["commitments_lost"] == 0,
        after_is_the_approved_flow=all(
            r["after"].get("flow_version") == fresh.active_graph("meeting")["version"]
            for r in out["rows"]
            if r["after"]["status"] == "실행"
        ),
    )
    out["approved_version"] = approved["version"]
    return out


def main(argv=None):
    import sys
    import tempfile

    args = argv or sys.argv[1:]
    with tempfile.TemporaryDirectory() as folder:
        result = compare(folder, args[1] if len(args) > 1 else "rust")
    Path(args[0]).write_text(json.dumps(result, ensure_ascii=False, indent=1))
    print(
        json.dumps(
            dict(proposal=result["proposal"], checks=result["checks"]),
            ensure_ascii=False,
        )
    )


if __name__ == "__main__":
    main()
