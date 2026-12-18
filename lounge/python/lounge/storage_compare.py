"""T07 storage comparison: the fixed 15 GB watch, the stepwise share-and-trend pressure, and the lounge's follow-up on
a raised alert with and without the extra job-record lookup, on the same synthetic disk records
(quality/storage_series.json). Kept apart from the six cleanup cases of the local evaluation.

The two Mac policies run in Swift (Tests/MacLoungeKitTests/StoragePolicyComparisonTests.swift) and write what they
raised; this module scores them against each case's label, then runs the storage flow on each raised alert on both
ledgers with a scripted model (replay, not a live model) and records its tool calls, returns and decision.
"""

import json
from contextlib import contextmanager
from pathlib import Path

from cottage.core import Core

from .paths import ROOT

FIXTURE = ROOT / "quality" / "storage_series.json"
# What the records are: a fixed 5-second sample of synthetic disks, not a device measurement.
SAMPLE = "합성 기록 5초 표본 (실제 기기 측정 아님)"
STAGES = dict(attention="주의", caution="부족", warning="경고", urgent="긴급")
JOBS = "\n".join(
    [
        "진행 중: maclounge · xcodebuild · 26, 예상 15.00GB, 지금까지 5.00GB 사용",
        "진행 중 작업의 남은 예상 사용량: 10.00GB",
        "완료: maclounge · xcodebuild · 26, 최대 14.20GB 사용, 성공",
    ]
)
UNKNOWN = "작업 기록: 읽지 못함 (진행 중 작업과 이력 모두 미상)"


def cases():
    return json.loads(FIXTURE.read_text())["cases"]


def score(case, marks):
    """One policy on one case: whether its first alert matches the label, when, how many stage raises it made in all,
    how many raised a stage already raised in the same stretch, whether it took it back, and how far its run-out
    forecast missed. `due` is when the case crosses 8 GB free; `empty_at` when it would run out."""
    expect = case["expect"]
    raised = [m for m in marks if m["change"] == "raised"]
    ended = [m for m in marks if m["change"] == "ended"]
    first = raised[0] if raised else None
    # Raised again at a stage already raised in the same stretch (no end between): the same alert seen twice.
    same_stage, seen = 0, set()
    for m in marks:
        if m["change"] == "ended":
            seen = set()
        elif m["change"] == "raised":
            key = m.get("stage") or "fixed"
            same_stage += key in seen
            seen.add(key)
    forecast = next((m for m in marks if m.get("runsOut") is not None), None)
    return dict(
        fired=bool(first),
        expected=expect["alert"],
        correct=bool(first) == expect["alert"],
        retracted=bool(first and ended and ended[-1]["t"] > first["t"]),
        first_at=first and first["t"],
        lead_s=(expect["due"] - first["t"]) if first and "due" in expect else None,
        raises=len(raised),
        stages=[m.get("stage") for m in raised],
        same_stage_repeats=same_stage,
        forecast_error_s=(
            abs(forecast["t"] + forecast["runsOut"] - expect["empty_at"])
            if forecast and "empty_at" in expect
            else None
        ),
    )


def pressure_text(case, mark):
    free, total = mark["free"] / 1e9, case["total"] / 1e9
    stage = STAGES.get(mark.get("stage"), mark.get("stage") or "고정 기준")
    lines = [
        f"단계: {stage} (합성 사례 {case['id']}, 정책 판본 {mark.get('policy', 1)})",
        f"여유: {free:.2f}GB / 전체 {total:.2f}GB ({free / total * 100:.1f}%)",
    ]
    if mark.get("runsOut"):
        lines.append(f"추세: 약 {mark['runsOut'] / 3600:.1f}시간 뒤 소진 예상")
    return "\n".join(lines)


SCRIPTS = dict(
    lookup=["read_prior_state", "read_disk_pressure", "read_storage_jobs"],
    no_lookup=["read_prior_state", "read_disk_pressure"],
)
SUMMARY = "원인 후보: 진행 중 xcodebuild 작업. 디스크 공간 검사에서 빌드 산출물을 먼저 보세요."


def script(variant):
    return [[name, {}] for name in SCRIPTS[variant]] + [
        [
            "submit_verdict",
            dict(
                decision="act",
                reason_code="other",
                rationale="Mac 기록의 사유와 작업 기록을 읽고 판단했습니다.",
                evidence_ids=["$source"],
            ),
        ],
        ["write_draft", dict(kind="summary", content=SUMMARY)],
    ]


