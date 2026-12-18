import ast
import json
import re
from pathlib import Path

from cottage.core import ACTIONS
from jsonschema import Draft202012Validator

SCHEMAS = {
    p.stem: json.loads(p.read_text())
    for p in Path(__file__).with_name("schemas").glob("*.json")
}


class GraphError(ValueError):
    def __init__(self, code, node_id="", message=""):
        self.code = code
        self.node_id = node_id
        self.message = message or code
        super().__init__(self.message)


def parse_condition(source):
    def visit(t):
        if isinstance(t, ast.Constant) and type(t.value) in (str, int, float, bool):
            return ["value", t.value]
        if isinstance(t, ast.List):
            return ["list", [visit(v) for v in t.elts]]
        if isinstance(t, ast.Name) and not t.id.startswith("_"):
            return ["name", t.id]
        if isinstance(t, ast.Attribute) and not t.attr.startswith("_"):
            return ["get", visit(t.value), t.attr]
        if isinstance(t, ast.UnaryOp) and isinstance(t.op, ast.Not):
            return ["not", visit(t.operand)]
        if isinstance(t, ast.BoolOp):
            return [
                "and" if isinstance(t.op, ast.And) else "or",
                [visit(v) for v in t.values],
            ]
        if (
            isinstance(t, ast.Compare)
            and len(t.ops) == 1
            and isinstance(
                t.ops[0], (ast.Eq, ast.NotEq, ast.In, ast.Gt, ast.GtE, ast.Lt, ast.LtE)
            )
        ):
            return [
                type(t.ops[0]).__name__.lower(),
                visit(t.left),
                visit(t.comparators[0]),
            ]
        raise ValueError

    try:
        if not isinstance(source, str) or len(source) > 1000:
            raise ValueError
        return visit(ast.parse(source, mode="eval").body)
    except (SyntaxError, ValueError, RecursionError):
        raise GraphError("schema", message="Invalid condition") from None


def expr(source, env):
    from cottage.core import BACKEND, _core, canonical

    tree = parse_condition(source)
    if BACKEND == "rust":
        return json.loads(_core.evaluate(canonical(tree), canonical(env)))
    return ref_expr(source, env)


def ref_expr(source, env):
    try:
        if not isinstance(source, str) or len(source) > 1000:
            raise ValueError

        def visit(t):
            if isinstance(t, ast.Constant) and type(t.value) in (str, int, float, bool):
                return t.value
            if isinstance(t, ast.List):
                return [visit(x) for x in t.elts]
            if isinstance(t, ast.Name) and not t.id.startswith("_"):
                return env.get(t.id)
            if isinstance(t, ast.Attribute) and not t.attr.startswith("_"):
                obj = visit(t.value)
                return obj.get(t.attr) if isinstance(obj, dict) else None
            if isinstance(t, ast.BoolOp):
                return (all if isinstance(t.op, ast.And) else any)(
                    [visit(v) for v in t.values]
                )
            if isinstance(t, ast.UnaryOp) and isinstance(t.op, ast.Not):
                return not visit(t.operand)
            if isinstance(t, ast.Compare) and len(t.ops) == 1:
                a, b = visit(t.left), visit(t.comparators[0])
                ops = {
                    ast.Eq: lambda: a == b,
                    ast.NotEq: lambda: a != b,
                    ast.In: lambda: a in b,
                    ast.Gt: lambda: a > b,
                    ast.GtE: lambda: a >= b,
                    ast.Lt: lambda: a < b,
                    ast.LtE: lambda: a <= b,
                }
                try:
                    return ops[type(t.ops[0])]()
                except TypeError:
                    return False
            raise ValueError

        return visit(ast.parse(source, mode="eval").body)
    except (SyntaxError, ValueError, KeyError, RecursionError):
        raise GraphError("schema", message="Invalid condition") from None


def routes(spec, n):
    if n["type"] == "branch":
        return [
            (case.get("if"), case.get("to", case.get("else")))
            for case in n["params"]["cases"]
        ]
    return [(e.get("when"), e["to"]) for e in spec["edges"] if e["from"] == n["id"]]


def validate(s):
    try:
        _validate(s)
    except (KeyError, TypeError, AttributeError, IndexError):
        raise GraphError("schema") from None


