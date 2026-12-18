"""Two rooms follow the same promise. Goals, approvals, app answers and grants must stay with their own room."""

import copy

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
    rooms.grant(c, a, ids["muse"], ["due_at", "status"], "follow_up")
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
        assert [m["body"] for m in lines] == ["Simulation complete. No email was sent."]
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
    # Each app gets its granted field and the user's own words, nothing more.
    assert set(rooms.project_for(c, ids["chatgpt"], by[ids["chatgpt"]])) == {
        "draft_context",
        "instruction",
    }
    assert set(rooms.project_for(c, ids["claude"], by[ids["claude"]])) == {
        "review_excerpt",
        "instruction",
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
        rooms.grant(c, team["a"], ids["muse"], ["draft_context"], "follow_up")


def test_an_answer_counts_only_in_its_own_room_from_its_own_app(c, team):
    handle(c, SCENES["promise_17"], "replay")
    ids = team["ids"]
    (x,) = rooms.ask(c, team["a"], "m1", "초안 부탁", KEY)["assignments"]
    (y,) = rooms.ask(c, team["b"], "m1", "초안 부탁", KEY)["assignments"]
    with pytest.raises(ValueError, match="author"):
        rooms.post_result(c, x, "r1", ids["claude"], 1, "가짜 답")
    assert rooms.post_result(c, x, "r1", ids["chatgpt"], 1, "A방 초안") == "current"
    assert rooms.post_result(c, x, "r1", ids["chatgpt"], 1, "A방 초안") == "duplicate"
    with pytest.raises(ValueError, match="conflict"):
        rooms.post_result(c, x, "r1", ids["chatgpt"], 1, "바꾼 답")
    assert [r["answer"] for r in rooms.results(c, team["a"], KEY, 1)] == ["A방 초안"]
    assert rooms.results(c, team["b"], KEY, 1) == []
    assert rooms.post_result(c, y, "r1", ids["chatgpt"], 1, "B방 초안") == "current"
    assert [r["answer"] for r in rooms.results(c, team["b"], KEY, 1)] == ["B방 초안"]


def test_a_correction_leaves_old_answers_out_of_the_new_revision(c, team):
    handle(c, SCENES["promise_17"], "replay")
    ids = team["ids"]
    (x,) = rooms.ask(c, team["a"], "m1", "초안 부탁", KEY)["assignments"]
    handle(c, SCENES["promise_18"], "replay")
    assert rooms.post_result(c, x, "r1", ids["chatgpt"], 1, "17일 초안") == "stale"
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
        rooms.post_result(c, x, "r1", ids["chatgpt"], 1, "답")
    assert c.q("SELECT count(*) FROM results") in ([(0,)], [[0]])
    # Room B's grant is untouched by room A's revocation, until ChatGPT signs in with another account.
    (y,) = rooms.ask(c, team["b"], "m1", "초안 부탁", KEY)["assignments"]
    assert rooms.project_for(c, ids["chatgpt"], y)
    assert rooms.identity(c, "chatgpt", "someone-else") == ids["chatgpt"]
    assert rooms.project_for(c, ids["chatgpt"], y) is None
    with pytest.raises(ValueError, match="grant"):
        rooms.post_result(c, y, "r1", ids["chatgpt"], 1, "답")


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
    assert lines == ["Waiting for ChatGPT to connect"]
    assert c.q("SELECT count(*) FROM assignments") in ([(0,)], [[0]])


def test_asking_again_keeps_one_task_per_app_and_a_changed_resend_is_refused(c, team):
    handle(c, SCENES["promise_17"], "replay")
    first = rooms.ask(c, team["a"], "m1", "팀에 맡길게", KEY, team=True)
    again = rooms.ask(c, team["a"], "m1", "팀에 맡길게", KEY, team=True)
    assert again == first and len(first["assignments"]) == 2
    assert c.q("SELECT count(*) FROM assignments") in ([(2,)], [[2]])
    # The same message ID cannot be turned into a request to other apps or about another promise.
    with pytest.raises(ValueError, match="conflict"):
        rooms.ask(c, team["a"], "m1", "팀에 맡길게", KEY, mentions=["muse"])
    with pytest.raises(ValueError, match="conflict"):
        rooms.ask(c, team["a"], "m1", "팀에 맡길게", "mail:gmail:work:other", team=True)
    assert c.q("SELECT count(*) FROM assignments") in ([(2,)], [[2]])


def test_a_task_is_made_only_for_the_purpose_the_grant_names(c, team):
    handle(c, SCENES["promise_17"], "replay")
    ids = team["ids"]
    with pytest.raises(ValueError, match="no grant"):
        rooms.assign(
            c, team["a"], ids["chatgpt"], KEY, 1, "publish", {"draft_context": "x"}
        )
    with pytest.raises(ValueError, match="purpose"):
        rooms.grant(c, team["a"], ids["chatgpt"], ["draft_context"], "publish")
    assert rooms.assign(
        c, team["a"], ids["chatgpt"], KEY, 1, "draft", {"draft_context": "x"}
    )


def test_an_expired_task_shows_nothing_and_takes_no_answer(c, team):
    handle(c, SCENES["promise_17"], "replay")
    ids = team["ids"]
    x = rooms.assign(
        c, team["a"], ids["chatgpt"], KEY, 1, "draft", {"draft_context": "x"}, hours=-1
    )
    assert rooms.project_for(c, ids["chatgpt"], x) is None
    with pytest.raises(ValueError, match="grant"):
        rooms.post_result(c, x, "late", ids["chatgpt"], 1, "늦은 답")
    # A task never outlives the grant it was made under.
    y = rooms.assign(
        c, team["a"], ids["chatgpt"], KEY, 1, "draft", {"draft_context": "x"}, hours=999
    )
    (until,) = rooms.one(
        c,
        "SELECT until FROM grants WHERE id=(SELECT grant_id FROM assignments WHERE id=?)",
        y,
    )
    assert rooms.one(c, "SELECT expires_at FROM assignments WHERE id=?", y) == (until,)


def test_which_revision_is_current_comes_from_the_ledger(c, team):
    handle(c, SCENES["promise_17"], "replay")
    ids = team["ids"]
    (x,) = rooms.ask(c, team["a"], "m1", "초안 부탁", KEY)["assignments"]
    handle(c, SCENES["promise_18"], "replay")
    # The app still believes revision 1 is current. The ledger holds 2, so the answer stays out.
    assert rooms.post_result(c, x, "r1", ids["chatgpt"], 1, "17일 초안") == "stale"
    (y,) = rooms.ask(c, team["a"], "m2", "다시 부탁", KEY)["assignments"]
    assert rooms.post_result(c, y, "r1", ids["chatgpt"], 2, "18일 초안") == "current"
    assert [r["answer"] for r in rooms.results(c, team["a"], KEY, 2)] == ["18일 초안"]


def test_a_share_that_ran_out_says_so_and_comes_back_when_renewed(c, team):
    handle(c, SCENES["promise_17"], "replay")
    c.q("UPDATE grants SET until=? WHERE room_id=?", stamp(hours=-1), team["a"])
    out = rooms.ask(c, team["a"], "m1", "초안 부탁", KEY, mentions=["chatgpt"])
    assert out["assignments"] == [] and out["ended"] == ["chatgpt"]
    (line,) = [
        m["body"] for m in rooms.messages(c, team["a"]) if m["author_id"] == "lounge"
    ]
    assert "Sharing with" in line and "renew" in line
    renewed = rooms.renew(c, team["a"])
    assert len(renewed) == 3
    assert rooms.renew(c, team["a"]) == [], "nothing to renew while shares hold"
    assert (
        len(
            rooms.ask(c, team["a"], "m2", "초안 부탁", KEY, mentions=["chatgpt"])[
                "assignments"
            ]
        )
        == 1
    )


def test_a_revoked_share_is_never_renewed(c, team):
    (gid,) = c.q(
        "SELECT id FROM grants WHERE room_id=? AND identity_id=?",
        team["a"],
        team["ids"]["claude"],
    )[0]
    rooms.revoke(c, gid)
    c.q("UPDATE grants SET until=? WHERE room_id=?", stamp(hours=-1), team["a"])
    assert len(rooms.renew(c, team["a"])) == 2
    assert not rooms.visible_fields(c, team["ids"]["claude"], team["a"])


def conflict_lines(c, room):
    return [
        m["body"]
        for m in rooms.messages(c, room)
        if m["author_id"] == "lounge" and "disagree on" in m["body"]
    ]


def test_conflict_asks_once(c, team):
    """Claude, ChatGPT and Muse answer about different revisions and values. An answer on the older revision does not
    count; values the current record settles ask nothing; values it cannot settle ask one neutral question in this room
    only, however many answers and resends follow. Nothing runs before the person settles it."""
    handle(c, SCENES["promise_17"], "replay")
    handle(c, SCENES["promise_18"], "replay")
    ids = team["ids"]
    rev = rooms.ledger_revision(c, team["a"], KEY)
    assert rev == 2
    out = rooms.ask(
        c,
        team["a"],
        "m1",
        "다들 확인해 줘",
        KEY,
        mentions=["chatgpt", "claude", "muse"],
    )
    by = {
        rooms.one(c, "SELECT recipient_id FROM assignments WHERE id=?", x)[0]: x
        for x in out["assignments"]
    }
    assert set(by) == set(ids.values())
    # ChatGPT cites the first revision: kept apart as stale, it is no side of a disagreement.
    assert (
        rooms.post_result(
            c, by[ids["chatgpt"]], "r1", ids["chatgpt"], 1, "마감은 12월 17일입니다"
        )
        == "stale"
    )
    # Claude and Muse disagree on the date; the current record says the 18th, which settles it.
    rooms.post_result(
        c, by[ids["claude"]], "r1", ids["claude"], rev, "마감은 12월 18일입니다"
    )
    rooms.post_result(
        c, by[ids["muse"]], "r1", ids["muse"], rev, "마감은 12월 19일로 보입니다"
    )
    assert conflict_lines(c, team["a"]) == []
    # An amount nobody's record states: one question.
    rooms.post_result(
        c, by[ids["claude"]], "r2", ids["claude"], rev, "견적은 900만원입니다"
    )
    rooms.post_result(
        c, by[ids["muse"]], "r2", ids["muse"], rev, "견적은 1,000만원입니다"
    )
    assert conflict_lines(c, team["a"]) == [
        "The apps disagree on the amount (KRW 10,000,000, KRW 9,000,000). Check the original."
    ]
    # Resent, and a third value: still one question.
    assert (
        rooms.post_result(
            c, by[ids["muse"]], "r2", ids["muse"], rev, "견적은 1,000만원입니다"
        )
        == "duplicate"
    )
    rooms.post_result(
        c, by[ids["muse"]], "r3", ids["muse"], rev, "견적은 950만원일 수도 있어요"
    )
    assert len(conflict_lines(c, team["a"])) == 1
    # The other room following the same promise hears nothing of it, and nothing ran.
    assert conflict_lines(c, team["b"]) == []
    assert not any("900만원" in m["body"] for m in rooms.messages(c, team["b"]))
    assert c.q("SELECT count(*) FROM receipts") in ([(0,)], [[0]])


@pytest.mark.parametrize(
    "claude,muse,asked",
    [
        ("회의는 10:00입니다", "회의는 11:00입니다", 1),
        ("회의는 10시 반입니다", "회의는 10:30입니다", 0),
        ("회의는 오전 3시입니다", "회의는 오후 3시입니다", 1),
        ("회의는 오후 3시입니다", "회의는 15:00입니다", 0),
        ("마감은 2026년 2월 9일입니다", "마감은 2027년 2월 9일입니다", 1),
        ("계약금은 100만원이고 잔금은 900만원입니다", None, 0),
        (
            "계약금은 100만원이고 잔금은 900만원입니다",
            "계약금은 100만원이고 잔금은 900만원입니다",
            0,
        ),
        ("계약금은 100만원입니다", "잔금은 900만원입니다", 0),
        ("견적은 900만원입니다", "견적은 800만원입니다", 1),
        ("견적은 900만원입니다", "견적은 9,000,000원입니다", 0),
    ],
)
def test_only_two_apps_saying_different_things_about_one_issue_ask(
    c, team, claude, muse, asked
):
    """One app naming two things is no disagreement, nor are equal values written differently. A time keeps its
    morning or afternoon, a date its year."""
    handle(c, SCENES["promise_17"], "replay")
    ids = team["ids"]
    rev = rooms.ledger_revision(c, team["a"], KEY)
    out = rooms.ask(
        c,
        team["a"],
        "m1",
        "다들 확인해 줘",
        KEY,
        mentions=["chatgpt", "claude", "muse"],
    )
    by = {
        rooms.one(c, "SELECT recipient_id FROM assignments WHERE id=?", x)[0]: x
        for x in out["assignments"]
    }
    for app, text in (("claude", claude), ("muse", muse)):
        if text is not None:
            assert (
                rooms.post_result(c, by[ids[app]], "r1", ids[app], rev, text)
                == "current"
            )
            assert (
                rooms.post_result(c, by[ids[app]], "r1", ids[app], rev, text)
                == "duplicate"
            )
    assert len(conflict_lines(c, team["a"])) == asked
    assert conflict_lines(c, team["b"]) == []


@pytest.mark.parametrize(
    "source,answers,asked",
    [
        # The record says the deposit is 100: the deposit answers are settled by it.
        (
            "계약금은 100만원입니다.",
            ["계약금은 100만원입니다", "계약금은 200만원입니다"],
            0,
        ),
        (
            "계약금은 100만원입니다.",
            [
                "계약금은 100만원입니다",
                "계약금은 200만원입니다",
                "계약금은 300만원입니다",
            ],
            0,
        ),
        # A value the record gives for the deposit settles nothing about the balance.
        (
            "계약금은 100만원입니다.",
            ["잔금은 100만원입니다", "잔금은 200만원입니다"],
            1,
        ),
        (
            "",
            [
                "계약금은 100만원이고 잔금은 900만원입니다",
                "계약금은 200만원이고 잔금은 800만원입니다",
            ],
            2,
        ),
        (
            "",
            [
                "계약금은 100만원입니다",
                "계약금은 200만원입니다",
                "계약금은 300만원입니다",
            ],
            1,
        ),
        # The record's 17th is its delivery deadline: it settles the deadline, not a payment date.
        ("", ["제안서 마감은 12월 17일입니다", "제안서 마감은 12월 18일입니다"], 0),
        ("", ["입금일은 12월 17일입니다", "입금일은 12월 18일입니다"], 1),
    ],
)
def test_every_answer_on_an_issue_is_weighed_with_the_record(
    c, team, source, answers, asked
):
    scene = copy.deepcopy(SCENES["promise_17"])
    if source:
        scene["payload"]["read_mail"] += " " + source
    c.ingest(scene)
    ids = team["ids"]
    rev = rooms.ledger_revision(c, team["a"], KEY)
    out = rooms.ask(
        c,
        team["a"],
        "m1",
        "다들 확인해 줘",
        KEY,
        mentions=["chatgpt", "claude", "muse"],
    )
    by = {
        rooms.one(c, "SELECT recipient_id FROM assignments WHERE id=?", x)[0]: x
        for x in out["assignments"]
    }
    for app, text in zip(("claude", "muse", "chatgpt"), answers):
        assert (
            rooms.post_result(c, by[ids[app]], "r1", ids[app], rev, text) == "current"
        )
    assert len(conflict_lines(c, team["a"])) == asked
    assert conflict_lines(c, team["b"]) == []


@pytest.mark.parametrize(
    ("kind", "value", "shown"),
    [
        ("date", (None, 12, 27), "Dec 27"),
        ("date", (2027, 2, 9), "Feb 9, 2027"),
        ("money", ("KRW", 9000000), "KRW 9,000,000"),
        ("money", ("USD", 1000), "USD 1,000"),
        ("time", (9, 5), "9:05"),
    ],
)
def test_disagreement_display_uses_english_units(kind, value, shown):
    assert rooms.said(kind, value) == shown
