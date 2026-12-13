import argparse
import json
import os
import stat
import sys
from collections import Counter
from datetime import datetime, timezone
from time import monotonic
from pathlib import Path
from typing import TypedDict, cast

from disk_audit import DATALESS, Observations, scan
from preview import project

PROTECTED = frozenset({
    "backups", "system-data", "recovery", "ai-history", "ai-profiles", "orca-app",
    "workspace-history", "workspaces", "docker", "system-variable", "other-users",
})
REVIEW = frozenset({"downloads", "ci", "npm", "app-cache", "other-cache", "evidence", "models"})


class Group(TypedDict):
    id: str
    files: int
    private: int
    allocated: int
    logical: int
    unknown: int
    decision: str
    reason: str


def classify(name: str, info: Counter[str]) -> Group:
    if name in PROTECTED:
        decision, reason = "protect", "protected"
    elif info["unknownFiles"]:
        decision, reason = "hold", "partial"
    elif name in REVIEW:
        decision, reason = "review", "needs-check"
    elif name in {"apps", "apple-dev", "git-projects", "android", "ai-tools"}:
        decision, reason = "keep", "reuse"
    else:
        decision, reason = "hold", "unknown"
    return {"id": name, "files": info["files"], "private": info["private"],
            "allocated": info["allocated"], "logical": info["logical"],
            "unknown": info["unknownFiles"], "decision": decision, "reason": reason}


def summarize(raw: dict[str, object]) -> dict[str, object]:
    stats = Counter(cast(dict[str, int], raw["totals"]))
    groups = [classify(k, Counter(v)) for k, v in
              cast(dict[str, dict[str, int]], raw["groups"]).items()]
    for key in ("files", "private", "allocated", "logical"):
        if sum(cast(int, group.get(key)) for group in groups) != stats[key]:
            raise ValueError("Category totals do not match")
    volume = cast(dict[str, int], raw["volume"])
    skipped = cast(dict[str, int], raw["skipped"])
    incomplete = any(v and k not in ("duplicateLink", "linkOrSpecial")
                     for k, v in skipped.items()) or stats["unknownFiles"] > 0
    free = cast(int, raw["freeAfter"])
    decisions: Counter[str] = Counter()
    for row in groups:
        decisions[row["decision"]] += row["private"]
    projection = project(free, [])

    result: dict[str, object] = {
        "schema": 1, "scope": raw["scope"], "rules": raw["rules"],
        "startUTC": raw["startUTC"], "endUTC": raw["endUTC"], "durationSeconds": raw["durationSeconds"],
        "free": free, "freeBefore": raw["freeBefore"], "capacity": volume["capacity"],
        **projection,
        "conditionalBytes": 0, "files": stats["files"], "private": stats["private"],
        "allocated": stats["allocated"], "logical": stats["logical"],
        "multiLinkPrivate": stats["multiLinkPrivate"], "unknownAllocated": stats["unknownAllocated"],
        "unknownFiles": stats["unknownFiles"], "partial": incomplete, "skipped": sum(skipped.values()),
        "exclusions": skipped, "decisionBytes": dict(decisions),
        "groups": sorted(groups, key=lambda r: (-r["private"], r["id"])),
    }
    if "volumeUsed" in volume:
        result["volumeUsed"] = volume["volumeUsed"]
        result["unattributed"] = volume["volumeUsed"] - stats["private"]
        result["outsideVolume"] = volume["capacity"] - free - volume["volumeUsed"]
    return result


def compare(current: dict[str, object], earlier: dict[str, object]) -> dict[str, object]:
    for key in ("schema", "rules", "scope"):
        if (not current.get(key) or type(current[key]) is not type(earlier.get(key))
                or current[key] != earlier.get(key)):
            raise ValueError("Scan scope or rules differ")
    if (any(type(earlier[k]) is not int or cast(int, earlier[k]) < 0
            for k in ("free", "unknownFiles", "private")) or type(earlier["partial"]) is not bool):
        raise ValueError("Invalid previous measurement")
    start = datetime.fromisoformat(str(earlier["endUTC"]))
    end = datetime.fromisoformat(str(current["endUTC"]))
    if start.tzinfo is None or end.tzinfo is None or end <= start:
        raise ValueError("Invalid observation time")

    def sizes(snapshot: dict[str, object]) -> dict[str, int]:
        rows = cast(list[Group], snapshot["groups"])
        if (not isinstance(rows, list) or any(not isinstance(r, dict)
                or type(r["private"]) is not int or r["private"] < 0
                or not isinstance(r["id"], str) for r in rows)):
            raise ValueError("Invalid aggregate format")
        result = {r["id"]: r["private"] for r in rows}
        if len(result) != len(rows) or sum(result.values()) != snapshot["private"]:
            raise ValueError("Previous observation totals do not match")
        return result

    old, new = sizes(earlier), sizes(current)
    return {"elapsedSeconds": int((end - start).total_seconds()),
            "partial": bool(current["partial"] or earlier["partial"]),
            "coverageChanged": (current["exclusions"] != earlier["exclusions"]
                                or current["unknownFiles"] != earlier["unknownFiles"]),
            "freeChange": cast(int, current["free"]) - cast(int, earlier["free"]),
            "privateChanges": {k: new.get(k, 0) - old.get(k, 0) for k in sorted(new.keys() | old.keys())}}


