"""AC #103 cache_host driver. Use an isolated Core, real Swift desk and real AC child."""

from contextlib import closing
from copy import deepcopy
import json
import os
import sqlite3
import sys
from pathlib import Path
from unittest.mock import patch

from cottage import core
from lounge import cli, service
from test_cache_live_row import BASE, Reader, from_desk, queue_desk, swift
from test_cache_parent import Fixture, publication as republish, state


def serve(book, *steps):
    # Real run and live cycle. No model, socket server, user data or external effects.
    # The synthetic cache events have already been ingested by the host.
    book.q("UPDATE events SET processed=1")
    results = []
    opened = []

    def receive(host):
        try:
            opened.append(host.book)
            assert host.book.backend == book.backend
            results.append(steps[len(results)](host))
        except Exception as error:
            results.append(error)
            raise

    with (
        patch.object(cli, "HOME", book.home),
        patch.object(sys, "argv", ["lounge", "run", "--no-canvas"]),
        patch("lounge.connections.live_model"),
        patch.object(service, "subprocess") as processes,
        patch.object(service.shutil, "which", return_value=None),
        patch.object(service, "time"),
    ):
        processes.Popen.return_value.poll.side_effect = [None] * len(steps) + [0, 0]
        try:
            cli.main(cache_inputs=receive)
        except RuntimeError as exc:
            assert str(exc) == "socket daemon stopped"
        assert len(results) == len(steps) and not opened[0].cache_host and not opened[0].cache_work
    for result in results:
        if isinstance(result, Exception):
            raise result
    return results[-1]


def inputs(f, key, **kwargs):
    def desk():
        return dict(
            proposal=key, registration=f.active["registration"], consent=f.active["consent"]
        )

    return dict(
        desk=desk,
        owner=lambda action: f.current(action, "owner"),
        researcher=lambda action: f.current(action, "researcher"),
        reviewer=lambda action: f.current(action, "reviewer"),
        program=f.program,
        sha256=f.sha,
        workspace=f.workspace,
        **kwargs,
    )


def participate(f, entry, book):
    assert entry.read("owner") is None
    x = entry.read("researcher")
    y = entry.read("reviewer")
    assert x and y and x["body"] == y["body"]
    assert (
        x["receipt"]["evidence_id"]
        == y["receipt"]["evidence_id"]
        == entry.publication()["evidence_id"]
    )
    f.clock = 12
    assert not entry.opinion("researcher", y["receipt"]["id"], dict(forecastBytes=100))
    assert entry.opinion("researcher", x["receipt"]["id"], dict(forecastBytes=100))
    f.clock = 13
    vote = dict(vote="disagree", reason="Candidate is still in use", prediction="moved")
    assert entry.opinion("reviewer", y["receipt"]["id"], vote)
    assert not entry.consult("reviewer", dict(kind="request"))
    assert not state(f.workspace)[2]
    request = entry.consult("researcher", dict(kind="request"))
    ident = request["receipt"]["id"]
    f.clock = 14
    seen = entry.consult("reviewer", dict(kind="read", consultation_id=ident))
    assert seen["opinion"] == {"forecastBytes": 100}
    assert not book.q(
        "SELECT 1 FROM store_items WHERE ns='cache.host' AND json_extract(data,'$.reply') IS NOT NULL"
    )
    f.clock = 15
    reply = dict(kind="reply", consultation_id=ident, value=vote, citation=seen["citation"])
    assert not entry.consult("reviewer", dict(reply, citation=[]))
    assert entry.consult("reviewer", reply)["stage"] == "replied"
    assert entry.consult("reviewer", reply)["stage"] == "replied"


