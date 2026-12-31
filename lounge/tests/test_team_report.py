"""ML06.2: a report counts as verified only for one real build, both answers, a checked receipt and its readback."""

import hashlib
import json
import plistlib
from pathlib import Path

import pytest
from cottage.core import Core
from lounge import team_report
from lounge.runner import seed

DATA = Path(__file__).resolve().parents[1] / "fixtures" / "team"
WIRE = json.loads((DATA / "team-v1.json").read_bytes())
# The readback is the answer to this case's team.v1 status request, never to a prepare.
ENVELOPE = next(e for e in WIRE["valid"] if e["action"] == "status")
QUESTION = (
    "Which build is the release check for, and does it start with the team mode off?"
)


def bundle(root, body=b"MacLounge test build"):
    """A synthetic app bundle with the layout of the built MacLounge.app."""
    app = root / "MacLounge.app"
    (app / "Contents" / "MacOS").mkdir(parents=True, exist_ok=True)
    (app / "Contents" / "Info.plist").write_bytes(
        plistlib.dumps(
            dict(
                CFBundleIdentifier="com.twoweeks.maclounge",
                CFBundleExecutable="MacLounge",
                CFBundleShortVersionString="0.2.0",
                CFBundleVersion="7",
            )
        )
    )
    (app / "Contents" / "MacOS" / "MacLounge").write_bytes(body)
    return app


def verified_reply():
    start = dict(execution_id="team:" + ENVELOPE["operation_id"], started_at=100)
    effect = dict(
        execution_id=start["execution_id"], observer="checker", observed_at=101
    )
    return dict(status="verified", replay=False, start=start, effect=effect)


def answers(build, **change):
    rows = [
        dict(
            role="researcher",
            actor="r1",
            build=build,
            question=QUESTION,
            answer="off",
            evidence=["e1"],
            mock=False,
        ),
        dict(
            role="reviewer",
            actor="r2",
            build=build,
            question=QUESTION,
            answer="off",
            evidence=["e2"],
            mock=False,
        ),
    ]
    rows[1].update(change)
    return rows


@pytest.fixture(params=["ref", "rust"])
def c(tmp_path, request):
    c = Core(tmp_path / "lounge.db", request.param)
    seed(c)
    return c


def make(c, app, rows, reply=None, case="due-01"):
    return team_report.report(
        c,
        case,
        app=app,
        build=team_report.build_id(app),
        answers=rows,
        reply=reply or verified_reply(),
        envelope=ENVELOPE,
    )


def test_team_report(c, tmp_path):
    app = bundle(tmp_path)
    build = team_report.build_id(app)
    digest = hashlib.sha256(
        (app / "Contents" / "MacOS" / "MacLounge").read_bytes()
    ).hexdigest()
    assert build == "com.twoweeks.maclounge/0.2.0+7/" + digest
    frames = len(c.next_bridge(0, 100000))

    done = make(c, app, answers(build))
    assert done["status"] == "verified" and done["reasons"] == []
    assert done["target"] == ENVELOPE["target_id"] and done["result"] == "off"
    assert done["evidence"] == ["e1", "e2"] and done["observer"] == "checker"
    # Saved to the ledger's own private folder, then read back on its own.
    assert c.home == tmp_path and c.file == tmp_path / "v2" / "lounge.db"
    saved = tmp_path / "reports" / team_report._folder("due-01") / "report.json"
    assert saved.stat().st_mode & 0o077 == 0
    assert team_report.read(c, "due-01")["status"] == "verified"
    saved.write_text(saved.read_text().replace('"off"', '"on"'))
    assert team_report.read(c, "due-01") is None

    # A mock answer, a missing readback, another build or a disagreement are never complete.
    other = bundle(tmp_path / "other", b"another build")
    cases = [
        (answers(build, mock=True), None, app, "mock"),
        (
            answers(build),
            dict(verified_reply(), effect=None, status="verifying"),
            app,
            "readback",
        ),
        (
            answers(build),
            dict(
                verified_reply(),
                effect=dict(verified_reply()["effect"], observer="viewer"),
            ),
            app,
            "readback",
        ),
        (answers(team_report.build_id(other)), None, app, "other_build"),
        (answers(build), None, other, "other_build"),
        (answers(build, answer="on"), None, app, "disagreement"),
        (answers(build, question="Something else?"), None, app, "question"),
        (answers(build, role="researcher"), None, app, "roles"),
        (answers(build, actor="r1"), None, app, "roles"),
    ]
    for rows, reply, used, reason in cases:
        got = team_report.report(
            c,
            "due-01",
            app=used,
            build=build,
            answers=rows,
            reply=reply or verified_reply(),
            envelope=ENVELOPE,
        )
        assert got["status"] == "incomplete" and reason in got["reasons"], reason
    assert make(c, app, answers(build), case="other-case")["reasons"] == ["case"]
    # Nothing leaves the Mac: no card, no phone frame, no request.
    assert len(c.next_bridge(0, 100000)) == frames
    assert c.q("SELECT count(*) FROM approval_requests")[0][0] == 0


