"""Room frames from the Mac or the phone, through the daemon's inbox, and what goes back to both devices."""

import json

import pytest
from cottage.core import Core, stamp, uid
from lounge import rooms
from lounge.daemon import drain
from lounge.runner import handle, seed
from lounge.scenes import SCENES

KEY = "calendar:google:work:promise/slot1#calendar.ended"


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "lounge.db", request.param)
    seed(c)
    handle(c, SCENES["promise_17"], "replay")
    return c


@pytest.fixture
def room(c):
    ids = {a: rooms.identity(c, a, "relay") for a in ("chatgpt", "claude", "muse")}
    r = rooms.room(c, "제안서", ids.values())
    rooms.grant(c, r, ids["chatgpt"], ["draft_context"], "draft")
    rooms.grant(c, r, ids["claude"], ["review_excerpt"], "review")
    return r


def frame(c, kind, **body):
    f = dict(v=1, id=uid(), type=kind, body=body, ts=stamp(), received_at=stamp())
    c.q("INSERT INTO inbox VALUES(?,?)", f["id"], json.dumps(f))
    drain(c)
    return f["id"]


def out(c, kind):
    return [
        json.loads(b)
        for (b,) in c.q(
            "SELECT body_json FROM bridge_queue WHERE kind=? ORDER BY seq", kind
        )
    ]


def errors(c):
    return out(c, "error")


def test_a_first_message_shows_the_task_and_what_to_do_next(c, room):
    frame(
        c,
        "room_post",
        room_id=room,
        client_message_id="m1",
        text="초안 써 줘",
        goal=KEY,
        revision=1,
    )
    assert errors(c) == []
    lines = [(x["author"], x["text"]) for x in out(c, "room_line")]
    assert lines[0] == ("Me", "초안 써 줘")
    assert any(a == "Lounge" and "Copy Handoff" in t for a, t in lines)
    (task,) = out(c, "room_info")[-1]["tasks"]
    assert (task["app"], task["state"], task["next"]) == (
        "ChatGPT",
        "Awaiting handoff",
        "Copy Handoff",
    )
    frame(c, "room_handoff", assignment_id=task["id"])
    (h,) = out(c, "room_handoff")
    assert "[To ChatGPT]" in h["text"] and "초안 써 줘" in h["text"]
    assert out(c, "room_info")[-1]["tasks"][0]["state"] == "Waiting for reply"
    frame(c, "room_paste", assignment_id=task["id"], text="초안입니다")
    answer = out(c, "room_line")[-1]
    assert (answer["author"], answer["text"], answer["label"]) == (
        "ChatGPT",
        "초안입니다",
        "Manual handoff",
    )
    assert out(c, "room_info")[-1]["tasks"][0]["state"] == "Reply received"


def test_named_apps_and_team_requests_go_where_the_user_said(c, room):
    frame(
        c,
        "room_post",
        room_id=room,
        client_message_id="m1",
        text="검토",
        goal=KEY,
        revision=1,
        mentions=["claude"],
    )
    assert [t["app"] for t in out(c, "room_info")[-1]["tasks"]] == ["Claude"]
    frame(
        c,
        "room_post",
        room_id=room,
        client_message_id="m2",
        text="같이",
        goal=KEY,
        revision=1,
        team=True,
    )
    apps = sorted(t["app"] for t in out(c, "room_info")[-1]["tasks"])
    assert apps == ["ChatGPT", "Claude", "Claude"]
    frame(
        c,
        "room_post",
        room_id=room,
        client_message_id="m3",
        text="오타",
        goal=KEY,
        revision=1,
        mentions=["claud"],
    )
    assert errors(c) and len(out(c, "room_info")[-1]["tasks"]) == 3


