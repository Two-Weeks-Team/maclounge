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
    assert len(json.loads(run("graph", "list"))) == 3
    assert json.loads(run("graph", "rollback", "meeting", "--to", "1"))["version"] == 2
    assert json.loads(run("doctor"))["backend"] in ("rust", "ref")
