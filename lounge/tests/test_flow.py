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