def test_a_room_with_several_promises_never_picks_one_on_its_own(c, room):
    frame(
        c,
        "room_post",
        room_id=room,
        client_message_id="m1",
        text="첫 약속",
        goal=KEY,
        revision=1,
    )
    other = "mail:gmail:work:t9#promise"
    c.q(
        "INSERT INTO object_heads VALUES('local',?,1,(SELECT event_id FROM object_heads LIMIT 1),'open',?)",
        other,
        stamp(),
    )
    c.q("INSERT INTO room_goals VALUES(?,'local',?,?)", room, other, stamp())
    before = len(out(c, "room_info")[-1]["tasks"])
    frame(c, "room_post", room_id=room, client_message_id="m2", text="이건 어느 약속?")
    assert len(out(c, "room_info")[-1]["tasks"]) == before
    assert "Select a commitment" in out(c, "room_line")[-1]["text"]
    frame(
        c,
        "room_post",
        room_id=room,
        client_message_id="m3",
        text="둘째 약속",
        goal="not-a-promise",
    )
    assert errors(c)
    frame(
        c,
        "room_post",
        room_id=room,
        client_message_id="m4",
        text="첫 약속 다시",
        goal=KEY,
        revision=1,
    )
    newest = out(c, "room_info")[-1]["tasks"][0]
    assert newest["goal"] == out(c, "room_info")[-1]["goals"][0]["title"]


def test_a_stopped_handoff_shows_stopped_and_a_corrected_promise_shows_the_old_task(
    c, room
):
    frame(
        c,
        "room_post",
        room_id=room,
        client_message_id="m1",
        text="초안",
        goal=KEY,
        revision=1,
    )
    (task,) = out(c, "room_info")[-1]["tasks"]
    frame(c, "room_handoff", assignment_id=task["id"])
    handle(c, SCENES["promise_18"], "replay")
    from lounge.room_feed import publish

    publish(c, room)
    assert out(c, "room_info")[-1]["tasks"][0]["state"] == "Previous version"
    frame(c, "room_stop", assignment_id=task["id"])
    assert out(c, "room_info")[-1]["tasks"][0]["state"] == "Stopped"


def test_a_message_written_on_an_older_revision_makes_no_task_and_says_what_changed(
    c, room
):
    from lounge.room_feed import publish

    publish(c, room)
    assert out(c, "room_info")[-1]["goals"][0]["revision"] == 1
    handle(c, SCENES["promise_18"], "replay")
    # The room shows the new revision without anyone writing in it.
    assert out(c, "room_info")[-1]["goals"][0]["revision"] == 2
    frame(
        c,
        "room_post",
        room_id=room,
        client_message_id="late",
        text="17일로 준비해 줘",
        goal=KEY,
        revision=1,
    )
    assert c.q("SELECT count(*) FROM assignments")[0][0] == 0
    said = out(c, "room_line")[-1]["text"]
    assert "Version 1 → 2" in said and "select it again" in said
    frame(
        c,
        "room_post",
        room_id=room,
        client_message_id="nobase",
        text="기준 없음",
        goal=KEY,
    )
    assert errors(c) and c.q("SELECT count(*) FROM assignments")[0][0] == 0
    frame(
        c,
        "room_post",
        room_id=room,
        client_message_id="fresh",
        text="18일로 준비해 줘",
        goal=KEY,
        revision=2,
    )
    assert [r for (r,) in c.q("SELECT revision FROM assignments")] == [2]


def test_a_large_promise_list_is_cut_to_what_a_room_can_use(c, room):
    from lounge import room_feed

    for i in range(60):
        c.q(
            "INSERT INTO object_heads VALUES('local',?,1,(SELECT event_id FROM object_heads LIMIT 1),'open',?)",
            f"mail:gmail:work:t{i}#promise",
            stamp(),
        )
    goals = room_feed.info(c, room)["goals"]
    assert len(goals) == room_feed.OTHERS
    assert all(len(g["title"]) <= 80 for g in goals)


