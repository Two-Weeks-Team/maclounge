"""Disk pressure from the Mac: the lounge looks into why, reading only what the Mac sent, and proposes nothing to run."""

import json

import pytest
from cottage.core import Core
from lounge import agent
from lounge.graph.spec import GraphError, validate
from lounge.replay import ReplayChatModel
from lounge.runner import ROOT, seed
from lounge.service import cycle

PRESSURE = "\n".join(
    [
        "단계: 경고 (회차 1a2b3c4d, 정책 판본 1)",
        "여유: 19.96GB / 전체 994.66GB (2.0%)",
        "사유: 여유가 전체의 5% 이하 (경고)",
        "추세: 최근 1시간 기준 시간당 5.00GB 감소, 약 4.0시간 뒤 소진 예상",
    ]
)
JOBS = "\n".join(
    [
        "진행 중: maclounge · xcodebuild · 26, 예상 15.00GB, 지금까지 5.00GB 사용",
        "진행 중 작업의 남은 예상 사용량: 10.00GB",
        "완료: maclounge · xcodebuild · 26, 최대 14.20GB 사용, 성공",
    ]
)
UNKNOWN = "작업 기록: 읽지 못함 (진행 중 작업과 이력 모두 미상)"


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "db", request.param)
    seed(c)
    return c


def pressure(c, jobs=JOBS):
    return c.ingest(
        dict(
            source="mac_storage",
            kind="storage_pressure",
            subject="Disk Space Warning: 19.96 GB Free (2.0%)",
            payload=dict(
                external_id="storage:1a2b3c4d:3",
                stage=3,
                read_disk_pressure=PRESSURE,
                read_storage_jobs=jobs,
            ),
        )
    )[1]


def scripted(monkeypatch, calls):
    built = []

    def model(*args, **kw):
        built.append(1)
        return ReplayChatModel(calls=[list(x) for x in calls])

    monkeypatch.setattr(agent, "live_model", model)
    return built


def act(summary):
    return [
        ["read_prior_state", {}],
        ["read_disk_pressure", {}],
        ["read_storage_jobs", {}],
        [
            "submit_verdict",
            dict(
                decision="act",
                reason_code="other",
                rationale="진행 중 빌드가 남은 공간을 더 쓸 수 있습니다.",
                evidence_ids=["$source"],
            ),
        ],
        ["write_draft", dict(kind="summary", content=summary)],
    ]


def tools_called(c, eid):
    return [
        r["name"]
        for r in c.data("SELECT data FROM tools WHERE event=? ORDER BY rowid", eid)
        if r.get("phase") == "call"
    ]


def test_the_flow_reads_only_what_the_mac_sent_and_has_nothing_to_run():
    spec = json.loads((ROOT / "flows" / "storage.json").read_text())
    validate(spec)
    (node,) = [n for n in spec["nodes"] if n["type"] == "agent"]
    assert node["params"]["tools"] == ["read_disk_pressure", "read_storage_jobs"]
    assert node["params"]["actions"] == []
    assert not [n for n in spec["nodes"] if n["type"] in ("approval", "action")]
    bad = json.loads(json.dumps(spec))
    bad["nodes"][1]["params"]["tools"].append("delete_files")
    with pytest.raises(GraphError):
        validate(bad)


def test_a_warning_is_explained_from_the_numbers_read(c, monkeypatch):
    scripted(
        monkeypatch,
        act(
            "경고: 여유 19.96GB (2.0%).\n"
            "원인 후보: 진행 중 xcodebuild가 10.00GB를 더 쓸 수 있습니다.\n"
            "디스크 공간 검사에서 빌드 산출물을 먼저 보세요."
        ),
    )
    e = pressure(c)
    for _ in range(3):
        cycle(c, "live")
    t = c.trace(e["id"])
    (v,) = t["verdicts"]
    assert v["decision"] == "act"
    assert [d["type"] for d in t["drafts"]] == ["summary"]
    assert not t["approval_requests"] and not t["receipts"]
    refs = {
        json.loads(r[0])["source_ref"]
        for r in c.q("SELECT data FROM evidence WHERE event=?", e["id"])
    }
    assert {"read_disk_pressure", "read_storage_jobs"} <= refs
    assert "read_disk_pressure" in tools_called(c, e["id"])
    cards = [f["body"] for f in c.next_bridge(0, 1000) if f["type"] == "card"]
    assert cards and all(not card.get("actions") for card in cards)


def test_a_size_the_mac_never_sent_is_not_written(c, monkeypatch):
    scripted(
        monkeypatch,
        act("경고: 여유 19.96GB. 원인 후보: 빌드가 30.00GB를 더 쓸 수 있습니다."),
    )
    e = pressure(c)
    for _ in range(3):
        cycle(c, "live")
    t = c.trace(e["id"])
    assert not t["drafts"], "30.00GB is in no sentence the Mac sent"


