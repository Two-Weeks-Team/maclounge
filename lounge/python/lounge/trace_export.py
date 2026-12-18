"""Plan 6: what may leave the Mac as a trace, and how. Nothing leaves unless the owner opted in, the project is one
they allowed, the event is marked synthetic and the day's budget holds. A trace is built only from verified numbers,
enumerations and random correlation keys: event -> graph -> agent -> model and tools -> verdict -> result. No source
text, address, attachment, argument, hash of content or error message is ever in it, and the final bytes are checked
again before they are handed to a transport; a trace that fails the check is blocked, never sent.

Each local attempt gets its own run id; a resumed attempt gets a new id linked to the earlier one. Which trace belongs
to which event is kept only here. A transport that fails leaves the trace queued with its failure kept apart; a trace
that was sent is never sent again. This module has no network transport of its own: one is passed in.
"""

import json
import os
import re
import uuid

from cottage.core import RULES, canonical, stamp

OUTBOX = "trace_outbox"
MAP = "trace_map"
TOKEN = re.compile(r"^[A-Za-z0-9_.:-]{1,48}$")
# Markers that must never be in what leaves, whatever else the check finds.
SECRETS = re.compile(
    r"(?i)(sk-[A-Za-z0-9]{8,}|BEGIN [A-Z ]*PRIVATE KEY|api[_-]?key|password|secret|bearer )"
)


class Refused(ValueError):
    def __init__(self, code):
        super().__init__(code)
        self.code = code


def put(c, ns, key, data):
    c.q(
        "INSERT OR REPLACE INTO store_items(ns,key,data) VALUES(?,?,?)",
        ns,
        key,
        canonical(data),
    )
    return data


def items(c, ns):
    return [
        json.loads(d)
        for (d,) in c.q("SELECT data FROM store_items WHERE ns=? ORDER BY rowid", ns)
    ]


def allowed(c, e):
    """Why this event may not leave, or None. All four must hold."""
    if os.getenv("LOUNGE_TRACE_EXPORT") != "1":
        return "not opted in"
    project = os.getenv("LOUNGE_TRACE_PROJECT", "")
    if not project or project not in {
        p.strip()
        for p in os.getenv("LOUNGE_TRACE_PROJECTS", "").split(",")
        if p.strip()
    }:
        return "project not allowed"
    # Marked synthetic in the event itself, or a ledger the operator declared synthetic as a whole (a test ledger
    # copied for this check): its records stay as they were made.
    if (e.get("payload") or {}).get("synthetic") is not True and os.getenv(
        "LOUNGE_TRACE_SYNTHETIC_LEDGER"
    ) != str(c.path):
        return "not synthetic"
    try:
        budget = int(os.getenv("LOUNGE_TRACE_BUDGET", "0"))
    except ValueError:
        return "budget invalid"
    today = stamp()[:10]
    if sum(x["queued_at"][:10] == today for x in items(c, OUTBOX)) >= budget:
        return "over budget"
    return None


def token(value):
    """An enumeration as it may leave: a short identifier, or nothing."""
    return value if isinstance(value, str) and TOKEN.match(value) else None


def number(value):
    return (
        value
        if isinstance(value, (int, float)) and not isinstance(value, bool)
        else None
    )


