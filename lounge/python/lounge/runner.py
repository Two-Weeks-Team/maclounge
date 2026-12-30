import statistics
import json
from datetime import datetime
import re
from cottage.core import canonical

from cottage import revisions
from cottage.core import require, sha, stamp, uid
from langgraph.types import Command

from . import trajectory
from .telemetry import untraced
from .graph.compile import compiled, flows_for
from .graph.upgrade import route_approvals
from .paths import ROOT
from .sources import urgent_now


def seed(c):
    with c.tx():
        for name, hour in dict(
            morning_brief=8, nightly_improve=2, nightly_prefs=2, day_report=18
        ).items():
            c.q(
                "INSERT OR IGNORE INTO rhythms VALUES(?,?,?,?,?)",
                name,
                f"0 {hour} * * *",
                "Asia/Seoul",
                "coalesce_latest",
                stamp(),
            )
        for p in sorted((ROOT / "flows").glob("*.json")):
            spec = json.loads(p.read_text())
            history = c.list_graph_versions(p.stem)
            if not history:
                c.put_graph_version(p.stem, spec, author="seed")
            elif all(h.get("author") == "seed" for h in history) and history[-1][
                "spec_hash"
            ] != sha(canonical(spec)):
                # A default flow the user never changed follows the packaged one; its earlier versions stay in the
                # history. A flow the user edited, rolled back or took a proposal for is left as it is.
                c.put_graph_version(
                    p.stem,
                    spec,
                    parent=len(history),
                    author="seed",
                    reason="default update",
                )
            elif fixed := route_approvals(history[-1]["spec"]):
                # The user's flow, edited under an earlier release, would now stop every event: it keeps all its
                # edits and gains a separate step for each action its approval can approve.
                c.put_graph_version(
                    p.stem,
                    fixed,
                    parent=len(history),
                    author="upgrade",
                    reason="approval routes",
                )


@untraced
def drive(c, e, flow, mode, state):
    version = e["graph_versions"][flow]
    spec = c.graph_version(flow, version)["spec"]
    graph = compiled(c, flow, version, mode)
    cfg = {
        "configurable": {"thread_id": e["id"] + ":" + flow},
        "metadata": {"flow_id": flow, "graph_version": version},
        "recursion_limit": spec["policy"]["max_steps"],
    }
    # Request a channel map so LangGraph adds interrupt metadata to the
    # envelope, never to the root dict still being saved for resume.
    root = graph.output_channels
    output = graph.invoke(state, cfg, output_keys=[root])
    result = output[root]
    if "__interrupt__" in output:
        result = {**result, "__interrupt__": output["__interrupt__"]}
    if stops := result.get("__interrupt__"):
        value = stops[0].value
        if "wait" in value:
            params = value["wait"]
            until = params["until"]
            due = params.get("timeout", "24h") if until == "next" else until
            if match := re.fullmatch(r"(\d+)([smhd])", due):
                n, unit = match.groups()
                due = stamp(seconds=int(n) * dict(s=1, m=60, h=3600, d=86400)[unit])
            else:
                due = stamp(datetime.fromisoformat(due))
            c.q(
                "INSERT OR REPLACE INTO timers VALUES(?,?,?,?)",
                result["run_id"],
                e["id"],
                due,
                canonical(dict(flow=flow, mode=mode, wait=until)),
            )
            return result
        require(
            len(stops) == 1 and len(value.get("action_requests", [])) == 1,
            "unsupported interrupt",
        )
        a = value["action_requests"][0]
        args = dict(a["args"])
        ids = args.pop("evidence_ids")
        trace = c.trace(e["id"])
        v = next(v for v in trace["verdicts"] if v["run_id"] == result["run_id"])
        require(
            not any(r["verdict_id"] == v["id"] for r in trace["approval_requests"]),
            "repeat action",
        )
        try:
            asked = dict(
                tool=a["name"], args=args, evidence_ids=ids, verdict_id=v["id"]
            )
            why = unsupported(c, asked)
            if why and why not in ("arguments",):
                # The card is held by the same check an edit and the moment before an effect make, and says which
                # part the sources do not carry.
                raise ValueError(blocked_part(why))
            if not proposed_as_drafted(c, trace, v, asked):
                # A reply that is not the draft the checks passed (none written, or other words) is not asked for:
                # the verdict is held and the card says so, instead of a card that shows unchecked text.
                hold_unprepared(
                    c,
                    v,
                    "The proposed message differs from the verified draft. Preparation stopped. ",
                )
                raise ValueError("draft")
            c.request_approval(asked)
        except ValueError as exc:
            if str(exc) not in ("recipient", "date", "person", "draft"):
                raise
            # The draft stays for the user. Nothing reaches approval until the source agrees.
            if str(exc) != "draft" and not any(
                d["verdict_id"] == v["id"] for d in trace["drafts"]
            ):
                # Nothing was prepared: the verdict says so instead of an act with nothing behind it.
                hold_unprepared(
                    c,
                    v,
                    "The message contains unsupported information. Preparation stopped. ",
                )
            if str(exc) == "recipient":
                ask_recipient(c, e, v)
            else:
                c.enqueue_bridge(
                    "card",
                    dict(
                        id=v["id"],
                        verdict_id=v["id"],
                        decision="ask",
                        title=e["subject"],
                        question=BLOCKED[str(exc)],
                        reason=str(exc),
                    ),
                    e["id"],
                )
        return result
    if run_id := result.get("run_id"):
        trace = c.trace(e["id"])
        v = next((v for v in trace["verdicts"] if v["run_id"] == run_id), None)
        if (
            v
            and v["decision"] == "act"
            and len(attendees(e)) > 1
            and any(
                d["verdict_id"] == v["id"] and d.get("type") == "email"
                for d in trace["drafts"]
            )
            and not any(r["verdict_id"] == v["id"] for r in trace["approval_requests"])
        ):
            # A reply was drafted for one of several people and nothing says which: the user is asked, by name.
            ask_recipient(c, e, v)
    return result


