"""Notification plan H: two people's rules on the same events, a preview that changes nothing, approval against the
version it was made from, concurrent edits refused, restore giving the same outcomes, rejected proposals never applied,
and measures with an unmeasured zero denominator."""

from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

import pytest
from cottage.core import Core, canonical, stamp
from fastapi.testclient import TestClient
from lounge import notify_policy as policy
from lounge.runner import seed


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "db", request.param)
    seed(c)
    return c


def event(c, id, hours_ago, subject, *, now=None, **payload):
    """One past event relative to the fixture clock."""
    e = dict(
        id=id,
        kind="mail.received",
        ts=stamp(now, hours=-hours_ago),
        subject=subject,
        payload=dict(text=subject, **payload),
    )
    c.q(
        "INSERT INTO events(id,dedupe_key,data,processed) VALUES(?,?,?,1)",
        id,
        id,
        canonical(e),
    )
    return e


@pytest.fixture
def week(c, request):
    """Twelve events over two days: ordinary mail, some at night, and one customer promise due soon."""
    # Keep the week inside the rolling history, with a fixed Seoul time for the
    # promise. At 23:03 the 23:59 notification would beat a one-hour deadline.
    hour, minute = getattr(request, "param", (22, 3))
    day = datetime.now(ZoneInfo("Asia/Seoul")) - timedelta(days=2)
    promise = day.replace(hour=hour, minute=minute, second=0, microsecond=0)
    now = promise + timedelta(hours=5)
    out = [event(c, f"n{i}", 2 + i * 3, f"공지 {i}", now=now) for i in range(10)]
    out.append(event(c, "late", 20, "야간 공지", now=now))
    out.append(
        event(
            c,
            "promise",
            5,
            "고객사에 제안서를 18일까지 전달하기로 약속했습니다",
            now=now,
            due_at=stamp(promise, hours=1),
        )
    )
    for id, value in [
        ("n0", "needed"),
        ("n1", "unnecessary"),
        ("n2", "fatigue"),
        ("promise", "needed"),
    ]:
        policy.label(c, "민지", id, value)
    policy.label(c, "도윤", "n0", "needed")
    return out


def table(c):
    """Every row of the tables a preview could touch, as text."""
    return {
        t: c.q(f"SELECT * FROM {t} ORDER BY rowid")
        for t in ("events", "store_items", "signals", "verdicts", "bridge_queue")
    }


def test_two_people_keep_different_rules_and_see_their_own_difference(c, week):
    a = policy.save(c, "민지", dict(max_per_day=2, timezone="Asia/Seoul"), 0)
    b = policy.save(
        c,
        "도윤",
        dict(max_per_day=20, quiet=["00:00", "00:00"], timezone="America/New_York"),
        0,
    )
    assert (a["version"], b["version"]) == (1, 1)
    assert policy.current(c, "민지")["policy"]["max_per_day"] == 2
    assert policy.current(c, "도윤")["policy"]["timezone"] == "America/New_York"
    proposed = dict(max_per_day=1, min_gap_minutes=120)
    pa, pb = policy.preview(c, "민지", proposed), policy.preview(c, "도윤", proposed)
    assert pa["kind"] == pb["kind"] == "expected"
    assert pa["changed"] != pb["changed"]
    # The promise still goes out at once under both rules; the important exception holds.
    for p in (pa, pb):
        assert p["important_lost"] == []
        assert p["after"]["interventions"] <= p["before"]["interventions"]
    # Doyun labelled one notification only: fatigue and unnecessary are judged on that, and Minji's labels stay hers.
    assert len(policy.history(c, "민지")[1]) == 4 and policy.history(c, "도윤")[1] == {
        "n0": "needed"
    }
    assert pb["before"]["judged"] <= 1


def test_preview_and_proposal_change_nothing_before_approval(c, week):
    policy.save(c, "민지", dict(max_per_day=5), 0)
    before = table(c)
    view = policy.preview(c, "민지", dict(max_per_day=1))
    assert table(c) == before and view["base_version"] == 1
    p = policy.propose(c, "민지", dict(max_per_day=1), "알림이 많아요")
    assert policy.current(c, "민지")["version"] == 1 and p["status"] == "pending"
    after = policy.decide(c, p["id"], "approve")
    assert (
        after["status"] == "approved"
        and policy.current(c, "민지")["policy"]["max_per_day"] == 1
    )


def test_two_devices_editing_the_same_version_one_is_refused(c, week):
    policy.save(c, "민지", dict(max_per_day=5), 0)
    policy.save(c, "민지", dict(max_per_day=3), 1)
    with pytest.raises(policy.Stale):
        policy.save(c, "민지", dict(max_per_day=9), 1)
    assert policy.current(c, "민지")["policy"]["max_per_day"] == 3
    # A proposal made from version 1 is refused once version 2 exists, and is never applied later.
    p = dict(policy.propose(c, "민지", dict(max_per_day=1)), base_version=1)
    policy.put_proposal(c, p)
    with pytest.raises(policy.Stale):
        policy.decide(c, p["id"], "approve")
    assert policy.current(c, "민지")["version"] == 2
    assert [x["status"] for x in policy.proposals(c, "민지")] == ["stale"]


