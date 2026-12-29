"""AC cache_host companion. ROW_EXE runs the isolated Swift virtual-filesystem fixture."""

import json
import os
import subprocess
import sys
from contextlib import contextmanager
from copy import deepcopy
from pathlib import Path
from unittest.mock import patch

from cottage import core
from lounge.cache_assignment_parent import AssignmentParent, observe_move
from lounge.cache_work import CacheWork, Task, respond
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


def from_desk(book, action, proposal):
    from lounge.daemon import drain

    receive = queue_desk(book, action, proposal)
    drain(book)
    return receive()


def queue_desk(book, action, proposal):
    from lounge.host_transport import generation

    token = generation(Path(book.file).parent)
    ref = core.uid()
    frame = dict(
        id=ref,
        v=1,
        ts=core.stamp(),
        type="cache_work",
        body=dict(action=action, generation=token, key=proposal),
    )
    book.q("INSERT INTO inbox VALUES(?,?)", ref, json.dumps(frame))

    def receive():
        assert not book.q("SELECT 1 FROM inbox WHERE data!=''")
        answers = [
            json.loads(data)
            for (data,) in book.q(
                "SELECT body_json FROM bridge_queue WHERE kind='cache_work_reply'"
            )
            if json.loads(data)["ref"] == ref
        ]
        if not answers:
            return None
        (answer,) = answers
        assert answer.pop("generation") == token and answer.pop("ref") == ref
        return answer

    return receive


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
    with swift(folder, "start") as (proposal, send, call):
        phone = {k: proposal[k] for k in ("offer", "selection", "index")}
        f.grant["phoneRow"] = phone
        # The only proposal in an initially empty, serial fixture ledger.
        f.plan["seq"] = json.loads((folder / "book.json").read_bytes())["hostSequence"]
        # The host can only pin the actual open publication. No "latest" lookup on resume.
        f.active = deepcopy(f.scope)
        f.next_pin = None
        p = f.reopen()
        assert proposal["seq"] == f.plan["seq"] and proposal["at"] == BASE - 1000
        # The socket supplies only a lookup key. No trusted host means no result.
        frame = dict(id="first", body=dict(action="proposed", generation="g", key=proposal))
        assert respond(f.core, frame, "g") is None
        service = CacheWork.attach(f.core, lambda offer: Task(p, proposal, save_publication=save))

        def save(pin):
            nonlocal p
            assert "publication" not in f.scope
            f.scope["publication"] = pin
            f.active = deepcopy(f.scope)
            p = type(p)(
                f.core, f.scope, f.current, program=f.program, sha256=f.sha, workspace=f.workspace
            )
            return True

        assert respond(f.core, frame, "old") is None
        assert from_desk(f.core, "proposed", proposal) == {"ready": True}
        assert respond(f.core, frame, "g")["ready"]
        assert p.publication() is None
        assert service.lookup("proposed", dict(proposal, seq=999)) is None
        f.proposal = proposal
        assert isinstance(f.core.db, core._core.Database) == (engine == "rust")
        opened = {k: p.read(k) for k in f.scope["writers"]}
        assert opened["researcher"]["body"] == opened["reviewer"]["body"]
        reads = {k: r["receipt"]["id"] for k, r in opened.items()}
        assert all(
            r["receipt"]["evidence_id"] == f.scope["publication"]["evidence_id"]
            for r in opened.values()
        )
        f.clock = 12
        assert p.opinion("researcher", reads["researcher"], dict(forecastBytes=100))
        f.clock = 13
        assert p.opinion(
            "reviewer",
            reads["reviewer"],
            dict(vote="disagree", reason="Candidate is still in use", prediction="moved"),
        )
        f.answer = None
        if case in ("next", "reviewer"):
            req = p.consult(reads, {"kind": "request"})
            key = req["receipt"]["id"]
            f.clock = 14
            seen = p.consult(reads, dict(kind="read", consultation_id=key))
            assert seen["opinion"] == dict(forecastBytes=100)
            f.clock = 15
            reply = dict(
                kind="reply",
                consultation_id=key,
                citation=seen["citation"],
                value=dict(vote="disagree", reason="Candidate is still in use", prediction="moved"),
            )
            assert p.consult(reads, dict(reply, citation=[])) is None
            f.answer = p.consult(reads, reply)
            assert f.answer and f.answer == p.consult(reads, reply)
            assert f.answer["stage"] == "replied" and f.answer["receipt"] == req["receipt"]
            f.reads = reads
            assert len(state(f.workspace)[2]) == 1
        f.phase, f.clock = "closing", 16

        def closed(close):
            f.phase, f.clock = "closed", 17
            return True

        service.resolve = lambda offer: Task(p, proposal, reads=reads, reopen=closed)
        if case in ("next", "reviewer"):
            # Lost local acknowledgement after the AC seal and ML commit.
            assert p.commit(reads)
            p = f.reopen()
            service = CacheWork(f.core, lambda offer: Task(p, proposal, reads=reads, reopen=closed))
        f.core.cache_work = service
        pin = from_desk(f.core, "closedRow", proposal)["row"]
        assert pin and pin == service.lookup("closedRow", proposal)["row"]
        assert len(state(f.workspace)[3]) == 1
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
        # The arrival is not confirmed, so C4 now says it does not know where the folder is (#79).
        # Either way this is no successful move: nothing is imported or read.
        assert outcome == "unknown" and receipt is None and observe() is None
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
    if case == "late":
        # B is offered before anyone read A. A's first reading must not happen afterwards.
        b = call("next")
        assert b and b["seq"] == receipt["through"] + 1 and call("read") is None
        assert observe() is None and not reader.calls and stats(f) == original
        service = following_service(f, p, call, pin, b, case)
        assert service.propose() is None
        assert call("counts") == [0, 0] and stats(f) == original and state(f.workspace) == ac
        return dict(late=True, imported=0, proposals=0, b_seq=b["seq"])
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
    if case in ("next", "reviewer"):
        task = Task(
            p,
            f.proposal,
            reads=f.reads,
            completed=get,
            cited=lambda _, nonce: call("cite " + nonce),
            observer=reader,
            now=lambda: BASE + 4000,
            consultation=lambda: f.answer,
        )
        desk = CacheWork.attach(f.core, lambda offer: task)
        with patch.object(core, "stamp", return_value="2023-11-14T22:13:25.000Z"):
            result = from_desk(f.core, "team", f.proposal)
            assert result and result["note"]["reading"]["agent"] == "watch"
            assert result["note"]["parts"][1]["answered"] == "viewer"
            assert desk.lookup("team", f.proposal) == result
        (observed,) = f.core.data(
            "SELECT data FROM signals WHERE event=? AND json_extract(data,'$.kind')='cache_readback'",
            f.plan["event"],
        )
    else:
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
    if case in ("next", "reviewer", "empty", "unavailable"):
        return check_next(f, p, call, pin, receipt, d, reader, case, current, access)
    b = call("next")
    service = following_service(f, p, call, pin, b, case)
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


