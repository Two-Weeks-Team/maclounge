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
    c, path, want, kinds=("inspect", "trash", "restore"), extra=(), subject="Cleanup candidate"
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


def assert_resumed_once(flow, event, decision, receipt=None):
    trace = flow.trace(event["id"])
    (request,) = trace["approval_requests"]
    (answer,) = trace["approval_decisions"]
    assert answer["request_id"] == request["id"] and answer["type"] == decision
    assert [r["id"] for r in trace["receipts"]] == ([receipt["id"]] if receipt else [])
    assert not any(s["kind"] == "resume_failed" for s in trace["signals"])
    actions = [n for n in trace["node_runs"] if n["node_id"] == "act"]
    assert [n["outcome"] for n in actions] == (["ok"] if receipt else [])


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
    cycle(flow, "replay")
    assert_resumed_once(flow, e, "approve", done)
    assert_resumed_once(flow, back, "approve", restored)
    assert (
        open(os.path.join(root, "cache/build/old.bin"), "rb").read() == b"x" * 300_000
    )


def test_a_rejected_move_writes_nothing(flow, root):
    before = snapshot(root)
    e = listing(flow, "cache/build/old.bin", "trash")
    cycle(flow, "replay")
    assert go(flow, e, "reject") == []
    cycle(flow, "replay")
    assert_resumed_once(flow, e, "reject")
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
            subject="Cleanup candidate " + os.path.basename(r),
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


# The Mac's path: frames into the host inbox, as the Mac app makes them (the same fixture its Swift test checks).


FRAMES = json.loads((ROOT / "fixtures" / "storage-cleanup-frames.json").read_text())


def frame(c, kind, body):
    from cottage.core import uid

    f = dict(v=1, id=uid(), type=kind, body=body, ts=stamp(), received_at=stamp())
    c.q("INSERT INTO inbox VALUES(?,?)", f["id"], json.dumps(f))
    return f["id"]


def from_mac(c, kind, body):
    from lounge.daemon import drain

    frame(c, kind, body)
    drain(c)


def test_from_the_mac_closed_by_default_then_allowed_then_closed(
    flow, root, monkeypatch
):
    from lounge.service import cycle as service_cycle

    monkeypatch.setenv("LOUNGE_STORAGE_ROOTS", "")
    before = snapshot(root)
    picked = dict(FRAMES["candidate"])
    # Nothing allowed on the Mac: held, nothing asked, nothing written.
    from_mac(flow, "storage_candidate", picked)
    service_cycle(flow, "replay")
    (e,) = (
        [x for x in flow.trace_all_events() if x["kind"] == "storage_candidate"]
        if hasattr(flow, "trace_all_events")
        else [
            flow.get("events", eid)
            for (eid,) in flow.q(
                "SELECT id FROM events WHERE json_extract(data,'$.kind')='storage_candidate'"
            )
        ]
    )
    assert asked(flow, e) == []
    assert flow.trace(e["id"])["verdicts"][0]["decision"] == "hold"
    assert snapshot(root) == before
    # The person allows the folder on the Mac and picks the file again.
    from_mac(flow, "storage_roots", dict(roots=[root]))
    picked2 = dict(picked, id=picked["id"] + "-2")
    from_mac(flow, "storage_candidate", picked2)
    service_cycle(flow, "replay")
    e2 = flow.get(
        "events",
        flow.q(
            "SELECT id FROM events WHERE json_extract(data,'$.payload.external_id')=?",
            picked2["id"],
        )[0][0],
    )
    (r,) = asked(flow, e2)
    assert r["args"]["kind"] == "trash" and r["args"]["root"] == root
    # The card cannot be edited: an edit from the Mac is refused and nothing runs from it.
    from_mac(
        flow,
        "approval_decision",
        dict(
            request_id=r["id"],
            type="edit",
            device="mac",
            digest=r["digest"],
            edited_args=dict(r["args"], kind="inspect"),
        ),
    )
    assert flow.wait_decision(r["id"]) is None
    from_mac(
        flow,
        "approval_decision",
        dict(request_id=r["id"], type="approve", device="mac", digest=r["digest"]),
    )
    service_cycle(flow, "replay")
    (done,) = tick(
        flow, stamp(seconds=11), execute=lambda *a: pytest.fail("not a storage sink")
    )
    assert done["state"] == "done" and done["result"]["reclaimed"] == 0
    assert not os.path.exists(os.path.join(root, "cache/build/old.bin"))
    # Put back from the Mac, then close the folder: a later pick is held.
    from_mac(
        flow, "storage_candidate", dict(picked, id=picked["id"] + "-3", want="restore")
    )
    service_cycle(flow, "replay")
    e3 = flow.get(
        "events",
        flow.q(
            "SELECT id FROM events WHERE json_extract(data,'$.payload.external_id')=?",
            picked["id"] + "-3",
        )[0][0],
    )
    (back,) = asked(flow, e3)
    from_mac(
        flow,
        "approval_decision",
        dict(
            request_id=back["id"], type="approve", device="mac", digest=back["digest"]
        ),
    )
    service_cycle(flow, "replay")
    (restored,) = tick(
        flow, stamp(seconds=11), execute=lambda *a: pytest.fail("not a storage sink")
    )
    assert restored["state"] == "done" and restored["result"]["restored"]
    assert (
        snapshot(root) == before
        or open(os.path.join(root, "cache/build/old.bin"), "rb").read()
        == b"x" * 300_000
    )
    from_mac(flow, "storage_roots", FRAMES["closed"])
    from_mac(flow, "storage_candidate", dict(picked, id=picked["id"] + "-4"))
    service_cycle(flow, "replay")
    e4 = flow.get(
        "events",
        flow.q(
            "SELECT id FROM events WHERE json_extract(data,'$.payload.external_id')=?",
            picked["id"] + "-4",
        )[0][0],
    )
    assert asked(flow, e4) == []


