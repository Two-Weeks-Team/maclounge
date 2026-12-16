"""Agent Skills the lounge may use: the packaged ones only, each checked against the hashes recorded when it was
packaged.

The packaged copy is installed once into the lounge home, and runs read the installed copy. A folder there that
the package never shipped, a changed file, a second folder claiming the same name or a skill the user removed is
not offered to the model; `lounge skills restore` puts the packaged copy back. Files a user sends never become
skills: only folders under the installed root are looked at, and only ones the manifest names.

The model first sees each verified skill's name and description. It reads a body, and a reference, only when it
chooses to; trajectory records which skill file it read and that file's packaged hash.
"""

import json
import re
import shutil
import tempfile
from dataclasses import dataclass, field
from pathlib import Path

import yaml
from cottage.core import canonical, sha, uid

from .paths import DATA

PACKAGED = DATA / "skills"
MANIFEST = "manifest.json"
FRONT = re.compile(r"^---\s*\n(.*?)\n---\s*\n", re.S)
# The paths a run may read a skill file through, as the agent's filesystem names them.
READ_PATH = re.compile(
    r"/skills/([a-z0-9][a-z0-9-]{0,63})/(SKILL\.md|references/[a-z0-9][a-z0-9_-]{0,63}\.md)"
)


@dataclass(frozen=True)
class Skill:
    name: str
    description: str
    version: str
    files: dict = field(default_factory=dict)  # relative path -> sha of its text

    @property
    def digest(self):
        return self.files["SKILL.md"]


def manifest(root=PACKAGED):
    """{name: {version, files: {relative path: sha}}} as packaged."""
    return json.loads((Path(root) / MANIFEST).read_text())["skills"]


def text(path):
    """A skill file as text, or None when it cannot be read as UTF-8."""
    try:
        return Path(path).read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        return None


def file_hashes(folder):
    """Each file's hash. A file that cannot be read hashes as unreadable, which no manifest entry matches."""
    folder = Path(folder)
    out = {}
    for p in sorted(folder.rglob("*")):
        if p.is_file() and not p.name.startswith("."):
            body = text(p)
            out[p.relative_to(folder).as_posix()] = (
                "unreadable" if body is None else sha(body)
            )
    return out


def version_of(meta):
    extra = meta.get("metadata")
    return str(extra.get("version", "")) if isinstance(extra, dict) else ""


def front(text):
    m = FRONT.match(text)
    if not m:
        return {}
    try:
        data = yaml.safe_load(m.group(1))
    except yaml.YAMLError:
        return {}
    return data if isinstance(data, dict) else {}


def scan(root, approved=None):
    """The verified skills under root, and why each other folder, or each packaged skill that is missing, is not."""
    approved = manifest() if approved is None else approved
    root = Path(root)
    found, problems = {}, []
    folders = (
        sorted(p for p in root.iterdir() if p.is_dir() and not p.name.startswith("."))
        if root.is_dir()
        else []
    )
    claims = {}
    for folder in folders:
        skill_md = folder / "SKILL.md"
        if not skill_md.is_file():
            problems.append(dict(folder=folder.name, reason="no SKILL.md"))
            continue
        body = text(skill_md)
        if body is None:
            problems.append(dict(folder=folder.name, reason="unreadable"))
            continue
        meta = front(body)
        name = str(meta.get("name", "")).strip()
        description = str(meta.get("description", "")).strip()
        if not name or not description:
            problems.append(dict(folder=folder.name, reason="no name or description"))
            continue
        claims.setdefault(name, []).append((folder, meta, description))
    for name, entries in claims.items():
        if len(entries) > 1:
            problems += [
                dict(folder=f.name, reason="duplicate name", name=name)
                for f, _, _ in entries
            ]
            continue
        folder, meta, description = entries[0]
        want = approved.get(name)
        version = version_of(meta)
        files = file_hashes(folder)
        if folder.name != name:
            reason = "name differs from folder"
        elif want is None:
            reason = "not packaged"
        elif version != want["version"]:
            reason = "version differs"
        elif files != want["files"]:
            reason = "changed"
        else:
            found[name] = Skill(name, description, version, files)
            continue
        problems.append(dict(folder=folder.name, reason=reason, name=name))
    seen = {f.name for f in folders}
    for name in sorted(approved):
        if name not in seen:
            problems.append(dict(folder=name, reason="not installed", name=name))
    return found, problems