BLOCKED = dict(
    date="The source does not support the date. Check the original.",
    person="The source does not confirm the person responsible. Check the original.",
    draft="The reply differs from the verified draft. Check the original.",
)


REFUSED_EDIT = dict(
    date="Unsupported date, amount or time. The previous action was cancelled and no new request was created.",
    person="Unverified assignee. The previous action was cancelled and no new request was created.",
    recipient="Recipient mismatch. The previous action was cancelled and no new request was created.",
)


def blocked_part(why):
    """Which part of a proposal its sources do not carry: who receives it, who is in charge, or a date, amount or
    time it states."""
    parts = {p.strip() for p in why.split(",")}
    if "recipient" in parts:
        return "recipient"
    return "person" if parts == {"person"} else "date"


def attendees(e):
    """Who a reply may go to: the event's attendees, or for a mail the address it came from."""
    payload = e.get("payload") or {}
    listed = list(payload.get("attendees") or [])
    if e.get("source") == "mail":
        listed.append(payload.get("from"))
    return list(dict.fromkeys(str(a).lower() for a in listed if a and "@" in str(a)))


def ask_recipient(c, e, v):
    """The card that asks who a drafted reply is for. It lists the event's own attendees on the user's screen; nothing
    is sent and no approval waits until one is chosen. With no attendee to choose from it says so, with no list."""
    people = attendees(e)
    card = dict(
        id=v["id"],
        verdict_id=v["id"],
        decision="ask",
        title=e["subject"],
        reason="recipient",
    )
    if len(people) > 1:
        card.update(question="Who should receive this draft?", candidates=people)
    else:
        card.update(
            question="Draft ready. Check the original to confirm the recipient."
        )
    c.enqueue_bridge("card", card, e["id"])


def chosen(c, v, to):
    """Whether the user picked this address, by its place in the event's attendee list, for this verdict's reply."""
    e = c.get("events", v["event_id"])
    people = attendees(e)
    for s in c.trace(e["id"])["signals"]:
        i = (s.get("detail") or {}).get("index")
        if (
            s["kind"] == "recipient_chosen"
            and s["ref_id"] == v["id"]
            and isinstance(i, int)
            and 0 <= i < len(people)
            and people[i] == str(to).lower()
        ):
            return True
    return False


