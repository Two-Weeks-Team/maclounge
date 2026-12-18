"""R05-E: the wording of an approved draft changes before it runs.

The old approval and its scheduled run end at once and never run, resent or after a restart. A rejected revision has
no effect; the revision approved under its own digest runs once. Kept apart from R05, which corrects the source.
"""

import json
from email import message_from_bytes

import pytest
from cottage.core import Core, uid

from lounge.daemon import drain
from lounge.runner import amend, resolve
from lounge.scenes import ledger, outbox, run
from test_retrieval import plan  # noqa: F401  (a fixture, taken after the first approval)


def later(c, seconds=60):
    from lounge.scenes import later as tick

    return tick(c, seconds)


@pytest.fixture(params=["rust", "ref"])
def c(request, tmp_path):
    c = ledger(tmp_path / "r05e", backend=request.param)
    assert c.backend == request.param
    return c


def approved(c):
    (r,) = run(c, "promise_17")["approval_requests"]
    receipt = resolve(c, r, "approve")
    assert receipt["state"] == "pending_undo"
    return r, receipt


def edited(r):
    args = dict(r["args"])
    key = next(k for k in ("body", "content", "text") if k in args)
    args[key] = args[key] + "\n확인 부탁드립니다."
    return args


def test_an_approved_draft_changed_before_it_runs_never_runs_as_approved(c, tmp_path):
    r, receipt = approved(c)
    new = amend(c, r["id"], edited(r))
    assert new["digest"] != r["digest"]
    assert c.get("receipts", receipt["id"])["state"] == "cancelled"
    # The old approval sent again is refused, before and after a restart, and nothing runs.
    with pytest.raises(Exception):
        c.decide(
            dict(
                request_id=r["id"], digest=r["digest"], device="iphone", type="approve"
            )
        )
    later(c)
    again = Core(c.home / "lounge.db", c.backend)
    with pytest.raises(Exception):
        again.decide(
            dict(request_id=r["id"], digest=r["digest"], device="mac", type="approve")
        )
    later(again)
    assert outbox(again) == []
    # The revision turned down: still nothing.
    resolve(again, new, "reject")
    later(again)
    assert outbox(again) == []
    assert [
        x["state"]
        for x in again.trace(again.get("verdicts", r["verdict_id"])["event_id"])[
            "receipts"
        ]
    ] == ["cancelled"]


def test_the_revision_approved_under_its_own_digest_runs_once(c):
    r, receipt = approved(c)
    new = amend(c, r["id"], edited(r))
    # A decision carrying the old digest for the new request is refused.
    with pytest.raises(Exception):
        c.decide(
            dict(request_id=new["id"], digest=r["digest"], device="mac", type="approve")
        )
    done = resolve(c, new, "approve")
    later(c)
    later(c, 120)
    files = outbox(c)
    assert len(files) == 1
    sent = message_from_bytes(files[0].read_bytes()).get_payload(decode=True).decode()
    assert "확인 부탁드립니다" in sent
    assert c.get("receipts", done["id"])["state"] == "done"
    assert c.get("receipts", receipt["id"])["state"] == "cancelled"


def test_a_change_after_the_run_started_is_refused(c):
    r, receipt = approved(c)
    later(c)
    assert c.get("receipts", receipt["id"])["state"] == "done"
    with pytest.raises(Exception):
        amend(c, r["id"], edited(r))
    assert len(outbox(c)) == 1


def test_a_change_sent_from_the_mac_goes_through_the_host_inbox(c):
    r, receipt = approved(c)
    frame = dict(
        v=1,
        id=uid(),
        type="amend",
        body=dict(request_id=r["id"], args=edited(r)),
        ts=receipt["undo_until"],
    )
    c.q(
        "INSERT INTO inbox VALUES(?,?)",
        frame["id"],
        json.dumps(dict(frame, received_at=None)),
    )
    drain(c)
    assert c.get("receipts", receipt["id"])["state"] == "cancelled"
    pending = [
        x for x in c.data("SELECT data FROM approval_requests") if x["id"] != r["id"]
    ]
    assert len(pending) == 1 and pending[0]["digest"] != r["digest"]
    later(c)
    assert outbox(c) == []


@pytest.mark.parametrize(
    "field,update",
    [
        ("body", "이미 승인된 900만원으로 진행합니다."),
        ("subject", "900만원 승인 완료"),
        ("body", "승인된 900만원을 내일 오전 11시에 지급합니다."),
        ("body", "12월 30일 새 기한입니다."),
        ("to", "other@example.invalid"),
    ],
)
def test_a_change_its_evidence_does_not_carry_asks_nothing_and_runs_nothing(
    c, field, update
):
    r, receipt = approved(c)
    args = dict(r["args"], **{field: update})
    assert amend(c, r["id"], args) is None
    assert c.get("receipts", receipt["id"])["state"] == "cancelled"
    assert [x["id"] for x in c.data("SELECT data FROM approval_requests")] == [r["id"]]
    event = c.get("verdicts", r["verdict_id"])["event_id"]
    cards = [b["body"] for b in c.trace(event)["bridge"] if b["type"] == "card"]
    assert "previous action was cancelled" in cards[-1]["body"]
    # What the Mac and the iPhone show of the card says the old run was cancelled too.
    assert "previous action was cancelled" in cards[-1]["question"]
    later(c)
    assert outbox(c) == []