@contextmanager
def scripted(variant):
    """The live storage flow with a scripted model and Apple's on-device route configured; nothing is called."""
    import os

    from . import agent, foundation
    from .replay import ReplayChatModel

    saved = (agent.live_model, foundation.available, os.environ.get("LOUNGE_MODEL"))
    agent.live_model = lambda *a, **k: ReplayChatModel(calls=script(variant))
    foundation.available = lambda: None
    os.environ["LOUNGE_MODEL"] = "apple:foundation"
    try:
        yield
    finally:
        agent.live_model, foundation.available = saved[0], saved[1]
        if saved[2] is None:
            os.environ.pop("LOUNGE_MODEL", None)
        else:
            os.environ["LOUNGE_MODEL"] = saved[2]


def follow_up(folder, backend, case, mark, variant):
    """The storage flow on one raised alert, on one ledger: what it called, what came back and what it decided."""
    from .runner import seed
    from .service import cycle

    c = Core(Path(folder) / f"{case['id']}-{variant}-{backend}.db", backend)
    seed(c)
    known = case.get("jobs") == "known"
    with scripted(variant):
        e = c.ingest(
            dict(
                source="mac_storage",
                kind="storage_pressure",
                subject=f"Disk Space {case['id']}",
                payload=dict(
                    external_id=f"storage:{case['id']}:{mark['t']}",
                    read_disk_pressure=pressure_text(case, mark),
                    read_storage_jobs=JOBS if known else UNKNOWN,
                ),
            )
        )[1]
        for _ in range(3):
            cycle(c, "live")
    t = c.trace(e["id"])
    rows = c.data("SELECT data FROM tools WHERE event=? ORDER BY rowid", e["id"])
    v = t["verdicts"][-1] if t["verdicts"] else None
    expected = "act" if variant == "lookup" and known else "hold"
    return dict(
        case=case["id"],
        variant=variant,
        backend=backend,
        kind="replay (scripted model)",
        calls=[r["name"] for r in rows if r.get("phase") == "call"],
        returns={r["name"]: r["status"] for r in rows if r.get("phase") == "return"},
        decision=v and v["decision"],
        reason=v and v["reason_code"],
        expected=expected,
        correct=bool(v) and v["decision"] == expected,
        drafts=len(t["drafts"]),
        receipts=len(t["receipts"]),
    )


def compare(swift_results, folder):
    """Every case under every path: the two Mac policies scored on their first alert and on every stage raise, and
    the follow-up run on every stepwise raise (the Mac tells the lounge on each), with and without the extra lookup,
    on both ledgers."""
    by = {r["id"]: r for r in swift_results}
    out = dict(spec="lounge.storage_compare/v1", sample=SAMPLE, cases=[], follow_up=[])
    for case in cases():
        r = by[case["id"]]
        out["cases"].append(
            dict(
                id=case["id"],
                note=case.get("note"),
                fixed=score(case, r["fixed"]),
                stepwise=score(case, r["stepwise"]),
            )
        )
        raises = [m for m in r["stepwise"] if m["change"] == "raised"]
        for n, mark in enumerate(raises):
            for variant in SCRIPTS:
                for backend in ("ref", "rust"):
                    row = follow_up(folder, backend, case, mark, variant)
                    out["follow_up"].append(
                        dict(row, at=mark["t"], stage=mark.get("stage"), first=n == 0)
                    )
    for path in ("fixed", "stepwise"):
        rows = [c[path] for c in out["cases"]]
        out[path] = dict(
            first_alert_correct=sum(r["correct"] for r in rows),
            cases=len(rows),
            raises=sum(r["raises"] for r in rows),
            same_stage_repeats=sum(r["same_stage_repeats"] for r in rows),
            missed=[
                c["id"]
                for c in out["cases"]
                if c[path]["expected"] and not c[path]["fired"]
            ],
            false_alarms=[
                c["id"]
                for c in out["cases"]
                if not c[path]["expected"] and c[path]["fired"]
            ],
        )
    for variant in SCRIPTS:
        rows = [f for f in out["follow_up"] if f["variant"] == variant]
        out[variant] = dict(
            correct=sum(f["correct"] for f in rows),
            runs=len(rows),
            first_raise_runs=sum(f["first"] for f in rows),
        )
    return out


def main(argv=None):
    import sys
    import tempfile

    args = argv or sys.argv[1:]
    swift_out, dest = Path(args[0]), Path(args[1])
    with tempfile.TemporaryDirectory() as folder:
        result = compare(json.loads(swift_out.read_text()), folder)
    dest.write_text(json.dumps(result, ensure_ascii=False, indent=1))
    print(
        json.dumps(
            {k: result[k] for k in ("fixed", "stepwise", "lookup", "no_lookup")},
            ensure_ascii=False,
        )
    )


if __name__ == "__main__":
    main()
