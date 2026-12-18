"""Calls to the apps in a room. The local transport here is synthetic: it stands in for an app and proves nothing
about a real account. The handoff path is the one a person can use today."""

import pytest
from cottage.core import Core, stamp
from lounge import rooms
from lounge.adapters import AT_ONCE, PER_GOAL, RateLimited, Unavailable, probe
from lounge.adapters import handoff, local
from lounge.runner import handle, seed
from lounge.scenes import SCENES

KEY = "calendar:google:work:promise/slot1#calendar.ended"


class Synthetic:
    def __init__(self, caps=None, cost=0):
        self.caps = caps or {
            k: "verified" for k in ("read", "wake", "reply", "cancel", "query_result")
        }
        self.price = cost
        self.sent, self.replies, self.fail, self.cancelled = [], {}, None, []

    def capabilities(self):
        return self.caps

    def cost(self):
        return self.price

    def send(self, app, task):
        self.sent.append((app, task))
        if self.fail:
            raise self.fail
        return f"remote-{len(self.sent)}"

    def lookup(self, ref):
        self.looked = getattr(self, "looked", 0) + 1
        got = self.replies.get(ref)
        if isinstance(got, Exception):
            raise got
        return got

    def cancel(self, ref):
        self.cancelled.append(ref)
        return True


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "lounge.db", request.param)
    seed(c)
    handle(c, SCENES["promise_17"], "replay")
    return c


@pytest.fixture
def room(c):
    gpt = rooms.identity(c, "chatgpt", "gpt-acct")
    r = rooms.room(c, "제안서", [gpt])
    rooms.grant(c, r, gpt, ["draft_context"], "draft")
    return dict(id=r, gpt=gpt)


def answer_to(call, **reply):
    """What the synthetic app sends back: this task, from the app and account it went to."""
    return dict(
        assignment_id=call["assignment_id"], app="chatgpt", account="gpt-acct", **reply
    )


def task(c, room, n=1):
    return rooms.ask(c, room["id"], f"m{n}", f"초안 부탁 {n}", KEY)["assignments"][0]


def results(c):
    return c.q("SELECT count(*) FROM results")[0][0]


def test_no_transport_means_nothing_runs_on_its_own(c, room):
    assert set(probe(None).values()) == {"unsupported"}
    with pytest.raises(ValueError, match="unsupported"):
        local.dispatch(c, task(c, room), None)
    with pytest.raises(ValueError, match="cost"):
        local.dispatch(c, task(c, room, 2), Synthetic(cost=1))
    assert c.q("SELECT count(*) FROM calls")[0][0] == 0


def test_a_task_is_sent_once_and_only_with_its_granted_fields(c, room):
    t, x = Synthetic(), task(c, room)
    first = local.dispatch(c, x, t)
    again = local.dispatch(c, x, t)
    assert first == again and first["status"] == "sent" and len(t.sent) == 1
    app, sent = t.sent[0]
    assert app == "chatgpt" and set(sent["fields"]) == {"draft_context", "instruction"}


def test_a_lost_reply_is_looked_up_never_sent_again(c, room):
    t, x = Synthetic(), task(c, room)
    t.fail = TimeoutError()
    call = local.dispatch(c, x, t)
    assert call["status"] == "unknown" and len(t.sent) == 1
    # Without a reference there is nothing to ask about, and nothing is resent.
    assert local.status(c, call["id"], t)["status"] == "unknown" and len(t.sent) == 1


def test_rate_limited_waits_then_only_asks(c, room):
    t, x = Synthetic(), task(c, room)
    call = local.dispatch(c, x, t)
    t.replies[call["remote_ref"]] = RateLimited(stamp(seconds=90))
    assert local.status(c, call["id"], t)["status"] == "waiting"
    t.replies[call["remote_ref"]] = answer_to(
        call, result_id="r1", revision=1, answer="초안", room_id=room["id"]
    )
    # Before the time the app gave, it is not even asked.
    assert local.status(c, call["id"], t)["status"] == "waiting"
    assert (
        local.status(c, call["id"], t, now=stamp(seconds=120))["status"] == "answered"
    )
    assert len(t.sent) == 1 and results(c) == 1
    # The same answer arriving again is kept once.
    assert (
        local.status(c, call["id"], t, now=stamp(seconds=200))["status"] == "answered"
    )
    assert results(c) == 1


