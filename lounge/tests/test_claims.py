"""A reproduction record is accepted only when the ledger and files behind it agree."""

import json
import shutil

import pytest
from lounge.scenes import check_claims, main, reproduce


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


def test_existing_folder_is_left_untouched(tmp_path):
    out = tmp_path / "kept"
    out.mkdir()
    (out / "notes.txt").write_text("mine")
    with pytest.raises(FileExistsError):
        reproduce(out)
    assert [p.name for p in out.iterdir()] == ["notes.txt"]
    assert (out / "notes.txt").read_text() == "mine"


def test_empty_record_is_rejected(copy):
    (copy / "scenes.jsonl").write_text("")
    assert check_claims(copy) == [("record", "empty")]


def test_dropped_scene_is_rejected(copy):
    save(copy, [r for r in rows(copy) if r["scene"] != "R03"])
    assert ("record", "scenes") in check_claims(copy)


def test_dropped_ledger_is_rejected(copy):
    data = rows(copy)
    r05 = next(r for r in data if r["scene"] == "R05")
    assert len(r05["ledgers"]) > 1
    r05["ledgers"] = r05["ledgers"][:1]
    save(copy, data)
    assert ("R05", "ledgers") in check_claims(copy)


def test_dropped_evidence_is_rejected(copy):
    data = rows(copy)
    e = data[0]["ledgers"][0]["events"][0]
    e["evidence"] = []
    save(copy, data)
    assert ("R01", "evidence list " + e["id"]) in check_claims(copy)


def test_dropped_file_entry_is_rejected(copy):
    data = rows(copy)
    L = data[0]["ledgers"][0]
    assert L["files"]
    L["files"] = []
    save(copy, data)
    assert ("R01", "ledger " + L["ledger"]) in check_claims(copy)


def test_replay_relabelled_as_live_is_rejected(copy):
    data = rows(copy)
    for r in data:
        r["model"]["kind"] = "live"
    save(copy, data)
    assert {p for p in check_claims(copy) if p[1] == "model"} == {
        (r["scene"], "model") for r in data
    }


@pytest.mark.parametrize("ledger", ["R01/../../outside", "/tmp/elsewhere", "R02/main"])
def test_ledger_outside_its_scene_is_rejected(copy, tmp_path, ledger):
    outside = tmp_path / "outside"
    outside.mkdir()
    data = rows(copy)
    data[0]["ledgers"][0]["ledger"] = ledger
    save(copy, data)
    assert ("R01", "ledger path") in check_claims(copy)


def test_draft_path_leaving_the_ledger_is_rejected(copy):
    data = rows(copy)
    d = data[0]["ledgers"][0]["events"][0]["drafts"][0]
    d["path"] = "../../../scenes.jsonl"
    save(copy, data)
    assert ("R01", "draft ../../../scenes.jsonl") in check_claims(copy)


def test_file_linked_outside_is_rejected(copy, tmp_path):
    f = rows(copy)[0]["ledgers"][0]["files"][0]
    path = copy / "R01" / "outbox" / f["name"]
    target = tmp_path / "elsewhere.eml"
    shutil.copy(path, target)
    path.chmod(0o600)
    path.unlink()
    path.symlink_to(target)
    assert ("R01", "file " + f["name"]) in check_claims(copy)


def test_relative_output_folder_runs_to_the_end(tmp_path, monkeypatch):
    # The README runs the command with a folder relative to the working directory.
    monkeypatch.chdir(tmp_path)
    main("rust")
    assert check_claims("rust") == []
    assert check_claims(tmp_path / "rust") == []
