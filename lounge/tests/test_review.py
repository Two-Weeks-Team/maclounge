import json

import pytest


def test_blind_review(tmp_path):
    from lounge.review import compare, prepare, seal

    cases = [
        {
            "id": f"reading-{i}",
            "category": "reading",
            "title": "</script>",
            "text": "sample",
            "source": str(i),
        }
        for i in range(3)
    ]
    root = tmp_path / "blind"
    prepare(root, cases)
    assert "expected" not in (root / "cases.jsonl").read_text()
    assert (
        "</script>"
        not in (root / "A.html")
        .read_text()
        .split('<script id="data" type="application/json">')[1]
        .split("</script>")[0]
    )
    with pytest.raises(ValueError):
        compare(root)
    for who in ("A", "B"):
        data = json.loads((root / (who + ".template.json")).read_text())
        for row in data["ratings"]:
            row["decision"] = "act" if row["id"] == "reading-0" else "silent"
        if who == "B":
            data["ratings"][0]["decision"] = "hold"
        (root / (who + ".json")).write_text(json.dumps(data))
    result = compare(root)
    assert (
        result["rated"] == 12
        and len(result["disputes"]) == 1
        and result["by_profile"]["2"] == 1
    )
    with pytest.raises(ValueError):
        seal(root, {})
    final = seal(root, {result["disputes"][0]["key"]: "act"})
    assert final["count"] == 12 and not final["complete_set"]
    with pytest.raises(FileExistsError):
        seal(root, {result["disputes"][0]["key"]: "act"})
    (root / "cases.jsonl").write_text("{}")
    with pytest.raises(ValueError):
        compare(root)


def test_private_case_input(tmp_path):
    from lounge.review import extra

    file = tmp_path / "private.jsonl"
    file.write_text(
        json.dumps(
            dict(
                id="meeting-1",
                category="meeting",
                title="Case",
                text="contact a@example.invalid",
            )
        )
    )
    with pytest.raises(ValueError):
        extra(file)
    file.write_text(
        json.dumps(
            dict(id="meeting-1", category="meeting", title="Case", text="Participant A")
        )
    )
    assert extra(file)[0]["category"] == "meeting"