def test_an_ended_subscription_fails_without_another_app_or_a_charge(c, room):
    t, x = Synthetic(), task(c, room)
    t.fail = Unavailable("subscription")
    call = local.dispatch(c, x, t)
    assert call["status"] == "failed" and call["reason"] == "subscription"
    assert [a for a, _ in t.sent] == ["chatgpt"]


@pytest.mark.parametrize("case", ["other_room", "new_account", "revoked"])
def test_a_reply_from_the_wrong_place_or_after_consent_ended_stores_nothing(
    c, room, case
):
    t, x = Synthetic(), task(c, room)
    call = local.dispatch(c, x, t)
    reply = answer_to(
        call, result_id="r1", revision=1, answer="초안", room_id=room["id"]
    )
    if case == "other_room":
        reply["room_id"] = rooms.room(c, "엉뚱한 방", [room["gpt"]])
    elif case == "new_account":
        rooms.identity(c, "chatgpt", "someone-else")
    else:
        (gid,) = rooms.one(c, "SELECT grant_id FROM assignments WHERE id=?", x)
        rooms.revoke(c, gid)
    t.replies[call["remote_ref"]] = reply
    assert local.status(c, call["id"], t)["status"] == "failed"
    assert results(c) == 0


def test_the_budget_holds_six_calls_per_goal_and_two_at_a_time(c, room):
    t = Synthetic()
    calls = [local.dispatch(c, task(c, room, n), t) for n in range(AT_ONCE)]
    with pytest.raises(ValueError, match="busy"):
        local.dispatch(c, task(c, room, 9), t)
    for n, call in enumerate(calls):
        t.replies[call["remote_ref"]] = answer_to(
            call, result_id=f"r{n}", revision=1, answer="a", room_id=room["id"]
        )
        local.status(c, call["id"], t)
    for n in range(AT_ONCE, PER_GOAL):
        call = local.dispatch(c, task(c, room, 10 + n), t)
        t.replies[call["remote_ref"]] = answer_to(
            call, result_id=f"s{n}", revision=1, answer="a", room_id=room["id"]
        )
        local.status(c, call["id"], t)
    with pytest.raises(ValueError, match="budget"):
        local.dispatch(c, task(c, room, 99), t)
    assert len(t.sent) == PER_GOAL


def test_cancel_reads_cancelled_only_when_the_app_confirms(c, room):
    t = Synthetic(
        caps={"reply": "verified", "query_result": "verified", "cancel": "unsupported"}
    )
    x = task(c, room)
    call = local.cancel(c, local.dispatch(c, x, t)["id"], t)
    assert call["status"] == "sent" and call["reason"] == "withdrawn_here"
    # Stopped here: a late answer is not taken.
    t.replies[call["remote_ref"]] = answer_to(
        call, result_id="r1", revision=1, answer="늦은 답", room_id=room["id"]
    )
    assert local.status(c, call["id"], t)["status"] == "failed" and results(c) == 0
    t2 = Synthetic()
    y = task(c, room, 2)
    assert local.cancel(c, local.dispatch(c, y, t2)["id"], t2)["status"] == "cancelled"


def test_the_user_can_carry_a_task_and_its_answer_by_hand(c, room):
    x = task(c, room)
    out = handoff.export(c, x)
    assert (
        out["app"] == "chatgpt" and "draft_context" in out["text"] and x in out["text"]
    )
    assert "review_excerpt" not in out["text"] and "status" not in out["text"]
    assert handoff.export(c, x)["call"] == out["call"]
    assert handoff.paste(c, x, "금요일까지 보내겠습니다") == "current"
    assert handoff.paste(c, x, "금요일까지 보내겠습니다") == "duplicate"
    (r,) = rooms.results(c, room["id"], KEY, 1)
    assert r["via"] == "user_relay" and r["answer"] == "금요일까지 보내겠습니다"


def test_a_handoff_after_consent_ended_carries_nothing(c, room):
    x = task(c, room)
    handoff.export(c, x)
    (gid,) = rooms.one(c, "SELECT grant_id FROM assignments WHERE id=?", x)
    rooms.revoke(c, gid)
    with pytest.raises(ValueError, match="grant"):
        handoff.export(c, x)
    with pytest.raises(ValueError, match="grant"):
        handoff.paste(c, x, "철회 뒤 답")
    assert results(c) == 0


