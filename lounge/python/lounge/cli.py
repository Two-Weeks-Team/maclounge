import argparse, json, tempfile
from pathlib import Path
from cottage.core import Core, HOME, canonical, stamp
from .paths import ROOT
from .runner import seed, handle, resolve
from .executor import tick


def export(c, path=None, event=None):
    ids = (
        [event]
        if event
        else [i for (i,) in c.q("SELECT id FROM events ORDER BY rowid")]
    )
    lines = [canonical(c.trace(i)) for i in ids]
    text = "\n".join(lines) + "\n"
    if path:
        Path(path).write_text(text)
    else:
        print(text, end="")


def single(c):
    e = handle(c, json.loads((ROOT / "fixtures/meeting.json").read_text()), "replay")
    (r,) = c.trace(e["id"])["approval_requests"]
    receipt = resolve(c, r, "approve")
    print(c.backend, e["id"], receipt["state"], receipt["undo_until"])
    print(canonical(tick(c, stamp(seconds=11))))


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    run = sub.add_parser("run")
    run.add_argument("--replay", action="store_true", required=True)
    run.add_argument("--fixtures", choices=["meeting"], required=True)
    run.add_argument("--out", type=Path, default=Path("/out"))
    trace = sub.add_parser("trace")
    trace.add_argument("--export")
    trace.add_argument("--event")
    a = p.parse_args()
    if a.cmd == "run":
        a.out.mkdir(parents=True, exist_ok=True)
        home = Path(tempfile.mkdtemp(dir=a.out))
        c = Core(home / "lounge.db")
        seed(c)
        single(c)
        export(c, a.out / "runs.jsonl")
    else:
        export(Core(HOME / "lounge.db"), a.export, a.event)


if __name__ == "__main__":
    main()
