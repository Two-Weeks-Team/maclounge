import json
import os
import socket
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import pytest
from cottage.core import Core, canonical, stamp, uid
from lounge.paths import ROOT
from lounge.runner import seed


def host_ready(path, proc, timeout=30):
    """Wait for the host's socket to take connections. A host that is still starting, as under a full parallel run,
    gets the whole timeout; a host that exited is reported with its exit code at once, never as a missing socket."""
    end = time.monotonic() + timeout
    while True:
        if proc.poll() is not None:
            raise AssertionError(f"host exited before listening: {proc.returncode}")
        if path.exists():
            with socket.socket(socket.AF_UNIX) as probe:
                try:
                    probe.connect(str(path))
                    return
                except OSError:
                    pass
        if time.monotonic() > end:
            raise TimeoutError(f"host still starting after {timeout}s")
        time.sleep(0.05)


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_offline(backend):
    from lounge.daemon import drain

    with tempfile.TemporaryDirectory(dir="/tmp") as d:
        home = Path(d)
        path = home / "cottaged.sock"
        c = Core(home / "lounge.db", backend)
        seed(c)
        frames = [
            dict(
                v=1,
                id=uid(),
                ts=stamp(),
                type="event",
                body=dict(
                    source="mac_ax",
                    kind="page_dwell",
                    subject=f"title {i}",
                    payload=dict(seconds=1),
                ),
            )
            for i in range(50)
        ]
        assert not path.exists()
        cmd = (
            [str(ROOT / "target/debug/cottaged"), d]
            if backend == "rust"
            else [sys.executable, "-m", "lounge.cli", "daemon"]
        )
        j = subprocess.Popen(cmd, env=dict(os.environ, LOUNGE_HOME=d, LOUNGE_REF="1"))
        try:
            host_ready(path, j)
            # The umask keeps the socket owner-only from the moment it is bound; the host then narrows it to 0600,
            # which can land just after the socket appears.
            assert stat.S_IMODE(path.stat().st_mode) & 0o077 == 0
            for _ in range(100):
                if stat.S_IMODE(path.stat().st_mode) == 0o600:
                    break
                time.sleep(0.01)
            assert stat.S_IMODE(path.stat().st_mode) == 0o600
            for _ in range(2):
                with socket.socket(socket.AF_UNIX) as client:
                    client.settimeout(5)
                    client.connect(str(path))
                    with client.makefile("rb") as stream:
                        for f in frames:
                            client.sendall((canonical(f) + "\n").encode())
                            ack = json.loads(stream.readline())
                            assert ack["body"]["ok"] and ack["body"]["ref"] == f["id"]
            drain(c)
            assert len(c.next_pending_events(100)) == 50 and not c.q(
                "SELECT id FROM silence_receipts"
            )
        finally:
            j.terminate()
            j.wait(timeout=5)


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_both_hosts_take_exactly_the_frames_the_mac_sends(backend):
    """Every type in schemas/host-frames.json is stored by both hosts; anything else is refused and never stored."""
    accepted = json.loads((ROOT / "schemas/host-frames.json").read_text())["accepted"]
    assert {
        "phone_confirm",
        "room_post",
        "room_handoff",
        "room_paste",
        "room_stop",
    } <= set(accepted)
    with tempfile.TemporaryDirectory(dir="/tmp") as d:
        home = Path(d)
        path = home / "cottaged.sock"
        c = Core(home / "lounge.db", backend)
        seed(c)
        cmd = (
            [str(ROOT / "target/debug/cottaged"), d]
            if backend == "rust"
            else [sys.executable, "-m", "lounge.cli", "daemon"]
        )
        j = subprocess.Popen(cmd, env=dict(os.environ, LOUNGE_HOME=d, LOUNGE_REF="1"))
        try:
            host_ready(path, j)
            frames = {
                kind: dict(v=1, id=uid(), ts=stamp(), type=kind, body={})
                for kind in [*accepted, "drop_tables"]
            }
            with socket.socket(socket.AF_UNIX) as client:
                client.settimeout(5)
                client.connect(str(path))
                with client.makefile("rb") as stream:
                    acks = {}
                    for kind, f in frames.items():
                        client.sendall((canonical(f) + "\n").encode())
                        ack = json.loads(stream.readline())
                        assert ack["body"]["ref"] == f["id"]
                        acks[kind] = ack["body"]["ok"]
            assert acks == {k: k != "drop_tables" for k in frames}
            stored = {json.loads(x)["type"] for (x,) in c.q("SELECT data FROM inbox")}
            assert stored == set(accepted)
        finally:
            j.terminate()
            j.wait(timeout=5)


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_decision_stamped_by_an_earlier_host_generation_is_refused(backend):
    """A decision the Mac stamped before the ledger was moved or restored is never stored; one from this generation
    is, and so is an unstamped one from an earlier Mac app."""
    with tempfile.TemporaryDirectory(dir="/tmp") as d:
        home = Path(d)
        Core(home / "lounge.db", backend)
        old = subprocess.run(
            [sys.executable, "-m", "lounge.cli", "rotate-generation"],
            env=dict(os.environ, LOUNGE_HOME=d),
            capture_output=True,
            text=True,
            check=True,
        ).stdout.strip()
        new = subprocess.run(
            [sys.executable, "-m", "lounge.cli", "rotate-generation"],
            env=dict(os.environ, LOUNGE_HOME=d),
            capture_output=True,
            text=True,
            check=True,
        ).stdout.strip()
        assert old != new
        cmd = (
            [str(ROOT / "target/debug/cottaged"), d]
            if backend == "rust"
            else [sys.executable, "-m", "lounge.cli", "daemon"]
        )
        j = subprocess.Popen(cmd, env=dict(os.environ, LOUNGE_HOME=d, LOUNGE_REF="1"))
        try:
            path = home / "cottaged.sock"
            host_ready(path, j)

            def frame(kind, body):
                return dict(v=1, id=uid(), ts=stamp(), type=kind, body=body)

            stale = frame(
                "approval_decision",
                dict(request_id="r", decision="approve", generation=old),
            )
            current = frame(
                "approval_decision",
                dict(request_id="r", decision="approve", generation=new),
            )
            unstamped = frame("cancel", dict(receipt_id="x"))
            message = frame("room_post", dict(room_id="a", text="hi", generation=old))
            with socket.socket(socket.AF_UNIX) as client:
                client.settimeout(5)
                client.connect(str(path))
                with client.makefile("rb") as stream:
                    client.sendall(
                        (
                            canonical(frame("hello", dict(after_seq=10**9))) + "\n"
                        ).encode()
                    )
                    replies = [json.loads(stream.readline()) for _ in range(2)]
                    assert replies[1]["type"] == "hello_ack"
                    assert replies[1]["body"]["generation"] == new
                    acks = {}
                    for f in (stale, current, unstamped, message):
                        client.sendall((canonical(f) + "\n").encode())
                        ack = json.loads(stream.readline())
                        acks[ack["body"]["ref"]] = ack["body"]
            assert acks[stale["id"]] == dict(
                ref=stale["id"], ok=False, reason="old_generation"
            )
            assert acks[current["id"]]["ok"] and acks[unstamped["id"]]["ok"]
            assert acks[message["id"]]["ok"], "a message is not bound to a generation"
            # A decision delivered under the old generation and repeated after the change is only a repeat.
            with socket.socket(socket.AF_UNIX) as client:
                client.settimeout(5)
                client.connect(str(path))
                with client.makefile("rb") as stream:
                    client.sendall(
                        (
                            canonical(frame("hello", dict(after_seq=10**9))) + "\n"
                        ).encode()
                    )
                    [stream.readline() for _ in range(2)]
                    repeat = dict(current, body=dict(current["body"], generation=old))
                    client.sendall((canonical(repeat) + "\n").encode())
                    assert json.loads(stream.readline())["body"] == dict(
                        ref=current["id"], ok=True
                    )
        finally:
            j.terminate()
            j.wait()
        c = Core(home / "lounge.db", backend)
        stored = {r[0] for r in c.q("SELECT id FROM inbox")}
        assert stale["id"] not in stored
        assert {current["id"], unstamped["id"], message["id"]} <= stored
