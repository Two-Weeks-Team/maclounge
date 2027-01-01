import re
import time
from typing import Annotated

from cottage.core import canonical, clean, require, stamp
from cottage.persistence import CottageCheckpointSaver, CottageStore
from langgraph.errors import GraphBubbleUp, GraphInterrupt, GraphRecursionError
from langgraph.graph import END, StateGraph
from langgraph.types import interrupt

from lounge import trajectory
from lounge.agent import build_agent
from lounge.replay import MissingRecording

from .nodes import local_step
from .spec import expr, routes, validate


def evidence_label(c, a):
    """What the user sees for a cited line: where and when it was written and how it begins, so two lines of the same
    mail or two mails are told apart. The source reference alone (mail#0-27) is the same for both."""
    from lounge import retrieval

    item = retrieval.copied(c, a["id"]) or {}
    where = (item.get("source") or a["source_ref"]).split("#")[0]
    when = str(item.get("at") or "")[:10]
    text = " ".join(str(a.get("excerpt") or "").split())
    head = text[:24] + ("…" if len(text) > 24 else "")
    return " · ".join(x for x in (where, when, head) if x)


def close_calls(c, eid, run, node):
    """Calls a stopped run asked for and never got answered are recorded as cancelled, so its record is whole."""
    steps = [x for x in c.trace(eid)["tools"] if x.get("run_id") == run]
    answered = {x.get("tool_call_id") for x in steps if x.get("phase") == "return"}
    for x in steps:
        if x.get("phase") == "call" and x.get("tool_call_id") not in answered:
            trajectory.answer(
                c,
                eid,
                run,
                node,
                x["tool_call_id"],
                x["name"],
                "cancelled",
                "The run stopped without a reply.",
            )


CUSTOMER = re.compile(r"고객|거래처|클라이언트|customer|client", re.I)
DELIVER = re.compile(r"전달|보내|송부|공유|제출|드리|deliver|send|share", re.I)


def commitment(payload):
    """'customer' for an explicit promise to a customer, 'unclear' when one is only mentioned."""
    text = " ".join(v for v in payload.values() if isinstance(v, str))
    if not CUSTOMER.search(text):
        return ""
    return "customer" if DELIVER.search(text) else "unclear"


def environment(e):
    return {**e["payload"], "commitment": commitment(e["payload"]), "event": e}


def flows_for(c, e):
    for flow, version in e["graph_versions"].items():
        trigger = c.graph_version(flow, version)["spec"]["trigger"]
        if e["kind"] in trigger["event_kinds"] and expr(
            trigger.get("filter", "True"), environment(e)
        ):
            yield flow


def card(c, s):
    from .. import notify_policy

    v = s["verdict"]
    e = s["event"]
    t = c.trace(e["id"])
    frames = [
        (
            "card",
            dict(
                verdict_id=v["id"],
                decision=v["decision"],
                title=e["subject"],
                one_line=v["rationale"],
                question=v.get("question"),
                evidence=[
                    dict(label=evidence_label(c, a), url=e.get("url"))
                    for a in t["evidence"]
                    if a["id"] in v["evidence_ids"]
                ],
                drafts=[d["path"] for d in t["drafts"] if d["verdict_id"] == v["id"]],
                urgent=bool(e.get("urgent")),
            ),
        ),
        # The cat and the card share the verdict as their key and say the same about urgency.
        (
            "cat_state",
            dict(
                state="wait" if v["decision"] == "ask" else "bring",
                verdict_id=v["id"],
                urgent=bool(e.get("urgent")),
            ),
        ),
    ]
    # The owner's notification rule decides when the card reaches the Mac and the phone; without one it goes now.
    return notify_policy.deliver(c, e, v, frames)


