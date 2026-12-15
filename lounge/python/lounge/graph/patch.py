from copy import deepcopy

from .spec import GraphError, routes, validate


def protected(spec):
    locked = set(spec["policy"]["locked_nodes"])
    actions = {
        n["id"]: n["params"]["actions"]
        for n in spec["nodes"]
        if n["type"] == "agent" and n["params"].get("actions")
    }
    return (
        spec["policy"],
        [
            n
            for n in spec["nodes"]
            if n["id"] in locked or n["type"] in ("approval", "action")
        ],
        actions,
        [
            (n["id"], cond, t)
            for n in spec["nodes"]
            for cond, t in routes(spec, n)
            if t in locked or n["id"] in locked
        ],
    )


def apply_patch(base, patch):
    if (
        patch.get("base_hash") != base["spec_hash"]
        or patch.get("base_version") != base["version"]
        or patch.get("flow_id") != base["flow_id"]
    ):
        raise GraphError("stale")
    spec = deepcopy(base["spec"])
    nodes = spec["nodes"]
    edges = spec["edges"]
    try:
        for op in deepcopy(patch["ops"]):
            k = op["op"]
            if k == "add_node":
                nodes.append(op["node"])
            elif k in ("remove_node", "set_params", "move_node"):
                n = next(x for x in nodes if x["id"] == op["id"])
                if k == "remove_node":
                    nodes.remove(n)
                elif k == "set_params":
                    n["params"].update(op["params"])
                else:
                    n["pos"] = op["pos"]
            elif k == "add_edge":
                edges.append({x: op[x] for x in ("from", "to", "when") if x in op})
            elif k in ("remove_edge", "replace_edge"):
                n = next(x for x in nodes if x["id"] == op["from"])
                if n["type"] == "branch":
                    cases = n["params"]["cases"]
                    case = next(
                        x for x in cases if x.get("to", x.get("else")) == op["to"]
                    )
                    if k == "remove_edge":
                        cases.remove(case)
                    else:
                        case["to" if "to" in case else "else"] = op["new_to"]
                else:
                    edge = next(
                        x
                        for x in edges
                        if x["from"] == op["from"] and x["to"] == op["to"]
                    )
                    if k == "remove_edge":
                        edges.remove(edge)
                    else:
                        edge["to"] = op["new_to"]
            elif k == "set_trigger_filter":
                spec["trigger"]["filter"] = op["filter"]
            else:
                raise GraphError("schema")
        if protected(spec) != protected(base["spec"]):
            raise GraphError("locked")
    except (StopIteration, KeyError, TypeError, AttributeError):
        raise GraphError("schema") from None
    validate(spec)
    return spec
