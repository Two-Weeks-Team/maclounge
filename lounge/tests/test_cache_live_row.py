"""AC cache_host companion. ROW_EXE runs the isolated Swift virtual-filesystem fixture."""

import json
import os
import subprocess
import sys
from contextlib import contextmanager
from pathlib import Path
from unittest.mock import patch

from cottage import core
from lounge.cache_assignment_parent import AssignmentParent, observe_move
from test_cache_assignment_parent import stats
from test_cache_parent import Fixture, state

BASE = 1700000000000


@contextmanager
def swift(folder, mode):
    with subprocess.Popen(
        [os.environ["ROW_EXE"], folder, mode],
        cwd=Path(os.environ["ROW_EXE"]).parent,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=True,
    ) as proc:

        def send(line):
            print(line, file=proc.stdin, flush=True)

        def call(line):
            send(line)
            return json.loads(proc.stdout.readline())

        try:
            yield dict(json.loads(proc.stdout.readline()), index=0), send, call
        finally:
            proc.stdin.close()
            assert proc.wait(timeout=10) == 0


class Reader:
    mac, actor = "mac-a", "watch"

    def __init__(self):
        self.calls = []

    def fingerprint(self, location):
        self.calls.append(location)
        return {"origin": "absent", "destination": "fixture-basis-fingerprint"}[location]

    def free_bytes(self, volume):
        self.calls.append(volume)
        assert volume == "fixture-volume"
        return 107


def run(stage, src, workspace):
    folder = Path(os.environ["C5_HISTORY_ML_STORE"])
    if stage != "complete":
        return {"stage": stage}
    engine = os.environ["C5_HISTORY_ML_ENGINE"]
    book = core.Core(folder / "db", engine)
    ids = [
        book.ingest(dict(source="paste", kind="user_share", subject=k))[1]["id"]
        for k in ("synthetic K", "synthetic K2")
    ]
    f = Fixture(folder, Path(workspace), json.loads(Path(src).read_bytes()), *ids)
    case = os.environ["ROW_CASE"]
    with swift(folder, "start") as (phone, send, call):
        f.grant["phoneRow"] = phone
        # The only proposal in an initially empty, serial fixture ledger.
        f.plan["seq"] = json.loads((folder / "book.json").read_bytes())["hostSequence"]
        f.bind_fixture(stage)
        p = f.reopen()
        assert isinstance(f.core.db, core._core.Database) == (engine == "rust")
        reads = {k: p.read(k)["receipt"]["id"] for k in f.scope["writers"]}
        f.clock = 12
        assert p.opinion("researcher", reads["researcher"], dict(forecastBytes=100))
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
        pin = p.confirm()
        assert pin and pin["closeID"] == key
        send(json.dumps(pin))
        assert call("read") is None
        send("partial" if case == "partial" else "answer")
        # Deliberately do not consume the first reply. Restart from the committed ledgers.
    assert json.loads((folder / "counts.json").read_bytes()) == [1, 1]
    f.pending, f.clock = False, 31
    p = f.reopen()
    original = stats(f)
    ac = state(f.workspace)
    assert len(original[0]["evidence"]) == 2
    with swift(folder, "restart") as (again, send, call):
        assert again == phone
        send(json.dumps(pin))
        outcome = call("replay")
        assert call("counts") == [0, 0]
        receipt = call("read")
        (folder / "swift.json").write_text(json.dumps(receipt, sort_keys=True))
        if case == "before":
            assert set(receipt) == {
                "offer",
                "index",
                "selection",
                "closeID",
                "movedBytes",
                "beforeBytes",
                "afterBytes",
            }
            assert call("restore") == "putBack" and call("read") is None
            # A stale test host could previously re-supply the pre-D2 projection.
            h = dict(
                plan=f.plan,
                row=receipt,
                approved=True,
                canRead=True,
                source="origin",
                destination="destination",
                observer="watch",
                seq=2,
                through=2,
                finishedAt=BASE + 20,
                **{k: f.grant[k] for k in ("actor", "execution", "session")},
                offer=phone["offer"],
                index=0,
            )
            stale = observe_move(p, current=lambda: h, observer=Reader(), now=lambda: BASE + 30)
            assert stale
            return dict(
                old_fields=sorted(receipt),
                stale_after_d2=bool(stale),
                caller_finished=BASE + 20,
                replay=outcome,
            )
        return check(f, p, call, receipt, original, ac, case, outcome, pin)


