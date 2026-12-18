"""A reply proposed from a reading run: only the draft the checks passed reaches approval, an approved reply runs once
through the flow's own mail step, and a flow that cannot go on after an approval cancels the run instead of letting
it take effect later."""

import json
import shutil
from email import message_from_bytes

import pytest
from cottage.core import Core, canonical, sha, stamp, uid
from lounge import runner
from lounge.paths import ROOT
from lounge.runner import resolve, seed
from lounge.scenes import later, outbox
from lounge.service import cycle
import test_retrieval as base
from test_retrieval import claim, mail, submit

# The ledger on both backends and the scripted model of the retrieval tests.
c = base.c
plan = base.plan

DRAFT = "디자인 시안 마감은 12월 20일입니다."
OTHER = "디자인 견적서 제출은 12월 24일입니다."
ASKER = "planner@example.invalid"

# What the model wrote as its draft, and the body it then proposed. None: the step is left out.
CASES = {
    "as drafted": (DRAFT, DRAFT),
    "other work's date": ("디자인 시안 마감은 12월 24일입니다.", None),
    "dates swapped": (
        "디자인 시안은 12월 24일, 디자인 견적서는 12월 20일입니다.",
        None,
    ),
    "no date": ("확인 후 안내드리겠습니다.", None),
    "placeholder": (DRAFT + " [작성자 이름]", None),
    "body changed after the draft": (DRAFT, "디자인 시안 마감은 12월 24일입니다."),
    "no draft": (None, DRAFT),
}


def run(c, plan, written, proposed, cited=(DRAFT, OTHER)):
    for n, text in enumerate(cited):
        mail(c, f"m{n}", text, days=4 - n)
    e = mail(c, "ask", "디자인 시안 마감은 언제인가요?", **{"from": ASKER})
    c.q("UPDATE events SET processed=0 WHERE id=?", e["id"])

    def ids(a):
        return a.source() + [a.found(x) for x in cited]

    def claims(a):
        return [claim("deadline", x.split("은 ")[1][:-4], x, a.found(x)) for x in cited]

    steps = [
        ["read_prior_state", {}],
        ["read_source", {}],
        ["search_records", dict(kind="thread", question="디자인")],
        submit("act", ids, claims),
    ]
    if written is not None:
        steps.append(["write_draft", dict(kind="email", content=written)])
    if proposed is not None:
        steps.append(
            [
                "send_email",
                lambda a: dict(
                    subject="시안 기한", body=proposed, to=ASKER, evidence_ids=ids(a)
                ),
            ]
        )
    plan[:] = steps
    cycle(c, "replay")
    return c.trace(e["id"])


@pytest.mark.parametrize("case", CASES)
def test_only_the_checked_draft_reaches_approval(c, plan, case):
    t = run(c, plan, *CASES[case])
    (v,) = t["verdicts"]
    if case == "as drafted":
        (r,) = t["approval_requests"]
        assert r["args"] == dict(subject="시안 기한", body=DRAFT, to=ASKER)
        return
    assert not t["approval_requests"] and not t["receipts"]
    assert v["decision"] == "hold"


def test_a_date_only_other_work_states_is_not_the_answer(c, plan):
    """Only the 견적서 date was cited: a reply giving it as the 시안 deadline is not written."""
    t = run(c, plan, "디자인 시안 마감은 12월 24일입니다.", None, cited=(OTHER,))
    assert not t["drafts"] and not t["approval_requests"]


@pytest.mark.parametrize("choice", ["approve", "reject"])
def test_an_approved_reply_runs_once_through_the_mail_step(c, plan, choice):
    t = run(c, plan, DRAFT, DRAFT)
    (r,) = t["approval_requests"]
    resolve(c, r, choice)
    later(c, 60)
    later(c, 120)
    cycle(c, "replay")
    later(c, 180)
    sent = outbox(c)
    assert len(sent) == (choice == "approve")
    if sent:
        m = message_from_bytes(sent[0].read_bytes())
        assert m["To"] == ASKER and m.get_payload(decode=True).decode().strip() == DRAFT
        t = c.trace(r["event_id"] if "event_id" in r else t["verdicts"][0]["event_id"])
        assert any(
            n["node_id"] == "send" and n["outcome"] == "ok" for n in t["node_runs"]
        )
        assert not any(n["node_id"] == "calendar" for n in t["node_runs"])


