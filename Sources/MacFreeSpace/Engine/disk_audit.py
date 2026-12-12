"""Read-only, single-volume metadata inventory. No filenames in the report."""
import argparse
import ctypes
import hashlib
import json
import os
import plistlib
import stat
import struct
import subprocess
import sys
import time
from collections import Counter, defaultdict
from collections.abc import Callable
from datetime import datetime, timezone
from pathlib import Path

# Darwin sys/attr.h: returned attribute set, file ID and private size.
MASK = 0x82000000
PRIVATE = 8
NOFOLLOW_EXTENDED = 0x821
DATALESS = 0x40000000
PROGRESS_INTERVAL = 10_000
MEDIA_CACHES = frozenset(name.casefold() for name in (
    "com.apple.Music", "com.apple.TV", "com.apple.AMPLibraryAgent", "com.apple.AMPDevicesAgent",
    "com.apple.iTunes", "com.apple.iTunesCloud", "com.apple.itunescloudd", "com.apple.itunes.swinfo",
    "com.apple.AppleMediaServices", "com.apple.AppleMediaServicesUI",
))
EXCLUDED = frozenset({
    ".ssh", ".gnupg", ".aws", ".kube", ".orca", "keychains", "secrets",
    "credentials.json", "auth.json", "cloudstorage", "mobile documents",
    "mail", "messages", "accounts", "volumes", "net", "network",
})
KNOWN = {
    ".android": "android", ".npm": "npm", ".cache": "other-cache",
    ".codex": "ai-tools", ".hermes": "ai-tools", ".local": "local-tools",
    "downloads": "downloads", "applications": "apps", "documents": "documents",
    "pictures": "media", "movies": "media", "music": "media", "desktop": "desktop",
    "library": "library", "orca": "orca", ".trash": "trash",
    ".docker": "docker", "actions-runner": "ci", "library/android": "android",
    "library/containers/com.docker.docker": "docker",
    "library/application support": "app-support",
    "library/application support/orca": "orca-app",
    "library/caches": "app-cache", "library/developer": "apple-dev",
    ".cache/huggingface": "models", "documents/github": "git-projects",
    "documents/workspacearchive": "workspace-history", ".hermes/backups": "backups",
    ".hermes/profiles": "ai-profiles", ".local/share/opencode": "ai-history",
    ".codex/sessions": "ai-history", "orca/workspaces": "workspaces",
    "orca/projects": "git-projects", "orca/recovery": "recovery",
}


def excluded(name: str) -> bool:
    name = name.casefold()
    return name in EXCLUDED or name.startswith((".env", "id_rsa", "id_ed25519"))


def content_excluded(name: str) -> bool:
    folded = name.casefold()
    return (excluded(name) or folded in {
        ".git", ".hg", ".svn", ".codex", ".hermes", ".docker", ".android", ".trash",
        "backups", "recovery", "dropbox", "onedrive", "google drive", "icloud drive",
        "sessions", "profiles", "keychains", "library", "workspaces", "orca",
    } or folded.endswith(("-backups", ".photoslibrary", ".bundle", ".app"))
        or folded.startswith(("onedrive -", "googledrive-")))


def local_root(root: Path, *, contents: bool = False) -> Path:
    if ".." in root.parts:
        raise ValueError("Unsupported scan scope")
    path = Path(os.path.abspath(root))
    local = path.relative_to("/System/Volumes/Data") if path.is_relative_to("/System/Volumes/Data") else path
    reject = content_excluded if contents else excluded
    if any(reject(p) for p in local.parts) or (contents and path in (Path("/"), Path.home(),
            Path("/Users"), Path("/System/Volumes/Data"), Path("/System/Volumes/Data/Users"))):
        raise ValueError("Unsupported scan scope")
    if contents:
        identity = path.lstat()
        for protected in (Path.home(), Path("/Users"), Path("/System/Volumes/Data")):
            if protected.exists() and os.path.samestat(identity, protected.stat()):
                raise ValueError("Unsupported scan scope")
    if path.resolve(strict=True) != path:
        raise ValueError("Scan path crosses a symbolic link")
    info = path.lstat()
    if (not stat.S_ISDIR(info.st_mode) or getattr(info, "st_flags", 0) & DATALESS
            or (sys.platform == "darwin" and info.st_dev != os.stat("/System/Volumes/Data").st_dev)):
        raise ValueError("Choose a folder on the local Data volume")
    return path


