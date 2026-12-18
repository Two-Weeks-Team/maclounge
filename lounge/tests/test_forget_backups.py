"""Forgetting reaches the ledger copies upgrades left in backups, and nothing else there."""

import json
import os
import sqlite3

import pytest
from cottage.core import Core
from lounge.controls import PENDING, forget, forget_in_backups
from lounge.runner import handle, seed
from lounge.scenes import SCENES


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "lounge.db", request.param)
    seed(c)
    return c


def copy_to(c, path):
    """A ledger copy as an upgrade makes it, through SQLite's own backup."""
    path.parent.mkdir(parents=True, exist_ok=True)
    c.q("PRAGMA wal_checkpoint(TRUNCATE)")
    src, dst = sqlite3.connect(str(c.file)), sqlite3.connect(str(path))
    src.backup(dst)
    src.close()
    dst.close()
    return path


def events_in(path):
    db = sqlite3.connect(str(path))
    try:
        return {x for (x,) in db.execute("SELECT id FROM events")}
    finally:
        db.close()


@pytest.fixture
def home(c, tmp_path):
    """Two commitments, copied where upgrades put copies, beside files the store did not make."""
    mine = handle(c, SCENES["promise_17"], "replay")["id"]
    other = handle(c, SCENES["customer"], "replay")["id"]
    b = tmp_path / "backups"
    copies = [
        copy_to(c, b / "v2-20261201T000000-lounge.db-1.db"),
        copy_to(c, b / "retired-v1-20261201T000000-lounge.db-1" / "lounge.db"),
    ]
    elsewhere = copy_to(c, tmp_path / "elsewhere" / "keep.db")
    os.symlink(elsewhere, b / "v2-20261202T000000-link.db")
    (b / "v9-mine-notes.db").write_text("사용자 메모: " + mine)
    db = sqlite3.connect(str(b / "v3-20261203T000000-photos.db"))
    db.execute("CREATE TABLE photos(id TEXT)")
    db.execute("INSERT INTO photos VALUES(?)", (mine,))
    db.commit()
    db.close()
    (b / "retired-v1-20261201T000000-lounge.db-1" / "notes.txt").write_text(
        "사용자 파일"
    )
    return dict(mine=mine, other=other, copies=copies, elsewhere=elsewhere, b=b)


def untouched(h):
    b = h["b"]
    assert h["mine"] in events_in(h["elsewhere"]), "a link's target is never followed"
    assert (b / "v2-20261202T000000-link.db").is_symlink()
    assert (b / "v9-mine-notes.db").read_text().endswith(h["mine"])
    db = sqlite3.connect(str(b / "v3-20261203T000000-photos.db"))
    assert db.execute("SELECT id FROM photos").fetchall() == [(h["mine"],)]
    db.close()
    assert (
        b / "retired-v1-20261201T000000-lounge.db-1" / "notes.txt"
    ).read_text() == "사용자 파일"


def test_forgetting_one_event_takes_it_out_of_every_copy_and_keeps_the_rest(c, home):
    assert forget(c, home["mine"]) == []
    for path in home["copies"]:
        assert events_in(path) == {home["other"]}, path
        assert home["mine"].encode() not in path.read_bytes(), (
            "nothing of it can be read back from the file"
        )
    untouched(home)
    assert not (home["b"] / PENDING).exists()


def test_a_locked_copy_waits_and_is_forgotten_once_it_can_be_read(c, home):
    locked = home["copies"][0]
    hold = sqlite3.connect(str(locked), isolation_level=None)
    hold.execute("BEGIN EXCLUSIVE")
    try:
        waiting = forget(c, home["mine"])
    finally:
        hold.execute("ROLLBACK")
        hold.close()
    assert waiting == [str(locked.relative_to(c.home))]
    assert events_in(locked) == {home["mine"], home["other"]}, (
        "a copy that cannot be read is kept, not removed"
    )
    assert events_in(home["copies"][1]) == {home["other"]}, (
        "the other copy is not held up"
    )
    record = json.loads((home["b"] / PENDING).read_text())
    assert record == {waiting[0]: [home["mine"]]}
    assert forget_in_backups(c.home, None, ask=False) == []
    assert events_in(locked) == {home["other"]}
    assert not (home["b"] / PENDING).exists()
    untouched(home)


def test_forgetting_everything_removes_only_the_ledger_copies(c, home):
    wal = home["b"] / "replaced-v2-20261201T000000-lounge.db-1" / "lounge.db-wal"
    wal.parent.mkdir()
    wal.write_bytes(b"\x37\x7f\x06\x82" + b"\x00" * 28)
    assert forget(c) == []
    for path in home["copies"]:
        assert not path.exists()
    assert not wal.parent.exists(), "an emptied folder the upgrade made goes"
    assert (home["b"] / "retired-v1-20261201T000000-lounge.db-1").is_dir(), (
        "a folder with the user's file stays"
    )
    untouched(home)