def test_unread_job_records_are_unknown_and_the_run_holds(c, monkeypatch):
    scripted(
        monkeypatch,
        [
            ["read_prior_state", {}],
            ["read_disk_pressure", {}],
            ["read_storage_jobs", {}],
            [
                "submit_verdict",
                dict(
                    decision="hold",
                    reason_code="info_missing",
                    rationale="작업 기록을 읽지 못해 원인을 정하지 않습니다.",
                    evidence_ids=["$source"],
                ),
            ],
        ],
    )
    e = pressure(c, jobs=UNKNOWN)
    for _ in range(3):
        cycle(c, "live")
    t = c.trace(e["id"])
    assert [v["decision"] for v in t["verdicts"]] == ["hold"]
    assert not t["drafts"] and not t["approval_requests"]


def test_a_verdict_before_reading_is_sent_back(c, monkeypatch):
    scripted(
        monkeypatch,
        [
            [
                "submit_verdict",
                dict(
                    decision="act",
                    reason_code="other",
                    rationale="추측",
                    evidence_ids=[],
                ),
            ],
        ],
    )
    e = pressure(c)
    for _ in range(3):
        cycle(c, "live")
    assert not [v for v in c.trace(e["id"])["verdicts"] if v["decision"] == "act"]


@pytest.mark.parametrize(
    "case,text,reads,shown",
    [
        (
            "control",
            "경고: 여유 19.96GB (2.0%). 진행 중 xcodebuild가 10.00GB를 더 쓸 수 있습니다.",
            "both",
            True,
        ),
        (
            "hours",
            "경고: 여유 19.96GB (2.0%). 약 4시간 뒤 소진 예상입니다.",
            "both",
            True,
        ),
        ("limit", "여유가 전체의 5% 이하로 내려갔습니다.", "both", True),
        ("swapped", "경고: 여유 994.66GB / 전체 19.96GB (2.0%).", "both", False),
        ("limit as now", "경고: 현재 여유 19.96GB (5%).", "both", False),
        (
            "other hours",
            "경고: 여유 19.96GB. 약 99시간 뒤 소진 예상입니다.",
            "both",
            False,
        ),
        (
            "blamed unknown",
            "경고: 여유 19.96GB. 진행 중인 빌드 작업이 원인입니다.",
            "unknown",
            False,
        ),
        (
            "named unread",
            "경고: 여유 19.96GB. 진행 중인 xcodebuild가 원인입니다.",
            "pressure",
            False,
        ),
        (
            "removal",
            "경고: 여유 19.96GB. 휴지통을 비우고 빌드 폴더를 삭제하세요.",
            "both",
            False,
        ),
        (
            "not removal",
            "경고: 여유 19.96GB. 라운지는 파일을 지우지 않습니다.",
            "both",
            True,
        ),
    ],
)
def test_a_report_says_each_number_in_its_own_role(
    c, monkeypatch, case, text, reads, shown
):
    calls = act(text)
    if reads == "pressure":
        calls = [x for x in calls if x[0] != "read_storage_jobs"]
    scripted(monkeypatch, calls)
    e = pressure(c, UNKNOWN if reads == "unknown" else JOBS)
    for _ in range(3):
        cycle(c, "live")
    t = c.trace(e["id"])
    assert bool(t["drafts"]) is shown, case
    assert not t["approval_requests"] and not t["receipts"]


def test_a_rationale_with_a_number_not_read_is_sent_back_then_not_shown(c, monkeypatch):
    wrong = dict(
        decision="act",
        reason_code="other",
        rationale="xcodebuild가 전체 사용량 26.00GB 중 상당 부분입니다.",
        evidence_ids=["$source"],
    )
    right = dict(wrong, rationale="진행 중 빌드가 10.00GB를 더 쓸 수 있습니다.")
    calls = act("경고: 여유 19.96GB (2.0%).")
    scripted(
        monkeypatch,
        calls[:3] + [["submit_verdict", wrong], ["submit_verdict", right]] + calls[4:],
    )
    e = pressure(c)
    for _ in range(3):
        cycle(c, "live")
    t = c.trace(e["id"])
    assert [v["rationale"] for v in t["verdicts"]] == [right["rationale"]]
    assert t["drafts"]


def test_a_rationale_wrong_twice_is_held_without_its_words(c, monkeypatch):
    wrong = dict(
        decision="act",
        reason_code="other",
        rationale="여유 994.66GB입니다.",
        evidence_ids=["$source"],
    )
    calls = act("경고: 여유 19.96GB (2.0%).")
    scripted(
        monkeypatch, calls[:3] + [["submit_verdict", wrong], ["submit_verdict", wrong]]
    )
    e = pressure(c)
    for _ in range(3):
        cycle(c, "live")
    (v,) = c.trace(e["id"])["verdicts"]
    assert v["decision"] == "hold" and "994.66" not in v["rationale"]