def category(path: str, home: str) -> str:
    if path == home or path.startswith(home + "/"):
        rel = path[len(home) + 1:].casefold()
        if rel.startswith("actions-runner-"):
            return "ci"
        top = rel.partition("/")[0]
        if top.endswith("-backups"):
            return "backups"
        if rel.startswith(".codex/thread_history"):
            return "ai-history"
        if rel.startswith(".local/share/"):
            project = rel.split("/", 3)[2]
            if "recovery" in project or "migration" in project:
                return "recovery"
            if "/evidence/" in rel:
                return "evidence"
        parts = rel.split("/", 3)
        for n in range(min(len(parts), 3), 0, -1):
            label = KNOWN.get("/".join(parts[:n]))
            if label:
                return label
        return "other-home"
    if path.startswith("/private/tmp/"):
        return "temporary"
    return {"/Applications": "apps", "/System": "system-data", "/Library": "shared-library",
            "/private": "system-variable", "/Users": "other-users"}.get(
                "/" + path.lstrip("/").partition("/")[0], "other-volume")


def decode(raw: bytes, inode: int) -> int | None:
    if len(raw) < 40:
        return None
    length, common, _, _, _, fork, file_id, private = struct.unpack_from("=6IQQ", raw)
    if length != 40 or common & MASK != MASK or not fork & PRIVATE or file_id != inode:
        return None
    return private


def private_reader() -> Callable[[bytes, int], int | None]:
    if sys.platform != "darwin":
        return lambda path, inode: None
    call = ctypes.CDLL(None).getattrlist
    call.argtypes = [ctypes.c_char_p, ctypes.c_void_p, ctypes.c_void_p,
                     ctypes.c_size_t, ctypes.c_ulong]
    call.restype = ctypes.c_int
    req = ctypes.create_string_buffer(struct.pack("=HH5I", 5, 0, MASK, 0, 0, 0, PRIVATE))
    buf = ctypes.create_string_buffer(64)

    def read(path: bytes, inode: int) -> int | None:
        if call(path, req, buf, len(buf), NOFOLLOW_EXTENDED):
            return None
        return decode(buf.raw, inode)
    return read


def available(path: str) -> int:
    info = os.statvfs(path)
    return info.f_bavail * info.f_frsize


def volume_info(path: str) -> dict[str, int]:
    info = os.statvfs(path)
    result = {"capacity": info.f_blocks * info.f_frsize}
    if sys.platform != "darwin" or path != "/System/Volumes/Data":
        return result
    try:
        data = subprocess.run(
            ["/usr/sbin/diskutil", "info", "-plist", path],
            check=True, capture_output=True, timeout=10,
        )
        fields = plistlib.loads(data.stdout)
        used = fields.get("CapacityInUse")
        if type(used) is int and 0 <= used <= result["capacity"]:
            result["volumeUsed"] = used
    except (OSError, subprocess.SubprocessError, plistlib.InvalidFileException):
        pass
    return result


class Observations:
    """Bind optional content reads to the preceding metadata inventory."""
    def __init__(self, root: Path, recursive: bool):
        self.root = str(root)
        self.recursive = recursive
        self.files: dict[tuple[int, int], tuple[int, int, int]] = {}
        self.directories: dict[tuple[int, int], tuple[int, int]] = {}

    def directory(self, fd: int, *, inventory: bool = False) -> None:
        info = os.fstat(fd)
        key = info.st_dev, info.st_ino
        stamp = info.st_mtime_ns, info.st_ctime_ns
        if inventory:
            if len(self.directories) >= 250_000:
                raise ValueError("Content inventory limit exceeded")
            self.directories[key] = stamp
        elif self.directories.get(key) != stamp:
            raise ValueError("Folder changed")

    def record(self, base: str, info: os.stat_result) -> None:
        if info.st_nlink != 1 or (not self.recursive and base != self.root):
            return
        if len(self.files) >= 250_000:
            raise ValueError("Content inventory limit exceeded")
        self.files[info.st_dev, info.st_ino] = (info.st_size, info.st_mtime_ns, info.st_ctime_ns)

    def check(self, info: os.stat_result) -> None:
        if self.files.get((info.st_dev, info.st_ino)) != (info.st_size, info.st_mtime_ns, info.st_ctime_ns):
            raise ValueError("Folder changed")


def is_media_cache(parent: str, name: str) -> bool:
    # Even opening a media cache for metadata can request Apple Music access.
    if name.casefold() not in MEDIA_CACHES:
        return False
    path = parent.removeprefix("/System/Volumes/Data")
    return (path.casefold() == str(Path.home() / "Library/Caches").casefold()
            or (path.startswith("/private/var/folders/") and path.endswith("/C") and path.count("/") == 6))