def tree(c, event_id, keys):
    """The run tree of one event, as numbers, enumerations and correlation keys. `keys` maps local ids to random keys,
    so ids from the ledger never leave either."""

    def key(local):
        if local not in keys:
            keys[local] = uuid.uuid4().hex
        return keys[local]

    t = c.trace(event_id)
    e = t["event"]
    runs = {}
    for n in t["node_runs"]:
        r = runs.setdefault(
            n["run_id"],
            dict(
                key=key(n["run_id"]),
                flow=token(n.get("flow_id")),
                version=number(n.get("version")),
                nodes=[],
                calls=[],
            ),
        )
        r["nodes"].append(
            dict(
                node=token(n.get("node_id")),
                outcome=token(n.get("outcome")),
                ms=number(n.get("ms")),
            )
        )
    for row in t["tools"]:
        r = runs.get(row.get("run_id"))
        if r is None:
            continue
        r["calls"].append(
            dict(
                name=token(row.get("name")),
                phase=token(row.get("phase")),
                node=token(row.get("node_id")),
                status=token(row.get("status")),
                # A child that failed says what kind of failure, never its message.
                error=token(row.get("error_type")),
                input_bytes=number(row.get("input_bytes")),
                context_bytes=number(row.get("context_bytes")),
            )
        )
    return dict(
        event=dict(
            key=key(e["id"]), kind=token(e.get("kind")), source=token(e.get("source"))
        ),
        runs=list(runs.values()),
        verdicts=[
            dict(
                decision=token(v.get("decision")),
                reason=token(v.get("reason_code")),
                evidence=len(v.get("evidence_ids") or []),
                claim_problems=len(v.get("claim_problems") or []),
                run=key(v["run_id"]) if v.get("run_id") else None,
            )
            for v in t["verdicts"]
        ],
        results=dict(
            drafts=sorted(filter(None, (token(d.get("type")) for d in t["drafts"]))),
            approvals=len(t["approval_requests"]),
            decisions=sorted(
                filter(None, (token(d.get("type")) for d in t["approval_decisions"]))
            ),
            receipts=sorted(
                filter(None, (token(r.get("state")) for r in t["receipts"]))
            ),
        ),
    )


def words(value):
    """Every source string worth looking for in what would leave: the event's subject and payload strings."""
    if isinstance(value, str):
        return [value] if len(value) >= 4 else []
    if isinstance(value, dict):
        return [w for v in value.values() for w in words(v)]
    if isinstance(value, list):
        return [w for v in value for w in words(v)]
    return []


def clean(c, event_id, data):
    """Why these bytes may not leave, or None: an address or a secret marker, or any text of the event itself."""
    text = data.decode()
    if SECRETS.search(text) or re.search(RULES["email_address"], text):
        return "marker"
    e = c.get("events", event_id)
    for w in words(dict(subject=e.get("subject"), payload=e.get("payload"))):
        if w in text and not TOKEN.match(w):
            return "source text"
    return None


def export(c, event_id):
    """Queue this event's trace, or refuse with why. A second attempt for the same event is a new run linked to the
    earlier one."""
    e = c.get("events", event_id)
    why = allowed(c, e)
    if why:
        raise Refused(why)
    earlier = [m for m in items(c, MAP) if m["event_id"] == event_id]
    keys = dict(earlier[-1]["keys"]) if earlier else {}
    body = tree(c, event_id, keys)
    run = uuid.uuid4().hex
    item = dict(
        run=run,
        previous=earlier[-1]["run"] if earlier else None,
        project=os.getenv("LOUNGE_TRACE_PROJECT"),
        body=body,
        status="pending",
        attempts=0,
        queued_at=stamp(),
    )
    with c.tx():
        # Which trace is which event stays here, with the keys that stand for the ledger's ids.
        put(c, MAP, run, dict(run=run, event_id=event_id, keys=keys, at=stamp()))
        put(c, OUTBOX, run, item)
    return item


def wire(item):
    return canonical(
        dict(
            run=item["run"],
            previous=item["previous"],
            project=item["project"],
            body=item["body"],
        )
    ).encode()


def sendable(c, item, event_id):
    """Why a queued trace may not be sent now, or None. Checked right before each send against what holds now: the
    opt-in, the project it was queued for still being the current and an allowed one, and its event still there and
    synthetic. A trace queued under an earlier setting is never sent under a later one."""
    why = push_allowed()
    if why:
        return why
    if item.get("project") != os.getenv("LOUNGE_TRACE_PROJECT"):
        return "project changed"
    rows = c.q("SELECT data FROM events WHERE id=?", event_id) if event_id else []
    if not rows:
        return "event gone"
    e = json.loads(rows[0][0])
    if (e.get("payload") or {}).get("synthetic") is not True and os.getenv(
        "LOUNGE_TRACE_SYNTHETIC_LEDGER"
    ) != str(c.path):
        return "not synthetic"
    return None


