"""Synthetic review assignments. No shared database, socket or team execution."""

import json
from pathlib import Path

import pytest
from cottage.core import Core, canonical, sha, stamp
from lounge import room_feed, rooms

DATA = Path(__file__).resolve().parents[1] / "fixtures" / "team"
PREPARE = json.loads((DATA / "team-v1.json").read_bytes())["valid"][0]
DATES = json.loads((DATA / "deadline-v1.json").read_bytes())["revisions"]


def setup_review(c):
    reviewer = rooms.identity(c, "claude", "synthetic")
    for room in ("design", "other"):
        c.q(
            "INSERT INTO rooms(id,owner,name,created_at) VALUES(?,?,?,?)",
            room,
            "local",
            "Schedule",
            stamp(),
        )
        c.q("INSERT INTO members VALUES(?,?)", room, reviewer)
    grant = rooms.grant(c, "design", reviewer, ["review_excerpt"], "review")
    rooms.grant(c, "other", reviewer, ["review_excerpt"], "review")
    return reviewer, grant


def publish_revision(c, revision):
    source = DATES[revision - 1]["deadline"]
    event = f"source-{revision}"
    c.q(
        "INSERT INTO events(id,dedupe_key,data) VALUES(?,?,?)",
        event,
        event,
        canonical({"payload": {"text": source}, "private": "hidden"}),
    )
    c.q(
        "INSERT INTO object_heads VALUES(?,?,?,?,?,?) ON CONFLICT(owner,object_key) "
        "DO UPDATE SET revision=excluded.revision,event_id=excluded.event_id",
        "local",
        "due-01",
        revision,
        event,
        "open",
        stamp(),
    )


def assign(c, who, revision, room="design", **changes):
    source = DATES[revision - 1]["deadline"]
    excerpt = dict(
        project_id="team",
        source_digest=sha(source),
        source=source,
        source_name=f"{room} / deadline",
        quote="When is it due?",
        interpretation="The deadline changed." if revision > 1 else "Initial deadline.",
        previous=DATES[0]["deadline"] if revision > 1 else "",
        question="Should we update schedule.md?",
        private="hidden",
    )
    excerpt.update(changes)
    return rooms.assign(
        c,
        room,
        who,
        "due-01",
        revision,
        "review",
        {"review_excerpt": excerpt, "instruction": "hidden", "draft_context": "hidden"},
    )


@pytest.mark.parametrize("backend", ["rust", "ref"])
def test_room_projection(tmp_path, backend):
    c = Core(tmp_path / "projection.db", backend)
    who, grant = setup_review(c)
    publish_revision(c, 1)
    old = assign(c, who, 1)
    feed = room_feed.CaseFeed("design", who, "team", "due-01")
    with pytest.raises(ValueError, match="reset required"):
        feed.sync(c, old)
    first = feed.reconnect()["event"]
    assert first["kind"] == "reset" and "card" not in first
    earlier = dict(PREPARE, revision=1, source_digest=sha("2026-12-22"))
    initial = feed.sync(c, old, wire=canonical(earlier))["event"]
    assert initial["card"]["source"] == "2026-12-22"
    publish_revision(c, 2)
    assert feed.sync(c, old)["event"]["kind"] == "remove"
    current = assign(c, who, 2)
    other = assign(c, who, 2, room="other")
    assert feed.sync(c, other)["event"]["kind"] == "remove"
    assert rooms.project_case(c, "other", who, current) == {"kind": "remove"}
    assert rooms.project_case(c, "design", "stranger", current) == {"kind": "remove"}
    event = feed.sync(c, current, wire=canonical(PREPARE))["event"]
    assert event["kind"] == "show"
    assert event["session"] == first["session"]
    assert event["seq"] > initial["seq"]
    card = event["card"]
    assert card["revision"] == 2 and card["source"] == "2026-12-27"
    assert card["source_name"] == "design / deadline"
    assert card["source_digest"] == PREPARE["source_digest"]
    assert "hidden" not in canonical(event)
    assert "approve" not in canonical(event)
    legacy = rooms.assign(
        c, "design", who, "due-01", 2, "review", {"review_excerpt": "old format"}
    )
    incompatible = feed.sync(c, legacy, wire=canonical(PREPARE))
    assert incompatible["event"]["kind"] == "held"
    assert "wire" not in incompatible and "card" not in incompatible["event"]
    wrong = assign(c, who, 2, project_id="elsewhere")
    assert feed.sync(c, wrong)["event"]["kind"] == "remove"
    for change in ({"source": ""}, {"source": "stale"}, {"source_digest": "0" * 64}):
        held = feed.sync(c, assign(c, who, 2, **change), wire=canonical(PREPARE))
        assert held["event"]["kind"] == "held"
        assert "card" not in held["event"] and "wire" not in held

    rooms.revoke(c, grant)
    assert feed.sync(c, current)["event"]["kind"] == "remove"
    reset = feed.reconnect()["event"]
    assert reset["session"] != first["session"] and reset["seq"] == 0
    assert reset["kind"] == "reset" and "card" not in reset
    removed = feed.sync(c, current)["event"]
    assert removed == {"session": reset["session"], "seq": 1, "kind": "remove"}
    assert "2026" not in canonical(removed)
    assert rooms.project_case(c, "other", who, other)["kind"] == "show"
    assert not c.q("SELECT * FROM bridge_queue")


