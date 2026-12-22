from contextlib import closing
import hashlib
import json
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile

LOUNGE = Path(__file__).resolve().parents[1]
SCRIPT = LOUNGE.parent / "Scripts/replay_team.py"
PIN = "ce63cd503aee3893b20aa09b8ddb9277fde2cae1c1a06a93cb5337578f809adc"


def mutate(folder, case, changes):
    (db,) = folder.glob("*/v2/lounge.db")
    path = folder / "runs.jsonl"
    conn = sqlite3.connect(db)
    with closing(conn), conn:
        conn.execute("PRAGMA foreign_keys=ON")
        if case in changes:
            assert conn.execute(changes[case]).rowcount == 1
        else:
            rows = [json.loads(line) for line in path.read_text().splitlines()]
            if case == "empty":
                del rows[0]["preferences"]
            elif case in ("spec", "rehashed"):
                v = next(r["graph_versions"] for r in rows if "graph_versions" in r)
                v["spec"]["edges"].pop()
                if case == "rehashed":
                    from cottage.core import canonical, sha

                    v["spec_hash"] = sha(canonical(v["spec"]))
                assert (
                    conn.execute(
                        "UPDATE graph_versions SET data=? WHERE flow_id=? AND version=?",
                        (json.dumps(v), v["flow_id"], v["version"]),
                    ).rowcount
                    == 1
                )
            else:
                note = next(
                    d for r in rows for d in r.get("drafts", []) if d["type"] == "note"
                )
                note[case] = "0" * 64 if case == "sha256" else "brief"
                assert (
                    conn.execute(
                        "UPDATE drafts SET data=? WHERE id=?",
                        (json.dumps(note), note["id"]),
                    ).rowcount
                    == 1
                )
            path.write_text("".join(json.dumps(row) + "\n" for row in rows))
        assert not conn.execute("PRAGMA foreign_key_check").fetchall()


def check_parity(out, run):
    # Each mutation starts with both clean ledgers. A SQL key can still
    # point to a valid row while referring to the wrong event or record.
    changes = {
        "subject": "UPDATE events SET data=json_set(data,'$.subject','other') WHERE rowid=1",
        "dedupe": "UPDATE events SET dedupe_key='other' WHERE rowid=1",
        "removed": "DELETE FROM tools WHERE rowid=1",
        "extra": """INSERT INTO preferences(id,event,data)
                    SELECT 'extra',id,'{"id":"extra"}' FROM events LIMIT 1""",
        "link": """UPDATE tools SET event=(SELECT id FROM events WHERE id!=tools.event LIMIT 1)
                   WHERE rowid=1""",
        "lookup": "UPDATE evidence SET id='other' WHERE rowid=1",
        "bridge": """UPDATE bridge_queue SET body_json='{}' WHERE seq=(
                     SELECT min(seq) FROM bridge_queue WHERE event IS NOT NULL AND kind='card')""",
    }
    for table in ("evidence", "drafts", "node_runs", "tools", "signals"):
        changes[table] = (
            f"UPDATE {table} SET data=json_set(data,'$.extra',1) "
            f"WHERE rowid=(SELECT min(rowid) FROM {table})"
        )

    missed = []
    for backend in ("rust", "reference"):
        for case in [*changes, "sha256", "type", "spec", "rehashed", "empty"]:
            with tempfile.TemporaryDirectory(dir=out.parent) as tmp:
                candidate = shutil.copytree(out, Path(tmp) / "candidate")
                mutate(candidate / backend, case, changes)
                result = run("--check", candidate)
                last_line = result.stderr.strip().split("\n")[-1]
                if (
                    result.returncode != 2
                    or "--out" in last_line
                    or "Traceback" in result.stderr
                ):
                    missed.append((backend, case, result.returncode))
    assert not missed, str(missed)


def test_team_replay(tmp_path):
    assert SCRIPT.is_file(), "Missing the contributor replay command"
    fixture = LOUNGE / "fixtures/team/deadline-v1.json"
    assert hashlib.sha256(fixture.read_bytes()).hexdigest() == PIN
    out = tmp_path / "output"
    home = tmp_path / "original"
    home.mkdir()

    def run(flag, directory=out):
        return subprocess.run(
            [sys.executable, SCRIPT, flag, directory],
            env=dict(os.environ, LOUNGE_HOME=str(home), LOUNGE_REF="1"),
            text=True,
            capture_output=True,
            timeout=240,
        )

    result = run("--out")
    assert result.returncode == 0, result.stderr
    assert result.stdout.count("27 records 18 events 2 mock receipts") == 2
    assert "differences=0" in result.stdout
    assert not list(home.iterdir())
    assert run("--check").returncode == 0
    assert run("--out").returncode != 0
    check_parity(out, run)

    path = out / "reference/runs.jsonl"
    original = path.read_bytes()
    for field in ("decision", "effect"):
        rows = [json.loads(line) for line in original.splitlines()]
        if field == "decision":
            assert rows[1]["verdicts"][0]["decision"] == "hold"
            rows[1]["verdicts"][0]["decision"] = "ask"
        else:
            rows[0]["receipts"][0]["result"]["sha256"] = "0" * 64
        path.write_text("".join(json.dumps(row) + "\n" for row in rows))
        # The standalone checker accepts each of these changes.
        subprocess.run(
            [sys.executable, LOUNGE / "tests/check_export.py", path], check=True
        )
        assert run("--check").returncode != 0
    path.write_bytes(original)
    assert run("--check").returncode == 0

    # A valid foreign key can still point at the wrong request. Neither
    # the exported JSON nor a foreign_key_check detects that substitution.
    for backend in ("rust", "reference"):
        (ledger,) = (out / backend).glob("*/v2/lounge.db")
        conn = sqlite3.connect(ledger)
        conn.execute("PRAGMA foreign_keys=ON")
        for table, key in (("receipts", "request_id"), ("approval_decisions", "id")):
            rowid, old = conn.execute(
                f"SELECT rowid, {key} FROM {table} ORDER BY rowid LIMIT 1"
            ).fetchone()
            with conn:
                changed = conn.execute(
                    f"UPDATE {table} SET {key}=(SELECT id FROM approval_requests "
                    f"WHERE id NOT IN (SELECT {key} FROM {table}) LIMIT 1) WHERE rowid=?",
                    (rowid,),
                )
                assert changed.rowcount == 1
                assert not conn.execute("PRAGMA foreign_key_check").fetchall()
            assert run("--check").returncode != 0, (backend, table)
            with conn:
                conn.execute(f"UPDATE {table} SET {key}=? WHERE rowid=?", (old, rowid))
        conn.close()
        assert run("--check").returncode == 0

    # An intact export must not hide a change to the underlying ledger.
    rows = [json.loads(line) for line in original.splitlines()]
    verdict = rows[1]["verdicts"][0]
    (db,) = (out / "reference").glob("*/v2/lounge.db")
    with sqlite3.connect(db) as conn:
        changed = conn.execute(
            "UPDATE verdicts SET data=json_set(data, '$.decision', 'ask') WHERE id=?",
            (verdict["id"],),
        )
        assert changed.rowcount == 1
    conn.close()
    assert run("--check").returncode != 0

    # Even a matching database and export must agree with the other backend.
    verdict["decision"] = "ask"
    path.write_text("".join(json.dumps(row) + "\n" for row in rows))
    mismatch = run("--check")
    assert mismatch.returncode != 0
    assert "ledger decisions or effects differ" in mismatch.stderr
