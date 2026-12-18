"""A changed commitment replaces the pending action; a repeat never runs anything twice."""

import json
import time

import pytest
from cottage import core
from cottage.core import Core, stamp
from lounge.executor import tick
from lounge.paths import ROOT

BACKENDS = ["ref"] + (["rust"] if core._core else [])


@pytest.fixture(params=BACKENDS)
def c(request, tmp_path):
    return Core(tmp_path / "lounge.db", request.param)


def meeting(version, day, **extra):
    e = json.loads((ROOT / "fixtures/meeting.json").read_text())
    e["payload"].update(
        dict(
            source_account="google:work",
            occurrence="slot1",
            source_version=version,
            read_mail=f"12월 {day}일 전달",
        )
        | extra
    )
    return e


def mail(message, text, **extra):
    payload = dict(
        source_account="gmail:work", thread_id="t1", message_id=message, text=text
    )
    payload["from"] = "min@example.invalid"
    payload.update(extra)
    return dict(
        source="mail", kind="mail_received", subject="시안 일정", payload=payload
    )


def propose(c, e, body):
    ev = c.add_evidence(dict(event_id=e["id"], source_ref="mail", excerpt=body))
    v = c.record_verdict(
        dict(event_id=e["id"], decision="act", evidence_ids=[ev["id"]])
    )
    return c.request_approval(
        dict(
            verdict_id=v["id"],
            tool="send_email",
            evidence_ids=v["evidence_ids"],
            args=dict(to="min@example.invalid", subject="시안", body=body),
        )
    )


def approve(c, r):
    return c.decide(
        dict(request_id=r["id"], type="approve", device="cli", digest=r["digest"])
    )


def run(c):
    # Both ticks fall after the 10 second undo window.
    tick(c, stamp(seconds=11))
    tick(c, stamp(seconds=12))
    return sorted(
        json.loads(f.read_text())["args"]["body"]
        for f in (c.home / "mock").glob("*.json")
    )


def open_requests(c):
    return [
        r
        for (r,) in c.q(
            "SELECT a.id FROM approval_requests a LEFT JOIN approval_decisions d ON d.id=a.id WHERE d.id IS NULL"
        )
    ]


def asks(c):
    return [v for v in c.data("SELECT data FROM verdicts") if v["decision"] == "ask"]


def test_revision_before_approval_blocks_the_old_request(c):
    _, first = c.ingest(meeting(1, 17))
    old = propose(c, first, "12월 17일 전달")
    kind, second = c.ingest(meeting(2, 18))
    assert kind == "New" and second["revision"] == dict(
        object_key=second["revision"]["object_key"], revision=2, verdict="revised"
    )
    assert open_requests(c) == []
    with pytest.raises(ValueError):
        approve(c, old)
    assert run(c) == []
    # Only the new revision can be approved, and it runs once.
    approve(c, propose(c, second, "12월 18일 전달"))
    assert run(c) == ["12월 18일 전달"]


@pytest.mark.parametrize("delay", [0, 9])
def test_revision_inside_the_undo_window_blocks_the_run(c, delay):
    _, first = c.ingest(meeting(1, 17))
    rec = approve(c, propose(c, first, "12월 17일 전달"))
    time.sleep(delay)
    assert stamp() < rec["undo_until"]
    c.ingest(meeting(2, 18))
    assert [r["state"] for r in c.data("SELECT data FROM receipts")] == ["blocked"]
    assert run(c) == []


def test_events_keep_the_published_contract(c):
    import jsonschema

    schema = json.loads((ROOT / "schemas/event.json").read_text())
    _, first = c.ingest(meeting(1, 17))
    _, second = c.ingest(meeting(2, 18))
    _, unclear = c.ingest(meeting(2, 19))
    for e in (first, second, unclear, c.get("events", second["id"])):
        jsonschema.validate(e, schema)
    with pytest.raises(jsonschema.ValidationError):
        jsonschema.validate(
            dict(second, revision=dict(second["revision"], verdict="unchanged")), schema
        )


def test_controls(c):
    _, first = c.ingest(meeting(1, 17))
    rec = approve(c, propose(c, first, "12월 17일 전달"))
    # The same item again, and an older copy, keep the approval and add nothing.
    assert c.ingest(meeting(1, 17))[0] == "Duplicate"
    assert c.ingest(meeting(0, 16))[0] == "Duplicate"
    assert (
        c.ingest(meeting(1, 17, read_calendar="시안 검토  ·  참여자 민, 진"))[0]
        == "Duplicate"
    )
    assert [r["state"] for r in c.data("SELECT data FROM receipts")] == ["pending_undo"]
    assert run(c) == ["12월 17일 전달"]
    assert run(c) == ["12월 17일 전달"]
    assert rec["state"] == "pending_undo"


