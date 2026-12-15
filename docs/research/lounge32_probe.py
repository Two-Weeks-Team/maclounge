"""Offline observations for MacLounge #32. Use PYTHONPATH=<target>/lounge/python."""
from copy import deepcopy
import json
from pathlib import Path
import argparse
import tempfile

from cottage.core import Core, stamp
from lounge.agent import preset
from lounge.executor import tick
from lounge.paths import ROOT
from lounge.replay import lookup
from lounge.runner import handle, resolve, seed
from lounge.sources import calendar


def run(folder, backend):
    base = json.loads((ROOT / "fixtures/meeting.json").read_text())
    tests = {}
    for label, change in [
        ("exact_repeat", {}),
        ("deadline_changed", {"read_mail": "정정합니다. 시안 공유는 다음 주 수요일로 미룹니다."}),
        ("already_replied", {"read_mail": "이미 회신했습니다. 추가 발송은 필요 없습니다."}),
        ("recipient_removed", {"attendees": [], "read_calendar": "시안 검토 · 민 참석 취소"}),
    ]:
        home = folder / label
        home.mkdir()
        db = Core(home / "check.db", backend=backend)
        seed(db)
        event = handle(db, base, "replay")
        request, = db.trace(event["id"])["approval_requests"]
        item = deepcopy(base)
        item["payload"].update(change)
        kind, found = db.ingest(item)
        prior = db.trace(event["id"])
        result = dict(ingest=kind, same_id=found["id"] == event["id"],
                      decisions=[v["decision"] for v in prior["verdicts"]])
        if kind == "Duplicate":
            resolve(db, request, "approve")
            receipts = tick(db, stamp(seconds=11))  # Default file mock, no external send
            result["approved_original_mock"] = [
                [r["state"], r["result"].get("mock")] for r in receipts
            ]
        tests[label] = result
    result = dict(backend=backend, inputs=tests, original_body=request["args"]["body"])
    for suffix in ("", "\n사내 회의에서는 항상 메모만 남긴다."):
        try:
            lookup(base, preset(db) + suffix, "followup")
            status = "found"
        except ValueError as exc:
            if not str(exc).startswith("cassette miss"):
                raise
            status = "cassette miss"
        result["changed_profile" if suffix else "base_profile"] = status
    db = Core(folder / "inputs.db", backend=backend)
    seed(db)
    row = dict(id="audit-A", title="같은 회의", attendees=["a@example.invalid"],
               start="2026-12-15T01:00:00Z", end="2026-12-15T02:00:00Z")

    def receive(data):
        e, = calendar("2026-12-15T01:30:00Z", "2026-12-15T02:01:00Z", [data])
        return db.ingest(e)[0]

    result["calendar_original_then_new_attendee"] = [
        receive(row), receive(dict(row, attendees=["b@example.invalid"]))
    ]
    fresh = dict(source="feed", kind="posting", subject="접수", url="https://example.invalid/a")
    result["posting_original_then_deadline_change"] = [
        db.ingest(dict(fresh, payload=dict(text=s)))[0] for s in ("12월 20일 마감", "12월 17일 마감")
    ]
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--ref-only", action="store_true")
    parser.add_argument("traces", nargs="*")
    args = parser.parse_args()
    for name in (("ref",) if args.ref_only else ("ref", "rust")):
        with tempfile.TemporaryDirectory() as temp:
            print(json.dumps(run(Path(temp), name), ensure_ascii=False))
    for path in args.traces:
        data = [json.loads(line) for line in Path(path).read_text().splitlines()]
        history = [e["excerpt"] for r in data for e in r.get("evidence", []) if e["source_ref"] == "prior"]
        print(json.dumps(dict(trace=Path(path).name, rows=len(data), events=sum("event" in r for r in data),
                              prior=len(history), empty=history.count("[]"))))
