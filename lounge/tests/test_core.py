import pytest
from cottage.core import Core, stamp
from cottage.persistence import CottageCheckpointSaver, CottageStore
from langgraph.checkpoint.memory import InMemorySaver
from langgraph.graph import StateGraph
from langgraph.types import Command, interrupt


@pytest.fixture(params=["ref", "rust"])
def core(request, tmp_path):
    return Core(tmp_path / "test.db", request.param)


def approval(c):
    new = dict(
        source="paste",
        kind="user_share",
        subject="hello",
        payload=dict(attendees=["test@example.org"]),
    )
    kind, e = c.ingest(new)
    assert kind == "New" and c.ingest(new)[0] == "Duplicate"
    ev = c.add_evidence(
        dict(event_id=e["id"], excerpt="user@example.org", source_ref="local")
    )
    assert ev["excerpt"] == "[removed:email_address]"
    v = c.record_verdict(
        dict(event_id=e["id"], evidence_ids=[ev["id"]], decision="act")
    )
    return c.request_approval(
        dict(
            verdict_id=v["id"],
            tool="send_email",
            args=dict(to="test@example.org", subject="hello", body="hi"),
            evidence_ids=v["evidence_ids"],
        )
    )


def decide(r, **kw):
    return {
        **dict(request_id=r["id"], device="cli", digest=r["digest"], type="approve"),
        **kw,
    }


def test_ledger(core):
    r = approval(core)
    with pytest.raises(ValueError):
        core.decide(decide(r, digest="bad"))
    edited = core.decide(
        decide(r, type="edit", edited_args=dict(r["args"], subject="edited"))
    )
    assert not core.claim_executable(stamp(days=1))
    assert not core.claim_executable(just_before(core.decide(decide(edited))))
    core.cancel(edited["id"])
    assert not core.claim_executable(stamp(days=1))


def test_expiry(core):
    r = approval(core)
    core.q("UPDATE approval_requests SET data=json_set(data,'$.expires_at','2000')")
    with pytest.raises(ValueError):
        core.decide(decide(r))
    assert not core.claim_executable(stamp(days=1))


def test_claim(core):
    r = approval(core)
    core.decide(decide(r))
    assert len(core.claim_executable(stamp(seconds=11))) == 1
    assert not core.claim_executable(stamp(days=1))
    # Without a way to look the effect up, the host cannot know it failed.
    assert core.recover()[0]["state"] == "unknown"


def test_graph(core):
    def scenario(saver):
        g = StateGraph(dict)
        g.add_node("check", lambda s: {"answer": interrupt("ok?")})
        g.set_entry_point("check")
        graph = g.compile(checkpointer=saver)
        cfg = {"configurable": {"thread_id": "thread"}}
        graph.invoke({"start": 1}, cfg)
        state = graph.get_state(cfg)
        answer = graph.invoke(Command(resume=True), cfg)
        rows = list(saver.list(cfg))
        assert any(row.pending_writes for row in rows)
        return state.next, answer, len(rows)

    assert scenario(CottageCheckpointSaver(core)) == scenario(InMemorySaver())
    store = CottageStore(core)
    store.put(("test",), "a", {"b": 2})
    assert store.get(("test",), "a").value == {"b": 2}
    assert len(store.search(("test",), filter={"b": 2})) == 1
    assert store.list_namespaces() == [("test",)]


def just_before(receipt):
    """A second before the receipt's own undo deadline, whatever time it took to get here."""
    from datetime import datetime, timedelta

    end = datetime.fromisoformat(receipt["undo_until"].replace("Z", "+00:00"))
    return stamp(end - timedelta(seconds=1))



def test_a_mac_action_is_never_asked_or_run(core):
    """T13: the Mac action connector is off; asking for it is refused and nothing can be claimed to run."""
    kind, e = core.ingest(dict(source="paste", kind="user_share", subject="open app"))
    ev = core.add_evidence(dict(event_id=e["id"], excerpt="open Xcode", source_ref="local"))
    v = core.record_verdict(dict(event_id=e["id"], evidence_ids=[ev["id"]], decision="act"))
    with pytest.raises(ValueError):
        core.request_approval(
            dict(
                verdict_id=v["id"],
                tool="run_mac_action",
                args=dict(action="open", app="Xcode"),
                evidence_ids=[ev["id"]],
            )
        )
    assert not core.trace(e["id"])["approval_requests"]
    assert not core.claim_executable(stamp(days=1))
