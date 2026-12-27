"""Offline companion to AC tests/cache_host.rs, run via C5_HOST_DRIVER only."""

import hashlib
import json
import os
import sqlite3
import subprocess
import sys
from contextlib import closing
from copy import deepcopy
from pathlib import Path
from unittest.mock import patch

from cottage.core import Core
from lounge import cache_contribution as cc, team_bridge
from lounge.cache_parent import CacheParent


def publication(workspace, target, tick, republish=False):
    """AC test helper only. Never resolve the latest record to reopen a plan."""
    payload = dict(plan=target["plan"], project=target["project"], tick=tick, republish=republish)
    result = subprocess.check_output(
        [os.environ["C5_FIXTURE_SOURCE"]],
        cwd=workspace,
        input=json.dumps(payload).encode(),
    )
    return json.loads(result)


def state(db):
    tables = (
        "cache_candidate_reads",
        "cache_candidate_opinions",
        "cache_candidate_consultations",
        "cache_candidate_close_seals",
        "cache_candidate_close_links",
        "case_approvals",
        "claims",
        "execution_outbox",
        "effect_receipts",
        "cost_receipts",
    )
    with closing(sqlite3.connect(db / "team.sqlite3")) as conn:
        rows = [
            conn.execute("SELECT * FROM " + name + " ORDER BY rowid").fetchall() for name in tables
        ]
    assert not any(rows[5:])
    return rows


