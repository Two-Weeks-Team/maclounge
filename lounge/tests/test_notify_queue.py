"""G delivery: a card the owner's rule kept goes out once. A newer question replaces a kept one, a resaved rule keeps
the day's count, a repeated direct or urgent verdict is not sent again, cards due together go out as one digest, and
while the owner is focused kept cards wait for the one card that ends the focus."""

import json
from datetime import timedelta

import pytest
from cottage.core import Core
from lounge import agent
from test_attention import cycle, focus, frames
from test_brief_or_direct import asked, card, quiet_now, sent, stamp
from test_brief_or_direct import c as ledger
from test_brief_or_direct import policy as p

c = ledger


def put(c, e, v):
    return card(c, dict(event=e, verdict=v))


def cards(c):
    return [
        json.loads(s)
        for (s,) in c.q(
            "SELECT body_json FROM bridge_queue WHERE kind='card' ORDER BY seq"
        )
    ]


def replace(c, name):
    ev = c.trace(name)["evidence"][0]["id"]
    return c.record_verdict(
        dict(
            event_id=name,
            evidence_ids=[ev],
            decision="ask",
            reason_code="other",
            rationale="새 질문",
            question="새 내용을 확인할까요?",
            run_id="r2-" + name,
            flow_id="mail",
            version=1,
            node_id="judge",
        )
    )


@pytest.mark.parametrize("mode", ["direct", "urgent", "ordinary"])
def test_the_same_verdict_is_not_sent_twice(c, mode):
    p.save(c, "나", dict(quiet=["00:00", "00:00"]), 0)
    e, v = asked(c, "a", direct=mode == "direct")
    if mode == "urgent":
        e["urgent"] = True
    put(c, e, v)
    assert put(c, e, v)["delivery"] == "duplicate"
    assert sent(c) == sent(c, "cat_state") == 1


def test_a_newer_question_replaces_the_kept_one_and_goes_once(c, tmp_path):
    p.save(c, "나", quiet_now(), 0)
    e, v = asked(c, "a")
    put(c, e, v)
    v2 = replace(c, "a")
    assert put(c, e, v2)["delivery"] == "kept"
    again = Core(tmp_path / "db", c.backend)
    p.release(again, stamp(hours=6))
    p.release(again, stamp(hours=6))
    assert [r["verdict_id"] for r in cards(again)] == [v2["id"]]
    assert sorted(r["status"] for r in p.outbox(again)) == ["replaced", "sent"]


def test_saving_the_same_rule_again_keeps_the_days_count(c):
    later = (p.when(stamp()) + timedelta(hours=4)).strftime("%H:%M")
    rule = dict(
        quiet=["00:00", "00:00"], timezone="UTC", max_per_day=1, digest_at=later
    )
    p.save(c, "나", rule, 0)
    for name in ["a", "b"]:
        e, v = asked(c, name)
        put(c, e, v)
    assert sent(c) == 1
    p.save(c, "나", rule, 1)
    p.release(c, stamp())
    assert sent(c) == 1


@pytest.mark.parametrize("count", [1, 2, 3])
def test_cards_due_together_go_as_one(c, count):
    later = (p.when(stamp()) + timedelta(hours=2)).strftime("%H:%M")
    p.save(
        c,
        "나",
        dict(quiet=["00:00", "00:00"], timezone="UTC", max_per_day=0, digest_at=later),
        0,
    )
    asked_ = [asked(c, "m" + str(i)) for i in range(count)]
    for e, v in asked_:
        put(c, e, v)
    assert sent(c) == 0
    p.release(c, stamp(hours=3))
    p.release(c, stamp(hours=3))
    assert sent(c) == sent(c, "cat_state") == 1
    (shown,) = cards(c)
    if count > 1:
        # Each waiting question keeps its own verdict and evidence in the one card.
        assert [x["verdict_id"] for x in shown["items"]] == [v["id"] for _, v in asked_]
    else:
        assert shown["verdict_id"] == asked_[0][1]["id"]


@pytest.mark.parametrize("when", ["while", "end"])
def test_focus_holds_kept_cards_until_it_ends_and_tells_once(c, monkeypatch, when):
    monkeypatch.setattr(agent, "live_model", lambda *a: pytest.fail("unexpected model"))
    p.save(c, "나", quiet_now(), 0)
    e, v = asked(c, "reserved")
    assert put(c, e, v)["delivery"] == "kept"
    focus(c, 0)
    c.ingest(dict(source="feed", kind="posting", subject="대기 자료"))
    cycle(c, "live")
    assert sent(c) == 0

    def due():
        c.q(
            "UPDATE store_items SET data=json_set(data,'$.notify_at',?) WHERE ns=?",
            stamp(minutes=-1),
            p.OUTBOX,
        )

    if when == "while":
        due()
        cycle(c, "live")
    assert sent(c) == 0
    c.q(
        "UPDATE events SET data=json_set(data,'$.ts',?) WHERE json_extract(data,'$.kind')='focus_summary'",
        stamp(minutes=-40),
    )
    if when == "end":
        due()
    cycle(c, "live")
    again = Core(c.path, c.backend)
    cycle(again, "live")
    assert sent(c) == sent(again) == 1
    (shown,) = [f["body"] for f in frames(again, 0) if f["type"] == "card"]
    assert [x["verdict_id"] for x in shown["items"]] == [v["id"]]


def test_the_gathered_card_the_mac_reads_matches_what_release_sends(c):
    # tests/fixtures/gathered_cards.json is what the Mac's tests read (GatheredCardTests); it must keep this shape.
    from pathlib import Path

    fixture = json.loads(
        (Path(__file__).parent / "fixtures" / "gathered_cards.json").read_text()
    )
    later = (p.when(stamp()) + timedelta(hours=2)).strftime("%H:%M")
    p.save(
        c,
        "나",
        dict(quiet=["00:00", "00:00"], timezone="UTC", max_per_day=0, digest_at=later),
        0,
    )
    for i in range(2):
        put(c, *asked(c, "g" + str(i)))
    p.release(c, stamp(hours=3))
    (shown,) = cards(c)
    assert set(shown) == set(fixture["2"])
    assert [set(x) for x in shown["items"]] == [set(x) for x in fixture["2"]["items"]]
    assert shown["title"] == fixture["2"]["title"] == "Pending items to review: 2"
    assert set(fixture["focus"]) >= {"id", "title", "one_line", "held", "items"}
