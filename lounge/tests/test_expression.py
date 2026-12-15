import json

from lounge.graph.spec import expr, parse_condition
from lounge.paths import ROOT


def test_conditions():
    items = json.loads((ROOT / "fixtures/conditions.json").read_text())
    assert len(items) == 200
    for env, text, ast, expected in items:
        assert parse_condition(text) == ast
        assert expr(text, env) == expected
