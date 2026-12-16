"""Upgrade v1 stores on a checked copy. No v1 approval may run afterwards."""

import json
import os
import sqlite3
import subprocess
import sys
from pathlib import Path

import pytest
from cottage import core, store
from cottage.core import Core, canonical, digest
from lounge.executor import tick

BACKENDS = ["ref"] + (["rust"] if core._core else [])
FAR = "2999-01-01T00:00:00.000Z"
PAST = "2000-01-01T00:00:00.000Z"


def v1_store(path):
    """A v1 store as the shipped ledger left it: one request in each approval state."""
    db = sqlite3.connect(path, isolation_level=None)
    db.execute("PRAGMA journal_mode=WAL")
    for sql in store.statements((store.FOLDER / "001.sql").read_text()):
        db.execute(sql)
    db.execute("PRAGMA user_version=1")
    rows = {}
    for n, state in enumerate(
        ["waiting", "pending_undo", "executing", "done", "rejected"]
    ):
        event, evidence, verdict, request = (f"{x}{n}" for x in "evqr")
        db.execute(
            "INSERT INTO events VALUES(?,?,?,1)",
            (
                event,
                f"key{n}",
                canonical(dict(id=event, source="calendar", subject=f"slot{n}")),
            ),
        )
        db.execute(
            "INSERT INTO evidence VALUES(?,?,?)",
            (evidence, event, canonical(dict(id=evidence, event_id=event))),
        )
        db.execute(
            "INSERT INTO verdicts VALUES(?,?,?)",
            (
                verdict,
                event,
                canonical(
                    dict(
                        id=verdict,
                        event_id=event,
                        decision="act",
                        evidence_ids=[evidence],
                    )
                ),
            ),
        )
        r = dict(
            id=request,
            verdict_id=verdict,
            tool="send_email",
            args=dict(
                to="min@example.invalid", subject="시안", body="17일까지 드릴게요."
            ),
            evidence_ids=[evidence],
            summary="send_email",
            expires_at=FAR,
        )
        r["digest"] = digest(r)
        db.execute(
            "INSERT INTO approval_requests VALUES(?,?,?)",
            (request, event, canonical(r)),
        )
        rows[state] = request
        if state == "waiting":
            continue
        kind = "reject" if state == "rejected" else "approve"
        db.execute(
            "INSERT INTO approval_decisions VALUES(?,?,?)",
            (
                request,
                event,
                canonical(
                    dict(
                        request_id=request, digest=r["digest"], type=kind, device="mac"
                    )
                ),
            ),
        )
        if kind == "approve":
            rec = dict(
                id=f"rec{n}",
                request_id=request,
                digest=r["digest"],
                state=state,
                undo_until=PAST,
                result={},
                idempotency_key=r["digest"],
            )
            db.execute(
                "INSERT INTO receipts VALUES(?,?,?,?)",
                (rec["id"], event, canonical(rec), request),
            )
    db.close()
    return rows


def table_counts(path):
    db = sqlite3.connect(path)
    try:
        return store.counts(db)
    finally:
        db.close()


def receipts(c):
    return {r["request_id"]: r for r in c.data("SELECT data FROM receipts")}


def decisions(c):
    return {
        d["request_id"]: d["type"]
        for d in c.data("SELECT data FROM approval_decisions")
    }


SCHEMAS = Path(__file__).parents[1] / "schemas"


def enum(name, field):
    return json.loads((SCHEMAS / f"{name}.json").read_text())["properties"][field][
        "enum"
    ]


