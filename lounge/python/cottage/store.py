"""Open the v2 ledger. Older stores are copied, upgraded and checked before the host uses them.

A store is named by its v1 path, such as <home>/lounge.db. Its v2 file is <home>/v2/lounge.db, and each name
in a folder stays a separate store. A v1 binary still opens the old path and would not refuse a newer schema, so the
upgraded file never takes the old name, and the old file moves to backups.
"""

import json
import os
import shutil
import sqlite3
import time
from contextlib import contextmanager
from pathlib import Path

from .oslock import lock

CURRENT = 4
FOLDER = Path(__file__).with_name("migrations")
STEPS = ("backup", "copy", "migrate", "verify", "activate", "retire")


class StoreError(RuntimeError):
    pass


def active(path):
    path = Path(path)
    return path.parent / "v2" / path.name


def script(start):
    return "".join(
        (FOLDER / f"{v:03d}.sql").read_text() for v in range(start + 1, CURRENT + 1)
    )


def statements(sql):
    buf = ""
    for line in sql.splitlines(keepends=True):
        buf += line
        if sqlite3.complete_statement(buf):
            if buf.strip():
                yield buf
            buf = ""
    if buf.strip():
        raise StoreError("incomplete migration statement")


def upgrade(db, start):
    """Apply every step after start and set the version in one transaction."""
    db.execute("BEGIN IMMEDIATE")
    try:
        if start == 0:
            require_empty(db)
        for sql in statements(script(start)):
            db.execute(sql)
        db.execute(f"PRAGMA user_version={CURRENT}")
        problems = db.execute("PRAGMA foreign_key_check").fetchall()
        if problems:
            raise StoreError(f"foreign key errors {len(problems)}")
        db.execute("COMMIT")
    except BaseException:
        if db.in_transaction:
            db.execute("ROLLBACK")
        raise


def tables(db):
    return [
        n
        for (n,) in db.execute(
            "SELECT name FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name"
        )
    ]


def require_empty(db):
    if tables(db):
        raise StoreError("unversioned store with tables")


def counts(db):
    return {
        t: db.execute(f'SELECT count(*) FROM "{t}"').fetchone()[0] for t in tables(db)
    }


def health(db):
    ok = db.execute("PRAGMA integrity_check").fetchone()[0]
    fk = db.execute("PRAGMA foreign_key_check").fetchall()
    if ok != "ok" or fk:
        raise StoreError(f"integrity {ok}, foreign key errors {len(fk)}")


def connect(path, readonly=False):
    if readonly:
        db = sqlite3.connect(f"file:{path}?mode=ro", uri=True, isolation_level=None)
    else:
        db = sqlite3.connect(str(path), isolation_level=None, check_same_thread=False)
    db.execute("PRAGMA busy_timeout=10000")
    db.execute("PRAGMA foreign_keys=ON")
    return db


def version(path):
    # A read-only URI cannot open a WAL store whose -shm is missing. Reading does not write the file.
    db = connect(path)
    try:
        v = db.execute("PRAGMA user_version").fetchone()[0]
        if v == 0 and tables(db):
            raise StoreError(f"{path} has tables but no version")
        return v
    finally:
        db.close()


def open_current(path):
    """Connection for the host. Nothing is written before the version check."""
    db = connect(path)
    v = db.execute("PRAGMA user_version").fetchone()[0]
    if v != CURRENT:
        db.close()
        raise StoreError(f"store version {v}, expected {CURRENT}")
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA secure_delete=ON")
    return db


@contextmanager
def locked(path, wait=True):
    with open(path, "a") as f:
        try:
            lock(f, wait)
        except BlockingIOError:
            raise StoreError(
                "another Lounge host is running; stop it before the upgrade"
            ) from None
        yield


def crash(step):
    # Tests stop the process at each step without cleanup.
    if os.environ.get("LOUNGE_MIGRATE_CRASH") == step:
        os._exit(70)


def sync_dir(path):
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def move_all(files, folder):
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    for f in files:
        if f.exists():
            os.replace(f, folder / f.name)


# How an upgrade names what it leaves in <home>/backups: a stamp of UTC time, the store's file name and the process.
STAMP = r"\d{8}T\d{6}-(?P<name>.+)-\d+"