def test_missing_or_blank_parts_are_incomplete(c, tmp_path):
    """Absent questions, answers, roles or actors and blank evidence are saved and read back as incomplete."""
    app = bundle(tmp_path)
    build = team_report.build_id(app)

    def drop(key, both=True):
        rows = answers(build)
        for row in rows if both else rows[:1]:
            row.pop(key)
        return rows

    def blank(value):
        rows = answers(build)
        for row in rows:
            row["evidence"] = value
        return rows

    cases = [
        (drop("question"), "question"),
        (drop("answer"), "answer"),
        (drop("answer", both=False), "answer"),
        (drop("actor", both=False), "roles"),
        (answers(build, actor=""), "roles"),
        (drop("role", both=False), "roles"),
        (blank([""]), "evidence"),
        (blank(["e1", " "]), "evidence"),
        (blank("e1"), "evidence"),
        (answers(build, question=""), "question"),
        (answers(build)[:1] + ["reviewer"], "roles"),
    ]
    case = ENVELOPE["case_id"]
    for rows, reason in cases:
        got = make(c, app, rows, case=case)
        assert got["status"] == "incomplete", reason
        assert reason in got["reasons"] and "case" not in got["reasons"], reason
        assert team_report.read(c, case) == got, reason
    # The same build with every part present still verifies, saved and read back alike.
    done = make(c, app, answers(build), case=case)
    assert done["status"] == "verified" and team_report.read(c, case) == done


def test_blank_observers_people_and_empty_answers_are_not_verified(c, tmp_path):
    """A blank observer, one person written two ways and an empty answer are saved and read back as incomplete."""
    app = bundle(tmp_path)
    build = team_report.build_id(app)
    case = ENVELOPE["case_id"]

    def watched(observer):
        reply = verified_reply()
        reply["effect"]["observer"] = observer
        return reply

    def said(value):
        return [dict(a, answer=value) for a in answers(build)]

    cases = [
        (answers(build), watched("  "), "readback"),
        (answers(build), watched(" " + ENVELOPE["actor_id"] + " "), "readback"),
        (answers(build, actor="r1 "), None, "roles"),
        (answers(build, actor="R1"), None, "roles"),
        (answers(build, actor="\u3000r1"), None, "roles"),
        (said([]), None, "answer"),
        (said({}), None, "answer"),
        (said(" "), None, "answer"),
    ]
    for rows, reply, reason in cases:
        got = make(c, app, rows, reply=reply, case=case)
        assert got["status"] == "incomplete" and reason in got["reasons"], reason
        assert team_report.read(c, case) == got, reason

    # A missing question and two different answers: neither answer stands as the result.
    rows = answers(build, answer="on")
    for row in rows:
        row.pop("question")
    got = make(c, app, rows, case=case)
    assert {"question", "disagreement"} <= set(got["reasons"]) and got["result"] is None
    assert team_report.read(c, case) == got

    # False and 0 are answers like any other.
    for value in (False, 0):
        got = make(c, app, said(value), case=case)
        assert got["status"] == "verified" and got["result"] is value
        saved = team_report.read(c, case)
        assert saved == got and type(saved["result"]) is type(value)


def test_only_the_case_status_readback_verifies(c, tmp_path):
    """A prepare, another schema, an unregistered or missing target, another operation and a malformed
    receipt are incomplete; the case's own status readback still verifies and is read back alike."""
    app = bundle(tmp_path)
    build = team_report.build_id(app)
    case = ENVELOPE["case_id"]
    rows = answers(build)
    prepare = next(e for e in WIRE["valid"] if e["action"] == "prepare")
    no_target = {k: v for k, v in ENVELOPE.items() if k != "target_id"}
    envelopes = [
        (prepare, "receipt"),
        (dict(ENVELOPE, schema="team.v2"), "receipt"),
        (dict(ENVELOPE, schema="not-team"), "receipt"),
        (no_target, "receipt"),
        (dict(ENVELOPE, target_id="unregistered.md"), "receipt"),
        (dict(ENVELOPE, target_id="../schedule.md"), "receipt"),
        (dict(ENVELOPE, target_id=""), "receipt"),
        (dict(ENVELOPE, operation_id="op-other"), "readback"),
        (dict(ENVELOPE, case_id="due-02"), "case"),
        ([ENVELOPE], "receipt"),
        (None, "receipt"),
    ]
    for envelope, reason in envelopes:
        got = team_report.report(
            c, case, app=app, build=build, answers=rows, reply=verified_reply(), envelope=envelope
        )
        assert got["status"] == "incomplete" and reason in got["reasons"], envelope
        assert team_report.read(c, case) == got, envelope
    for reply in (None, [], "verified", dict(verified_reply(), start=None)):
        got = make(c, app, rows, reply=reply or [verified_reply()], case=case)
        assert got["status"] == "incomplete" and "readback" in got["reasons"], reply
        assert team_report.read(c, case) == got, reply
    done = make(c, app, rows, case=case)
    assert done["status"] == "verified" and done["reasons"] == []
    assert team_report.read(c, case) == done


