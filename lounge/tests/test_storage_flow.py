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
                rationale="Mac 기록의 사유와 작업 기록을 읽고 판단했습니다.",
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


def run(c, calls, monkeypatch, jobs=JOBS):
    scripted(monkeypatch, calls)
    e = pressure(c, jobs)
    for _ in range(3):
        cycle(c, "live")
    return e, c.trace(e["id"])


SUMMARY = "원인 후보: 진행 중 xcodebuild 작업. 디스크 공간 검사에서 빌드 산출물을 먼저 보세요."


def test_a_warning_is_explained_with_the_macs_own_numbers_on_the_card(c, monkeypatch):
    e, t = run(c, act(SUMMARY), monkeypatch)
    (v,) = t["verdicts"]
    assert v["decision"] == "act"
    assert [d["type"] for d in t["drafts"]] == ["summary"]
    assert not t["approval_requests"] and not t["receipts"]
    refs = {
        json.loads(r[0])["source_ref"]
        for r in c.q("SELECT data FROM evidence WHERE event=?", e["id"])
    }
    assert {"read_disk_pressure", "read_storage_jobs"} <= refs
    cards = [f["body"] for f in c.next_bridge(0, 1000) if f["type"] == "card"]
    assert cards and all(not card.get("actions") for card in cards)
    # The numbers on the card are the Mac's reading, not the model's words.
    assert {card["title"] for card in cards} == {
        "Disk Space Warning: 19.96 GB Free (2.0%)"
    }


@pytest.mark.parametrize(
    "case,text,jobs,shown",
    [
        ("control", SUMMARY, JOBS, True),
        ("a version read", "원인 후보: 진행 중 xcodebuild 26 작업.", JOBS, True),
        ("a version not read", "원인 후보: 진행 중 xcodebuild 27 작업.", JOBS, False),
        (
            "a version as an amount",
            "예상 사용량 26, 실제 사용량 5인 작업.",
            JOBS,
            False,
        ),
        ("the device", "Mac의 디스크 공간 검사에서 먼저 보세요.", JOBS, True),
        ("kept", "파일을 지우지 마세요. 디스크 공간 검사에서 먼저 보세요.", JOBS, True),
        ("not removing", "라운지는 파일을 지우지 않습니다.", JOBS, True),
        ("a number", "여유 19.96GB, 디스크 공간 검사에서 먼저 보세요.", JOBS, False),
        (
            "bytes",
            "여유가 이만 육천 바이트 단위가 아니라 26,000 바이트입니다.",
            JOBS,
            False,
        ),
        ("swapped", "전체 19.96GB 중 여유 994.66GB입니다.", JOBS, False),
        ("limit turned", "전체 대비 5% 이상으로 경고입니다.", JOBS, False),
        ("hours", "약 99시간 뒤 소진 예상입니다.", JOBS, False),
        ("removal", "휴지통을 비우고 빌드 폴더를 삭제하세요.", JOBS, False),
        (
            "removal after a no",
            "빌드 파일은 삭제하지 말고 휴지통을 비우세요.",
            JOBS,
            False,
        ),
        ("name not read", "원인 후보: gradle 캐시.", JOBS, False),
    ],
)
def test_a_report_carries_no_numbers_names_or_removal_of_its_own(
    c, monkeypatch, case, text, jobs, shown
):
    _, t = run(c, act(text), monkeypatch, jobs)
    assert bool(t["drafts"]) is shown, case
    assert not t["approval_requests"] and not t["receipts"]


@pytest.mark.parametrize("how", ["unknown", "unread", "unknown running"])
def test_without_a_readable_job_record_the_run_holds_to_look_again(c, monkeypatch, how):
    calls = act("디스크 공간 검사에서 먼저 보세요.")
    if how == "unread":
        calls = [x for x in calls if x[0] != "read_storage_jobs"]
    scripted(monkeypatch, calls)
    e = c.ingest(
        dict(
            source="mac_storage",
            kind="storage_pressure",
            subject="Disk Space Warning: 19.96 GB Free (2.0%)",
            payload=dict(
                external_id="storage:1a2b3c4d:3",
                stage=3,
                read_disk_pressure=PRESSURE,
                read_storage_jobs=UNKNOWN if how == "unknown" else JOBS,
                jobs="unknown" if how == "unknown running" else "known",
            ),
        )
    )[1]
    for _ in range(3):
        cycle(c, "live")
    t = c.trace(e["id"])
    (v,) = t["verdicts"]
    assert v["decision"] == "hold" and v["recheck_at"]
    assert "unavailable" in v["rationale"]
    assert not t["drafts"] and not t["approval_requests"]


def test_a_verdict_before_reading_is_sent_back(c, monkeypatch):
    _, t = run(
        c,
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
        monkeypatch,
    )
    assert not [v for v in t["verdicts"] if v["decision"] == "act"]


def test_a_rationale_with_a_number_is_sent_back_once(c, monkeypatch):
    wrong = dict(
        decision="act",
        reason_code="other",
        rationale="xcodebuild가 26,000 바이트 단위로 관리됩니다.",
        evidence_ids=["$source"],
    )
    right = dict(wrong, rationale="진행 중 빌드가 남은 공간을 더 쓸 수 있습니다.")
    calls = act(SUMMARY)
    _, t = run(
        c,
        calls[:3] + [["submit_verdict", wrong], ["submit_verdict", right]] + calls[4:],
        monkeypatch,
    )
    assert [v["rationale"] for v in t["verdicts"]] == [right["rationale"]]
    assert t["drafts"]


