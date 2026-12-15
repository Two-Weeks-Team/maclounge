"""Two rooms follow the same promise. Goals, approvals, app answers and grants must stay with their own room."""

import pytest
from cottage.core import Core, stamp
from lounge import rooms
from lounge.executor import tick
from lounge.graph.goals import advance, status
from lounge.role_router import route
from lounge.runner import handle, resolve, seed
from lounge.scenes import SCENES

KEY = "calendar:google:work:promise/slot1#calendar.ended"


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "lounge.db", request.param)
    seed(c)
    return c


@pytest.fixture
def team(c):
    ids = {a: rooms.identity(c, a, f"{a}-acct") for a in ("chatgpt", "claude", "muse")}
    a = rooms.room(c, "제안서", ids.values())
    b = rooms.room(c, "개인 비서", [ids["chatgpt"], ids["muse"]])
    rooms.grant(c, a, ids["chatgpt"], ["draft_context"], "draft")
    rooms.grant(c, a, ids["claude"], ["review_excerpt"], "review")
    rooms.grant(c, a, ids["muse"], ["due_at", "status"], "follow up")
    rooms.grant(c, b, ids["chatgpt"], ["draft_context"], "draft")
    return dict(ids=ids, a=a, b=b)


def request_of(c, event):
    return [
        r
        for r in c.trace(event)["approval_requests"]
        if not c.data("SELECT data FROM approval_decisions WHERE id=?", r["id"])
    ][0]


def files(c):
    return (
        sorted((c.home / "mock").glob("*.json")) if (c.home / "mock").exists() else []
    )


def finish_cards(c):
    return [
        f["body"]
        for f in c.next_bridge(0, 10000)
        if f["type"] == "card" and f["body"].get("id", "").startswith("goal-finish")
    ]


def test_the_rule_picks_chatgpt_by_default_and_never_falls_back():
    assert route() == (["chatgpt"], [])
    assert route(["claude"]) == (["claude"], [])
    assert route(team=True) == (["claude", "chatgpt"], [])
    # ChatGPT is away: the room waits for it, and nobody else answers in its place.
    assert route(connected=("claude", "muse")) == ([], ["chatgpt"])
    assert route(team=True, connected=("chatgpt",)) == (["chatgpt"], ["claude"])


def test_two_rooms_on_one_promise_share_one_approval_and_keep_their_own_goals(c, team):
    a = handle(c, SCENES["promise_17"], "replay")
    rooms.ask(c, team["a"], "m1", "제안서 회신 챙겨 줘", KEY, team=True)
    rooms.ask(c, team["b"], "m1", "이 약속 잊지 않게", KEY)
    advance(c)
    goals = {g["room"]: g for g in status(c)}
    assert set(goals) == {"personal", team["a"], team["b"]}
    assert all(g["waiting"] == ["decision"] for g in goals.values())
    # One request for the promise, whichever rooms follow it.
    (only,) = [
        r
        for r in c.trace(a["id"])["approval_requests"]
        if not c.data("SELECT data FROM approval_decisions WHERE id=?", r["id"])
    ]
    resolve(c, only, "approve")
    tick(c, stamp(seconds=11))
    advance(c)
    assert len(files(c)) == 1
    assert {g["room"]: g["outcome"] for g in status(c)} == {
        "personal": "done",
        team["a"]: "done",
        team["b"]: "done",
    }
    # The owner is told once. Each room keeps its own line.
    assert len(finish_cards(c)) == 1
    for room in (team["a"], team["b"]):
        lines = [m for m in rooms.messages(c, room) if m["author_id"] == "lounge"]
        assert [m["body"] for m in lines] == ["약속한 답장을 보냈어요"]
    # Repeating changes nothing.
    advance(c)
    assert len(finish_cards(c)) == 1 and len(files(c)) == 1
    assert len(rooms.messages(c, team["a"])) == 2


def test_each_app_sees_only_what_its_room_granted(c, team):
    handle(c, SCENES["promise_17"], "replay")
    ids = team["ids"]
    ask_a = rooms.ask(c, team["a"], "m1", "팀에 맡길게", KEY, team=True)
    by = {
        rooms.one(c, "SELECT recipient_id FROM assignments WHERE id=?", x)[0]: x
        for x in ask_a["assignments"]
    }
    assert set(by) == {ids["claude"], ids["chatgpt"]}
    assert set(rooms.project_for(c, ids["chatgpt"], by[ids["chatgpt"]])) == {
        "draft_context"
    }
    assert set(rooms.project_for(c, ids["claude"], by[ids["claude"]])) == {
        "review_excerpt"
    }
    # Nobody reads another app's task.
    assert rooms.project_for(c, ids["claude"], by[ids["chatgpt"]]) is None
    # Claude is not in room B, and Muse has no grant there: both wait instead of being handed anything.
    ask_b = rooms.ask(c, team["b"], "m1", "확인해 줘", KEY, mentions=["claude", "muse"])
    assert ask_b["assignments"] == [] and sorted(ask_b["waiting"]) == ["claude", "muse"]
    assert rooms.visible_fields(c, ids["muse"], team["b"]) == set()
    assert rooms.visible_fields(c, ids["muse"], team["a"]) == {"due_at", "status"}
    # A grant can never reach past the role.
    with pytest.raises(ValueError):
        rooms.grant(c, team["a"], ids["muse"], ["draft_context"], "peek")


