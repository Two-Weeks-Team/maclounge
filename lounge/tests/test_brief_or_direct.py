"""Notification plan G with H's rule on the real delivery path: a card for the Mac's owner reaches the Mac and the
phone when the owner's rule says, a direct question or an urgent event at once, and nothing twice. What a preview
expected, what the rule decided (observed) and what was actually sent are kept apart."""

from datetime import timedelta

import pytest
from cottage.core import Core, stamp
from lounge import notify_policy as policy
from lounge.graph.compile import card
from lounge.runner import seed
from test_notifications import event


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path, monkeypatch):
    monkeypatch.setenv("LOUNGE_PERSON", "나")
    c = Core(tmp_path / "db", request.param)
    seed(c)
    return c


def quiet_now(**extra):
    """A rule whose quiet hours hold now and end five hours from now, in UTC."""
    at = policy.when(stamp())
    return dict(
        timezone="UTC",
        quiet=[
            (at - timedelta(hours=1)).strftime("%H:%M"),
            (at + timedelta(hours=5)).strftime("%H:%M"),
        ],
        **extra,
    )


def asked(c, id, **payload):
    e = event(c, id, 0, "회의 자료 확인 부탁드립니다", **payload)
    ev = c.add_evidence(dict(event_id=id, source_ref="read_mail", excerpt=e["subject"]))
    v = c.record_verdict(
        dict(
            event_id=id,
            evidence_ids=[ev["id"]],
            decision="ask",
            reason_code="other",
            rationale="회의 자료를 확인할까요?",
            question="확인할까요?",
            run_id="r-" + id,
            flow_id="mail",
            version=1,
            node_id="judge",
        )
    )
    return e, v


def sent(c, kind="card"):
    return c.q("SELECT count(*) FROM bridge_queue WHERE kind=?", kind)[0][0]


def test_without_a_rule_every_card_goes_at_once(c):
    e, v = asked(c, "a")
    assert card(c, dict(verdict=v, event=e)) == dict(delivery="now")
    # Sent at once; the outbox keeps only the record that it went, so a redelivery is not sent again.
    assert sent(c) == 1
    assert [x["status"] for x in policy.outbox(c)] == ["sent"]


def test_a_card_in_quiet_hours_waits_then_goes_once(c):
    policy.save(c, "나", quiet_now(), 0)
    e, v = asked(c, "a")
    got = card(c, dict(verdict=v, event=e))
    assert got["delivery"] == "kept" and sent(c) == 0 and sent(c, "cat_state") == 0
    policy.release(c, stamp())
    assert sent(c) == 0
    later = stamp(hours=6)
    policy.release(c, later)
    policy.release(c, later)
    assert sent(c) == 1 and sent(c, "cat_state") == 1
    # The same card asked for again is not sent again.
    assert card(c, dict(verdict=v, event=e))["delivery"] == "duplicate" and sent(c) == 1
    # What the rule decided (observed) and what was sent stay apart from any preview.
    assert policy.observed(c, "나", 1)["kind"] == "observed"
    assert [x["status"] for x in policy.outbox(c)] == ["sent"]


@pytest.mark.parametrize("payload,urgent", [(dict(direct=True), False), ({}, True)])
def test_a_direct_question_or_an_urgent_event_goes_at_once(c, payload, urgent):
    policy.save(c, "나", quiet_now(), 0)
    e, v = asked(c, "a", **payload)
    if urgent:
        e["urgent"] = True
    assert card(c, dict(verdict=v, event=e)) == dict(delivery="now")
    assert sent(c) == 1


def test_a_kept_card_survives_a_restart(c, tmp_path):
    policy.save(c, "나", quiet_now(), 0)
    e, v = asked(c, "a")
    card(c, dict(verdict=v, event=e))
    again = Core(tmp_path / "db", c.backend)
    policy.release(again, stamp(hours=6))
    assert sent(again) == 1


def test_a_card_whose_verdict_was_replaced_meanwhile_is_dropped(c):
    policy.save(c, "나", quiet_now(), 0)
    e, v = asked(c, "a")
    card(c, dict(verdict=v, event=e))
    # The question was answered elsewhere and the item settled before the quiet hours ended.
    ev = c.trace("a")["evidence"][0]["id"]
    c.record_verdict(
        dict(
            event_id="a",
            evidence_ids=[ev],
            decision="silent",
            reason_code="duplicate",
            rationale="이미 처리됨",
            run_id="r-a2",
            flow_id="mail",
            version=1,
            node_id="judge",
        )
    )
    policy.release(c, stamp(hours=6))
    assert sent(c) == 0 and [x["status"] for x in policy.outbox(c)] == ["withdrawn"]


def test_a_new_time_zone_times_a_kept_card_again(c):
    policy.save(c, "나", quiet_now(), 0)
    e, v = asked(c, "a")
    card(c, dict(verdict=v, event=e))
    kept = policy.outbox(c)[0]["notify_at"]
    # Moving to a zone where it is not quiet now: the kept card goes at the next release.
    policy.save(
        c, "나", dict(quiet_now(), quiet=["00:00", "00:00"], timezone="Asia/Tokyo"), 1
    )
    policy.release(c, stamp())
    item = policy.outbox(c)[0]
    assert item["version"] == 2 and item["notify_at"] != kept and sent(c) == 1


def test_the_digest_goes_at_the_next_digest_time_outside_quiet_hours(c):
    rule = dict(
        timezone="UTC",
        quiet=["22:00", "08:00"],
        max_per_day=8,
        min_gap_minutes=15,
        digest_at="09:00",
    )
    a = dict(id="x", ts="2026-12-17T08:00:00Z", payload={})
    b = dict(id="y", ts="2026-12-17T08:02:00Z", payload={})
    assert policy.outcomes(rule, [a, b])[-1]["notify_at"] == "2026-12-17T09:00:00Z"
    early = dict(rule, max_per_day=0, digest_at="06:00")
    (row,) = policy.outcomes(
        early, [dict(id="z", ts="2026-12-17T11:00:00Z", payload={})]
    )
    assert row["notify_at"] == "2026-12-18T08:00:00Z"