def run(stage, src, workspace):
    if stage != "complete":
        return {"stage": stage}
    folder = Path(os.environ["C5_HISTORY_ML_STORE"])
    engine = os.environ["C5_HISTORY_ML_ENGINE"]
    book = core.Core(folder / "lounge.db", engine)
    ids = [
        book.ingest(dict(source="paste", kind="user_share", subject=k))[1]["id"]
        for k in ("synthetic K", "synthetic K2")
    ]
    f = Fixture(folder, Path(workspace), json.loads(Path(src).read_bytes()), *ids)
    with swift(folder, "start") as (proposal, send, call):
        f.grant["phoneRow"] = {k: proposal[k] for k in ("offer", "selection", "index")}
        f.plan["seq"] = proposal["seq"]
        f.active = deepcopy(f.scope)
        f.next_pin = None

        def enroll(host):
            nonlocal entry, ready
            book = host.book
            assert not from_desk(book, "proposed", proposal)
            assert not host.register(**inputs(f, proposal), resume=True)
            entry = host.register(**inputs(f, proposal, reopen=lambda _: False))
            assert entry and not entry.read("researcher")
            with patch.dict(f.active["consent"], generation=2):
                assert not from_desk(book, "proposed", proposal)
            assert not from_desk(book, "proposed", dict(proposal, binding="other"))
            ready = queue_desk(book, "proposed", proposal)

        def start(host):
            book = host.book
            # The preceding real service cycle consumed this registration's key.
            assert ready() == {"ready": True}
            participate(f, entry, book)
            f.phase, f.clock = "closing", 16
            # Lose the reply after ML commit and before AC confirmation.
            assert from_desk(book, "closedRow", proposal) is None
            assert [len(x) for x in state(f.workspace)[:5]] == [2, 2, 1, 1, 2]
            assert state(f.workspace)[3][0][-2:] == (None, None)
            return entry.publication()

        entry = ready = None
        publication = serve(book, enroll, start)
        book = core.Core(folder / "lounge.db", engine)

        # Same document and revision, but published again under another AC ID.
        fork = folder / "changed"
        fork.mkdir()
        with (
            closing(sqlite3.connect(f.workspace / "team.sqlite3")) as srcdb,
            closing(sqlite3.connect(fork / "team.sqlite3")) as dest,
        ):
            srcdb.backup(dest)
        changed = republish(fork, f.scope["target"], 17, republish=True)
        assert (
            changed["version"] == publication["version"]
            and changed["evidence_id"] != publication["evidence_id"]
        )

        def changed_source(host):
            options = inputs(f, proposal)
            options["workspace"] = fork
            entry = host.register(**options, resume=True)
            assert entry and entry.publication() == publication
            before = state(fork)
            assert not from_desk(host.book, "closedRow", proposal)
            assert state(fork) == before
            return True

        with patch.object(f, "phase", "closed"), patch.object(f, "clock", 17):
            assert serve(book, changed_source)

        def resume(host):
            book = host.book

            def reopen(close):
                assert close["plan"] == f.plan
                f.phase, f.clock = "closed", 17
                return True

            entry = host.register(**inputs(f, proposal, reopen=reopen), resume=True)
            assert entry and entry.publication() == publication
            key = from_desk(book, "closedRow", proposal)
            assert key and from_desk(book, "closedRow", proposal) == key
            assert [len(x) for x in state(f.workspace)[:5]] == [2, 2, 1, 1, 2]
            assert state(f.workspace)[3][0][-2] == key["row"]["closeID"]
            return key["row"]

        pin = serve(book, resume)
        send(json.dumps(pin))
        send("answer")

    f.pending, f.clock = False, 31
    book = core.Core(folder / "lounge.db", engine)
    with swift(folder, "restart") as (again, send, call):
        assert again == f.grant["phoneRow"]
        send(json.dumps(pin))
        assert call("replay") == "moved" and call("counts") == [0, 0]
        reader = Reader()

        def observe(host):
            nonlocal delivered, entry, b, result
            book = host.book
            access = dict(
                physical_id="workspace",
                pin=pin,
                execution=f.grant["execution"],
                plan=f.plan,
                approved=True,
                canRead=True,
                observer="watch",
                source="origin",
                destination="destination",
            )

            def owner(action):
                live = f.current(action, "owner")
                if action == "live_row":
                    live.update(row_access=access, now_ms=BASE + 4000, publication=publication)
                return live

            def read(method, expected, nonce):
                assert expected == pin
                return call(method + " " + nonce)

            options = inputs(
                f,
                proposal,
                completed=lambda k, n: read("read", k, n),
                cited=lambda k, n: read("cite", k, n),
                observer=reader,
                now=lambda: BASE + 4000,
            )
            options["owner"] = owner
            assert host.register(**options, resume=True)

            def note(key=proposal):
                return from_desk(book, "team", key)

            with patch.dict(publication, evidence_id=changed["evidence_id"]):
                assert not note() and not reader.calls
            with patch.dict(access, canRead=False):
                assert not note() and not reader.calls
            with patch.object(core, "stamp", return_value="2023-11-14T22:13:25.000Z"):
                first = note()
            assert first and first == note() and len(reader.calls) == 3
            result = first["note"]
            (folder / "first-note.json").write_text(json.dumps(result, sort_keys=True))
            assert result["reading"] == dict(
                agent="watch", movedBytes=8388625, freeBytes=107, changeBytes=16, creditedBytes=0
            )
            assert result["parts"][1]["answered"] == "viewer" and not result["owner"]
            with patch.dict(f.active["registration"], generation=2):
                assert not note()
            with patch.object(f, "allowed", False):
                assert not note()
            b = call("next")
            assert b.pop("pinned")
            b["index"] = 0
            f.following["plan"]["seq"] = b["seq"]
            scope = deepcopy(f.scope)
            scope["target"] = f.following
            scope["closing"].update(
                plan=f.following["plan"],
                execution="second-execution",
                phoneRow={k: b[k] for k in ("offer", "index", "selection")},
            )

            def owner_b(action):
                return dict(f.current(action, "owner"), scope=scope, phase="planning", pending=True)

            def following():
                if f.next_pin is None:
                    return None
                return dict(
                    allowed=True,
                    physical_id="workspace",
                    following=f.following,
                    following_publication=f.next_pin,
                    at=b["at"],
                    roles=dict(owner=["viewer"], advisor=["advisor"]),
                    denied=[],
                    origins=[f.plan["event"]],
                )

            entry = host.register(**dict(inputs(f, b, following=following), owner=owner_b))
            assert entry and from_desk(book, "proposed", b)
            assert not note(b)
            f.next_pin = entry.publication()
            assert f.next_pin and f.next_pin != publication
            delivered = queue_desk(book, "team", b)

        def check_delivery(host):
            book = host.book
            second = delivered()

            def note(key=proposal):
                return from_desk(book, "team", key)

            assert second and second == note(b)
            next_note = second["note"]
            assert (
                next_note["owner"]["errorBytes"] == 7 and next_note["advisor"]["agent"] == "advisor"
            )
            assert (
                next_note["reading"] == result["reading"] and next_note["parts"] == result["parts"]
            )
            (folder / "next-note.json").write_text(json.dumps(next_note, sort_keys=True))
            with patch.dict(f.active["consent"], generation=2):
                assert not note(b)
            assert call("restore") == "putBack"
            assert (
                not note(b) and not note() and call("counts") == [0, 0] and len(reader.calls) == 3
            )
            host.revoke(b["offer"])
            assert entry.publication() is None and not note(b)
            return next_note

        delivered = entry = b = result = None
        result = serve(book, observe, check_delivery)
        return dict(
            engine=engine,
            observed=result["reading"],
            owner=result["owner"],
            advisor=result["advisor"],
            replay_effects=0,
            after_restore="held",
            after_revocation="held",
        )


def test_no_enrolment_or_replay_authority(tmp_path):
    """Exercise live defaults in ordinary CI too. No AC workspace or model required."""
    from lounge import cache_host

    for mode in ("live", "replay"):
        book = core.Core(tmp_path / mode / "lounge.db", "ref")
        seen = []

        def receive(host):
            seen.append(host)
            raise ValueError("no verified pairing")

        cache_host.connect(book, receive)
        with (
            patch("lounge.connections.live_model"),
            patch.object(service, "subprocess") as processes,
            patch.object(service, "time"),
        ):
            processes.Popen.return_value.poll.side_effect = [None, 0, 0]
            try:
                service.run(book, mode, canvas=False)
            except RuntimeError as exc:
                assert str(exc) == "socket daemon stopped"
            assert len(seen) == int(mode == "live")
            assert not book.cache_host and not book.cache_work and not book.cache_inputs
            assert not book.q("SELECT 1 FROM store_items WHERE ns='cache.host'")


if __name__ == "__main__":
    print(json.dumps(run(*sys.argv[1:])))
