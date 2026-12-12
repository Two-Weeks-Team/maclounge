from __future__ import annotations

import argparse
import json
import os
import stat
from datetime import datetime, timezone
from pathlib import Path

from disk_audit import excluded as excluded_name

MAX_DIRECTORIES = 5000
PROTECTED = {".android", "Android", ".ollama", ".lmstudio", ".codex", ".claude",
             ".hermes", ".ssh", ".aws", ".gnupg", "huggingface",
             ".huggingface", "models", "checkpoints", "Library", "CloudStorage",
             "Mobile Documents", "Dropbox", "OneDrive", "Google Drive", "iCloud Drive",
             ".fileprovider", ".Trash", ".docker", ".orca"}
SKIP = {"node_modules", ".venv", "venv", "__pycache__", ".git"}
LOCKFILES = {"package-lock.json", "pnpm-lock.yaml", "bun.lock", "uv.lock",
             "poetry.lock", "Cargo.lock", "gradle.lockfile", "Package.resolved"}
OFFLINE_FLAGS = getattr(stat, "SF_DATALESS", 0x40000000) | getattr(stat, "UF_OFFLINE", 0x40000000)


PROTECTED_FOLDED = {name.casefold() for name in PROTECTED}


def _protected(path: Path) -> bool:
    if path.is_relative_to("/System/Volumes/Data"):
        path = path.relative_to("/System/Volumes/Data")
    return any(excluded_name(part) or part.casefold() in PROTECTED_FOLDED or part.casefold() == "backups"
               or part.casefold().endswith("-backups") or part.casefold().startswith(("onedrive -", "googledrive-"))
               for part in path.parts)


def _local_path(path: Path, root: Path, device: int) -> bool:
    try:
        relative = path.absolute().relative_to(root)
        if ".." in relative.parts or _protected(path):
            return False
        current = root
        for component in (".", *relative.parts):
            current = current / component
            info = current.lstat()
            if (stat.S_ISLNK(info.st_mode) or info.st_dev != device
                    or getattr(info, "st_flags", 0) & OFFLINE_FLAGS):
                return False
        return True
    except (OSError, ValueError):
        return False


def _read_metadata(path: Path, root: Path, device: int) -> str | None:
    descriptors: list[int] = []
    try:
        relative = path.relative_to(root)
        if (not relative.parts or ".." in relative.parts or _protected(path)
                or not _local_path(path, root, device)):
            return None
        flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_NONBLOCK
        descriptors.append(os.open(root, flags))
        for component in relative.parts[:-1]:
            descriptor = os.open(component, flags, dir_fd=descriptors[-1])
            descriptors.append(descriptor)
            info = os.fstat(descriptor)
            if info.st_dev != device or getattr(info, "st_flags", 0) & OFFLINE_FLAGS:
                return None
        descriptor = os.open(relative.parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                             dir_fd=descriptors[-1])
        descriptors.append(descriptor)
        info = os.fstat(descriptor)
        if (not stat.S_ISREG(info.st_mode) or info.st_dev != device or info.st_size > 4096
                or getattr(info, "st_flags", 0) & OFFLINE_FLAGS):
            return None
        content = os.read(descriptor, 4097)
        return content.decode() if len(content) <= 4096 else None
    except (OSError, ValueError, UnicodeError):
        return None
    finally:
        for descriptor in reversed(descriptors):
            os.close(descriptor)


def _present(path: Path) -> bool:
    try:
        path.lstat()
        return True
    except FileNotFoundError:
        return False


def _metadata(directory: Path, root: Path, device: int) -> Path | None:
    marker = directory / ".git"
    try:
        if not _local_path(marker, root, device):
            return None
        if stat.S_ISDIR(marker.lstat().st_mode):
            target = marker
        else:
            text = _read_metadata(marker, root, device)
            if text is None or not text.startswith("gitdir: "):
                return None
            target = Path(os.path.abspath(directory / text[8:].strip()))
            if not _local_path(target, root, device) or not stat.S_ISDIR(target.lstat().st_mode):
                return None
        if _present(target / "commondir"):
            return None
        return target
    except OSError:
        return None


def _repository(directory: Path, root: Path, device: int) -> dict[str, object]:
    result: dict[str, object] = {
        "decision": "hold", "complete": False, "recovery_references": "unknown",
        "other_workers": "unknown", "merged": "unknown", "changed_entries": None,
        "untracked_entries": None, "ignored_entries": None, "unpublished_commits": None,
        "registered_worktrees": None, "missing_registered_worktrees": None,
        "head": "unknown", "reproducibility": "unverified",
        "reason": "metadata_outside_scope_or_indirect_or_unreadable",
    }
    metadata = _metadata(directory, root, device)
    if metadata is None:
        return result
    try:
        result["locked"] = any(_present(metadata / name) for name in
                               ("locked", "index.lock", "HEAD.lock", "config.lock"))
        result["submodules"] = _present(directory / ".gitmodules")
        result["package_lockfiles"] = sum(_present(directory / name) for name in LOCKFILES)
        result["worktree_registry_present"] = _present(metadata / "worktrees")
        head = _read_metadata(metadata / "HEAD", root, device)
        if head is not None:
            stripped = head.strip()
            if stripped.startswith("ref: refs/"):
                result["head"] = "attached"
            elif len(stripped) in (40, 64) and all(char in "0123456789abcdef" for char in stripped):
                result["head"] = "detached"
        result["reason"] = "git_commands_disabled_activity_and_recovery_unverified"
    except OSError:
        result["reason"] = "observation_failed"
    return result


