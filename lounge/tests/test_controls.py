import json

from cottage.core import Core
from lounge.paths import ROOT
from lounge.runner import handle, seed


def test_controls(tmp_path):
    from lounge.controls import correct, forget, pref

    c = Core(tmp_path / "db")
    seed(c)
    event = handle(
        c, json.loads((ROOT / "fixtures/meeting.json").read_text()), "replay"
    )
    t = c.trace(event["id"])
    draft = tmp_path / t["drafts"][0]["path"][1:]
    p = correct(c, t["verdicts"][0]["id"], "silent", "일대일 회의는 메모만")
    profile = tmp_path / "AGENTS.md"
    assert not profile.exists() or "메모만" not in profile.read_text()
    pref(c, p["id"], "confirm")
    assert "메모만" in profile.read_text()
    forget(c, event["id"])
    assert not draft.exists() and "메모만" not in profile.read_text()
    for table in "events evidence receipts tools approval_requests checkpoints checkpoint_writes drafts preferences".split():
        assert c.q(f"select count(*) from {table}")[0][0] == 0


def test_rhythm(tmp_path):
    c = Core(tmp_path / "db")
    seed(c)
    c.q("UPDATE rhythms SET last='2026-12-10T00:00:00.000Z'")
    due = c.rhythm_due("2026-12-15T10:00:00.000Z")
    assert sorted(x["name"] for x in due) == [
        "day_report",
        "morning_brief",
        "nightly_improve",
        "nightly_prefs",
    ]
    assert not c.rhythm_due("2026-12-15T10:00:00.000Z")


def test_bad_edit_atomic(tmp_path):
    from cottage.core import canonical, uid
    from lounge.daemon import drain

    c = Core(tmp_path / "db")
    seed(c)
    e = handle(c, json.loads((ROOT / "fixtures/meeting.json").read_text()), "replay")
    r = c.trace(e["id"])["approval_requests"][0]
    c.q(
        "INSERT INTO inbox VALUES(?,?)",
        uid(),
        canonical(
            dict(
                type="approval_decision",
                body=dict(
                    type="edit",
                    device="mac",
                    request_id=r["id"],
                    digest=r["digest"],
                    edited_args={},
                ),
            )
        ),
    )
    drain(c)
    assert not c.wait_decision(r["id"]) and not c.trace(e["id"])["signals"]


def test_focus_gate(tmp_path):
    from lounge.service import cycle

    c = Core(tmp_path / "db")
    seed(c)
    for i in range(3):
        _, e = c.ingest(
            dict(
                source="mac_ax",
                kind="focus_summary",
                subject=str(i),
                payload={"items": [{"app": "Xcode", "seconds": 600}]},
            )
        )
        c.q("UPDATE events SET processed=1 WHERE id=?", e["id"])
    _, e = c.ingest(dict(source="feed", kind="posting", subject="news"))
    cycle(c, "live")
    t = c.trace(e["id"])
    assert t["verdicts"][0]["decision"] == "hold" and not t["approval_requests"]


def test_no_bypass(capsys, tmp_path):
    from lounge.graph.spec import validate, GraphError
    import pytest

    c = Core(tmp_path / "db")
    seed(c)
    spec = c.active_graph("meeting")["spec"]
    spec["edges"].append({"from": "notes", "to": "brief_card"})
    with pytest.raises(GraphError, match="unapproved_action"):
        validate(spec)


def test_forget_all_user_examples(tmp_path):
    from lounge.controls import forget

    c = Core(tmp_path / "db")
    seed(c)
    extra = tmp_path / "extra.jsonl"
    extra.write_text('{"name":"synthetic"}')
    forget(c)
    assert not extra.exists()
    assert c.active_graph("meeting")["version"] == 1
