"""Lines the user confirmed in MacLounge, handed to one run read-only.

MacLounge keeps what it understood about the user on the Mac; nothing here is kept between runs. A run that needs some
of those lines gets them as one file under /memories/, in a folder made for that run, and the run's write-deny rule
covers that path like every other. The folder goes when the run ends.
"""

import json
import os
import shutil
import tempfile
from contextlib import contextmanager
from pathlib import Path

from deepagents.backends import FilesystemBackend

PATH = "/memories/user.md"
KEYS = ("kind", "target", "text", "evidence_count", "sources")


def text(lines):
    """The file the run reads: one bullet per line, with how much evidence it has and from where. Lines that are not
    in MacLounge's hand-off shape are left out."""
    out = ["# What the user confirmed in MacLounge", ""]
    for line in lines:
        if not isinstance(line, dict) or set(line) != set(KEYS):
            continue
        if not all(isinstance(line[k], str) and line[k].strip() for k in ("kind", "target", "text")):
            continue
        sources = ", ".join(s for s in line["sources"] if isinstance(s, str))
        out.append(f"- {line['text'].strip()} ({line['evidence_count']} pieces of evidence: {sources})")
    return "\n".join(out) + "\n" if len(out) > 2 else None


def parse(data):
    """MacLounge's hand-off JSON, {"lines": [...]}; anything else is no lines."""
    try:
        value = json.loads(data)
    except (TypeError, ValueError):
        return []
    lines = value.get("lines") if isinstance(value, dict) else None
    return lines if isinstance(lines, list) else []


@contextmanager
def route(lines):
    """The /memories/ route for one run, or no route when there is nothing to hand over."""
    body = text(lines)
    if body is None:
        yield {}
        return
    folder = Path(tempfile.mkdtemp(prefix="lounge-memories-"))
    try:
        os.chmod(folder, 0o700)
        file = folder / "user.md"
        file.write_text(body, encoding="utf-8")
        os.chmod(file, 0o400)
        yield {"/memories/": FilesystemBackend(root_dir=str(folder), virtual_mode=True)}
    finally:
        shutil.rmtree(folder, ignore_errors=True)
