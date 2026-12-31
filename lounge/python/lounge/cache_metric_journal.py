"""Read a single authorized model_journal generation, never the default path.

The host must prove the entire original byte range belongs to this device,
registration and grant. The ordinary shared journal does not prove this.
A source position is (generation, byte offset). Equal lines at different offsets
are different admitted requests. Neither offsets nor model names are sent.
"""

from dataclasses import dataclass
from datetime import datetime
import fcntl
from hashlib import sha256
import json
import os
import stat

from .cache_trial import require
from .model_journal import KST


@dataclass(frozen=True)
class Journal:
    device: str
    registration: str
    grant: str
    generation: str
    dedicated: bool
    complete: bool
    stamp: tuple[int, int, int, int, int]


def journal_stamp(fd):
    """Identity and range only. A stamp is not a permission."""
    require(type(fd) is int and fd >= 0)
    s = os.fstat(fd)
    require(stat.S_ISREG(s.st_mode))
    return s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns


def _unique(pairs):
    result = dict(pairs)
    require(len(result) == len(pairs))
    return result


def _line(value):
    row = json.loads(value.decode("utf-8"), object_pairs_hook=_unique)
    require(isinstance(row, dict) and set(row) <= {"day", "at", "model", "input_bytes"})
    at = datetime.fromisoformat(row["at"])
    require(
        at.tzinfo == KST
        and at.isoformat(timespec="seconds") == row["at"]
        and row["day"] == at.date().isoformat()
        and isinstance(row["model"], str)
        and row["model"].strip()
    )
    size = row.get("input_bytes")
    checked = size if type(size) is int and 0 <= size < 2**63 else None
    return int(at.timestamp()), checked


def requests(source, fd, start, end):
    if source is None:
        require(fd is None)
        return None, None
    require(journal_stamp(fd) == source.stamp)
    require(fcntl.fcntl(fd, fcntl.F_GETFL) & os.O_ACCMODE == os.O_RDONLY)
    # Read without seeking the writer's cursor or retaining a second raw log.
    position = 0
    total = 0
    calls = 0
    size = source.stamp[2]
    pending = b""
    digest = sha256()
    valid = True
    while position < size:
        chunk = os.pread(fd, min(65536, size - position), position)
        require(chunk)
        position += len(chunk)
        digest.update(chunk)
        if not valid:
            continue
        lines = (pending + chunk).split(b"\n")
        pending = lines.pop()
        if len(pending) > 65536:
            valid = False
            continue
        for raw in lines:
            try:
                require(len(raw) <= 65536)
                instant, n = _line(raw)
            except (KeyError, ValueError, TypeError, OverflowError, RecursionError):
                valid = False
                break
            if start <= instant < end:
                calls += 1
                if n is None or total is None or total + n >= 2**63:
                    total = None
                else:
                    total += n
    require(journal_stamp(fd) == source.stamp)
    return (
        (calls, total) if valid and not pending and calls else None
    ), digest.hexdigest()