def test_an_effect_is_checked_again_right_before_it_runs(c):
    r, receipt = approved(c)
    # As if the stored arguments had changed after the approval: the run stops before any effect.
    req = c.get("approval_requests", r["id"])
    from lounge.executor import tick

    import lounge.runner as runner

    real = runner.unsupported
    runner.unsupported = lambda c, q: "date" if q["id"] == req["id"] else real(c, q)
    try:
        later(c)
    finally:
        runner.unsupported = real
    assert outbox(c) == []
    done = c.get("receipts", receipt["id"])
    assert done["state"] == "failed" and done["result"]["error"] == "unsupported"
    assert tick  # imported for the run above


@pytest.mark.parametrize("bump", [0, 1])
def test_a_provider_revision_with_the_same_fields_stops_the_older_scheduled_run(
    c, bump
):
    """The provider counts a newer version while the fields kept here look the same (the live source may differ): the
    run scheduled on the older version never happens and the latest is read again. The same version again is still a
    duplicate that calls nothing."""
    from lounge.scenes import SCENES

    r, receipt = approved(c)
    scene = SCENES["promise_17"]
    again = dict(scene, payload=dict(scene["payload"], source_version=1 + bump))
    status, e = c.ingest(again)
    state = c.get("receipts", receipt["id"])["state"]
    # A newer version waits to be read and judged again; the same version is closed as a duplicate.
    assert (status == "Duplicate") == (not bump)
    assert c.q("SELECT processed FROM events WHERE id=?", e["id"])[0][0] == (
        0 if bump else 1
    )
    later(c, 120)
    if bump:
        assert (
            state == "blocked"
            and c.get("receipts", receipt["id"])["state"] == "blocked"
        )
        assert outbox(c) == []
    else:
        assert state == "pending_undo"
        assert (
            c.get("receipts", receipt["id"])["state"] == "done" and len(outbox(c)) == 1
        )


def says_duplicate(a):
    ids = [x["evidence_id"] for x in a.json("read_calendar")] or a.source()
    return dict(
        decision="silent",
        reason_code="duplicate",
        evidence_ids=ids[:1],
        rationale="이미 처리됨",
        claims=[],
    )


@pytest.mark.parametrize("change", ["corrected", "new_version", "other_occurrence"])
def test_what_was_done_for_the_earlier_item_does_not_close_a_new_one(
    c, request, change
):
    from lounge.runner import handle
    from lounge.scenes import SCENES

    r, receipt = approved(c)
    steps = request.getfixturevalue("plan")
    first = SCENES["promise_17"]
    item = {
        "corrected": SCENES["promise_18"],
        "new_version": dict(first, payload=dict(first["payload"], source_version=2)),
        "other_occurrence": dict(
            first, payload=dict(first["payload"], occurrence="2026-12-24")
        ),
    }[change]
    steps[:] = [
        ["read_prior_state", {}],
        ["read_calendar", {}],
        ["submit_verdict", says_duplicate],
    ]
    e = handle(c, item, "replay")
    t = c.trace(e["id"])
    history = [
        json.loads(x["excerpt"]) for x in t["evidence"] if x["source_ref"] == "prior"
    ]
    # The earlier handling is still shown as context, marked as another item.
    assert history and history[0] and not any(p["same_item"] for p in history[0])
    (v,) = t["verdicts"]
    assert v["decision"] == "hold" and v["recheck_at"] and not t["silence_receipts"]


def test_the_same_item_again_stays_closed_without_a_call(c, request):
    from lounge.runner import handle
    from lounge.scenes import SCENES

    r, receipt = approved(c)
    steps = request.getfixturevalue("plan")
    steps[:] = [["submit_verdict", says_duplicate]]
    count = lambda t: c.q(f"SELECT count(*) FROM {t}")[0][0]  # noqa: E731
    before = {t: count(t) for t in ("events", "approval_requests", "drafts")}
    handle(c, SCENES["promise_17"], "replay")
    # The very same item again is closed without a model call: nothing drafted or asked, the approval stays scheduled.
    assert {t: count(t) for t in before} == before
    last = c.data("SELECT data FROM verdicts ORDER BY rowid DESC LIMIT 1")[0]
    assert last["decision"] == "silent" and steps == [
        ["submit_verdict", says_duplicate]
    ]
    assert c.get("receipts", receipt["id"])["state"] == "pending_undo"