def scan(root: Path, *, skip_private: bool = False, observations: Observations | None = None,
         progress: Callable[[int], None] | None = None) -> dict[str, object]:
    started = datetime.now(timezone.utc)
    clock = time.monotonic()
    path = str(local_root(root))
    before = available(path)
    flags = os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW
    fd = os.open(path, flags)
    identity = os.fstat(fd)
    device = identity.st_dev
    mode = "v3-private-excluded" if skip_private else "v1"
    scope = hashlib.sha256(os.fsencode(f"{mode}:{device}:{identity.st_ino}:{path}")).hexdigest()
    home = str(Path.home())
    private_folders = {os.path.join(home, suffix).casefold() for suffix in (
        "Music", "Pictures", "Movies", "Documents", "Desktop", "Downloads", ".Trash",
        "Library/Containers", "Library/Group Containers", "Library/Safari",
        "Library/Calendars", "Library/Application Support/AddressBook",
        "Library/Application Support/MobileSync", "Library/Application Support/CloudDocs",
        "Library/PersonalizationPortrait", "Library/HomeKit", "Library/Photos",
        "Library/MediaAnalysis", "Library/AppleMediaServices", "Library/com.apple.AppleMediaServices",
        "Library/UnifiedAssetFramework", "Library/Reminders", "Library/Sharing",
        "Library/Assistant", "Library/Metadata", "Library/Biome", "Library/Suggestions",
    )}
    reader = private_reader()
    groups: dict[str, Counter[str]] = defaultdict(Counter)
    skipped: Counter[str] = Counter()
    hardlinks: set[int] = set()
    files = 0

    def walk(parent: int, base: str) -> None:
        nonlocal files, progress
        if observations is not None and (observations.recursive or base == path):
            observations.directory(parent, inventory=True)
        with os.scandir(parent) as entries:
            for entry in entries:
                try:
                    if excluded(entry.name):
                        skipped["excluded"] += 1
                        continue
                    if skip_private:
                        candidate = os.path.join(base, entry.name).removeprefix("/System/Volumes/Data")
                        if ((os.path.dirname(candidate) == "/Users" and candidate != home)
                                or candidate.casefold() in private_folders
                                or is_media_cache(base, entry.name)
                                or entry.name.casefold().endswith((".photoslibrary", ".musiclibrary"))):
                            skipped["privateFolder"] += 1
                            continue
                    info = entry.stat(follow_symlinks=False)
                    if info.st_dev != device or getattr(info, "st_flags", 0) & DATALESS:
                        skipped["mountOrCloud"] += 1
                        continue
                    full = os.path.join(base, entry.name)
                    if stat.S_ISDIR(info.st_mode):
                        child = os.open(entry.name, flags, dir_fd=parent)
                        try:
                            if os.path.samestat(info, os.fstat(child)):
                                walk(child, full)
                            else:
                                skipped["changed"] += 1
                        finally:
                            os.close(child)
                        continue
                    if not stat.S_ISREG(info.st_mode):
                        skipped["linkOrSpecial"] += 1
                        continue
                    if info.st_nlink > 1:
                        if info.st_ino in hardlinks:
                            skipped["duplicateLink"] += 1
                            continue
                        hardlinks.add(info.st_ino)
                    if observations is not None:
                        observations.record(base, info)
                    group = groups[category(full.removeprefix("/System/Volumes/Data"), home)]
                    group["files"] += 1
                    group["logical"] += info.st_size
                    group["allocated"] += info.st_blocks * 512
                    size = reader(os.fsencode(full), info.st_ino) if info.st_blocks else 0
                    if size is None:
                        group["unknownFiles"] += 1
                        group["unknownAllocated"] += info.st_blocks * 512
                    else:
                        group["private"] += size
                        if info.st_nlink > 1:
                            group["multiLinkPrivate"] += size
                    if progress is not None:
                        files += 1
                        if files % PROGRESS_INTERVAL == 0:
                            try:
                                progress(files)
                            except OSError:
                                # Losing the optional counter is not a file access failure.
                                progress = None
                except OSError as exc:
                    skipped[f"errno{exc.errno}"] += 1

    try:
        walk(fd, path)
    finally:
        os.close(fd)
    totals: Counter[str] = Counter()
    for group in groups.values():
        totals.update(group)
    volume = volume_info(path)
    if not os.path.samestat(identity, os.lstat(path)):
        raise ValueError("Scan root changed")
    return {"startUTC": started.isoformat(), "durationSeconds": round(time.monotonic()-clock, 3),
            "endUTC": datetime.now(timezone.utc).isoformat(), "scope": scope,
            "volume": volume, "rules": 1,
            "freeBefore": before, "freeAfter": available(path), "groups": groups,
            "totals": totals, "skipped": skipped, "mode": "metadata-only"}


def main() -> None:
    parser = argparse.ArgumentParser(description="Measure storage on one volume without reading file contents.")
    parser.add_argument("root", type=Path, help="path to the directory to inspect")
    args = parser.parse_args()
    try:
        result = scan(args.root)
    except (OSError, ValueError) as error:
        parser.error(f"Check the scan path ({type(error).__name__})")
    print(json.dumps(result, sort_keys=True))


if __name__ == "__main__":
    main()
