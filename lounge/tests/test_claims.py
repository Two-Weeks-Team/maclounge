"""A reproduction record is accepted only when the ledger and files behind it agree."""

import json
import shutil

import pytest
from lounge.scenes import check_claims, reproduce


@pytest.fixture(scope="module")
def clean(tmp_path_factory):
    out = tmp_path_factory.mktemp("scenes")
    rows = reproduce(out / "run")
    return out / "run", rows


@pytest.fixture
def copy(clean, tmp_path):
    out = tmp_path / "copy"
    shutil.copytree(clean[0], out)
    return out


def rows(out):
    return [json.loads(x) for x in (out / "scenes.jsonl").read_text().splitlines()]


def save(out, data):
    (out / "scenes.jsonl").write_text(
        "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in data)
    )


def test_every_scene_passes_and_checks(clean):
    out, result = clean
    assert [r["scene"] for r in result] == [f"R0{i}" for i in range(1, 10)]
    assert all(r["passed"] for r in result), [
        r["checks"] for r in result if not r["passed"]
    ]
    assert check_claims(out) == []


def test_missing_model_kind_is_rejected(copy):
    data = rows(copy)
    del data[0]["model"]["kind"]
    save(copy, data)
    assert ("R01", "model") in check_claims(copy)


def test_evidence_with_a_copied_hash_is_rejected(copy):
    data = rows(copy)
    x = data[0]["ledgers"][0]["events"][0]["evidence"][0]
    x["excerpt"] = (
        "고객에게 12월 19일까지 전달"  # The hash still names the original text.
    )
    save(copy, data)
    assert ("R01", "evidence " + x["id"]) in check_claims(copy)


def test_edited_draft_is_rejected(copy):
    d = rows(copy)[0]["ledgers"][0]["events"][0]["drafts"][0]
    path = copy / "R01" / d["path"].lstrip("/")
    path.write_text(path.read_text().replace("17일", "18일"))
    assert ("R01", "draft " + d["path"]) in check_claims(copy)


def test_dropped_stopped_run_is_rejected(copy):
    data = rows(copy)
    r05 = next(r for r in data if r["scene"] == "R05")
    revise = next(L for L in r05["ledgers"] if L["ledger"].endswith("revise"))
    e = next(
        e
        for e in revise["events"]
        if any(x["state"] == "blocked" for x in e["receipts"])
    )
    e["receipts"] = [x for x in e["receipts"] if x["state"] != "blocked"]
    save(copy, data)
    assert ("R05", "runs " + e["id"]) in check_claims(copy)


def test_published_file_change_is_rejected(copy):
    f = rows(copy)[0]["ledgers"][0]["files"][0]
    path = copy / "R01" / "outbox" / f["name"]
    path.chmod(0o600)
    path.write_text("changed")
    assert ("R01", "file " + f["name"]) in check_claims(copy)
