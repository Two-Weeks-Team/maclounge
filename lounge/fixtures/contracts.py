"""Generate contract samples from an isolated synthetic demo export."""

import json
import sys
from pathlib import Path

from uuid6 import uuid7

root = Path(__file__).resolve().parents[1]
records = {}
for line in open(sys.argv[1]):
    for key, value in json.loads(line).items():
        if key != "bridge" and value:
            records.setdefault(key, value[0] if isinstance(value, list) else value)
records["patch"] = records["graph_proposals"]["patch"]
records["preferences"] = dict(
    id=str(uuid7()),
    text="메모만 남기기",
    status="candidate",
    origin=[records["verdicts"]["id"]],
    confirmed_at=None,
)
uuid = dict(
    type="string",
    pattern="^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$",
)
nullable = {
    "question",
    "recheck_at",
    "url",
    "confirmed_at",
    "parent",
    "proposal_id",
    "langsmith_compare_url",
    "patch",
    "ref_id",
}
optional = {
    "mode",
    "flow_id",
    "version",
    "node_id",
    "question",
    "recheck_at",
    "decided_at",
    "langsmith_compare_url",
    "parent",
    "proposal_id",
    "confirmed_at",
}


def field(key, value):
    if key in (
        "id",
        "run_id",
        "event_id",
        "verdict_id",
        "request_id",
        "proposal_id",
        "ref_id",
    ):
        f = uuid
    elif key in (
        "digest",
        "revision",
        "sha256",
        "dedupe_key",
        "idempotency_key",
        "spec_hash",
        "base_hash",
        "patch_hash",
        "args_hash",
    ):
        f = dict(type="string", pattern="^[a-f0-9]{64}$")
    elif key in ("evidence_ids", "signal_ids", "origin"):
        f = dict(type="array", minItems=1, items=uuid)
    elif key.endswith("_at") or key in ("at", "ts", "fresh_until", "undo_until"):
        f = dict(type="string", format="date-time", pattern="Z$")
    elif key == "excerpt":
        f = dict(type="string", maxLength=1000)
    elif key == "state":
        f = dict(enum=["pending_undo", "executing", "done", "failed", "cancelled"])
    elif key == "tool":
        f = dict(enum=["send_email", "create_event", "run_mac_action"])
    elif key == "device":
        f = dict(enum=["mac", "iphone", "cli"])
    elif key == "decision" and name == "verdicts":
        f = dict(enum=["act", "ask", "hold", "silent"])
    elif key == "type" and name == "approval_decisions":
        f = dict(enum=["approve", "edit", "reject"])
    elif key == "patch":
        f = dict(type="object")
    elif key == "parent":
        f = dict(type="integer")
    else:
        f = dict(
            type={
                dict: "object",
                list: "array",
                int: "integer",
                str: "string",
                type(None): "string",
            }[type(value)]
        )
    return dict(anyOf=[f, dict(type="null")]) if key in nullable else f


for name, row in records.items():
    required = sorted(set(row) - optional)
    schema = {
        "$schema": "https://json-schema.org/draft/2020-12/schema",
        "type": "object",
        "required": required,
        "properties": {k: field(k, v) for k, v in row.items()},
    }
    for folder, obj in (("schemas", schema), ("fixtures/golden", row)):
        (root / folder).mkdir(exist_ok=True)
        (root / folder / (name + ".json")).write_text(
            json.dumps(obj, ensure_ascii=False, indent=2) + "\n"
        )
