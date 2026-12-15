from collections import Counter

import pytest


def test_public_plan_and_extraction():
    from lounge.collection import extract, plan

    rows = list(plan())
    assert Counter(kind for kind, _ in rows) == {
        "notice": 12,
        "newsletter": 12,
        "abstract": 13,
        "documentation": 13,
    }
    assert len(set(url for kind, url in rows)) == 50
    title, body = extract(
        "abstract",
        (
            "<title>Sample</title><div class=acl-abstract><script>ignore</script>"
            + "abstract " * 55
            + "</div>"
        ).encode(),
    )
    assert title == "Sample" and "ignore" not in body
    with pytest.raises(ValueError):
        extract("notice", b"<title>Access denied</title>")


def test_check_public_tamper(tmp_path):
    from lounge.collection import check

    (tmp_path / "manifest.jsonl").write_text("")
    with pytest.raises(ValueError):
        check(tmp_path)