def backup_candidates(home):
    """Files in <home>/backups named the way an upgrade names them: v<N>-<stamp>.db copies, the store's own file
    and its sidecars in retired-v1-<stamp>, the half-made copy in failed-<stamp>, and the old sidecars in
    replaced-v<N>-<stamp>. Links are never followed. A name proves nothing alone: whether a file really is a ledger
    copy is for the caller to check."""
    import re

    folder = Path(home) / "backups"
    if not folder.is_dir() or folder.is_symlink():
        return []
    found = [f for f in folder.iterdir() if re.fullmatch(rf"v\d+-{STAMP}\.db", f.name)]
    for d in folder.iterdir():
        m = re.fullmatch(rf"(retired-v1|failed|replaced-v\d+)-{STAMP}", d.name)
        if not m or not d.is_dir() or d.is_symlink():
            continue
        name = re.escape(m["name"])
        own = rf"({name}|\.migrating-{name}-.+)(-wal|-shm)?"
        found += [f for f in d.iterdir() if re.fullmatch(own, f.name)]
    return sorted(f for f in found if f.is_file() and not f.is_symlink())


def sidecars(path):
    return [
        path,
        path.with_name(path.name + "-wal"),
        path.with_name(path.name + "-shm"),
    ]


def reopen_checks(path, expected):
    """Open the copy as both ledgers would, twice each."""
    from . import core

    backends = ["ref"] + (["rust"] if core._core else [])
    for backend in backends:
        for _ in range(2):
            if backend == "rust":
                db = core._core.Database(str(path))
                rows = __import__("json").loads(db.query("PRAGMA user_version", "[]"))
                del db
                if rows != [[CURRENT]]:
                    raise StoreError(f"rust reopen version {rows}")
            else:
                db = open_current(path)
                try:
                    health(db)
                    if counts(db) != expected:
                        raise StoreError("row counts changed on reopen")
                finally:
                    db.close()


def prepare(path):
    """Return the v2 file for the store named path, creating or upgrading it first."""
    legacy = Path(path)
    home = legacy.parent
    target = active(legacy)
    target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with locked(target.parent / f".{legacy.name}.migrate.lock"):
        stamp = (
            time.strftime("%Y%m%dT%H%M%S", time.gmtime())
            + f"-{legacy.name}-{os.getpid()}"
        )
        backups = home / "backups"
        stale = sorted(target.parent.glob(f".migrating-{legacy.name}-*"))
        stale = [f for f in stale if not f.name.endswith(("-wal", "-shm"))]
        if stale:
            # A run stopped mid-upgrade. Keep the partial copy for diagnosis, never activate it.
            move_all(
                [s for f in stale for s in sidecars(f)], backups / f"failed-{stamp}"
            )
        if target.exists():
            v = version(target)
            if v == CURRENT:
                finish_retire(home, legacy, backups, stamp)
                return target
            if not 2 <= v < CURRENT:
                raise StoreError(f"store version {v} is not supported by this build")
            source = target
        elif legacy.exists() and version(legacy) != 0:
            v = version(legacy)
            if v != 1:
                raise StoreError(
                    f"legacy store version {v} is not supported by this build"
                )
            source = legacy
        else:
            # Nothing was upgraded, so an empty file at the old path is left as it is.
            fresh(target)
            return target
        with locked(home / "runner.lock", wait=False):
            migrate(
                source,
                v,
                target,
                backups,
                stamp,
                origin=legacy if source == legacy else None,
            )
            if source == legacy:
                crash("retire")
                finish_retire(home, legacy, backups, stamp, held=True)
        return target


def fresh(target):
    tmp = target.with_name(f".migrating-{target.name}-new-{os.getpid()}")
    tmp.touch(mode=0o600)
    db = connect(tmp)
    try:
        upgrade(db, 0)
    finally:
        db.close()
    os.replace(tmp, target)
    sync_dir(target.parent)


def retire(legacy, backups, stamp):
    if legacy.exists():
        move_all(sidecars(legacy), backups / f"retired-v1-{stamp}")


def identity(path):
    s = os.stat(path)
    return [s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns]