def following_service(f, p, call, pin, b, case, roles=None, models=None):
    """B, a real second C4 offer, with its own saved number, time and publication."""
    from lounge.cache_live_row import live_row

    f.following["plan"]["seq"] = b["seq"]
    # Separate proposal, same registration. Only B's open planning context may ask for B.
    plan_b = deepcopy(f.scope)
    del plan_b["publication"]
    plan_b["target"] = f.following
    plan_b["closing"].update(
        plan=f.following["plan"],
        execution="second-execution",
        phoneRow=dict(offer=b["offer"], index=0, selection=b["selection"]),
    )
    with (
        patch.object(f, "active", plan_b),
        patch.object(f, "scope", plan_b),
        patch.object(f, "phase", "planning"),
        patch.object(f, "pending", True),
    ):
        f.next_pin = type(p)(
            p.book, plan_b, f.current, program=f.program, sha256=f.sha, workspace=f.workspace
        ).publication()
    assert f.next_pin and f.next_pin["evidence_id"] != f.scope["publication"]["evidence_id"]
    following = dict(
        allowed=True,
        physical_id="workspace",
        following=f.following,
        following_publication=f.next_pin,
        at=b["at"],
        roles=roles or dict(owner=["viewer"], advisor=["advisor"]),
        denied=[],
        origins=[f.plan["event"]],
        models=models or dict(viewer="model-1", advisor="model-2"),
    )

    def cite(expected, nonce):
        assert expected == pin
        return call("cite " + nonce)

    def get(expected, nonce):
        assert expected == pin
        return call("read " + nonce)

    if os.environ.get("C5_CITE") == "strict":
        # The only provider before the change: the first-reading lookup.
        row = lambda: live_row(p, read=get)  # noqa: E731
    else:
        row = lambda: live_row(p, read=cite, later=True)  # noqa: E731
    service = AssignmentParent(
        f.core, current=lambda: following, origins={f.plan["event"]: (p, row)}
    )
    plan_b["publication"] = f.next_pin

    def active_b(action, role):
        live = f.current(action, role)
        live.update(scope=plan_b, phase="planning", pending=True)
        return live

    service.b = type(p)(
        p.book, plan_b, active_b, program=f.program, sha256=f.sha, workspace=f.workspace
    )
    service.following = following
    service.row = row
    service.strict = AssignmentParent(
        f.core,
        current=lambda: following,
        origins={f.plan["event"]: (p, lambda: live_row(p, read=get))},
    )
    return service