def assert_upgraded(c, rows):
    assert c.q("PRAGMA user_version") in ([(store.CURRENT,)], [[store.CURRENT]])
    # Upgraded rows stay inside the published contracts.
    assert {r["state"] for r in receipts(c).values()} <= set(enum("receipts", "state"))
    for d in c.data("SELECT data FROM approval_decisions"):
        assert d["type"] in enum("approval_decisions", "type") and d["device"] in enum(
            "approval_decisions", "device"
        )
    assert decisions(c)[rows["waiting"]] == "needs_review"
    assert [r["state"] for r in receipts(c).values()] == ["blocked", "unknown", "done"]
    # Nothing from v1 can be claimed, now or later, and the executor writes no file.
    assert c.claim_executable(FAR) == []
    assert tick(c, now=FAR) == []
    assert not (c.home / "mock").exists()
    with pytest.raises(ValueError):
        c.decide(
            dict(
                request_id=rows["waiting"],
                digest=c.get("approval_requests", rows["waiting"])["digest"],
                type="approve",
                device="mac",
            )
        )
    with pytest.raises(ValueError):
        c.cancel(rows["pending_undo"])
    assert sum(t == "needs_review" for t in decisions(c).values()) == 1
    assert c.q("SELECT count(*) FROM commitment_links") in ([(0,)], [[0]])


@pytest.mark.parametrize("backend", BACKENDS)
def test_stores_in_one_folder_stay_apart(tmp_path, backend):
    a = Core(tmp_path / "a.db", backend)
    a.ingest(dict(source="paste", kind="user_share", subject="private A"))
    b = Core(tmp_path / "b.db", backend)
    assert b.q("SELECT count(*) FROM events") in ([(0,)], [[0]])
    again = Core(a.path, backend)
    assert again.path == a.path and again.file == a.file
    assert again.q("SELECT count(*) FROM events") in ([(1,)], [[1]])
    assert a.file == tmp_path / "v2" / "a.db" and b.file == tmp_path / "v2" / "b.db"


@pytest.mark.parametrize("backend", BACKENDS)
def test_new_store(tmp_path, backend):
    c = Core(tmp_path / "lounge.db", backend)
    assert c.file == tmp_path / "v2" / "lounge.db"
    assert not (tmp_path / "lounge.db").exists()
    assert c.q("PRAGMA user_version") in ([(store.CURRENT,)], [[store.CURRENT]])
    assert os.stat(c.file).st_mode & 0o077 == 0


@pytest.mark.parametrize("backend", BACKENDS)
def test_v1_upgrade_blocks_every_old_approval(tmp_path, backend):
    legacy = tmp_path / "lounge.db"
    rows = v1_store(legacy)
    # A reader still holds the old store open with a write only in its WAL.
    reader = sqlite3.connect(legacy, isolation_level=None)
    reader.execute("PRAGMA wal_autocheckpoint=0")
    reader.execute("INSERT INTO inbox VALUES('late','')")
    before = table_counts(legacy)
    c = Core(legacy, backend)
    reader.close()
    assert_upgraded(c, rows)
    after = store.counts(store.connect(c.file))
    assert after["inbox"] == before["inbox"] == 1
    assert {
        t: after[t] for t in before if t not in ("approval_decisions", "bridge_queue")
    } == {
        t: n
        for t, n in before.items()
        if t not in ("approval_decisions", "bridge_queue")
    }
    assert after["approval_decisions"] == before["approval_decisions"] + 1
    # The Mac and phone drop the old cards: one decided and two receipt updates.
    kinds = [k for (k,) in c.q("SELECT kind FROM bridge_queue ORDER BY seq")]
    assert sorted(kinds) == ["decided", "receipt", "receipt"]
    # The old path no longer holds a store an old binary could run, and the backup keeps v1 as it was.
    assert not legacy.exists()
    (backup,) = (tmp_path / "backups").glob("v1-*.db")
    assert table_counts(backup) == before
    assert list((tmp_path / "backups").glob("retired-v1-*/lounge.db"))
    for b in BACKENDS:
        for _ in range(2):
            assert_upgraded(Core(legacy, b), rows)