def test_case_ids_follow_the_team_contract_before_saving_or_reading(c, tmp_path):
    """A case ID the team.v1 contract would refuse is never a folder name: nothing is saved or read."""
    app = bundle(tmp_path)
    build = team_report.build_id(app)
    before = sorted(p.relative_to(c.home) for p in c.home.rglob("*"))
    for bad in ("", "../due-01", "due-01/../x", "/tmp/x", "-due", "due 01", "x" * 129, "due.01", None, 1):
        envelope = dict(ENVELOPE, case_id=bad)
        with pytest.raises(ValueError):
            team_report.report(
                c, bad, app=app, build=build, answers=answers(build), reply=verified_reply(), envelope=envelope
            )
        assert team_report.read(c, bad) is None
    assert sorted(p.relative_to(c.home) for p in c.home.rglob("*")) == before
    assert c.q("SELECT count(*) FROM store_items WHERE ns=?", team_report.NS)[0][0] == 0
    # The longest identifier the contract allows is still a case.
    longest = "d" * 128
    got = team_report.report(
        c, longest, app=app, build=build, answers=answers(build), reply=verified_reply(),
        envelope=dict(ENVELOPE, case_id=longest),
    )
    assert got["status"] == "verified" and team_report.read(c, longest) == got


def test_actor_and_observer_follow_the_team_identifier_rule(c, tmp_path):
    """An executor or observer the team.v1 identifier rule refuses is no independent readback, saved and read back
    alike; the 128-character boundary still verifies."""
    app = bundle(tmp_path)
    build = team_report.build_id(app)
    case = ENVELOPE["case_id"]

    def run(actor, observer):
        reply = verified_reply()
        reply["effect"]["observer"] = observer
        envelope = dict(ENVELOPE, actor_id=actor)
        got = team_report.report(
            c, case, app=app, build=build, answers=answers(build), reply=reply, envelope=envelope
        )
        assert team_report.read(c, case) == got
        return got

    for actor in (" ", "", None, 17, "invalid actor", "-viewer", "x" * 129, "viewer\n", "vi\u00e9wer"):
        got = run(actor, "checker")
        assert got["status"] == "incomplete" and "readback" in got["reasons"], actor
        assert got["observer"] is None, actor
    for observer in (" ", None, 17, "invalid observer", "-checker", "x" * 129, "ｃhecker"):
        got = run("viewer", observer)
        assert got["status"] == "incomplete" and got["reasons"] == ["readback"], observer
    # The same person written another way is still no readback.
    assert run("viewer", "Viewer")["reasons"] == ["readback"]
    for actor, observer in (("viewer", "checker"), ("X" * 128, "checker"), ("viewer", "c" * 128)):
        got = run(actor, observer)
        assert got["status"] == "verified" and got["reasons"] == [], (actor, observer)
        assert got["observer"] == observer


@pytest.mark.parametrize("damage", ["list", "executable", "badxml", "version"])
def test_unusable_bundle_still_saves_an_incomplete_report(c, tmp_path, damage):
    app = bundle(tmp_path)
    build = team_report.build_id(app)
    path = app / "Contents" / "Info.plist"
    info = plistlib.loads(path.read_bytes())
    path.write_bytes(
        {
            "list": plistlib.dumps([]),
            "executable": plistlib.dumps(dict(info, CFBundleExecutable=7)),
            "badxml": b"<?xml version='1.0'?><plist><dict>",
            "version": plistlib.dumps(dict(info, CFBundleVersion=[7])),
        }[damage]
    )
    got = team_report.report(
        c,
        "due-01",
        app=app,
        build=build,
        answers=answers(build),
        reply=verified_reply(),
        envelope=ENVELOPE,
    )
    assert got["status"] == "incomplete" and got["reasons"] == ["other_build"]
    assert team_report.read(c, "due-01") == got


@pytest.mark.parametrize(
    "bad", [float("nan"), json.loads("1e999"), {"x": [-float("inf")]}, {1}, "\ud800"]
)
def test_invalid_answer_is_not_copied_into_the_report(c, tmp_path, bad):
    app = bundle(tmp_path)
    rows = answers(team_report.build_id(app), answer=bad)
    got = make(c, app, rows)
    assert got["status"] == "incomplete" and got["reasons"] == ["answer"]
    assert got["result"] is None
    assert [a["answer"] for a in got["answers"]] == ["off", None]
    assert rows[1]["answer"] is bad
    assert team_report.read(c, "due-01") == got