def test_direct_cancel_stays_cancelled(c):
    _, first = c.ingest(meeting(1, 17))
    r = propose(c, first, "12월 17일 전달")
    approve(c, r)
    c.cancel(r["id"])
    assert run(c) == []
    assert c.ingest(meeting(1, 17))[0] == "Duplicate"
    assert run(c) == []


def test_same_version_with_other_facts_asks(c):
    _, first = c.ingest(meeting(3, 17))
    propose(c, first, "12월 17일 전달")
    kind, e = c.ingest(meeting(3, 18))
    assert kind == "New" and e["revision"]["verdict"] == "ambiguous"
    assert open_requests(c) == [] and len(asks(c)) == 1
    assert c.q("SELECT processed FROM events WHERE id=?", e["id"]) in ([(1,)], [[1]])
    # The Mac and phone key cards by id; the question card must carry one.
    (card,) = [b["body"] for b in c.next_bridge(0, 1000) if b["type"] == "card"]
    assert card["id"] == e["id"] and card["question"]


def test_back_to_the_first_text_is_a_new_revision(c):
    revisions = [c.ingest(meeting(None, day)) for day in (17, 18, 17)]
    assert [k for k, _ in revisions] == ["New", "New", "New"]
    assert [e["revision"]["revision"] for _, e in revisions] == [1, 2, 3]


def test_other_occurrence_and_account_stay_apart(c):
    _, first = c.ingest(meeting(1, 17))
    propose(c, first, "12월 17일 전달")
    other = meeting(1, 18)
    other["payload"]["occurrence"] = "slot2"
    assert c.ingest(other)[1]["revision"]["revision"] == 1
    other = meeting(1, 18)
    other["payload"]["source_account"] = "google:home"
    assert c.ingest(other)[1]["revision"]["revision"] == 1
    assert len(open_requests(c)) == 1


def test_reading_flow_lets_a_newer_revision_through(c):
    from lounge.graph.nodes import local_step

    node = dict(id="seen", type="dedupe", params=dict(key="event.url", window="24h"))

    def step(e):
        s = dict(event=e, flow="reading", version=1, run_id=core.uid())
        return local_step(c, node, s).get("stop", False)

    posting = dict(
        source="feed", kind="posting", subject="공고", url="https://example.org/a"
    )
    _, first = c.ingest(dict(posting, payload=dict(text="마감 17일")))
    _, second = c.ingest(dict(posting, payload=dict(text="마감 18일")))
    _, shared = c.ingest(
        dict(posting, source="paste", kind="user_share", payload=dict(text="마감 18일"))
    )
    assert second["revision"]["revision"] == 2
    assert [step(first), step(second), step(shared)] == [False, False, True]


def test_new_mail_in_the_same_thread_revises_the_commitment(c):
    _, m1 = c.ingest(mail("m1", "시안은 17일까지 드릴게요."))
    old = propose(c, m1, "17일에 드립니다")
    kind, m2 = c.ingest(
        mail(
            "m2",
            "죄송해요, 18일로 미뤄 주세요.",
            in_reply_to="m1",
            quoted="시안은 17일까지 드릴게요.",
        )
    )
    assert (
        kind == "New" and m2["revision"]["object_key"] == m1["revision"]["object_key"]
    )
    assert m2["revision"]["revision"] == 2
    assert open_requests(c) == []
    with pytest.raises(ValueError):
        approve(c, old)
    approve(c, propose(c, m2, "18일에 드립니다"))
    assert run(c) == ["18일에 드립니다"]
    links = c.q(
        "SELECT message_id,link_basis FROM commitment_links ORDER BY message_id"
    )
    assert [tuple(x) for x in links] == [("m2", "reply_ref")]


def test_same_subject_in_another_thread_is_not_merged(c):
    _, m1 = c.ingest(mail("m1", "시안은 17일까지 드릴게요."))
    propose(c, m1, "17일에 드립니다")
    _, other = c.ingest(mail("x9", "시안은 18일까지 드릴게요.", thread_id="t9"))
    assert other["revision"]["revision"] == 1
    assert len(open_requests(c)) == 1


def test_quote_only_change_is_not_a_revision(c):
    _, m1 = c.ingest(mail("m1", "시안은 17일까지 드릴게요."))
    propose(c, m1, "17일에 드립니다")
    kind, _ = c.ingest(
        mail(
            "m2",
            "시안은 17일까지 드릴게요.",
            in_reply_to="m1",
            quoted="예전 메일: 16일",
        )
    )
    assert kind == "Duplicate"
    assert len(open_requests(c)) == 1


