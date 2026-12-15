"""macOS-only integration test, using a fresh private socket, DB and spool."""

import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from cottage.core import Core
from lounge.daemon import drain
from lounge.paths import ROOT


def wait_for(test, *children):
    end = time.monotonic() + 25
    while not test():
        for child in children:
            if child.poll() is not None:
                raise AssertionError(
                    f"exited early: {child.args[0]} {child.returncode}"
                )
        if time.monotonic() > end:
            raise TimeoutError("Swift bridge")
        time.sleep(0.04)


def exercise(probe, backend):
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
        home = Path(tmp)
        spool = home / "spool.ndjson"
        args = [str(probe), tmp]
        subprocess.run([*args, "offline"], check=True, timeout=10)
        original = spool.read_bytes()
        assert len(original.splitlines()) == 50 and b"person@" not in original
        assert spool.stat().st_mode & 0o777 == 0o600
        db = Core(home / "lounge.db", backend)

        def daemon():
            cmd = (
                [str(ROOT / "target/debug/cottaged"), tmp]
                if backend == "rust"
                else [sys.executable, "-m", "lounge.cli", "daemon"]
            )
            return subprocess.Popen(
                cmd, env=dict(os.environ, LOUNGE_HOME=tmp, LOUNGE_REF="1")
            )

        def card(id):
            db.enqueue_bridge(
                "card", dict(verdict_id=id, title="synthetic", one_line=id)
            )

        # Model lost acknowledgements after durable delivery for half of the frames.
        for row in original.splitlines()[:25]:
            db.q("INSERT INTO inbox VALUES(?,?)", json.loads(row)["id"], row.decode())
        card("first")
        client = subprocess.Popen([*args, "reconnect"])
        server = None
        try:
            time.sleep(0.7)
            assert spool.read_bytes() == original
            server = daemon()
            wait_for((home / "ready").exists, client, server)
            drain(db)
            assert db.q("SELECT COUNT(*) FROM events")[0][0] == 50
            server.terminate()
            server.wait(timeout=5)
            wait_for(lambda: len(spool.read_bytes().splitlines()) == 1, client)
            card("second")
            server = daemon()
            assert client.wait(timeout=25) == 0
            drain(db)
            assert db.q("SELECT COUNT(*) FROM events")[0][0] == 51
            assert db.q("SELECT COUNT(*) FROM inbox WHERE data=''")[0][0] == 51
            assert spool.read_bytes() == b""
            print(
                backend,
                "offline=50 precommitted=25 first=50 restart=1 final=51 duplicate=0 ACK=51 cards=2",
            )
        finally:
            for p in (client, server):
                if p and p.poll() is None:
                    p.terminate()
                    p.wait(timeout=5)


if __name__ == "__main__":
    bin_dir = Path(
        subprocess.check_output(
            ["swift", "build", "--show-bin-path"], cwd=ROOT.parent, text=True
        ).strip()
    )
    # Xcode SwiftPM can emit a single object for a target or an archive for a
    # product. Classic SwiftPM emits per-file objects.
    if (bin_dir / "MacLoungeKit.o").is_file():
        objects = [bin_dir / "MacLoungeKit.o"]
    elif (bin_dir / "libMacLoungeKit.a").is_file():
        objects = [bin_dir / "libMacLoungeKit.a"]
    else:
        objects = sorted((bin_dir / "MacLoungeKit.build").glob("*.swift.o"))
    assert objects, "Build the Swift package before this test"
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
        probe = Path(tmp) / "probe"
        bridge = ROOT.parent / "Apps/Mac/LoungeBridge"
        subprocess.run(
            [
                "swiftc",
                "-parse-as-library",
                "-I",
                bin_dir,
                "-I",
                bin_dir / "Modules",
                *objects,
                bridge / "BridgeClient.swift",
                bridge / "AXCollector.swift",
                Path(__file__).with_name("BridgeProbe.swift"),
                "-o",
                probe,
            ],
            check=True,
        )
        for backend in ("rust", "ref"):
            exercise(probe, backend)
