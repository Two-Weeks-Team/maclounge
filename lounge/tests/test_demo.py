import json

import pytest
from cottage.core import Core
from lounge import trajectory
from lounge.graph.compile import compiled
from lounge.graph.spec import GraphError, routes, validate
from lounge.paths import ROOT
from lounge.runner import handle, resolve, seed


@pytest.fixture
def c(tmp_path):
    c = Core(tmp_path / "db")
    seed(c)
    return c


def test_demo(c):
    from lounge.demo import demo

    demo(c)
    rows = [c.trace(x[0]) for x in c.q("select id from events")]
    assert {v["decision"] for t in rows for v in t["verdicts"]} == {
        "act",
        "ask",
        "hold",
        "silent",
    }
    assert [r["state"] for t in rows for r in t["receipts"]].count("done") == 2
    assert len([t for t in rows if t["signals"]]) >= 3
    (p,) = c.data("SELECT data FROM graph_proposals")
    assert p["status"] == "approved" and len(p["simulation"]["changed"]) == 7
    assert p["simulation"]["quality_dev_count"] == 10
    assert (
        p["simulation"]["quality_dev_before"]
        == p["simulation"]["quality_dev_after"]
        == 1
    )
    first, second, last = c.list_graph_versions("meeting")
    assert last["spec_hash"] == first["spec_hash"] != second["spec_hash"]
    assert rows[-2]["drafts"][0]["type"] == "note" and not rows[-2]["approval_requests"]
    assert rows[-1]["approval_requests"]
    assert rows[-1]["event"]["graph_versions"]["meeting"] == 3


def test_compiled(c):
    for flow in ["reading", "meeting", "focus"]:
        spec = c.active_graph(flow)["spec"]
        g = compiled(c, flow, 1, "replay").get_graph()
        assert {n["id"] for n in spec["nodes"]} == set(g.nodes) - {
            "__start__",
            "__end__",
        }
        assert {
            (e.source, e.target)
            for e in g.edges
            if not e.source.startswith("__") and not e.target.startswith("__")
        } == {(n["id"], t) for n in spec["nodes"] for _, t in routes(spec, n)}


def test_spec(c):
    files = list((ROOT / "fixtures/graphs").glob("bad*.json"))
    assert len(files) >= 12
    for f in files:
        with pytest.raises(GraphError) as error:
            validate(json.loads(f.read_text()))
        assert error.value.code == f.stem.split("-", 1)[1]


def test_patches(c):
    from lounge.graph.patch import apply_patch

    base = c.active_graph("meeting")
    items = json.loads((ROOT / "fixtures/graphs/patches.json").read_text())
    assert len(items) >= 20
    for p, expected in items:
        spec = apply_patch(base, p)
        assert next(x for x in spec["nodes"] if x["id"] == "brief")["pos"] == expected
        c.put_graph_version("meeting", spec, base["version"])
        base = c.rollback("meeting", 1)
        assert base["spec"] == c.graph_version("meeting", 1)["spec"]
    with pytest.raises(GraphError, match="locked"):
        apply_patch(
            base,
            dict(
                p,
                base_version=base["version"],
                ops=[dict(op="move_node", id="send", pos=[0, 0])],
            ),
        )
    with pytest.raises(GraphError, match="stale"):
        apply_patch(base, p)


def test_pinned(c):
    e = handle(c, json.loads((ROOT / "fixtures/meeting.json").read_text()), "replay")
    c.rollback("meeting", 1)
    resolve(c, c.trace(e["id"])["approval_requests"][0], "approve")
    assert {r["version"] for r in c.trace(e["id"])["node_runs"]} == {1}


def test_short_and_changed_input(c):
    e = dict(
        source="feed", kind="page_dwell", subject="문서", payload=dict(seconds=119)
    )
    a = handle(c, e, "replay")
    assert c.trace(a["id"])["silence_receipts"]
    assert not trajectory.names(c.trace(a["id"])["tools"])
    with pytest.raises(ValueError, match="cassette miss"):
        handle(c, dict(e, subject="다른 문서", payload=dict(seconds=121)), "replay")
