"""Reopen a synthetic pre-upgrade checkpoint without racing the checkpoint writer."""

import json

import pytest
from cottage.core import Core, stamp
from cottage.persistence import CottageCheckpointSaver
from lounge.executor import tick
from lounge.paths import ROOT
from lounge.runner import resolve, seed
from lounge.service import cycle


@pytest.mark.parametrize("backend", ["ref", "rust"])
@pytest.mark.parametrize("wait", [False, True])
@pytest.mark.parametrize("choice", ["reject", "approve"])
def test_resume_with_an_old_interrupt_in_the_flow_state(
    tmp_path, backend, wait, choice
):
    def reopen():
        core = Core(tmp_path / "db", backend)
        seed(core)
        return core

    c = reopen()
    if wait:
        spec = c.active_graph("meeting")["spec"]
        spec["nodes"].append(
            dict(
                type="wait",
                id="delay",
                params={"until": "2000-01-01T00:00:00Z"},
                pos=[20, 90],
            )
        )
        spec["edges"][0]["to"] = "delay"
        spec["edges"].append({"from": "delay", "to": "when"})
        c.put_graph_version("meeting", spec, 1)
    _, event = c.ingest(json.loads((ROOT / "fixtures/meeting.json").read_text()))
    eid = event["id"]
    cycle(c, "replay")

    # A delayed old writer saved a second copy of the actual interrupt in
    # the root. Reproduce that shape without changing its pending writes.
    saver = CottageCheckpointSaver(c)
    cfg = {"configurable": {"thread_id": eid + ":meeting"}}
    saved = saver.get_tuple(cfg)
    (stop,) = [v for _, key, v in saved.pending_writes if key == "__interrupt__"]
    state = saved.checkpoint["channel_values"]["__root__"]
    state["__interrupt__"] = stop
    saver.put(saved.parent_config, saved.checkpoint, saved.metadata, {})
    assert saver.get_tuple(cfg).pending_writes == saved.pending_writes
    before = c.trace(eid)["approval_requests"]
    assert len(before) == int(not wait)

    c = reopen()
    cycle(c, "replay")
    # A genuine new request after the clock fires must still be presented.
    (request,) = c.trace(eid)["approval_requests"]
    if before:
        assert before == [request]
    assert not c.q("SELECT id FROM timers")
    assert not c.trace(eid)["receipts"]
    resolve(c, request, choice)
    effects = []

    def record(core, asked, receipt):
        assert asked["id"] == request["id"]
        effects.append(receipt["id"])
        return {"mock": True}

    for _ in range(2):
        c = reopen()
        tick(c, stamp(days=1), execute=record)
        cycle(c, "replay")
        trace = c.trace(eid)
        assert trace["approval_requests"] == [request]
        (decision,) = trace["approval_decisions"]
        assert (decision["request_id"], decision["type"]) == (request["id"], choice)
        assert not any(s["kind"] == "resume_failed" for s in trace["signals"])
        assert not c.q("SELECT id FROM timers")
        if choice == "approve":
            (receipt,) = trace["receipts"]
            assert receipt["state"] == "done"
            assert effects == [receipt["id"]]
        else:
            assert not effects and not trace["receipts"]