def test_refuses_unknown_and_future_stores(tmp_path):
    unknown = tmp_path / "unknown.db"
    db = sqlite3.connect(unknown)
    db.execute("CREATE TABLE events(id)")
    db.close()
    with pytest.raises(store.StoreError, match="no version"):
        Core(unknown, "ref")
    assert not (tmp_path / "v2" / "unknown.db").exists()
    future = tmp_path / "future.db"
    Core(future, "ref")
    db = sqlite3.connect(tmp_path / "v2" / "future.db")
    db.execute("PRAGMA user_version=9")
    db.close()
    for b in BACKENDS:
        with pytest.raises((store.StoreError, ValueError), match="version"):
            Core(future, b)


@pytest.mark.parametrize("backend", BACKENDS)
@pytest.mark.parametrize("version", [0, 1, 99])
def test_files_that_appear_later_at_the_old_path_stay(tmp_path, backend, version):
    legacy = tmp_path / "lounge.db"
    Core(legacy, backend).ingest(
        dict(source="paste", kind="user_share", subject="v2 row")
    )
    db = sqlite3.connect(legacy)
    db.execute("CREATE TABLE kept(x)")
    db.execute("INSERT INTO kept VALUES('later')")
    db.execute(f"PRAGMA user_version={version}")
    db.commit()
    db.close()
    for b in BACKENDS:
        again = Core(legacy, b)
        assert again.q("SELECT count(*) FROM events") in ([(1,)], [[1]])
    db = sqlite3.connect(legacy)
    assert db.execute("SELECT x FROM kept").fetchall() == [("later",)]
    assert db.execute("PRAGMA user_version").fetchone()[0] == version
    db.close()
    assert not (tmp_path / "backups").exists()


def test_replaced_old_file_survives_an_interrupted_retire(tmp_path):
    legacy = tmp_path / "lounge.db"
    rows = v1_store(legacy)
    code = "import sys;from cottage.core import Core;Core(sys.argv[1],'ref')"
    env = dict(os.environ, LOUNGE_MIGRATE_CRASH="retire")
    assert (
        subprocess.run([sys.executable, "-c", code, str(legacy)], env=env).returncode
        == 70
    )
    # Someone puts a different store at the old path before the next open.
    os.replace(legacy, tmp_path / "moved.db")
    db = sqlite3.connect(legacy)
    db.execute("PRAGMA user_version=99")
    db.execute("CREATE TABLE kept(x)")
    db.close()
    for b in BACKENDS:
        assert_upgraded(Core(legacy, b), rows)
    assert legacy.exists() and table_counts(legacy) == {"kept": 0}
    assert not list((tmp_path / "backups").glob("retired-v1-*"))


def test_refuses_while_a_v1_host_runs(tmp_path):
    legacy = tmp_path / "lounge.db"
    v1_store(legacy)
    before = table_counts(legacy)
    holder = subprocess.Popen(
        [
            sys.executable,
            "-c",
            "import fcntl,sys,time;f=open(sys.argv[1],'a');fcntl.flock(f,fcntl.LOCK_EX);print('held',flush=True);time.sleep(30)",
            str(tmp_path / "runner.lock"),
        ],
        stdout=subprocess.PIPE,
        text=True,
    )
    try:
        assert holder.stdout.readline().strip() == "held"
        with pytest.raises(store.StoreError, match="another Lounge host"):
            Core(legacy, "ref")
    finally:
        holder.kill()
        holder.wait()
    assert table_counts(legacy) == before
    assert not (tmp_path / "v2" / "lounge.db").exists()


@pytest.mark.parametrize("step", store.STEPS)
def test_crash_at_each_step_upgrades_once(tmp_path, step):
    legacy = tmp_path / "lounge.db"
    rows = v1_store(legacy)
    before = table_counts(legacy)
    code = "import sys;from cottage.core import Core;Core(sys.argv[1],'ref')"
    env = dict(os.environ, LOUNGE_MIGRATE_CRASH=step)
    crashed = subprocess.run([sys.executable, "-c", code, str(legacy)], env=env)
    assert crashed.returncode == 70
    target = tmp_path / "v2" / "lounge.db"
    if step == "retire":
        assert target.exists() and legacy.exists()
    else:
        # Stopped before activation: the old store is untouched and no v2 store is active.
        assert not target.exists()
        assert table_counts(legacy) == before
    for b in BACKENDS:
        assert_upgraded(Core(legacy, b), rows)
    assert not legacy.exists()
    assert not list((tmp_path / "v2").glob(".migrating-*"))