def step(c, n, s, mode, config):
    e = s["event"]
    eid = e["id"]
    ty = n["type"]
    p = n["params"]
    if ty == "agent":
        if mode == "live" and e["payload"].get("focused") and not e.get("urgent"):
            ev = c.add_evidence(
                dict(
                    event_id=eid,
                    source_ref="activity",
                    excerpt="Editor focus for at least 25 minutes",
                )
            )
            trajectory.local(
                c,
                eid,
                s["run_id"],
                n["id"],
                "read_mac_activity",
                {},
                dict(evidence_id=ev["id"]),
            )
            v = c.record_verdict(
                dict(
                    event_id=eid,
                    evidence_ids=[ev["id"]],
                    decision="hold",
                    reason_code="focus",
                    rationale="This item arrived during focus time.",
                    recheck_at=stamp(hours=1),
                    run_id=s["run_id"],
                    flow_id=s["flow"],
                    version=s["version"],
                    node_id=n["id"],
                )
            )
            c.enqueue_bridge("cat_state", dict(state="sleep"), eid)
            return dict(s, decision="hold", verdict=v, stop=True)
        route = None
        if mode == "live":
            from .. import model_route

            route = model_route.choose(c, e)
            ev = c.add_evidence(
                dict(event_id=eid, source_ref="model_route", excerpt=canonical(route))
            )
            trajectory.local(
                c,
                eid,
                s["run_id"],
                n["id"],
                "choose_route",
                {},
                dict(evidence_id=ev["id"]),
            )
            if route["hold"]:
                # Nothing is called: the reason and what the person can do instead are the verdict.
                v = c.record_verdict(
                    dict(
                        event_id=eid,
                        evidence_ids=[ev["id"]],
                        decision="hold",
                        reason_code="model_route",
                        rationale=route["manual"],
                        recheck_at=stamp(hours=1),
                        run_id=s["run_id"],
                        flow_id=s["flow"],
                        version=s["version"],
                        node_id=n["id"],
                    )
                )
                c.enqueue_bridge("cat_state", dict(state="sleep"), eid)
                return dict(s, decision="hold", verdict=v, stop=True)
            p = dict(p, model=route["model"], route=route)
        try:
            agent = build_agent(c, s, dict(p, node_id=n["id"]), mode)
        except MissingRecording:
            # A paired Mac can report real pressure during offline QA. Preserve the
            # observation without sending data to a model or inventing a diagnosis.
            if (mode, e["source"], e["kind"]) != (
                "replay",
                "mac_storage",
                "storage_pressure",
            ):
                raise
            observation = e["payload"].get("read_disk_pressure") or e["subject"]
            ev = c.add_evidence(
                dict(event_id=eid, source_ref="read_disk_pressure", excerpt=observation)
            )
            v = c.record_verdict(
                dict(
                    event_id=eid,
                    decision="hold",
                    reason_code="info_missing",
                    recheck_at=stamp(hours=1),
                    rationale="This alert has no recorded investigation. Analysis is on hold.",
                    evidence_ids=[ev["id"]],
                    run_id=s["run_id"],
                    flow_id=s["flow"],
                    version=s["version"],
                    node_id=n["id"],
                    mode=mode,
                )
            )
            c.enqueue_bridge("cat_state", dict(state="sleep"), eid)
            return dict(s, decision="hold", verdict=v, stop=True)
        try:
            agent.invoke(
                {
                    "messages": [
                        (
                            "user",
                            canonical(
                                clean(dict(kind=e["kind"], subject=e["subject"]))
                            ),
                        )
                    ]
                },
                config,
            )
        except GraphBubbleUp:
            raise
        except GraphRecursionError:
            # Steps ran out before a verdict: the run is held like one that ended without one, and the calls it
            # left open are closed in its record.
            close_calls(c, eid, s["run_id"], n["id"])
            agent.close_run()
        except Exception as exc:
            close_calls(c, eid, s["run_id"], n["id"])
            # Whatever stopped the run, an act with nothing prepared behind it does not stay act.
            agent.close_run()
            # A source that could not be read already holds this run; the model stopping after that changes nothing.
            # A model that stopped answering holds it too, to look again.
            if not isinstance(exc, RuntimeError) and not any(
                x["run_id"] == s["run_id"] and x["reason_code"] == "source_unavailable"
                for x in c.trace(eid)["verdicts"]
            ):
                raise
        trace = c.trace(eid)
        v = next(x for x in trace["verdicts"] if x["run_id"] == s["run_id"])
        s = dict(s, verdict=v, decision=v["decision"])
        if v["decision"] == "ask":
            card(c, s)
        if v["decision"] in ("silent", "hold"):
            c.enqueue_bridge("cat_state", dict(state="sleep"), eid)
        if v["decision"] != "act":
            s["stop"] = True
    elif ty == "approval":
        requests = [
            r
            for r in c.trace(eid)["approval_requests"]
            if r["verdict_id"] == s["verdict"]["id"] and r["tool"] in p["actions"]
        ]
        if requests:
            d = c.wait_decision(requests[-1]["id"])
            require(d and d["type"] in p["allowed_decisions"])
            # Which proposal was decided: a flow that may propose several actions routes to the one approved.
            s = dict(
                s,
                approval=d,
                approved_tool=requests[-1]["tool"],
                decision=d["type"],
                stop=d["type"] != "approve",
            )
    elif ty == "action":
        if d := s.get("approval"):
            require(
                d["type"] == "approve"
                and c.get("approval_requests", d["request_id"])["tool"] == p["tool"]
            )
            require(c.q("SELECT 1 FROM receipts WHERE request_id=?", d["request_id"]))
    elif ty == "storage":
        from ..storage_actions import propose

        return propose(c, n, s, mode)
    elif ty == "card":
        card(c, s)
    elif ty in ("filter", "attention", "dedupe", "read", "draft"):
        return local_step(c, n, s)
    elif ty == "wait":
        interrupt(dict(wait=p))
    return s


