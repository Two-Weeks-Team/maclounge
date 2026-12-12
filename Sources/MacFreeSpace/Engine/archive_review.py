import argparse
import hashlib
import json
import os
import stat
import time
from collections import Counter
from pathlib import Path

from compression import zstd

from disk_audit import DATALESS, Observations, content_excluded, local_root, private_reader
from policy import evaluate

SUFFIXES = frozenset({".py", ".ts", ".md", ".js", ".tsx", ".jsx", ".rst", ".css"})
MAX_BYTES = 16 * 1024 * 1024


def eligible(name: str) -> bool:
    lower = name.casefold()
    return (not content_excluded(name)
            and not any(tag in lower for tag in ("secret", "token", "credential", "password")))


def signature(s: os.stat_result) -> tuple[int, ...]:
    return (s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns, s.st_nlink)


def review(root: Path, *, logs: bool = False, days: int = 30,
           verify_paths: bool = False, observations: Observations | None = None) -> dict[str, object]:
    path = str(local_root(root, contents=True))
    local = Path(path)
    if local.is_relative_to("/System/Volumes/Data"):
        local = local.relative_to("/System/Volumes/Data")
    if (days < 1 or os.path.realpath(path) != path or not os.path.isdir(path)
            or not all(eligible(part) for part in local.parts)):
        raise ValueError("Unsupported scan scope")
    top = os.stat(path)
    if top.st_uid != os.getuid():
        raise ValueError("Select a folder you own")
    limit = time.time() - days * 86400
    get_private = private_reader()
    totals: Counter[str] = Counter()
    skipped: Counter[str] = Counter()
    seen: set[bytes] = set()
    frames: dict[bytes, bytes] = {}
    fingerprint = hashlib.sha256()

    def error(exc: OSError) -> None:
        skipped[f"errno{exc.errno}"] += 1

    def walk(base: str, parent: int):
        dirs, files = [], []
        if observations is not None:
            observations.directory(parent)
        with os.scandir(parent) as entries:
            for entry in entries:
                if entry.name == ".git":
                    skipped["gitTree"] += 1
                    return
                if entry.is_symlink():
                    skipped["link"] += 1
                elif entry.is_dir(follow_symlinks=False):
                    dirs.append(entry.name)
                else:
                    files.append(entry.name)
        yield base, files, parent
        for name in sorted(dirs):
            if logs or not eligible(name):
                skipped["directory"] += 1
                continue
            try:
                prior = os.stat(name, dir_fd=parent, follow_symlinks=False)
                if (prior.st_dev != top.st_dev or prior.st_uid != top.st_uid
                        or not stat.S_ISDIR(prior.st_mode) or getattr(prior, "st_flags", 0) & DATALESS):
                    skipped["directory"] += 1
                    continue
                child = os.open(name, os.O_DIRECTORY | os.O_NOFOLLOW | os.O_RDONLY, dir_fd=parent)
                try:
                    info = os.fstat(child)
                    if (os.path.samestat(prior, info) and info.st_uid == top.st_uid
                            and not getattr(info, "st_flags", 0) & DATALESS):
                        yield from walk(os.path.join(base, name), child)
                    else:
                        skipped["directory"] += 1
                finally:
                    os.close(child)
            except OSError as exc:
                error(exc)
        if observations is not None:
            observations.directory(parent)

    def directories():
        parent = os.open(path, os.O_DIRECTORY | os.O_NOFOLLOW | os.O_RDONLY)
        try:
            if not os.path.samestat(top, os.fstat(parent)):
                raise ValueError("Folder changed")
            yield from walk(path, parent)
        finally:
            os.close(parent)

    for base, files, parent in directories():
        for name in sorted(files):
            suffix = os.path.splitext(name)[1].lower()
            if not eligible(name) or (suffix != ".log" if logs else suffix not in SUFFIXES):
                skipped["outOfScope"] += 1
                continue
            try:
                s = os.stat(name, dir_fd=parent, follow_symlinks=False)
                if (s.st_dev != top.st_dev or s.st_uid != top.st_uid or s.st_nlink != 1
                        or not stat.S_ISREG(s.st_mode) or not 0 < s.st_size <= MAX_BYTES
                        or s.st_mtime > limit or getattr(s, "st_flags", 0) & DATALESS):
                    skipped["ineligible"] += 1
                    continue
                if observations is not None:
                    observations.check(s)
                full = os.path.join(base, name)
                private = get_private(os.fsencode(full), s.st_ino)
                if private is None:
                    skipped["unknownPrivate"] += 1
                    continue
                fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
                with os.fdopen(fd, "rb") as stream:
                    if signature(s) != signature(os.fstat(fd)):
                        raise ValueError("File changed before opening")
                    payload = stream.read(s.st_size + 1)
                    if len(payload) != s.st_size or signature(os.fstat(fd)) != signature(s):
                        raise ValueError("File changed while reading")
                if signature(os.stat(name, dir_fd=parent, follow_symlinks=False)) != signature(s):
                    raise ValueError("Path was replaced")
                digest = hashlib.sha256(payload).digest()
                if digest not in seen:
                    frame = zstd.compress(payload, level=3)
                    if zstd.decompress(frame) != payload:
                        raise ValueError("Restored content differs from the original")
                    totals["uniqueFrames"] += 1
                    totals["frameBytes"] += len(frame)
                    seen.add(digest)
                    if verify_paths:
                        if totals["frameBytes"] > 128 * 1024**2:
                            raise ValueError("In-memory verification limit exceeded")
                        frames[digest] = frame
                else:
                    totals["repeatedContent"] += 1
                record = json.dumps([os.path.relpath(full, path), digest.hex(), s.st_mode,
                                     s.st_mtime_ns, s.st_size, s.st_uid, s.st_gid],
                                    ensure_ascii=True, separators=(",", ":")).encode()
                fingerprint.update(record + b"\n")
                if verify_paths:
                    relative, key, mode, modified, length, uid, gid = json.loads(record)
                    if ((relative, mode, modified, length, uid, gid)
                            != (os.path.relpath(full, path), s.st_mode, s.st_mtime_ns,
                                s.st_size, s.st_uid, s.st_gid)
                            or zstd.decompress(frames[bytes.fromhex(key)]) != payload):
                        raise ValueError("Data mismatch for individual path")
                    totals["verifiedPaths"] += 1
                totals["indexBytes"] += len(record) + 1
                totals["files"] += 1
                totals["logical"] += s.st_size
                totals["private"] += private
            except OSError as exc:
                error(exc)
    block = os.statvfs(path).f_frsize
    size = totals["frameBytes"] + totals["indexBytes"]
    allocation = ((size + block - 1) // block) * block
    reserve = 1024 * 1024 if totals["files"] else 0
    outcome = evaluate("archive", {"privateBytes": totals["private"],
                                  "archiveAllocated": allocation, "overhead": reserve,
                                  "restorable": False, "cold": True})
    return {"measurements": totals, "estimatedAllocation": allocation,
            "reserve": reserve, "review": outcome, "excluded": skipped,
            "manifestSHA256": fingerprint.hexdigest(), "eligibleToReplace": False}


def main() -> None:
    parser = argparse.ArgumentParser(description="Estimate compression savings for older source files and documents in a folder you own. All checks run in memory.")
    parser.add_argument("root", type=Path)
    parser.add_argument("--logs", action="store_true", help="inspect only top-level .log files")
    parser.add_argument("--days", type=int, default=30)
    parser.add_argument("--verify-paths", action="store_true",
                        help="restore and compare each path in memory, including duplicates (128 MiB frame limit)")
    args = parser.parse_args()
    try:
        report = review(args.root, logs=args.logs, days=args.days, verify_paths=args.verify_paths)
    except (OSError, ValueError, zstd.ZstdError) as exc:
        parser.error(f"Inspection stopped ({type(exc).__name__})")
    print(json.dumps(report, sort_keys=True))


if __name__ == "__main__":
    main()