def flush(c, transport):
    """Hand each queued trace to the transport once. Each is checked again right before it goes: one no longer allowed
    is withheld and never sent; a failure while allowed keeps it queued with what kind of failure, and it goes once
    when the transport works again; bytes that fail the final check are blocked and never handed over."""
    sent = []
    by_run = {m["run"]: m["event_id"] for m in items(c, MAP)}
    for item in items(c, OUTBOX):
        if item["status"] not in ("pending", "failed"):
            continue
        event_id = by_run.get(item["run"])
        why = sendable(c, item, event_id)
        if why:
            put(c, OUTBOX, item["run"], dict(item, status="withheld", withheld=why))
            continue
        data = wire(item)
        why = clean(c, event_id, data)
        if why:
            put(c, OUTBOX, item["run"], dict(item, status="blocked", blocked=why))
            continue
        try:
            transport(item["run"], data)
        except Exception as error:
            put(
                c,
                OUTBOX,
                item["run"],
                dict(
                    item,
                    status="failed",
                    attempts=item["attempts"] + 1,
                    failure=type(error).__name__,
                ),
            )
            continue
        put(
            c,
            OUTBOX,
            item["run"],
            dict(item, status="sent", attempts=item["attempts"] + 1, sent_at=stamp()),
        )
        sent.append(item["run"])
    return sent


def status(c):
    """How export stands, apart from the product's own state: counts by status and the last failure kind."""
    out = {}
    last = None
    for item in items(c, OUTBOX):
        out[item["status"]] = out.get(item["status"], 0) + 1
        last = item.get("failure") or last
    return dict(counts=out, last_failure=last)


def push_allowed():
    """Why nothing may be pushed at all, or None: the opt-in and the allowed project, checked before any ledger."""
    if os.getenv("LOUNGE_TRACE_EXPORT") != "1":
        return "not opted in"
    project = os.getenv("LOUNGE_TRACE_PROJECT", "")
    allowed_projects = {
        p.strip()
        for p in os.getenv("LOUNGE_TRACE_PROJECTS", "").split(",")
        if p.strip()
    }
    if not project or project not in allowed_projects:
        return "project not allowed"
    return None


def langsmith_transport(client):
    """A transport that writes one checked trace as LangSmith runs: the event as the root, each graph run under it and
    each model or tool call under its run. It reads only the checked bytes it is given."""
    import datetime

    def send(run, data):
        item = json.loads(data)
        body = item["body"]
        project = item["project"]
        now = datetime.datetime.now(datetime.timezone.utc)
        root = uuid.UUID(hex=run)
        client.create_run(
            id=root,
            name="lounge.event",
            run_type="chain",
            project_name=project,
            inputs=dict(event=body["event"], previous=item["previous"]),
            outputs=dict(verdicts=body["verdicts"], results=body["results"]),
            start_time=now,
            end_time=now,
            extra=dict(metadata=dict(lounge_run=run, previous=item["previous"])),
        )
        for g in body["runs"]:
            gid = uuid.uuid5(root, g["key"])
            client.create_run(
                id=gid,
                parent_run_id=root,
                name=f"graph.{g['flow'] or 'flow'}",
                run_type="chain",
                project_name=project,
                inputs=dict(version=g["version"]),
                outputs=dict(nodes=g["nodes"]),
                start_time=now,
                end_time=now,
            )
            for n, call in enumerate(g["calls"]):
                client.create_run(
                    id=uuid.uuid5(gid, str(n)),
                    parent_run_id=gid,
                    name=call["name"] or "call",
                    run_type="llm" if call["name"] == "model" else "tool",
                    project_name=project,
                    inputs=dict(phase=call["phase"], node=call["node"]),
                    outputs=dict(status=call["status"]),
                    error=call["error"] if call["status"] == "error" else None,
                    start_time=now,
                    end_time=now,
                )

    return send