def test_a_flow_that_cannot_go_on_after_approval_cancels_the_run(
    c, plan, monkeypatch, tmp_path
):
    """The approval is stored, then the flow fails: the scheduled run is cancelled at once, the devices are told, and
    neither a later tick nor a restart on a copy of the store sends anything or resumes the flow again."""
    t = run(c, plan, DRAFT, DRAFT)
    (r,) = t["approval_requests"]
    real = runner.resume

    def broken(c, r):
        raise ValueError("invalid")

    monkeypatch.setattr(runner, "resume", broken)
    resolve(c, r, "approve")
    (rec,) = c.data("SELECT data FROM receipts")
    assert rec["state"] == "cancelled"
    bridge = [
        b
        for b in c.trace(t["verdicts"][0]["event_id"])["bridge"]
        if b["type"] == "card"
    ]
    assert any("cancelled the scheduled action" in str(b["body"].get("question")) for b in bridge)
    monkeypatch.setattr(runner, "resume", real)
    copy = tmp_path / "copy"
    shutil.copytree(c.home, copy)
    for store in (c, Core(copy / "db", c.backend)):
        resumed = []
        monkeypatch.setattr(runner, "resume", lambda c, r: resumed.append(r))
        cycle(store, "replay")
        later(store, 60)
        assert not resumed and not outbox(store)
        assert [x["state"] for x in store.data("SELECT data FROM receipts")] == [
            "cancelled"
        ]


def test_a_flow_failing_after_its_undo_deadline_still_never_runs(c, plan):
    """The flow fails only after a slow step, past the run's undo deadline: the run has not started, so it is still
    stopped, and no tick afterwards sends anything."""
    t = run(c, plan, DRAFT, DRAFT)
    (r,) = t["approval_requests"]

    def slow_then_broken(c, r):
        (rec,) = c.data("SELECT data FROM receipts")
        rec["undo_until"] = stamp(seconds=-1)
        c.q("UPDATE receipts SET data=? WHERE id=?", canonical(rec), rec["id"])
        raise ValueError("invalid")

    real = runner.resume
    runner.resume = slow_then_broken
    try:
        resolve(c, r, "approve")
    finally:
        runner.resume = real
    later(c, 60)
    later(c, 120)
    assert not outbox(c)
    assert [x["state"] for x in c.data("SELECT data FROM receipts")] == ["cancelled"]


def earlier_reading():
    """The reading flow as 4806325 shipped it: both actions approved, every approval routed to the calendar step."""
    spec = json.loads((ROOT / "flows" / "reading.json").read_text())
    spec["nodes"] = [n for n in spec["nodes"] if n["id"] != "send"]
    spec["edges"] = [
        {k: v for k, v in e.items() if k != "when"}
        for e in spec["edges"]
        if e["to"] != "send" and e["from"] != "send"
    ]
    spec["policy"]["locked_nodes"] = ["ok", "calendar"]
    return spec


def store_version(c, spec, author):
    """A version as an earlier release stored it, without today's checks."""
    version = len(c.list_graph_versions("reading")) + 1
    c.q(
        "INSERT INTO graph_versions VALUES(?,?,?)",
        "reading",
        version,
        canonical(
            dict(
                flow_id="reading",
                version=version,
                parent=version - 1 or None,
                spec=spec,
                spec_hash=sha(canonical(spec)),
                author=author,
                proposal_id=None,
                reason="",
                created_at=stamp(),
            )
        ),
    )


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_an_unchanged_default_flow_follows_the_packaged_one(tmp_path, backend):
    c = Core(tmp_path / "db", backend)
    store_version(c, earlier_reading(), "seed")
    seed(c)
    seed(c)
    history = c.list_graph_versions("reading")
    assert [h["author"] for h in history] == ["seed", "seed"]
    assert history[0]["spec"] == earlier_reading()
    assert history[-1]["spec"] == json.loads(
        (ROOT / "flows" / "reading.json").read_text()
    )


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_flow_the_user_changed_is_kept(tmp_path, backend):
    c = Core(tmp_path / "db", backend)
    store_version(c, earlier_reading(), "seed")
    packaged = json.loads((ROOT / "flows" / "reading.json").read_text())
    store_version(c, dict(packaged, name="나만의 읽기"), "user")
    seed(c)
    assert [h["spec"]["name"] for h in c.list_graph_versions("reading")] == [
        "읽을거리",
        "나만의 읽기",
    ]


def test_a_flow_the_user_edited_under_the_earlier_release_keeps_working(c, plan):
    """A user edit of the earlier reading flow would stop every new event: it gains a mail step of its own, keeps
    its name and history, and a reply asked about after the upgrade reaches approval."""
    store_version(c, dict(earlier_reading(), name="나만의 읽기"), "user")
    seed(c)
    history = c.list_graph_versions("reading")
    assert [h["author"] for h in history][-2:] == ["user", "upgrade"]
    assert history[-1]["spec"]["name"] == "나만의 읽기"
    t = run(c, plan, DRAFT, DRAFT)
    (r,) = t["approval_requests"]
    resolve(c, r, "approve")
    later(c, 60)
    assert len(outbox(c)) == 1


