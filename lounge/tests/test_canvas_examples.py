"""The canvas contract examples are what server.py answers now, not what it answered once."""

import json
import subprocess
import sys

from canvas_examples import OUT, shape


def test_the_canvas_examples_match_the_server():
    # In a fresh process: collect() sets LOUNGE_HOME before the ledger is opened.
    out = subprocess.run(
        [
            sys.executable,
            "-c",
            "import json,canvas_examples as m;print(json.dumps(m.collect()))",
        ],
        cwd=OUT.parents[2] / "tests",
        capture_output=True,
        text=True,
        check=True,
    )
    now = json.loads(out.stdout.splitlines()[-1])
    kept = json.loads(OUT.read_text())
    assert shape(now) == shape(kept)
    assert kept["errors"]["stale"] == [409, {"code": "stale", "node_id": ""}]