def marker(legacy):
    return active(legacy).with_name(f".{legacy.name}.upgraded-from")


def finish_retire(home, legacy, backups, stamp, held=False):
    """Move the old file aside only if it is the exact file this store was upgraded from.

    A file that appears later at the old path, a newer version or one of unknown origin, stays where it is.
    """
    mark = marker(legacy)
    if not mark.exists():
        return
    if not held:
        try:
            with locked(home / "runner.lock", wait=False):
                return finish_retire(home, legacy, backups, stamp, held=True)
        except StoreError:
            return  # A host holds the lock; try again on the next open.
    if legacy.exists() and identity(legacy) == json.loads(mark.read_text()):
        retire(legacy, backups, stamp)
    mark.unlink()


def migrate(source, start, target, backups, stamp, origin=None):
    backups.mkdir(mode=0o700, parents=True, exist_ok=True)
    backup = backups / f"v{start}-{stamp}.db"
    tmp = target.with_name(f".migrating-{target.name}-{stamp}")
    crash("backup")
    src = connect(source)
    try:
        if source == target:
            # Upgrading in place: move every page out of the WAL into the file first. If the run stops anywhere
            # after this, the file at the active path still holds the latest rows on its own.
            busy, log, done = src.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
            if busy or log not in (0, -1):
                raise StoreError(
                    "the store is still being written; stop every Lounge process before the upgrade"
                )
        backup.touch(mode=0o600)
        dst = sqlite3.connect(str(backup))
        src.backup(dst)
        dst.close()
    finally:
        src.close()
    db = connect(backup)
    try:
        health(db)
        before = counts(db)
        undecided = db.execute(
            "SELECT count(*) FROM approval_requests a LEFT JOIN approval_decisions d ON d.id=a.id WHERE d.id IS NULL"
        ).fetchone()[0]
        held = db.execute(
            "SELECT count(*) FROM receipts WHERE json_extract(data,'$.state') IN ('pending_undo','executing')"
        ).fetchone()[0]
    finally:
        db.close()
    try:
        crash("copy")
        shutil.copyfile(backup, tmp)
        os.chmod(tmp, 0o600)
        crash("migrate")
        db = connect(tmp)
        try:
            upgrade(db, start)
            health(db)
            after = counts(db)
            # Only the step from v1 closes approvals. Later steps add tables and change no row.
            closes = start < 2
            expected = dict(
                before,
                approval_decisions=before["approval_decisions"] + undecided * closes,
            )
            expected["bridge_queue"] = (
                before["bridge_queue"] + (undecided + held) * closes
            )
            kept = {t: after[t] for t in before}
            if kept != expected:
                raise StoreError(f"rows changed during upgrade {kept} != {expected}")
            live = (
                db.execute(
                    "SELECT count(*) FROM receipts WHERE json_extract(data,'$.state') IN ('pending_undo','executing')"
                ).fetchone()[0]
                + db.execute(
                    "SELECT count(*) FROM approval_requests a LEFT JOIN approval_decisions d ON d.id=a.id WHERE d.id IS NULL"
                ).fetchone()[0]
            )
            if live and closes:
                raise StoreError(f"{live} v1 approvals could still run")
            db.execute("PRAGMA journal_mode=DELETE")
        finally:
            db.close()
        crash("verify")
        reopen_checks(tmp, after)
        with open(tmp, "rb") as f:
            os.fsync(f.fileno())
        if origin is not None:
            mark = marker(origin)
            mark.write_text(json.dumps(identity(origin)))
            os.chmod(mark, 0o600)
        crash("activate")
        if source == target:
            wal = target.with_name(target.name + "-wal")
            if wal.exists() and wal.stat().st_size:
                # Something wrote after the checkpoint. Keep the old file as it is and stop.
                raise StoreError(
                    "the store changed during the upgrade; stop every Lounge process and start again"
                )
        os.replace(tmp, target)
        if source == target:
            # The old file's empty WAL and index belong to the old pages. Never let SQLite read them beside the new file.
            move_all(sidecars(target)[1:], backups / f"replaced-v{start}-{stamp}")
        sync_dir(target.parent)
    except BaseException:
        move_all([s for s in sidecars(tmp)], backups / f"failed-{stamp}")
        raise