def previous(path: Path) -> dict[str, object]:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_size > 2_000_000
                or getattr(info, "st_flags", 0) & DATALESS):
            raise ValueError("Check the comparison file")
        result = json.loads(stream.read(2_000_001))
    if not isinstance(result, dict):
        raise TypeError("Invalid aggregate format")
    return result


def main(*, live_window: bool = False) -> None:
    parser = argparse.ArgumentParser(description="Inspect storage without changing files and track changes within the same scope.")
    parser.add_argument("root", type=Path)
    parser.add_argument("--selected-identity", help=argparse.SUPPRESS)
    parser.add_argument("--compare", type=Path, help="previous JSON report from report.py")
    parser.add_argument("--developer", action="store_true", help="inspect developer tools")
    parser.add_argument("--skip-private", action="store_true", help="exclude personal folders and app libraries on the Data volume")
    parser.add_argument("--duplicates", action="store_true", help="compare local regular files directly inside the selected folder")
    parser.add_argument("--archive", choices=["logs", "documents"], help="test compression on older files in memory")
    args = parser.parse_args()
    started = monotonic()
    try:
        if args.archive and args.duplicates:
            parser.error("Run duplicate comparison and archive analysis separately.")
        if args.archive or args.duplicates:
            from disk_audit import local_root
            args.root = local_root(args.root, contents=True)
        if args.skip_private and (args.root != Path("/System/Volumes/Data")
                                  or args.duplicates or args.archive or args.developer):
            parser.error("Excluding personal folders requires a metadata scan of the Data volume.")
        identity = args.root.lstat()
        if args.selected_identity is not None and args.selected_identity != f"{identity.st_dev}:{identity.st_ino}":
            raise ValueError("Scan root changed")

        def check_scope() -> None:
            if not os.path.samestat(identity, args.root.lstat()):
                raise ValueError("Scan root changed")

        observations = (Observations(args.root, recursive=args.archive == "documents")
                        if args.duplicates or args.archive else None)
        def progress(count: int) -> None:
            os.write(2, f"files:{count}\n".encode("ascii"))

        report = summarize(scan(args.root, skip_private=args.skip_private, observations=observations,
                                progress=progress if live_window and args.skip_private else None))
        check_scope()
        if args.developer:
            from developer_audit import inspect_environment
            report["developer"] = inspect_environment(args.root)
            check_scope()
        local_groups = [] if live_window and args.duplicates else None
        if args.duplicates:
            from duplicates import inspect_files
            report["duplicates"] = inspect_files(args.root, local_groups=local_groups, observations=observations)
            check_scope()
        if args.archive:
            try:
                from compression import zstd
            except ImportError:
                if live_window:
                    sys.exit(22)
                raise
            from archive_review import review
            logs = args.archive == "logs"
            try:
                archive = review(args.root, logs=logs, days=90 if logs else 30, verify_paths=True,
                                 observations=observations)
            except zstd.ZstdError as exc:
                raise ValueError("Compression failed") from exc
            report["archive"] = archive
            check_scope()
            net = cast(dict[str, int], archive["review"]).get("archiveNet", 0)
            report["conditionalBytes"] = max(0, net)
        report["endUTC"] = datetime.now(timezone.utc).isoformat()
        report["durationSeconds"] = round(monotonic() - started, 3)
        if args.compare:
            report["change"] = compare(report, previous(args.compare))
        print(json.dumps(report, sort_keys=True))
        if local_groups is not None:
            # Second record on the live window's private pipe. Never part of a report.
            print(json.dumps(local_groups))
    except (OSError, ValueError, TypeError, KeyError, OverflowError, ImportError) as error:
        if live_window:
            if isinstance(error, ImportError):
                sys.exit(25)
            if isinstance(error, PermissionError):
                sys.exit(23)
            if str(error) == "Content inventory limit exceeded":
                sys.exit(24)
            if str(error) == "In-memory verification limit exceeded":
                sys.exit(20)
            if isinstance(error, FileNotFoundError) or str(error).startswith(
                    ("Scan root changed", "Folder changed", "File changed", "Path was replaced")):
                sys.exit(21)
        parser.error(f"Report generation stopped ({type(error).__name__})")
    except KeyboardInterrupt:
        sys.exit(130)


if __name__ == "__main__":
    main()
