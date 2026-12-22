"""Replay the synthetic demo on both local ledgers. No team execution."""

import argparse
from contextlib import closing
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile

LOUNGE = Path(__file__).resolve().parents[1] / "lounge"
# AgentCottage b04e760e354dd6c60161e1166a49d24420bd936a, tests/fixtures/deadline-v1.sha256
DEADLINE_SHA256 = "ce63cd503aee3893b20aa09b8ddb9277fde2cae1c1a06a93cb5337578f809adc"


class ReplayMismatch(ValueError):
    """A comparison failure with a public description and no record content."""


def replay(folder, backend):
    with tempfile.TemporaryDirectory() as home:
        env = dict(
            os.environ,
            LOUNGE_HOME=home,
            LANGSMITH_TRACING="false",
            LANGCHAIN_TRACING_V2="false",
        )
        for key in (
            "LOUNGE_REF",
            "LOUNGE_LIVE_DECISION",
            "LOUNGE_MODEL",
            "PYTHONOPTIMIZE",
        ):
            env.pop(key, None)
        if backend == "ref":
            env["LOUNGE_REF"] = "1"
        # Core otherwise silently falls back to Python if the binding is absent.
        subprocess.run(
            [
                sys.executable,
                "-c",
                "from cottage.core import BACKEND; "
                "import sys; sys.exit(BACKEND != sys.argv[1])",
                backend,
            ],
            env=env,
            cwd=LOUNGE,
            check=True,
        )
        subprocess.run(
            [
                sys.executable,
                "-m",
                "lounge.cli",
                "run",
                "--replay",
                "--fixtures",
                "demo",
                "--out",
                folder,
            ],
            env=env,
            cwd=LOUNGE,
            check=True,
            stdout=subprocess.DEVNULL,
        )


def event_outcome(row, mock):
    from cottage.core import canonical, digest

    # Resolve random IDs locally before comparing the two runs.
    requests = {r["id"]: r for r in row["approval_requests"]}

    def action(item):
        req = requests[item["request_id"]]
        if digest(req) != req["digest"] or req["digest"] != item["digest"]:
            raise ReplayMismatch("approval digest mismatch")
        return req["tool"], req["args"]

    effects = []
    for receipt in row["receipts"]:
        tool, args = action(receipt)
        # The mock executor publishes the canonical request, including per-run IDs.
        expected = canonical(requests[receipt["request_id"]]).encode()
        name = receipt["digest"] + ".json"
        plan = dict(path="mock/" + name, sha256=hashlib.sha256(expected).hexdigest())
        if (
            receipt["idempotency_key"] != receipt["digest"]
            or receipt["plan"] != plan
            or receipt["result"] != dict(mock=True, file=name, **plan)
            or (mock / name).read_bytes() != expected
        ):
            raise ReplayMismatch("mock effect mismatch")
        effects.append((tool, args, receipt["state"]))

    return (
        row["event"]["kind"],
        row["event"]["subject"],
        row["event"]["revision"],
        row["event"]["graph_versions"],
        [(d["type"], d["sha256"]) for d in row["drafts"]],
        [
            (
                v["decision"],
                v["reason_code"],
                v["rationale"],
                v.get("question"),
                v.get("flow_id"),
                v.get("version"),
            )
            for v in row["verdicts"]
        ],
        [(r["tool"], r["args"]) for r in row["approval_requests"]],
        [(d["type"], action(d)) for d in row["approval_decisions"]],
        [r["reason_code"] for r in row["silence_receipts"]],
        effects,
    )