class Fixture:
    def __init__(self, folder, workspace, data, event, following):
        self.folder, self.workspace = folder, workspace
        self.clock, self.phase, self.allowed = 11, "planning", True
        self.program = Path(os.environ["C5_TEST_BRIDGE"])
        self.sha = hashlib.sha256(self.program.read_bytes()).hexdigest()
        self.owner = "owner-session"
        self.pending = True
        self.permission = dict(generation=1, window={"from": 10, "until": 80})
        self.plan = dict(
            event=event,
            registration="fixture-reg.1.1.9",
            mac="mac-a",
            task="K",
            volume="fixture-volume",
            target="schedule.md",
            fingerprint="fixture-basis-fingerprint",
            basis="candidate-basis",
            seq=40,
            revision=2,
        )
        self.following = dict(data["next"], plan=dict(self.plan, task="K2", event=following))
        writers = {}
        for role, actor, appointment, grant in (
            ("researcher", "viewer", "research", "view-cache-K"),
            ("reviewer", "advisor", "review", "read-advisor"),
        ):
            writers[role] = dict(
                actor_id=actor,
                role=role,
                appointment=data[appointment],
                device="mac-a",
                physical_id="workspace",
                session_id=role + "-session",
                grant_id=grant,
                window={"from": 10, "until": 20},
            )
        self.grant = dict(
            plan=self.plan,
            allowed=True,
            phase="closing",
            role="executor",
            actor="fixture-app",
            execution="fixture-execution",
            session="close-session",
            phoneRow=dict(
                offer="a09bbf86-83ac-4c6a-b5bf-38b378e9d96e",
                index=1,
                selection="8" * 64,
            ),
        )
        self.scope = dict(
            target=dict(data["origin"], plan=self.plan),
            writers=writers,
            closing=self.grant,
            registration=dict(
                id="fixture-reg",
                owner="viewer",
                device="mac-a",
                physical_id="workspace",
                generation=1,
                window={"from": 8, "until": 100},
            ),
            consent=dict(
                registration_id="fixture-reg",
                registration_generation=1,
                generation=1,
                window={"from": 9, "until": 90},
            ),
        )
        self.active = deepcopy(self.scope)

    def bind_fixture(self, stage):
        # The original scope and next plan have distinct publications. The fixture
        # persists both at creation, never from the most recent child response.
        path = self.folder / "fixture-pins.json"
        if stage == "complete":
            pins = [
                publication(self.workspace, target, 10)
                for target in (self.scope["target"], self.following)
            ]
            assert pins[0]["evidence_id"] != pins[1]["evidence_id"]
            path.write_text(json.dumps(pins))
        self.scope["publication"], self.next_pin = json.loads(path.read_text())
        self.active = deepcopy(self.scope)

    def replaced(self, parent, label, operation, *, following=False):
        # Fork only synthetic AC state. Use the actual AC API for an identical
        # publication. Keep the already verified host input unchanged.
        fork = self.folder / label
        fork.mkdir()
        with (
            closing(sqlite3.connect(self.workspace / "team.sqlite3")) as src,
            closing(sqlite3.connect(fork / "team.sqlite3")) as dst,
        ):
            src.backup(dst)
        target = self.following if following else self.scope["target"]
        old = self.next_pin if following else self.scope["publication"]
        new = publication(fork, target, self.clock, republish=True)
        assert new["version"] == old["version"] and new["evidence_id"] != old["evidence_id"]
        before = state(fork)
        trace = self.core.trace(self.plan["event"])
        with (
            patch.object(parent, "workspace", fork),
            patch.object(team_bridge, "exchange", wraps=team_bridge.exchange) as sent,
        ):
            result = operation()
            sent.assert_called_once()
        after = state(fork)
        assert result is None and before == after, label
        assert self.core.trace(self.plan["event"]) == trace
        (fork / "check.json").write_text(
            json.dumps(
                dict(
                    old=old["evidence_id"],
                    new=new["evidence_id"],
                    same_version=True,
                    before=list(map(len, before)),
                    after=list(map(len, after)),
                    rows_identical=True,
                )
            )
        )

    def current(self, action, role):
        w = self.active["writers"]["researcher" if role == "owner" else role]
        header = dict(
            protocol="team.parent.c5.v1",
            paired=True,
            valid_until=90 if role == "owner" else 20,
            actor_id=w["actor_id"],
            role_id=role,
            device_id="mac-a",
            machine="mac-a",
            session_id=self.owner if role == "owner" else w["session_id"],
            physical_id="workspace",
            appointment_id=w["appointment"]["appointment_id"],
        )
        live = dict(
            scope=self.active,
            header=header,
            phase=self.phase,
            allowed=self.allowed,
            pending=self.pending,
            now=self.clock,
            now_ms=1700000000000 + self.clock,
        )
        if action == "opinion":
            live["grant"] = dict(
                plan=self.plan,
                allowed=self.allowed,
                phase=self.phase,
                role=role,
                actor=w["actor_id"],
                session=w["session_id"],
                seenBasis=self.plan["basis"],
            )
        if action == "consult":
            live["permission"] = self.permission
        if action == "citations":
            live.update(following=self.following, authors=["viewer", "advisor"])
            if hasattr(self, "next_pin"):
                live["following_publication"] = self.next_pin
        return live

    def reopen(self):
        self.core = Core(self.folder / "db", os.environ["C5_HISTORY_ML_ENGINE"])
        return CacheParent(
            self.core,
            self.scope,
            self.current,
            program=self.program,
            sha256=self.sha,
            workspace=self.workspace,
            legacy_version_only=not hasattr(self, "next_pin"),
        )


