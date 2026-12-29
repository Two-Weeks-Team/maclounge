"""Companion to the real AC cache_host driver, using only synthetic host inputs."""

import json
import sqlite3
from contextlib import closing
import os
import sys
from pathlib import Path
from unittest.mock import patch

from cottage import core
from test_cache_parent import Fixture, state

MIB = 1024 * 1024
BASE = 1700000000000


def setup(stage, src, workspace):
    folder = Path(os.environ["C5_HISTORY_ML_STORE"])
    events, row = folder / "events.json", folder / "row.json"
    if stage == "complete":
        book = core.Core(folder / "db", os.environ["C5_HISTORY_ML_ENGINE"])
        ids = [
            book.ingest(dict(source="paste", kind="user_share", subject="synthetic " + k))[1]["id"]
            for k in ("K", "K2")
        ]
        events.write_text(json.dumps(ids))
    f = Fixture(
        folder,
        Path(workspace),
        json.loads(Path(src).read_bytes()),
        *json.loads(events.read_bytes()),
    )
    f.bind_fixture(stage)
    p = f.reopen()
    assert isinstance(f.core.db, core._core.Database) == (
        os.environ["C5_HISTORY_ML_ENGINE"] == "rust"
    )
    if stage == "complete":
        reads = {k: p.read(k)["receipt"]["id"] for k in f.scope["writers"]}
        f.clock = 12
        assert p.opinion("researcher", reads["researcher"], dict(forecastBytes=100 * MIB))
        f.clock = 13
        assert p.opinion(
            "reviewer",
            reads["reviewer"],
            dict(vote="disagree", reason="Candidate is still in use", prediction="moved"),
        )
        f.phase, f.clock = "closing", 16
        key = p.commit(reads)
        assert key
        f.phase, f.clock = "closed", 17
        selected = p.confirm()
        assert selected and selected["closeID"] == key
        row.write_text(
            json.dumps(
                dict(selected, movedBytes=8 * MIB, beforeBytes=100 * MIB, afterBytes=100 * MIB)
            )
        )
    f.pending = False
    f.phase, f.clock = "closed", {"complete": 31, "withdraw": 35, "correct": 38}[stage]
    item = json.loads(row.read_bytes())
    grant = f.grant
    host = dict(
        plan=f.plan,
        row=item,
        canRead=True,
        approved=True,
        offer=item["offer"],
        index=item["index"],
        execution=grant["execution"],
        actor=grant["actor"],
        session=grant["session"],
        source="origin",
        destination="destination",
        finishedAt=BASE + 20,
        seq=41,
        through=41,
        observer="watch",
    )
    return f, p, host


class Probe:
    def __init__(self, h):
        self.actor, self.mac = h["observer"], h["plan"]["mac"]
        self.h, self.calls = h, []

    def fingerprint(self, alias):
        self.calls.append(alias)
        return {"origin": "absent", "destination": self.h["plan"]["fingerprint"]}[alias]

    def free_bytes(self, volume):
        self.calls.append(volume)
        assert volume == self.h["plan"]["volume"]
        return 104 * MIB


def stats(f):
    traces = [f.core.trace(plan["event"]) for plan in (f.plan, f.following["plan"])]
    for t in traces:
        assert not any(
            t[k] for k in ("receipts", "approval_requests", "approval_decisions", "tools", "bridge")
        )
    return traces


