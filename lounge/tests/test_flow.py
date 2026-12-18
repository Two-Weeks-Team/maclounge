import json

import pytest
from cottage.core import Core, stamp
from lounge import trajectory
from lounge.paths import ROOT


@pytest.mark.parametrize("backend", ["ref", "rust"])
@pytest.mark.parametrize("choice", ["approve", "edit", "reject", "cancel", "expired"])
def test_meeting(tmp_path, backend, choice):
    from lounge.executor import tick
    from lounge.runner import handle, resolve, seed

    c = Core(tmp_path / "db", backend)
    seed(c)
    event = json.loads((ROOT / "fixtures/meeting.json").read_text())
    e = handle(c, event, "replay")
    trace = c.trace(e["id"])
    assert trace["verdicts"][0]["decision"] == "act"
    assert trajectory.names(trace["tools"])[:5] == [
        "read_prior_state",
        "read_calendar",
        "read_mail",
        "submit_verdict",
        "write_draft",
    ]
    assert "시안" in (tmp_path / trace["drafts"][0]["path"][1:]).read_text()
    (r,) = trace["approval_requests"]
    assert not trace["receipts"] and not tick(c, stamp(days=2))
    if choice == "expired":
        c.q("UPDATE approval_requests SET data=json_set(data,'$.expires_at','2000')")
    if choice == "edit":
        resolve(c, r, "edit", edited_args=dict(r["args"], subject="편집"))
        r = c.trace(e["id"])["approval_requests"][-1]
        assert not tick(c, stamp(days=2))
    got = resolve(c, r, "reject" if choice == "reject" else "approve")
    if choice == "cancel":
        c.cancel(r["id"])
    assert not tick(c, just_before(got) if "undo_until" in got else stamp(seconds=9))
    executed = tick(c, stamp(seconds=11))
    if choice in ("approve", "edit"):
        assert len(executed) == 1 and executed[0]["state"] == "done"
        if choice == "edit":
            assert "편집" in next((tmp_path / "mock").glob("*")).read_text()
    else:
        assert not executed
    assert not tick(c, stamp(days=1))
    handle(c, event, "replay")
    trace = c.trace(e["id"])
    assert len(trace["approval_requests"]) == 1 + (choice == "edit")
    assert trace["silence_receipts"][-1]["reason_code"] == "duplicate"
    assert trace["node_runs"][-1]["outcome"] == "ok"


def just_before(receipt):
    """A second before the receipt's own undo deadline, whatever time it took to get here."""
    from datetime import datetime, timedelta

    end = datetime.fromisoformat(receipt["undo_until"].replace("Z", "+00:00"))
    return stamp(end - timedelta(seconds=1))


def test_r01_checks_its_undo_window_however_slow_the_approval_returns(
    tmp_path, monkeypatch
):
    import time

    from lounge import scenes

    real = scenes.resolve

    def slow(*args, **kw):
        out = real(*args, **kw)
        time.sleep(1.15)
        return out

    monkeypatch.setattr(scenes, "resolve", slow)
    _, checks = scenes.r01(tmp_path / "case")
    assert all(checks.values()), checks


@pytest.mark.parametrize("backend", ["ref", "rust"])
@pytest.mark.parametrize(
    "reads, body, proposed",
    [
        # Only the calendar was read and the mail says the meeting took place: not a follow-up.
        (["read_calendar"], "안녕하세요. 오늘 회의를 마쳤습니다. 감사합니다.", False),
        # The agreement was read, but the mail still leaves it out.
        (
            ["read_calendar", "read_mail"],
            "안녕하세요. 오늘 회의를 마쳤습니다. 감사합니다.",
            False,
        ),
        # Control: what was agreed, from the record that says so.
        (
            ["read_calendar", "read_mail"],
            "안녕하세요. 오늘 논의한 시안을 내일 공유하겠습니다. 감사합니다.",
            True,
        ),
    ],
)
def test_a_meeting_follow_up_carries_what_was_agreed(
    tmp_path, monkeypatch, backend, reads, body, proposed
):
    from lounge import agent
    from lounge.runner import handle, seed

    act = dict(
        decision="act",
        reason_code="eligible_due_soon",
        rationale="회의 후속",
        evidence_ids=["$source"],
    )
    steps = (
        [["read_prior_state", {}]]
        + [[name, {}] for name in reads]
        + [
            ["submit_verdict", act],
            ["write_draft", dict(kind="email", content=body)],
            [
                "send_email",
                dict(
                    to="min@example.invalid",
                    subject="시안 검토",
                    body=body,
                    evidence_ids=["$source"],
                ),
            ],
        ]
    )
    monkeypatch.setattr(agent, "lookup", lambda *a, **kw: steps)
    c = Core(tmp_path / "db", backend)
    seed(c)
    event = json.loads((ROOT / "fixtures/meeting.json").read_text())
    e = handle(c, event, "replay")
    t = c.trace(e["id"])
    assert bool(t["drafts"]) == proposed
    assert bool(t["approval_requests"]) == proposed
    assert not t["receipts"]