def test_a_rationale_with_numbers_twice_is_replaced_and_the_judgment_stands(
    c, monkeypatch
):
    wrong = dict(
        decision="act",
        reason_code="other",
        rationale="전체 19.96GB 중 여유 994.66GB입니다.",
        evidence_ids=["$source"],
    )
    calls = act(SUMMARY)
    _, t = run(
        c,
        calls[:3] + [["submit_verdict", wrong], ["submit_verdict", wrong]] + calls[4:],
        monkeypatch,
    )
    (v,) = t["verdicts"]
    assert v["decision"] == "act" and "994.66" not in v["rationale"]
    assert t["drafts"]


def test_a_rationale_wrong_twice_is_held_without_its_words(c, monkeypatch):
    wrong = dict(
        decision="act",
        reason_code="other",
        rationale="휴지통을 비우면 됩니다.",
        evidence_ids=["$source"],
    )
    calls = act(SUMMARY)
    _, t = run(
        c,
        calls[:3] + [["submit_verdict", wrong], ["submit_verdict", wrong]],
        monkeypatch,
    )
    (v,) = t["verdicts"]
    assert v["decision"] == "hold" and "휴지통" not in v["rationale"]
    assert not t["drafts"]


NO_JOBS = "진행 중 작업: 없음\n진행 중 작업의 남은 예상 사용량: 0.00GB\n최근 완료 작업: 기록 없음"
DONE_ONLY = "진행 중 작업: 없음\n진행 중 작업의 남은 예상 사용량: 0.00GB\n완료: maclounge · xcodebuild · 26, 최대 14.20GB 사용, 성공"


def written(c, t):
    (d,) = t["drafts"]
    return (c.home / d["path"].lstrip("/")).read_text()


@pytest.mark.parametrize(
    "jobs,text,shown",
    [
        (NO_JOBS, "진행 중인 빌드가 원인입니다. 빌드 결과를 확인하세요.", False),
        (NO_JOBS, "Mac의 디스크 공간 검사에서 큰 폴더부터 보세요.", True),
        (JOBS, "진행 중인 xcodebuild 작업이 원인 후보입니다.", True),
        (DONE_ONLY, "진행 중인 xcodebuild가 원인입니다.", False),
        (DONE_ONLY, "최근 완료된 xcodebuild 작업의 산출물이 원인 후보입니다.", True),
        (NO_JOBS, "최근 완료된 빌드 작업을 확인하세요.", False),
    ],
)
def test_a_record_read_with_no_job_in_it_blames_no_job(
    c, monkeypatch, jobs, text, shown
):
    _, t = run(c, act(text), monkeypatch, jobs)
    assert bool(t["drafts"]) is shown


@pytest.mark.parametrize(
    "jobs,candidate,next_step",
    [
        (
            JOBS,
            "원인 후보 (Mac 작업 기록): 진행 중 maclounge · xcodebuild · 26",
            "이 작업의 빌드 산출물부터",
        ),
        (
            DONE_ONLY,
            "원인 후보 (Mac 작업 기록): 최근 완료 maclounge · xcodebuild · 26",
            "남긴 산출물부터",
        ),
        (NO_JOBS, "원인 후보: 작업 기록에 없음", "큰 폴더부터"),
    ],
)
def test_every_report_names_a_candidate_from_the_record_and_what_to_look_at(
    c, monkeypatch, jobs, candidate, next_step
):
    _, t = run(c, act("Mac의 디스크 공간 검사에서 먼저 보세요."), monkeypatch, jobs)
    text = written(c, t)
    assert candidate in text and next_step in text
    assert "사유: 여유가 전체의 5% 이하 (경고)" in text and "추세:" in text


MIXED = JOBS.replace("완료: maclounge · xcodebuild", "완료: maclounge · gradle")


@pytest.mark.parametrize(
    "text,shown",
    [
        ("진행 중인 xcodebuild 작업의 산출물을 먼저 확인하세요.", True),
        ("최근 완료된 gradle 작업의 산출물을 먼저 확인하세요.", True),
        ("진행 중인 gradle 작업이 원인입니다.", False),
        ("최근 완료된 xcodebuild 작업이 원인입니다.", False),
        ("진행 중인 xcodebuild와 최근 완료된 gradle 작업을 먼저 확인하세요.", True),
        ("진행 중인 gradle, 최근 완료된 xcodebuild 작업을 확인하세요.", False),
    ],
)
def test_each_job_named_keeps_its_own_state(c, monkeypatch, text, shown):
    assert (
        "진행 중: maclounge · xcodebuild" in MIXED
        and "완료: maclounge · gradle" in MIXED
    )
    _, t = run(c, act(text), monkeypatch, MIXED)
    assert bool(t["drafts"]) is shown


def test_unrecorded_mac_pressure_in_replay_is_visible_without_inference(c, monkeypatch):
    built = scripted(monkeypatch, [])
    e = pressure(c)
    cycle(c, "replay")
    t = c.trace(e["id"])
    (v,) = t["verdicts"]
    assert (v["decision"], v["reason_code"], v["mode"]) == (
        "hold",
        "info_missing",
        "replay",
    )
    assert v["evidence_ids"] and "no recorded investigation" in v["rationale"]
    assert not built and not t["approval_requests"] and not t["receipts"]
    assert c.q("SELECT processed FROM events WHERE id=?", e["id"])[0][0] == 1
