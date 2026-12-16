"""What a Lounge host needs from the operating system, kept in one place: an exclusive lock, the generation of the
ledger it serves, and the endpoint the Mac connects to. Only the POSIX endpoint exists so far; on another system the
host stops at start with a message instead of listening somewhere unprotected."""

import json
import os
import time
from contextlib import ExitStack, contextmanager
import socket
import stat
from pathlib import Path

from cottage.core import require, uid
from cottage.oslock import lock

from .paths import ROOT

FRAMES = json.loads((ROOT / "schemas/host-frames.json").read_text())
ACCEPTED = frozenset(FRAMES["accepted"])
BOUND = frozenset(FRAMES["generation_bound"])


def generation(store_dir):
    """The generation of the ledger in store_dir: made once with the ledger and kept beside it, so a new or moved
    ledger has a new one."""
    path = Path(store_dir) / "host-generation"
    try:
        return path.read_text().strip()
    except FileNotFoundError:
        pass
    return rotate(store_dir)


def rotate(store_dir):
    """Starts a new generation: every request the Mac stamped with an earlier one is refused from now on."""
    path = Path(store_dir) / "host-generation"
    value = uid()
    tmp = path.with_suffix(".tmp")
    tmp.write_text(value + "\n")
    os.replace(tmp, path)
    return value


WAITING = ("pending_undo", "executing")


@contextmanager
def reading(c, wait=True):
    """Held while the host reads frames into the ledger, and by a rotation: one never runs inside the other."""
    with open(Path(c.file).parent / "reading.lock", "a") as f:
        lock(f, wait)
        yield


def rotate_ledger(c, cancel_pending=False):
    """Starts a new generation for the ledger `c` serves, but never while an approved run still waits to run: that run
    was decided against this generation and would run after it. With cancel_pending, runs still inside their undo
    window are cancelled first, the same way as from the Mac. Anything left waiting refuses the rotation."""
    with ExitStack() as held:
        for _ in range(30):  # Up to three seconds; a drain holds it for a moment.
            try:
                held.enter_context(reading(c, wait=False))
                break
            except BlockingIOError:
                time.sleep(0.1)
        else:
            raise ValueError(
                "the host is reading frames into the ledger; rotate again in a moment"
            )
        return rotate_unread(c, cancel_pending)


def rotate_unread(c, cancel_pending):
    if cancel_pending:
        for r in c.data(
            "SELECT data FROM receipts WHERE json_extract(data,'$.state')='pending_undo'"
        ):
            try:
                c.cancel(r["request_id"])
            except Exception:
                pass  # Too late to cancel: it is counted below and the rotation is refused.
    with c.tx():
        # One write transaction: no decision can be read into a new run between this check and the rotation.
        waiting = c.data(
            "SELECT data FROM receipts WHERE json_extract(data,'$.state') IN (?,?)",
            *WAITING,
        )
        require(
            not waiting,
            f"{len(waiting)} approved run(s) still wait to run; "
            "rotate after they finish, or with --cancel-pending while they can still be undone",
        )
        return rotate(Path(c.file).parent)


def admit(frame, current):
    """(ok, reason) for one frame from the Mac: hello and listed types are taken, except a generation-bound one
    stamped with another generation."""
    kind = frame["type"]
    if kind == "hello":
        return True, None
    if kind not in ACCEPTED:
        return False, "unknown_type"
    stamped = frame["body"].get("generation")
    if kind in BOUND and stamped is not None and stamped != current:
        return False, "old_generation"
    return True, None


def endpoint(home):
    """Where the Mac connects: an owner-only Unix socket in the Lounge home."""
    require(os.name == "posix", "this host has no endpoint for this system yet")
    return Path(home) / "cottaged.sock"


def claim(path):
    """Removes a socket left by a host that is gone, and refuses to start beside one that still answers."""
    if path.exists():
        require(stat.S_ISSOCK(path.lstat().st_mode))
        with socket.socket(socket.AF_UNIX) as sock:
            require(sock.connect_ex(str(path)) != 0, "already running")
        path.unlink()