def team_note(p, d, saved, row, reads, asked):
    """What the iPhone may be told, from the committed rows and a ledger-only row."""
    from lounge.cache_team_note import explain

    receipt = row()
    note = explain(p, row=receipt, assignment=saved)
    assert note == dict(
        parts=[
            dict(agent="viewer", role="researcher", forecastBytes=100),
            dict(
                agent="advisor",
                role="reviewer",
                vote="disagree",
                prediction="moved",
            ),
        ],
        reading=dict(
            agent="watch", movedBytes=8388625, freeBytes=107, changeBytes=16, creditedBytes=0
        ),
        owner=dict(agent="viewer", reason="forecastCompared", errorBytes=7),
        advisor=dict(agent="advisor", reason="reviewMatched"),
    ), note
    # Two separate opinions never read as a request and its answer.
    assert asked["stage"] == "replied"
    other = dict(asked, receipt=dict(asked["receipt"], review_read_id=reads["reviewer"] + 1))
    assert (
        explain(p, row=receipt, assignment=saved, consultation=asked, reads=reads)["parts"][1][
            "answered"
        ]
        == "viewer"
    )
    for consultation, given in ((other, reads), (asked, None), (dict(asked, stage="read"), reads)):
        assert (
            "answered"
            not in explain(
                p, row=receipt, assignment=saved, consultation=consultation, reads=given
            )["parts"][1]
        )
    # Another row, or none at all: no reading is shown.
    assert explain(p, row=dict(receipt, index=1), assignment=saved)["reading"] is None
    assert explain(p, row=None, assignment=saved)["reading"] is None
    return explain(p, row=receipt, assignment=saved, consultation=asked, reads=reads)


