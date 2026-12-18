"""The room a person runs by hand through the lounge command, on a synthetic store."""

import json
import os
import subprocess
import sys
from pathlib import Path

from cottage.core import Core
from lounge.runner import handle, seed
from lounge.scenes import SCENES

KEY = "calendar:google:work:promise/slot1#calendar.ended"


def lounge(home, *args):
    out = subprocess.run(
        [sys.executable, "-m", "lounge.cli", "room", *args],
        env=dict(os.environ, LOUNGE_HOME=str(home)),
        capture_output=True,
        text=True,
    )
    assert out.returncode == 0, out.stderr
    return json.loads(out.stdout)


def test_a_handed_over_answer_is_shown_as_the_users_and_stops_counting_after_a_correction(
    tmp_path,
):
    c = Core(tmp_path / "lounge.db")
    seed(c)
    handle(c, SCENES["promise_17"], "replay")
    made = lounge(tmp_path, "new", "제안서")
    assert made["shares"]["muse"]["fields"] == ["due_at", "status"]
    room = made["room"]
    (x,) = lounge(tmp_path, "ask", room, "m1", "회신 초안 부탁해", "--key", KEY)[
        "assignments"
    ]
    text = lounge(tmp_path, "handoff", x)["text"]
    assert text.startswith("[To ChatGPT]") and "review_excerpt" not in text
    assert (
        lounge(tmp_path, "paste", x, "금요일까지 보내겠습니다")["result"] == "current"
    )
    (a,) = lounge(tmp_path, "show", room)["answers"]
    assert a["who"] == "ChatGPT · Manual handoff" and a["counts"]
    handle(Core(tmp_path / "lounge.db"), SCENES["promise_18"], "replay")
    shown = lounge(tmp_path, "show", room)
    assert [a["counts"] for a in shown["answers"]] == [False]
    # The old task is never handed over again.
    out = subprocess.run(
        [sys.executable, "-m", "lounge.cli", "room", "handoff", x],
        env=dict(os.environ, LOUNGE_HOME=str(tmp_path)),
        capture_output=True,
        text=True,
    )
    assert out.returncode != 0 and "grant" in out.stderr
    assert Path(tmp_path / "v2" / "lounge.db").exists()
