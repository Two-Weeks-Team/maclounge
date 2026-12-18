"""Writes canvas/tests/examples.json: what server.py actually answers, valid and refused, for the canvas contracts.

Run from lounge/: python tests/canvas_examples.py. test_canvas_examples.py checks the file still matches the server.
"""

import json
import os
import sys
import tempfile
from pathlib import Path

OUT = Path(__file__).resolve().parents[1] / "canvas/tests/examples.json"


def collect():
    os.environ["LOUNGE_HOME"] = tempfile.mkdtemp()
    from cottage.core import HOME, Core
    from fastapi.testclient import TestClient

    from lounge.demo import demo
    from lounge.runner import seed
    from lounge.server import app_for

    c = Core(HOME / "lounge.db")
    seed(c)
    demo(c, pause=True)
    t = TestClient(app_for(c))
    h = {"Authorization": "Bearer " + (c.home / "token").read_text().strip()}
    get = lambda p: t.get(p, headers=h)  # noqa: E731
    versions = get("/flows/meeting/versions").json()
    spec = get("/flows/meeting/versions/%d" % versions[-1]["version"]).json()
    proposals = get("/proposals").json()
    ok = {
        "flows": get("/flows").json(),
        "proposals": proposals,
        "proposal": get("/proposals/" + proposals[0]["id"]).json(),
        "versions": versions,
        "spec": spec,
        "heat": get("/flows/meeting/heat").json(),
        "events": get("/flows/meeting/events").json(),
        "schemas": get("/schemas").json(),
    }
    stale = t.put("/flows/meeting", headers=h, json=dict(spec, base_version=0))
    missing = t.post(
        "/proposals/none/decision", headers=h, json={"decision": "approve"}
    )
    errors = {
        "stale": [stale.status_code, stale.json()],
        "missing": [missing.status_code, missing.json()],
    }
    return dict(ok=ok, errors=errors)


def shape(x):
    """Keys and types only: ids and times differ from run to run."""
    if isinstance(x, dict):
        return {k: shape(v) for k, v in sorted(x.items())}
    if isinstance(x, list):
        return [shape(x[0])] if x else []
    return type(x).__name__


if __name__ == "__main__":
    data = collect()
    OUT.write_text(
        json.dumps(data, ensure_ascii=False, indent=1, sort_keys=True) + "\n"
    )
    sys.stdout.write(str(OUT) + "\n")
