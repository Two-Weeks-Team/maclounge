"""No decision made against an earlier ledger runs after the host generation changes, wherever it is on its way."""

import json
import os
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import pytest
from cottage.core import Core, stamp, uid
from lounge.daemon import drain
from lounge.executor import tick
from lounge.host_transport import generation, rotate
from lounge.paths import ROOT
from lounge.runner import handle, seed
from lounge.scenes import SCENES

CASES = ["current", "new_socket", "same_socket", "before_drain"]


def approve(backend, case, home):
    c = Core(home / "lounge.db", backend)
    seed(c)
    handle(c, SCENES["promise_17"], "replay")
    req = c.data("SELECT data FROM approval_requests")[0]
    store = Path(c.file).parent
    stamped = generation(store)
    cmd = (
        [str(ROOT / "target/debug/cottaged"), str(home)]
        if backend == "rust"
        else [sys.executable, "-m", "lounge.cli", "daemon"]
    )
    host = subprocess.Popen(
        cmd, env=dict(os.environ, LOUNGE_HOME=str(home), LOUNGE_REF="1")
    )
    try:
        for _ in range(300):
            if (home / "cottaged.sock").exists():
                break
            time.sleep(0.025)
        if case == "new_socket":
            rotate(store)
        with socket.socket(socket.AF_UNIX) as s:
            s.settimeout(5)
            s.connect(str(home / "cottaged.sock"))
            with s.makefile("rb") as stream:

                def send(kind, body, id=None):
                    frame = dict(v=1, id=id or uid(), type=kind, ts=stamp(), body=body)
                    s.sendall((json.dumps(frame) + "\n").encode())
                    while True:
                        reply = json.loads(stream.readline())
                        if (
                            reply["type"] == "ack"
                            and reply["body"]["ref"] == frame["id"]
                        ):
                            return frame["id"], reply["body"]

                send("hello", {"after_seq": 10**9})
                assert json.loads(stream.readline())["type"] == "hello_ack"
                if case == "same_socket":
                    rotate(store)
                body = dict(
                    request_id=req["id"],
                    type="approve",
                    device="mac",
                    digest=req["digest"],
                    generation=stamped,
                )
                frame, ack = send("approval_decision", body)
        if case == "before_drain":
            rotate(store)
        drain(c)
        if case != "undo_window":
            tick(c, now=stamp(seconds=12))
    finally:
        host.terminate()
        host.wait(timeout=5)
    return c, frame, ack


@pytest.mark.parametrize("backend", ["ref", "rust"])
@pytest.mark.parametrize("case", CASES)
def test_only_a_decision_from_the_current_generation_runs(backend, case):
    # A socket path must stay short, so the home is in /tmp.
    with tempfile.TemporaryDirectory(dir="/tmp") as d:
        c, frame, ack = approve(backend, case, Path(d))
        runs = len(list((Path(d) / "mock").glob("*")))
        check(c, frame, ack, case, runs)


def check(c, frame, ack, case, runs):
    decisions = c.q("SELECT count(*) FROM approval_decisions")[0][0]
    if case == "current":
        assert ack == dict(ref=frame, ok=True) and (decisions, runs) == (1, 1)
        return
    assert (decisions, runs) == (0, 0), case
    if case == "before_drain":
        # Taken before the change, refused when read: the Mac is told which one.
        errors = [
            json.loads(b)
            for (b,) in c.q("SELECT body_json FROM bridge_queue WHERE kind='error'")
        ]
        assert dict(ref=frame, error="old_generation") in errors
    else:
        assert ack == dict(ref=frame, ok=False, reason="old_generation")
    assert not c.q("SELECT 1 FROM inbox WHERE data!=''"), "nothing left to run later"


def rotate_cli(home, backend, *extra):
    env = dict(
        os.environ, LOUNGE_HOME=str(home), LOUNGE_REF="1" if backend == "ref" else "0"
    )
    return subprocess.run(
        [sys.executable, "-m", "lounge.cli", "rotate-generation", *extra],
        env=env,
        capture_output=True,
        text=True,
    )


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_run_waiting_in_its_undo_window_blocks_rotation_or_is_cancelled_first(
    backend,
):
    with tempfile.TemporaryDirectory(dir="/tmp") as d:
        home = Path(d)
        c, frame, ack = approve(backend, "undo_window", home)
        before = generation(Path(c.file).parent)
        refused = rotate_cli(home, backend)
        assert (
            refused.returncode == 2 and "1 approved run(s) still wait" in refused.stderr
        )
        assert generation(Path(c.file).parent) == before, "nothing changed"
        cancelled = rotate_cli(home, backend, "--cancel-pending")
        assert cancelled.returncode == 0, cancelled.stderr
        assert generation(Path(c.file).parent) == cancelled.stdout.strip() != before
        tick(c, now=stamp(seconds=12))
        states = [r["state"] for r in c.data("SELECT data FROM receipts")]
        assert states == ["cancelled"] and not list((home / "mock").glob("*"))


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_finished_run_does_not_block_rotation(backend):
    with tempfile.TemporaryDirectory(dir="/tmp") as d:
        home = Path(d)
        c, frame, ack = approve(backend, "undo_window", home)
        tick(c, now=stamp(seconds=12))
        assert len(list((home / "mock").glob("*"))) == 1
        assert rotate_cli(home, backend).returncode == 0


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_rotation_never_runs_inside_a_drain(backend):
    """The host reads and applies frames under a lock rotation also takes: a rotation that would land between reading
    the generation and applying a frame waits, then gives up and says why, and nothing changes."""
    from lounge.host_transport import reading

    with tempfile.TemporaryDirectory(dir="/tmp") as d:
        home = Path(d)
        c = Core(home / "lounge.db", backend)
        before = generation(Path(c.file).parent)
        with reading(c):
            out = rotate_cli(home, backend)
        assert out.returncode == 2 and "reading frames" in out.stderr
        assert generation(Path(c.file).parent) == before
        assert rotate_cli(home, backend).returncode == 0, (
            "free again once the drain is done"
        )


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_room_step_from_an_earlier_generation_is_refused_before_it_runs(backend):
    with tempfile.TemporaryDirectory(dir="/tmp") as d:
        home = Path(d)
        c = Core(home / "lounge.db", backend)
        old = generation(Path(c.file).parent)
        frame = dict(
            v=1,
            id=uid(),
            type="room_stop",
            ts=stamp(),
            body=dict(room_id="r1", generation=old),
        )
        c.q("INSERT INTO inbox VALUES(?,?)", frame["id"], json.dumps(frame))
        assert rotate_cli(home, backend).returncode == 0
        drain(c)
        errors = [
            json.loads(b)
            for (b,) in c.q("SELECT body_json FROM bridge_queue WHERE kind='error'")
        ]
        assert errors == [dict(ref=frame["id"], error="old_generation")]
        assert not c.q("SELECT 1 FROM inbox WHERE data!=''")
