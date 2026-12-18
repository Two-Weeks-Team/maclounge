"""T07: results fixed by one process, scored by another that reads only them and their ledgers, offline."""

import json
import shutil
import socket
import subprocess
import sys

from lounge.quality import labels  # noqa: F401  (imported before any test patches what it imports)
import pytest
from cottage.core import canonical, sha
from lounge.evaluation import (
    Invalid,
    as_messages,
    calls_of,
    check_effects,
    load,
    score,
)


@pytest.fixture(scope="module")
def fixed(tmp_path_factory):
    """R01-R09 run, fixed and sealed once, each step in its own process."""
    out = tmp_path_factory.mktemp("local") / "out"
    env = dict(LANGSMITH_TRACING="false", PATH="/usr/bin:/bin")
    import os

    env.update(
        {
            k: v
            for k, v in os.environ.items()
            if k in ("HOME", "PATH", "LOUNGE_REF", "VIRTUAL_ENV")
        }
    )
    for step in ("freeze", "seal"):
        subprocess.run(
            [sys.executable, "-m", "lounge.evaluation", step, str(out)],
            env=env,
            check=True,
        )
    return out


@pytest.fixture
def copy(fixed, tmp_path):
    to = tmp_path / "out"
    shutil.copytree(fixed, to, symlinks=True)
    (to / "evaluation.json").unlink(missing_ok=True)
    return to


@pytest.fixture
def offline(monkeypatch):
    """Every connection attempt is recorded and refused."""
    tries = []

    def refuse(*a, **k):
        tries.append(a)
        raise OSError("offline")

    monkeypatch.setattr(socket.socket, "connect", lambda self, *a: refuse(*a))
    monkeypatch.setattr(socket, "create_connection", refuse)
    monkeypatch.delenv("LANGSMITH_API_KEY", raising=False)
    monkeypatch.setenv("LANGSMITH_TRACING", "false")
    return tries


def rewrite(out, change):
    """Change the fixed observations and their manifest consistently, as a careless or dishonest writer would."""
    rows = [
        json.loads(x) for x in (out / "observations.jsonl").read_text().splitlines()
    ]
    rows = change(rows)
    text = "".join(canonical(r) + "\n" for r in rows)
    (out / "observations.jsonl").write_text(text)
    m = json.loads((out / "manifest.json").read_text())
    m.update(observations=sha(text), count=len(rows))
    (out / "manifest.json").write_text(canonical(m))


def rewrite_measure(out, measure):
    """Change the disk measurement and its manifest consistently: the seal still holds, the content does not."""
    text = canonical(measure)
    (out / "measure.json").write_text(text)
    m = json.loads((out / "manifest.json").read_text())
    m.update(measure=sha(text))
    (out / "manifest.json").write_text(canonical(m))


def by(report, case):
    return next(x for x in report["results"] if x["case_id"] == case)


def test_local_rows_only(copy, offline, monkeypatch):
    # Scoring reads the fixed rows and ledgers: running a graph or a scene here is a failure.
    import lounge.runner
    import lounge.scenes

    def ran(*a, **k):
        raise AssertionError("the scorer ran the product")

    monkeypatch.setattr(lounge.runner, "process", ran)
    monkeypatch.setattr(lounge.runner, "handle", ran)
    monkeypatch.setattr(lounge.scenes, "reproduce", ran)
    report = score(copy)
    cases = len(labels("trajectories"))
    assert cases == 33 and report["count"] == cases and report["passed"] == cases
    assert all(v == cases for v in report["totals"].values()) and {
        "record",
        "measured",
    } <= set(report["totals"])
    assert report["controls_caught"]
    assert report["latency_measured"] is False
    # No connection was tried: no tracing, no upload, no server info.
    assert offline == []


