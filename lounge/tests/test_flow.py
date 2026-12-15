import json

import pytest
from cottage.core import Core, stamp
from lounge.paths import ROOT


@pytest.mark.parametrize("backend", ["ref", "rust"])
@pytest.mark.parametrize("choice", ["approve", "edit", "reject", "cancel", "expired"])
def test_meeting(tmp_path, backend, choice):
    from lounge.executor import tick
    from lounge.runner import handle, resolve, seed

    c = Core(tmp_path / "db", backend)
    seed(c)
    event = json.loads((ROOT / "fixtures/meeting.json").read_text())
    e = handle(c, event, "replay")
    trace = c.trace(e["id"])
    assert trace["verdicts"][0]["decision"] == "act"
    assert [x["name"] for x in trace["tools"]][:5] == [
        "read_prior_state",
        "read_calendar",
        "read_mail",
        "submit_verdict",
        "write_draft",
    ]
    assert "시안" in (tmp_path / trace["drafts"][0]["path"][1:]).read_text()
    (r,) = trace["approval_requests"]
    assert not trace["receipts"] and not tick(c, stamp(days=2))
    if choice == "expired":
        c.q("UPDATE approval_requests SET data=json_set(data,'$.expires_at','2000')")
    if choice == "edit":
        resolve(c, r, "edit", edited_args=dict(r["args"], subject="편집"))
        r = c.trace(e["id"])["approval_requests"][-1]
        assert not tick(c, stamp(days=2))
    resolve(c, r, "reject" if choice == "reject" else "approve")
    if choice == "cancel":
        c.cancel(r["id"])
    assert not tick(c, stamp(seconds=9))
    executed = tick(c, stamp(seconds=11))
    if choice in ("approve", "edit"):
        assert len(executed) == 1 and executed[0]["state"] == "done"
        if choice == "edit":
            assert "편집" in next((tmp_path / "mock").glob("*")).read_text()
    else:
        assert not executed
    assert not tick(c, stamp(days=1))
    handle(c, event, "replay")
    trace = c.trace(e["id"])
    assert len(trace["approval_requests"]) == 1 + (choice == "edit")
    assert trace["silence_receipts"][-1]["reason_code"] == "duplicate"
    assert trace["node_runs"][-1]["outcome"] == "ok"
