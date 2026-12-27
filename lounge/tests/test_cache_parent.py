"""Offline companion to AC tests/cache_host.rs, run via C5_HOST_DRIVER only."""

import hashlib
import json
import os
import sys
from copy import deepcopy
from pathlib import Path
from unittest.mock import patch

from cottage.core import Core
from lounge import cache_contribution as cc, team_bridge
from lounge.cache_parent import CacheParent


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
                offer="a09bbf86-83ac-4c6a-b5bf-38b378e9d96e", index=1, selection="8" * 64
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
    results = {role: p.read(role) for role in f.scope["writers"]}
    assert all(results.values()), results
    reads = {role: r["receipt"]["id"] for role, r in results.items()}
    assert results["researcher"]["body"] == results["reviewer"]["body"]
    f.clock = 12
    forecast = dict(forecastBytes=104857600)
    vote = dict(vote="disagree", reason="Candidate is still in use")
    assert p.opinion("reviewer", reads["researcher"], vote) is None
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
    req = p.consult(reads, request)
    assert req["stage"] == "requested"
    key = req["receipt"]["id"]
    f.clock = 14
    seen = p.consult(reads, dict(kind="read", consultation_id=key))
    assert seen["stage"] == "read" and seen["opinion"] == forecast
    f.clock = 15
    reply_vote = dict(vote="disagree", reason="Candidate evidence is incomplete")
    step = dict(kind="reply", consultation_id=key, value=reply_vote, citation=seen["citation"])
    assert (
        p.consult(reads, dict(step, citation=[step["citation"][0] ^ 1] + step["citation"][1:]))
        is None
    )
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
        f.core, f.active, f.current, program=f.program, sha256=f.sha, workspace=workspace
    )
    f.phase = "closed"
    assert other.confirm() is None and other.citations() is None
    f.active = deepcopy(f.scope)
    f.phase, f.clock = "closed", 17
    assert p.citations() is None
    assert p.consult(reads, step) == answer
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
    f.pending = False
    assert p.confirm() is None
    refs = p.citations()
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
        f.core, f.active, f.current, program=f.program, sha256=f.sha, workspace=workspace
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
        trace[k] for k in ("approval_requests", "approval_decisions", "receipts", "bridge", "tools")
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
            for k in ("approval_requests", "approval_decisions", "receipts", "bridge", "tools")
        ),
    )


if __name__ == "__main__":
    stage, src, workspace = sys.argv[1:]
    wire = []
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
        wire.append([marker["action"], header["role_id"], frame["now"], result["status"]])
        return result

    with patch.object(team_bridge, "exchange", audit):
        proof = run(stage, json.loads(Path(src).read_bytes()), Path(workspace))
    Path(os.environ["C5_HISTORY_ML_STORE"], stage + "-wire.json").write_text(
        json.dumps(wire, indent=2)
    )
    print(json.dumps(proof))