def test_only_current_authorized_review(tmp_path):
    c = Core(tmp_path / "access.db", "ref")
    who, grant = setup_review(c)
    publish_revision(c, 2)
    current = assign(c, who, 2)

    def kind():
        return rooms.project_case(c, "design", who, current)["kind"]

    assert kind() == "show"
    c.q("DELETE FROM members WHERE room_id='design' AND identity_id=?", who)
    assert kind() == "remove"
    c.q("INSERT INTO members VALUES('design',?)", who)
    c.q("UPDATE grants SET room_id='other' WHERE id=?", grant)
    assert kind() == "remove"
    c.q("UPDATE grants SET room_id='design' WHERE id=?", grant)
    c.q("UPDATE events SET data='{}' WHERE id='source-2'")
    assert kind() == "held"
    c.q("UPDATE grants SET purpose='draft' WHERE id=?", grant)
    assert kind() == "remove"
    c.q("UPDATE grants SET purpose='review',fields='[]' WHERE id=?", grant)
    assert kind() == "remove"
    c.q(
        "UPDATE grants SET fields='[\"review_excerpt\"]',until=? WHERE id=?",
        stamp(hours=-1),
        grant,
    )
    assert kind() == "remove"
    c.q("UPDATE grants SET until=? WHERE id=?", stamp(hours=1), grant)
    rooms.identity(c, "claude", "changed-account")
    assert kind() == "remove"


@pytest.mark.parametrize("backend", ["rust", "ref"])
def test_case_frames(tmp_path, backend):
    c = Core(tmp_path / "frames.db", backend)
    frames = preview_frames(c)
    assert [frame["event"]["kind"] for frame in frames] == [
        "reset",
        "show",
        "show",
        "remove",
    ]
    for index, frame in enumerate(frames):
        assert frame["event"]["seq"] == index
        if index in (1, 2):
            assert json.loads(frame["wire"])["revision"] == index
        else:
            assert set(frame) == {"event"}
            assert set(frame["event"]) == {"kind", "seq", "session"}


def test_keep_original_wire_only_for_visible_cards(tmp_path):
    c = Core(tmp_path / "raw.db", "ref")
    who, grant = setup_review(c)
    publish_revision(c, 2)
    assignment = assign(c, who, 2)
    feed = room_feed.CaseFeed("design", who, "team", "due-01")
    reset = feed.reconnect()
    assert "wire" not in reset and reset["event"]["kind"] == "reset"
    for missing in (None, "", " \t", PREPARE):
        held = feed.sync(c, assignment, wire=missing)
        assert held["event"]["kind"] == "held" and "wire" not in held
        assert "card" not in held["event"]
    # Preserve even invalid tokens for Swift to reject, never normalize them.
    for raw in (
        json.dumps(PREPARE, indent=2),
        canonical(dict(PREPARE, room_id="elsewhere")),
        canonical(PREPARE).replace('"revision":2', '"revision":2.0'),
        '{"revision":2,' + canonical(PREPARE)[1:],
    ):
        assert feed.sync(c, assignment, wire=raw)["wire"] == raw
    rooms.revoke(c, grant)
    removed = feed.sync(c, assignment, wire=canonical(PREPARE))
    assert "wire" not in removed and "card" not in removed["event"]
    assert removed["event"]["kind"] == "remove"


def preview_frames(c):
    """Replay this fixture on either Debug screen without starting a host."""
    who, grant = setup_review(c)
    feed = room_feed.CaseFeed("design", who, "team", "due-01")
    frames = [feed.reconnect()]
    for revision in (1, 2):
        publish_revision(c, revision)
        current = assign(c, who, revision)
        envelope = dict(
            PREPARE,
            revision=revision,
            source_digest=sha(DATES[revision - 1]["deadline"]),
        )
        if revision == 1:
            envelope.update(request_id="earlier", operation_id="earlier")
        frames.append(feed.sync(c, current, wire=canonical(envelope)))
    rooms.revoke(c, grant)
    frames.append(feed.sync(c, current, wire=canonical(PREPARE)))
    return frames


if __name__ == "__main__":
    from tempfile import TemporaryDirectory

    with TemporaryDirectory() as home:
        print(canonical(preview_frames(Core(Path(home) / "preview.db", "ref"))))
