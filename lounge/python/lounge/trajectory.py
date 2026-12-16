"""What a run did, step by step: every model call, every tool call and the return that answered it, in the ledger's
tools table, so both backends keep the same record.

A record holds identifiers, enumerations and hashes only: the run, event and revision, its order, the graph node it
ran in, the role, the tool and the tool_call_id, the arguments a tool allows to be kept (decision, kind, dates,
evidence ids) and a hash of all of them, and for a return its status, the evidence it cites and a hash of what it said.
Free text such as a rationale, a draft or an address never enters the record. A run that called nothing still leaves
one record, so an empty call list is told apart from a lost one.
"""

import json
import re

from cottage.core import canonical, sha, stamp

# Arguments kept as they are. Everything else is only hashed.
KEEP = {
    "submit_verdict": ("decision", "reason_code", "evidence_ids"),
    "write_draft": ("kind",),
    "send_email": ("evidence_ids",),
    "create_event": ("start", "end", "evidence_ids"),
    "run_mac_action": ("kind", "evidence_ids"),
}
REFS = ("evidence_id", "verdict_id", "receipt_id", "id")
UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
WHEN = re.compile(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:\d{2})")
# A kept value must have its field's form. Anything else is left out, so a model or a document cannot place text
# in the record by putting it where an identifier or a date belongs.
FORMS = dict(
    decision=lambda v: v in ("act", "ask", "hold", "silent"),
    reason_code=lambda v: (
        v
        in (
            "eligible_due_soon",
            "duplicate",
            "ineligible",
            "conflict",
            "focus",
            "info_missing",
            "user_pref",
            "other",
        )
    ),
    kind=lambda v: isinstance(v, str) and re.fullmatch(r"[a-z_]{1,32}", v) is not None,
    start=lambda v: isinstance(v, str) and WHEN.fullmatch(v) is not None,
    end=lambda v: isinstance(v, str) and WHEN.fullmatch(v) is not None,
)
# Where an identifier the record keeps must already exist for the same event.
OWNED = ("evidence", "verdicts", "drafts", "approval_requests", "receipts")


def known(c, eid, value):
    return (
        isinstance(value, str)
        and UUID.fullmatch(value) is not None
        and any(
            c.q(f"SELECT 1 FROM {t} WHERE id=? AND event=?", value, eid) for t in OWNED
        )
    )


def kept(c, eid, name, args):
    """The arguments the record keeps: allowed fields whose values have the right form and, for evidence, exist.
    For a skill file the model read, the skill, the file and the hash it was packaged with."""
    if name == "read_file":
        from .skills import read_record

        return read_record(args.get("file_path")) or {}
    out = {}
    for k in KEEP.get(name, ()):
        if k not in args:
            continue
        v = args[k]
        if k == "evidence_ids":
            if isinstance(v, list):
                out[k] = [x for x in v if known(c, eid, x)]
        elif FORMS[k](v):
            out[k] = v
    return out


# A call ends once: it ran and answered, failed, was refused by policy, or was turned down before it ran.
FINAL = ("success", "error", "denied", "cancelled")


def rows(c, eid, run=None):
    found = c.data("SELECT data FROM tools WHERE event=? ORDER BY rowid", eid)
    return [r for r in found if run is None or r.get("run_id") == run]


def _add(c, eid, run, fields):
    seq = len(rows(c, eid, run))
    return c.add("tools", eid, dict(fields, at=stamp(), run_id=run, seq=seq))


def begin(c, e, run, flow, mode):
    """The first record of a run. A run that never reaches a model or a tool is this record alone."""
    if not any(r.get("phase") == "run" for r in rows(c, e["id"], run)):
        _add(
            c,
            e["id"],
            run,
            dict(
                name="run",
                phase="run",
                role="system",
                args_hash=sha(canonical([flow, mode])),
                flow_id=flow,
                mode=mode,
                revision=(e.get("revision") or {}).get("revision"),
            ),
        )


def model(c, eid, run, node, new_bytes, total_bytes, calls, status="success"):
    return _add(
        c,
        eid,
        run,
        dict(
            name="model",
            phase="model",
            role="assistant",
            node_id=node,
            args_hash=sha(canonical([new_bytes, total_bytes])),
            input_bytes=new_bytes,
            context_bytes=total_bytes,
            tool_call_ids=calls,
            status=status,
        ),
    )