def test_an_answer_counts_only_in_its_own_room_from_its_own_app(c, team):
    handle(c, SCENES["promise_17"], "replay")
    ids = team["ids"]
    (x,) = rooms.ask(c, team["a"], "m1", "초안 부탁", KEY)["assignments"]
    (y,) = rooms.ask(c, team["b"], "m1", "초안 부탁", KEY)["assignments"]
    with pytest.raises(ValueError, match="author"):
        rooms.post_result(c, x, "r1", ids["claude"], 1, "가짜 답", 1)
    assert rooms.post_result(c, x, "r1", ids["chatgpt"], 1, "A방 초안", 1) == "current"
    assert (
        rooms.post_result(c, x, "r1", ids["chatgpt"], 1, "A방 초안", 1) == "duplicate"
    )
    with pytest.raises(ValueError, match="conflict"):
        rooms.post_result(c, x, "r1", ids["chatgpt"], 1, "바꾼 답", 1)
    assert [r["answer"] for r in rooms.results(c, team["a"], KEY, 1)] == ["A방 초안"]
    assert rooms.results(c, team["b"], KEY, 1) == []
    assert rooms.post_result(c, y, "r1", ids["chatgpt"], 1, "B방 초안", 1) == "current"
    assert [r["answer"] for r in rooms.results(c, team["b"], KEY, 1)] == ["B방 초안"]


def test_a_correction_leaves_old_answers_out_of_the_new_revision(c, team):
    handle(c, SCENES["promise_17"], "replay")
    ids = team["ids"]
    (x,) = rooms.ask(c, team["a"], "m1", "초안 부탁", KEY)["assignments"]
    handle(c, SCENES["promise_18"], "replay")
    assert rooms.post_result(c, x, "r1", ids["chatgpt"], 1, "17일 초안", 2) == "stale"
    assert rooms.results(c, team["a"], KEY, 2) == []
    assert rooms.results(c, team["a"], KEY, 1) == []


def test_revoking_or_a_new_account_ends_what_an_app_may_see_or_send(c, team):
    handle(c, SCENES["promise_17"], "replay")
    ids = team["ids"]
    (x,) = rooms.ask(c, team["a"], "m1", "초안 부탁", KEY)["assignments"]
    (gid,) = rooms.one(c, "SELECT grant_id FROM assignments WHERE id=?", x)
    rooms.revoke(c, gid)
    assert rooms.project_for(c, ids["chatgpt"], x) is None
    with pytest.raises(ValueError, match="grant"):
        rooms.post_result(c, x, "r1", ids["chatgpt"], 1, "답", 1)
    assert c.q("SELECT count(*) FROM results") in ([(0,)], [[0]])
    # Room B's grant is untouched by room A's revocation, until ChatGPT signs in with another account.
    (y,) = rooms.ask(c, team["b"], "m1", "초안 부탁", KEY)["assignments"]
    assert rooms.project_for(c, ids["chatgpt"], y)
    assert rooms.identity(c, "chatgpt", "someone-else") == ids["chatgpt"]
    assert rooms.project_for(c, ids["chatgpt"], y) is None
    with pytest.raises(ValueError, match="grant"):
        rooms.post_result(c, y, "r1", ids["chatgpt"], 1, "답", 1)


def test_a_message_is_kept_once_and_a_changed_resend_is_refused(c, team):
    s1 = rooms.post(c, team["a"], "user", "m1", "안녕")
    assert rooms.post(c, team["a"], "user", "m1", "안녕") == s1
    with pytest.raises(ValueError, match="conflict"):
        rooms.post(c, team["a"], "user", "m1", "다른 말")
    assert rooms.post(c, team["a"], "user", "m2", "다음") == s1 + 1
    assert rooms.post(c, team["b"], "user", "m1", "B방 첫 말") == 1


def test_chatgpt_away_leaves_one_waiting_line_and_no_answer(c, team):
    handle(c, SCENES["promise_17"], "replay")
    out = rooms.ask(c, team["a"], "m1", "초안 부탁", KEY, connected=("claude", "muse"))
    assert out["assignments"] == [] and out["waiting"] == ["chatgpt"]
    again = rooms.ask(
        c, team["a"], "m1", "초안 부탁", KEY, connected=("claude", "muse")
    )
    assert again["seq"] == out["seq"]
    lines = [
        m["body"] for m in rooms.messages(c, team["a"]) if m["author_id"] == "lounge"
    ]
    assert lines == ["ChatGPT 연결을 기다리고 있어요"]
    assert c.q("SELECT count(*) FROM assignments") in ([(0,)], [[0]])
