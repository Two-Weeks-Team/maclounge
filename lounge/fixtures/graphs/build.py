import copy
import json
from pathlib import Path

from cottage.core import canonical, sha

folder = Path(__file__).parent
spec = json.loads((folder.parents[1] / "flows/meeting.json").read_text())


def bad(code, operation):
    s = copy.deepcopy(spec)
    operation(s, s["nodes"], s["edges"])
    (folder / f"bad{len(list(folder.glob('bad*.json'))):02}-{code}.json").write_text(
        canonical(s) + "\n"
    )


if not list(folder.glob("bad*.json")):
    bad("schema", lambda s, n, e: n[0].update(type="invalid"))
    bad("schema", lambda s, n, e: n[2].update(params={}))
    bad("schema", lambda s, n, e: n.append(n[0]))
    bad("schema", lambda s, n, e: s["trigger"].update(filter="foo()"))
    bad("unknown_tool", lambda s, n, e: n[2]["params"].update(tools=["shell"]))
    bad("unknown_tool", lambda s, n, e: n[-1]["params"].update(tool="shell"))
    bad("locked", lambda s, n, e: s["policy"].update(locked_nodes=[]))
    bad("dangling", lambda s, n, e: e.append({"from": "t", "to": "none"}))
    bad("unreachable", lambda s, n, e: e.pop(1))
    bad("unapproved_action", lambda s, n, e: e.append({"from": "t", "to": "send"}))
    bad("unapproved_action", lambda s, n, e: e.pop(2))
    bad(
        "loop_without_wait",
        lambda s, n, e: e.append({"from": "brief_card", "to": "brief"}),
    )
items = []
for i in range(20):
    pos = [i * 10, i + 20]
    items.append(
        [
            dict(
                flow_id="meeting",
                base_version=i * 2 + 1,
                base_hash=sha(canonical(spec)),
                ops=[dict(op="move_node", id="brief", pos=pos)],
            ),
            pos,
        ]
    )
(folder / "patches.json").write_text(canonical(items) + "\n")