@pytest.mark.parametrize("case", ["corrected", "revoked"])
def test_a_task_that_went_stale_while_the_app_was_away_is_never_delivered(
    c, room, case
):
    x = task(c, room)
    # The app was away, so nothing was sent. Meanwhile the promise changed or consent ended.
    if case == "corrected":
        handle(c, SCENES["promise_18"], "replay")
    else:
        (gid,) = rooms.one(c, "SELECT grant_id FROM assignments WHERE id=?", x)
        rooms.revoke(c, gid)
    t = Synthetic()
    with pytest.raises(ValueError, match="grant"):
        local.dispatch(c, x, t)
    with pytest.raises(ValueError, match="grant"):
        handoff.export(c, x)
    assert t.sent == [] and c.q("SELECT count(*) FROM calls")[0][0] == 0
    if case == "corrected":
        # Asking again after the app is back makes a task for the revision the ledger holds now.
        y = rooms.ask(c, room["id"], "m2", "다시 부탁", KEY)["assignments"][0]
        local.dispatch(c, y, t)
        assert [task["revision"] for _, task in t.sent] == [2]


def test_a_name_that_is_not_an_app_is_refused_before_anything_is_kept(c, room):
    import pytest as _p

    with _p.raises(ValueError, match="mention"):
        rooms.ask(c, room["id"], "m1", "확인해 줘", KEY, mentions=["claude_typo"])
    assert rooms.messages(c, room["id"]) == []
    assert c.q("SELECT count(*) FROM assignments")[0][0] == 0


@pytest.mark.parametrize("wrong", ["assignment_id", "app", "account"])
def test_a_reply_for_another_task_or_from_another_principal_is_not_stored(
    c, room, wrong
):
    t, x = Synthetic(), task(c, room)
    call = local.dispatch(c, x, t)
    reply = answer_to(
        call, result_id="r1", revision=1, answer="다른 답", room_id=room["id"]
    )
    reply[wrong] = "someone-else"
    t.replies[call["remote_ref"]] = reply
    got = local.status(c, call["id"], t)
    assert got["status"] == "failed" and got["reason"] == "refused:mismatch"
    assert results(c) == 0


@pytest.mark.parametrize("change", ["unsupported", "paid"])
def test_a_lookup_is_never_made_once_the_app_stops_offering_it_free(c, room, change):
    t, x = Synthetic(), task(c, room)
    call = local.dispatch(c, x, t)
    t.replies[call["remote_ref"]] = answer_to(
        call, result_id="r1", revision=1, answer="a", room_id=room["id"]
    )
    if change == "unsupported":
        t.caps = dict(t.caps, query_result="unsupported")
    else:
        t.price = 1
    got = local.status(c, call["id"], t)
    assert got["status"] == "sent" and got["reason"] == "lookup_unsupported"
    assert getattr(t, "looked", 0) == 0 and results(c) == 0
    if change == "paid":
        # A paid cancel is not made either. The task is withdrawn here and the call stays as the app last said.
        assert local.cancel(c, call["id"], t)["status"] == "sent"
        assert t.cancelled == []


def test_the_users_own_words_go_with_the_task_and_nothing_outside_the_grant(c, room):
    rooms.ask(c, room["id"], "m1", "먼저 써 줘", KEY)
    x = rooms.ask(c, room["id"], "m2", "영문으로 3줄만", KEY)["assignments"][0]
    text = handoff.export(c, x)["text"]
    assert "Request: 영문으로 3줄만" in text and "먼저 써 줘" not in text
    t = Synthetic()
    y = rooms.ask(c, room["id"], "m3", "존댓말로", KEY)["assignments"][0]
    local.dispatch(c, y, t)
    ((_, sent),) = t.sent
    assert sent["fields"] == {
        "draft_context": sent["fields"]["draft_context"],
        "instruction": "존댓말로",
    }


def test_the_user_stops_old_handoffs_to_move_on_to_the_new_revision(c, room):
    old = [task(c, room, n) for n in (1, 2)]
    for x in old:
        handoff.export(c, x)
    handle(c, SCENES["promise_18"], "replay")
    new = task(c, room, 3)
    with pytest.raises(ValueError, match="busy"):
        handoff.export(c, new)
    for x in old:
        assert handoff.stop(c, x)["status"] == "cancelled"
    assert handoff.export(c, new)["app"] == "chatgpt"
    # A stopped task takes no answer, so nothing from the old revision runs twice.
    with pytest.raises(ValueError, match="grant"):
        handoff.paste(c, old[0], "늦은 답")
    assert results(c) == 0