def test_a_frame_that_fails_unexpectedly_is_refused_and_the_rest_go_on(c, room):
    frame(
        c,
        "room_post",
        room_id=room,
        client_message_id="m1",
        text="초안 써 줘",
        goal=KEY,
        revision=1,
    )
    (task,) = out(c, "room_info")[-1]["tasks"]
    frame(c, "room_handoff", assignment_id=task["id"])
    # An answer that is not text fails past the checks the room makes. It must not stop the host.
    bad = frame(c, "room_paste", assignment_id=task["id"], text=123)
    assert {"ref": bad, "error": "failed"} in errors(c)
    # Nothing is left unread, so no approved run waits behind it, and the next frame still lands.
    assert c.q("SELECT count(*) FROM inbox WHERE data!=''")[0][0] == 0
    frame(c, "room_paste", assignment_id=task["id"], text="초안입니다")
    assert out(c, "room_line")[-1]["text"] == "초안입니다"


def test_a_decision_frame_that_fails_unexpectedly_is_rolled_back_and_refused(
    c, monkeypatch
):
    import lounge.daemon as d

    def broken(c, f):
        c.q("DELETE FROM approval_requests")
        raise RuntimeError("disk")

    monkeypatch.setattr(d, "incoming", broken)
    before = c.q("SELECT count(*) FROM approval_requests")
    bad = frame(c, "approval_decision", request_id="x")
    assert c.q("SELECT count(*) FROM approval_requests") == before
    assert {"ref": bad, "error": "failed"} in errors(c)
    assert c.q("SELECT count(*) FROM inbox WHERE data!=''")[0][0] == 0


def follow_two(c, room):
    other = handle(c, SCENES["customer"], "replay")
    (other_key,) = c.q(
        "SELECT object_key FROM revisions WHERE event_id=?", other["id"]
    )[0]
    for n, (key, text) in enumerate(
        [(KEY, "17일 초안 써 줘"), (other_key, "고객 건 요약해 줘")]
    ):
        (rev,) = c.q("SELECT revision FROM object_heads WHERE object_key=?", key)[0]
        frame(
            c,
            "room_post",
            room_id=room,
            client_message_id=f"m{n}",
            text=text,
            goal=key,
            revision=rev,
        )
    for t in out(c, "room_info")[-1]["tasks"]:
        frame(c, "room_handoff", assignment_id=t["id"])
        frame(c, "room_paste", assignment_id=t["id"], text="붙여 넣은 답")
    return other_key


def sent_since_reset(c):
    (last,) = c.q("SELECT max(seq) FROM bridge_queue WHERE kind='rooms_reset'")[0]
    assert last is not None, "the devices are told to drop what they hold of rooms"
    return [
        (k, json.loads(b))
        for k, b in c.q(
            "SELECT kind,body_json FROM bridge_queue WHERE seq>? ORDER BY seq", last
        )
    ]


def answers(c, key):
    return c.q(
        "SELECT count(*) FROM results r JOIN assignments a ON a.id=r.assignment_id WHERE a.goal_id=?",
        key,
    )[0][0]


def bodies(c, key):
    return [b for (b,) in c.q("SELECT body FROM messages WHERE goal_id=?", key)]


