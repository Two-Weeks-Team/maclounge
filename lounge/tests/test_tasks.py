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