AGREED = "민준 님이 12월 18일까지 제안서를 고객에게 보내기로 했습니다."


@pytest.mark.parametrize("backend", ["ref", "rust"])
@pytest.mark.parametrize(
    "mail, body, proposed",
    [
        # The same work said another way is a follow-up.
        (
            AGREED,
            "안녕하세요. 제안서는 민준 님이 12월 18일까지 보내 드리겠습니다. 감사합니다.",
            True,
        ),
        # Who does it is left out.
        (
            AGREED,
            "안녕하세요. 12월 18일까지 제안서를 보내 드리겠습니다. 감사합니다.",
            False,
        ),
        # Other work than what was agreed.
        (
            AGREED,
            "안녕하세요. 민준 님이 12월 18일까지 견적서를 보내 드리겠습니다. 감사합니다.",
            False,
        ),
        # A date and a word of work, but no agreed work.
        (AGREED, "안녕하세요. 12월 18일 회의를 완료했습니다. 감사합니다.", False),
        # Corrected in the same record: the earlier date is not the one to send, the newer one is.
        (
            AGREED
            + " 정정합니다. 민준 님이 12월 20일까지 제안서를 고객에게 보내기로 했습니다.",
            "안녕하세요. 제안서는 민준 님이 12월 18일까지 보내 드리겠습니다. 감사합니다.",
            False,
        ),
        (
            AGREED
            + " 정정합니다. 민준 님이 12월 20일까지 제안서를 고객에게 보내기로 했습니다.",
            "안녕하세요. 제안서는 민준 님이 12월 20일까지 보내 드리겠습니다. 감사합니다.",
            True,
        ),
        # A day named by when it falls, moved.
        (
            "시안은 내일 공유하기로 했습니다.",
            "안녕하세요. 시안은 모레 공유하겠습니다. 감사합니다.",
            False,
        ),
        # Two pieces of work: both as agreed, or with their dates swapped.
        (
            AGREED + " 서연 님이 12월 22일까지 견적서를 보내기로 했습니다.",
            "안녕하세요. 민준 님이 12월 18일까지 제안서를 보내고, 서연 님이 12월 22일까지 견적서를 보내 드리겠습니다.",
            True,
        ),
        (
            AGREED + " 서연 님이 12월 22일까지 견적서를 보내기로 했습니다.",
            "안녕하세요. 민준 님이 12월 22일까지 제안서를 보내고, 서연 님이 12월 18일까지 견적서를 보내 드리겠습니다.",
            False,
        ),
        # The agreed work said as not to be done.
        (
            AGREED,
            "안녕하세요. 민준 님이 12월 18일까지 제안서를 보내지 않기로 했습니다.",
            False,
        ),
        # A correction that gives only the new date, for the one item it can mean.
        (
            AGREED + " 정정합니다. 기한은 12월 21일입니다.",
            "안녕하세요. 제안서는 민준 님이 12월 18일까지 보내 드리겠습니다. 감사합니다.",
            False,
        ),
        (
            AGREED + " 정정합니다. 기한은 12월 21일입니다.",
            "안녕하세요. 제안서는 민준 님이 12월 21일까지 보내 드리겠습니다. 감사합니다.",
            True,
        ),
        # The same correction with two pieces of work: which one moved is not known, so the mail waits.
        (
            AGREED
            + " 서연 님이 12월 22일까지 견적서를 보내기로 했습니다. 정정합니다. 기한은 12월 21일입니다.",
            "안녕하세요. 제안서는 민준 님이 12월 18일까지 보내 드리겠습니다. 감사합니다.",
            False,
        ),
        # One of two pieces of work taken back: the other still stands.
        (
            AGREED
            + " 서연 님이 12월 22일까지 견적서를 보내기로 했습니다. 견적서 전달은 취소됐습니다.",
            "안녕하세요. 제안서는 민준 님이 12월 18일까지 보내 드리겠습니다. 감사합니다.",
            True,
        ),
        # One person, two pieces of work: both stand, and taking one back leaves the other.
        (
            AGREED + " 민준 님이 12월 22일까지 견적서를 보내기로 했습니다.",
            "안녕하세요. 민준 님이 12월 18일까지 제안서를 보내고, 민준 님이 12월 22일까지 견적서를 보내 드리겠습니다.",
            True,
        ),
        (
            AGREED
            + " 민준 님이 12월 22일까지 견적서를 보내기로 했습니다. 견적서 전달은 취소됐습니다.",
            "안녕하세요. 제안서는 민준 님이 12월 18일까지 보내 드리겠습니다. 감사합니다.",
            True,
        ),
        # Work or a completion the records never mention.
        (
            AGREED,
            "안녕하세요. 민준 님이 12월 18일까지 제안서를 보내고, 계약서도 함께 제출하겠습니다.",
            False,
        ),
        (
            AGREED,
            "안녕하세요. 민준 님이 12월 18일까지 제안서를 보냅니다. 계약서 제출도 완료했습니다.",
            False,
        ),
        # The agreement itself said as cancelled or as not to be done.
        (
            AGREED,
            "안녕하세요. 민준 님이 12월 18일까지 제안서를 보내기로 한 약속은 취소됐습니다.",
            False,
        ),
        (AGREED, "안녕하세요. 민준 님이 12월 18일까지 제안서를 안 보냅니다.", False),
        # The same thing given to someone else by a correction.
        (
            AGREED
            + " 정정합니다. 서연 님이 12월 18일까지 제안서를 고객에게 보내기로 했습니다.",
            "안녕하세요. 제안서는 민준 님이 12월 18일까지 보내 드리겠습니다. 감사합니다.",
            False,
        ),
        # The promise turned into work already done, in its own sentence or after it.
        (AGREED, "안녕하세요. 민준 님이 12월 18일까지 제안서를 보냈습니다.", False),
        (
            AGREED,
            "안녕하세요. 민준 님이 12월 18일까지 제안서를 보내겠습니다. 이미 전달 완료했습니다.",
            False,
        ),
        # Another piece of work's person or thing joined to this one, in either order.
        (
            AGREED + " 서연 님이 12월 22일까지 견적서를 보내기로 했습니다.",
            "안녕하세요. 민준 님과 서연 님이 12월 18일까지 제안서를 보내 드리겠습니다.",
            False,
        ),
        (
            AGREED + " 서연 님이 12월 22일까지 견적서를 보내기로 했습니다.",
            "안녕하세요. 민준 님이 12월 18일까지 제안서와 견적서를 보내 드리겠습니다.",
            False,
        ),
        (
            AGREED + " 서연 님이 12월 22일까지 견적서를 보내기로 했습니다.",
            "안녕하세요. 민준 님이 12월 18일까지 견적서와 제안서를 보내 드리겠습니다.",
            False,
        ),
        # The records say the work is done, or no longer to be done: nothing is open to follow up on.
        (
            "민준 님이 12월 18일까지 제안서를 고객에게 보냈습니다.",
            "안녕하세요. 제안서는 민준 님이 12월 18일까지 보내 드리겠습니다.",
            False,
        ),
        (
            AGREED + " 정정합니다. 민준 님이 12월 18일까지 제안서를 보내지 않습니다.",
            "안녕하세요. 제안서는 민준 님이 12월 18일까지 보내 드리겠습니다.",
            False,
        ),
        # Taken back, then agreed again: the new agreement stands.
        (
            AGREED
            + " 제안서 전달은 취소합니다. 다시 민준 님이 12월 18일까지 제안서를 보내기로 했습니다.",
            "안녕하세요. 제안서는 민준 님이 12월 18일까지 보내 드리겠습니다.",
            True,
        ),
        # Sent already, said after the promise it was to keep.
        (AGREED, "안녕하세요. 민준 님이 보내기로 한 제안서를 이미 보냈습니다.", False),
        # "That agreement is cancelled", with one agreement made.
        (
            AGREED + " 방금 합의는 취소합니다.",
            "안녕하세요. 제안서는 민준 님이 12월 18일까지 보내 드리겠습니다.",
            False,
        ),
        # Taken back later in the meeting's record: nothing is left to follow up on.
        (
            AGREED + " 제안서는 보내지 않기로 했습니다.",
            "안녕하세요. 제안서는 민준 님이 12월 18일까지 보내 드리겠습니다. 감사합니다.",
            False,
        ),
    ],
)
def test_a_meeting_follow_up_names_the_agreed_work_as_it_stands(
    tmp_path, monkeypatch, backend, mail, body, proposed
):
    from lounge import agent
    from lounge.runner import handle, seed

    act = dict(
        decision="act",
        reason_code="eligible_due_soon",
        rationale="회의 후속",
        evidence_ids=["$source"],
    )
    steps = [
        ["read_prior_state", {}],
        ["read_calendar", {}],
        ["read_mail", {}],
        ["submit_verdict", act],
        ["write_draft", dict(kind="email", content=body)],
        [
            "send_email",
            dict(
                to="min@example.invalid",
                subject="제안서",
                body=body,
                evidence_ids=["$source"],
            ),
        ],
    ]
    monkeypatch.setattr(agent, "lookup", lambda *a, **kw: steps)
    c = Core(tmp_path / "db", backend)
    seed(c)
    event = json.loads((ROOT / "fixtures/meeting.json").read_text())
    event["payload"].update(read_mail=mail, read_calendar="제안 회의가 끝났습니다.")
    t = c.trace(handle(c, event, "replay")["id"])
    assert bool(t["approval_requests"]) == proposed
    assert not t["receipts"]


