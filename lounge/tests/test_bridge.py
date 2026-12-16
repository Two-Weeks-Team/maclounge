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
            for _ in range(100):
                if path.exists():
                    break
                time.sleep(0.05)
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
            for _ in range(100):
                if path.exists():
                    break
                time.sleep(0.05)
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
