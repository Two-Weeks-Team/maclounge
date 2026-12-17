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


def test_a_retry_goes_only_where_sending_is_allowed_now(c, opted_in, monkeypatch):
    eid = synthetic(c)
    monkeypatch.setenv("LOUNGE_TRACE_PROJECT", "qa-one")
    monkeypatch.setenv("LOUNGE_TRACE_PROJECTS", "qa-one")
    first = trace_export.export(c, eid)

    def offline(run, data):
        raise OSError("offline")

    trace_export.flush(c, offline)
    # The allowed project is replaced: what was queued for the old one is withheld, never sent there.
    monkeypatch.setenv("LOUNGE_TRACE_PROJECT", "qa-two")
    monkeypatch.setenv("LOUNGE_TRACE_PROJECTS", "qa-two")
    second = trace_export.export(c, eid)
    got = []
    trace_export.flush(c, lambda run, data: got.append(json.loads(data)["project"]))
    assert got == ["qa-two"]
    by_run = {i["run"]: i for i in trace_export.items(c, trace_export.OUTBOX)}
    assert by_run[first["run"]]["status"] == "withheld"
    assert by_run[first["run"]]["withheld"] == "project changed"
    assert by_run[second["run"]]["status"] == "sent"
    # Nothing withheld goes later, even when the old project is allowed again.
    monkeypatch.setenv("LOUNGE_TRACE_PROJECT", "qa-one")
    monkeypatch.setenv("LOUNGE_TRACE_PROJECTS", "qa-one,qa-two")
    assert trace_export.flush(c, lambda run, data: got.append(run)) == []


@pytest.mark.parametrize(
    "change, why",
    [
        (lambda m: m.delenv("LOUNGE_TRACE_EXPORT"), "not opted in"),
        (lambda m: m.setenv("LOUNGE_TRACE_PROJECTS", "other"), "project not allowed"),
    ],
)
def test_a_queued_trace_is_not_sent_once_consent_is_gone(
    c, opted_in, monkeypatch, change, why
):
    eid = synthetic(c)
    item = trace_export.export(c, eid)
    change(monkeypatch)
    got = []
    assert trace_export.flush(c, lambda run, data: got.append(run)) == []
    assert got == []
    (left,) = trace_export.items(c, trace_export.OUTBOX)
    assert (
        left["run"] == item["run"]
        and left["status"] == "withheld"
        and left["withheld"] == why
    )


def test_a_trace_of_an_event_no_longer_synthetic_or_gone_is_withheld(c, opted_in):
    eid = synthetic(c)
    trace_export.export(c, eid)
    c.q(
        "UPDATE events SET data=json_remove(data,'$.payload.synthetic') WHERE id=?",
        eid,
    )
    got = []
    assert trace_export.flush(c, lambda run, data: got.append(run)) == []
    assert trace_export.status(c)["counts"] == {"withheld": 1}


def test_a_failure_while_allowed_is_kept_and_sent_once(c, opted_in):
    eid = synthetic(c)
    item = trace_export.export(c, eid)
    calls = []

    def flaky(run, data):
        calls.append(run)
        if len(calls) == 1:
            raise TimeoutError("slow")

    assert trace_export.flush(c, flaky) == []
    assert trace_export.flush(c, flaky) == [item["run"]]
    assert trace_export.flush(c, flaky) == []
    assert calls == [item["run"], item["run"]]
    (left,) = trace_export.items(c, trace_export.OUTBOX)
    assert left["status"] == "sent" and left["attempts"] == 2
