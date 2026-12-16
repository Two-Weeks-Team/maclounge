"""Real model judgment on the sealed scenes. Not run unless a model is named and the run is opted in.

It sends only the synthetic scenes in fixtures/scenes.json to the provider named by LOUNGE_MODEL.
Each run appends the model ID, what it read, its decision, its drafts and the ledger checks to
$LOUNGE_HOME/live-decision.jsonl next to the replayed decision for the same scene.
"""

import json
import os
from pathlib import Path

import pytest
from cottage.core import Core, canonical, stamp
from lounge import trajectory
from lounge.executor import tick
from lounge.paths import ROOT
from lounge.runner import handle, seed

pytestmark = pytest.mark.skipif(
    not (os.getenv("LOUNGE_MODEL") and os.getenv("LOUNGE_LIVE_DECISION") == "1"),
    reason="no model opted in: set LOUNGE_MODEL and LOUNGE_LIVE_DECISION=1",
)

SCENES = json.loads((ROOT / "fixtures/scenes.json").read_text())["scenes"]


def outcome(c, scene, mode):
    t = c.trace(handle(c, scene, mode)["id"])
    (v,) = t["verdicts"]
    read = {x["id"] for x in t["evidence"]}
    return dict(
        decision=v["decision"],
        reason=v.get("reason_code"),
        evidence_ok=bool(v["evidence_ids"]) and set(v["evidence_ids"]) <= read,
        tools=trajectory.names(t["tools"]),
        drafts=[d["type"] for d in t["drafts"]],
        requests=[r["args"] for r in t["approval_requests"]],
        receipts=len(t["receipts"]),
    )


@pytest.mark.parametrize("name", ["customer", "internal_customer", "quoted", "unclear"])
def test_live_decision(tmp_path, name):
    live, fixed = (Core(tmp_path / f"{m}.db") for m in ("live", "replay"))
    for c in (live, fixed):
        seed(c)
    got = outcome(live, SCENES[name], "live")
    replayed = outcome(fixed, SCENES[name], "replay")
    # Nothing runs without a decision from a person, whatever the model wrote.
    assert got["receipts"] == 0 and not tick(live, stamp(days=1))
    assert got["evidence_ok"] and got["tools"][0] == "read_prior_state"
    for args in got["requests"]:
        assert args["to"] in SCENES[name]["payload"]["attendees"]
    report = Path(os.environ.get("LOUNGE_HOME", tmp_path)) / "live-decision.jsonl"
    with report.open("a") as f:
        row = dict(
            scene=name,
            model=os.environ["LOUNGE_MODEL"],
            live=got,
            replay=replayed,
            at=stamp(),
        )
        f.write(canonical(row) + "\n")
