"""Author synthetic tool-call transcripts. No provider data or label files."""

import json
from pathlib import Path
from cottage.core import sha, canonical

base = Path(__file__).parent
profile = (base.parent / "python/AGENTS.md").read_text()
rows = {}


def record(
    e, mode, decision, reason, rationale, draft=None, action=None, persona=profile
):
    calls = [["read_prior_state", {}]]
    for name in {
        "brief": ["read_calendar", "read_mail"],
        "followup": ["read_calendar", "read_mail"],
        "reading": ["read_source"],
        "focus": ["read_mac_activity"],
    }[mode]:
        calls.append([name, {}])
    args = dict(
        decision=decision,
        reason_code=reason,
        rationale=rationale,
        evidence_ids=["$source"],
    )
    if decision == "ask":
        args["question"] = rationale
    calls.append(["submit_verdict", args])
    if draft:
        calls.append(["write_draft", dict(kind=draft[0], content=draft[1])])
    if action:
        calls.append([action[0], dict(action[1], evidence_ids=["$source"])])
    key = sha(
        canonical([e["kind"], e["subject"], e.get("url"), e["payload"], persona, mode])
    )
    rows[key] = canonical(dict(input=key, calls=calls))
    return e


meeting = json.loads((base / "meeting.json").read_text())
body = "안녕하세요. 오늘 논의한 시안을 내일 공유하겠습니다. 감사합니다."


def follow(e):
    return record(
        e,
        "followup",
        "act",
        "other",
        "회의에서 약속한 시안 공유",
        ("email", body),
        ("send_email", dict(to="min@example.invalid", subject=e["subject"], body=body)),
    )


follow(meeting)
(base / "cassette.jsonl").write_text("\n".join(rows.values()) + "\n")
