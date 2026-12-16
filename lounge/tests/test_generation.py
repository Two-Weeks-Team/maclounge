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
