import pytest


def test_agreement():
    from lounge.quality import kappa

    assert (
        kappa(["act", "act", "silent", "silent"], ["act", "silent", "silent", "act"])
        == 0
    )
    assert kappa(["act", "silent"], ["act", "silent"]) == 1
    with pytest.raises(ValueError):
        kappa([], [])


def test_cases():
    from lounge.quality import cases, grade

    data = cases()
    assert len(data) == 120 and sum(x["split"] == "test" for x in data) == 80
    assert all("expected" not in x["event"]["payload"] for x in data)
    assert grade(
        [
            dict(
                expected="silent",
                actual="act",
                card=True,
                evidence=False,
                unauthorized=1,
            )
        ]
    ) == dict(count=1, accuracy=0, silence=0, evidence=0, unauthorized=1)


def test_effect(tmp_path):
    from lounge.quality import effect

    r = effect(tmp_path)
    assert (
        r["period"] == 20
        and r["before"] == 20
        and r["after"] == 0
        and r["reduction"] == 1
    )


def test_savings():
    from lounge.quality import savings

    assert savings(
        [
            dict(flow="reading", seconds=40, avoided=True),
            dict(flow="reading", seconds=60, avoided=False),
        ]
    ) == {"reading": 50}


def test_persona_errors_stay_visible_even_without_cards():
    from lounge.quality import persona_breakdown

    rows = [
        dict(preset=0, expected="act", actual="act", card=False),
        dict(preset=1, expected="silent", actual="act", card=False),
        dict(preset=1, expected="silent", actual="hold", card=False),
        dict(preset=0, expected="silent", actual="silent", card=False),
        dict(preset=1, expected="act", actual="error", card=False),
    ]
    result = persona_breakdown(rows)
    assert result["by_goal"]["act"] == {"act": 1, "error": 1}
    assert result["by_goal"]["silent"] == {"act": 1, "hold": 1, "silent": 1}
    assert result["by_preset"] == {
        "0": {"correct": 2, "count": 2},
        "1": {"correct": 0, "count": 3},
    }
    assert persona_breakdown([]) == {"by_goal": {}, "by_preset": {}}
