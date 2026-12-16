"""What the host needs from the system, and the frame rules both hosts and the Mac read from one schema."""

import json
import subprocess
import sys

import pytest
from lounge.host_transport import (
    BOUND,
    FRAMES,
    admit,
    endpoint,
    generation,
    lock,
    rotate,
)
from lounge.paths import ROOT


def test_one_process_holds_the_lock_and_another_is_turned_away(tmp_path):
    path = tmp_path / "runner.lock"
    with path.open("a") as held:
        lock(held, wait=False)
        other = subprocess.run(
            [
                sys.executable,
                "-c",
                "import sys; from cottage.oslock import lock\n"
                "f = open(sys.argv[1], 'a')\n"
                "try:\n    lock(f, wait=False)\nexcept BlockingIOError:\n    sys.exit(3)",
                str(path),
            ],
        )
        assert other.returncode == 3
    again = subprocess.run(
        [
            sys.executable,
            "-c",
            "import sys; from cottage.oslock import lock; lock(open(sys.argv[1], 'a'), False)",
            str(path),
        ]
    )
    assert again.returncode == 0, "released when the holder closes it"


def test_a_generation_is_made_once_kept_and_replaced_only_on_rotation(tmp_path):
    first = generation(tmp_path)
    assert generation(tmp_path) == first
    second = rotate(tmp_path)
    assert second != first and generation(tmp_path) == second
    assert not (tmp_path / "host-generation.tmp").exists()


def frame(kind, **body):
    return dict(type=kind, body=body)


@pytest.mark.parametrize("kind", sorted(FRAMES["accepted"]))
def test_every_listed_frame_is_taken_and_only_bound_ones_check_the_generation(kind):
    assert admit(frame(kind), "now") == (True, None), "unstamped, from an earlier Mac"
    assert admit(frame(kind, generation="now"), "now") == (True, None)
    stale = admit(frame(kind, generation="before"), "now")
    assert stale == ((False, "old_generation") if kind in BOUND else (True, None))


def test_hello_and_unknown_types():
    assert admit(frame("hello"), "now") == (True, None)
    assert admit(frame("shell", generation="now"), "now") == (False, "unknown_type")


def test_the_lists_hold_together_and_the_mac_reads_the_same_file():
    assert BOUND <= set(FRAMES["accepted"])
    assert "room_post" not in BOUND and "event" not in BOUND, (
        "messages and shared text are not decisions"
    )
    mac = (ROOT.parent / "Sources/MacLoungeKit/HostRefusals.swift").read_text()
    for kind in BOUND:
        assert f'"{kind}"' in mac
    assert json.loads((ROOT / "schemas/host-frames.json").read_text())["version"] == 2


def test_the_endpoint_is_an_owner_only_socket_in_the_home(tmp_path):
    assert endpoint(tmp_path) == tmp_path / "cottaged.sock"
