"""Storage actions on synthetic folders only: look, move to the shelf, put back. Each one names one listed file and is
checked again right before anything moves; looking writes nothing."""

import hashlib
import json
import os
import subprocess
import sys

import pytest
from cottage import core
from cottage.core import Core, stamp
from lounge.executor import routed, tick
from lounge.graph.spec import validate
from lounge.runner import ROOT, seed
from lounge.service import cycle
from lounge.storage_actions import SHELF, identity

BACKENDS = ["ref"] + (["rust"] if core._core else [])


@pytest.fixture(params=BACKENDS)
def c(request, tmp_path):
    return Core(tmp_path / "lounge.db", request.param)


@pytest.fixture
def root(tmp_path, monkeypatch):
    r = tmp_path / "disk"
    (r / "cache" / "build").mkdir(parents=True)
    (r / "cache" / "build" / "old.bin").write_bytes(b"x" * 300_000)
    (r / "keep.txt").write_bytes(b"other")
    real = os.path.realpath(r)
    monkeypatch.setenv("LOUNGE_STORAGE_ROOTS", real)
    return real


def listed(root, path):
    p = os.path.join(root, path)
    st = os.lstat(p)
    return dict(
        root=root,
        path=path,
        identity=identity(st),
        sha256=hashlib.sha256(open(p, "rb").read()).hexdigest(),
    )


def snapshot(root):
    out = {}
    for d, dirs, names in os.walk(root):
        for n in dirs + names:
            p = os.path.join(d, n)
            st = os.lstat(p)
            out[os.path.relpath(p, root)] = (
                st.st_ino,
                st.st_size,
                st.st_mtime_ns,
                st.st_mode,
            )
    return out


def ask(c, item, kind, kinds=("inspect", "trash", "restore")):
    _, e = c.ingest(
        dict(
            source="mac",
            kind="disk_pressure",
            subject="저장 공간",
            payload=dict(candidates=[dict(path=item["path"], kinds=list(kinds))]),
        )
    )
    ev = c.add_evidence(
        dict(event_id=e["id"], source_ref="disk", excerpt="여유 공간 부족")
    )
    v = c.record_verdict(
        dict(event_id=e["id"], decision="act", evidence_ids=[ev["id"]])
    )
    return c.request_approval(
        dict(
            verdict_id=v["id"],
            tool="storage_action",
            evidence_ids=v["evidence_ids"],
            args=dict(item, kind=kind),
        )
    )


def approve(c, r):
    return c.decide(
        dict(request_id=r["id"], type="approve", device="mac", digest=r["digest"])
    )


def run(c):
    return tick(
        c, stamp(seconds=11), execute=lambda *a: pytest.fail("not a storage sink")
    )


def test_looking_writes_nothing(c, root):
    item = listed(root, "cache/build/old.bin")
    before = snapshot(root)
    approve(c, ask(c, item, "inspect"))
    (done,) = run(c)
    assert done["state"] == "done"
    r = done["result"]
    assert r["writes"] == 0 and r["logical"] == 300_000 and r["allocated"] >= 0
    assert "free_before" in r and "free_after" in r
    assert snapshot(root) == before


def test_move_to_the_shelf_and_back(c, root):
    item = listed(root, "cache/build/old.bin")
    approve(c, ask(c, item, "trash"))
    (done,) = run(c)
    assert done["state"] == "done", done
    r = done["result"]
    assert r["restorable"] and r["shelf"].startswith(SHELF + "/")
    assert not os.path.exists(os.path.join(root, item["path"]))
    assert open(os.path.join(root, r["shelf"]), "rb").read() == b"x" * 300_000
    # Logical, allocated and what the volume showed stay apart; a shelf frees nothing yet.
    assert r["logical"] == 300_000 and r["reclaimed"] == 0
    assert r["volume_change"] == r["free_after"] - r["free_before"]
    approve(c, ask(c, item, "restore"))
    (back,) = run(c)
    assert back["state"] == "done" and back["result"]["restored"]
    assert open(os.path.join(root, item["path"]), "rb").read() == b"x" * 300_000
    assert not os.path.exists(os.path.join(root, r["shelf"]))
    assert open(os.path.join(root, "keep.txt"), "rb").read() == b"other"