def choose_recipient(c, verdict_id, index, device="mac"):
    """The user picked who a drafted reply goes to, from the card that asked. The pick is the attendee's place in the
    event's own list, so no address travels from a device. What is asked for approval is the written draft to that
    person, checked as any request is; it still waits for its own approval. Returns the request, or None with a card
    that says why nothing was asked."""
    v = c.get("verdicts", verdict_id)
    require(v and v["decision"] == "act", "not an act")
    e = c.get("events", v["event_id"])
    people = attendees(e)
    require(isinstance(index, int) and 0 <= index < len(people) > 1, "not a candidate")
    trace = c.trace(e["id"])
    require(revisions.current(c, e["id"]), "superseded")
    require(
        not any(r["verdict_id"] == v["id"] for r in trace["approval_requests"]),
        "already asked",
    )
    # The user already set the item aside ("이 초안은 보내지 않기"): a pick arriving after that asks for nothing.
    require(
        not any(
            s["kind"] == "correction"
            and s["ref_id"] == v["id"]
            and (s.get("detail") or {}).get("decision") in ("silent", "hold")
            for s in trace["signals"]
        ),
        "set aside",
    )
    drafts = [
        d
        for d in trace["drafts"]
        if d["verdict_id"] == v["id"] and d.get("type") == "email"
    ]
    require(drafts, "no draft")
    path = c.home / drafts[-1]["path"].lstrip("/")
    body = path.read_text() if path.is_file() else ""
    require(body and sha(body) == drafts[-1]["sha256"], "draft changed")
    with c.tx():
        c.record_signal(
            dict(
                kind="recipient_chosen",
                ref_id=v["id"],
                flow_id=v["flow_id"],
                version=v["version"],
                event_id=e["id"],
                node_id=v.get("node_id"),
                detail=dict(index=index, device=device),
            )
        )
        asked = dict(
            tool="send_email",
            args=dict(to=people[index], subject=e["subject"], body=body),
            evidence_ids=v["evidence_ids"],
            verdict_id=v["id"],
        )
        why = unsupported(c, asked)
        c.enqueue_bridge("decided", dict(id=v["id"], verdict_id=v["id"]), e["id"])
        if why:
            c.enqueue_bridge(
                "card",
                dict(
                    id=v["id"],
                    verdict_id=v["id"],
                    decision="ask",
                    title=e["subject"],
                    question=BLOCKED.get(blocked_part(why), BLOCKED["date"]),
                    reason=blocked_part(why),
                ),
                e["id"],
            )
            return None
        return c.request_approval(asked)


def estimate(c, flow, runs=20):
    """Minutes this flow took in its recent runs, the median of at least three. None without that history: the cat
    never offers on a guess."""
    totals = [
        ms
        for (ms,) in c.q(
            "SELECT sum(json_extract(data,'$.ms')) FROM node_runs WHERE json_extract(data,'$.flow_id')=?"
            " GROUP BY json_extract(data,'$.run_id') ORDER BY max(json_extract(data,'$.left_at')) DESC LIMIT ?",
            flow,
            runs,
        )
    ]
    if len(totals) < 3:
        return None
    return round(statistics.median(totals) / 60000, 1)


def process(c, e, mode):
    if revisions.courtesy(e):
        return quiet(
            c,
            e,
            mode,
            "courtesy",
            "Greeting, thanks or information only",
            "No alert for greetings or thanks.",
        )
    if not revisions.current(c, e["id"]):
        # A later revision arrived before this one ran: the old text never reaches a model, a card or an alert.
        return quiet(
            c,
            e,
            mode,
            "superseded",
            "Newer version received",
            "No alert for an outdated version.",
        )
    # Read from the text and the clock here, never from the payload: a sender cannot mark its own mail urgent.
    e["urgent"] = urgent_now(c, e)
    try:
        flows = list(flows_for(c, e))
        if not flows:
            # Nothing ran for this event: its record says so, with no calls.
            trajectory.begin(c, e, uid(), None, mode)
        for flow in flows:
            work = dict(state="work")
            if (minutes := estimate(c, flow)) is not None:
                work["estimate_minutes"] = minutes
            c.enqueue_bridge("cat_state", work, e["id"])
            run = uid()
            trajectory.begin(c, e, run, flow, mode)
            drive(
                c,
                e,
                flow,
                mode,
                dict(
                    event=e,
                    run_id=run,
                    flow=flow,
                    version=e["graph_versions"][flow],
                    mode=mode,
                ),
            )
    finally:
        settle(c, e["id"])
    c.q("UPDATE events SET processed=1 WHERE id=?", e["id"])
    return e


def quiet(c, e, mode, reason, excerpt, rationale):
    """Recorded as a run with no call, and silent: no model, no card, no alert."""
    run = uid()
    trajectory.begin(c, e, run, None, mode)
    ev = c.add_evidence(dict(event_id=e["id"], source_ref="local", excerpt=excerpt))
    c.record_verdict(
        dict(
            event_id=e["id"],
            decision="silent",
            reason_code=reason,
            rationale=rationale,
            evidence_ids=[ev["id"]],
            run_id=run,
        )
    )
    c.q("UPDATE events SET processed=1 WHERE id=?", e["id"])
    return e


