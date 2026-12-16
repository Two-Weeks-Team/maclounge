"""The room-guest relay, run as its own process on 127.0.0.1, with synthetic accounts. No real app or account is
involved: this proves the four tools and the host checks, not any product's own client."""

import socket
import subprocess
import sys
import time
from pathlib import Path

import httpx
import pytest
from cottage.core import Core
from lounge import rooms
from lounge.adapters import guest
from lounge.runner import handle, seed
from lounge.scenes import SCENES

KEY = "calendar:google:work:promise/slot1#calendar.ended"
SERVICE = (
    Path(__file__).resolve().parents[2] / "services" / "room-guest" / "room_guest.py"
)


@pytest.fixture
def relay(tmp_path):
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    home = tmp_path / "relay"
    proc = subprocess.Popen(
        [sys.executable, str(SERVICE), "--home", str(home), "--port", str(port)],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    url = f"http://127.0.0.1:{port}"
    for _ in range(100):
        try:
            if httpx.get(url + "/openapi.json").status_code == 200:
                break
        except httpx.HTTPError:
            time.sleep(0.05)
    else:
        proc.kill()
        raise RuntimeError("relay did not start")
    yield guest.Relay(url, (home / "host-token").read_text()), url, home
    proc.terminate()
    proc.wait(5)


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "lounge.db", request.param)
    seed(c)
    handle(c, SCENES["promise_17"], "replay")
    return c


@pytest.fixture
def room(c):
    gpt = rooms.identity(c, "chatgpt", "gpt-acct")
    claude = rooms.identity(c, "claude", "claude-acct")
    r = rooms.room(c, "제안서", [gpt, claude])
    g = rooms.grant(c, r, gpt, ["draft_context"], "draft")
    rooms.grant(c, r, claude, ["review_excerpt"], "review")
    return dict(id=r, gpt=gpt, claude=claude, grant=g)


def ask(c, room, n=1, **kw):
    return rooms.ask(c, room["id"], f"m{n}", f"초안 부탁 {n}", KEY, **kw)["assignments"]


def tool(url, token, name, **body):
    return httpx.post(
        f"{url}/tools/{name}", json=body, headers={"authorization": f"Bearer {token}"}
    )


def results(c):
    return c.q("SELECT count(*) FROM results")[0][0]


def test_the_four_tools_carry_one_task_and_its_answer_back(c, room, relay):
    r, url, home = relay
    (x,) = ask(c, room)
    shared = guest.share(c, x, r)
    token = shared["token"]
    assert shared["call"]["status"] == "sent"
    (listed,) = tool(url, token, "list_assignments").json()
    assert listed["assignment_id"] == x
    got = tool(url, token, "read_assignment", assignment_id=x).json()
    # Only the granted field and the user's own words reach the app.
    assert set(got["fields"]) == {"draft_context", "instruction"}
    sent = tool(
        url,
        token,
        "post_result",
        assignment_id=x,
        result_id="r1",
        revision=got["revision"],
        grant_epoch=got["grant_epoch"],
        answer="초안입니다",
    )
    assert sent.json() == {"status": "stored", "duplicate": False}
    again = tool(
        url,
        token,
        "post_result",
        assignment_id=x,
        result_id="r1",
        revision=got["revision"],
        grant_epoch=got["grant_epoch"],
        answer="초안입니다",
    )
    assert again.json()["duplicate"] is True
    changed = tool(
        url,
        token,
        "post_result",
        assignment_id=x,
        result_id="r1",
        revision=got["revision"],
        grant_epoch=got["grant_epoch"],
        answer="다른 내용",
    )
    assert changed.status_code == 409
    assert (
        tool(url, token, "get_status", assignment_id=x).json()["status"] == "answered"
    )
    assert guest.collect(c, r) == [dict(assignment_id=x, verdict="current")]
    assert guest.collect(c, r) == []
    assert results(c) == 1
    # The relay keeps its own store; nothing in it is the host ledger.
    assert not list(home.glob("lounge.db*"))


def test_another_principal_learns_nothing_and_cannot_answer(c, room, relay):
    r, url, _ = relay
    gpt_task, claude_task = (
        ask(c, room, team=True) if False else (ask(c, room)[0], None)
    )
    token = guest.share(c, gpt_task, r)["token"]
    (y,) = rooms.ask(c, room["id"], "m2", "검토 부탁", KEY, mentions=["claude"])[
        "assignments"
    ]
    other = guest.share(c, y, r)["token"]
    assert [
        t["assignment_id"] for t in tool(url, other, "list_assignments").json()
    ] == [y]
    for name in ("read_assignment", "get_status"):
        assert tool(url, other, name, assignment_id=gpt_task).status_code == 404
    bad = tool(
        url,
        other,
        "post_result",
        assignment_id=gpt_task,
        result_id="x",
        revision=1,
        grant_epoch=1,
        answer="남의 과제",
    )
    assert bad.status_code == 404
    assert tool(url, "not-a-token", "list_assignments").status_code == 401
    assert guest.collect(c, r) == [] and results(c) == 0
    assert token != other