def test_a_file_changed_after_approval_stays(c, root):
    item = listed(root, "cache/build/old.bin")
    approve(c, ask(c, item, "trash"))
    with open(os.path.join(root, item["path"]), "ab") as f:
        f.write(b"new")
    (done,) = run(c)
    assert done["state"] == "failed" and done["result"]["error"] in (
        "refused",
        "unsupported",
    )
    assert os.path.getsize(os.path.join(root, item["path"])) == 300_003
    assert not os.path.exists(os.path.join(root, SHELF))


def test_a_folder_swapped_for_a_link_is_not_followed(c, root, tmp_path):
    item = listed(root, "cache/build/old.bin")
    approve(c, ask(c, item, "trash"))
    # The same file, moved out of the root, with a link where its folder was.
    outside = tmp_path / "outside"
    os.rename(os.path.join(root, "cache", "build"), outside)
    os.symlink(outside, os.path.join(root, "cache", "build"))
    (done,) = run(c)
    assert done["state"] == "failed" and done["result"]["error"] in (
        "refused",
        "unsupported",
    )
    assert (outside / "old.bin").read_bytes() == b"x" * 300_000
    assert not os.path.exists(os.path.join(root, SHELF))


def test_a_folder_that_can_no_longer_be_written_stays(c, root):
    item = listed(root, "cache/build/old.bin")
    approve(c, ask(c, item, "trash"))
    folder = os.path.join(root, "cache", "build")
    os.chmod(folder, 0o555)
    try:
        (done,) = run(c)
    finally:
        os.chmod(folder, 0o755)
    assert done["state"] == "failed" and done["result"]["error"] in (
        "refused",
        "unsupported",
    )
    assert os.path.exists(os.path.join(root, item["path"]))


def test_a_cancel_in_the_wait_writes_nothing(c, root):
    item = listed(root, "cache/build/old.bin")
    before = snapshot(root)
    rec = approve(c, ask(c, item, "trash"))
    assert c.cancel(rec["request_id"])["state"] == "cancelled"
    assert run(c) == []
    assert snapshot(root) == before


def test_two_approvals_of_the_same_move_run_once(c, root):
    item = listed(root, "cache/build/old.bin")
    approve(c, ask(c, item, "trash"))
    approve(c, ask(c, item, "trash"))
    states = sorted(r["state"] for r in run(c))
    assert states.count("done") == 1
    assert len(os.listdir(os.path.join(root, SHELF))) == 1


def test_only_a_listed_file_in_an_allowed_root(c, root, tmp_path, monkeypatch):
    item = listed(root, "cache/build/old.bin")
    with pytest.raises(ValueError):
        ask(c, dict(item, path="cache/../keep.txt"), "trash")
    with pytest.raises(ValueError):
        ask(c, item, "trash", kinds=("inspect",))  # Listed for a look only.
    _, e = c.ingest(
        dict(
            source="mac", kind="disk_pressure", subject="s", payload=dict(candidates=[])
        )
    )
    ev = c.add_evidence(dict(event_id=e["id"], source_ref="disk", excerpt="x"))
    v = c.record_verdict(
        dict(event_id=e["id"], decision="act", evidence_ids=[ev["id"]])
    )
    with pytest.raises(ValueError):  # Not on the Mac's list.
        c.request_approval(
            dict(
                verdict_id=v["id"],
                tool="storage_action",
                evidence_ids=v["evidence_ids"],
                args=dict(item, kind="trash"),
            )
        )
    monkeypatch.setenv("LOUNGE_STORAGE_ROOTS", "")
    with pytest.raises(ValueError):  # No root allowed unless one is named.
        ask(c, item, "inspect")