def test_unreadable_report_is_not_replaced(c, tmp_path):
    app = bundle(tmp_path)
    make(c, app, answers(team_report.build_id(app)))
    path = c.home / "reports" / team_report._folder("due-01") / "report.json"
    path.write_bytes(b"\xff")
    assert team_report.read(c, "due-01") is None
    assert path.read_bytes() == b"\xff"


def test_bad_operation_id_preserves_the_incomplete_case(c, tmp_path):
    app = bundle(tmp_path)
    build = team_report.build_id(app)
    got = team_report.report(
        c,
        "due-01",
        app=app,
        build=build,
        answers=answers(build),
        reply=verified_reply(),
        envelope=dict(ENVELOPE, operation_id="bad id"),
    )
    assert got["status"] == "incomplete" and got["reasons"] == ["readback", "receipt"]
    assert team_report.read(c, "due-01") == got


@pytest.mark.parametrize(
    "field, invalid, reason",
    [
        ("question", float("nan"), "question"),
        ("question", "\ud800", "question"),
        ("evidence", [float("nan")], "evidence"),
        ("evidence", ["\ud800"], "evidence"),
        ("actor", "\ud800", "roles"),
        ("role", {1}, "roles"),
        ("target_id", b"bad", "receipt"),
        ("build", float("inf"), "other_build"),
    ],
)
def test_invalid_report_fields_are_not_written(c, tmp_path, field, invalid, reason):
    app = bundle(tmp_path)
    build = team_report.build_id(app)
    rows = answers(build)
    envelope = ENVELOPE.copy()
    if field == "target_id":
        envelope[field] = invalid
    elif field == "build":
        build = invalid
    else:
        rows[0][field] = invalid
    got = team_report.report(
        c, "due-01", app=app, build=build, answers=rows, reply=verified_reply(), envelope=envelope
    )
    assert got["status"] == "incomplete" and reason in got["reasons"]
    assert team_report.read(c, "due-01") == got
    assert "e2" in got["evidence"] and all(isinstance(s, str) for s in got["evidence"])
    assert got["result"] == "off"


def test_case_distinct_files_survive_a_case_insensitive_volume(c, tmp_path):
    app = bundle(tmp_path)
    build = team_report.build_id(app)
    saved = {}
    for case in ("due-01", "DUE-01", "Due-01"):
        saved[case] = team_report.report(
            c, case, app=app, build=build, answers=answers(build),
            reply=verified_reply(), envelope=dict(ENVELOPE, case_id=case)
        )
    files = list((c.home / "reports").glob("*/report.json"))
    assert len({str(path).casefold() for path in files}) == len(saved)
    for case, body in saved.items():
        assert body["status"] == "verified" and team_report.read(c, case) == body


def test_failed_readback_stays_incomplete_after_reopen(c, tmp_path, monkeypatch):
    app = bundle(tmp_path)
    original = Path.read_bytes
    faults = []

    def transient(path):
        if path.name == "report.json" and not faults:
            faults.append(path)
            raise PermissionError("synthetic readback failure")
        return original(path)

    monkeypatch.setattr(Path, "read_bytes", transient)
    got = make(c, app, answers(team_report.build_id(app)))
    assert got["status"] == "incomplete" and got["reasons"] == ["saved"]
    again = Core(c.path, c.backend)
    assert team_report.read(again, "due-01") == got
    content = faults[0].read_bytes()
    assert json.loads(content) == got
    (meta,) = again.data("SELECT data FROM store_items WHERE ns=? AND key=?", team_report.NS, "due-01")
    assert meta["sha256"] == hashlib.sha256(content).hexdigest()
    assert meta["status"] == "incomplete"


def test_legacy_case_still_reads_without_aliasing_new_reports(c, tmp_path):
    app = bundle(tmp_path)
    case = "DUE-01"
    content = json.dumps(dict(case_id=case, status="incomplete", reasons=["mock"]))
    path = c.home / "reports" / case / "report.json"
    path.parent.mkdir(parents=True)
    path.write_bytes(content.encode())
    meta = dict(status="incomplete", sha256=hashlib.sha256(content.encode()).hexdigest())
    c.q("INSERT INTO store_items(ns,key,data) VALUES(?,?,?)", team_report.NS, case, json.dumps(meta))
    assert team_report.read(c, case) == json.loads(content)
    got = make(c, app, answers(team_report.build_id(app)))
    assert team_report.read(c, "due-01") == got
    assert team_report.read(c, case) == json.loads(content)
    assert path.read_bytes() == content.encode()