def compile(spec, c, mode):
    validate(spec)
    g = StateGraph(Annotated[dict, lambda previous, current: current])

    def wrap(n):
        def execute(s, config):
            # A delayed legacy save could include the last interrupt in the
            # root. Keep it out of steps and route expressions on resume,
            # leaving the stored checkpoint and pending writes intact.
            if "__interrupt__" in s:
                s = s.copy()
                del s["__interrupt__"]
            rec = dict(
                event_id=s["event"]["id"],
                run_id=s["run_id"],
                flow_id=s["flow"],
                version=s["version"],
                node_id=n["id"],
                entered_at=stamp(),
            )
            c.enqueue_bridge("node_run", dict(rec, phase="enter"), rec["event_id"])
            start = time.monotonic()
            outcome = "error"
            try:
                answer = step(c, n, s, mode, config)
                outcome = "ok"
                return answer
            except GraphInterrupt:
                outcome = "interrupted"
                raise
            finally:
                c.record_node_run(
                    dict(
                        rec,
                        outcome=outcome,
                        left_at=stamp(),
                        ms=int((time.monotonic() - start) * 1000),
                    )
                )

        return execute

    def choose(edges):
        def route(s):
            if not s.get("stop"):
                for cond, dest in edges:
                    if cond is None or expr(cond, {**environment(s["event"]), **s}):
                        return dest
            return END

        return route

    for n in spec["nodes"]:
        g.add_node(n["id"], wrap(n))
        if n["type"] in ("trigger", "rhythm"):
            g.set_entry_point(n["id"])
    for n in spec["nodes"]:
        edges = routes(spec, n)
        if not edges:
            g.add_edge(n["id"], END)
        elif (
            len(edges) == 1
            and edges[0][0] is None
            and n["type"]
            not in ("agent", "approval", "attention", "filter", "dedupe", "storage")
        ):
            g.add_edge(n["id"], edges[0][1])
        else:
            g.add_conditional_edges(
                n["id"], choose(edges), list(dict.fromkeys(t for _, t in edges)) + [END]
            )
    return g.compile(checkpointer=CottageCheckpointSaver(c), store=CottageStore(c))


def compiled(c, flow, version, mode):
    key = (flow, version, mode)
    if not hasattr(c, "graphs"):
        c.graphs = {}
    if key not in c.graphs:
        c.graphs[key] = compile(c.graph_version(flow, version)["spec"], c, mode)
    return c.graphs[key]