def test_a_revoked_grant_closes_the_task_on_the_relay(c, room, relay):
    r, url, _ = relay
    (x,) = ask(c, room)
    token = guest.share(c, x, r)["token"]
    tool(url, token, "read_assignment", assignment_id=x)
    rooms.revoke(c, room["grant"])
    assert guest.sync(c, r) == [dict(assignment_id=x, read=True)]
    assert tool(url, token, "read_assignment", assignment_id=x).status_code == 410
    late = tool(
        url,
        token,
        "post_result",
        assignment_id=x,
        result_id="r1",
        revision=1,
        grant_epoch=1,
        answer="늦은 답",
    )
    assert late.status_code == 410
    assert results(c) == 0
    assert rooms.one(c, "SELECT status,reason FROM calls WHERE assignment_id=?", x) == (
        "cancelled",
        "revoked:read",
    )


def test_an_answer_stored_before_the_revoke_is_refused_by_the_host(c, room, relay):
    r, url, _ = relay
    (x,) = ask(c, room)
    token = guest.share(c, x, r)["token"]
    got = tool(url, token, "read_assignment", assignment_id=x).json()
    tool(
        url,
        token,
        "post_result",
        assignment_id=x,
        result_id="r1",
        revision=got["revision"],
        grant_epoch=got["grant_epoch"],
        answer="답",
    )
    rooms.revoke(c, room["grant"])
    (verdict,) = guest.collect(c, r)
    assert verdict["verdict"].startswith("refused") and results(c) == 0


def test_an_answer_for_an_old_revision_never_counts(c, room, relay):
    r, url, _ = relay
    (x,) = ask(c, room)
    token = guest.share(c, x, r)["token"]
    got = tool(url, token, "read_assignment", assignment_id=x).json()
    handle(c, SCENES["promise_18"], "replay")
    # The correction made the task stale, so the relay closes it before the app answers.
    assert guest.sync(c, r)[0]["assignment_id"] == x
    late = tool(
        url,
        token,
        "post_result",
        assignment_id=x,
        result_id="r1",
        revision=got["revision"],
        grant_epoch=got["grant_epoch"],
        answer="옛 판본 답",
    )
    assert late.status_code == 410 and results(c) == 0


def test_a_wrong_epoch_or_an_expired_task_stores_nothing(c, room, relay):
    r, url, _ = relay
    (x,) = ask(c, room)
    token = guest.share(c, x, r)["token"]
    got = tool(url, token, "read_assignment", assignment_id=x).json()
    wrong = tool(
        url,
        token,
        "post_result",
        assignment_id=x,
        result_id="r1",
        revision=got["revision"],
        grant_epoch=got["grant_epoch"] + 1,
        answer="다른 세대",
    )
    assert wrong.status_code == 409
    (y,) = ask(c, room, 2)
    c.q("UPDATE assignments SET expires_at='2000-01-01T00:00:00.000Z' WHERE id=?", y)
    with pytest.raises(ValueError, match="grant"):
        guest.share(c, y, r)
    assert guest.collect(c, r) == [] and results(c) == 0


def test_disconnecting_closes_everything_and_says_what_was_already_read(c, room, relay):
    r, url, _ = relay
    x, y = ask(c, room)[0], ask(c, room, 2)[0]
    token = guest.share(c, x, r)["token"]
    # The same account keeps the token it was given; the second task needs none.
    assert guest.share(c, y, r)["token"] is None
    assert len(tool(url, token, "list_assignments").json()) == 2
    tool(url, token, "read_assignment", assignment_id=x)
    out = guest.disconnect(c, r)
    assert sorted(out["closed"]) == sorted([x, y]) and out["read"] == [x]
    assert tool(url, token, "list_assignments").status_code == 401
    (z,) = ask(c, room, 3)
    with pytest.raises(ValueError, match="stopped"):
        guest.share(c, z, r)
    reasons = dict(
        rooms.one_all(c, "SELECT assignment_id,reason FROM calls WHERE adapter='guest'")
    )
    assert reasons[x] == "relay_stopped:read" and reasons[y] == "relay_stopped"
    assert reasons[z].startswith("relay:")


def test_a_task_carried_by_hand_is_not_shared_through_the_relay(c, room, relay):
    from lounge.adapters import handoff

    r, _, _ = relay
    (x,) = ask(c, room)
    handoff.export(c, x)
    with pytest.raises(ValueError, match="handoff"):
        guest.share(c, x, r)


def lose_after(r, path):
    """The relay does the call, and only its answer to the host is lost."""
    original = r.call

    def call(method, p, body=None):
        got = original(method, p, body)
        if p == path:
            r.call = original
            raise httpx.ReadTimeout("answer lost")
        return got

    r.call = call


