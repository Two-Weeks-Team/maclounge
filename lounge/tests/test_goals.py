"""A long-term goal follows one promise across days and only calls it kept once the receipt says so."""

import pytest
from cottage.core import Core, stamp
from lounge.executor import Unknown, tick
from lounge.graph.goals import advance, graph, start, status
from lounge.runner import handle, resolve, seed
from lounge.scenes import SCENES


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "lounge.db", request.param)
    seed(c)
    return c


def goal(c):
    (g,) = status(c)
    return g


def cards(c, prefix):
    return [
        f["body"]
        for f in c.next_bridge(0, 10000)
        if f["type"] == "card" and str(f["body"].get("id", "")).startswith(prefix)
    ]


def files(c):
    return (
        sorted((c.home / "mock").glob("*.json")) if (c.home / "mock").exists() else []
    )


def request_of(c, event):
    return [
        r
        for r in c.trace(event)["approval_requests"]
        if not c.data("SELECT data FROM approval_decisions WHERE id=?", r["id"])
    ][-1]


def test_a_correction_next_day_replans_and_only_the_new_promise_is_kept(c):
    a = handle(c, SCENES["promise_17"], "replay")
    advance(c)
    assert goal(c)["waiting"] == ["decision"] and goal(c)["revision"] == 1
    old = request_of(c, a["id"])
    # The next day the notice is corrected before anyone decides.
    b = handle(c, SCENES["promise_18"], "replay")
    advance(c)
    g = goal(c)
    assert g["revision"] == 2 and g["waiting"] == ["decision"] and g["plans"] == 2
    new = request_of(c, b["id"])
    assert new["id"] != old["id"]
    resolve(c, new, "approve")
    advance(c)
    # Approved is not kept: the goal waits for the receipt.
    assert goal(c)["outcome"] is None and goal(c)["waiting"] == ["result"]
    assert not cards(c, "goal-finish")
    tick(c, stamp(seconds=11))
    advance(c)
    assert goal(c)["outcome"] == "done"
    assert len(files(c)) == 1 and "18" in files(c)[0].read_text()
    (done,) = cards(c, "goal-finish")
    assert done["title"] == "Simulation complete. No email was sent."
    # Repeating changes nothing.
    assert advance(c) == [] and len(cards(c, "goal-finish")) == 1


def test_a_restarted_host_continues_the_same_goal_without_repeating_it(c):
    a = handle(c, SCENES["promise_17"], "replay")
    advance(c)
    r = request_of(c, a["id"])
    resolve(c, r, "approve")
    tick(c, stamp(seconds=11))
    # The process ends here. A new one opens the same ledger and moves the goal on.
    again = Core(c.path, c.backend)
    advance(again)
    assert goal(again)["outcome"] == "done" and goal(again)["plans"] == 1
    assert len(files(again)) == 1 and not tick(again, stamp(days=1))


def test_no_answer_reminds_once_and_never_decides_for_the_user(c):
    a = handle(c, SCENES["promise_17"], "replay")
    advance(c)
    advance(c, stamp(hours=13))
    advance(c, stamp(hours=14))
    assert len(cards(c, "goal-remind")) == 1
    assert goal(c)["waiting"] == ["decision"] and goal(c)["outcome"] is None
    r = request_of(c, a["id"])
    assert not c.data("SELECT data FROM approval_decisions WHERE id=?", r["id"])
    assert not files(c)


def test_a_goal_that_keeps_changing_stops_at_its_budget(c):
    handle(c, SCENES["promise_17"], "replay")
    ((key,),) = c.q("SELECT object_key FROM object_heads")
    # A goal allowed no replanning: the first correction already exceeds it.
    assert start(c, key, budget=0)
    advance(c)
    handle(c, SCENES["promise_18"], "replay")
    advance(c)
    assert goal(c)["outcome"] == "budget"
    (stop,) = cards(c, "goal-finish")
    assert "stopped" in stop["title"]
    assert advance(c) == [] and len(cards(c, "goal-finish")) == 1
    # Stopping the goal never decides for the user: the event flow's request is still theirs.
    assert not files(c) and not tick(c, stamp(days=1))


def test_the_graph_is_one_thread_per_owner_room_and_goal(c):
    handle(c, SCENES["promise_17"], "replay")
    advance(c)
    (g,) = status(c)
    assert g["goal"].startswith("local/personal/calendar:")
    cfg = {"configurable": {"thread_id": g["goal"]}}
    assert graph(c).get_state(cfg).values["object_key"] == g["goal"].split("/", 2)[2]


