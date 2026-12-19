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
    assert "2 items" in cards[0]["title"]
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


def deadline(c, text, message="d1", **extra):
    payload = dict(
        source_account="gmail:work", thread_id="t-d", message_id=message, text=text
    )
    payload.update(extra)
    return c.ingest(
        dict(source="mail", kind="mail_received", subject="제안서", payload=payload)
    )[1]


@pytest.fixture
def judge(monkeypatch):
    """A local model that reads the source and asks; it counts how often a model is built."""
    from lounge import agent
    from lounge.replay import ReplayChatModel

    built = []

    def model(*args, **kw):
        built.append(1)
        verdict = dict(
            decision="ask",
            reason_code="eligible_due_soon",
            rationale="곧 마감입니다.",
            evidence_ids=["$source"],
            question="지금 검토할까요?",
        )
        return ReplayChatModel(
            calls=[
                ["read_prior_state", {}],
                ["read_source", {}],
                ["submit_verdict", verdict],
            ]
        )

    monkeypatch.setattr(agent, "live_model", model)
    return built


def shown(c):
    sent = frames(c, 0)
    cards = [f["body"] for f in sent if f["type"] == "card"]
    cats = [
        f["body"] for f in sent if f["type"] == "cat_state" and "urgent" in f["body"]
    ]
    return cards, cats


def test_deadline_before_focus(c, judge):
    focus(c, 0)
    e = deadline(c, "30분 뒤 제안서 마감입니다. 검토해 주세요.")
    for _ in range(3):
        cycle(c, "live")
    (v,) = c.trace(e["id"])["verdicts"]
    cards, cats = shown(c)
    assert v["decision"] == "ask" and len(judge) == 1
    # One card and one cat state, the same key, both urgent; repeating the cycle adds nothing.
    assert [(x["verdict_id"], x["urgent"]) for x in cards] == [(v["id"], True)]
    assert [(x["verdict_id"], x["urgent"], x["state"]) for x in cats] == [
        (v["id"], True, "wait")
    ]
    again = Core(c.path, c.backend)
    for _ in range(3):
        cycle(again, "live")
    assert shown(c) == (cards, cats)


@pytest.mark.parametrize(
    "text",
    [
        "31분 뒤 제안서 마감입니다. 검토해 주세요.",
        "30분 뒤로 정한 제안서 마감은 취소되었습니다.",
        "이번 주 업무 참고 자료입니다.",
        "> 30분 뒤 제안서 마감입니다.\n지난 메일 참고만 하세요.",
        "18일 오후 3시 회의 자료입니다.",
    ],
)
def test_no_deadline_within_30_minutes_stays_held(c, judge, text):
    focus(c, 0)
    # A sender's own urgent flag counts for nothing.
    e = deadline(c, text, urgent=True)
    for _ in range(2):
        cycle(c, "live")
    assert [v["reason_code"] for v in c.trace(e["id"])["verdicts"]] == ["focus"]
    assert judge == [] and shown(c) == ([], [])


def test_the_user_can_turn_the_urgent_exception_off(c, judge):
    from lounge.sources import set_urgent

    set_urgent(c, False)
    focus(c, 0)
    e = deadline(c, "30분 뒤 제안서 마감입니다.")
    cycle(c, "live")
    assert [v["reason_code"] for v in c.trace(e["id"])["verdicts"]] == ["focus"]
    set_urgent(c, True)
    e = deadline(c, "20분 뒤 회의 시작입니다.", message="d2")
    cycle(c, "live")
    assert [v["decision"] for v in c.trace(e["id"])["verdicts"]] == ["ask"]


def test_urgent_window_bounds_and_time_zones():
    from datetime import datetime, timedelta, timezone

    from lounge.sources import urgent

    at = datetime(2026, 12, 16, 5, 40, tzinfo=timezone.utc)  # 14:40 in Seoul

    def left(text, now=at, tz=None):
        payload = dict(text=text) | (dict(tz=tz) if tz else {})
        return urgent(dict(ts=at.isoformat(), subject="", payload=payload), now)

    assert left("30분 뒤 마감입니다") == 1800
    assert (
        left("30분 뒤 마감입니다", at - timedelta(seconds=1)) is None
    )  # 1 second over
    assert (
        left("30분 뒤 마감입니다", at + timedelta(minutes=31)) is None
    )  # already past
    assert left("오후 3시 회의입니다") == 1200
    assert left("3시 회의입니다") == 1200
    assert left("15:10 마감") == 1800
    assert left("오후 3시 회의입니다", tz="America/New_York") is None
    assert left("2시간 뒤 마감입니다") is None
    assert left("1시간 15분 뒤 회의 시작입니다") is None
    assert left("1시간 반 뒤 마감입니다") is None
    assert left("25분 후 마감입니다") == 1500
    assert left("오전 12시 회의입니다") is None  # midnight, not noon
    noon = at - timedelta(hours=2, minutes=55)  # 11:45 in Seoul
    assert left("오후 12시 회의입니다") is None  # arrived 14:40, so noon is past
    early = dict(
        ts=noon.isoformat(), subject="", payload=dict(text="오후 12시 회의입니다")
    )
    assert urgent(early, noon) == 900
    assert urgent(dict(early, payload=dict(text="오전 12시 회의입니다")), noon) is None
    assert left("오늘 오후 3시 발표는 없던 일로 합니다") is None