CAL = "12월 16일 오후 2시에 도서관 도록 인쇄 회의를 마쳤습니다."
QUOTE = "유나 담당자가 12월 27일까지 인쇄 견적서를 전달하기로 했습니다."


def follow_up(tmp_path, monkeypatch, backend, body, verdicts):
    from lounge import agent
    from lounge.executor import tick
    from lounge.runner import handle, seed
    from lounge.scenes import outbox

    steps = [["read_prior_state", {}], ["read_calendar", {}], ["read_mail", {}]]
    steps += [["submit_verdict", v] for v in verdicts]
    steps += [
        ["write_draft", dict(kind="email", content=body)],
        [
            "send_email",
            dict(
                to="min@example.invalid",
                subject="견적",
                body=body,
                evidence_ids=["$source"],
            ),
        ],
    ]
    monkeypatch.setattr(agent, "lookup", lambda *a, **kw: steps)
    c = Core(tmp_path / "db", backend)
    seed(c)
    event = json.loads((ROOT / "fixtures/meeting.json").read_text())
    event["payload"].update(read_mail="회의 합의입니다. " + QUOTE, read_calendar=CAL)
    t = c.trace(handle(c, event, "replay")["id"])
    assert not t["receipts"] and not tick(c, stamp(days=2)) and not outbox(c)
    return t


