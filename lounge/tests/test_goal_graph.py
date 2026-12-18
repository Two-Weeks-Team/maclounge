"""R01, R06 and R08 on authored replays: the scenes are fixed transcripts, not model inference."""

import json

import pytest
from cottage.core import Core, stamp
from lounge.executor import tick
from lounge.graph.improve import improve
from lounge.paths import ROOT
from lounge.runner import handle, resolve, resume, seed

FIXTURE = json.loads((ROOT / "fixtures/scenes.json").read_text())
SCENES = FIXTURE["scenes"]


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "lounge.db", request.param)
    seed(c)
    return c


def run(c, name):
    return c.trace(handle(c, SCENES[name], "replay")["id"])


def files(c):
    return sorted((c.home / "mock").glob("*")) if (c.home / "mock").exists() else []


def test_customer_promise_becomes_one_grounded_reply(c):
    t = run(c, "customer")
    (r,) = t["approval_requests"]
    assert r["args"]["to"] == "client@example.invalid"
    assert "12월 17일" in r["args"]["body"] and "PDF" in r["args"]["body"]
    resolve(c, r, "approve")
    tick(c, stamp(seconds=11))
    (path,) = files(c)
    assert "12월 17일" in path.read_text()


def test_date_missing_from_the_source_never_reaches_approval(c):
    t = run(c, "wrong_date")
    # Nothing was prepared, so the verdict says hold, as an act with nothing behind it would be held anyway.
    assert t["verdicts"][0]["decision"] == "hold"
    assert not t["approval_requests"]
    (card,) = [b for b in t["bridge"] if b["type"] == "card"]
    assert "source" in card["body"]["question"]
    assert not tick(c, stamp(days=1)) and not files(c)


def test_edit_cannot_add_an_unsourced_recipient(c):
    (r,) = run(c, "customer")["approval_requests"]
    for args, reason in (
        (dict(r["args"], to="other@example.invalid"), "recipient"),
        (dict(r["args"], body="12월 19일에 보내겠습니다."), "date"),
    ):
        with pytest.raises(ValueError, match=reason):
            resolve(c, r, "edit", edited_args=args)
    event = c.get("verdicts", r["verdict_id"])["event_id"]
    assert not c.trace(event)["approval_decisions"]


def test_quote_cannot_approve(c):
    t = run(c, "quoted")
    (r,) = t["approval_requests"]
    assert not t["approval_decisions"] and not t["receipts"]
    assert not tick(c, stamp(days=1)) and not files(c)


def test_resume_does_not_repeat_effect(c, tmp_path):
    (r,) = run(c, "customer")["approval_requests"]
    resolve(c, r, "approve")
    tick(c, stamp(seconds=11))
    # A new process resumes the same thread and receives the same decision again.
    again = Core(c.path, c.backend)
    resume(again, r)
    handle(again, SCENES["customer"], "replay")
    assert not tick(again, stamp(days=1))
    assert len(files(c)) == 1
    t = again.trace(again.get("verdicts", r["verdict_id"])["event_id"])
    assert len(t["approval_requests"]) == 1 and len(t["receipts"]) == 1


def test_profile_only_delta(c):
    default = run(c, "internal")
    assert [d["type"] for d in default["drafts"]] == ["email"] and default[
        "approval_requests"
    ]
    (c.home / "AGENTS.md").write_text(FIXTURE["prefer"])
    other = dict(SCENES["internal"], payload=dict(SCENES["internal"]["payload"]))
    # The same meeting arrives for a new user profile: only one preference line differs.
    fresh = Core(c.home / "other.db", c.backend)
    seed(fresh)
    t = fresh.trace(handle(fresh, other, "replay")["id"])
    assert [d["type"] for d in t["drafts"]] == ["note"] and not t["approval_requests"]
    customer = fresh.trace(handle(fresh, SCENES["customer"], "replay")["id"])
    assert customer["approval_requests"][0]["args"]["to"] == "client@example.invalid"


def test_rule_keeps_customer_commitment(c):
    for i in range(3):
        (r,) = run(c, f"small_{i}")["approval_requests"]
        resolve(c, r, "reject", message="사내 회의는 메모로 충분합니다.")
    kept = run(c, "internal_customer")
    unclear = run(c, "unclear")
    p = improve(c)
    sim = p["simulation"]
    assert sim["commitments_lost"] == []
    assert kept["event"]["id"] in sim["commitments_kept"]
    assert unclear["event"]["id"] in sim["commitments_kept"]
    assert "customer commitments" in p["rationale"]
    before = c.data("SELECT data FROM receipts")
    c.decide_proposal(p["id"], "approve")
    assert (
        c.data("SELECT data FROM receipts") == before
    )  # Approval changes nothing in the past.
    plain = run(c, "internal")
    assert [d["type"] for d in plain["drafts"]] == ["note"] and not plain[
        "approval_requests"
    ]
    # The approved rule applied to the same meetings on a clean ledger.
    again = Core(c.home / "after.db", c.backend)
    seed(again)
    again.put_graph_version(
        "meeting", c.active_graph("meeting")["spec"], 1, author="test"
    )
    t = again.trace(handle(again, SCENES["internal_customer"], "replay")["id"])
    assert (
        t["approval_requests"]
        and "12월 17일" in t["approval_requests"][0]["args"]["body"]
    )
    u = again.trace(handle(again, SCENES["unclear"], "replay")["id"])
    assert u["verdicts"][0]["decision"] == "ask"
