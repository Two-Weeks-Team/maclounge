import argparse
import json
import tempfile
from pathlib import Path

from cottage.core import HOME, Core, canonical, stamp

from .executor import tick
from .paths import ROOT
from .runner import handle, resolve, seed


def export(c, path=None, event=None):
    ids = (
        [event]
        if event
        else [i for (i,) in c.q("SELECT id FROM events ORDER BY rowid")]
    )
    lines = [canonical(c.trace(i)) for i in ids]
    if not event:
        for table in ("graph_versions", "graph_proposals", "graph_proposal_decisions"):
            lines.extend(
                canonical({table: row})
                for row in c.data(f"SELECT data FROM {table} ORDER BY rowid")
            )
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


def main(*, cache_inputs=None):
    """A paired embedding may supply live inputs, never an option or a replay file."""
    import os

    os.umask(0o077)
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    run = sub.add_parser("run")
    run.add_argument("--replay", action="store_true")
    run.add_argument("--fixtures", choices=["meeting", "demo"])
    run.add_argument("--out", type=Path, default=Path("/out"))
    trace = sub.add_parser("trace")
    trace.add_argument("--export")
    trace.add_argument("--event")
    sub.add_parser("daemon")
    rotation = sub.add_parser(
        "rotate-generation",
        help="start a new host generation, after moving or restoring the ledger; earlier decisions are refused",
    )
    rotation.add_argument(
        "--cancel-pending",
        action="store_true",
        help="cancel approved runs still inside their undo window first",
    )
    sub.add_parser(
        "goals", help="list each followed promise, its revision and what it waits for"
    )
    bench = sub.add_parser(
        "benchmark", help="judge recorded comparison trials under a locked plan"
    )
    bench.add_argument("--plan", type=Path)
    bench.add_argument("--trials", type=Path)
    scenes = sub.add_parser("scenes", help="reproduce R01-R09 and check every record")
    scenes.add_argument("--out", type=Path, required=True)
    from .commands import execute, parser
    from .room_cli import parser as room_parser

    parser(sub)
    room_parser(sub)
    run.add_argument("--no-canvas", action="store_true")
    a = p.parse_args()
    if a.cmd == "benchmark":
        import json

        from .benchmark import Invalid, judge, status

        if not (a.plan and a.trials):
            for row in status():
                print(canonical(row))
            return
        trials = [
            json.loads(line) for line in a.trials.read_text().splitlines() if line
        ]
        try:
            print(canonical(judge(json.loads(a.plan.read_text()), trials)))
        except Invalid as exc:
            p.exit(2, f"benchmark refused: {exc}\n")
        return
    if a.cmd == "scenes":
        from .scenes import main as scenes_main

        return scenes_main(a.out)
    if a.cmd == "daemon":
        import asyncio

        from .daemon import serve

        return asyncio.run(serve())
    if a.cmd == "run" and a.fixtures:
        if not a.replay:
            p.error("--fixtures requires --replay")
        a.out.mkdir(parents=True, exist_ok=True)
        home = Path(tempfile.mkdtemp(dir=a.out))
        c = Core(home / "lounge.db")
        seed(c)
        if a.fixtures == "meeting":
            single(c)
        else:
            from .demo import demo

            demo(c)
        export(c, a.out / "runs.jsonl")
    else:
        c = Core(HOME / "lounge.db")
        if a.cmd == "trace":
            return export(c, a.export, a.event)
        if a.cmd == "rotate-generation":
            from .host_transport import rotate_ledger

            try:
                print(rotate_ledger(c, a.cancel_pending))
            except ValueError as exc:
                p.exit(2, f"rotate-generation refused: {exc}\n")
            return
        if a.cmd == "goals":
            from .graph.goals import status

            for line in status(c):
                print(canonical(line))
            return
        if a.cmd == "room":
            from .room_cli import execute as room

            print(canonical(room(c, a)))
            return
        seed(c)
        if a.cmd == "run":
            from .service import run as service

            if not a.replay and cache_inputs is not None:
                from .cache_host import connect

                connect(c, cache_inputs)
            return service(c, "replay" if a.replay else "live", not a.no_canvas)
        print(canonical(execute(c, a)))


if __name__ == "__main__":
    main()
