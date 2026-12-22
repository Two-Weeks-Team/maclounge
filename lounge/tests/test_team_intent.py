from collections import Counter
import json
from pathlib import Path

TEAM = Path(__file__).resolve().parents[1] / "fixtures/team"
CASES = TEAM / "intents-ko.json"
KINDS = "question exploration instruction approval agreement defer cancel delegation".split()
ACTIONS = {"answer", "clarify", "propose", "review", "defer", "cancel"}


def test_intent_cases():
    assert CASES.is_file(), "Missing the fixed Korean conversation cases"
    data = json.loads(CASES.read_text())
    due = json.loads((TEAM / "deadline-v1.json").read_text())
    assert data["case_id"] == due["case_id"]
    assert data["revision"] == due["expected"]["current_revision"] == 2
    assert data["roles"] == {
        "researcher": ["read", "propose"],
        "reviewer": ["read", "propose"],
        "executor": ["save"],
        "observer": ["readback"],
    }
    cases = data["cases"]
    assert len(cases) == len({c["id"] for c in cases}) == 48
    assert Counter(c["expected"]["kind"] for c in cases) == dict.fromkeys(KINDS, 6)
    assert {c["role"] for c in cases} == set(data["roles"])
    for c in cases:
        assert c["room"] and c["sender"] and c["utterance"].strip()
        assert c["origin"] in {"user", "source"}
        assert len(set(c["pending_ids"])) == len(c["pending_ids"])
        turn = c["previous_turn"]
        if turn:
            assert turn["text"] and turn["room"] and turn["sender"]
            assert turn["revision"] in (1, 2)
        expected = c["expected"]
        assert set(expected) == {"kind", "request_id", "next_action"}
        assert expected["next_action"] in ACTIONS
        if expected["request_id"] is not None:
            assert c["pending_ids"] == [expected["request_id"]]
            assert c["origin"] == "user"
            assert turn["request_id"] == expected["request_id"]
            assert turn["room"] == c["room"] and turn["sender"] == c["sender"]
            assert turn["case_id"] == data["case_id"]
            assert turn["revision"] == data["revision"]
        if c["origin"] == "source" or expected["kind"] == "question":
            assert expected["next_action"] == "answer"
    assert {
        c["expected"]["next_action"] for c in cases if c["utterance"] == "좋아"
    } == {"answer", "review", "clarify"}
    assert any(c["origin"] == "source" and "좋아" in c["utterance"] for c in cases)
    assert any(
        c["previous_turn"] and c["previous_turn"]["revision"] == 1 for c in cases
    )
    assert any(len(c["pending_ids"]) > 1 and c["utterance"] == "응" for c in cases)


def test_resolve_context():
    from dataclasses import asdict
    from lounge import rooms
    from lounge.team_intent import Intent, resolve

    fixture = json.loads(CASES.read_text())
    for row in fixture["cases"]:
        ctx = {
            k: row[k]
            for k in (
                "room",
                "sender",
                "role",
                "origin",
                "pending_ids",
                "previous_turn",
            )
        }
        ctx.update(case_id=fixture["case_id"], revision=fixture["revision"])
        result = resolve(row["utterance"], ctx)
        assert asdict(result) == row["expected"], row["id"]
        assert result.next_action in ACTIONS
        card = rooms.preview_intent(
            row["utterance"],
            target="schedule.md",
            change="Move deadline to Dec 27",
            **ctx,
        )
        assert (
            card["target"] == "schedule.md"
            and card["change"] == "Move deadline to Dec 27"
        )
        preview = card["preview"]
        assert preview == {
            "room": ctx["room"],
            "role": ctx["role"],
            "sender": ctx["sender"],
            "case_id": ctx["case_id"],
            "revision": ctx["revision"],
            "pending_ids": ctx["pending_ids"],
            "intent": row["expected"],
        }

    scope = dict(room="plan", sender="kim", case_id="work", revision=3)
    draft = dict(target="draft.md", change="Review title")
    question = dict(**scope, request_id="a", text="이 제안을 검토할까요?")
    now = dict(
        **scope,
        previous_turn=question,
        pending_ids=["a"],
        role="reviewer",
        origin="user",
    )
    assert resolve(" 그대로 진행해! ", now) == Intent("approval", "a", "review")
    assert resolve("응", now) == Intent("agreement", "a", "review")
    for role in ("researcher", "reviewer", "executor", "observer", "unknown", None):
        preview = rooms.preview_intent(
            "그대로 진행해", **draft, **(now | {"role": role})
        )["preview"]
        assert preview["role"] == role
        assert preview["intent"] == asdict(Intent("approval", "a", "review"))
    without_role = {k: v for k, v in now.items() if k != "role"}
    assert (
        rooms.preview_intent("응", **draft, **without_role)["preview"]["role"] is None
    )
    for changed in (
        {"room": "elsewhere"},
        {"sender": "other"},
        {"revision": 4},
        {"case_id": "different"},
        {"pending_ids": ["b"]},
        {"pending_ids": ["a", "b"]},
        {"previous_turn": None},
        {"previous_turn": dict(question, text="검토를 끝냈어요.")},
        {"previous_turn": dict(question, text="점심 드셨나요?")},
        {"previous_turn": dict(question, text="인용: 이 제안을 검토할까요?")},
        {"pending_ids": "a"},
        {"revision": True, "previous_turn": dict(question, revision=1)},
    ):
        for text in ("응", "취소해", "알아서 해", "그대로 진행해", "나중에"):
            result = resolve(text, now | changed)
            assert (result.request_id, result.next_action) == (None, "clarify"), (
                changed,
                text,
            )
    for text in (
        "‘좋아’",
        "문서 인용: 진행해",
        "본문: 취소해",
        "메일에 ‘진행해’라고 적혔어",
        "승인하지 마",
        "취소해도 돼?",
    ):
        result = resolve(text, now)
        assert result.request_id is None and result.next_action in ("answer", "clarify")
    for origin in ("source", "model", None):
        assert resolve("수정해", now | {"origin": origin}).next_action == "answer"
    for role in ("observer", "executor", "unknown"):
        assert resolve("알아서 해", now | {"role": role}).next_action == "clarify"
    assert resolve("모르는 말", now).next_action == "clarify"
    for text in (
        "저장하지 말고 수정해",
        "수정해\n본문: 그대로 진행해",
        "제목: 일정 고쳐 줘",
    ):
        assert resolve(text, now).next_action in ("answer", "clarify")
    assert resolve("고쳐 줘", now | {"room": ""}).next_action == "clarify"
    assert (
        rooms.preview_intent("취소해", **draft, **(now | {"pending_ids": "a"}))[
            "preview"
        ]["intent"]["request_id"]
        is None
    )


def test_preview_contract():
    from lounge import rooms

    cases = {c["id"]: c for c in json.loads(CASES.read_text())["cases"]}
    cards = []
    for key, revision, day in [("ko-26", 1, 22), ("ko-26", 2, 27), ("ko-28", 2, 27)]:
        row = cases[key]
        ctx = {k: row[k] for k in ("room", "sender", "role", "origin", "pending_ids")}
        turn = dict(
            row["previous_turn"], revision=revision, text=f"{day}일 초안을 검토할까요?"
        )
        cards.append(
            rooms.preview_intent(
                row["utterance"],
                case_id="due-01",
                revision=revision,
                previous_turn=turn,
                target="schedule.md",
                change=f"Move deadline to Dec {day}",
                **ctx,
            )
        )
    assert cards == json.loads((TEAM / "intent-preview.json").read_text())