def check_next(f, p, call, pin, receipt, d, reader, case, current, access):
    # A's reading is recorded. Only now does the Mac offer B, which takes the next number.
    b = call("next")
    assert b and b["seq"] == receipt["through"] + 1 == 3
    assert b["pinned"] or os.environ.get("C5_CITE") == "strict"
    assert b["at"] > d["measuredAt"] and call("read") is None

    # Only the parent's permission to reuse contributions changes. The child
    # still verifies the actual publication, appointments and consultation.
    def limited(action, role):
        live = current(action, role)
        if action == "citations":
            live["authors"] = [] if case == "empty" else ["advisor"]
        return live

    if case in ("empty", "reviewer"):
        p.current = limited
    service = following_service(f, p, call, pin, b, case)
    before = stats(f)
    if case == "unavailable":
        # The origin's source was published again after the close: the owner cannot answer.
        f.replaced(p, "republished", service.propose)
        assert stats(f) == before and call("counts") == [0, 0]
        return dict(b_seq=b["seq"], unavailable="held", proposals=0)
    if case in ("next", "reviewer", "empty"):
        key = dict(b, index=0)
        del key["pinned"]

        def resolve(offer):
            if offer == key["offer"]:
                return Task(service.b, key, assignment=service)
            if offer == f.proposal["offer"]:
                return Task(p, f.proposal, reads=f.reads, consultation=lambda: f.answer)

        bdesk = CacheWork.attach(f.core, resolve)
        assert bdesk.lookup("proposed", key)
        assert bdesk.lookup("team", dict(key, binding="other")) is None
        bnote = from_desk(f.core, "team", key)
        if case == "empty":
            assert (
                bnote
                and not bnote["note"]["parts"]
                and bnote["note"]["owner"]["reason"] == "noExperience"
            )
        elif case == "reviewer":
            assert bnote and bnote["note"]["parts"] == [
                dict(agent="advisor", role="reviewer", vote="disagree", prediction="moved")
            ]
            assert bnote["note"]["owner"] == dict(agent=None, reason="noExperience")
            assert bnote["note"]["advisor"] == dict(agent="advisor", reason="reviewMatched")
            assert bnote["note"]["reading"]["agent"] == "watch"
            assert '"viewer"' not in json.dumps(bnote)
        else:
            assert bnote and bnote["note"]["owner"]["agent"] == "viewer"
        assert bdesk.lookup("team", key) == bnote
    saved = service.propose()
    assert saved, "B got no owner or advisor from A's recorded experience"
    detail = saved["detail"]
    if case == "empty":
        assert detail["owner"]["reason"] == detail["advisor"]["reason"] == "no_relevant_experience"
        assert detail["proposalsUsingExperience"] == 0
        assert service.recipients(saved["id"]) == {}
        return dict(b_seq=b["seq"], citations="ok-empty", owner=None, advisor=None)
    if case == "reviewer":
        assert service.recipients(saved["id"]) == dict(advisor="advisor")
        refs = p.citations()
        assert [ref["author"] for ref in refs] == ["advisor"]
        (f.folder / "reviewer-refs.json").write_text(json.dumps(refs, sort_keys=True))
        assert call("counts") == [0, 0] and len(reader.calls) == 3
        (f.folder / "next-note.json").write_text(json.dumps(bnote["note"], sort_keys=True))
        return dict(b_seq=b["seq"], advisor="advisor", consultation=f.answer["stage"], owner=None)

    owner, advisor = detail["owner"], detail["advisor"]
    assert (owner["selected"], owner["reason"], owner["errorBytes"]) == (
        "viewer",
        "forecast_compared",
        7,
    )
    assert (advisor["selected"], advisor["reason"]) == ("advisor", "review_matched")
    assert owner["readBy"] == advisor["readBy"] == d["readBy"] == "watch"
    assert owner["seq"] == d["seq"] == receipt["seq"] + 1 and detail["at"] == b["at"]
    assert service.recipients(saved["id"]) == dict(owner="viewer", advisor="advisor")
    note = team_note(p, d, saved, service.row, f.reads, f.answer)
    desk = CacheWork(
        f.core,
        lambda offer: Task(
            p,
            f.proposal,
            reads=f.reads,
            cited=lambda pin, nonce: call("cite " + nonce),
            consultation=lambda: f.answer,
        ),
    )
    assert bnote == {"note": note}
    assert desk.lookup("team", f.proposal) == {"note": dict(note, owner=None, advisor=None)}
    with patch.dict(access, canRead=False):
        assert desk.lookup("team", f.proposal) is None
    assert desk.lookup("team", dict(f.proposal, index=1)) is None
    # Citing reads neither the volume nor A's row again and moves nothing.
    assert len(reader.calls) == 3 and call("counts") == [0, 0]
    assert service.propose() == saved
    # Narrow the same B before restoring A or changing either source. Do not
    # display or rewrite the previous two-role selection.
    unchanged = stats(f)
    with patch.object(p, "current", limited):
        refs = p.citations()
        assert [ref["author"] for ref in refs] == ["advisor"]
        (f.folder / "reviewer-refs.json").write_text(json.dumps(refs, sort_keys=True))
        assert service.recipients(saved["id"]) is None
        assert bdesk.lookup("team", key) is None
        assert stats(f) == unchanged and call("counts") == [0, 0]
    assert bdesk.lookup("team", key) == bnote
    # Another model name for the same agents keeps the same subjects and evidence.
    service.following["models"] = dict(viewer="model-9", advisor="model-8")
    assert service.propose() == saved and service.recipients(saved["id"]) == dict(
        owner="viewer", advisor="advisor"
    )
    # The first-reading lookup cannot serve B: it holds once B has a number.
    assert service.strict.propose() is None and service.strict.recipients(saved["id"]) is None
    after = stats(f)
    with patch.dict(access, canRead=False):
        assert service.recipients(saved["id"]) is None
    # Putting A back withdraws the experience for delivery.
    assert call("restore") == "putBack" and call("cite") is None
    assert service.recipients(saved["id"]) is None
    assert stats(f) == after and call("counts") == [0, 0]
    # After the put back the reading itself stays recorded; delivery holds, so the note says the task waits.
    from lounge.cache_team_note import explain

    # After the put back neither the reading nor the next task can be shown as current.
    try:
        gone = service.row()
    except ValueError:
        gone = None
    held = explain(p, row=gone, assignment=None)
    assert bdesk.lookup("team", key) is None
    assert desk.lookup("team", f.proposal) is None
    assert held["reading"] is None and held["owner"] is None and held["advisor"] is None
    assert all("answered" not in part for part in held["parts"])
    (f.folder / "next.json").write_text(json.dumps(dict(b=b, selection=saved), sort_keys=True))
    (f.folder / "next-note.json").write_text(json.dumps(note, sort_keys=True))
    return dict(
        a_move_seq=receipt["seq"],
        a_read_seq=d["seq"],
        b_seq=b["seq"],
        owner=owner["selected"],
        advisor=advisor["selected"],
        error_bytes=owner["errorBytes"],
        after_restore="held",
        repeat_moves=0,
        rereads=0,
    )


if __name__ == "__main__":
    print(json.dumps(run(*sys.argv[1:])))