def test_two_commitments_in_one_thread_ask_once(c):
    _, a = c.ingest(mail("m1", "시안은 17일까지 드릴게요."))
    _, b = c.ingest(mail("m2", "견적은 20일까지 드릴게요.", in_reply_to="m1"))
    propose(c, b, "20일에 드립니다")
    c.ingest(mail("n1", "다른 계약 건도 확인 부탁드려요.", thread_id="t2"))
    # m2 revised m1, so t1 holds one commitment with two messages. Link a second one by calendar.
    _, cal = c.ingest(meeting(1, 17))
    _, m3 = c.ingest(
        mail("m3", "회의 자료도 17일까지요.", calendar_uid="review", occurrence="slot1")
    )
    assert m3["revision"]["object_key"] == cal["revision"]["object_key"]
    propose(c, m3, "회의 자료 17일")
    assert len(open_requests(c)) == 2
    kind, m4 = c.ingest(mail("m4", "그럼 둘 다 다음 주로 미룰게요."))
    assert kind == "New" and m4["revision"]["verdict"] == "ambiguous"
    assert open_requests(c) == [] and len(asks(c)) == 1
    assert run(c) == []


def test_direct_reply_closes_without_a_new_action(c):
    _, m1 = c.ingest(mail("m1", "시안은 17일까지 드릴게요."))
    propose(c, m1, "17일에 드립니다")
    cards = len(c.next_bridge(0, 1000))
    kind, reply = c.ingest(
        mail("r1", "네, 17일에 보내드릴게요.", in_reply_to="m1", sent_by_owner=True)
    )
    assert kind == "New" and reply["revision"]["verdict"] == "resolved"
    assert open_requests(c) == [] and asks(c) == []
    new = c.next_bridge(0, 1000)[cards:]
    # The request closes and its task leaves the cat; nothing new is asked.
    assert [b["type"] for b in new] == ["decided", "cat_state"]
    assert new[1]["body"]["state"] == "sleep"
    assert run(c) == []


def test_reply_to_an_older_message_asks(c):
    c.ingest(mail("m1", "시안은 17일까지 드릴게요."))
    c.ingest(mail("m2", "18일로 바꿔 주세요.", in_reply_to="m1"))
    kind, reply = c.ingest(
        mail("r1", "네, 17일에 보내드릴게요.", in_reply_to="m1", sent_by_owner=True)
    )
    assert reply["revision"]["verdict"] == "ambiguous" and len(asks(c)) == 1


def cat(c, event):
    return [
        json.loads(b)["state"]
        for (b,) in c.q(
            "SELECT body_json FROM bridge_queue WHERE kind='cat_state' AND event=? ORDER BY seq",
            event,
        )
    ]


def test_a_request_closed_by_a_new_revision_lets_its_task_sleep(c):
    _, first = c.ingest(meeting(1, 17))
    propose(c, first, "12월 17일 전달")
    c.ingest(meeting(2, 18))
    assert cat(c, first["id"])[-1] == "sleep", "the old revision waits for nothing now"


def test_a_second_approval_of_the_same_work_settles_its_task(c):
    _, first = c.ingest(meeting(1, 17))
    # The same mail again from another thread: a second approval of the very same send.
    _, other = c.ingest(mail("m9", "12월 17일 전달 부탁드려요"))
    one = approve(c, propose(c, first, "12월 17일 전달"))
    two = approve(c, propose(c, other, "12월 17일 전달"))
    assert run(c) == ["12월 17일 전달"]
    states = {r["id"]: r["state"] for r in c.data("SELECT data FROM receipts")}
    assert sorted(states.values()) == ["blocked", "done"]
    blocked = one if states[one["id"]] == "blocked" else two
    ((event,),) = c.q("SELECT event FROM receipts WHERE id=?", blocked["id"])
    assert cat(c, event)[-1] == "sleep"


@pytest.mark.parametrize(
    "mail_account,calendar_account,linked",
    [
        ("gmail:work", "google:work", True),
        ("google:work", "google:work", True),
        ("outlook:work", "outlook:work", True),
        ("gmail:personal", "google:work", False),
        # Only Gmail and Google Calendar are known to be one account; any other pair is left alone.
        ("gmail:work", "outlook:work", False),
        ("outlook:work", "google:work", False),
        ("google:work", "gmail:work", False),
        # Accounts whose names begin alike, or carry colons, are told apart.
        ("gmail:work", "google:work:2", False),
        ("gmail:work:2", "google:work", False),
        ("gmail:a:b", "google:a:b", True),
        ("gmail:a", "google:a:b", False),
    ],
)
def test_mail_moves_only_its_own_accounts_calendar_event(
    c, mail_account, calendar_account, linked
):
    _, cal = c.ingest(meeting(1, 17, source_account=calendar_account))
    pending = propose(c, cal, "회의 17일")
    _, m = c.ingest(
        mail(
            "m9",
            "회의 자료는 18일까지요.",
            source_account=mail_account,
            calendar_uid="review",
            occurrence="slot1",
        )
    )
    assert (m["revision"]["object_key"] == cal["revision"]["object_key"]) is linked
    # Another account's mail leaves the calendar request waiting.
    assert (pending["id"] in open_requests(c)) is not linked