def installed(c):
    return Path(c.home) / "skills"


def _copy(src, dest):
    tmp = Path(tempfile.mkdtemp(dir=dest.parent, prefix="." + dest.name + "."))
    shutil.copytree(src, tmp, dirs_exist_ok=True)
    if dest.exists():
        shutil.rmtree(dest)
    tmp.rename(dest)


def install(c):
    """On first use, copy the verified packaged skills into the lounge home. Later runs never add or replace any."""
    root = installed(c)
    if root.exists():
        return False
    packaged, _ = scan(PACKAGED)
    root.parent.mkdir(parents=True, exist_ok=True)
    tmp = Path(tempfile.mkdtemp(dir=root.parent, prefix=".skills."))
    for name in packaged:
        shutil.copytree(PACKAGED / name, tmp / name)
    tmp.rename(root)
    return True


def restore(c, name=None):
    """Put the packaged copy back for one skill, or for every one that is missing or differs. Folders the package
    never shipped are moved aside, not deleted."""
    install(c)
    root = installed(c)
    packaged, _ = scan(PACKAGED)
    ok, problems = scan(root)
    done = []
    for p in problems:
        target = p.get("name") or p["folder"]
        if name and name not in (target, p["folder"]):
            continue
        if p["reason"] == "duplicate name" and p["folder"] == target:
            continue  # the real one stays; the folder claiming its name is set aside below
        if target in packaged and p["folder"] == target:
            _copy(PACKAGED / target, root / target)
            done.append(target)
        elif p["reason"] != "not installed":
            aside = root.parent / "skills-set-aside"
            aside.mkdir(exist_ok=True)
            (root / p["folder"]).rename(aside / (p["folder"] + "." + uid()[:8]))
            done.append(p["folder"])
    # A real folder that was only held back by an impostor's claim is fine now; one that also changed is put back.
    for p in scan(root)[1]:
        target = p.get("name") or p["folder"]
        if (
            target in packaged
            and p["folder"] == target
            and (not name or name == target)
        ):
            _copy(PACKAGED / target, root / target)
            done.append(target)
    return done


def status(c):
    install(c)
    ok, problems = scan(installed(c))
    return dict(
        ready={
            n: dict(version=s.version, sha=s.digest[:12]) for n, s in sorted(ok.items())
        },
        problems=problems,
    )


def view(c):
    """A folder holding only the verified installed skills, for the agent's /skills/ route. Rebuilt whenever what
    is verified changes, and checked again before use."""
    install(c)
    ok, _ = scan(installed(c))
    expected = {n: s.files for n, s in ok.items()}
    key = sha(canonical(expected))[:16]
    base = Path(c.home) / ".skills-view"
    target = base / key
    if target.exists():
        again, problems = scan(
            target,
            {n: dict(version=ok[n].version, files=f) for n, f in expected.items()},
        )
        if set(again) == set(ok) and not problems:
            return target, ok
        shutil.rmtree(target)
    base.mkdir(parents=True, exist_ok=True)
    tmp = Path(tempfile.mkdtemp(dir=base, prefix=".view."))
    for n in ok:
        shutil.copytree(installed(c) / n, tmp / n)
    tmp.rename(target)
    return target, ok


def read_record(path):
    """The skill file a read_file call asked for, as a record keeps it: its skill, file and packaged hash."""
    if not isinstance(path, str):
        return None
    m = READ_PATH.fullmatch(path)
    if not m:
        return None
    entry = manifest().get(m.group(1))
    if not entry or m.group(2) not in entry["files"]:
        return None
    return dict(
        skill=m.group(1),
        file=m.group(2),
        sha=entry["files"][m.group(2)],
        version=entry["version"],
    )


def lock(root=PACKAGED):
    """Write the manifest from the packaged folders. Run when a skill is changed on purpose."""
    root = Path(root)
    skills = {}
    for folder in sorted(p for p in root.iterdir() if p.is_dir()):
        meta = front((folder / "SKILL.md").read_text(encoding="utf-8"))
        skills[meta["name"]] = dict(version=version_of(meta), files=file_hashes(folder))
    (root / MANIFEST).write_text(
        json.dumps(dict(skills=skills), ensure_ascii=False, indent=2) + "\n"
    )
    return skills
