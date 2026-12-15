import json
from pathlib import Path

from lounge.graph.spec import parse_condition

rows = []
for n in range(20):
    env = {"n": n, "event": {"kind": "brief" if n % 2 else "notes"}}
    for text, expected in [
        ("n > 8", n > 8),
        ("n >= 10", n >= 10),
        ("n < 14", n < 14),
        ("n <= 15", n <= 15),
        ("event.kind == 'brief'", bool(n % 2)),
        ("n != 5", n != 5),
        ("n in [3,5,7]", n in (3, 5, 7)),
        ("not (n == 2)", n != 2),
        ("n > 1 and event.kind == 'brief'", n > 1 and bool(n % 2)),
        ("n < 4 or event.kind == 'notes'", n < 4 or not n % 2),
    ]:
        rows.append([env, text, parse_condition(text), expected])
Path(__file__).with_suffix(".json").write_text(json.dumps(rows))