def _validate(s):
    if (
        s["spec"] != "lounge.graph/v1"
        or not re.fullmatch("[a-z][a-z0-9_-]{0,63}", s["id"])
        or not 1 <= s["policy"]["max_steps"] <= 100
        or not s["trigger"]["event_kinds"]
    ):
        raise GraphError("schema")
    expr(s["trigger"].get("filter", "True"), {})
    nodes = {n["id"]: n for n in s["nodes"]}
    for name, node in nodes.items():
        if node["type"] not in SCHEMAS:
            raise GraphError("schema", name)
    roots = [k for k, n in nodes.items() if n["type"] in ("trigger", "rhythm")]
    if len(roots) != 1 or len(nodes) != len(s["nodes"]) or len(nodes) > 100:
        raise GraphError("schema")
    for edge in s["edges"]:
        if (
            edge["from"] not in nodes
            or edge["to"] not in nodes
            or nodes[edge["from"]]["type"] == "branch"
        ):
            raise GraphError("dangling", edge["from"])
    for n in nodes.values():
        if n["type"] == "action" and n["params"].get("tool") not in ACTIONS:
            raise GraphError("unknown_tool", n["id"])
    adjacency = {}
    for id, n in nodes.items():
        ty = n["type"]
        p = n["params"]
        if (
            not re.fullmatch("[A-Za-z][A-Za-z0-9_-]*", id)
            or ty not in SCHEMAS
            or not Draft202012Validator(SCHEMAS[ty]).is_valid(p)
        ):
            raise GraphError("schema", id)
        if ty == "dedupe":
            expr(p["key"], {})
            if not re.fullmatch(r"[1-9]\d{0,3}[smhd]", p["window"]):
                raise GraphError("schema", id)
        if ty == "filter":
            expr(p["if"], {})
        if ty == "branch" and (
            set(p["cases"][-1]) != {"else"}
            or any(set(case) != {"if", "to"} for case in p["cases"][:-1])
        ):
            raise GraphError("schema", id)
        if ty == "approval" and (
            not p["actions"]
            or set(p["allowed_decisions"]) != {"approve", "edit", "reject"}
        ):
            raise GraphError("schema", id)
        if ty == "branch" and "else" not in p["cases"][-1]:
            raise GraphError("schema", id)
        for tool in p.get("tools", []) + ([p["tool"]] if ty == "read" else []):
            if tool not in (
                "read_source",
                "read_file",
                "read_prior_state",
                "read_mail",
                "read_calendar",
                "read_mac_activity",
                "read_disk_pressure",
                "read_storage_jobs",
            ):
                raise GraphError("unknown_tool", id)
        for tool in p.get("actions", []) + ([p["tool"]] if ty == "action" else []):
            if tool not in ACTIONS or tool == "run_mac_action":
                raise GraphError("unknown_tool", id)
        if ty in ("approval", "action") and id not in s["policy"]["locked_nodes"]:
            raise GraphError("locked", id)
        adjacency[id] = []
        for cond, target in routes(s, n):
            if cond is not None:
                expr(cond, {})
            if target not in nodes:
                raise GraphError("dangling", id)
            dest = nodes[target]
            if dest["type"] == "action" and (
                ty != "approval" or dest["params"]["tool"] not in p["actions"]
            ):
                raise GraphError("unapproved_action", target)
            adjacency[id].append(target)
        if ty == "approval":
            # An approval that leads to effects leads to one for each action it may approve, and only on that
            # action's approval: an approved mail never reaches the calendar step, or the reverse.
            effects = [
                (cond, nodes[t]["params"]["tool"])
                for cond, t in routes(s, n)
                if t in nodes and nodes[t]["type"] == "action"
            ]
            if effects and (
                {tool for _, tool in effects} != set(p["actions"])
                or (
                    len(p["actions"]) > 1
                    and any(
                        cond != f"approved_tool == '{tool}'" for cond, tool in effects
                    )
                )
            ):
                raise GraphError("unapproved_action", id)
        if (
            ty == "agent"
            and p.get("actions")
            and (
                not adjacency[id]
                or not all(
                    nodes[t]["type"] == "approval"
                    and set(p["actions"]) <= set(nodes[t]["params"]["actions"])
                    for t in adjacency[id]
                )
            )
        ):
            raise GraphError("unapproved_action", id)
    seen = set()

    def walk(k, path):
        if k in path:
            raise GraphError("loop_without_wait", k)
        if k in seen:
            return
        seen.add(k)
        for t in adjacency[k]:
            walk(t, set() if nodes[k]["type"] == "wait" else path | {k})

    walk(roots[0], set())
    if len(seen) != len(nodes):
        raise GraphError("unreachable", next(iter(nodes.keys() - seen)))
    exits = {k for k in nodes if not adjacency[k]}
    for _ in nodes:
        exits.update(k for k in nodes if exits.intersection(adjacency[k]))
    if len(exits) != len(nodes):
        raise GraphError("dangling")