def deadline(value="12월 27일"):
    return dict(
        decision="act",
        reason_code="eligible_due_soon",
        rationale="회의 후속",
        claims=[
            dict(
                kind="deadline",
                quote=QUOTE,
                evidence_id="e3",
                value=value,
                polarity="positive",
            )
        ],
        evidence_ids=["$source"],
    )


@pytest.mark.parametrize("backend", ["ref", "rust"])
@pytest.mark.parametrize(
    "body,proposed",
    [
        (CAL + " " + QUOTE, True),
        (QUOTE, True),
        # The deadline's date given to the meeting: the date is in the records, but for other work.
        (CAL.replace("16일", "27일") + " " + QUOTE, False),
        (CAL + " " + QUOTE.replace("27일", "16일"), False),
        (CAL.replace("16일", "18일") + " " + QUOTE, False),
    ],
)
def test_a_follow_up_keeps_each_date_with_what_it_belongs_to(
    tmp_path, monkeypatch, backend, body, proposed
):
    t = follow_up(tmp_path, monkeypatch, backend, body, [deadline()])
    assert bool(t["approval_requests"]) == proposed
    if proposed:
        assert t["approval_requests"][0]["args"]["body"] == body


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_claim_written_with_more_than_its_quote_says_is_sent_back_once(
    tmp_path, monkeypatch, backend
):
    """A value with a time its quote does not give is refused with the reason, and the model may submit again. The
    corrected verdict stands; a second miss is recorded as it is and holds."""
    body = CAL + " " + QUOTE
    fixed = follow_up(
        tmp_path / "a",
        monkeypatch,
        backend,
        body,
        [deadline("12월 27일 오후 2시"), deadline()],
    )
    assert [v["decision"] for v in fixed["verdicts"]] == ["act"]
    assert fixed["approval_requests"]
    refused = [
        x
        for x in fixed["tools"]
        if x["name"] == "submit_verdict" and x["phase"] == "return"
    ]
    assert [x.get("status") for x in refused] == ["error", "success"]
    again = follow_up(
        tmp_path / "b",
        monkeypatch,
        backend,
        body,
        [deadline("12월 27일 오후 2시"), deadline("12월 27일 오후 2시")],
    )
    assert [(v["decision"], v["claim_problems"]) for v in again["verdicts"]] == [
        ("hold", ["value not in quote"])
    ]
    assert not again["approval_requests"]
