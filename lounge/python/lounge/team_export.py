"""Reduce a local runs.jsonl to counts. No input strings go into the report."""

import argparse
from functools import cache
from importlib.metadata import version
import json
from pathlib import Path

from jsonschema import Draft202012Validator

from cottage.core import TABLES
from .paths import ROOT

# lounge.cli.export writes unversioned event traces followed by flow history.
TRACE = {"event", "bridge", *TABLES}
HISTORY = {"graph_versions", "graph_proposals", "graph_proposal_decisions"}


@cache
def _validator(name):
    schema = json.loads((ROOT / "schemas" / f"{name}.json").read_text())
    return Draft202012Validator(schema)


def _receipts(row):
    if not isinstance(row, dict):
        raise ValueError("Expected an export record")
    if len(row) == 1 and row.keys() <= HISTORY:
        name, value = next(iter(row.items()))
        if not _validator(name).is_valid(value):
            raise ValueError("Invalid flow history")
        return None
    if row.keys() != TRACE or not _validator("event").is_valid(row["event"]):
        raise ValueError("Unsupported trace format")
    if not isinstance(row["bridge"], list):
        raise ValueError("Invalid bridge history")
    for table in TABLES:
        items = row[table]
        if not isinstance(items, list) or not all(
            _validator(table).is_valid(v) for v in items
        ):
            raise ValueError("Invalid trace entry")
    return row["receipts"]


def export_summary(rows) -> dict:
    """Count mock receipts without claiming execution or parity."""
    events = count = 0
    outcome = "no_receipts"
    for row in rows:
        receipts = _receipts(row)
        if receipts is None:
            continue
        events += 1
        for receipt in receipts:
            count += 1
            if receipt["state"] != "done" or receipt["result"].get("mock") is not True:
                outcome = "unconfirmed"
            elif outcome == "no_receipts":
                outcome = "mock_receipts"
    if not events:
        raise ValueError("No trace records")
    return {
        "schema": "lounge.summary.v1",
        "outcome": outcome,
        "count": count,
        "build": version("lounge"),
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runs", type=Path)
    args = parser.parse_args()
    try:
        with args.runs.open(encoding="utf-8") as data:
            report = export_summary(json.loads(line) for line in data)
    except (OSError, ValueError, TypeError):
        parser.error("Cannot summarize this export. Check the file and its format.")
    print(json.dumps(report))