def call(c, eid, run, node, call_id, name, args, role="assistant"):
    if any(
        r.get("phase") == "call" and r.get("tool_call_id") == call_id
        for r in rows(c, eid, run)
    ):
        return None
    return _add(
        c,
        eid,
        run,
        dict(
            name=name,
            phase="call",
            role=role,
            node_id=node,
            tool_call_id=call_id,
            args_hash=sha(canonical(args)),
            args=kept(c, eid, name, args),
        ),
    )


def local(c, eid, run, node, name, args, answer_with):
    """A tool a graph step used itself, without a model: one call and its answer, both by the system."""
    from cottage.core import uid

    key = "local-" + uid()
    call(c, eid, run, node, key, name, args, role="system")
    return answer(c, eid, run, node, key, name, "success", answer_with)


def names(found):
    """The tools a run called, in order. Records written before calls were paired count as calls."""
    return [r["name"] for r in found if r.get("phase") in (None, "call")]


def edited(c, eid, run, node, call_id, name, args):
    """The user changed the call's arguments before it ran. The answer that follows is for these."""
    return _add(
        c,
        eid,
        run,
        dict(
            name=name,
            phase="edit",
            role="user",
            node_id=node,
            tool_call_id=call_id,
            args_hash=sha(canonical(args)),
            args=kept(c, eid, name, args),
        ),
    )


def refs(c, eid, content):
    """Identifiers an answer cites that the ledger holds for this event. Anything else in it is only hashed."""
    try:
        data = json.loads(content)
    except (TypeError, ValueError):
        return []
    if not isinstance(data, dict):
        return []
    return [data[k] for k in REFS if known(c, eid, data.get(k))]


def answer(c, eid, run, node, call_id, name, status, content=""):
    text = content if isinstance(content, str) else canonical(content)
    return _add(
        c,
        eid,
        run,
        dict(
            name=name,
            phase="return",
            role="tool",
            node_id=node,
            tool_call_id=call_id,
            status=status,
            args_hash=sha(text),
            result_hash=sha(text),
            refs=refs(c, eid, text),
        ),
    )


def usage(c, eid, run):
    """Model calls, new input bytes and tool calls this run has used so far, read from the ledger."""
    found = rows(c, eid, run)
    models = [
        r for r in found if r.get("phase") == "model" and r["status"] == "success"
    ]
    return dict(
        model_calls=len(models),
        input_bytes=sum(r["input_bytes"] for r in models),
        tool_calls=sum(r.get("phase") == "call" for r in found),
    )


def runs(c, eid):
    """Each run of the event with its steps in order. A run with no model or tool call has calls == []."""
    out = {}
    for r in rows(c, eid):
        run = out.setdefault(r.get("run_id"), dict(run_id=r.get("run_id"), steps=[]))
        if r.get("phase") == "run":
            run.update(flow_id=r["flow_id"], mode=r["mode"], revision=r.get("revision"))
        else:
            run["steps"].append(r)
    for run in out.values():
        run["calls"] = [s for s in run["steps"] if s.get("phase") == "call"]
    return list(out.values())


def problems(steps, waiting=False):
    """What is wrong with a run's record: a call without its answer, an answer without its call, two answers, an
    answer under another tool's name, or a call id used twice. A run that stopped for an approval may leave its
    last calls open when waiting is true."""
    found = []
    calls, answers = {}, {}
    for s in steps:
        phase, key = s.get("phase"), s.get("tool_call_id")
        if phase == "call":
            if key in calls:
                found.append(("duplicate call", key))
            calls[key] = s
        elif phase == "return":
            if key not in calls:
                found.append(("answer without call", key))
            elif s["name"] != calls[key]["name"]:
                found.append(("mismatched answer", key))
            if s.get("status") not in FINAL:
                found.append(("unknown status", key))
            elif key in answers:
                found.append(("duplicate answer", key))
            answers[key] = s
    if not waiting:
        found.extend(("missing answer", k) for k in calls if k not in answers)
    return found
