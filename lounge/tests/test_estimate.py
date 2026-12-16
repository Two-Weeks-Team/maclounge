"""The cat offers to keep the Mac awake only from a flow's own past run times, never from a guess."""

import json

import pytest
from cottage.core import Core, canonical, stamp, uid
from lounge.runner import estimate, handle, seed
from lounge.scenes import SCENES


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "lounge.db", request.param)
    seed(c)
    handle(c, SCENES["promise_17"], "replay")
    return c


def past_run(c, flow, minutes, nodes=2):
    (event,) = c.q("SELECT id FROM events LIMIT 1")[0]
    run = uid()
    for _ in range(nodes):
        data = dict(
            id=uid(),
            event_id=event,
            run_id=run,
            flow_id=flow,
            node_id="n",
            entered_at=stamp(),
            left_at=stamp(),
            ms=int(minutes * 60000 / nodes),
            outcome="ok",
        )
        c.q("INSERT INTO node_runs VALUES(?,?,?)", data["id"], event, canonical(data))


def test_an_estimate_needs_three_past_runs_and_is_their_median(c):
    assert estimate(c, "long_flow") is None
    past_run(c, "long_flow", 30)
    past_run(c, "long_flow", 50)
    assert estimate(c, "long_flow") is None
    past_run(c, "long_flow", 40)
    assert estimate(c, "long_flow") == 40.0
    past_run(c, "other_flow", 90)
    assert estimate(c, "long_flow") == 40.0


def test_a_flow_with_history_reports_its_estimate_when_it_starts(c):
    flow = c.q("SELECT json_extract(data,'$.flow_id') FROM node_runs LIMIT 1")[0][0]
    for minutes in (12, 15, 18):
        past_run(c, flow, minutes, nodes=1)
    before = c.q("SELECT max(seq) FROM bridge_queue")[0][0]
    handle(c, SCENES["promise_18"], "replay")
    works = [
        json.loads(b)
        for (b,) in c.q(
            "SELECT body_json FROM bridge_queue WHERE seq>? AND kind='cat_state' AND json_extract(body_json,'$.state')='work'",
            before,
        )
    ]
    assert works and all(isinstance(w.get("estimate_minutes"), float) for w in works)