def test_a_storage_action_is_never_rewritten(c, root):
    item = listed(root, "cache/build/old.bin")
    r = ask(c, item, "inspect")
    with pytest.raises(Exception):
        c.decide(
            dict(
                request_id=r["id"],
                type="edit",
                device="mac",
                digest=r["digest"],
                edited_args=dict(item, kind="trash"),
            )
        )


def test_restore_never_covers_another_file(c, root):
    item = listed(root, "cache/build/old.bin")
    approve(c, ask(c, item, "trash"))
    (moved,) = run(c)
    open(os.path.join(root, item["path"]), "wb").write(b"newer")
    approve(c, ask(c, item, "restore"))
    (back,) = run(c)
    assert back["state"] == "failed" and back["result"]["error"] in (
        "refused",
        "unsupported",
    )
    assert open(os.path.join(root, item["path"]), "rb").read() == b"newer"
    assert os.path.getsize(os.path.join(root, moved["result"]["shelf"])) == 300_000


CRASH = """
import os, sys
from cottage.core import Core, stamp
from lounge import executor, storage_actions
c = Core(sys.argv[1], sys.argv[2])
step = sys.argv[3]
real_link, real_unlink = os.link, os.unlink
def link(*a, **k):
    if step == "before_move":
        os._exit(9)
    real_link(*a, **k)
    if step == "between":
        os._exit(9)
def unlink(*a, **k):
    real_unlink(*a, **k)
    if step == "after_move":
        os._exit(9)
storage_actions.os.link = link
storage_actions.os.unlink = unlink
executor.tick(c, stamp(seconds=11), execute=None)
"""


def occupy(root, rec):
    """A file already in the shelf slot this run will use, put there before it runs."""
    slot = os.path.join(root, SHELF, rec["id"])
    os.makedirs(slot)
    with open(os.path.join(slot, "old.bin"), "wb") as f:
        f.write(b"previously saved")
    return os.path.join(slot, "old.bin")


@pytest.mark.parametrize("step", ["before_move", "between", "after_move"])
def test_a_stopped_move_is_settled_by_looking(c, root, step):
    item = listed(root, "cache/build/old.bin")
    rec = approve(c, ask(c, item, "trash"))
    env = dict(os.environ, LOUNGE_STORAGE_ROOTS=root)
    code = subprocess.run(
        [sys.executable, "-c", CRASH, str(c.path), c.backend, step], env=env
    ).returncode
    assert code == 9
    assert c.get("receipts", rec["id"])["state"] == "executing"
    (r,) = c.recover(lambda key: routed(c, key, lambda *_: pytest.fail("not a sink")))
    shelved = os.path.join(root, SHELF, rec["id"], "old.bin")
    if step == "before_move":
        assert r["state"] == "failed"
        assert os.path.exists(os.path.join(root, item["path"]))
        assert not os.path.exists(shelved)
    else:
        # Stopped with one file under two names, or after the move: finished as one move, never two copies.
        assert r["state"] == "done" and r["result"]["recovered"]
        assert r["result"]["reclaimed"] == 0
        assert not os.path.exists(os.path.join(root, item["path"]))
        assert os.stat(shelved).st_nlink == 1
        assert open(shelved, "rb").read() == b"x" * 300_000
    # Nothing runs again after recovery.
    assert run(c) == []


def test_a_file_already_on_the_shelf_is_never_covered(c, root):
    item = listed(root, "cache/build/old.bin")
    rec = approve(c, ask(c, item, "trash"))
    there = occupy(root, rec)
    (done,) = run(c)
    assert done["state"] == "failed" and done["result"]["error"] == "refused"
    assert open(there, "rb").read() == b"previously saved"
    assert open(os.path.join(root, item["path"]), "rb").read() == b"x" * 300_000