def check_ledger(home, rows):
    from cottage.core import TABLES, canonical, sha
    from cottage.store import active

    db = active(home / "lounge.db")
    # The replay process has exited. A checkpointed Rust store can lack
    # sidecars, which read-only SQLite cannot always recreate on macOS.
    wal = db.with_name(db.name + "-wal")
    mode = "?mode=ro" if wal.exists() and wal.stat().st_size else "?mode=ro&immutable=1"
    with closing(sqlite3.connect(db.as_uri() + mode, uri=True)) as conn:
        # Mirror Core.trace and lounge.cli.export without opening Core for
        # writes. Compare every row in order, including empty collections.
        traces = {}
        for key, dedupe, data in conn.execute(
            "SELECT id, dedupe_key, data FROM events ORDER BY rowid"
        ):
            event = json.loads(data)
            if not key or key != event["id"] or dedupe != event["dedupe_key"]:
                raise ReplayMismatch("event lookup key mismatch")
            traces[key] = dict(event=event, bridge=[], **{t: [] for t in TABLES})

        for table in TABLES:
            # Decisions use request_id as the primary key. The executor
            # also retrieves a receipt by its separate request_id column.
            field = "request_id" if table == "approval_decisions" else "id"
            extra = ", request_id" if table == "receipts" else ""
            for key, event_id, data, *request in conn.execute(
                f"SELECT id, event, data{extra} FROM {table} ORDER BY rowid"
            ):
                item = json.loads(data)
                if (
                    not key
                    or key != item[field]
                    or item.get("event_id", event_id) != event_id
                ):
                    raise ReplayMismatch("trace lookup key mismatch")
                if request and request[0] != item["request_id"]:
                    raise ReplayMismatch("receipt request mismatch")
                traces[event_id][table].append(item)

        # Eventless messages and internal notifications are not exported.
        # Each backend has its own queue and may emit different state updates.
        for event_id, kind, body in conn.execute(
            "SELECT event, kind, body_json FROM bridge_queue WHERE event IS NOT NULL "
            "AND kind IN ('card','cat_state','receipt') ORDER BY seq"
        ):
            traces[event_id]["bridge"].append(dict(type=kind, body=json.loads(body)))

        actual = list(traces.values())
        for flow, version, data in conn.execute(
            "SELECT flow_id, version, data FROM graph_versions ORDER BY rowid"
        ):
            v = json.loads(data)
            if (
                not flow
                or not version
                or (flow, version) != (v["flow_id"], v["version"])
                or sha(canonical(v["spec"])) != v["spec_hash"]
            ):
                raise ReplayMismatch("graph version or definition mismatch")
            actual.append({"graph_versions": v})
        for table, field in (
            ("graph_proposals", "id"),
            ("graph_proposal_decisions", "proposal_id"),
        ):
            for key, data in conn.execute(
                f"SELECT id, data FROM {table} ORDER BY rowid"
            ):
                item = json.loads(data)
                if not key or key != item[field]:
                    raise ReplayMismatch("graph lookup key mismatch")
                actual.append({table: item})
        if canonical(actual) != canonical(rows):
            raise ReplayMismatch("export differs from ledger")


def outcomes(folder):
    export = folder / "runs.jsonl"
    # Ignore inherited optimization flags because the existing checker uses asserts.
    subprocess.run(
        [sys.executable, "-E", LOUNGE / "tests/check_export.py", export], check=True
    )
    (mock,) = folder.glob("*/mock")
    rows = [json.loads(line) for line in export.read_text().splitlines()]
    check_ledger(mock.parent, rows)
    if (
        len(rows) != 27
        or sum("event" in row for row in rows) != 18
        or len(list(mock.iterdir())) != 2
    ):
        raise ReplayMismatch("unexpected demo counts")
    result = []
    for row in rows:
        if "event" in row:
            result.append(event_outcome(row, mock))
        elif "graph_versions" in row:
            v = row["graph_versions"]
            result.append((v["flow_id"], v["version"], v["spec_hash"], v["spec"]))
        elif "graph_proposals" in row:
            p = row["graph_proposals"]
            result.append(
                (p["flow_id"], p["base_version"], p["patch_hash"], p["status"])
            )
        else:
            d = row["graph_proposal_decisions"]
            result.append((d["version"], d["decision"], d["patch"]))
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group(required=True)
    modes.add_argument("--out", type=Path, help="run both ledgers in a new directory")
    modes.add_argument("--check", type=Path, help="recheck a previous output directory")
    args = parser.parse_args()
    os.umask(0o077)
    root = (args.out or args.check).resolve()
    try:
        fixture = LOUNGE / "fixtures/team/deadline-v1.json"
        if hashlib.sha256(fixture.read_bytes()).hexdigest() != DEADLINE_SHA256:
            parser.error("due-01 fixture hash mismatch")
        if args.out:
            root.mkdir(parents=True, exist_ok=False)
            replay(root / "rust", "rust")
            replay(root / "reference", "ref")
        if outcomes(root / "rust") != outcomes(root / "reference"):
            parser.error(
                "ledger decisions or effects differ, including drafts or graph definitions"
            )
    except ReplayMismatch as error:
        parser.error(str(error))
    except subprocess.CalledProcessError:
        if args.check:
            parser.error("export validation failed during --check")
        parser.error(
            "replay or export check failed; check the virtual environment and Rust binding"
        )
    except (OSError, KeyError, ValueError, TypeError, sqlite3.Error):
        if args.check:
            parser.error(
                "cannot verify this directory; check the export, ledgers and mock files"
            )
        parser.error(
            "invalid replay data or output directory; use a new directory for --out"
        )
    print("due-01 hash verified | rust vs reference | differences=0")


if __name__ == "__main__":
    main()