def test_only_the_macs_storage_kinds_come_as_mac_storage(flow):
    from lounge.daemon import drain

    frame(
        flow,
        "event",
        dict(source="mac_storage", kind="user_share", subject="x", payload={}),
    )
    drain(flow)
    assert not flow.q(
        "SELECT 1 FROM events WHERE json_extract(data,'$.kind')='user_share'"
    )
    frame(flow, "storage_candidate", dict(FRAMES["candidate"], want="delete"))
    drain(flow)
    assert not flow.q(
        "SELECT 1 FROM events WHERE json_extract(data,'$.kind')='storage_candidate'"
    )
    frame(flow, "storage_roots", dict(roots=["relative/path"]))
    drain(flow)
    assert not os.path.exists(flow.home / "storage-roots.json")


def test_the_lounges_own_folders_are_never_cleanup_folders(c, root, monkeypatch):
    from cottage.core import storage_roots

    home = os.path.realpath(c.home)
    for sub in ("backups", "drafts", "outbox"):
        os.makedirs(os.path.join(home, sub), exist_ok=True)
    named = ["/", os.path.dirname(home), home] + [
        os.path.join(home, s) for s in ("backups", "drafts", "outbox")
    ]
    monkeypatch.setenv("LOUNGE_STORAGE_ROOTS", os.pathsep.join(named + [root]))
    assert storage_roots(c.home) == [root]
    monkeypatch.setenv("LOUNGE_STORAGE_ROOTS", "")
    (c.home / "storage-roots.json").write_text(json.dumps(dict(roots=named + [root])))
    assert storage_roots(c.home) == [root]


@pytest.mark.parametrize("direction", ["trash", "restore"])
@pytest.mark.parametrize("allowed", [True, False])
def test_recovery_changes_nothing_once_the_folder_is_withdrawn(
    c, root, monkeypatch, direction, allowed
):
    item = listed(root, "cache/build/old.bin")
    first = approve(c, ask(c, item, "trash"))
    if direction == "restore":
        run(c)
        rec = approve(c, ask(c, item, "restore"))
        shelved = os.path.join(root, SHELF, first["id"], "old.bin")
    else:
        rec = first
        shelved = os.path.join(root, SHELF, rec["id"], "old.bin")
    env = dict(os.environ, LOUNGE_STORAGE_ROOTS=root)
    code = subprocess.run(
        [sys.executable, "-c", CRASH, str(c.path), c.backend, "between"], env=env
    ).returncode
    assert code == 9
    place = os.path.join(root, item["path"])
    assert os.path.samefile(place, shelved)  # One file, two names.
    if not allowed:
        monkeypatch.setenv("LOUNGE_STORAGE_ROOTS", "")
    (r,) = c.recover(lambda key: routed(c, key, lambda *_: pytest.fail("not a sink")))
    if allowed:
        assert r["state"] == "done"
        assert os.path.exists(shelved) != os.path.exists(place)
    else:
        # Withdrawn: both names stay and the run waits for the person.
        assert r["state"] == "unknown"
        assert os.path.samefile(place, shelved)
    assert run(c) == []


