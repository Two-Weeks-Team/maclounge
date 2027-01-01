"""Approved mail and calendar actions delivered to a synthetic recipient, run as its own process on 127.0.0.1.

The recipient stands in for a mail server and a calendar; it proves the ledger's path from approval to one delivery
and its lookup, not any provider. The earlier steps (proposal, preview, prepare-only approval, refusal without
nagging, the 9 second correction and a direct reply) are the replay scenes R01 to R09, which run the same ledger.
"""

import json
import socket
import subprocess
import sys
import time
from pathlib import Path

import httpx
import pytest
from cottage import core
from cottage.core import Core, stamp
from lounge.daemon import drain
from lounge.executor import recipient, tick
from lounge.paths import ROOT

BACKENDS = ["ref"] + (["rust"] if core._core else [])
SERVICE = (
    Path(__file__).resolve().parents[2]
    / "services"
    / "synthetic-recipient"
    / "recipient.py"
)
ACTIONS = dict(
    send_email=dict(to="min@example.invalid", subject="시안", body="12월 17일 전달"),
    create_event=dict(
        title="시안 전달",
        start="2026-12-17T10:00:00+09:00",
        end="2026-12-17T10:30:00+09:00",
        description="12월 17일 전달",
    ),
)


@pytest.fixture
def sink(tmp_path):
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    proc = subprocess.Popen(
        [
            sys.executable,
            str(SERVICE),
            "--home",
            str(tmp_path / "recipient"),
            "--port",
            str(port),
        ],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    url = f"http://127.0.0.1:{port}"
    for _ in range(100):
        try:
            if httpx.get(url + "/deliveries").status_code == 200:
                break
        except httpx.HTTPError:
            time.sleep(0.05)
    else:
        proc.kill()
        raise RuntimeError("recipient did not start")
    yield url
    proc.terminate()
    proc.wait(5)


@pytest.fixture(params=BACKENDS)
def c(request, tmp_path):
    return Core(tmp_path / "lounge.db", request.param)


def meeting(version, day):
    e = json.loads((ROOT / "fixtures/meeting.json").read_text())
    # Both versions describe the fixed 2026 calendar fixture, regardless of the test date.
    e["ts"] = "2026-12-16T09:00:00+09:00"
    e["payload"].update(
        source_account="google:work",
        occurrence="slot1",
        source_version=version,
        read_mail=f"12월 {day}일 전달",
    )
    return e


def propose(c, tool, day=17):
    _, e = c.ingest(meeting(1 if day == 17 else 2, day))
    args = dict(ACTIONS[tool])
    if day != 17:
        args = {k: v.replace("17", str(day)) for k, v in args.items()}
    ev = c.add_evidence(
        dict(event_id=e["id"], source_ref="mail", excerpt=f"12월 {day}일 전달")
    )
    v = c.record_verdict(
        dict(event_id=e["id"], decision="act", evidence_ids=[ev["id"]])
    )
    return c.request_approval(
        dict(verdict_id=v["id"], tool=tool, evidence_ids=v["evidence_ids"], args=args)
    )


def decide(c, r, kind="approve"):
    return c.decide(
        # Approved on the Mac: a phone approval also waits for the phone's confirmation, which test_phone_confirm covers.
        dict(request_id=r["id"], type=kind, device="mac", digest=r["digest"])
    )


def delivered(url):
    return httpx.get(url + "/deliveries").json()


def states(c):
    return sorted(r["state"] for r in c.data("SELECT data FROM receipts"))


@pytest.mark.parametrize("tool", ACTIONS)
def test_an_approved_action_reaches_the_recipient_once(c, sink, tool):
    execute, _ = recipient(sink)
    r = propose(c, tool)
    # The preview the person approved is exactly what is delivered.
    assert r["args"] == ACTIONS[tool]
    decide(c, r)
    assert (
        tick(c, stamp(seconds=5), execute=execute) == []
    )  # Still inside the undo window.
    (done,) = tick(c, stamp(seconds=11), execute=execute)
    assert done["state"] == "done" and done["result"]["delivered"] in ("mail", "events")
    assert tick(c, stamp(seconds=12), execute=execute) == []
    (got,) = delivered(sink)
    assert got["attempts"] == 1
    body = httpx.get(f"{sink}/deliveries/{got['id']}").json()["body"]
    assert body == ACTIONS[tool]


@pytest.mark.parametrize("tool", ACTIONS)
@pytest.mark.parametrize("how", ["reject", "cancel", "correction"])
def test_nothing_reaches_the_recipient_without_a_standing_approval(c, sink, tool, how):
    execute, _ = recipient(sink)
    r = propose(c, tool)
    if how == "reject":
        decide(c, r, "reject")
    else:
        rec = decide(c, r)
        if how == "cancel":
            c.cancel(r["id"])
        else:
            time.sleep(9)
            assert stamp() < rec["undo_until"]
            c.ingest(meeting(2, 18))
    drain(c)
    tick(c, stamp(seconds=11), execute=execute)
    tick(c, stamp(seconds=12), execute=execute)
    assert delivered(sink) == []


@pytest.mark.parametrize("tool", ACTIONS)
def test_a_lost_response_is_looked_up_and_never_sent_again(c, sink, tool):
    execute, _ = recipient(sink, timeout=0.5)
    httpx.post(sink + "/control/lose", json=dict(count=1))
    decide(c, propose(c, tool))
    (done,) = tick(c, stamp(seconds=11), execute=execute)
    assert done["state"] == "done" and done["result"]["recovered"] is True
    assert tick(c, stamp(days=1), execute=execute) == []
    (got,) = delivered(sink)
    assert got["attempts"] == 1


@pytest.mark.parametrize("tool", ACTIONS)
def test_a_run_stopped_mid_delivery_is_settled_by_lookup(c, sink, tool):
    execute, lookup = recipient(sink)
    rec = decide(c, propose(c, tool))
    ((req, r),) = c.claim_executable(stamp(seconds=11))
    execute(
        c, req, r
    )  # The request reached the recipient, then the host stopped before writing the result.
    (settled,) = c.recover(lambda key: lookup(c, key))
    assert settled["id"] == rec["id"] and settled["state"] == "done"
    assert tick(c, stamp(days=1), execute=execute) == []
    assert [d["attempts"] for d in delivered(sink)] == [1]


@pytest.mark.parametrize("tool", ACTIONS)
def test_an_unreachable_recipient_fails_and_sends_nothing(c, sink, tool, tmp_path):
    down, _ = recipient("http://127.0.0.1:9", timeout=0.5)
    decide(c, propose(c, tool))
    (r,) = tick(c, stamp(seconds=11), execute=down)
    assert r["state"] == "failed"
    assert delivered(sink) == []


def test_the_service_delivers_through_a_named_local_recipient_only(
    c, sink, monkeypatch
):
    from lounge import service

    monkeypatch.setenv("LOUNGE_RECIPIENT_URL", sink)
    execute, _ = service.delivery("live")
    decide(c, propose(c, "send_email"))
    (done,) = tick(c, stamp(seconds=11), execute=execute)
    assert done["state"] == "done" and len(delivered(sink)) == 1
    monkeypatch.setenv("LOUNGE_RECIPIENT_URL", "https://mail.example.com")
    with pytest.raises(ValueError, match="local"):
        service.delivery("live")
    for sneaky in (
        "http://127.0.0.1:1@mail.example.com",
        "https://127.0.0.1:1",
        "http://127.0.0.2:1",
    ):
        monkeypatch.setenv("LOUNGE_RECIPIENT_URL", sneaky)
        with pytest.raises(ValueError, match="local"):
            service.delivery("live")
    monkeypatch.delenv("LOUNGE_RECIPIENT_URL")
    assert service.delivery("live")[0].__name__ == "local_files"
    assert service.delivery("replay")[0].__name__ == "mock"


@pytest.mark.parametrize(
    "answer, found, state",
    [
        ("502", False, "unknown"),
        ("read_error", False, "unknown"),
        ("bad_json", False, "unknown"),
        ("read_error", True, "done"),
        ("502", True, "done"),
        ("400", False, "failed"),
        ("400", True, "done"),
    ],
)
def test_a_send_that_may_have_arrived_is_looked_up_never_failed(
    c, monkeypatch, answer, found, state
):
    posts = []

    def handle(request):
        if request.method == "GET":
            if found:
                return httpx.Response(200, json=dict(kind="mail", id="m1"))
            return httpx.Response(404)
        posts.append(request)
        if answer == "read_error":
            raise httpx.ReadError(
                "connection broke after the request left", request=request
            )
        if answer == "bad_json":
            return httpx.Response(200, content=b"<html>")
        return httpx.Response(int(answer))

    real = httpx.Client
    monkeypatch.setattr(
        httpx, "Client", lambda **kw: real(transport=httpx.MockTransport(handle), **kw)
    )
    execute, _ = recipient("http://127.0.0.1:1")
    decide(c, propose(c, "send_email"))
    (done,) = tick(c, stamp(seconds=11), execute=execute)
    assert done["state"] == state and len(posts) == 1
    assert not tick(c, stamp(days=1), execute=execute) and len(posts) == 1


def test_the_service_keeps_one_client_per_recipient(monkeypatch):
    from lounge import service

    made = []
    monkeypatch.setattr(
        service, "recipient", lambda url: made.append(url) or (object(), object())
    )
    monkeypatch.setattr(service, "RECIPIENTS", {})
    monkeypatch.setenv("LOUNGE_RECIPIENT_URL", "http://127.0.0.1:1")
    first = service.delivery("live")
    assert service.delivery("live") is first and made == ["http://127.0.0.1:1"]


@pytest.mark.parametrize(
    "post, found, state",
    [
        (502, httpx.Response(200, content=b"not-json"), "unknown"),
        (502, httpx.Response(200, json={}), "unknown"),
        (502, httpx.Response(200, json=dict(kind="events", id="m1")), "unknown"),
        (502, httpx.Response(200, json=dict(kind="mail", id=None)), "unknown"),
        (502, httpx.Response(500), "unknown"),
        (400, httpx.Response(500), "unknown"),
        (400, httpx.Response(200, content=b"not-json"), "unknown"),
        (200, httpx.Response(404), "unknown"),
        (502, httpx.Response(200, json=dict(kind="mail", id="m1")), "done"),
    ],
)
def test_only_a_record_that_shows_this_delivery_settles_it(
    c, monkeypatch, post, found, state
):
    posts = []

    def handle(request):
        if request.method == "GET":
            return found
        posts.append(request)
        if post == 200:
            return httpx.Response(200, json=dict(id=None))
        return httpx.Response(post)

    real = httpx.Client
    monkeypatch.setattr(
        httpx, "Client", lambda **kw: real(transport=httpx.MockTransport(handle), **kw)
    )
    execute, lookup = recipient("http://127.0.0.1:1")
    decide(c, propose(c, "send_email"))
    (done,) = tick(c, stamp(seconds=11), execute=execute)
    assert done["state"] == state and len(posts) == 1
    assert not tick(c, stamp(days=1), execute=execute) and len(posts) == 1


def test_recovery_keeps_a_run_unknown_when_the_record_cannot_settle_it(c, monkeypatch):
    def handle(request):
        return httpx.Response(200, json=dict(kind="events", id="e1"))

    real = httpx.Client
    monkeypatch.setattr(
        httpx, "Client", lambda **kw: real(transport=httpx.MockTransport(handle), **kw)
    )
    _, lookup = recipient("http://127.0.0.1:1")
    decide(c, propose(c, "send_email"))
    ((_, r),) = c.claim_executable(stamp(seconds=11))
    c.q(
        "UPDATE receipts SET data=json_set(data,'$.plan',json(?)) WHERE id=?",
        '{"recipient": "http://127.0.0.1:1", "kind": "mail"}',
        r["id"],
    )
    (out,) = c.recover(lambda key: lookup(c, key))
    assert out["state"] == "unknown"


@pytest.mark.parametrize(
    "case", ["valid", "post_wrong_kind", "changed_url", "same_url"]
)
def test_a_delivery_is_settled_only_by_its_own_recipient_and_kind(c, monkeypatch, case):
    asked = []

    def handle(request):
        asked.append((request.method, request.url.port))
        kind = "events" if case == "post_wrong_kind" else "mail"
        return httpx.Response(200, json=dict(kind=kind, id="r1"))

    real = httpx.Client
    monkeypatch.setattr(
        httpx, "Client", lambda **kw: real(transport=httpx.MockTransport(handle), **kw)
    )
    execute, lookup = recipient("http://127.0.0.1:1")
    decide(c, propose(c, "send_email"))
    if case.endswith("_url"):
        ((req, r),) = c.claim_executable(stamp(seconds=11))
        execute(c, req, r)  # It stops here, before the run is settled.
        if case == "changed_url":
            _, lookup = recipient("http://127.0.0.1:2")
        (settled,) = c.recover(lambda key: lookup(c, key))
    else:
        (settled,) = tick(c, stamp(seconds=11), execute=execute)
    assert not tick(c, stamp(days=1), execute=execute)
    assert settled["state"] == ("done" if case in ("valid", "same_url") else "unknown")
    assert ("GET", 2) not in asked and asked.count(("POST", 1)) == 1
