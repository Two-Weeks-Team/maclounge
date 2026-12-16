"""Process boundary checks. No network, no SMTP accounts."""

import os
import signal
import subprocess
import sys

import pytest
from cottage.core import Core, stamp


def prepare(c, i):
    _, e = c.ingest(
        dict(
            source="paste",
            kind="user_share",
            subject=f"message {i}",
            payload=dict(attendees=["demo@example.invalid"]),
        )
    )
    ev = c.add_evidence(dict(event_id=e["id"], source_ref="mock", excerpt="fixture"))
    v = c.record_verdict(
        dict(event_id=e["id"], decision="act", evidence_ids=[ev["id"]])
    )
    r = c.request_approval(
        dict(
            verdict_id=v["id"],
            tool="send_email",
            args=dict(to="demo@example.invalid", subject=str(i), body="fixture"),
            evidence_ids=v["evidence_ids"],
        )
    )
    rec = c.decide(
        dict(request_id=r["id"], type="approve", device="cli", digest=r["digest"])
    )
    return rec


def worker(path, backend, mode):
    from lounge.executor import mock_smtp

    c = Core(path, backend)
    print("ready", flush=True)
    sys.stdin.readline()
    rows = c.claim_executable(stamp(seconds=12))
    if mode == "claim":
        print(len(rows))
        return
    ((req, receipt),) = rows
    if mode == "delivered":
        mock_smtp(c, req, receipt)
    print(receipt["id"], flush=True)
    sys.stdin.readline()


def spawn(c, mode):
    return subprocess.Popen(
        [sys.executable, __file__, str(c.path), c.backend, mode],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
    )


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_race(tmp_path, backend):
    c = Core(tmp_path / "db", backend)
    prepare(c, 0)
    jobs = [spawn(c, "claim") for _ in range(2)]
    try:
        for j in jobs:
            assert j.stdout.readline().strip() == "ready"
        for j in jobs:
            j.stdin.write("claim\n")
            j.stdin.flush()
        assert sorted(int(j.stdout.readline()) for j in jobs) == [0, 1]
        assert all(j.wait(timeout=10) == 0 for j in jobs)
    finally:
        for j in jobs:
            if j.poll() is None:
                j.kill()
                j.wait()


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_recovery(tmp_path, backend):
    from lounge.executor import mock_lookup

    count = int(os.getenv("LOUNGE_KILLS", "1"))
    for i in range(count + 1):
        c = Core(tmp_path / "db", backend)
        rec = prepare(c, i)
        j = spawn(c, "delivered" if i < count else "interrupted")
        try:
            assert j.stdout.readline().strip() == "ready"
            j.stdin.write("claim\n")
            j.stdin.flush()
            assert j.stdout.readline().strip() == rec["id"]
            assert c.get("receipts", rec["id"])["state"] == "executing"
        finally:
            j.kill()
            assert j.wait(timeout=10) == -signal.SIGKILL
        c = Core(tmp_path / "db", backend)
        (r,) = c.recover(lambda key: mock_lookup(c, key))
        assert r["state"] == ("done" if i < count else "failed")
        if i == count:
            assert (
                r["result"]["error"] == "interrupted"
                and c.next_bridge(0, 10000)[-1]["type"] == "card"
            )
        assert not c.claim_executable(stamp(days=2))
    received = (tmp_path / "smtp.jsonl").read_text().splitlines()
    assert (
        len(received)
        == len(set(received))
        == len(list((tmp_path / "outbox").glob("*.eml")))
        == count
    )
    print(
        backend,
        "SIGKILL after delivery",
        count,
        "before delivery 1, mock received",
        len(received),
        "duplicates",
        len(received) - len(set(received)),
    )


if __name__ == "__main__":
    worker(*sys.argv[1:])