def test_restore_gives_the_same_outcomes_on_the_same_events(c, week):
    one = policy.save(c, "민지", dict(max_per_day=2, min_gap_minutes=30), 0)
    policy.save(c, "민지", dict(max_per_day=9, quiet=["23:00", "07:00"]), 1)
    back = policy.restore(c, "민지", 1, 2)
    assert back["version"] == 3 and back["hash"] == one["hash"]
    assert policy.outcomes(back["policy"], week) == policy.outcomes(one["policy"], week)


def test_a_rejected_proposal_is_never_applied_and_is_shown_next_time(c, week):
    p = policy.propose(c, "민지", dict(max_per_day=1), "주말엔 하나만")
    policy.decide(c, p["id"], "reject", "너무 적어요")
    assert policy.current(c, "민지")["version"] == 0
    with pytest.raises(ValueError):
        policy.decide(c, p["id"], "approve")
    assert policy.current(c, "민지")["version"] == 0
    view = policy.preview(c, "민지", dict(max_per_day=2))
    assert view["rejected_before"] == [dict(id=p["id"], reason="너무 적어요")]


@pytest.mark.parametrize("week", [(22, 3), (0, 3)], indirect=True)
def test_a_change_that_would_tell_a_promise_after_its_deadline_is_blocked(c, week):
    p = policy.propose(
        c, "민지", dict(important_override=False, quiet=["00:00", "23:59"])
    )
    assert p["preview"]["important_lost"] == ["promise"]
    assert policy.decide(c, p["id"], "approve")["status"] == "blocked"
    assert policy.current(c, "민지")["version"] == 0


@pytest.mark.parametrize("week", [(22, 59), (23, 3)], indirect=True)
def test_a_change_that_waits_until_or_before_the_deadline_is_allowed(c, week):
    p = policy.propose(
        c, "민지", dict(important_override=False, quiet=["00:00", "23:59"])
    )
    assert (
        dict(event_id="promise", before="tell", after="wait") in p["preview"]["changed"]
    )
    assert p["preview"]["important_lost"] == []
    assert policy.decide(c, p["id"], "approve")["status"] == "approved"
    assert policy.current(c, "민지")["version"] == 1


def test_measures_put_a_zero_denominator_down_as_unmeasured(c, week):
    m = policy.preview(c, "새사람", dict(max_per_day=1))
    assert m["before"]["fatigue"] is None and m["before"]["unnecessary"] is None
    assert m["before"]["interventions"] > 0 and m["before"]["per_day"] is not None
    empty = policy.metrics([], [], {})
    assert empty == dict(
        interventions=0,
        per_day=None,
        fatigue=None,
        missed_before_due=None,
        unnecessary=None,
        judged=0,
        days=0,
    )


def test_observed_after_approval_is_kept_apart_from_the_expected(c, week):
    p = policy.propose(c, "민지", dict(max_per_day=1))
    v = policy.decide(c, p["id"], "approve")["version"]
    for e in week[:4]:
        policy.apply(c, "민지", e)
    seen = policy.observed(c, "민지", v)
    assert seen["kind"] == "observed" and seen["version"] == v
    assert seen["per_day"] is not None and seen["per_day"] <= 1


@pytest.mark.parametrize(
    "bad",
    [
        dict(timezone="Mars/Base"),
        dict(quiet=["25:00", "07:00"]),
        dict(max_per_day=1.5),
        dict(max_per_day=True),
        dict(important_override="yes"),
        dict(other=1),
    ],
)
def test_a_rule_that_is_not_one_is_refused(c, bad):
    with pytest.raises(ValueError):
        policy.save(c, "민지", bad, 0)
    assert policy.current(c, "민지")["version"] == 0


def test_rules_by_the_persons_own_clock(c):
    """The same instant is night in Seoul and morning in New York: only Seoul's rule waits."""
    e = dict(id="x", ts="2026-12-17T14:30:00Z", payload={})
    seoul = policy.outcomes(dict(timezone="Asia/Seoul"), [e])[0]
    ny = policy.outcomes(dict(timezone="America/New_York"), [e])[0]
    assert (seoul["outcome"], ny["outcome"]) == ("wait", "tell")
    assert seoul["notify_at"] == "2026-12-17T23:00:00Z"