def test_a_locked_copy_is_not_removed_unchecked_when_forgetting_everything(c, home):
    locked = home["copies"][1]
    hold = sqlite3.connect(str(locked), isolation_level=None)
    hold.execute("BEGIN EXCLUSIVE")
    try:
        waiting = forget(c)
    finally:
        hold.execute("ROLLBACK")
        hold.close()
    assert waiting == [str(locked.relative_to(c.home))]
    assert locked.exists() and not home["copies"][0].exists()
    assert forget_in_backups(c.home, None, ask=False) == []
    assert not locked.exists()
    untouched(home)


def test_a_database_that_only_looks_like_a_copy_is_kept_and_shown(c, home):
    b = home["b"]
    for name in ("v1-calendar.db", "v2-20261204T000000-calendar.db-7.db"):
        db = sqlite3.connect(str(b / name))
        db.execute("CREATE TABLE events(id TEXT PRIMARY KEY, appointment TEXT)")
        db.execute("INSERT INTO events VALUES('calendar-only','SYNTHETIC_APPOINTMENT')")
        db.commit()
        db.close()
    waiting = forget(c)
    assert (b / "v1-calendar.db").exists(), (
        "a name unlike an upgrade's is never a candidate"
    )
    assert (b / "v2-20261204T000000-calendar.db-7.db").exists(), (
        "an upgrade's name without a ledger inside is kept"
    )
    assert waiting == ["backups/v2-20261204T000000-calendar.db-7.db"], (
        "and shown as not checked"
    )
    for path in home["copies"]:
        assert not path.exists()
    untouched(home)


def test_forgetting_everything_takes_away_only_the_folders_it_emptied(c, tmp_path):
    handle(c, SCENES["promise_17"], "replay")
    b = tmp_path / "backups"
    emptied = b / "retired-v1-20261201T000000-lounge.db-1"
    kept = b / "retired-v1-20261202T000000-lounge.db-1"
    copy_to(c, emptied / "lounge.db")
    copy_to(c, kept / "lounge.db")
    (kept / "notes.txt").write_text("사용자 파일")
    mine = b / "retired-v1-20261203T000000-lounge.db-1"
    mine.mkdir()  # Empty, but not emptied by forgetting: left as it was.
    assert forget(c) == []
    assert not emptied.exists()
    assert (kept / "notes.txt").read_text() == "사용자 파일"
    assert not (kept / "lounge.db").exists()
    assert mine.is_dir()


def test_a_failing_profile_update_still_forgets_the_copies(c, home, monkeypatch):
    from lounge import controls

    (c.home / "profile.md").write_text("# 프로필\n")
    monkeypatch.setattr(
        controls, "profile", lambda c: (_ for _ in ()).throw(OSError("disk"))
    )
    with pytest.raises(OSError):
        forget(c, home["mine"])
    for path in home["copies"]:
        assert events_in(path) == {home["other"]}, path
    untouched(home)
    assert not (home["b"] / PENDING).exists()


@pytest.mark.parametrize("everything", [False, True])
def test_a_forget_that_stops_after_the_commit_is_finished_by_asking_again(
    c, home, monkeypatch, everything
):
    from lounge import controls

    real = controls.forget_in_backups
    monkeypatch.setattr(
        controls,
        "forget_in_backups",
        lambda *a, **k: (_ for _ in ()).throw(KeyboardInterrupt()),
    )
    with pytest.raises(KeyboardInterrupt):
        forget(c, None if everything else home["mine"])
    # The ledger forgot; the copies still hold it, and the record says so.
    assert not c.q("SELECT 1 FROM events WHERE id=?", home["mine"])
    assert all(home["mine"] in events_in(p) for p in home["copies"])
    assert (home["b"] / PENDING).exists()
    monkeypatch.setattr(controls, "forget_in_backups", real)
    assert forget(c, home["mine"]) == []
    for path in home["copies"]:
        if everything:
            assert not path.exists()
        else:
            assert events_in(path) == {home["other"]}, path
    untouched(home)
    assert not (home["b"] / PENDING).exists()


def test_forgetting_an_unknown_event_is_still_refused(c, home):
    with pytest.raises(ValueError):
        forget(c, "no-such-event")


@pytest.mark.parametrize("everything", [False, True])
def test_a_forget_that_rolls_back_leaves_every_copy_for_what_stays(
    c, home, monkeypatch, everything
):
    """What a forget records for the copies just before its commit applies only once the ledger forgot it: after a
    failed commit, forgetting another promise keeps this one in every copy, and asking again finishes the job."""
    from lounge import controls

    q = c.q

    def no_commit(sql, *args, **kw):
        if sql.strip().upper() == "COMMIT":
            raise OSError("commit")
        return q(sql, *args, **kw)

    with monkeypatch.context() as m:
        m.setattr(c, "q", no_commit)
        with pytest.raises(OSError):
            controls.forget(c, None if everything else home["other"])
    assert {e for (e,) in c.q("SELECT id FROM events")} == {
        home["mine"],
        home["other"],
    }
    assert controls.forget(c, home["mine"]) == []
    for path in home["copies"]:
        assert path.exists() and events_in(path) == {home["other"]}, path
    untouched(home)
    # Asking again, now that it commits, does what was asked.
    controls.forget(c, None if everything else home["other"])
    for path in home["copies"]:
        assert not path.exists() if everything else events_in(path) == set(), path
    untouched(home)
