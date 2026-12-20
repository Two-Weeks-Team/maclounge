"""Replay the filmed Q14 correction through the real graph, with no provider calls."""

import hashlib
import json
from pathlib import Path

import pytest
from cottage.core import Core, stamp
from lounge import agent
from lounge.connections import grant_mcp, revoke_mcp
from lounge.executor import tick
from lounge.runner import resolve, seed, unsupported
from lounge.service import cycle
from test_connectors import mcp_server, synthetic_mcp
from test_live_cases import CASES, prior
from test_retrieval import Scripted
from test_revisions import approve

TAPE = Path(__file__).parent / "fixtures" / "deadline.jsonl"
DRAFT = "1eb4597c43c7213da6ced36e96d84b4dae8b9c37863cb0e6231b06ecbdeb18cb"


def recorded_steps(ledger, event_id):
    """Resolve recorded source names to fresh ledger IDs, without changing quotes."""

    def bind(call):
        def arguments(_answers):
            rows = ledger.trace(event_id)["evidence"]
            ids = {e["source_ref"]: e["id"] for e in rows}
            assert len(ids) == len(rows), "ambiguous evidence source"
            args = dict(call["args"])
            if "evidence_ids" in args:
                args["evidence_ids"] = [ids[key] for key in args["evidence_ids"]]
            if "claims" in args:
                args["claims"] = [
                    dict(a, evidence_id=ids[a["evidence_id"]]) for a in args["claims"]
                ]
            return args

        return call["name"], arguments

    return [bind(json.loads(line)) for line in TAPE.read_text().splitlines()]


@pytest.mark.parametrize("backend", ["rust", "ref"])
def test_deadline_replay(tmp_path, monkeypatch, backend):
    case = CASES["q14"]
    ledger = Core(tmp_path / "replay.db", backend)
    seed(ledger)
    old, receipt = prior(ledger, case["prior"])
    _, event = ledger.ingest(case["event"])
    assert ledger.get("receipts", receipt["id"])["state"] == "blocked"
    with pytest.raises(ValueError):
        approve(ledger, old)

    steps = recorded_steps(ledger, event["id"])
    monkeypatch.setenv("LOUNGE_MODEL", "apple:foundation")
    monkeypatch.setenv("LOUNGE_MODEL_ROUTES", "{}")
    monkeypatch.setenv("LOUNGE_MODEL_JOURNAL", str(tmp_path / "attempts.jsonl"))
    from lounge import foundation

    monkeypatch.setattr(foundation, "available", lambda: None)
    monkeypatch.setattr(agent, "live_model", lambda name=None: Scripted(steps=steps))
    reads = []
    sources = case["mcp"]
    with mcp_server(
        monkeypatch, synthetic_mcp(reads, mail=sources["mail"], calendar=sources["cal"])
    ):
        grant_mcp(ledger, case["event"]["payload"]["source_account"])
        try:
            cycle(ledger, "live")
        finally:
            revoke_mcp(ledger)

    trace = ledger.trace(event["id"])
    assert [read[0] for read in reads] == ["calendar", "mail"]
    assert [t["name"] for t in trace["tools"] if t["phase"] == "call"] == [
        "choose_route",
        *[name for name, _ in steps],
    ]
    (draft,) = trace["drafts"]
    (request,) = trace["approval_requests"]
    data = (tmp_path / draft["path"].lstrip("/")).read_bytes()
    assert hashlib.sha256(data).hexdigest() == draft["sha256"] == DRAFT
    args = request["args"]
    assert args["to"] == old["args"]["to"] and "22일" in old["args"]["body"]
    assert args["body"].strip() == data.decode().strip()
    assert "27일" in args["body"] and "22일" not in args["body"]
    (verdict,) = trace["verdicts"]
    assert not verdict.get("claim_problems") and verdict["decision"] == "act"
    assert any(
        e["source_ref"] == "read_mail"
        and e["id"] == claim["evidence_id"]
        and e["id"] in verdict["evidence_ids"]
        and "27일" in claim["quote"]
        and claim["quote"] in e["excerpt"]
        for claim in verdict["claims"]
        for e in trace["evidence"]
    )
    assert not trace["approval_decisions"] and not trace["receipts"]

    # The viewer tries the stale date, then edits the wording and declines the reply.
    stale = dict(args, body=args["body"].replace("27일", "22일"))
    assert unsupported(ledger, dict(request, args=stale))
    revised = dict(
        args,
        body="안녕하세요.\n\n회의에서 정한 대로 서윤 담당자가 12월 27일까지 교정표를 전달할 예정입니다.\n\n감사합니다.",
    )
    assert not unsupported(ledger, dict(request, args=revised))
    current = resolve(ledger, request, "edit", edited_args=revised)
    assert current["digest"] != request["digest"] and current["id"] != request["id"]
    assert ledger.wait_decision(request["id"])["type"] == "edit"
    with pytest.raises(ValueError):
        approve(ledger, request)
    assert not ledger.wait_decision(current["id"])
    resolve(ledger, current, "reject")
    with pytest.raises(ValueError):
        approve(ledger, current)
    assert not tick(ledger, stamp(days=1))
    assert ledger.wait_decision(current["id"])["type"] == "reject"
    assert ledger.get("receipts", receipt["id"])["state"] == "blocked"
    assert not ledger.trace(event["id"])["receipts"]
    assert not list((tmp_path / "mock").glob("*.json"))
    print(
        f"{backend} old=blocked date=Dec27 decision=reject new_receipts=0 draft={DRAFT}"
    )
