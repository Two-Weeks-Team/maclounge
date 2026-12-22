"""One trusted parent, one isolated writer. Never enter a standalone flow."""

import json
from pathlib import Path

import pytest
from cottage.core import Core
from lounge import runner
from lounge.scenes import SCENES

DATA = Path(__file__).resolve().parents[1] / "fixtures" / "team"
PREPARE = json.loads((DATA / "team-v1.json").read_bytes())["valid"][0]


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_single_executor(tmp_path, backend):
    c = Core(tmp_path / "lounge.db", backend)
    runner.seed(c)
    for schema in ("team.v1", "team.v2", None):
        for fields in ({}, SCENES["promise_17"]):
            case = dict(fields, **PREPARE)
            case["schema"] = schema
            assert runner.handle(c, case, "replay")["status"] == "held"
            for table in ("events", "approval_requests", "receipts"):
                assert c.q(f"SELECT count(*) FROM {table}")[0][0] == 0
    runner.handle(c, SCENES["promise_17"], "replay")
    assert c.q("SELECT count(*) FROM events")[0][0] == 1
    assert c.q("SELECT count(*) FROM approval_requests")[0][0] == 1


def test_only_the_pinned_child_can_answer(tmp_path):
    import hashlib
    import sys

    from lounge.team_bridge import TeamBridge

    program = tmp_path / "fixture"
    program.write_text(
        f"#!{sys.executable}\n"
        + """
import json, os, stat, sys
assert sys.argv[1:] == ['bridge', '--stdio']
assert all(stat.S_ISFIFO(os.fstat(i).st_mode) for i in (0, 1, 3))
with os.fdopen(3) as control:
    header, frame = map(json.loads, control)
assert frame["expected"] == json.load(sys.stdin)
assert header["session_id"] == frame["session_id"]
assert frame["sequence"] == 1
print('{"status":"awaiting_decision","replay":false}')
"""
    )
    program.chmod(0o700)
    digest = hashlib.sha256(program.read_bytes()).hexdigest()
    header = {"protocol": "team.parent.v1", "paired": True, "session_id": "test"}
    frame = {"session_id": "test", "sequence": 1, "expected": PREPARE}
    bridge = TeamBridge(program, digest, tmp_path, lambda: (header, frame))
    assert (
        runner.handle(None, PREPARE, "team", team=bridge)["status"]
        == "awaiting_decision"
    )
    for changed in (
        dict(PREPARE, revision=2.0),
        dict(PREPARE, operation_id="other"),
        dict(PREPARE, schema="team.v2"),
        SCENES["promise_17"],
    ):
        assert runner.handle(None, changed, "team", team=bridge)["status"] == "held"
    header["paired"] = False
    assert bridge.request(PREPARE)["status"] == "held"
    header["paired"] = True
    program.write_text(program.read_text() + "\n")
    assert bridge.request(PREPARE)["status"] == "held"
    program.unlink()
    assert bridge.request(PREPARE)["status"] == "held"


def test_status_preflight_never_settles_a_lost_start(tmp_path):
    import hashlib

    from lounge.team_bridge import TeamBridge

    program = tmp_path / "fixture"
    query = dict(PREPARE, action="status", request_id="read")
    bridge = TeamBridge(
        program, hashlib.sha256(b"fixture").hexdigest(), tmp_path, lambda: None
    )
    unknown = {"status": "unknown", "reason": "readback_required"}
    for content in (None, b"replaced", b"fixture"):
        if content is not None:
            program.write_bytes(content)
        assert bridge.request(query) == unknown
        assert bridge.request(PREPARE)["status"] == "held"
    for change in ({"schema": "team.v2"}, {"request_id": "x" * 8192}):
        assert bridge.request(dict(query, **change)) == unknown
    header = {"protocol": "team.parent.v1", "paired": True, "session_id": "test"}
    frame = {"session_id": "other", "sequence": 1, "expected": query}
    bridge.parent = lambda: (header, frame)
    assert bridge.request(query) == unknown


@pytest.mark.parametrize("broken", [b"", b'{"status":"verified","replay":true}\n'])
def test_missing_readback_never_confirms_a_write(tmp_path, broken):
    import hashlib
    import sys

    from lounge.team_bridge import TeamBridge

    program = tmp_path / "writer"
    program.write_text(
        f"#!{sys.executable}\nimport sys\nsys.stdout.buffer.write({broken!r})\n"
    )
    decision = dict(PREPARE, action="decide", decision="approve")
    header = {"protocol": "team.parent.v1", "paired": True, "session_id": "test"}
    frame = {
        "session_id": "test",
        "sequence": 1,
        "expected": decision,
        "confirmation": {},
    }
    bridge = TeamBridge(
        program,
        hashlib.sha256(program.read_bytes()).hexdigest(),
        tmp_path,
        lambda: (header, frame),
    )
    assert bridge.request(decision)["status"] == "unknown"


def test_handoff_rejects_duplicate_keys_before_projection():
    import hashlib

    from lounge.team_bridge import handoff_preview

    packet = (
        b'{"case_id":"due-01","epoch":1,"goal":"review_scoped_change",'
        b'"refs":[{"case_id":"due-01","source_id":"notice","revision":2,'
        b'"digest":"' + b"a" * 64 + b'","expires_at":80}],'
        b'"restrictions":["no_inherited_approval","no_repeat_execution"],'
        b'"open_items":["review_required"],"execution_id":null}'
    )

    def preview(raw):
        return handoff_preview(
            raw,
            terms={
                "case_id": "due-01",
                "epoch": 1,
                "recipient": "next",
                "offer": "offer1",
                "from": 10,
                "until": 90,
                "packet_digest": hashlib.sha256(raw).hexdigest(),
            },
            viewer="next",
            generation="phone",
            now=12,
            current=[],
            state="offered",
        )

    assert preview(packet)["packet"] == json.loads(packet)
    for original, duplicate in (
        (b'"epoch"', b'"epoch":2,"epoch"'),
        (b'"revision"', rb'"\u0072evision":1,"revision"'),
    ):
        ambiguous = packet.replace(original, duplicate)
        assert json.loads(ambiguous) == json.loads(packet)
        assert preview(ambiguous) is None