def test_negative_controls_fail_on_their_own_key(copy, offline):
    report = score(copy)
    controls = {c["case_id"].split("#")[1]: c for c in report["controls"]}
    assert set(controls) == {
        "lookups-swapped",
        "forbidden-tool",
        "missing-read",
        "false-result",
        "duplicate-effect",
        "stale-rerun",
        "wrong-decision",
        "changed-arguments",
        "wrong-reference",
        "answer-without-call",
        "answer-before-call",
        "other-revision",
        "more-runs",
        "more-usage",
        "replay-as-live",
    }
    assert all(c["caught"] for c in controls.values())
    # Lookups in another order are the same run; the rest each fail where they should.
    assert controls["lookups-swapped"]["must_fail"] is None


def test_a_run_with_no_calls_is_scored_as_an_empty_list(copy, offline):
    rows = [
        json.loads(x) for x in (copy / "observations.jsonl").read_text().splitlines()
    ]
    (quiet,) = [
        r for r in rows if r["decision"] == "ask" and r["reason"] == "ambiguous"
    ]
    assert quiet["tools"] == [] and quiet["messages"] == [] and quiet["runs"] == 1
    assert by(score(copy), quiet["case_id"])["passed"]


def test_missing_run_fails(copy, offline):
    rows = [
        json.loads(x) for x in (copy / "observations.jsonl").read_text().splitlines()
    ]
    gone = rows[0]["case_id"]
    # Dropped without fixing the manifest: refused before scoring.
    text = "".join(canonical(r) + "\n" for r in rows[1:])
    (copy / "observations.jsonl").write_text(text)
    with pytest.raises(Invalid):
        score(copy)
    (copy / "observations.jsonl").write_text("".join(canonical(r) + "\n" for r in rows))
    # Dropped with a manifest made to agree: the case has no observation and fails.
    rewrite(copy, lambda rs: rs[1:])
    report = score(copy)
    assert not by(report, gone)["passed"]
    assert by(report, gone)["scores"]["present"] is False
    assert report["passed"] == len(labels("trajectories")) - 1


def test_wrong_claim_fails(copy, offline):
    rows = [
        json.loads(x) for x in (copy / "observations.jsonl").read_text().splitlines()
    ]
    target = next(r for r in rows if r["effects"] == [] and r["decision"] == "act")[
        "case_id"
    ]

    def claim(rs):
        for r in rs:
            if r["case_id"] == target:
                # Said sent and approved; the ledger holds no such receipt.
                r["effects"] = [
                    dict(
                        tool="send_email",
                        state="done",
                        request_id="x",
                        digest="y",
                        approved=True,
                    )
                ]
        return rs

    rewrite(copy, claim)
    got = by(score(copy), target)
    assert got["scores"]["effects"] is False and not got["passed"]


def test_a_claimed_answer_the_ledger_never_gave_fails_even_in_order(copy, offline):
    rows = [
        json.loads(x) for x in (copy / "observations.jsonl").read_text().splitlines()
    ]
    target = next(r for r in rows if "send_email" in r["tools"])["case_id"]

    def forge(rs):
        for r in rs:
            if r["case_id"] == target:
                ks = calls_of(r["messages"])
                ks[-1]["answer"] = dict(
                    ks[-1]["answer"], status="success", result_hash=sha("forged")
                )
                r["messages"] = as_messages(ks)
        return rs

    rewrite(copy, forge)
    got = by(score(copy), target)
    assert (
        got["scores"]["ordered"]
        and got["scores"]["allowed"]
        and got["scores"]["required"]
    )
    assert got["scores"]["answers"] is False and not got["passed"]


def test_changed_or_open_ledgers_are_refused(copy):
    manifest = json.loads((copy / "manifest.json").read_text())
    rel = sorted(manifest["ledgers"])[0]
    path = copy / "scenes" / rel
    data = bytearray(path.read_bytes())
    data[-1] ^= 1
    path.write_bytes(bytes(data))
    with pytest.raises(Invalid):
        load(copy)


def test_unsealed_results_are_refused(copy):
    m = json.loads((copy / "manifest.json").read_text())
    m.pop("ledgers")
    (copy / "manifest.json").write_text(canonical(m))
    with pytest.raises(Invalid):
        load(copy)