def test_an_account_and_uid_that_spell_the_same_key_stay_apart(c):
    # calendar:google:a:b:x/slot1 is both account google:a with UID b:x and account google:a:b with UID x.
    _, cal = c.ingest(meeting(1, 17, source_account="google:a", external_id="b:x"))
    _, m = c.ingest(
        mail(
            "m9",
            "자료는 18일까지요.",
            source_account="gmail:a:b",
            calendar_uid="x",
            occurrence="slot1",
        )
    )
    assert m["revision"]["object_key"] != cal["revision"]["object_key"]


class ModelEntered(Exception):
    pass


@pytest.fixture
def model(monkeypatch):
    """Counts every way into a model; entering one stops the run there."""
    from lounge import agent

    calls = []

    def entered(*args, **kw):
        calls.append(args)
        raise ModelEntered

    monkeypatch.setattr(agent, "lookup", entered)
    monkeypatch.setattr(agent, "live_model", entered)
    return calls


def cards(c, event):
    return c.q(
        "SELECT body_json FROM bridge_queue WHERE kind='card' AND event=?", event
    )


def handled(c, e, mode="live"):
    from lounge.runner import handle, seed

    seed(c)
    try:
        return handle(c, e, mode)
    except ModelEntered:
        return None


@pytest.mark.parametrize("mode", ["replay", "live"])
@pytest.mark.parametrize(
    "text",
    [
        "감사합니다.",
        "안녕하세요! 좋은 하루 보내세요 :)",
        "민지님, 고맙습니다~",
        "자료 공유드립니다.",
        "잘 받았습니다. 감사합니다.",
        "Thanks!",
    ],
)
def test_noop_skips_model(c, model, mode, text):
    from lounge import trajectory

    e = handled(c, mail("g1", text, thread_id="t-g"), mode)
    t = c.trace(e["id"])
    assert model == []
    assert [(v["decision"], v["reason_code"]) for v in t["verdicts"]] == [
        ("silent", "courtesy")
    ]
    assert not t["approval_requests"] and not cards(c, e["id"])
    (run,) = trajectory.runs(c, e["id"])
    assert run["calls"] == []


def test_thanks_in_the_thread_leaves_the_commitment_alone(c, model):
    _, m1 = c.ingest(mail("m1", "시안은 17일까지 드릴게요."))
    old = propose(c, m1, "17일에 드립니다")
    reply = handled(c, mail("m2", "감사합니다!", in_reply_to="m1"))
    # The same thread without a reply reference: no question which commitment it changes.
    handled(c, mail("m3", "좋은 하루 보내세요."))
    assert model == [] and open_requests(c) == [old["id"]] and not asks(c)
    assert reply["revision"]["object_key"] != m1["revision"]["object_key"]
    approve(c, old)
    assert run(c) == ["17일에 드립니다"]


def test_thanks_with_a_correction_is_a_change(c, model):
    _, m1 = c.ingest(mail("m1", "시안은 17일까지 드릴게요."))
    propose(c, m1, "17일에 드립니다")
    handled(c, mail("m2", "감사합니다. 마감은 18일로 정정합니다.", in_reply_to="m1"))
    assert len(model) == 1 and open_requests(c) == []
    (m2,) = [
        e
        for e in c.data("SELECT data FROM events")
        if e["payload"].get("message_id") == "m2"
    ]
    assert m2["revision"]["object_key"] == m1["revision"]["object_key"]
    assert m2["revision"]["revision"] == 2


@pytest.mark.parametrize(
    "text",
    [
        "안녕하세요. 내일까지 자료 부탁드립니다.",
        "감사합니다! 회의는 3시입니다.",
        "Thanks, can you send it by Friday?",
        "안녕하세요. 견적서 보내 주실 수 있나요",
    ],
)
def test_a_request_after_a_greeting_reaches_the_model(c, model, text):
    handled(c, mail("g2", text, thread_id="t-g"))
    assert len(model) == 1


def test_a_share_with_something_in_it_is_not_courtesy():
    from cottage.revisions import courtesy

    base = dict(source="mail", kind="mail_received", subject="자료")
    assert courtesy(dict(base, payload=dict(text="공유드립니다.")))
    assert not courtesy(
        dict(base, payload=dict(text="공유드립니다.", attachments=["a.pdf"]))
    )
    assert not courtesy(
        dict(base, url="https://example.org/a", payload=dict(text="공유합니다"))
    )
    assert not courtesy(
        dict(base, kind="calendar.ended", payload=dict(text="감사합니다"))
    )