def settle(c, event):
    """A task the flows left without a running action is not still working: it waits for the user when the last
    card asked something, and otherwise it is over. This covers a question card, a stopped draft, a timer and a
    failure alike, so Keep Awake never holds the Mac for a task that is not doing anything."""
    rows = c.q(
        "SELECT seq,json_extract(body_json,'$.state') FROM bridge_queue"
        " WHERE event=? AND kind='cat_state' ORDER BY seq DESC LIMIT 1",
        event,
    )
    if not rows or rows[0][1] != "work":
        return
    if c.q(
        "SELECT 1 FROM receipts WHERE event=?"
        " AND json_extract(data,'$.state') IN ('pending_undo','executing')",
        event,
    ):
        return
    asked = c.q(
        "SELECT 1 FROM bridge_queue WHERE event=? AND kind='card' AND seq>?"
        " AND json_extract(body_json,'$.decision')='ask'",
        event,
        rows[0][0],
    )
    c.enqueue_bridge("cat_state", dict(state="wait" if asked else "sleep"), event)


def handle(c, event, mode, *, team=None):
    # A shared message is never a source event, even if it includes the
    # standalone fields or the dedicated connection is absent or outdated.
    if (
        team is not None
        or mode == "team"
        or str(event.get("schema", "")).startswith("team.")
        or ("operation_id" in event and "case_id" in event)
    ):
        if team is None:
            return {"status": "held", "reason": "connection"}
        return team.request(event)

    from .room_feed import refresh

    kind, e = c.ingest(event)
    # A resolved or unclear revision is settled in the ledger before any flow runs.
    settled = e.get("revision", {}).get("verdict") in ("resolved", "ambiguous")
    out = process(c, e, mode) if kind == "New" and not settled else e
    if kind == "New" and settled:
        # Settled without a model or a tool: the record still holds the run, with no calls.
        from . import trajectory

        for v in c.trace(e["id"])["verdicts"]:
            trajectory.begin(c, e, v["run_id"], "revision", mode)
    # A correction changes what every room following that promise shows.
    refresh(c)
    return out


def proposed_as_drafted(c, trace, v, asked):
    """Whether a proposed mail is the reply its run drafted: the body is the last email draft that passed the draft
    checks (wording, the asked work's value, sources), word for word. Other proposals carry no draft."""
    if asked["tool"] != "send_email":
        return True
    drafts = [
        d
        for d in trace["drafts"]
        if d["verdict_id"] == v["id"] and d.get("type") == "email"
    ]
    if not drafts:
        return False
    path = c.home / drafts[-1]["path"].lstrip("/")
    body = path.read_text() if path.is_file() else ""
    return (
        bool(body)
        and sha(body) == drafts[-1]["sha256"]
        and str(asked["args"].get("body") or "").strip() == body.strip()
    )


def hold_unprepared(c, v, why):
    v.update(
        decision="hold",
        reason_code="info_missing",
        rationale=why + v["rationale"],
        recheck_at=stamp(hours=1),
    )
    c.q("UPDATE verdicts SET data=? WHERE id=?", canonical(v), v["id"])


def resume_or_stop(c, r):
    """Resume a decided request's flow. When the flow cannot go on, the approved run is cancelled before it can take
    effect, the devices are told, and the request is not resumed again on the next cycle or after a restart."""
    try:
        return resume(c, r)
    except Exception as exc:
        stopped = False
        rows = c.data("SELECT data FROM receipts WHERE request_id=?", r["id"])
        if rows and rows[0]["state"] == "pending_undo":
            # Not started yet, whatever its undo deadline says: a flow that failed after a slow step must not leave
            # the run to start on the next tick. One the executor already took is reported, not stopped.
            try:
                c.transition(
                    rows[0]["id"],
                    "pending_undo",
                    "cancelled",
                    dict(reason="flow_stopped"),
                )
                stopped = True
            except ValueError:
                pass
        v = c.get("verdicts", r["verdict_id"])
        c.record_signal(
            dict(
                kind="resume_failed",
                ref_id=r["id"],
                flow_id=v["flow_id"],
                version=v["version"],
                event_id=v["event_id"],
                detail=dict(error=type(exc).__name__, cancelled=stopped),
            )
        )
        if rows:
            c.enqueue_bridge(
                "card",
                dict(
                    id=uid(),
                    receipt_id=rows[0]["id"],
                    title="Approved action stopped"
                    if stopped
                    else "Could not confirm the approved action",
                    question="An error cancelled the scheduled action. Approve again to retry."
                    if stopped
                    else "The action already started. Check its result.",
                ),
                v["event_id"],
            )
        c.enqueue_bridge(
            "error",
            dict(event_id=v["event_id"], operation="resume", error=type(exc).__name__),
            v["event_id"],
        )
        return None