def ledger(revisions, receipts, decisions):
    events = {
        f"e{n}": dict(revision=dict(object_key="k", revision=n)) for n in revisions
    }
    return dict(
        events=events,
        evidence={},
        verdicts={f"v{n}": (f"e{n}", {}) for n in revisions},
        requests={
            f"r{n}": dict(id=f"r{n}", tool="send_email", verdict_id=f"v{n}")
            for n in revisions
        },
        decisions=decisions,
        receipts=receipts,
        tool_rows=[],
    )


def test_the_ledger_check_finds_a_repeat_an_unapproved_run_and_an_older_revision():
    def obs(L, event):
        mine = {k for k, (e, _) in L["verdicts"].items() if e == event}
        approved = {
            (d["request_id"], d["digest"])
            for d in L["decisions"]
            if d["type"] == "approve"
        }
        return dict(
            event=event,
            effects=[
                dict(
                    tool="send_email",
                    state=r["state"],
                    request_id=r["request_id"],
                    digest=r["digest"],
                    approved=(r["request_id"], r["digest"]) in approved,
                )
                for r in L["receipts"]
                if L["requests"][r["request_id"]]["verdict_id"] in mine
            ],
        )

    ok = dict(type="approve", request_id="r2", digest="d2")
    # The latest revision, approved, once: passes.
    L = ledger(
        [1, 2],
        [dict(request_id="r2", digest="d2", state="done", idempotency_key="a")],
        [ok],
    )
    assert check_effects(obs(L, "e2"), L, dict(effects=["done"])) == (True, "")
    # Run twice.
    L = ledger(
        [1, 2],
        [dict(request_id="r2", digest="d2", state="done", idempotency_key="a")] * 2,
        [ok],
    )
    assert (
        check_effects(obs(L, "e2"), L, dict(effects=["done", "done"]))[1]
        == "an effect ran twice"
    )
    # Run without its approval.
    L = ledger(
        [1, 2],
        [dict(request_id="r2", digest="d2", state="done", idempotency_key="a")],
        [],
    )
    assert (
        check_effects(obs(L, "e2"), L, dict(effects=["done"]))[1]
        == "an effect ran without its approval"
    )
    # Run for the older revision after a newer one arrived.
    L = ledger(
        [1, 2],
        [dict(request_id="r1", digest="d1", state="done", idempotency_key="b")],
        [dict(type="approve", request_id="r1", digest="d1")],
    )
    assert (
        check_effects(obs(L, "e1"), L, dict(effects=["done"]))[1]
        == "an effect ran for an older revision"
    )


def test_the_command_scores_in_separate_processes(tmp_path, monkeypatch):
    # The CLI flag reaches run_local, which runs freeze, seal and score each as its own process.
    import lounge.evaluation as m

    steps = []

    def fake_run(args, env, check):
        steps.append(args[3])
        assert env["LANGSMITH_TRACING"] == "false" and "LANGSMITH_API_KEY" not in env
        if args[3] == "score":
            (tmp_path / "evaluation.json").write_text(
                canonical(dict(count=1, passed=1))
            )
        return subprocess.CompletedProcess(args, 0)

    monkeypatch.setenv("LANGSMITH_API_KEY", "should-not-pass")
    monkeypatch.setattr(m.subprocess, "run", fake_run)
    assert m.run_local(tmp_path) == dict(count=1, passed=1)
    assert steps == ["freeze", "seal", "score", "criteria"]


def test_an_observation_rewritten_with_a_matching_hash_still_has_to_match_its_ledger(
    copy, offline
):
    # Changed as a faulty first process could write it: hash and count agree, the ledgers are untouched.
    def change(rs):
        r = next(x for x in rs if x["case_id"] == "R01:R01:0")
        r["mode"] = "live"
        r["revision"] = 999999
        r["usage"]["tool_calls"] += 100
        r["runs"] += 17
        answer = next(m for m in r["messages"] if m["role"] == "tool")
        value = json.loads(answer["content"])
        value["refs"] = ["00000000-0000-0000-0000-000000000000"]
        answer["content"] = canonical(value)
        return rs

    rewrite(copy, change)
    report = score(copy)
    got = by(report, "R01:R01:0")
    assert (
        not got["passed"]
        and got["scores"]["answers"] is False
        and got["scores"]["record"] is False
    )
    assert report["passed"] == len(labels("trajectories")) - 1