def test_an_occupied_shelf_and_a_stop_keep_both(c, root):
    item = listed(root, "cache/build/old.bin")
    rec = approve(c, ask(c, item, "trash"))
    there = occupy(root, rec)
    env = dict(os.environ, LOUNGE_STORAGE_ROOTS=root)
    # The run stops after its plan was stored, just as it would move.
    code = subprocess.run(
        [sys.executable, "-c", CRASH, str(c.path), c.backend, "before_move"], env=env
    ).returncode
    assert code == 9
    (r,) = c.recover(lambda key: routed(c, key, lambda *_: pytest.fail("not a sink")))
    assert r["state"] == "failed"
    assert open(there, "rb").read() == b"previously saved"
    assert open(os.path.join(root, item["path"]), "rb").read() == b"x" * 300_000


def test_the_volume_changing_by_itself_is_not_counted_as_freed(c, root, monkeypatch):
    from lounge import storage_actions

    for kind in ("inspect", "trash"):
        item = (
            listed(root, "keep.txt")
            if kind == "inspect"
            else listed(root, "cache/build/old.bin")
        )
        approve(c, ask(c, item, kind))
        amounts = iter([50_000_000_000, 52_000_000_000])
        monkeypatch.setattr(storage_actions, "free", lambda r: next(amounts))
        (done,) = run(c)
        r = done["result"]
        assert done["state"] == "done"
        assert r["volume_change"] == 2_000_000_000 and r["reclaimed"] == 0
        assert r["freed_measured"] == 0
    assert r["restorable"]


# The flow: the Mac lists one file; the lounge reads it, asks, and only an approved, re-checked action runs.


def listing(
    c, path, want, kinds=("inspect", "trash", "restore"), extra=(), subject="정리 후보"
):
    return c.ingest(
        dict(
            source="mac_storage",
            kind="storage_candidate",
            subject=subject,
            payload=dict(
                candidates=[dict(path=path, want=want, kinds=list(kinds))] + list(extra)
            ),
        )
    )[1]


def asked(c, e):
    return [
        r
        for r in c.trace(e["id"])["approval_requests"]
        if r["tool"] == "storage_action"
    ]


def go(c, e, decision="approve"):
    (r,) = asked(c, e)
    c.decide(dict(request_id=r["id"], type=decision, device="mac", digest=r["digest"]))
    cycle(c, "replay")
    return tick(
        c, stamp(seconds=11), execute=lambda *a: pytest.fail("not a storage sink")
    )


@pytest.fixture
def flow(c):
    seed(c)
    return c


def test_the_cleanup_flow_is_locked_behind_approval():
    spec = json.loads((ROOT / "flows" / "storage-cleanup.json").read_text())
    validate(spec)
    kinds = [n["type"] for n in spec["nodes"]]
    assert kinds == ["trigger", "storage", "approval", "action"]
    assert set(spec["policy"]["locked_nodes"]) == {"approve", "act"}


def test_a_look_approved_through_the_flow_writes_nothing(flow, root):
    before = snapshot(root)
    e = listing(flow, "cache/build/old.bin", "inspect")
    cycle(flow, "replay")
    (r,) = asked(flow, e)
    assert r["args"]["kind"] == "inspect" and r["args"]["root"] == root
    (done,) = go(flow, e)
    assert done["state"] == "done" and done["result"]["writes"] == 0
    assert snapshot(root) == before


def test_move_and_put_back_through_the_flow(flow, root):
    e = listing(flow, "cache/build/old.bin", "trash")
    cycle(flow, "replay")
    (done,) = go(flow, e)
    assert done["state"] == "done" and done["result"]["restorable"]
    assert not os.path.exists(os.path.join(root, "cache/build/old.bin"))
    back = listing(flow, "cache/build/old.bin", "restore")
    cycle(flow, "replay")
    (r,) = asked(flow, back)
    assert r["args"]["identity"] == asked(flow, e)[0]["args"]["identity"]
    (restored,) = go(flow, back)
    assert restored["state"] == "done" and restored["result"]["restored"]
    assert (
        open(os.path.join(root, "cache/build/old.bin"), "rb").read() == b"x" * 300_000
    )


