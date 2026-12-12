import hashlib
import os
import stat
from collections import Counter, defaultdict
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path
from typing import BinaryIO

from disk_audit import DATALESS, Observations, content_excluded, local_root

BLOCK = 1024 * 1024
MAX_BYTES = 2_000_000_000
IGNORED = (".download", ".crdownload", ".part", ".partial", ".tmp", ".icloud",
           ".dmg", ".iso", ".sparseimage", ".alias", ".app", ".pkg", ".pem",
           ".key", ".p12", ".db", ".sqlite", ".kdbx")
Item = tuple[str, os.stat_result]


def signature(info: os.stat_result) -> tuple[int, ...]:
    return (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns,
            info.st_ctime_ns, info.st_nlink, getattr(info, "st_flags", 0))


@contextmanager
def reading(parent: int, item: Item) -> Iterator[BinaryIO]:
    name, original = item
    fd = os.open(name, os.O_NOFOLLOW | os.O_RDONLY | os.O_NONBLOCK, dir_fd=parent)
    with os.fdopen(fd, "rb") as stream:
        if signature(os.fstat(fd)) != signature(original):
            raise ValueError("File changed before comparison")
        yield stream
        if (signature(os.fstat(fd)) != signature(original)
                or signature(os.stat(name, dir_fd=parent, follow_symlinks=False)) != signature(original)):
            raise ValueError("File changed during comparison")


def digest(parent: int, item: Item) -> bytes:
    value = hashlib.sha256()
    with reading(parent, item) as stream:
        remaining = item[1].st_size
        while remaining:
            data = stream.read(min(remaining, BLOCK))
            if not data:
                raise ValueError("Incomplete read")
            value.update(data)
            remaining -= len(data)
    return value.digest()


def identical(parent: int, a: Item, b: Item) -> bool:
    with reading(parent, a) as first, reading(parent, b) as second:
        for offset in range(0, a[1].st_size, BLOCK):
            n = min(a[1].st_size - offset, BLOCK)
            chunk = first.read(n)
            if len(chunk) != n or chunk != second.read(n):
                return False
        return True


def inspect_files(root: Path, *, local_groups: list[list[str]] | None = None,
                  observations: Observations | None = None) -> dict[str, object]:
    path = local_root(root, contents=True)
    parent = os.open(path, os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW)
    skipped: Counter[str] = Counter()
    sizes: dict[int, list[Item]] = defaultdict(list)
    matches = []
    hashed = extra = logical = 0
    try:
        top = os.fstat(parent)
        if observations is not None:
            observations.directory(parent)
        if top.st_uid != os.getuid() or getattr(top, "st_flags", 0) & DATALESS:
            raise ValueError("Select a local folder you own")
        with os.scandir(parent) as entries:
            for entry in entries:
                name = entry.name
                if name.startswith(".") or content_excluded(name) or name.casefold().endswith(IGNORED):
                    skipped["protectedOrIncomplete"] += 1
                    continue
                info = entry.stat(follow_symlinks=False)
                if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or
                        info.st_uid != top.st_uid or info.st_dev != top.st_dev or
                        getattr(info, "st_flags", 0) & DATALESS or not 0 < info.st_size <= MAX_BYTES):
                    skipped["unsupported"] += 1
                    continue
                if observations is not None:
                    observations.check(info)
                sizes[info.st_size].append((name, info))
        for size, items in sorted(sizes.items()):
            if len(items) < 2:
                continue
            by_hash: dict[bytes, list[Item]] = defaultdict(list)
            for item in items:
                by_hash[digest(parent, item)].append(item)
                hashed += 1
            for candidates in by_hash.values():
                if len(candidates) < 2:
                    continue
                first, *rest = candidates
                if not all(identical(parent, first, other) for other in rest):
                    raise ValueError("File contents differ despite matching hashes")
                for name, original in candidates:
                    if signature(os.stat(name, dir_fd=parent, follow_symlinks=False)) != signature(original):
                        raise ValueError("Folder changed")
                extra += len(rest)
                logical += len(rest) * size
                if local_groups is not None:
                    local_groups.append([name for name, _ in candidates])
                matches.append({"copies": len(candidates), "size": size,
                                "decision": "hold", "reason": "keeper-and-metadata-unverified"})
        if signature(top) != signature(path.lstat()):
            raise ValueError("Folder changed")
    finally:
        os.close(parent)
    return {"matches": matches, "hashed": hashed, "excluded": skipped,
            "extraCopies": extra,
            "extraLogical": logical,
            "reclaimable": 0, "selected": 0}
