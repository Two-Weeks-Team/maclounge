"""T07: results fixed by one process, scored by another that reads only them and their ledgers, offline."""

import json
import shutil
import socket
import subprocess
import sys

import lounge.quality  # noqa: F401  (imported before any test patches what it imports)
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
    assert report["count"] == 27 and report["passed"] == 27
    assert all(v == 27 for v in report["totals"].values())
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
    assert report["passed"] == 26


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
    assert steps == ["freeze", "seal", "score"]