def test_a_run_whose_flow_failed_before_the_upgrade_does_not_start(c, plan):
    """An earlier release stored the approval, then its flow failed at the calendar step and left the run waiting.
    Opened by this release, the run is closed instead of sent, and the devices are told."""
    t = run(c, plan, DRAFT, DRAFT)
    (r,) = t["approval_requests"]
    c.decide(dict(request_id=r["id"], digest=r["digest"], device="cli", type="approve"))
    v = t["verdicts"][0]
    c.record_node_run(
        dict(
            id=uid(),
            event_id=v["event_id"],
            flow_id="reading",
            version=1,
            run_id=v["run_id"],
            node_id="calendar",
            entered_at=stamp(),
            left_at=stamp(),
            ms=1,
            outcome="error",
        )
    )
    later(c, 60)
    assert not outbox(c)
    assert [x["state"] for x in c.data("SELECT data FROM receipts")] == ["failed"]


def test_an_approval_pending_on_the_earlier_flow_never_runs(c, plan):
    """An event that the earlier reading flow handled, approved after the upgrade: that flow cannot route a mail, so
    the approval cancels its run instead of sending it or putting it on the calendar."""
    t = run(c, plan, DRAFT, DRAFT)
    (r,) = t["approval_requests"]
    store_version(c, earlier_reading(), "seed")
    old = len(c.list_graph_versions("reading"))
    eid = t["verdicts"][0]["event_id"]
    c.q(
        "UPDATE events SET data=json_set(data,'$.graph_versions.reading',?) WHERE id=?",
        old,
        eid,
    )
    resolve(c, r, "approve")
    later(c, 60)
    later(c, 120)
    assert not outbox(c)
    assert [x["state"] for x in c.data("SELECT data FROM receipts")] == ["cancelled"]


def test_a_run_reads_its_earlier_handling_and_its_source_before_deciding(c, plan):
    """Whatever order the model asks in, the earlier handling is read first and the verdict waits for the source:
    the calls out of order are answered with what to do first and nothing else happens for them."""
    mail(c, "m0", DRAFT, days=4)
    e = mail(c, "ask", "디자인 시안 마감은 언제인가요?", **{"from": ASKER})
    c.q("UPDATE events SET processed=0 WHERE id=?", e["id"])

    def ids(a):
        return a.source() + [a.found(DRAFT)]

    verdict = submit(
        "act", ids, lambda a: [claim("deadline", "12월 20일", DRAFT, a.found(DRAFT))]
    )
    plan[:] = [
        ["read_file", dict(file_path="/skills/reading-triage/SKILL.md")],
        ["read_prior_state", {}],
        [
            "submit_verdict",
            dict(
                decision="act",
                reason_code="eligible_due_soon",
                rationale="시험",
                evidence_ids=[],
                claims=[],
            ),
        ],
        ["read_source", {}],
        ["search_records", dict(kind="thread", question="디자인")],
        verdict,
        ["write_draft", dict(kind="email", content=DRAFT)],
        [
            "send_email",
            lambda a: dict(
                subject="시안 기한", body=DRAFT, to=ASKER, evidence_ids=ids(a)
            ),
        ],
    ]
    cycle(c, "replay")
    t = c.trace(e["id"])
    answers = {}
    for x in t["tools"]:
        if x.get("status"):
            answers.setdefault(x["name"], []).append(x["status"])
    assert answers["read_file"] == ["denied"]
    assert answers["submit_verdict"][0] == "denied"
    (v,) = t["verdicts"]
    assert v["decision"] == "act" and len(t["approval_requests"]) == 1


def test_use_checked_draft_binds_the_exact_text_before_review(c, plan):
    t = run(c, plan, DRAFT, "use_checked_draft")
    (req,) = t["approval_requests"]
    assert req["args"] == dict(to=ASKER, subject="시안 기한", body=DRAFT)
    assert not t["receipts"]
    resolve(c, req, "reject")
    assert not c.trace(t["verdicts"][0]["event_id"])["receipts"]


def test_draft_reference_cannot_reuse_another_runs_email(c, plan):
    run(c, plan, DRAFT, None)
    t = run(c, plan, None, "use_checked_draft")
    assert not t["approval_requests"] and not t["receipts"]
