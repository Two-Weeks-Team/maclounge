"""Plan 6: what may leave as a trace. Nothing leaves without the opt-in, the allowed project, a synthetic event and the
day's budget; what leaves is numbers, enumerations and random keys, checked again as the final bytes; a failed send
stays queued and is sent once; a second attempt for the same event is a new run linked to the first."""

import json

import pytest
from cottage.core import Core, uid
from lounge import trace_export
from lounge.runner import seed
from lounge.scenes import run

SECRET = "sk-synthetic0000secret"


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "lounge.db", request.param)
    seed(c)
    return c


@pytest.fixture
def opted_in(monkeypatch):
    monkeypatch.setenv("LOUNGE_TRACE_EXPORT", "1")
    monkeypatch.setenv("LOUNGE_TRACE_PROJECT", "lounge-synthetic")
    monkeypatch.setenv("LOUNGE_TRACE_PROJECTS", "lounge-synthetic")
    monkeypatch.setenv("LOUNGE_TRACE_BUDGET", "10")


def synthetic(c, name="customer"):
    t = run(c, name)
    eid = t["event"]["id"]
    c.q(
        "UPDATE events SET data=json_set(data,'$.payload.synthetic',json('true')) WHERE id=?",
        eid,
    )
    return eid


def words_of(c, eid):
    e = c.get("events", eid)
    return [
        w
        for w in trace_export.words(dict(subject=e["subject"], payload=e["payload"]))
        if len(w) > 4
    ]


def test_child_error_redacted(c, opted_in):
    eid = synthetic(c)
    t = c.trace(eid)
    run_id = t["node_runs"][0]["run_id"]
    # A child call that failed with a message holding a secret, an address and the source text.
    from lounge import trajectory

    trajectory.answer(
        c,
        eid,
        run_id,
        "notes",
        uid(),
        "read_mail",
        "error",
        f"{SECRET} client@example.invalid {c.get('events', eid)['subject']}",
    )
    sent = []
    trace_export.export(c, eid)
    trace_export.flush(c, lambda run, data: sent.append(data))
    (data,) = sent
    text = data.decode()
    assert SECRET not in text and "@" not in text
    assert not any(w in text for w in words_of(c, eid))
    calls = [x for g in json.loads(text)["body"]["runs"] for x in g["calls"]]
    assert {"name": "read_mail", "status": "error"}.items() <= next(
        x for x in calls if x["status"] == "error"
    ).items()
    # Ledger ids never leave either: only random keys stand for them.
    assert eid not in text and run_id not in text


def test_bytes_that_fail_the_final_check_are_blocked(c, opted_in, monkeypatch):
    eid = synthetic(c)
    real = trace_export.tree

    def leaky(c, event_id, keys):
        out = real(c, event_id, keys)
        out["event"]["kind"] = c.get("events", event_id)["subject"]
        return out

    monkeypatch.setattr(trace_export, "tree", leaky)
    trace_export.export(c, eid)
    sent = []
    assert trace_export.flush(c, lambda run, data: sent.append(data)) == []
    assert sent == []
    assert trace_export.status(c)["counts"] == {"blocked": 1}


def test_resume_run_links(c, opted_in):
    eid = synthetic(c)
    first = trace_export.export(c, eid)
    second = trace_export.export(c, eid)
    assert second["run"] != first["run"] and second["previous"] == first["run"]
    # The same ledger ids map to the same random keys across attempts.
    assert second["body"]["event"]["key"] == first["body"]["event"]["key"]
    mapped = {m["run"]: m["event_id"] for m in trace_export.items(c, trace_export.MAP)}
    assert mapped == {first["run"]: eid, second["run"]: eid}


def test_offline_no_duplicate(c, opted_in):
    eid = synthetic(c)
    item = trace_export.export(c, eid)
    sent = []

    def offline(run, data):
        raise ConnectionError("no network")

    assert trace_export.flush(c, offline) == []
    status = trace_export.status(c)
    assert status == dict(counts={"failed": 1}, last_failure="ConnectionError")
    assert trace_export.flush(c, lambda run, data: sent.append(run)) == [item["run"]]
    # Sent once: later flushes send nothing again.
    assert trace_export.flush(c, lambda run, data: sent.append(run)) == []
    assert sent == [item["run"]]


@pytest.mark.parametrize(
    "unset, why",
    [
        ("LOUNGE_TRACE_EXPORT", "not opted in"),
        ("LOUNGE_TRACE_PROJECTS", "project not allowed"),
    ],
)
def test_nothing_leaves_without_the_opt_in_and_the_project(
    c, opted_in, monkeypatch, unset, why
):
    eid = synthetic(c)
    monkeypatch.delenv(unset)
    with pytest.raises(trace_export.Refused, match=why):
        trace_export.export(c, eid)
    assert trace_export.push_allowed() == why
    assert trace_export.items(c, trace_export.OUTBOX) == []


def test_only_synthetic_events_within_the_budget(c, opted_in, monkeypatch):
    real_event = run(c, "customer")["event"]["id"]
    with pytest.raises(trace_export.Refused, match="not synthetic"):
        trace_export.export(c, real_event)
    monkeypatch.setenv("LOUNGE_TRACE_BUDGET", "1")
    eid = synthetic(c, "internal")
    trace_export.export(c, eid)
    with pytest.raises(trace_export.Refused, match="over budget"):
        trace_export.export(c, eid)


def test_eval_push_is_refused_without_an_explicit_setting(c, monkeypatch):
    from argparse import Namespace

    from lounge.commands import execute

    for name in (
        "LOUNGE_TRACE_EXPORT",
        "LOUNGE_TRACE_PROJECT",
        "LOUNGE_TRACE_PROJECTS",
    ):
        monkeypatch.delenv(name, raising=False)
    a = Namespace(cmd="eval", push=True, add=None, out=None, engine="replay-metrics")
    with pytest.raises(ValueError, match="push refused: not opted in"):
        execute(c, a)
    monkeypatch.setenv("LOUNGE_TRACE_EXPORT", "1")
    monkeypatch.setenv("LOUNGE_TRACE_PROJECT", "anything")
    with pytest.raises(ValueError, match="push refused: project not allowed"):
        execute(c, a)