def test_a_deadline_cancelled_before_it_ran_never_alerts(c, judge):
    focus(c, 0)
    old = deadline(c, "30분 뒤 제안서 마감입니다. 검토해 주세요.", message="m1")
    new = deadline(c, "제안서 마감은 취소되었습니다.", message="m2", in_reply_to="m1")
    for _ in range(3):
        cycle(c, "live")
    assert [v["reason_code"] for v in c.trace(old["id"])["verdicts"]] == ["superseded"]
    assert [v["reason_code"] for v in c.trace(new["id"])["verdicts"]] == ["focus"]
    assert judge == [] and shown(c) == ([], [])


@pytest.mark.parametrize("remaining", [0, 1])
def test_resolved_during_focus_is_not_brought_back(c, remaining):
    focus(c, 0)
    done = c.ingest(dict(source="feed", kind="posting", subject="Handled"))[1]
    if remaining:
        c.ingest(dict(source="feed", kind="posting", subject="Still open"))
    for _ in range(3):
        cycle(c, "live")
    held = c.trace(done["id"])["verdicts"][-1]
    c.record_verdict(
        dict(
            event_id=done["id"],
            decision="silent",
            reason_code="duplicate",
            rationale="Already handled",
            evidence_ids=held["evidence_ids"],
        )
    )
    c.q(
        "UPDATE events SET data=json_set(data,'$.ts',?) WHERE json_extract(data,'$.kind')='focus_summary'",
        stamp(minutes=-40),
    )
    cycle(c, "live")
    cycle(Core(c.path, c.backend), "live")
    cards = [f["body"] for f in frames(c, 0) if f["type"] == "card"]
    assert [card["one_line"] for card in cards] == ["Still open"] * remaining
    assert not c.q(
        "SELECT 1 FROM timers WHERE json_extract(data,'$.reason_code')='focus'"
    )



def test_a_deadline_moved_closer_during_focus_alerts_once_for_the_new_time(c, judge):
    focus(c, 0)
    old = deadline(c, "3시간 뒤 제안서 마감입니다. 검토해 주세요.", message="m1")
    for _ in range(2):
        cycle(c, "live")
    assert [v["reason_code"] for v in c.trace(old["id"])["verdicts"]] == ["focus"]
    assert judge == [] and shown(c) == ([], [])
    new = deadline(
        c, "마감이 앞당겨져 30분 뒤 제안서 마감입니다. 검토해 주세요.", message="m2", in_reply_to="m1"
    )
    for _ in range(3):
        cycle(c, "live")
    cycle(Core(c.path, c.backend), "live")
    (v,) = c.trace(new["id"])["verdicts"]
    cards, _ = shown(c)
    # The new time breaks through once; the earlier time is never shown.
    assert v["decision"] == "ask" and len(judge) == 1
    assert [(x["verdict_id"], x["urgent"]) for x in cards] == [(v["id"], True)]
    c.q(
        "UPDATE events SET data=json_set(data,'$.ts',?) WHERE json_extract(data,'$.kind')='focus_summary'",
        stamp(minutes=-40),
    )
    for _ in range(2):
        cycle(c, "live")
    summary = [f["body"] for f in frames(c, 0) if f["type"] == "card" and f["body"].get("held")]
    assert all(old["id"] not in s["held"] for s in summary)


def test_a_deadline_moved_later_during_focus_waits_for_the_summary_once(c, judge):
    focus(c, 0)
    old = deadline(c, "30분 뒤 제안서 마감입니다. 검토해 주세요.", message="m1")
    for _ in range(2):
        cycle(c, "live")
    first, _ = shown(c)
    assert len(first) == 1 and len(judge) == 1
    new = deadline(c, "제안서 마감이 내일 오후 6시로 연기되었습니다.", message="m2", in_reply_to="m1")
    for _ in range(3):
        cycle(c, "live")
    assert [v["reason_code"] for v in c.trace(new["id"])["verdicts"]] == ["focus"]
    # No second interruption for a later time.
    assert len(shown(c)[0]) == 1 and len(judge) == 1
    c.q(
        "UPDATE events SET data=json_set(data,'$.ts',?) WHERE json_extract(data,'$.kind')='focus_summary'",
        stamp(minutes=-40),
    )
    for core in (c, c, Core(c.path, c.backend)):
        cycle(core, "live")
    summary = [f["body"] for f in frames(c, 0) if f["type"] == "card" and f["body"].get("held")]
    assert [s["held"] for s in summary] == [[new["id"]]]