def check(f, p, call, receipt, original, ac, case, outcome, pin):
    from lounge.cache_live_row import live_row

    access = dict(
        physical_id="workspace",
        pin=pin,
        execution=f.grant["execution"],
        plan=dict(f.plan),
        approved=True,
        canRead=True,
        observer="watch",
        source="origin",
        destination="destination",
    )

    def current(action, role):
        s = f.current(action, role)
        if action == "live_row":
            s.update(row_access=access, now_ms=BASE + 4000)
        return s

    p.current = current

    def get(expected, nonce):
        assert expected == pin
        return call("read " + nonce)

    reader = Reader()

    def observe(provider=get):
        with patch.object(core, "stamp", return_value="2023-11-14T22:13:25.000Z"):
            return observe_move(
                p,
                current=lambda: live_row(p, read=provider),
                observer=reader,
                now=lambda: BASE + 4000,
            )

    if case == "partial":
        assert outcome == "partial" and receipt is None and observe() is None
        assert stats(f) == original and state(f.workspace) == ac and not reader.calls
        return dict(partial=True, imported=0)

    assert outcome == "moved" and receipt["row"]["movedBytes"] == 8388625
    assert receipt["proposedAt"] == BASE - 1000 and receipt["startedAt"] == BASE + 1000
    assert receipt["finishedAt"] == BASE + 2000 and receipt["seq"] == receipt["through"] == 2
    assert receipt["proposedSeq"] == 1
    assert all(call(k) is None for k in ("volume", "missing", "swapped", "off", "changed"))
    assert observe(lambda *_: receipt) is None
    for bad in [
        dict(index=1),
        dict(selection="f" * 64),
        dict(offer="other"),
        dict(closeID="other"),
    ]:

        def wrong(pin, nonce):
            r = get(pin, nonce)
            return dict(r, row=dict(r["row"], **bad))

        assert observe(wrong) is None
    for change in [
        dict(seq=3),
        dict(through=3),
        dict(proposedSeq=None),
        dict(finishedAt=BASE),
        dict(startedAt=BASE),
        dict(finishedAt=BASE + 4000),
    ]:
        assert observe(lambda k, n: dict(get(k, n), **change)) is None
    assert observe(lambda *_: None) is None
    for bad in [
        dict(approved=False),
        dict(canRead=False),
        dict(physical_id="elsewhere"),
        dict(plan=dict(f.plan, volume="other")),
        dict(execution="other"),
        dict(pin=dict(pin, index=1)),
    ]:
        with patch.dict(access, bad):
            assert observe() is None
    for actor in ("fixture-app", "viewer", "advisor"):
        with patch.dict(access, observer=actor), patch.object(reader, "actor", actor):
            assert observe() is None
    for scope in ("registration", "consent"):
        with patch.dict(f.active[scope], generation=2):
            assert observe() is None

    def revoke(k, n):
        item = get(k, n)
        f.allowed = False
        return item

    assert observe(revoke) is None and not f.allowed
    f.allowed = True
    assert not reader.calls and stats(f) == original and state(f.workspace) == ac
    if case == "gap":
        assert call("watermark") == 3 and call("read") is None
        assert observe() is None and observe(lambda *_: receipt) is None
        assert not reader.calls and stats(f) == original and state(f.workspace) == ac
        return dict(newer_sequence=True, imported=0)
    if case == "restore":
        assert call("restore") == "putBack" and call("read") is None
        assert observe() is None and observe(lambda *_: receipt) is None
        assert not reader.calls and stats(f) == original and state(f.workspace) == ac
        return dict(restored=True, imported=0, delayed="held")
    if case == "revoke":

        def interrupted(alias):
            f.allowed = False
            return Reader.fingerprint(reader, alias)

        with patch.object(reader, "fingerprint", side_effect=interrupted):
            assert observe() is None
        assert reader.calls == ["origin"] and state(f.workspace) == ac
        after = stats(f)
        assert len(after[0]["evidence"]) == 3 and after[0]["signals"] == original[0]["signals"]
        return dict(read_calls=1, imported=1, read_back=0)
    observed = observe()
    assert observed
    d = observed["detail"]
    assert (d["beforeBytes"], d["freeBytes"], d["deltaBytes"], d["creditedBytes"]) == (
        91,
        107,
        16,
        0,
    )
    assert reader.calls == ["origin", "destination", "fixture-volume"]
    assert len(stats(f)[0]["evidence"]) == 4 and d["seq"] == 3
    # Reopen the actual ML ledger and use the same fresh read for both consumers.
    p = f.reopen()
    p.current = current
    before = stats(f)
    assert observe() is None and len(reader.calls) == 3 and before == stats(f)
    event = f.plan["event"]
    following = dict(
        allowed=True,
        physical_id="workspace",
        following=f.following,
        following_publication=f.next_pin,
        at=BASE + 6000,
        roles=dict(owner=["viewer"], advisor=["advisor"]),
        denied=[],
        origins=[event],
    )
    service = AssignmentParent(
        f.core, current=lambda: following, origins={event: (p, lambda: live_row(p, read=get))}
    )
    saved = service.propose()
    assert saved and saved["detail"]["owner"]["errorBytes"] == 7
    assert service.recipients(saved["id"]) == dict(owner="viewer", advisor="advisor")
    assert service.propose() == saved
    old = stats(f)
    assert len(old[0]["signals"]) == 4 and len(old[1]["signals"]) == 1
    with patch.dict(access, canRead=False):
        assert service.recipients(saved["id"]) is None
    assert call("restore") == "putBack" and call("read") is None
    assert service.recipients(saved["id"]) is None and observe() is None
    assert call("counts") == [0, 0] and old == stats(f) and ac == state(f.workspace)
    (f.folder / "observed.json").write_text(json.dumps(d, sort_keys=True))
    (f.folder / "selection.json").write_text(json.dumps(saved, sort_keys=True))
    return dict(
        outcome=outcome,
        observer=d["readBy"],
        measured=d["freeBytes"],
        delta=d["deltaBytes"],
        credited=d["creditedBytes"],
        move_seq=receipt["seq"],
        read_seq=d["seq"],
        routed=1,
        after_d2="held",
        repeat_moves=0,
    )


if __name__ == "__main__":
    print(json.dumps(run(*sys.argv[1:])))