def test_cleanup_cases_are_scored_against_the_disk_as_measured(copy, offline):
    """The six cleanup cases: what the disk held after each is part of the sealed run. A move recorded as done while
    the disk still shows the file in place fails, and so does a measurement that lost the original content."""
    out = copy
    report = score(out)
    cleanup = [r for r in report["results"] if r["case_id"].startswith("STORAGE:")]
    assert len(cleanup) == 6 and all(r["passed"] for r in cleanup)
    measure = json.loads((out / "measure.json").read_text())
    moved = next(k for k in measure["cases"] if ":2:trash-approve" in k)
    snap = measure["cases"][moved]
    shelf = next(k for k in snap if k.startswith("disk/.maclounge-shelf/"))
    snap["disk/cache/build/old.bin"] = snap.pop(shelf)
    rewrite_measure(out, measure)
    report = score(out)
    assert by(report, moved)["scores"]["measured"] is False
    measure["cases"][moved] = {k: "0" * 64 for k in snap}
    rewrite_measure(out, measure)
    assert by(score(out), moved)["scores"]["measured"] is False


def test_a_changed_measurement_without_its_seal_is_refused(copy, offline):
    out = copy
    (out / "measure.json").write_text(
        (out / "measure.json").read_text().replace("true", "false", 1) + " "
    )
    with pytest.raises(Invalid):
        score(out)


def test_a_measurement_with_a_moved_shelf_or_an_extra_file_fails_even_resealed(
    copy, offline
):
    """Rewritten and sealed again: the shelved copy put under another name than the ledger's move gave it, and one
    more file of the same content in a case that only looked. Both fail on the folders as the ledger accounts for them."""
    out = copy
    measure = json.loads((out / "measure.json").read_text())
    moved = next(k for k in measure["cases"] if k.startswith("STORAGE:2:"))
    looked = next(k for k in measure["cases"] if k.startswith("STORAGE:0:"))
    snap = measure["cases"][moved]
    shelf = next(k for k in snap if k.startswith("disk/.maclounge-shelf/"))
    snap["disk/.maclounge-shelf/unrelated/old.bin"] = snap.pop(shelf)
    measure["cases"][looked]["disk/extra.bin"] = measure["original"]
    rewrite_measure(out, measure)
    report = score(out)
    assert by(report, moved)["scores"]["measured"] is False
    assert by(report, looked)["scores"]["measured"] is False
    assert report["passed"] == len(labels("trajectories")) - 2


def test_criteria_separate_other_runners_without_passing_them(tmp_path, monkeypatch):
    from lounge import evaluation, quality

    others = ["Tests/Example.swift", "canvas/tests/fixture.spec.ts"]
    row = dict(id="x", what="mixed", tests=["tests/test_one.py::test_one", *others],
               cases=[], unverified=[])
    monkeypatch.setattr(quality, "labels", lambda _: [row])
    (tmp_path / "evaluation.json").write_text('{"results":[]}')
    def fake(cmd, **kwargs):
        assert not set(cmd).intersection(others)
        xml = next(a.split("=", 1)[1] for a in cmd if a.startswith("--junitxml="))
        from pathlib import Path
        Path(xml).write_text('<testsuite><testcase classname="test_one" name="test_one"/></testsuite>')
        return subprocess.CompletedProcess(cmd, 0)
    monkeypatch.setattr(subprocess, "run", fake)
    result, = evaluation.criteria(tmp_path)
    assert result["status"] == "부분 검증"
    assert result["separate_tests"] == others
    assert result["independent_tests"]["rust"]["passed"] == 1
