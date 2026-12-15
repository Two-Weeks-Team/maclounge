"""R09: during focus nothing interrupts; afterwards one card lists what waited, once."""

import pytest
from cottage.core import Core, stamp
from lounge.runner import seed
from lounge.service import cycle


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "db", request.param)
    seed(c)
    return c


def focus(c, minutes):
    for i in range(3):
        _, e = c.ingest(
            dict(
                source="mac_ax",
                kind="focus_summary",
                subject=f"focus {minutes} {i}",
                payload={"items": [{"app": "Xcode", "seconds": 600}]},
            )
        )
        c.q("UPDATE events SET processed=1 WHERE id=?", e["id"])
    return e


def frames(c, after):
    return [f for f in c.next_bridge(after, 1000)]


def test_focus_holds_then_one_summary(c):
    focus(c, 0)
    a = c.ingest(dict(source="feed", kind="posting", subject="참고 자료 A"))[1]
    b = c.ingest(dict(source="mail", kind="mail_received", subject="참고 메일 B"))[1]
    for _ in range(4):
        cycle(c, "live")
    shown = frames(c, 0)
    for e in (a, b):
        t = c.trace(e["id"])
        assert [v["reason_code"] for v in t["verdicts"]] == ["focus"]
        assert not t["approval_requests"]
    # Nothing but the cat going to sleep while focused: no card and no approval.
    assert {f["type"] for f in shown} <= {
        "attention",
        "cat_state",
        "node_run",
        "version",
    }
    assert [f["body"] for f in shown if f["type"] == "attention"] == [
        dict(focused=True)
    ]
    assert {f["body"]["state"] for f in shown if f["type"] == "cat_state"} <= {
        "sleep",
        "work",
    }
    seq = shown[-1]["seq"]
    # Focus ends: the last summaries age out of the 31 minute window.
    c.q(
        "UPDATE events SET data=json_set(data,'$.ts',?) WHERE json_extract(data,'$.kind')='focus_summary'",
        stamp(minutes=-40),
    )
    for _ in range(3):
        cycle(c, "live")
    after = frames(c, seq)
    cards = [f["body"] for f in after if f["type"] == "card"]
    assert len(cards) == 1 and cards[0]["held"] == [a["id"], b["id"]]
    assert "2건" in cards[0]["title"]
    assert [f["body"] for f in after if f["type"] == "attention"] == [
        dict(focused=False)
    ]
    assert not c.q(
        "SELECT 1 FROM timers WHERE json_extract(data,'$.reason_code')='focus'"
    )


def test_restart_during_focus_does_not_repeat(c):
    focus(c, 0)
    c.ingest(dict(source="feed", kind="posting", subject="참고 자료"))
    cycle(c, "live")
    again = Core(c.path, c.backend)
    cycle(again, "live")
    kinds = [f["body"] for f in frames(c, 0) if f["type"] == "attention"]
    assert kinds == [dict(focused=True)] * 2  # A new process announces its view once.
    c.q(
        "UPDATE events SET data=json_set(data,'$.ts',?) WHERE json_extract(data,'$.kind')='focus_summary'",
        stamp(minutes=-40),
    )
    for core in (again, again, Core(c.path, c.backend)):
        cycle(core, "live")
    assert len([f for f in frames(c, 0) if f["type"] == "card"]) == 1