def run(stage, data, workspace):
    folder = Path(os.environ["C5_HISTORY_ML_STORE"])
    events = folder / "events.json"
    if stage == "complete":
        core = Core(folder / "db", os.environ["C5_HISTORY_ML_ENGINE"])
        ids = [
            core.ingest(dict(source="paste", kind="user_share", subject="synthetic " + k))[1]["id"]
            for k in ("K", "K2")
        ]
        events.write_text(json.dumps(ids))
    f = Fixture(folder, workspace, data, *json.loads(events.read_text()))
    pinned = bool(os.environ.get("C5_FIXTURE_SOURCE"))
    if pinned:
        f.bind_fixture(stage)
    p = f.reopen()
    if stage != "complete":
        f.phase, f.clock = "closed", 35 if stage == "withdraw" else 38
        refs = p.citations()
        assert [r["author"] for r in refs or []] == (["viewer"] if stage == "withdraw" else [])
        if stage == "correct":
            assert p.confirm() is None
        return dict(remaining=refs)

    f.allowed = False
    assert p.read("researcher") is None
    f.allowed = True
    f.active["registration"]["device"] = "other"
    assert p.read("researcher") is None
    f.active = deepcopy(f.scope)
    with (
        patch.object(p, "current", return_value=None),
        patch.object(team_bridge, "exchange") as missing,
    ):
        assert p.read("researcher") is None
        missing.assert_not_called()
    if pinned:
        f.replaced(p, "read", lambda: p.read("researcher"))
        legacy = CacheParent(
            f.core,
            f.scope,
            f.current,
            program=f.program,
            sha256=f.sha,
            workspace=workspace,
            legacy_version_only=True,
        )
        with patch.object(team_bridge, "exchange") as sent:
            assert legacy.read("researcher") is None
            sent.assert_not_called()
        pin = f.scope["publication"]
        for bad in (
            None,
            {},
            dict(pin, evidence_id=True),
            dict(pin, evidence_id=0),
            dict(pin, evidence_id=2**63),
            dict(pin, version=dict(pin["version"], revision=3)),
        ):
            f.scope["publication"] = bad
            f.active = deepcopy(f.scope)
            with patch.object(team_bridge, "exchange") as sent:
                assert f.reopen().read("researcher") is None
                sent.assert_not_called()
        del f.scope["publication"]
        f.active = deepcopy(f.scope)
        with patch.object(team_bridge, "exchange") as sent:
            assert f.reopen().read("researcher") is None
            sent.assert_not_called()
        f.scope["publication"] = pin
        f.active = deepcopy(f.scope)
        p = f.reopen()
        f.active["publication"]["evidence_id"] += 1
        with patch.object(team_bridge, "exchange") as sent:
            assert p.read("researcher") is None
            sent.assert_not_called()
        f.active = deepcopy(f.scope)
    results = {role: p.read(role) for role in f.scope["writers"]}
    assert all(results.values()), results
    reads = {role: r["receipt"]["id"] for role, r in results.items()}
    assert results["researcher"]["body"] == results["reviewer"]["body"]
    if pinned:
        for role, reply in results.items():
            assert reply["receipt"]["evidence_id"] == pin["evidence_id"]
            assert p.read(role) == reply
        real_exchange = team_bridge.exchange

        def wrong_receipt(*args):
            result = real_exchange(*args)
            receipt = result["receipt"] if "receipt" in result else result["opinion"]["read"]
            receipt["evidence_id"] += 1
            return result

        with patch.object(team_bridge, "exchange", wrong_receipt):
            assert p.read("researcher") is None
    f.clock = 12
    forecast = dict(forecastBytes=104857600)
    vote = dict(vote="disagree", reason="Candidate is still in use")
    assert p.opinion("reviewer", reads["researcher"], vote) is None
    if pinned:
        f.replaced(p, "opinion", lambda: p.opinion("researcher", reads["researcher"], forecast))
        with patch.object(team_bridge, "exchange", wrong_receipt):
            assert p.opinion("researcher", reads["researcher"], forecast) is None
        assert not cc._rows(f.core, f.plan)
    author = p.opinion("researcher", reads["researcher"], forecast)
    assert author and p.opinion("researcher", reads["researcher"], forecast) == author
    f.clock = 13
    reviewer = p.opinion("reviewer", reads["reviewer"], vote)
    assert reviewer and reviewer != author
    independent = cc._rows(f.core, f.plan)
    assert len(independent) == 2
    request = dict(kind="request")
    permission, f.permission = f.permission, None
    assert p.consult(reads, request) is None
    f.permission = permission
    assert p.consult(reads, dict(kind="read", consultation_id=1)) is None
    if pinned:
        f.replaced(p, "request", lambda: p.consult(reads, request))
    req = p.consult(reads, request)
    assert req["stage"] == "requested"
    key = req["receipt"]["id"]
    f.clock = 14
    if pinned:
        f.replaced(
            p,
            "consult-read",
            lambda: p.consult(reads, dict(kind="read", consultation_id=key)),
        )
    seen = p.consult(reads, dict(kind="read", consultation_id=key))
    assert seen["stage"] == "read" and seen["opinion"] == forecast
    f.clock = 15
    reply_vote = dict(vote="disagree", reason="Candidate evidence is incomplete")
    step = dict(kind="reply", consultation_id=key, value=reply_vote, citation=seen["citation"])
    assert (
        p.consult(reads, dict(step, citation=[step["citation"][0] ^ 1] + step["citation"][1:]))
        is None
    )
    if pinned:
        f.replaced(p, "reply", lambda: p.consult(reads, step))
    answer = p.consult(reads, step)
    assert answer["stage"] == "replied" and answer["receipt"] == req["receipt"]
    assert answer["value"] == reply_vote
    assert independent == cc._rows(f.core, f.plan)
    assert cc.opinion(f.core, current=lambda: dict(plan=f.plan, canRead=True)) == dict(
        vote, author="advisor"
    )

    f.phase, f.clock = "closing", 16
    with f.core.tx(), patch.object(team_bridge, "exchange") as nested:
        assert p.commit(reads) is None
        nested.assert_not_called()
    assert p.commit(dict(reads, reviewer=reads["researcher"])) is None
    f.active["closing"]["phoneRow"]["index"] = 0
    assert p.commit(reads) is None
    f.active = deepcopy(f.scope)
    if pinned:
        f.replaced(p, "prepare", lambda: p.commit(reads))
    real = team_bridge.exchange

    def revoke(*args):
        response = real(*args)
        assert response == {"status": "ok"}
        f.allowed = False
        return response

    with patch.object(team_bridge, "exchange", revoke):
        assert p.commit(reads) is None
    assert not f.allowed and not cc._rows(f.core, f.plan, cc.CLOSED)
    f.allowed = True
    p = f.reopen()

    def fail(*args):
        saved(*args)
        raise OSError("synthetic write failure after insert")

    saved = f.core.record_signal
    with patch.object(f.core, "record_signal", wraps=fail) as write:
        assert p.commit(reads) is None
    write.assert_called_once()
    assert not cc._rows(f.core, f.plan, cc.CLOSED)
    p = f.reopen()
    assert p.confirm() is None
    close_id = p.commit(reads)
    assert close_id
    # Never issue prepare_close for an event already closed in ML.
    with patch.object(team_bridge, "exchange", wraps=real) as retry:
        assert p.commit(reads) is None
        retry.assert_not_called()
    f.active["closing"]["phoneRow"]["index"] = 0
    other = CacheParent(
        f.core,
        f.active,
        f.current,
        program=f.program,
        sha256=f.sha,
        workspace=workspace,
        legacy_version_only=not pinned,
    )
    f.phase = "closed"
    assert other.confirm() is None and other.citations() is None
    f.active = deepcopy(f.scope)
    f.phase, f.clock = "closed", 17
    assert p.citations() is None
    assert p.consult(reads, step) == answer
    if pinned:
        f.replaced(p, "confirm", p.confirm)
    lost = []

    def lose(*args):
        lost.append(real(*args))
        raise OSError("synthetic confirmation reply lost")

    with patch.object(team_bridge, "exchange", lose):
        assert p.confirm() is None
    assert lost == [{"status": "ok"}]

    def revoke_after_confirm(*args):
        response = real(*args)
        f.allowed = False
        return response

    with patch.object(team_bridge, "exchange", revoke_after_confirm):
        assert p.confirm() is None
    assert not f.allowed
    f.allowed = True
    f.owner, f.clock = "reconnected-owner", 31
    p = f.reopen()
    row = p.confirm()
    assert row == dict(f.grant["phoneRow"], closeID=close_id)
    assert p.confirm() == row
    if pinned:
        f.replaced(p, "cite-origin", p.citations)
        f.replaced(p, "cite-next", p.citations, following=True)
        saved_pin = f.next_pin
        f.next_pin = None
        with patch.object(team_bridge, "exchange") as sent:
            assert p.citations() is None
            sent.assert_not_called()
        f.next_pin = saved_pin
    f.pending = False
    assert p.confirm() is None
    refs = p.citations()
    if pinned:
        assert p.citations() == refs
        assert list(map(len, state(workspace)))[:5] == [2, 2, 1, 1, 2]
    assert {(r["ml_evidence_id"], r["read_id"]) for r in refs} == {
        (author, reads["researcher"]),
        (reviewer, reads["reviewer"]),
    }
    assert (
        cc.history(f.core, current=lambda: dict(plan=f.plan, reuse=[r["author"] for r in refs]))
        == {}
    )
    f.active["writers"]["reviewer"]["session_id"] = "other"
    rebound = CacheParent(
        f.core,
        f.active,
        f.current,
        program=f.program,
        sha256=f.sha,
        workspace=workspace,
        legacy_version_only=not pinned,
    )
    assert rebound.confirm() is None
    f.active = deepcopy(f.scope)
    f.pending = True
    for k, v in (("index", 0), ("selection", "7" * 64)):
        f.active["closing"]["phoneRow"][k] = v
        assert p.confirm() is None and p.citations() is None
        f.active = deepcopy(f.scope)
    f.active["consent"]["generation"] += 1
    assert p.confirm() is None
    f.active = deepcopy(f.scope)
    f.active["writers"]["reviewer"]["session_id"] = "replacement"
    assert p.citations() is None
    f.active = deepcopy(f.scope)
    f.allowed = False
    assert p.confirm() is None and p.citations() is None
    assert cc.history(f.core, current=lambda: None) == {}
    trace = f.core.trace(f.plan["event"])
    assert len(trace["signals"]) == 3 and len(trace["evidence"]) == 2
    assert not any(
        trace[k]
        for k in (
            "approval_requests",
            "approval_decisions",
            "receipts",
            "bridge",
            "tools",
        )
    )
    return dict(
        row=row,
        refs=refs,
        consultation=answer,
        independent=vote,
        evidence=len(trace["evidence"]),
        signals=len(trace["signals"]),
        lost=lost,
        rolled_back_writes=write.call_count,
        reseals=retry.call_count,
        actions=sum(
            len(trace[k])
            for k in (
                "approval_requests",
                "approval_decisions",
                "receipts",
                "bridge",
                "tools",
            )
        ),
    )