def test_a_task_sent_to_the_app_is_never_carried_by_hand_and_the_reverse(c, room):
    t, x = Synthetic(), task(c, room)
    call = local.dispatch(c, x, t)
    for step in (
        handoff.export,
        handoff.stop,
        lambda c, x: handoff.paste(c, x, "손으로 붙인 답"),
    ):
        with pytest.raises(ValueError, match="local"):
            step(c, x)
    assert local.status(c, call["id"], t)["status"] == "sent" and results(c) == 0
    assert t.cancelled == []
    y = task(c, room, 2)
    handoff.export(c, y)
    with pytest.raises(ValueError, match="handoff"):
        local.dispatch(c, y, t)
    assert len(t.sent) == 1


def test_a_reply_without_its_room_is_not_stored(c, room):
    t, x = Synthetic(), task(c, room)
    call = local.dispatch(c, x, t)
    reply = answer_to(call, result_id="r1", revision=1, answer="방 없는 답")
    t.replies[call["remote_ref"]] = reply
    assert local.status(c, call["id"], t)["reason"] == "refused:mismatch"
    assert results(c) == 0


def test_a_send_turned_away_goes_again_once_its_wait_is_over(c, room):
    t, x = Synthetic(), task(c, room)
    t.fail = RateLimited(stamp(seconds=90))
    call = local.dispatch(c, x, t)
    assert (
        call["status"] == "waiting" and call["remote_ref"] is None and len(t.sent) == 1
    )
    t.fail = None
    # Before the time the app gave, nothing goes; asking to dispatch again does not send either.
    assert local.status(c, call["id"], t)["status"] == "waiting"
    assert local.dispatch(c, x, t)["status"] == "waiting" and len(t.sent) == 1
    again = local.status(c, call["id"], t, now=stamp(seconds=120))
    assert again["status"] == "sent" and again["remote_ref"] and len(t.sent) == 2
    t.replies[again["remote_ref"]] = answer_to(
        call, result_id="r1", revision=1, answer="초안", room_id=room["id"]
    )
    assert local.status(c, call["id"], t)["status"] == "answered"
    assert (
        local.status(c, call["id"], t, now=stamp(seconds=300))["status"] == "answered"
    )
    assert len(t.sent) == 2 and results(c) == 1


@pytest.mark.parametrize("change", ["revoke", "withdraw", "correct", "expire"])
def test_a_turned_away_task_is_not_sent_again_once_it_may_no_longer_go(c, room, change):
    t, x = Synthetic(), task(c, room)
    t.fail = RateLimited(stamp(seconds=90))
    call = local.dispatch(c, x, t)
    t.fail = None
    if change == "revoke":
        rooms.revoke(c, c.q("SELECT id FROM grants")[0][0])
    elif change == "withdraw":
        rooms.withdraw(c, x)
    elif change == "correct":
        handle(c, SCENES["promise_18"], "replay")
    else:
        c.q("UPDATE assignments SET expires_at=? WHERE id=?", stamp(seconds=-1), x)
    ended = local.status(c, call["id"], t, now=stamp(seconds=120))
    assert ended["status"] == "cancelled" and ended["retry_after"] is None
    assert (
        local.status(c, call["id"], t, now=stamp(seconds=300))["status"] == "cancelled"
    )
    assert len(t.sent) == 1 and results(c) == 0


def test_a_retry_goes_once_even_when_asked_again_while_it_is_leaving(c, room, tmp_path):
    other = Core(tmp_path / "lounge.db", c.backend)

    class Busy(Synthetic):
        def send(self, app, task):
            if len(self.sent) == 1:
                # Another caller looks at the call while this send is still out.
                self.nested = local.status(
                    other, call["id"], self, now=stamp(seconds=120)
                )
            return super().send(app, task)

    t, x = Busy(), task(c, room)
    t.fail = RateLimited(stamp(seconds=90))
    call = local.dispatch(c, x, t)
    t.fail = None
    done = local.status(c, call["id"], t, now=stamp(seconds=120))
    assert (
        t.nested["status"] == "unknown"
        and done["status"] == "sent"
        and len(t.sent) == 2
    )


def test_a_retry_whose_answer_is_lost_is_never_sent_a_third_time(c, room):
    t, x = Synthetic(), task(c, room)
    t.fail = RateLimited(stamp(seconds=90))
    call = local.dispatch(c, x, t)
    t.fail = TimeoutError()
    lost = local.status(c, call["id"], t, now=stamp(seconds=120))
    t.fail = None
    assert lost["status"] == "unknown" and lost["remote_ref"] is None
    assert local.status(c, call["id"], t, now=stamp(seconds=600))["status"] == "unknown"
    assert len(t.sent) == 2
