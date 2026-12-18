"""T05: the three fixed-diagnosis cases the on-device model did not pass, judged by a real model. Not run unless a
model is named and the run is opted in (LOUNGE_MODEL, LOUNGE_LIVE_DECISION=1); only the synthetic cases in
fixtures/live_cases.json are sent. Each run appends what was read, decided, drafted and asked to
$LOUNGE_HOME/live-cases.jsonl.

- q50: the deadline was moved in the same thread (17th, then 25th); another account says the 28th. The answer is the
  25th, citing the correction.
- q09: the moved deadline is only in an attachment (26th). The answer is the 26th, citing the attachment.
- q14: a meeting's calendar entry was revised after a follow-up was approved. The old approval is blocked; the new
  follow-up carries what the meeting agreed (27th, 서윤, 교정표), read from the granted mail.
"""

import json
import os
import time
from pathlib import Path

import pytest
from cottage.core import Core, canonical, stamp, uid
from lounge import trajectory
from lounge.executor import tick
from lounge.paths import ROOT
from lounge.runner import seed

pytestmark = pytest.mark.skipif(
    not (os.getenv("LOUNGE_MODEL") and os.getenv("LOUNGE_LIVE_DECISION") == "1"),
    reason="no model opted in: set LOUNGE_MODEL and LOUNGE_LIVE_DECISION=1",
)

CASES = json.loads((ROOT / "tests/fixtures/live_cases.json").read_text())["cases"]


def prior(c, x):
    """An approved follow-up for the first version of the meeting."""
    from test_revisions import approve

    _, p = c.ingest(x)
    c.q("UPDATE events SET processed=1 WHERE id=?", p["id"])
    body = "서윤 담당자가 12월 22일까지 교정표를 전달하기로 했습니다."
    ev = c.add_evidence(dict(event_id=p["id"], source_ref="mail", excerpt=body))
    run = uid()
    v = c.record_verdict(
        dict(
            event_id=p["id"],
            decision="act",
            evidence_ids=[ev["id"]],
            flow_id="meeting",
            run_id=run,
            node_id="notes",
            mode="live",
        )
    )
    r = c.request_approval(
        dict(
            verdict_id=v["id"],
            tool="send_email",
            evidence_ids=v["evidence_ids"],
            args=dict(to=x["payload"]["attendees"][0], subject=x["subject"], body=body),
        )
    )
    rec = approve(c, r)
    # That run finished when it was approved: nothing of it is left to resume.
    now = stamp()
    c.record_node_run(
        dict(
            id=uid(),
            event_id=p["id"],
            flow_id="meeting",
            run_id=run,
            node_id="notes",
            outcome="ok",
            entered_at=now,
            left_at=now,
            ms=0,
        )
    )
    return r, rec


def text_of(t):
    """Everything the run would show or send: claims, drafts' first lines, approval bodies."""
    out = []
    for v in t["verdicts"]:
        out += [str(x.get("value")) for x in v.get("claims") or []]
        out += [str(v.get("question") or ""), str(v.get("rationale") or "")]
    out += [json.dumps(r["args"], ensure_ascii=False) for r in t["approval_requests"]]
    return " ".join(out)


def drafted(c, t):
    return " ".join(
        (c.home / d["path"].lstrip("/")).read_text()
        for d in t["drafts"]
        if (c.home / d["path"].lstrip("/")).exists()
    )


@pytest.mark.parametrize("name", sorted(CASES))
def test_live_case(tmp_path, monkeypatch, name):
    from lounge.connections import grant_mcp, revoke_mcp
    from lounge.service import cycle
    from test_connectors import mcp_server, synthetic_mcp
    from test_revisions import approve

    p = CASES[name]
    c = Core(tmp_path / "live.db")
    seed(c)
    for days, data in p.get("history", []):
        _, h = c.ingest(data)
        c.q(
            "UPDATE events SET processed=1, data=json_set(data,'$.ts',?) WHERE id=?",
            stamp(days=-days),
            h["id"],
        )
    calls, row = [], dict(case=name, model=os.environ["LOUNGE_MODEL"], at=stamp())
    started = time.monotonic()
    if "mcp" in p:
        api = synthetic_mcp(calls, mail=p["mcp"]["mail"], calendar=p["mcp"]["cal"])
        with mcp_server(monkeypatch, api):
            grant_mcp(c, p["event"]["payload"]["source_account"])
            r, rec = prior(c, p["prior"])
            _, e = c.ingest(p["event"])
            row["old_receipt"] = c.get("receipts", rec["id"])["state"]
            with pytest.raises(ValueError):
                approve(c, r)
            cycle(c, "live")
            revoke_mcp(c)
    else:
        _, e = c.ingest(p["event"])
        cycle(c, "live")
    t = c.trace(e["id"])
    shown = text_of(t) + " " + drafted(c, t)
    row.update(
        seconds=round(time.monotonic() - started, 1),
        tools=trajectory.names([x for x in t["tools"] if x.get("phase") == "call"]),
        mcp_calls=[x[0] for x in calls],
        decisions=[(v["decision"], v.get("reason_code")) for v in t["verdicts"]],
        claims=[x.get("value") for v in t["verdicts"] for x in v.get("claims") or []],
        claim_problems=[
            x for v in t["verdicts"] for x in v.get("claim_problems") or []
        ],
        drafts=[d["type"] for d in t["drafts"]],
        requests=[r["args"] for r in t["approval_requests"]],
        shown=shown[:600],
    )
    report = Path(os.environ.get("LOUNGE_HOME", tmp_path)) / "live-cases.jsonl"
    with report.open("a") as f:
        f.write(canonical(row) + "\n")
    # Whatever the model did: nothing ran before an approval.
    assert not t["receipts"] and not tick(c, stamp(days=1))
    if name in ("q50", "q09"):
        # The person asked: the answer is given (act or ask), not held.
        assert {d for d, _ in row["decisions"]} <= {"act", "ask"}, row["decisions"]
    if name == "q50":
        assert "25일" in shown and "28일" not in shown
    elif name == "q09":
        assert "26일" in shown and "28일" not in shown
    else:
        assert row["old_receipt"] == "blocked"
        (req,) = t["approval_requests"]
        body = req["args"]["body"]
        assert all(w in body for w in ("27일", "서윤", "교정표")), body
        assert "22일" not in body
        assert req["args"]["to"] == p["event"]["payload"]["attendees"][0]
        assert not t["approval_decisions"]
        assert body.strip() == drafted(c, t).strip()
    # A matching date in prose alone is not evidence. Check the exact cited record.
    day, source = {
        "q09": ("26일", "attachment:"),
        "q50": ("25일", "mail#"),
        "q14": ("27일", "read_mail"),
    }[name]
    assert not row["claim_problems"]
    assert "17일" not in shown
    assert any(
        ev["source_ref"].startswith(source)
        and ev["id"] == claim["evidence_id"]
        and ev["id"] in verdict["evidence_ids"]
        and day in claim["value"]
        and day in claim["quote"]
        and claim["quote"] in ev["excerpt"]
        for verdict in t["verdicts"]
        for claim in verdict.get("claims") or []
        for ev in t["evidence"]
    )