@pytest.mark.parametrize("backend", BACKENDS)
def test_host_cycle_never_resumes_upgraded_requests(tmp_path, monkeypatch, backend):
    from lounge import service

    legacy = tmp_path / "lounge.db"
    v1_store(legacy)
    db = sqlite3.connect(legacy)
    # A v1 flow waiting for the next event, already due.
    db.execute(
        "INSERT INTO timers VALUES('t0','e0',?,?)",
        (PAST, canonical(dict(flow="meeting", mode="replay", wait="1h"))),
    )
    db.commit()
    db.close()
    c = Core(legacy, backend)
    resumed, driven = [], []
    monkeypatch.setattr(service, "resume_or_stop", lambda c, r: resumed.append(r["id"]))
    monkeypatch.setattr(service, "drive", lambda *a: driven.append(a))
    for _ in range(3):
        service.cycle(c, "replay")
    assert resumed == [] and driven == []
    assert tick(c, now=FAR) == [] and not (c.home / "mock").exists()
    # The v1 wait stays as history.
    assert c.q("SELECT count(*) FROM timers") in ([(1,)], [[1]])


@pytest.mark.parametrize("backend", BACKENDS)
def test_items_seen_before_the_upgrade_stay_seen(tmp_path, backend):
    from cottage import revisions

    legacy = tmp_path / "lounge.db"
    item = dict(
        source="feed",
        kind="posting",
        subject="공고",
        url="https://example.org/a",
        payload=dict(text="마감 17일"),
    )
    db = sqlite3.connect(legacy)
    for sql in store.statements((store.FOLDER / "001.sql").read_text()):
        db.execute(sql)
    db.execute("PRAGMA user_version=1")
    old = dict(item, id="v1event", ts=PAST)
    db.execute(
        "INSERT INTO events VALUES(?,?,?,1)",
        (old["id"], revisions.legacy_key(old), canonical(old)),
    )
    db.commit()
    db.close()
    c = Core(legacy, backend)
    kind, e = c.ingest(item)
    assert kind == "Duplicate" and e["id"] == "v1event"
    kind, e = c.ingest(dict(item, payload=dict(text="마감 18일")))
    assert kind == "New" and e["revision"]["revision"] == 2


@pytest.mark.parametrize("backend", BACKENDS)
def test_commitment_links_v2(tmp_path, backend):
    legacy = tmp_path / "lounge.db"
    v1_store(legacy)
    c = Core(legacy, backend)
    assert c.q("SELECT count(*) FROM commitment_links") in ([(0,)], [[0]])
    now = "2026-12-16T00:00:00.000Z"
    for owner, key, event in [
        ("local", "calendar:work:review/slot1", "e0"),
        ("local", "calendar:work:review/slot2", "e1"),
        ("other", "calendar:work:x", "e2"),
    ]:
        c.q(
            "INSERT INTO object_heads VALUES(?,?,?,?,?,?)",
            owner,
            key,
            1,
            event,
            "open",
            now,
        )
        c.q(
            "INSERT INTO revisions VALUES(?,?,?,?,?,?,?,?,?)",
            owner,
            key,
            1,
            event,
            "1",
            "h",
            "revised",
            1,
            now,
        )

    def link(
        owner, key, evidence, basis="calendar_uid", account="gmail:work", message="m1"
    ):
        c.q(
            "INSERT INTO commitment_links VALUES(?,?,?,?,?,?,?,?)",
            owner,
            account,
            "t1",
            message,
            key,
            evidence,
            basis,
            now,
        )

    link("local", "calendar:work:review/slot1", "v0")
    # One mail can carry two commitments.
    link("local", "calendar:work:review/slot2", "v1", basis="reply_ref")
    bad = (sqlite3.IntegrityError, ValueError)
    with pytest.raises(bad):
        link("local", "calendar:work:review/slot1", "v0")
    with pytest.raises(bad):
        link(
            "local", "calendar:work:review/slot1", "v2", message="m2"
        )  # evidence of another owner
    with pytest.raises(bad):
        link("local", "calendar:work:review/slot1", "v0", basis="subject", message="m3")
    with pytest.raises(bad):
        link("local", "calendar:work:review/slot1", "v0", account="work", message="m4")
    with pytest.raises(bad):
        link("local", "calendar:work:missing", "v0", message="m5")
    for b in BACKENDS:
        again = Core(legacy, b)
        assert again.q("SELECT count(*) FROM commitment_links") in ([(2,)], [[2]])
        assert again.q("PRAGMA foreign_key_check") == []