def _entries(directory: Path, root: Path, identity: os.stat_result) -> list[tuple[str, bool, bool]]:
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_NONBLOCK
    fd = os.open(root, flags)
    try:
        if not os.path.samestat(identity, os.fstat(fd)):
            raise OSError("Scan root changed")
        for component in directory.relative_to(root).parts:
            child = os.open(component, flags, dir_fd=fd)
            os.close(fd)
            fd = child
            info = os.fstat(fd)
            if info.st_dev != identity.st_dev or getattr(info, "st_flags", 0) & OFFLINE_FLAGS:
                raise OSError("Directory changed")
        with os.scandir(fd) as listing:
            return [(entry.name, entry.is_symlink(), entry.is_dir(follow_symlinks=False))
                    for entry in listing]
    finally:
        os.close(fd)


def inspect_environment(root: Path) -> dict[str, object]:
    report: dict[str, object] = {
        "schema_version": 1, "observed_at": datetime.now(timezone.utc).isoformat(),
        "read_only": True, "decision": "hold", "reclaimable_bytes": 0,
        "complete": False, "directories_observed": 0, "excluded": 0, "failures": 0,
        "git": [], "orca": {"decision": "protect", "workspaces_observed": 0,
                              "active": None, "scheduled": None, "missing": None,
                              "recovery_references": "unknown", "complete": False},
        "ci": {"decision": "hold", "runner_markers": 0, "active": None,
               "scheduled": None, "updates": None, "shared_tools": "unknown"},
        "docker": {"decision": "protect", "local_markers": 0,
                   "engine": "not_queried", "reason": "local_endpoint_not_verified",
                   "volumes": "protected", "remote_access": False},
        "protected_tool_directories": 0,
        "limitations": ["no_external_commands", "no_process_or_scheduler_query",
                        "no_reproducibility_proof", "no_cleanup_authority", "no_remote_queries"],
    }
    root = Path(os.path.abspath(root))
    if _protected(root):
        report["protected_tool_directories"] = 1
        return report
    try:
        if any(parent.is_symlink() for parent in (root, *root.parents)):
            report["failures"] = 1
            return report
        info = root.lstat()
        if not stat.S_ISDIR(info.st_mode) or getattr(info, "st_flags", 0) & OFFLINE_FLAGS:
            report["failures"] = 1
            return report
    except OSError:
        report["failures"] = 1
        return report
    stack = [root]
    observed = failures = excluded = protected = orca = runners = docker = 0
    repositories: list[dict[str, object]] = []
    while stack and observed < MAX_DIRECTORIES:
        directory = stack.pop()
        try:
            if not _local_path(directory, root, info.st_dev):
                excluded += 1
                continue
            observed += 1
            entries = _entries(directory, root, info)
            names = {name for name, _, _ in entries}
            if ".git" in names:
                repositories.append(_repository(directory, root, info.st_dev))
            orca += int(directory.name == "orca" or "workspace.json" in names or ".orca" in names)
            runners += int(bool(names & {".runner", ".credentials", "Runner.Listener"}))
            docker += int(".docker" in names or "docker.sock" in names)
            for name, symlink, is_directory in entries:
                if _protected(directory / name):
                    protected += 1
                elif name in SKIP or symlink:
                    excluded += 1
                elif is_directory:
                    stack.append(directory / name)
        except OSError:
            failures += 1
    report.update({"directories_observed": observed, "failures": failures,
                   "excluded": excluded, "protected_tool_directories": protected,
                   "git": repositories, "truncated": bool(stack)})
    report["orca"] = {"decision": "protect", "workspaces_observed": orca,
                      "active": None, "scheduled": None, "missing": None,
                      "recovery_references": "unknown", "complete": False}
    report["ci"] = {"decision": "hold", "runner_markers": runners, "active": None,
                    "scheduled": None, "updates": None, "shared_tools": "unknown"}
    report["docker"] = {"decision": "protect", "local_markers": docker,
                        "engine": "not_queried", "reason": "local_endpoint_not_verified",
                        "volumes": "protected", "remote_access": False}
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description="Inspect developer tools without changing files.")
    parser.add_argument("root", type=Path)
    args = parser.parse_args()
    print(json.dumps(inspect_environment(args.root), ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