def test_an_unconfirmed_result_is_reported_and_never_sent_again(c):
    a = handle(c, SCENES["promise_17"], "replay")
    advance(c)
    resolve(c, request_of(c, a["id"]), "approve")

    def lost(c, req, receipt):
        raise Unknown("no answer from the sink")

    tick(c, stamp(seconds=11), execute=lost)
    advance(c)
    assert goal(c)["outcome"] == "unknown"
    (card,) = cards(c, "goal-finish")
    assert "No retry was sent" in card["title"]
    assert not tick(c, stamp(days=1)) and advance(c) == []


def test_the_service_loop_follows_goals(c):
    from lounge.service import cycle

    handle(c, SCENES["promise_17"], "replay")
    cycle(c, "replay")
    assert goal(c)["waiting"] == ["decision"]


def test_a_host_stopped_inside_a_step_picks_the_goal_up_again(c, monkeypatch):
    import lounge.graph.goals as goals

    a = handle(c, SCENES["promise_17"], "replay")
    real = goals.current_request

    def dies(*args):
        raise SystemExit("host stopped")

    monkeypatch.setattr(goals, "current_request", dies)
    with pytest.raises(SystemExit):
        advance(c)
    monkeypatch.setattr(goals, "current_request", real)
    # A new process opens the ledger: the goal reached no wait, and nothing was proposed twice.
    again = Core(c.path, c.backend)
    st = graph(again).get_state({"configurable": {"thread_id": goal(again)["goal"]}})
    assert st.next == ("propose",) and goal(again)["waiting"] == []
    advance(again)
    assert goal(again)["waiting"] == ["decision"]
    assert len(c.trace(a["id"])["approval_requests"]) == 1
    resolve(again, request_of(again, a["id"]), "approve")
    tick(again, stamp(seconds=11))
    advance(again)
    assert goal(again)["outcome"] == "done" and len(files(again)) == 1
    assert len(again.trace(a["id"])["receipts"]) == 1


def test_an_edited_draft_is_followed_to_its_own_result(c):
    a = handle(c, SCENES["promise_17"], "replay")
    advance(c)
    r = request_of(c, a["id"])
    resolve(c, r, "edit", edited_args=dict(r["args"], subject="편집"))
    advance(c)
    # Editing is not refusing: no stop card, and the goal now waits on the edited request.
    assert goal(c)["outcome"] is None and goal(c)["waiting"] == ["decision"]
    assert not cards(c, "goal-finish")
    resolve(c, request_of(c, a["id"]), "approve")
    tick(c, stamp(seconds=11))
    advance(c)
    assert goal(c)["outcome"] == "done" and len(files(c)) == 1


def test_a_promise_the_user_answered_themselves_ends_without_sending(c):
    from test_revisions import mail, propose

    _, m = c.ingest(mail("m1", "시안은 17일까지 드릴게요."))
    propose(c, m, "17일에 드립니다")
    advance(c)
    c.ingest(
        mail("r1", "네, 17일에 보내드릴게요.", in_reply_to="m1", sent_by_owner=True)
    )
    advance(c)
    assert goal(c)["outcome"] == "resolved" and goal(c)["waiting"] == []
    (end,) = cards(c, "goal-finish")
    assert "replied directly" in end["title"]
    assert not tick(c, stamp(days=1)) and not files(c)


def test_an_expired_request_reads_apart_from_a_refusal(c):
    a = handle(c, SCENES["promise_17"], "replay")
    advance(c)
    r = request_of(c, a["id"])
    c.q("UPDATE approval_requests SET data=json_set(data,'$.expires_at','2000')")
    resolve(c, r, "approve")
    advance(c)
    assert goal(c)["outcome"] == "expired"
    (end,) = cards(c, "goal-finish")
    assert "approval expired" in end["title"] and "rejected" not in end["title"]
    assert not tick(c, stamp(days=1)) and not files(c)


def test_a_waiting_goal_is_read_again_only_when_the_ledger_or_the_clock_moves(
    c, monkeypatch
):
    a = handle(c, SCENES["promise_17"], "replay")
    advance(c)
    g = graph(c)
    reads = []
    real = g.get_state
    monkeypatch.setattr(
        g, "get_state", lambda cfg, **kw: reads.append(cfg) or real(cfg, **kw)
    )
    for _ in range(3):
        assert advance(c) == []
    assert reads == [], "nothing changed: no checkpoint is read again"
    # The reminder's deadline passes: the goal moves without anything else changing.
    advance(c, stamp(hours=13))
    assert len(cards(c, "goal-remind")) == 1 and len(reads) == 1
    reads.clear()
    # The goal moved, so the next cycle reads it once to learn what it waits on now, and the ones after do not.
    advance(c, stamp(hours=14))
    advance(c, stamp(hours=14))
    assert len(reads) == 1 and len(cards(c, "goal-remind")) == 1
    # A decision arrives: the goal reads its checkpoint once and moves on.
    resolve(c, request_of(c, a["id"]), "reject")
    assert advance(c, stamp(hours=14)) and goal(c)["outcome"] == "rejected"