def test_forgetting_a_commitment_takes_it_out_of_rooms_and_keeps_the_rest(
    c, room, tmp_path
):
    from lounge.controls import FORGOTTEN, forget

    other_key = follow_two(c, room)
    mine = c.home / "my-notes.txt"
    mine.write_text("사용자 파일")
    (event,) = c.q("SELECT event_id FROM revisions WHERE object_key=?", KEY)[0]
    assert c.q("SELECT count(*) FROM assignments WHERE goal_id=?", KEY)[0][0] > 0
    assert answers(c, KEY) == 1
    forget(c, event)
    # The commitment's tasks, the excerpts they showed and the answers to them are gone.
    assert c.q("SELECT count(*) FROM assignments WHERE goal_id=?", KEY)[0][0] == 0
    assert c.q("SELECT count(*) FROM results")[0][0] == answers(c, other_key)
    assert set(bodies(c, KEY)) == {FORGOTTEN}
    assert c.q("SELECT count(*) FROM room_goals WHERE object_key=?", KEY)[0][0] == 0
    waiting = " ".join(b for (b,) in c.q("SELECT body_json FROM bridge_queue"))
    assert "17일 초안" not in waiting and KEY not in waiting
    assert (
        c.q("SELECT count(*) FROM checkpoints WHERE thread LIKE ?", "%/" + KEY)[0][0]
        == 0
    )
    # The other commitment, the room, and the user's own file stay.
    assert "고객 건 요약해 줘" in bodies(c, other_key)
    assert c.q("SELECT count(*) FROM assignments WHERE goal_id=?", other_key)[0][0] > 0
    assert answers(c, other_key) == 1
    assert c.q("SELECT count(*) FROM rooms WHERE id=?", room)[0][0] == 1
    assert mine.read_text() == "사용자 파일"
    # The devices drop what they hold of rooms, then take each room again as the ledger has it now.
    after = sent_since_reset(c)
    lines = [b["text"] for k, b in after if k == "room_line"]
    assert "고객 건 요약해 줘" in lines and FORGOTTEN in lines
    assert not any("17일 초안" in json.dumps(b, ensure_ascii=False) for _, b in after)
    (shown,) = [b for k, b in after if k == "room_info"]
    assert [g["key"] for g in shown["goals"]] == [other_key]


def test_forgetting_everything_empties_every_room_table(c, room):
    from lounge.controls import ROOM_TABLES, forget

    follow_two(c, room)
    mine = c.home / "my-notes.txt"
    mine.write_text("사용자 파일")
    forget(c)
    for table in ROOM_TABLES:
        assert c.q(f"SELECT count(*) FROM {table}")[0][0] == 0, table
    assert sent_since_reset(c) == []
    assert mine.read_text() == "사용자 파일"


def test_forgetting_again_and_again_sends_each_line_once(c, room):
    from lounge.controls import forget

    events = [
        handle(c, SCENES[name], "replay")["id"] for name in ("customer", "unclear")
    ]
    follow_two(c, room)
    lines = c.q("SELECT count(*) FROM messages")[0][0]
    for event in events:
        forget(c, event)
        assert (
            c.q("SELECT count(*) FROM bridge_queue WHERE kind='room_line'")[0][0]
            == lines
        )
        assert (
            c.q("SELECT count(*) FROM bridge_queue WHERE kind='rooms_reset'")[0][0] == 1
        )


def test_forgetting_an_event_tells_the_mac_which_cards_go(c, room):
    from lounge.controls import forget

    other = handle(c, SCENES["customer"], "replay")["id"]
    (mine,) = c.q("SELECT event_id FROM revisions WHERE object_key=?", KEY)[0]
    c.enqueue_bridge(
        "card", dict(verdict_id="synthetic-prior", title="t", one_line="x"), mine
    )
    theirs = {r["id"] for r in c.trace(other)["approval_requests"]}
    forget(c, mine)
    (gone,) = [
        json.loads(b)
        for (b,) in c.q("SELECT body_json FROM bridge_queue WHERE kind='forgotten'")
    ]
    assert gone["all"] is False and gone["events"] == [mine]
    assert "synthetic-prior" in gone["ids"] and not theirs & set(gone["ids"])
    assert not c.q(
        "SELECT 1 FROM bridge_queue WHERE instr(body_json,'synthetic-prior')>0 AND kind!='forgotten'"
    )