@pytest.mark.parametrize("ending", ["revoke", "correction", "expiry", "disconnect"])
def test_a_share_whose_answer_was_lost_is_still_closed(c, room, relay, ending):
    r, url, _ = relay
    x, y = ask(c, room)[0], ask(c, room, 2)[0]
    token = guest.share(c, x, r)["token"]
    lose_after(r, "/host/share")
    with pytest.raises(httpx.HTTPError):
        guest.share(c, y, r)
    assert rooms.one(c, "SELECT status FROM calls WHERE assignment_id=?", y) == (
        "unknown",
    )
    assert tool(url, token, "read_assignment", assignment_id=y).status_code == 200
    if ending == "revoke":
        rooms.revoke(c, room["grant"])
    elif ending == "correction":
        handle(c, SCENES["promise_18"], "replay")
    elif ending == "expiry":
        c.q(
            "UPDATE assignments SET expires_at='2000-01-01T00:00:00.000Z' WHERE id=?", y
        )
    if ending == "disconnect":
        guest.disconnect(c, r)
        assert tool(url, token, "list_assignments").status_code == 401
    else:
        closed = {d["assignment_id"] for d in guest.sync(c, r)}
        assert y in closed
        assert y not in [
            t["assignment_id"] for t in tool(url, token, "list_assignments").json()
        ]
        assert tool(url, token, "read_assignment", assignment_id=y).status_code == 410
    state = rooms.one(c, "SELECT status FROM calls WHERE assignment_id=?", y)[0]
    assert state == "cancelled"


def test_a_retried_share_is_looked_up_not_sent_again(c, room, relay):
    r, url, home = relay
    (x,) = ask(c, room)
    lose_after(r, "/host/share")
    with pytest.raises(httpx.HTTPError):
        guest.share(c, x, r)
    sent = []
    original = r.call

    def watch(method, p, body=None):
        sent.append(p)
        return original(method, p, body)

    r.call = watch
    again = guest.share(c, x, r)
    assert "/host/share" not in sent and again["call"]["status"] == "sent"
    # The token was never handed out, so the retry gives it now.
    assert again["token"]
    assert [
        t["assignment_id"] for t in tool(url, again["token"], "list_assignments").json()
    ] == [x]


def test_the_relay_must_be_on_this_machine():
    for url in (
        "http://127.0.0.1:1@relay.example.com",
        "https://relay.example.com",
        "http://10.0.0.2:8000",
    ):
        with pytest.raises(ValueError, match="local"):
            guest.Relay(url, "t")


def test_a_lost_token_answer_is_recovered_with_a_fresh_token_and_no_resend(
    c, room, relay
):
    r, url, _ = relay
    (x,) = ask(c, room)
    lose_after(r, "/host/principal")
    with pytest.raises(httpx.HTTPError):
        guest.share(c, x, r)
    sent = []
    original = r.call

    def watch(method, p, body=None):
        sent.append(p)
        return original(method, p, body)

    r.call = watch
    again = guest.share(c, x, r)
    assert "/host/share" not in sent
    assert again["token"] and again["replaced_earlier_token"] is True
    assert [
        t["assignment_id"] for t in tool(url, again["token"], "list_assignments").json()
    ] == [x]


def test_a_share_left_reserved_by_a_host_that_stopped_is_closed_later(c, room, relay):
    r, url, _ = relay
    x, y = ask(c, room)[0], ask(c, room, 2)[0]
    token = guest.share(c, x, r)["token"]
    original = r.call

    def stop(method, p, body=None):
        got = original(method, p, body)
        if p == "/host/share":
            raise SystemExit  # The host ends here, before it writes anything about the call.
        return got

    r.call = stop
    with pytest.raises(SystemExit):
        guest.share(c, y, r)
    r.call = original
    assert rooms.one(c, "SELECT status FROM calls WHERE assignment_id=?", y) == (
        "reserved",
    )
    rooms.revoke(c, room["grant"])
    assert {d["assignment_id"] for d in guest.sync(c, r)} == {x, y}
    assert tool(url, token, "list_assignments").json() == []
    assert tool(url, token, "read_assignment", assignment_id=y).status_code == 410


def test_a_result_for_a_task_this_ledger_does_not_know_is_refused_and_the_rest_still_come(
    c, room, relay
):
    r, url, home = relay
    (a,) = ask(c, room)
    shared = guest.share(c, a, r)
    got = tool(url, shared["token"], "read_assignment", assignment_id=a).json()
    sent = tool(
        url,
        shared["token"],
        "post_result",
        assignment_id=a,
        result_id="r1",
        revision=got["revision"],
        grant_epoch=got["grant_epoch"],
        answer="초안입니다",
    )
    assert sent.json()["status"] == "stored"
    # The task leaves the ledger (another generation, a cascade) while its result waits on the relay.
    c.q("PRAGMA foreign_keys=OFF")
    c.q("DELETE FROM assignments WHERE id=?", a)
    out = guest.collect(c, r)
    assert [v["verdict"] for v in out] == ["refused:mismatch"]
    assert guest.collect(c, r) == [], "acknowledged: it is not offered again"