def resolve(c, r, choice, **kw):
    r = c.get("approval_requests", r["id"])
    if r["expires_at"] <= stamp():
        choice = "reject"
        kw = dict(message="expired")
    result = c.decide(
        dict(request_id=r["id"], digest=r["digest"], device="cli", type=choice, **kw)
    )
    if choice != "edit":
        resume_or_stop(c, r)
    return result


def unsupported(c, request):
    """Why the arguments of an action are not what its evidence carries, or None. The same check a card, an edit and
    the moment before an effect each make: the fields, the recipient and dates the sources name, and every date,
    amount, time and approval the text states found in the cited sender's own sentences."""
    from cottage.core import check_args

    from . import retrieval

    v = c.get("verdicts", request["verdict_id"])
    try:
        check_args(request["tool"], request["args"])
        c.ground(
            v["event_id"], request["tool"], request["args"], request["evidence_ids"]
        )
    except ValueError as exc:
        return str(exc) or "arguments"
    if request["tool"] == "storage_action":
        # A listed file, not prose: the arguments are checked against the Mac's list above and the file right before.
        return None
    if request["tool"] == "send_email":
        # One of several attendees: what is kept of the sources has their addresses removed, so nothing cited can say
        # which one is meant. The user says who; the model's pick is not taken.
        e = c.get("events", v["event_id"])
        if len(attendees(e)) > 1 and not chosen(c, v, request["args"].get("to")):
            return "recipient"
    # Structured fields (recipient, start, end) are the source check above; the prose is read for what it states.
    text = "\n".join(
        str(v)
        for k, v in request["args"].items()
        if k in ("subject", "body", "title", "description")
    )
    missing = retrieval.supported(c, v["event_id"], request["evidence_ids"], text)
    if retrieval.superseded(v.get("claims") or []) & retrieval.facts(text):
        missing.append(("replaced value",))
    missing += retrieval.owners_unsupported(
        c, v["event_id"], request["evidence_ids"], text
    )
    return ", ".join(m[0] for m in missing) or None


def amend(c, request_id, edited_args, device="cli", at=None):
    """The user changed the wording of an approved draft before it ran. The approval and its scheduled run end at
    once: the run is cancelled, so the old approval can never run, even resent or after a restart. Wording its
    evidence carries becomes a new request with its own digest, which runs only if it is approved in turn; other
    wording makes no request, and a card says the change was refused and the old run cancelled."""
    with c.tx():
        r = c.get("approval_requests", request_id)
        d = c.wait_decision(request_id)
        require(d and d["type"] == "approve", "not approved")
        (rec,) = c.data("SELECT data FROM receipts WHERE request_id=?", request_id)
        require(rec["state"] == "pending_undo", "already running")
        c.cancel(request_id, at=at)
        v = c.get("verdicts", r["verdict_id"])
        why = unsupported(c, dict(r, args=edited_args))
        if why:
            c.enqueue_bridge(
                "card",
                dict(
                    id=uid(),
                    receipt_id=rec["id"],
                    title="Edited message will not be sent",
                    # The devices show the question line: what happened to the old run is said there too.
                    question=REFUSED_EDIT[blocked_part(why)],
                    body="No new request was created because the source does not support the edits ("
                    + why
                    + "). The previous action was cancelled. Approve again to retry.",
                ),
                v["event_id"],
            )
            return None
        new = c.request_approval(
            dict(
                verdict_id=r["verdict_id"],
                tool=r["tool"],
                args=edited_args,
                evidence_ids=r["evidence_ids"],
            )
        )
        c.record_signal(
            dict(
                kind="edit",
                ref_id=request_id,
                event_id=v["event_id"],
                flow_id=v.get("flow_id"),
                version=v.get("version"),
                node_id=v.get("node_id"),
                detail=dict(tool=r["tool"], replacement=new["id"], device=device),
            )
        )
        return new


def resume(c, r):
    v = c.get("verdicts", r["verdict_id"])
    e = c.get("events", v["event_id"])
    d = c.wait_decision(r["id"])
    edited = any(
        x.get("replacement") == r["id"] for x in c.trace(e["id"])["approval_decisions"]
    )
    decision = dict(type=d["type"])
    if d["type"] == "reject":
        decision.update(message=d["message"] or "Rejected")
    elif edited:
        decision = dict(
            type="edit",
            edited_action=dict(
                name=r["tool"], args=dict(r["args"], evidence_ids=r["evidence_ids"])
            ),
        )
    return drive(
        c,
        e,
        v["flow_id"],
        v.get("mode", "replay"),
        Command(resume={"decisions": [decision]}),
    )