def test_api_saves_previews_restores_and_refuses_a_stale_edit(c, week, tmp_path):
    from lounge.server import app_for

    api = TestClient(app_for(c))
    api.headers["Authorization"] = "Bearer " + (tmp_path / "token").read_text()
    r = api.put(
        "/people/민지/policy", json=dict(policy=dict(max_per_day=3), base_version=0)
    )
    assert r.json()["version"] == 1
    assert (
        api.put(
            "/people/민지/policy", json=dict(policy=dict(max_per_day=4), base_version=0)
        ).status_code
        == 409
    )
    view = api.post(
        "/people/민지/policy/preview", json=dict(policy=dict(max_per_day=1))
    ).json()
    assert view["base_version"] == 1 and view["kind"] == "expected"
    p = api.post(
        "/people/민지/policy/proposals", json=dict(policy=dict(max_per_day=1))
    ).json()
    assert (
        api.post(
            f"/policy-proposals/{p['id']}/decision", json=dict(decision="approve")
        ).json()["status"]
        == "approved"
    )
    back = api.post(
        "/people/민지/policy/restore", json=dict(to_version=1, base_version=2)
    ).json()
    assert (
        back["version"] == 3
        and back["policy"] == policy.versions(c, "민지")[0]["policy"]
    )
    assert [
        v["version"] for v in api.get("/people/민지/policy").json()["versions"]
    ] == [1, 2, 3]


DAY = dict(timezone="UTC", quiet=["00:00", "00:00"], max_per_day=1, digest_at="09:00")


def at(c, id, ts):
    e = event(c, id, 2, "공지")
    e["ts"] = ts
    c.q("UPDATE events SET data=? WHERE id=?", canonical(e), id)
    return e


@pytest.mark.parametrize("how", ["save", "restore", "approve"])
def test_no_way_of_changing_the_rule_pushes_a_promise_past_its_deadline(c, how):
    # Keep the digest after the deadline whatever the wall clock says. A fixed 09:00 digest
    # arrives before a deadline one hour away when the test runs between 08:00 and 09:00 UTC.
    later = (datetime.now(timezone.utc) + timedelta(hours=2)).strftime("%H:%M")
    risky = dict(DAY, important_override=False, max_per_day=0, digest_at=later)
    if how == "restore":
        policy.save(c, "민지", risky, 0)
        policy.save(c, "민지", DAY, 1)
    event(c, "due", 1, "고객 약속", important=True, due_at=stamp(hours=1))
    before = policy.current(c, "민지")
    with pytest.raises(ValueError):
        if how == "save":
            policy.save(c, "민지", risky, before["version"])
        elif how == "restore":
            policy.restore(c, "민지", 1, 2)
        else:
            p = policy.propose(c, "민지", risky)
            assert policy.decide(c, p["id"], "approve")["status"] == "blocked"
            raise ValueError("blocked")
    assert policy.current(c, "민지") == before


def test_a_repeated_event_keeps_its_first_record_and_the_days_count(c):
    policy.save(c, "민지", DAY, 0)
    e = at(c, "same", "2026-12-17T11:00:00Z")
    first = policy.apply(c, "민지", e)
    again = policy.apply(c, "민지", e)
    assert first["outcome"] == "tell" and again["duplicate"] is True
    assert policy.observed(c, "민지", 1)["interventions"] == 1
    # A new version does not rewrite what the old one did, and saving the same rule again gives no new allowance.
    policy.save(c, "민지", DAY, 1)
    assert policy.apply(c, "민지", e)["duplicate"] is True
    assert policy.observed(c, "민지", 1)["interventions"] == 1
    b = at(c, "two", "2026-12-17T11:02:00Z")
    assert policy.apply(c, "민지", b)["outcome"] == "digest"


def test_post_feedback_stays_local_and_can_change(c):
    def post(text, account="qa:mine", source="feed"):
        return c.ingest(
            dict(
                source=source,
                kind="posting",
                subject=text,
                payload=dict(text=text, source_account=account),
            )
        )[1]

    one = post("Journal paper review ALPHA")
    two = post("Journal paper review BETA")
    for item, who in [
        (one, "Me"),
        (one, "Me"),
        (two, "Other"),
        (post("Journal paper review private", source="mail"), "Me"),
        (post("Journal paper review remote", "qa:other"), "Me"),
    ]:
        policy.label(c, who, item["id"], "unnecessary")
    now = post("Journal paper request")
    assert not policy.feedback_hint(c, "Me", now)
    policy.label(c, "Me", two["id"], "unnecessary")
    clue = policy.feedback_hint(c, "Me", now)
    assert "unnecessary" in clue and "BETA" not in clue
    assert not policy.feedback_hint(c, "Me", post("Journal deadline 2026"))
    assert not policy.feedback_hint(c, "Me", post("Journal paper", source="paste"))
    policy.label(c, "Me", one["id"], "needed")
    assert not policy.feedback_hint(c, "Me", now)
    policy.label(c, "Me", two["id"], "needed")
    assert "needed" in policy.feedback_hint(c, "Me", now)
    policy.label(c, "Me", two["id"], "fatigue")
    assert not policy.feedback_hint(c, "Me", now)
