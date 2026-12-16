"""What a Lounge host needs from the operating system, kept in one place: an exclusive lock, the generation of the
ledger it serves, and the endpoint the Mac connects to. Only the POSIX endpoint exists so far; on another system the
host stops at start with a message instead of listening somewhere unprotected."""

import json
import os
import socket
import stat
from pathlib import Path

from cottage.core import require, uid
from cottage.oslock import lock  # noqa: F401  (the host's lock, re-exported)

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
