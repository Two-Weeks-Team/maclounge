"""Each lounge task is named on the bridge, so the Mac can keep a Keep Awake choice to the task the user picked."""

import pytest
from cottage.core import Core, stamp
from lounge.executor import tick
from lounge.runner import handle, seed
from lounge.scenes import SCENES


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "lounge.db", request.param)
    seed(c)
    return c


def states(c, after=0):
    return [
        (f["body"]["state"], f["body"].get("event"))
        for f in c.next_bridge(after, 1000)
        if f["type"] == "cat_state"
    ]


def test_work_and_wait_name_the_same_task(c):
    a = handle(c, SCENES["customer"], "replay")["id"]
    b = handle(c, SCENES["internal"], "replay")["id"]
    # The replay that let both tasks read as "lounge:lounge" now names each one.
    assert states(c) == [("work", a), ("wait", a), ("work", b), ("wait", b)]
    titles = {
        f["body"]["event"]: f["body"].get("title")
        for f in c.next_bridge(0, 1000)
        if f["type"] == "cat_state"
    }
    # The subject the cards show, so the Mac can name each task without its body.
    assert titles == {
        a: SCENES["customer"]["subject"],
        b: SCENES["internal"]["subject"],
    }


@pytest.mark.parametrize(
    "scene,last",
    [
        ("wrong_date", "wait"),
        ("no_recipient", "wait"),
        ("unclear", "wait"),
        ("quoted", "wait"),
    ],
)
def test_a_question_or_a_stop_never_leaves_a_task_working(c, scene, last):
    e = handle(c, SCENES[scene], "replay")["id"]
    seen = states(c)
    # A stopped draft asks the user on a card: the task waits for them instead of running on.
    assert seen[0] == ("work", e) and seen[-1] == (last, e)


def test_a_task_with_nothing_to_ask_ends(c):
    # A small internal one-to-one needs no reply, so its flow ends without a card.
    e = handle(c, SCENES["small_0"], "replay")["id"]
    assert states(c)[-1][0] != "work" and states(c)[-1][1] == e


def test_an_approved_task_runs_until_its_receipt_settles_and_a_rejected_one_ends(c):
    a = handle(c, SCENES["customer"], "replay")["id"]
    b = handle(c, SCENES["internal"], "replay")["id"]
    seq = c.next_bridge(0, 1000)[-1]["seq"]
    (ra,) = c.trace(a)["approval_requests"]
    (rb,) = c.trace(b)["approval_requests"]
    c.decide(
        dict(request_id=ra["id"], device="mac", digest=ra["digest"], type="approve")
    )
    c.decide(
        dict(request_id=rb["id"], device="mac", digest=rb["digest"], type="reject")
    )
    assert states(c, seq) == [("work", a), ("sleep", b)]
    seq = c.next_bridge(0, 1000)[-1]["seq"]
    assert tick(c, stamp(seconds=11))
    # Executing keeps it running (the ref ledger also reports the executing receipt); the settled receipt ends it.
    after = states(c, seq)
    assert after[-1] == ("sleep", a) and set(after[:-1]) <= {("work", a)}


def test_a_cancelled_action_ends_its_task(c):
    a = handle(c, SCENES["customer"], "replay")["id"]
    (ra,) = c.trace(a)["approval_requests"]
    c.decide(
        dict(request_id=ra["id"], device="mac", digest=ra["digest"], type="approve")
    )
    seq = c.next_bridge(0, 1000)[-1]["seq"]
    c.cancel(ra["id"])
    assert states(c, seq) == [("sleep", a)]
