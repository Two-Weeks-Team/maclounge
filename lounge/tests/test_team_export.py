import importlib.util
import json
from importlib.metadata import version

import pytest

from cottage.core import Core
from lounge.cli import export, seed, single


def test_team_export(tmp_path):
    assert importlib.util.find_spec("lounge.team_export"), "Missing safe summary"
    from lounge.team_export import export_summary

    ledger = Core(tmp_path / "lounge.db")
    seed(ledger)
    single(ledger)
    path = tmp_path / "runs.jsonl"
    export(ledger, path)
    rows = [json.loads(line) for line in path.read_text().splitlines()]
    event = next(row for row in rows if "event" in row)
    secrets = [
        "가상 대화 내용",
        "/private/example/file",
        "QA phone name",
        "contact@example.invalid",
        "token-placeholder-123",
    ]
    event["event"]["subject"] = secrets[0]
    event["event"]["payload"]["path"] = secrets[1]
    event["event"]["payload"]["device"] = secrets[2]
    event["verdicts"][0]["rationale"] = secrets[3]
    event["receipts"][0]["result"]["build"] = secrets[4]
    before = json.dumps(rows, ensure_ascii=False)
    report = export_summary(iter(rows))
    assert report == {
        "schema": "lounge.summary.v1",
        "outcome": "mock_receipts",
        "count": 1,
        "build": version("lounge"),
    }
    assert json.dumps(rows, ensure_ascii=False) == before
    for secret in secrets:
        assert secret in before
        assert secret not in json.dumps(report, ensure_ascii=False)

    for bad in (
        {"schema": "future"},
        {**event, "schema": "future"},
        {**event, "event": {}},
        {"graph_versions": {}},
        None,
    ):
        with pytest.raises(ValueError):
            export_summary([*rows, bad])
    with pytest.raises(ValueError):
        export_summary([])
    event["receipts"][0]["state"] = "unknown"
    assert export_summary(rows)["outcome"] == "unconfirmed"
    event["receipts"][0]["state"] = "done"
    event["receipts"][0]["result"]["mock"] = False
    assert export_summary(rows)["outcome"] == "unconfirmed"