if __name__ == "__main__":
    stage, src, workspace = sys.argv[1:]
    wire = []
    sources = []
    replaced_results = []
    exchange = team_bridge.exchange

    def audit(binary, directory, control, stdin):
        header, frame = map(json.loads, control.splitlines())
        marker = json.loads(stdin)
        assert (
            marker
            == frame["expected"]
            == dict(protocol="cottage.cache-candidate.v1", action=frame["call"]["action"])
        )
        assert frame["session_id"] == header["session_id"] and frame["sequence"] == 1
        result = exchange(binary, directory, control, stdin)
        if directory != Path(workspace):
            replaced_results.append(result)
        call = frame["call"]
        sources.append({k: call[k]["source"] for k in ("target", "origin", "next") if k in call})
        wire.append([marker["action"], header["role_id"], frame["now"], result["status"]])
        return result

    with patch.object(team_bridge, "exchange", audit):
        proof = run(stage, json.loads(Path(src).read_bytes()), Path(workspace))
    Path(os.environ["C5_HISTORY_ML_STORE"], stage + "-wire.json").write_text(
        json.dumps(wire, indent=2)
    )
    store = Path(os.environ["C5_HISTORY_ML_STORE"])
    if os.environ.get("C5_FIXTURE_SOURCE"):
        assert replaced_results == [{"status": "unavailable"}] * (9 if stage == "complete" else 0)
        origin, following = json.loads((store / "fixture-pins.json").read_text())
        for (action, *_), fields in zip(wire, sources, strict=True):
            names = ("origin", "next") if action == "citations" else ("target",)
            assert fields == {
                k: {"evidence_id": (following if k == "next" else origin)["evidence_id"]}
                for k in names
            }
    else:
        assert all(set(v) == {"revision", "digest"} for fields in sources for v in fields.values())
    print(json.dumps(proof))
