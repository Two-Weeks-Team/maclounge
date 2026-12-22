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