def test_lines_written_against_an_older_revision_are_forgotten_with_it(c, room):
    """A request sent before the promise changed, and the room's note about the change, are about that promise."""
    from lounge.controls import FORGOTTEN, forget

    other = follow_two(c, room)
    (rev,) = c.q("SELECT revision FROM object_heads WHERE object_key=?", KEY)[0]
    handle(c, SCENES["promise_18"], "replay")
    frame(
        c,
        "room_post",
        room_id=room,
        client_message_id="late",
        text="옛 판본 기준 비밀 메모",
        goal=KEY,
        revision=rev,
    )
    notes = [
        b
        for (b,) in c.q(
            "SELECT body FROM messages WHERE client_message_id IN ('late','changed:late')"
        )
    ]
    assert len(notes) == 2 and "비밀 메모" in notes[0]
    for (event,) in c.q("SELECT event_id FROM revisions WHERE object_key=?", KEY):
        forget(c, event)
    assert set(bodies(c, KEY)) == {FORGOTTEN}
    assert "고객 건 요약해 줘" in bodies(c, other)
    queued = " ".join(b for (b,) in c.q("SELECT body_json FROM bridge_queue"))
    assert "비밀 메모" not in queued and "commitment changed" not in queued


def test_forgetting_everything_while_a_run_is_going_leaves_every_file(c, room):
    """Forgetting everything is refused while anything runs, before a single file or row is removed."""
    from lounge.controls import forget
    from lounge.runner import resolve

    follow_two(c, room)
    first = c.q("SELECT event_id FROM revisions WHERE object_key=?", KEY)[0][0]
    running = handle(c, SCENES["customer"], "replay")["id"]
    draft = c.home / "drafts" / c.trace(first)["verdicts"][0]["id"] / "kept.txt"
    draft.parent.mkdir(parents=True, exist_ok=True)
    draft.write_text("초안")
    resolve(c, c.trace(running)["approval_requests"][0], "approve")
    assert len(c.claim_executable(stamp(seconds=12))) == 1
    before = c.q("SELECT count(*) FROM events")[0][0]
    with pytest.raises(ValueError, match="executing"):
        forget(c)
    assert draft.read_text() == "초안"
    assert c.q("SELECT count(*) FROM events")[0][0] == before
    assert c.q("SELECT count(*) FROM messages")[0][0] > 0


@pytest.mark.parametrize("where", ["forgotten", "rooms_reset", "files"])
def test_a_stop_while_forgetting_keeps_everything_or_tells_the_devices(
    c, room, where, monkeypatch
):
    """Forgetting and telling the devices are one step: a stop part way leaves the commitment, its lines and its
    files as they were, and forgetting again finishes it with the devices told."""
    import shutil

    from lounge import controls

    follow_two(c, room)
    (event,) = c.q("SELECT event_id FROM revisions WHERE object_key=?", KEY)[0]
    draft = c.home / "drafts" / c.trace(event)["verdicts"][0]["id"] / "kept.txt"
    draft.parent.mkdir(parents=True, exist_ok=True)
    draft.write_text("초안")
    if where == "files":
        monkeypatch.setattr(
            shutil, "rmtree", lambda *a, **k: (_ for _ in ()).throw(OSError("stop"))
        )
    else:
        queue = c.enqueue_bridge

        def stop(kind, *args, **kw):
            if kind == where:
                raise RuntimeError("stop")
            return queue(kind, *args, **kw)

        monkeypatch.setattr(c, "enqueue_bridge", stop)
    with pytest.raises((RuntimeError, OSError)):
        controls.forget(c, event)
    assert c.q("SELECT count(*) FROM events WHERE id=?", event)[0][0] == 1
    assert "17일 초안 써 줘" in bodies(c, KEY)
    assert not c.q("SELECT 1 FROM bridge_queue WHERE kind='forgotten'")
    monkeypatch.undo()
    controls.forget(c, event)
    assert c.q("SELECT count(*) FROM events WHERE id=?", event)[0][0] == 0
    assert not draft.exists()
    kinds = {k for (k,) in c.q("SELECT kind FROM bridge_queue")}
    assert {"forgotten", "rooms_reset"} <= kinds
