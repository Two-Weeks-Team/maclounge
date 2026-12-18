"""Bring a stored flow up to what today's checks require, keeping everything the user set."""

import copy

from .spec import GraphError, routes, validate


def route_approvals(spec):
    """A flow whose approval may approve several actions but sends every approval to one step: each action gets its
    own step after the approval, reached only when that action is the one approved, and continuing as the existing
    step does. None when the flow needs no change or this does not make it valid."""
    try:
        validate(spec)
        return None
    except GraphError:
        pass
    out = copy.deepcopy(spec)
    nodes = {n["id"]: n for n in out["nodes"]}
    changed = False
    for n in list(out["nodes"]):
        if n["type"] != "approval" or len(n["params"].get("actions", [])) < 2:
            continue
        steps = [
            t for _, t in routes(out, n) if t in nodes and nodes[t]["type"] == "action"
        ]
        if not steps:
            continue
        model = nodes[steps[0]]
        after = [e for e in out["edges"] if e["from"] == model["id"]]
        have = {nodes[t]["params"]["tool"]: t for t in steps}
        for tool in n["params"]["actions"]:
            if tool in have:
                continue
            name = {"send_email": "send", "create_event": "calendar"}.get(tool, tool)
            while name in nodes:
                name += "_step"
            pos = model.get("pos")
            new = dict(id=name, type="action", params=dict(tool=tool))
            if pos:
                new["pos"] = [pos[0], pos[1] + 120]
            out["nodes"].insert(out["nodes"].index(model) + 1, new)
            nodes[name] = new
            out["edges"].append(dict(**{"from": n["id"], "to": name}))
            out["edges"] += [dict(e, **{"from": name}) for e in after]
            locked = out["policy"].setdefault("locked_nodes", [])
            if model["id"] in locked and name not in locked:
                locked.append(name)
            have[tool] = name
        for e in out["edges"]:
            if e["from"] == n["id"] and e["to"] in have.values():
                tool = nodes[e["to"]]["params"]["tool"]
                e["when"] = f"approved_tool == '{tool}'"
        changed = True
    if not changed:
        return None
    try:
        validate(out)
    except GraphError:
        return None
    return out