def test_a_goal_another_process_moved_is_read_again(c):
    a = handle(c, SCENES["promise_17"], "replay")
    advance(c)
    advance(c)
    other = Core(c.path, c.backend)
    resolve(other, request_of(other, a["id"]), "reject")
    advance(other)
    assert goal(other)["outcome"] == "rejected"
    assert advance(c) == [] and goal(c)["outcome"] == "rejected"
    assert not files(c)


def test_a_goal_forgotten_by_another_process_starts_again_when_its_promise_returns(c):
    """The host's memory of started goals is checked against the checkpoints: 'lounge forget' runs in its own
    process, and a promise that comes back after it starts its goal again without a host restart."""
    import os
    import subprocess
    import sys

    from lounge.graph.goals import PERSONAL, thread

    event = handle(c, SCENES["promise_17"], "replay")["id"]
    advance(c)
    (key,) = c.q("SELECT object_key FROM object_heads")[0]

    def started():
        return c.q(
            "SELECT count(*) FROM checkpoints WHERE thread=?",
            thread("local", PERSONAL, key),
        )[0][0]

    assert started()
    subprocess.run(
        [
            sys.executable,
            "-c",
            "import sys; from cottage.core import Core; from lounge.controls import forget;"
            " forget(Core(sys.argv[1], sys.argv[2]), sys.argv[3])",
            str(c.path),
            c.backend,
            event,
        ],
        env=dict(os.environ, LOUNGE_HOME=str(c.home)),
        check=True,
        timeout=120,
    )
    assert not started()
    handle(c, SCENES["promise_18"], "replay")
    advance(c)
    assert started()
    assert goal(c)["waiting"] == ["decision"]


def test_a_goal_waiting_for_a_request_reads_the_ledger_only_when_one_is_added(
    c, monkeypatch
):
    from lounge.graph import goals

    waiting = handle(c, SCENES["unclear"], "replay")["id"]
    advance(c)
    advance(c)
    assert goal(c)["waiting"] == ["request"]
    looked = []
    real = goals.current_request
    monkeypatch.setattr(
        goals, "current_request", lambda c, e: looked.append(e) or real(c, e)
    )
    for _ in range(3):
        advance(c)
    assert looked == [], "nothing was asked, so nothing is read again"
    handle(c, SCENES["customer"], "replay")
    advance(c)
    assert waiting not in looked, "another event's request does not wake this goal"
    looked.clear()
    advance(c)
    assert looked == []


@pytest.mark.parametrize("forgotten", [False, True])
def test_a_request_that_takes_a_forgotten_requests_place_is_still_seen(c, forgotten):
    """Forgetting, in another process, the promise that held the last request lets SQLite give the next request the
    same rowid. The waiting goal still sees its own request in the same host, as a restarted host would."""
    from lounge.controls import forget
    from lounge.runner import process

    first = handle(c, SCENES["customer"], "replay")
    kind, second = c.ingest(SCENES["promise_17"])
    assert kind == "New"
    advance(c)
    advance(c)
    assert any(s["waiting"] == ["request"] for s in status(c))
    if forgotten:
        forget(Core(c.path, c.backend), first["id"])
    process(c, second, "replay")
    for _ in range(3):
        advance(c)
    here = [s["waiting"] for s in status(c)]
    restarted = Core(c.path, c.backend)
    advance(restarted)
    assert here == [s["waiting"] for s in status(restarted)]
    assert ["decision"] in here


def test_staged_email_is_not_a_delivery(c):
    from lounge.executor import local_files

    event = handle(c, SCENES["promise_17"], "replay")
    advance(c)
    resolve(c, request_of(c, event["id"]), "approve")
    advance(c)
    tick(c, stamp(seconds=11), execute=local_files)
    advance(c)
    (draft,) = (c.home / "outbox").glob("*.eml")
    assert draft.stat().st_size > 0
    (done,) = cards(c, "goal-finish")
    assert done["title"] == "Reply saved as a file on this Mac. No email was sent."


@pytest.mark.parametrize(
    "result,expected",
    [
        ({"path": "mock/run.json", "recovered": True}, "Simulation"),
        ({"path": "outbox/run.eml", "recovered": True}, "saved as a file"),
        ({"delivered": "mail", "id": "local-1"}, "connected service"),
        ({"delivered": "mail"}, "unconfirmed"),
        (None, "unconfirmed"),
        ({"mock": True, "delivered": "mail", "id": "test"}, "Simulation"),
    ],
)
def test_reply_result_label_needs_receipt_evidence(result, expected):
    from lounge.graph.goals import reply_result_title

    assert expected in reply_result_title(result)