def test_a_rejected_move_writes_nothing(flow, root):
    before = snapshot(root)
    e = listing(flow, "cache/build/old.bin", "trash")
    cycle(flow, "replay")
    assert go(flow, e, "reject") == []
    assert snapshot(root) == before


@pytest.mark.parametrize(
    "case",
    ["two_files", "kind_not_listed", "no_root", "unreadable"],
)
def test_held_with_nothing_asked(flow, root, monkeypatch, case):
    before = snapshot(root)
    if case == "two_files":
        e = listing(
            flow,
            "cache/build/old.bin",
            "trash",
            extra=[dict(path="keep.txt", want="trash", kinds=["trash"])],
        )
    elif case == "kind_not_listed":
        e = listing(flow, "cache/build/old.bin", "trash", kinds=("inspect",))
    elif case == "no_root":
        monkeypatch.setenv("LOUNGE_STORAGE_ROOTS", "")
        e = listing(flow, "cache/build/old.bin", "trash")
    else:
        e = listing(flow, "cache/../keep.txt", "trash")
    cycle(flow, "replay")
    (v,) = flow.trace(e["id"])["verdicts"]
    assert v["decision"] == "hold" and asked(flow, e) == []
    assert snapshot(root) == before


def test_the_same_name_in_two_allowed_folders_is_held(
    flow, root, tmp_path, monkeypatch
):
    other = os.path.realpath(tmp_path / "other")
    os.makedirs(other)
    with open(os.path.join(other, "keep.txt"), "wb") as f:
        f.write(b"distinct copy")
    monkeypatch.setenv("LOUNGE_STORAGE_ROOTS", os.pathsep.join([root, other]))
    before = snapshot(root)
    e = listing(flow, "keep.txt", "trash")
    cycle(flow, "replay")
    assert asked(flow, e) == []
    (v,) = flow.trace(e["id"])["verdicts"]
    assert v["decision"] == "hold" and v["reason_code"] == "conflict"
    (ev,) = [x for x in flow.trace(e["id"])["evidence"] if x["id"] in v["evidence_ids"]]
    assert "disk/keep.txt" in ev["excerpt"] and "other/keep.txt" in ev["excerpt"]
    assert snapshot(root) == before


def test_a_put_back_of_a_name_moved_in_two_folders_is_held(
    flow, root, tmp_path, monkeypatch
):
    other = os.path.realpath(tmp_path / "other")
    os.makedirs(os.path.join(other, "cache", "build"))
    with open(os.path.join(other, "cache", "build", "old.bin"), "wb") as f:
        f.write(b"y" * 10)
    for r in (root, other):
        monkeypatch.setenv("LOUNGE_STORAGE_ROOTS", r)
        e = listing(
            flow,
            "cache/build/old.bin",
            "trash",
            subject="정리 후보 " + os.path.basename(r),
        )
        cycle(flow, "replay")
        (done,) = go(flow, e)
        assert done["state"] == "done"
    monkeypatch.setenv("LOUNGE_STORAGE_ROOTS", os.pathsep.join([root, other]))
    back = listing(flow, "cache/build/old.bin", "restore")
    cycle(flow, "replay")
    assert asked(flow, back) == []
    (v,) = flow.trace(back["id"])["verdicts"]
    assert v["decision"] == "hold" and v["reason_code"] == "conflict"


def test_the_approval_card_names_the_folder_and_the_file(flow, root):
    listing(flow, "cache/build/old.bin", "trash")
    cycle(flow, "replay")
    (card,) = [
        m["body"]
        for m in flow.next_bridge(0, 10_000)
        if m["type"] == "approval_request" and m["body"]["tool"] == "storage_action"
    ]
    assert (
        card["preview"]["root"] == root
        and card["preview"]["path"] == "cache/build/old.bin"
    )
    assert card["preview"]["kind"] == "trash"
