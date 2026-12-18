"""An isolated dry run never resumes approvals or calls an executor."""

import tempfile
from pathlib import Path

from cottage.core import Core, stamp, uid
from deepagents import FilesystemPermission, create_deep_agent

from lounge import sandbox
from lounge.replay import ReplayChatModel
from lounge.telemetry import untraced
from lounge.runner import handle

from .compile import commitment
from .patch import apply_patch


def proposal_patch(base):
    def add(id, ty, params, x, y):
        return dict(op="add_node", node=dict(id=id, type=ty, params=params, pos=[x, y]))

    return dict(
        spec="lounge.graph.patch/v1",
        flow_id=base["flow_id"],
        base_version=base["version"],
        base_hash=base["spec_hash"],
        ops=[
            add(
                "small",
                "branch",
                dict(
                    cases=[
                        {
                            # A promise to a customer keeps the follow-up, even in a small internal meeting.
                            "if": "internal_attendees <= 2 and external_attendees == 0 and commitment == ''",
                            "to": "memo",
                        },
                        {"else": "notes"},
                    ]
                ),
                260,
                155,
            ),
            add("memo", "draft", dict(template="meeting_note"), 470, 300),
            add("note_only", "card", dict(template="meeting_note"), 680, 300),
            dict(op="add_edge", **{"from": "memo", "to": "note_only"}),
            dict(
                op="replace_edge", **{"from": "when", "to": "notes", "new_to": "small"}
            ),
        ],
    )


def replay(spec, event):
    with tempfile.TemporaryDirectory() as tmp:
        c = Core(Path(tmp) / "db", "ref")
        c.put_graph_version(spec["id"], spec)
        e = handle(c, event, "replay")
        trace = c.trace(e["id"])
        return dict(
            trace_id=e["id"],
            verdict=next(iter(trace["verdicts"]), None),
            output=next((x["type"] for x in trace["drafts"]), "none"),
            nodes=[x["node_id"] for x in trace["node_runs"]],
        )


def dev_scores(before, after):
    # Replay only the affected flow. Holdout cases never influence proposals.
    from lounge.quality import cases

    rows = [
        row
        for row in cases()
        if row["split"] == "dev"
        and row["event"]["kind"] in before["trigger"]["event_kinds"]
    ]

    def score(spec):
        hits = 0
        for row in rows:
            verdict = replay(spec, row["event"])["verdict"]
            if verdict and verdict["decision"] == row["expected"]:
                hits += 1
        return hits / len(rows)

    return len(rows), score(before), score(after)


def simulate(c, base, patch, signals):
    after = apply_patch(base, patch)
    events = c.data(
        "SELECT data FROM events WHERE json_extract(data,'$.ts')>=? ORDER BY rowid",
        stamp(days=-14),
    )
    kinds = base["spec"]["trigger"]["event_kinds"]
    # Replaying past events under both flows runs in an isolated job: it cannot reach the ledger, the network or
    # the user's files. Without isolation the preview is not made, and so nothing is proposed.
    preview = sandbox.run(
        "policy_preview",
        dict(
            base=base["spec"],
            after=after,
            events=[e for e in events if e["kind"] in kinds],
        ),
    )
    rows = preview["rows"]
    changed = [r for r in rows if r["before"] != r["after"]]
    promised = {e["id"] for e in events if commitment(e["payload"])}
    small = {
        e["id"]
        for e in events
        if e["payload"].get("internal_attendees", 99) <= 2
        and e["payload"].get("external_attendees") == 0
    }
    reduced = {
        r["event_id"]
        for r in changed
        if r["before"] == "email" and r["after"] == "note"
    }
    count, old_score, new_score = preview["dev"]
    return dict(
        window_days=14,
        events=len(rows),
        drafts=sum(r["before"] == "email" for r in rows),
        changed=changed,
        metrics_before=dict(rejection=len(signals)),
        metrics_after=dict(
            rejection=sum(x["event_id"] not in reduced for x in signals)
        ),
        # Small internal meetings the rule leaves alone because they hold a customer promise.
        commitments_kept=sorted(promised & small - {r["event_id"] for r in changed}),
        commitments_lost=sorted(promised & {r["event_id"] for r in changed}),
        quality_dev_count=count,
        quality_dev_before=old_score,
        quality_dev_after=new_score,
    )


def candidates(c, base):
    out = {}
    for s in c.signals_since(stamp(days=-7)):
        if (
            s.get("flow_id") != base["flow_id"]
            or s.get("version") != base["version"]
            or s["kind"] != "rejection"
            or s.get("detail", {}).get("tool") != "send_email"
        ):
            continue
        e = c.get("events", s["event_id"])
        p = e["payload"]
        if (
            e["kind"] == "calendar.ended"
            and p.get("internal_attendees", 99) <= 2
            and p.get("external_attendees") == 0
        ):
            out[e["id"]] = s
    return list(out.values())


@untraced
def improve(c, flow="meeting", *, defer=False):
    base = c.active_graph(flow)
    if flow != "meeting" or any(n["id"] == "small" for n in base["spec"]["nodes"]):
        return
    signals = candidates(c, base)
    if len(signals) < 3 or any(x["flow_id"] == flow for x in c.pending_proposals()):
        return
    if sandbox.backend() is None:
        # The preview needs an isolated job. The proposal waits for a host that can run one.
        return
    patch = proposal_patch(base)
    if c.rejected_recently(flow, patch):
        # The same change was rejected: the same question is not asked again.
        return
    audit = []
    result = {}

    def read_signals():
        """Count recent same-cause rejections."""
        audit.append("read_signals")
        return len(signals)

    def read_graph():
        """Read active topology."""
        audit.append("read_graph")
        return [n["id"] for n in base["spec"]["nodes"]]

    def read_node_runs():
        """Read recent node heat."""
        audit.append("read_node_runs")
        return c.node_heat(flow, base["version"], stamp(days=-7))

    def preview():
        """Replay a branch that converts small internal follow-ups to notes."""
        audit.append("simulate")
        result["simulation"] = simulate(c, base, patch, signals)
        return result["simulation"]["metrics_after"]

    def submit_proposal():
        """Save only the simulated proposal, never activate it."""
        sim = result["simulation"]
        audit.append("submit_proposal")
        evidence = [
            id
            for s in signals
            for (id,) in c.q("SELECT id FROM evidence WHERE event=?", s["event_id"])
        ]
        result["item"] = c.create_proposal(
            dict(
                flow_id=flow,
                title="Save notes only for internal meetings of up to two people?",
                rationale=f"You declined {len(signals)} follow-up emails. Over the past two weeks, {len(sim['changed'])} of {sim['drafts']} drafts would have become notes. "
                f"Meetings with customer commitments kept: {len(sim['commitments_kept'])}. Commitments lost: {len(sim['commitments_lost'])}.",
                signal_ids=[s["id"] for s in signals],
                evidence_ids=evidence,
                patch=patch,
                simulation=sim,
                tools=audit,
                run_id=uid(),
            ),
            defer=defer,
        )
        return result["item"]["id"]

    tools = [read_signals, read_graph, read_node_runs, preview, submit_proposal]
    agent = create_deep_agent(
        model=ReplayChatModel(calls=[[f.__name__, {}] for f in tools]),
        tools=tools,
        permissions=[
            FilesystemPermission(operations=["write"], paths=["/**"], mode="deny")
        ],
        system_prompt="반복된 거절을 줄이는 안전한 제안만 시뮬레이션 후 저장한다. 변경을 직접 적용하지 않는다.",
        name="lounge-improve",
    )
    agent.invoke({"messages": [("user", base["spec_hash"])]})
    return result.get("item")