def states(c):
    return [r["body"] for r in c.next_bridge(0) if r["type"] == "storage_state"]


def test_the_mac_is_told_what_can_be_put_back_only_from_finished_moves(
    c, root, monkeypatch
):
    from lounge.daemon import drain
    from lounge.storage_actions import shelved

    # Allowed the way the Mac allows it, so closing it on the Mac closes it here.
    monkeypatch.setenv("LOUNGE_STORAGE_ROOTS", "")
    frame(c, "storage_roots", dict(roots=[root]))
    drain(c)
    item = listed(root, "cache/build/old.bin")
    # Asked, then refused: nothing to put back.
    r = ask(c, item, "trash")
    c.decide(dict(request_id=r["id"], type="reject", device="mac", digest=r["digest"]))
    assert shelved(c) == []
    # Approved, then cancelled inside the undo window: nothing.
    other = listed(root, "keep.txt")
    rec = approve(c, ask(c, other, "trash"))
    c.cancel(rec["request_id"])
    assert run(c) == [] and shelved(c) == []
    # Approved and moved: listed, and the Mac is told.
    rec = approve(c, ask(c, item, "trash"))
    (done,) = run(c)
    assert done["state"] == "done"
    assert shelved(c) == [dict(root=root, path=item["path"], receipt_id=done["id"])]
    assert states(c)[-1]["shelved"] == shelved(c)
    # A put-back that fails (the shelved copy changed) keeps it listed.
    back = approve(c, ask(c, item, "restore"))
    moved = os.path.join(root, SHELF, done["id"], "old.bin")
    os.chmod(moved, 0o600)
    with open(moved, "ab") as f:
        f.write(b"!")
    (failed,) = run(c)
    assert failed["state"] == "failed" and shelved(c) == [
        dict(root=root, path=item["path"], receipt_id=done["id"])
    ]
    assert back["request_id"]
    # Closing the folder hides it from the Mac; allowing it again brings it back, since the ledger still holds it.
    frame(c, "storage_roots", dict(roots=[]))
    drain(c)
    assert states(c)[-1]["roots"] == [] and states(c)[-1]["shelved"] == []
    frame(c, "storage_roots", dict(roots=[root]))
    drain(c)
    assert states(c)[-1]["shelved"] == [
        dict(root=root, path=item["path"], receipt_id=done["id"])
    ]


def test_the_applied_folders_answer_the_frame_that_set_them(c, root, monkeypatch):
    from cottage.core import uid
    from lounge.daemon import drain

    monkeypatch.setenv("LOUNGE_STORAGE_ROOTS", "")
    fid = uid()
    f = dict(
        v=1,
        id=fid,
        type="storage_roots",
        body=dict(roots=[root, str(c.home)]),
        ts=stamp(),
        received_at=stamp(),
    )
    c.q("INSERT INTO inbox VALUES(?,?)", fid, json.dumps(f))
    drain(c)
    (s,) = states(c)
    # Applied as the lounge keeps it: its own folder is never among them, so the Mac can tell what was applied.
    assert s["applied"] == fid and s["roots"] == [root]


def test_a_withdrawal_the_lounge_could_not_save_is_answered_with_its_frame(
    c, root, monkeypatch
):
    """The settings could not be written: the Mac is told which frame failed, the folder stays allowed as it was, and
    no storage_state claims the withdrawal applied. The Mac can then send it again (StorageCleanupTests)."""
    from lounge import daemon

    monkeypatch.setenv("LOUNGE_STORAGE_ROOTS", "")
    frame(c, "storage_roots", dict(roots=[root]))
    daemon.drain(c)
    opened = states(c)[-1]["applied"]
    monkeypatch.setattr(
        daemon, "allow_storage_roots", lambda *a: (_ for _ in ()).throw(OSError("full"))
    )
    fid = frame(c, "storage_roots", dict(roots=[]))
    daemon.drain(c)
    errors = [r["body"] for r in c.next_bridge(0) if r["type"] == "error"]
    assert errors and errors[-1]["ref"] == fid
    assert core.storage_roots(c.home) == [root]
    assert states(c)[-1]["applied"] == opened