def run(stage, src, workspace):
    from lounge.cache_assignment_parent import AssignmentParent, observe_move
    from lounge import team_bridge

    f, p, h = setup(stage, src, workspace)
    prior = f.plan["event"]
    plan = f.following["plan"]
    roles = {"owner": ["viewer"], "advisor": ["advisor"]}
    live = dict(
        allowed=True,
        following=f.following,
        following_publication=f.next_pin,
        physical_id="workspace",
        roles=roles,
        denied=[],
        origins=[prior],
        at=BASE + 50,
        models={"viewer": "old"},
    )

    def parent():
        return AssignmentParent(f.core, current=lambda: live, origins={prior: (p, lambda: h)})

    path = f.folder / "saved.json"
    before = state(f.workspace)
    both = {"owner": "viewer", "advisor": "advisor"}
    if stage != "complete":
        saved = json.loads(path.read_bytes())
        old = stats(f)
        refs = p.citations() or []
        assert [r["author"] for r in refs] == (["viewer"] if stage == "withdraw" else [])
        assert parent().recipients(saved["id"]) is None
        assert parent().propose() is None
        assert old == stats(f) and before == state(f.workspace)
        return dict(remaining=[r["role"] for r in refs], old_recipients=None, unchanged=True)

    probe = Probe(h)

    def read(actor):
        with patch.object(core, "stamp", return_value="2023-11-14T22:13:20.040Z"):
            return observe_move(
                p,
                current=lambda: dict(h, observer=actor.actor),
                observer=actor,
                now=lambda: BASE + 30,
            )

    for bad in [
        dict(approved=False),
        dict(canRead=False),
        dict(index=0, row=dict(h["row"], index=0)),
    ]:
        with patch.dict(h, bad):
            old = stats(f)
            assert read(probe) is None and not probe.calls and old == stats(f)
    assert observe_move(p, current=lambda: h, observer=None, now=lambda: BASE + 30) is None
    for actor in (h["actor"], *both.values()):
        wrong = Probe(dict(h, observer=actor))
        assert read(wrong) is None and not wrong.calls
    assert len(stats(f)[0]["evidence"]) == 2
    # A committed move without a finished independent reading is not experience.
    interrupted = Probe(h)

    def withdraw_read(alias):
        h["canRead"] = False
        return Probe.fingerprint(interrupted, alias)

    with patch.object(interrupted, "fingerprint", side_effect=withdraw_read):
        assert read(interrupted) is None and interrupted.calls == ["origin"]
    h["canRead"] = True
    assert len(stats(f)[0]["evidence"]) == 3
    assert parent().propose() is None and not stats(f)[1]["signals"]
    assert not any(t["detail"].get("readBy") for t in stats(f)[0]["signals"])
    observed = read(probe)
    assert observed and observed["detail"]["creditedBytes"] == 0
    assert probe.calls == ["origin", "destination", f.plan["volume"]]
    assert read(probe) is None and len(probe.calls) == 3
    old = stats(f)
    for bad in [
        dict(allowed=False),
        dict(physical_id="other"),
        dict(origins=None),
        dict(at=None),
        dict(following=dict(f.following, plan=dict(plan, mac="other"))),
        dict(following=dict(f.following, plan=dict(plan, registration="other"))),
        dict(following_publication=None),
    ]:
        with patch.dict(live, bad):
            assert parent().propose() is None
    assert AssignmentParent(f.core, current=lambda: None, origins={}).propose() is None
    with patch.dict(h, approved=False):
        assert parent().propose() is None
    # Loss after ML insertion must roll back instead of poisoning the one signal.
    save = f.core.record_signal

    def withdrawn(*args):
        signal = save(*args)
        live["allowed"] = False
        return signal

    with patch.object(f.core, "record_signal", side_effect=withdrawn) as write:
        assert parent().propose() is None
        write.assert_called_once()
    live["allowed"] = True
    assert old == stats(f)

    # Fork only the committed synthetic ML DB. Change one live author's
    # citation at a time, with identical roles, row, observation and next task.

    cases = {}
    for label, authors, expected in [
        ("owner_only", ["viewer"], {"owner": "viewer"}),
        ("advisor_only", ["advisor"], {"advisor": "advisor"}),
        ("new", [], {}),
    ]:
        fork = f.folder / label
        fork.mkdir()
        clone = core.Core(fork / "db", os.environ["C5_HISTORY_ML_ENGINE"])
        with (
            closing(sqlite3.connect(f.core.file)) as start,
            closing(sqlite3.connect(clone.file)) as end,
        ):
            start.backup(end)
        clone = core.Core(fork / "db", os.environ["C5_HISTORY_ML_ENGINE"])

        def author_scope(action, role):
            return dict(f.current(action, role), authors=authors)

        with patch.object(p, "book", clone), patch.object(p, "current", author_scope):
            origins = {prior: (p, lambda: h)} if authors else {}
            case = AssignmentParent(
                clone, current=lambda: dict(live, origins=list(origins)), origins=origins
            )
            proposal = case.propose()
            assert proposal and case.recipients(proposal["id"]) == expected
            for role in roles.keys() - expected.keys():
                assert proposal["detail"][role] == dict(
                    selected=None, cite=None, reason="no_relevant_experience", hold="no_default"
                )
            assert proposal["detail"]["proposalsUsingExperience"] == int(bool(expected))
            cases[label] = expected

    saved = parent().propose()
    assert saved and saved["detail"]["proposalsUsingExperience"] == 1
    detail = saved["detail"]
    assert (
        detail["owner"]["errorBytes"] == 4 * MIB and detail["advisor"]["reason"] == "review_matched"
    )
    assert detail["owner"]["reason"] == "forecast_compared"
    refs = {r["author"]: r for r in p.citations()}
    for role, author in both.items():
        d = detail[role]
        assert d["result"] == observed["id"] and d["contribution"] == refs[author]["ml_evidence_id"]
        assert d["selected"] == author and d["cite"] and d["readBy"] == h["observer"]
        assert d["seq"] == 42
    path.write_text(json.dumps(saved))
    old = stats(f)
    assert len(old[1]["signals"]) == 1 and len(old[0]["signals"]) == 4
    live["models"] = {"viewer": "different"}
    p = f.reopen()
    assert parent().propose() == saved and parent().recipients(saved["id"]) == both
    assert parent().recipients("wrong") is None
    assert read(probe) is None and len(probe.calls) == 3
    f.replaced(p, "new-origin", lambda: parent().recipients(saved["id"]))
    f.replaced(p, "new-next", lambda: parent().recipients(saved["id"]), following=True)
    with patch.dict(f.active["registration"], generation=2):
        assert parent().recipients(saved["id"]) is None
    with patch.dict(f.active["consent"], generation=2):
        assert parent().recipients(saved["id"]) is None
    with patch.dict(live, roles={"owner": ["viewer"], "advisor": []}):
        assert parent().recipients(saved["id"]) is None
    with patch.dict(live, denied=["advisor"]):
        assert parent().recipients(saved["id"]) is None
    with patch.dict(h, canRead=False):
        assert parent().recipients(saved["id"]) is None
    exchange = team_bridge.exchange

    def revoke(*args):
        response = exchange(*args)
        assert response["status"] == "ok"
        f.allowed = False
        return response

    with patch.object(team_bridge, "exchange", side_effect=revoke):
        assert parent().recipients(saved["id"]) is None and not f.allowed
    f.allowed = True
    assert old == stats(f) and before == state(f.workspace)
    assert parent().recipients(saved["id"]) == both and old == stats(f)
    assert state(f.workspace) == before
    assert not any(
        k in json.dumps(saved)
        for k in (
            "following_publication",
            "session_id",
            "fixture-source",
            "schedule.md",
            "digest",
            "fixture-basis",
        )
    )
    assert len(old[0]["evidence"]) == 4
    return dict(
        selected=both,
        variants=cases,
        proposal_id=saved["id"],
        signals=len(old[1]["signals"]),
        references=2,
        read_calls=len(probe.calls),
        error_bytes=detail["owner"]["errorBytes"],
        unchanged=True,
        interrupted_read="move_only",
        revoked_after_insert="rollback",
        revoked_during_lookup="held",
    )


if __name__ == "__main__":
    print(json.dumps(run(*sys.argv[1:])))
