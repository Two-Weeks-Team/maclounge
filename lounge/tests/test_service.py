import json

from cottage.core import Core, canonical, uid
from lounge.paths import ROOT
from lounge.runner import seed


def test_cycle(tmp_path):
    from lounge.service import cycle

    c = Core(tmp_path / "db")
    seed(c)
    c.ingest(json.loads((ROOT / "fixtures/meeting.json").read_text()))
    cycle(c, "replay")
    (r,) = c.data("select data from approval_requests")
    c.q(
        "INSERT INTO inbox VALUES(?,?)",
        uid(),
        canonical(
            dict(
                type="approval_decision",
                body=dict(
                    request_id=r["id"],
                    digest=r["digest"],
                    type="approve",
                    device="iphone",
                ),
            )
        ),
    )
    cycle(c, "replay")
    assert c.data("select data from receipts")[0]["state"] == "pending_undo"
    assert (
        c.data("select data from node_runs order by rowid desc")[0]["node_id"] == "send"
    )
    c.q(
        "INSERT INTO inbox VALUES(?,?)",
        uid(),
        canonical(
            dict(
                type="cancel",
                body=dict(receipt_id=c.data("select data from receipts")[0]["id"]),
            )
        ),
    )
    cycle(c, "replay")
    assert c.data("select data from receipts")[0]["state"] == "cancelled"


def test_calendar(tmp_path):
    from lounge.sources import calendar

    events = calendar(
        "2026-12-15T09:00:00Z",
        "2026-12-15T09:31:00Z",
        [
            dict(
                title="회의",
                id="review",
                start="2026-12-15T09:31:00Z",
                end="2026-12-15T10:31:00Z",
            )
        ],
    )
    assert (
        len(events) == 1
        and events[0]["kind"] == "calendar.upcoming"
        and events[0]["ts"] == "2026-12-15T09:01:00.000Z"
    )


def test_cli(tmp_path):
    import os
    import subprocess

    def run(*args):
        return subprocess.check_output(
            ["lounge", *args],
            env=dict(os.environ, LOUNGE_HOME=str(tmp_path)),
            text=True,
        )

    run("init", "--preset", "1")
    assert len(json.loads(run("graph", "list"))) == 5
    assert json.loads(run("graph", "rollback", "meeting", "--to", "1"))["version"] == 2
    assert json.loads(run("doctor"))["backend"] in ("rust", "ref")


def test_wait_resume_on_clock(tmp_path, monkeypatch):
    from cottage.persistence import CottageCheckpointSaver
    from lounge.service import cycle

    # Retain what the saver receives so the assertion also covers a writer
    # that serializes the same object after the interrupt is published.
    roots = []
    put = CottageCheckpointSaver.put

    def remember(self, config, checkpoint, metadata, new_versions):
        root = checkpoint["channel_values"].get("__root__")
        if isinstance(root, dict) and root.get("flow") == "meeting":
            roots.append(root)
        return put(self, config, checkpoint, metadata, new_versions)

    monkeypatch.setattr(CottageCheckpointSaver, "put", remember)

    c = Core(tmp_path / "db")
    seed(c)
    base = c.active_graph("meeting")
    spec = base["spec"]
    spec["nodes"].append(
        dict(
            type="wait",
            id="delay",
            params={"until": "2000-01-01T00:00:00Z"},
            pos=[20, 90],
        )
    )
    spec["edges"][0]["to"] = "delay"
    spec["edges"].append({"from": "delay", "to": "when"})
    c.put_graph_version("meeting", spec, 1)
    _, e = c.ingest(json.loads((ROOT / "fixtures/meeting.json").read_text()))
    cycle(c, "replay")
    assert not c.trace(e["id"])["approval_requests"]
    assert roots and all("__interrupt__" not in root for root in roots)
    c.rollback("meeting", 1)
    cycle(c, "replay")
    assert len(c.trace(e["id"])["approval_requests"]) == 1
    assert {n["version"] for n in c.trace(e["id"])["node_runs"]} == {2}


def test_repeated_calendar_title(tmp_path):
    from lounge.sources import calendar

    c = Core(tmp_path / "db")
    data = [
        dict(
            title="daily",
            start=f"2026-12-{i}T05:00:00Z",
            end=f"2026-12-{i}T06:00:00Z",
            id="daily",
        )
        for i in (14, 15)
    ]
    events = calendar("2026-12-13T00:00:00Z", "2026-12-16T00:00:00Z", data)
    assert all(c.ingest(e)[0] == "New" for e in events)
    assert c.ingest(events[-1])[0] == "Duplicate"


def test_proposal_limits(tmp_path):
    from lounge.graph.improve import proposal_patch
    import pytest

    c = Core(tmp_path / "db")
    seed(c)
    p = dict(
        flow_id="meeting",
        patch=proposal_patch(c.active_graph("meeting")),
        title="memo",
        simulation=dict(
            changed=[], metrics_before={"rejection": 3}, metrics_after={"rejection": 0}
        ),
    )
    item = c.create_proposal(p)
    c.decide_proposal(item["id"], "reject")
    with pytest.raises(ValueError, match="rejected"):
        c.create_proposal(p)
    c.q("UPDATE graph_proposals SET data=json_set(data,'$.decided_at','2000')")
    item = c.create_proposal(p)
    c.q("UPDATE graph_proposals SET data=json_set(data,'$.created_at','2000')")
    assert not c.pending_proposals()
    assert c.get("graph_proposals", item["id"])["status"] == "expired"


def test_profile_only_replay_mismatch(tmp_path):
    from lounge.runner import handle
    import pytest

    c = Core(tmp_path / "db")
    seed(c)
    (tmp_path / "AGENTS.md").write_text("unrecorded")
    with pytest.raises(ValueError, match="cassette miss"):
        handle(c, json.loads((ROOT / "fixtures/meeting.json").read_text()), "replay")
    assert not c.q("SELECT 1 FROM receipts")


def test_morning_publication_once(tmp_path, monkeypatch):
    from lounge.graph.improve import proposal_patch
    from lounge.service import cycle

    c = Core(tmp_path / "db")
    seed(c)
    sim = dict(
        changed=[],
        metrics_before={"rejection": 3},
        metrics_after={"rejection": 0},
        quality_dev_before=1,
        quality_dev_after=0.9,
    )
    p = dict(
        flow_id="meeting",
        patch=proposal_patch(c.active_graph("meeting")),
        title="memo",
        simulation=sim,
    )
    assert c.create_proposal(p)["status"] == "discarded"
    sim["quality_dev_after"] = 1
    pending = c.create_proposal(p, defer=True)
    assert not c.q("SELECT 1 FROM bridge_queue WHERE kind='proposal'")
    monkeypatch.setattr(
        c, "rhythm_due", lambda now: [dict(name="morning_brief", ts="08:00")]
    )
    for _ in range(2):
        cycle(c, "replay")
    assert [
        r[0]
        for r in c.q(
            "SELECT json_extract(body_json,'$.proposal_id') FROM bridge_queue WHERE kind='proposal'"
        )
    ] == [pending["id"]]
