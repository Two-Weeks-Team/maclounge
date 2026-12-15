import json
import sys
from pathlib import Path

rows = [json.loads(line) for line in Path(sys.argv[1]).read_text().splitlines()]
events = [r for r in rows if "event" in r]
assert len(events) >= 5
assert all(
    t["event"] and t["evidence"] and t["tools"] and t["node_runs"] and t["verdicts"]
    for t in events
)
assert {v["decision"] for t in events for v in t["verdicts"]} == {
    "act",
    "ask",
    "hold",
    "silent",
}
assert sum(d["type"] == "reject" for t in events for d in t["approval_decisions"]) >= 3
assert any(t["silence_receipts"] for t in events)
assert any(t.get("graph_proposals", {}).get("status") == "approved" for t in rows)
assert any(
    t.get("graph_proposal_decisions", {}).get("decision") == "approve" for t in rows
)
receipts = [r for t in events for r in t["receipts"]]
assert len(receipts) == len({r["request_id"] for r in receipts}) == 2
for t in events:
    for r in t["receipts"]:
        assert r["state"] == "done" and r["result"]["mock"]
        assert any(
            d["type"] == "approve"
            and d["digest"] == r["digest"]
            and d["request_id"] == r["request_id"]
            for d in t["approval_decisions"]
        )
print(len(rows), "records", len(events), "events", len(receipts), "mock receipts")
