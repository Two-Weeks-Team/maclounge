"""Compare demo semantics, ignoring generated IDs, timestamps, and host-specific paths."""

import json
import sys
from collections import Counter
from pathlib import Path


def signature(row):
    if "event" in row:
        return (
            row["event"]["subject"],
            row["event"]["kind"],
            row["event"]["graph_versions"],
            [
                (v["decision"], v["reason_code"], len(v["evidence_ids"]))
                for v in row["verdicts"]
            ],
            [(v["type"], v["sha256"]) for v in row["drafts"]],
            [v["name"] for v in row["tools"] if v.get("phase") in (None, "call")],
            [(v["tool"], v["args"]) for v in row["approval_requests"]],
            [v["type"] for v in row["approval_decisions"]],
            [(v["state"], v["result"]["mock"]) for v in row["receipts"]],
            [(v["node_id"], v["outcome"]) for v in row["node_runs"]],
        )
    if "graph_proposals" in row:
        p = row["graph_proposals"]
        sim = p["simulation"]
        return (
            p["status"],
            p["rationale"],
            sim["quality_dev_before"],
            sim["quality_dev_after"],
            [
                (x["before"], x["after"], x["old_path"], x["new_path"])
                for x in sim["changed"]
            ],
        )
    if "graph_versions" in row:
        v = row["graph_versions"]
        return (v["flow_id"], v["version"], v["spec_hash"])
    return row["graph_proposal_decisions"]["decision"]


def load(path):
    rows = [json.loads(x) for x in Path(path).read_text().splitlines()]
    expected = dict(
        event=18, graph_versions=7, graph_proposals=1, graph_proposal_decisions=1
    )
    counts = Counter(key for row in rows for key in expected if key in row)
    if len(rows) != sum(expected.values()) or counts != expected:
        raise ValueError(f"{path}: {len(rows)} rows, unexpected record counts {counts}")
    return [signature(row) for row in rows]


if __name__ == "__main__":
    if len(sys.argv) < 3:
        raise SystemExit("expected baseline and at least one candidate")
    reference = load(sys.argv[1])
    for path in sys.argv[2:]:
        actual = load(path)
        diff = [i for i, (a, b) in enumerate(zip(reference, actual), 1) if a != b]
        if diff:
            raise ValueError(f"{path}: different rows {diff}")
        print(path, f"{len(actual)} rows match")