def v2_host(tmp_path, monkeypatch):
    """A v2 host as 22e6bba ran it: one open request, its newest pages still in the WAL, the connection open."""
    from test_revisions import mail, propose

    with monkeypatch.context() as m:
        m.setattr(store, "CURRENT", 2)
        c = Core(tmp_path / "lounge.db", "ref")
        _, e = c.ingest(mail("m1", "시안은 17일까지 드릴게요."))
        r = propose(c, e, "17일에 드립니다")
    assert c.q("PRAGMA user_version") == [(2,)]
    assert c.file.with_name(c.file.name + "-wal").stat().st_size
    return c, r


def open_request(c, r):
    assert c.q("PRAGMA user_version") in ([(store.CURRENT,)], [[store.CURRENT]])
    assert c.q("SELECT count(*) FROM approval_requests") in ([(1,)], [[1]])
    # Nothing about approvals changes after v2: the open request stays open.
    assert not c.data("SELECT data FROM approval_decisions WHERE id=?", r["id"])


def test_a_v2_store_gains_rooms_and_keeps_every_open_request(tmp_path, monkeypatch):
    c, r = v2_host(tmp_path, monkeypatch)
    before = table_counts(c.file)
    for b in BACKENDS:
        again = Core(tmp_path / "lounge.db", b)
        open_request(again, r)
        assert again.q("SELECT count(*) FROM rooms") in ([(0,)], [[0]])
    after = {k: n for k, n in table_counts(again.file).items() if k in before}
    assert after == before


@pytest.mark.parametrize("step", ["backup", "copy", "migrate", "verify", "activate"])
def test_a_v2_upgrade_stopped_at_any_step_keeps_the_open_request(
    tmp_path, monkeypatch, step
):
    c, r = v2_host(tmp_path, monkeypatch)
    code = "import sys;from cottage.core import Core;Core(sys.argv[1],'ref')"
    env = dict(os.environ, LOUNGE_MIGRATE_CRASH=step)
    run = subprocess.run(
        [sys.executable, "-c", code, str(tmp_path / "lounge.db")], env=env
    )
    assert run.returncode == 70
    for b in BACKENDS:
        for _ in range(2):
            open_request(Core(tmp_path / "lounge.db", b), r)


def test_a_v2_store_written_during_the_upgrade_is_left_as_it_was(tmp_path, monkeypatch):
    c, r = v2_host(tmp_path, monkeypatch)
    real = store.reopen_checks

    def write_meanwhile(path, expected):
        real(path, expected)
        # The old host writes again after the checkpoint, before the new file takes its place.
        from test_revisions import mail

        c.ingest(mail("m2", "하나 더 왔어요."))

    monkeypatch.setattr(store, "reopen_checks", write_meanwhile)
    with pytest.raises(store.StoreError, match="changed during the upgrade"):
        Core(tmp_path / "lounge.db", "ref")
    monkeypatch.undo()
    db = sqlite3.connect(c.file)
    assert db.execute("PRAGMA user_version").fetchone()[0] == 2
    assert db.execute("SELECT count(*) FROM events").fetchone()[0] == 2
    db.close()
