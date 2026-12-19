import json
import socket
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread

import httpx
import pytest
from cottage.core import Core, canonical, stamp


def test_model_status(monkeypatch):
    from lounge.connections import live_model, model_status

    monkeypatch.delenv("LOUNGE_MODEL", raising=False)
    assert not model_status()["ready"]
    monkeypatch.setenv("LOUNGE_MODEL", "no-provider")
    with pytest.raises(ValueError, match="provider:model"):
        live_model()
    monkeypatch.setenv("LOUNGE_MODEL", "openai:unit")
    monkeypatch.delenv("OPENAI_API_KEY", raising=False)
    assert not model_status()["ready"]
    monkeypatch.setenv("OPENAI_API_KEY", "only-for-unit-tests")
    assert model_status()["ready"] and "only-for-unit-tests" not in json.dumps(
        model_status()
    )


def test_feed_and_source(tmp_path, monkeypatch):
    from lounge.connections import download, refresh
    from lounge.runner import seed

    def respond(req):
        if req.url.path == "/feed":
            return httpx.Response(
                200,
                headers={"content-type": "application/rss+xml"},
                content=b"<rss><channel><item><title>A</title><link>https://example.org/a</link><description>entry</description></item></channel></rss>",
            )
        return httpx.Response(
            200,
            headers={"content-type": "text/html"},
            content=b"<html><title>Notice</title><body><script>ignore</script><main>call for entries</main></body></html>",
        )

    monkeypatch.setattr(
        socket,
        "getaddrinfo",
        lambda *args, **kw: [(2, 1, 6, "", ("93.184.216.34", 443))],
    )
    c = Core(tmp_path / "db")
    seed(c)
    config = tmp_path / "feeds.json"
    config.write_text(
        json.dumps(["https://example.org/feed", "https://example.org/news"])
    )
    monkeypatch.setenv("LOUNGE_FEEDS", str(config))
    with httpx.Client(transport=httpx.MockTransport(respond)) as client:
        assert refresh(c, client) == 2
        assert refresh(c, client) == 0
        assert [e["payload"]["text"] for e in c.next_pending_events(10)] == [
            "entry",
            "call for entries",
        ]
        for url in [
            "http://example.org",
            "https://user@example.org",
            "https://example.org:8000",
        ]:
            with pytest.raises(ValueError):
                download(client, url)
        monkeypatch.setattr(
            socket, "getaddrinfo", lambda *a, **kw: [(2, 1, 6, "", ("127.0.0.1", 443))]
        )
        with pytest.raises(ValueError):
            download(client, "https://localhost/")


def test_changed_posting_at_the_same_url_is_judged_again(tmp_path, monkeypatch):
    from lounge.connections import refresh
    from lounge.runner import seed

    body = {"text": "마감 17일"}

    def respond(req):
        item = f"<item><title>공고</title><link>https://example.org/a</link><description>{body['text']}</description></item>"
        return httpx.Response(
            200,
            headers={"content-type": "application/rss+xml"},
            content=f"<rss><channel>{item}</channel></rss>".encode(),
        )

    monkeypatch.setattr(
        socket, "getaddrinfo", lambda *a, **kw: [(2, 1, 6, "", ("93.184.216.34", 443))]
    )
    c = Core(tmp_path / "db")
    seed(c)
    config = tmp_path / "feeds.json"
    config.write_text(json.dumps(["https://example.org/feed"]))
    monkeypatch.setenv("LOUNGE_FEEDS", str(config))
    with httpx.Client(transport=httpx.MockTransport(respond)) as client:
        counts = []
        for text in ["마감 17일", "마감   17일", "마감 18일"]:
            body["text"] = text
            counts.append(refresh(c, client))
    assert counts == [1, 0, 1]
    assert [e["payload"]["text"] for e in c.next_pending_events(10)] == [
        "마감 17일",
        "마감 18일",
    ]
    # Polling an unchanged posting writes nothing.
    assert c.q("SELECT count(*) FROM verdicts") in ([(0,)], [[0]])


# A meeting follow-up states what was agreed, as the meeting's mail does.
AGREED = "시안은 12월 18일까지 공유하기로 했습니다."
FOLLOW_UP = "안녕하세요. 시안을 12월 18일까지 공유하겠습니다. 감사합니다."


@contextmanager
def synthetic_server():
    requests = []

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            requests.append(req)
            tools = [
                json.loads(m["content"]) for m in req["messages"] if m["role"] == "tool"
            ]
            ids = [t["evidence_id"] for t in tools if "evidence_id" in t]
            actions = [
                ("read_prior_state", {}),
                ("read_calendar", {}),
                ("read_mail", {}),
                (
                    "submit_verdict",
                    dict(
                        decision="act",
                        reason_code="user_pref",
                        rationale="synthetic",
                        evidence_ids=ids,
                    ),
                ),
                ("write_draft", dict(kind="email", content=FOLLOW_UP)),
                (
                    "send_email",
                    dict(
                        to="min@example.invalid",
                        subject="Follow up",
                        body=FOLLOW_UP,
                        evidence_ids=ids,
                    ),
                ),
            ]
            i = len(tools)
            message = {"role": "assistant", "content": "done"}
            if i < len(actions):
                name, args = actions[i]
                message.update(
                    content=None,
                    tool_calls=[
                        dict(
                            id=f"call_{i}",
                            type="function",
                            function=dict(name=name, arguments=json.dumps(args)),
                        )
                    ],
                )
            raw = json.dumps(
                dict(
                    id=f"chatcmpl-{i}",
                    object="chat.completion",
                    created=1,
                    model=req["model"],
                    choices=[
                        dict(
                            index=0,
                            message=message,
                            finish_reason="tool_calls" if i < len(actions) else "stop",
                        )
                    ],
                )
            ).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield f"http://127.0.0.1:{server.server_port}/v1", requests
    finally:
        server.shutdown()
        server.server_close()
        thread.join()


def test_provider_loopback(tmp_path, monkeypatch):
    from lounge.connections import grant_mcp
    from lounge.executor import local_files, tick
    from lounge.paths import ROOT
    from lounge.runner import handle, resolve, seed

    old = socket.socket.connect

    def local_only(s, address):
        if isinstance(address, tuple):
            assert address[0] in ("127.0.0.1", "::1")
        return old(s, address)

    monkeypatch.setattr(socket.socket, "connect", local_only)
    for k in (
        "LOUNGE_MCP_URL",
        "OPENAI_ORG_ID",
        "OPENAI_ORGANIZATION",
        "OPENAI_PROJECT",
        "OPENAI_PROXY",
        "OPENAI_API_BASE",
    ):
        monkeypatch.delenv(k, raising=False)
    mcp_calls = []
    with (
        synthetic_server() as (url, requests),
        mcp_server(
            monkeypatch,
            synthetic_mcp(mcp_calls, "Invitation sk-must-not-leak. " + AGREED),
        ),
    ):
        monkeypatch.setenv("NO_PROXY", "127.0.0.1")
        monkeypatch.setenv("OPENAI_BASE_URL", url)
        monkeypatch.setenv("OPENAI_API_KEY", "test-only")
        monkeypatch.setenv("LOUNGE_MODEL", "openai:fixture")
        # A price is confirmed for the fixture model; without one the route holds before any call.
        monkeypatch.setenv("LOUNGE_MODEL_COSTS", '{"openai:fixture": 0}')
        c = Core(tmp_path / "db")
        seed(c)
        event = json.loads((ROOT / "fixtures/meeting.json").read_text())
        # Live, mail and calendar come only through the grant; the fixture's own read fields are not used.
        grant_mcp(c, "gmail:work")
        event["payload"]["source_account"] = "gmail:work"
        event["payload"]["read_mail"] = "PLANTED"
        e = handle(c, event, "live")
        t = c.trace(e["id"])
        (r,) = t["approval_requests"]
        assert len(requests) == 6 and not t["receipts"]
        assert not (tmp_path / "outbox").exists()
        assert not tick(c, just_before(resolve(c, r, "approve")), execute=local_files)
        (receipt,) = tick(c, stamp(seconds=11), execute=local_files)
        assert receipt["result"]["local_only"] and len(requests) == 7
        assert "sk-must-not-leak" not in json.dumps(requests)
        assert "PLANTED" not in json.dumps(requests)
        assert [x[0] for x in mcp_calls] == ["calendar", "mail"]
        assert len(list((tmp_path / "outbox").glob("*.eml"))) == 1


@contextmanager
def mcp_server(monkeypatch, api):
    """A synthetic MCP server on loopback; yields a function that stops it."""
    import time

    import uvicorn

    sock = socket.socket()
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    monkeypatch.setenv("NO_PROXY", "127.0.0.1")
    monkeypatch.setenv("LOUNGE_MCP_URL", f"http://127.0.0.1:{port}/mcp")
    server = uvicorn.Server(
        uvicorn.Config(api.streamable_http_app(), log_level="error", ws="none")
    )
    thread = Thread(target=server.run, kwargs={"sockets": [sock]}, daemon=True)
    thread.start()

    def stop():
        server.should_exit = True
        thread.join(10)
        sock.close()

    try:
        for _ in range(100):
            if server.started:
                break
            time.sleep(0.05)
        assert server.started
        yield stop
    finally:
        stop()


def synthetic_mcp(
    calls, mail="Invitation from demo@example.invalid", calendar="Review"
):
    from mcp.server.fastmcp import FastMCP

    api = FastMCP("synthetic", stateless_http=True, json_response=True)

    @api.tool()
    def read_mail(query: str, limit: int):
        calls.append(("mail", query, limit))
        if mail is None:
            raise RuntimeError("mailbox unavailable")
        if mail == "slow":
            import time

            time.sleep(3)
        return mail

    @api.tool()
    def read_calendar(start: str, end: str):
        calls.append(("calendar", start, end))
        return calendar

    @api.tool()
    def send_email():
        calls.append("unexpected")
        return "disabled"

    return api


EVENT = dict(
    kind="calendar.ended",
    subject="Review",
    ts="2026-12-14T10:00:00Z",
    payload=dict(source_account="gmail:work"),
)


def test_mcp_reads_only(monkeypatch, tmp_path):
    from lounge.connections import grant_mcp, source_text

    calls = []
    c = Core(tmp_path / "db")
    with mcp_server(monkeypatch, synthetic_mcp(calls)):
        grant_mcp(c, "gmail:work")
        assert source_text(EVENT, "read_mail", "replay", c) == "Review" and not calls
        result = source_text(EVENT, "read_mail", "live", c)
        assert "Invitation" in result and "demo@" not in result
        assert "Review" in source_text(EVENT, "read_calendar", "live", c)
    assert calls == [
        ("mail", "Review", 10),
        ("calendar", "2026-12-13T10:00:00+00:00", "2026-12-15T10:00:00+00:00"),
    ]


def refused(c, event=EVENT, name="read_mail"):
    import asyncio

    from lounge.connections import SourceUnavailable, mcp_read

    with pytest.raises(SourceUnavailable) as caught:
        asyncio.run(mcp_read(c, name, event))
    return str(caught.value)


def test_mcp_refuses_what_was_not_granted(monkeypatch, tmp_path):
    import asyncio

    from lounge.connections import grant_mcp, mcp_read, revoke_mcp

    calls = []
    c = Core(tmp_path / "db")
    api = synthetic_mcp(calls)
    with mcp_server(monkeypatch, api) as stop:
        assert refused(c) == "not granted"
        with pytest.raises(ValueError):
            asyncio.run(mcp_read(c, "send_email", EVENT))
        grant_mcp(c, "gmail:work")
        other = dict(EVENT, payload=dict(source_account="gmail:home"))
        assert refused(c, other) == "other account"
        assert refused(c, dict(EVENT, payload={})) == "other account"
        # The server lists one more tool after the grant: nothing is called until it is granted again.
        api.add_tool(lambda: "new", name="delete_mail")
        assert refused(c) == "tool list changed"
        grant_mcp(c, "gmail:work")
        assert asyncio.run(mcp_read(c, "read_mail", EVENT))
        revoke_mcp(c)
        assert refused(c) == "revoked"
        grant_mcp(c, "gmail:work")
        stop()
        assert refused(c) not in ("", "revoked")
    assert calls == [("mail", "Review", 10)]


@pytest.mark.parametrize("mail", [None, "slow"])
def test_mcp_failure_and_timeout_are_refused(monkeypatch, tmp_path, mail):
    from lounge import connections

    monkeypatch.setattr(connections, "MCP_TIMEOUT_S", 1)
    calls = []
    c = Core(tmp_path / "db")
    with mcp_server(monkeypatch, synthetic_mcp(calls, mail)):
        connections.grant_mcp(c, "gmail:work")
        reason = refused(c)
    assert reason == ("timeout" if mail == "slow" else reason) and reason
    assert calls == [("mail", "Review", 10)]


def test_mcp_returns_text_only():
    from lounge.connections import SourceUnavailable, result_text

    assert (
        result_text([dict(type="text", text="a"), dict(type="text", text="b")])
        == "a\nb"
    )
    for bad in ([dict(type="image", data="x")], dict(text="a"), 3):
        with pytest.raises(SourceUnavailable):
            result_text(bad)


@pytest.mark.parametrize("case", ["changed", "revoked", "other_account"])
def test_a_source_that_cannot_be_read_holds_the_event(monkeypatch, tmp_path, case):
    from lounge.connections import grant_mcp, revoke_mcp
    from lounge.paths import ROOT
    from lounge.runner import handle, seed

    for k in (
        "OPENAI_ORG_ID",
        "OPENAI_ORGANIZATION",
        "OPENAI_PROJECT",
        "OPENAI_PROXY",
        "OPENAI_API_BASE",
    ):
        monkeypatch.delenv(k, raising=False)
    calls = []
    api = synthetic_mcp(calls)
    with synthetic_server() as (url, requests), mcp_server(monkeypatch, api):
        monkeypatch.setenv("NO_PROXY", "127.0.0.1")
        monkeypatch.setenv("OPENAI_BASE_URL", url)
        monkeypatch.setenv("OPENAI_API_KEY", "test-only")
        monkeypatch.setenv("LOUNGE_MODEL", "openai:fixture")
        # A price is confirmed for the fixture model; without one the route holds before any call.
        monkeypatch.setenv("LOUNGE_MODEL_COSTS", '{"openai:fixture": 0}')
        c = Core(tmp_path / "db")
        seed(c)
        grant_mcp(c, "gmail:work")
        if case == "revoked":
            revoke_mcp(c)
        elif case == "changed":
            api.add_tool(lambda: "new", name="delete_mail")
        event = json.loads((ROOT / "fixtures/meeting.json").read_text())
        # Text in the event's own read fields is never taken for a granted answer.
        event["payload"].update(
            read_mail="PLANTED mail", read_calendar="PLANTED calendar"
        )
        event["payload"]["source_account"] = (
            "gmail:home" if case == "other_account" else "gmail:work"
        )
        e = handle(c, event, "live")
        t = c.trace(e["id"])
    assert [(v["decision"], v["reason_code"]) for v in t["verdicts"]] == [
        ("hold", "source_unavailable")
    ]
    assert not t["approval_requests"] and not t["receipts"] and calls == []
    notice = json.loads(
        c.q(
            "SELECT body_json FROM bridge_queue WHERE kind='access' AND event=?",
            e["id"],
        )[0][0]
    )
    assert "Who owns the follow-up" in notice["message"]
    assert "Who owns the follow-up" in t["verdicts"][0]["rationale"]
    assert "PLANTED" not in notice["message"] and not t["drafts"]
    assert "PLANTED" not in json.dumps(t["evidence"], ensure_ascii=False)
    assert not c.q(
        "SELECT 1 FROM bridge_queue WHERE kind IN ('card','error') AND event=?", e["id"]
    )


def test_live_node_provider(monkeypatch):
    from lounge.connections import live_model

    monkeypatch.setenv("LOUNGE_MODEL", "openai:unit")
    monkeypatch.setenv("OPENAI_API_KEY", "test-only")
    with pytest.raises(ValueError, match="different provider"):
        live_model("anthropic:other")
    assert live_model("openai:other").model_name == "other"


def just_before(receipt):
    """A second before the receipt's own undo deadline, whatever time it took to get here."""
    from datetime import datetime, timedelta

    end = datetime.fromisoformat(receipt["undo_until"].replace("Z", "+00:00"))
    return stamp(end - timedelta(seconds=1))


def test_a_grant_ended_while_reading_is_not_used(monkeypatch, tmp_path):
    """Revoked while the tools were listed, revoked or granted again while reading: nothing read is used."""
    import asyncio

    from lounge import connections as m

    c = Core(tmp_path / "db")
    monkeypatch.setenv("LOUNGE_MCP_URL", "http://127.0.0.1:9/mcp")
    invoked, when = [], {}

    class Stub:
        def __init__(self, name):
            self.name, self.description = name, "synthetic"
            self.args_schema = dict(
                type="object",
                properties={k: dict(type=v) for k, v in m.MCP_READS[name].items()},
            )

        async def ainvoke(self, call):
            invoked.append(self.name)
            if when.get("read") == "revoke":
                m.revoke_mcp(c)
            if when.get("read") == "regrant":
                # Revoked and granted again for the same address and account while the answer was on its way.
                m.revoke_mcp(c)
                again = dict(m.mcp_grant(c), id="a-new-grant", revoked_at=None)
                c.q(
                    "UPDATE store_items SET data=? WHERE ns='connections' AND key='mcp'",
                    json.dumps(again),
                )
            return "synthetic"

    async def tools(url):
        if when.pop("list", None):
            m.revoke_mcp(c)
        return [Stub(k) for k in m.MCP_READS]

    monkeypatch.setattr(m, "mcp_tools", tools)
    m.grant_mcp(c, "gmail:work")
    assert asyncio.run(m.mcp_read(c, "read_mail", EVENT)) == "synthetic"
    for step in (dict(list=True), dict(read="revoke"), dict(read="regrant")):
        m.grant_mcp(c, "gmail:work")
        when.clear()
        when.update(step)
        before = len(invoked)
        assert refused(c) == "revoked"
        assert len(invoked) - before == (0 if "list" in step else 1)


def test_replay_keeps_reading_the_event_fields(monkeypatch, tmp_path):
    from lounge.connections import SourceUnavailable, grant_mcp, revoke_mcp, source_text

    calls = []
    c = Core(tmp_path / "db")
    event = dict(EVENT, payload=dict(source_account="gmail:work", read_mail="recorded"))
    with mcp_server(monkeypatch, synthetic_mcp(calls)):
        grant_mcp(c, "gmail:work")
        revoke_mcp(c)
        assert source_text(event, "read_mail", "replay", c) == "recorded"
    monkeypatch.delenv("LOUNGE_MCP_URL")
    fresh = Core(tmp_path / "other")
    # Live with no MCP at all: the field is still not taken for an answer.
    with pytest.raises(SourceUnavailable):
        source_text(event, "read_mail", "live", fresh)
    assert source_text(event, "read_mail", "replay", fresh) == "recorded"
    assert calls == []


@pytest.mark.parametrize(
    "reason,state,asks",
    [
        ("not granted", "not_connected", True),
        ("revoked", "revoked", True),
        ("other account", "other_account", True),
        ("timeout", "unavailable", False),
        ("tool error", "unavailable", False),
    ],
)
def test_a_source_not_read_tells_the_devices_what_it_waits_on(reason, state, asks):
    from lounge.connections import access_notice

    n = access_notice("read_calendar", reason)
    assert n["source"] == "일정" and n["state"] == state
    # Permission is asked for only where permission is what is missing; the reason's own text is never shown.
    assert ("permission" in n["message"]) == asks and reason not in n["message"]


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_one_account_read_again_does_not_clear_another_accounts_notice(
    monkeypatch, tmp_path, backend
):
    from lounge import agent
    from lounge.connections import grant_mcp
    from lounge.runner import handle, seed
    from lounge.scenes import SCENES
    from test_retrieval import Scripted

    steps = [["read_prior_state", {}], ["read_mail", {}]]
    monkeypatch.setattr(agent, "live_model", lambda *a: Scripted(steps=steps))
    c = Core(tmp_path / "db", backend)
    seed(c)
    scene = SCENES["promise_17"]

    def mail(account, n):
        handle(
            c,
            dict(
                scene,
                payload=dict(
                    scene["payload"], source_account=account, external_id=f"n{n}"
                ),
            ),
            "live",
        )

    def notices():
        rows = [
            json.loads(b)
            for (b,) in c.q(
                "SELECT body_json FROM bridge_queue WHERE kind='access' ORDER BY seq"
            )
        ]
        open_ = {}
        for x in rows:  # the Mac keeps one notice per key and drops it on "ok"
            if x["state"] == "ok":
                open_.pop(x["key"], None)
            else:
                open_[x["key"]] = x["message"]
        return rows, open_

    with mcp_server(monkeypatch, synthetic_mcp([])):
        mail("gmail:home", 1)  # nothing granted: home waits on permission
        mail("gmail:work", 2)  # nothing granted: work waits too
        grant_mcp(c, "gmail:work")
        mail("gmail:work", 3)  # work is read now
    rows, open_ = notices()
    assert [x["state"] for x in rows] == ["not_connected", "not_connected", "ok"]
    # Only home's notice is left; the account itself is not in what the devices get.
    assert len(open_) == 1 and "gmail" not in json.dumps(rows)


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_held_item_is_looked_at_again_once_its_source_can_be_read(
    monkeypatch, tmp_path, backend
):
    from lounge import agent
    from lounge.connections import grant_mcp
    from lounge.runner import handle, seed
    from lounge.scenes import SCENES
    from lounge.service import cycle, recheck
    from test_retrieval import Scripted

    looks = []

    def model(*a):
        looks.append(1)
        return Scripted(steps=[["read_prior_state", {}], ["read_mail", {}]])

    monkeypatch.setattr(agent, "live_model", model)
    path = tmp_path / "db"
    c = Core(path, backend)
    seed(c)
    scene = SCENES["promise_17"]
    calls = []

    def timers():
        return c.q(
            "SELECT id,due FROM timers WHERE json_extract(data,'$.decision')='hold'"
        )

    def come_due():
        c.q(
            "UPDATE timers SET due=? WHERE json_extract(data,'$.decision')='hold'",
            stamp(seconds=-90),
        )

    def held():
        return [v["reason_code"] for v in c.trace(e["id"])["verdicts"]]

    with mcp_server(monkeypatch, synthetic_mcp(calls)):
        e = handle(
            c,
            dict(scene, payload=dict(scene["payload"], source_account="gmail:work")),
            "live",
        )
        assert (
            held() == ["source_unavailable"] and len(looks) == 1 and len(timers()) == 1
        )
        # Still no grant: the time comes and goes without a model or a read, and the look waits another hour.
        come_due()
        cycle(c, "live")
        assert len(looks) == 1 and not calls and held() == ["source_unavailable"]
        assert len(timers()) == 1 and timers()[0][1] > stamp(minutes=50)
        # Granted, and the time comes: one look, which reads the mail this time.
        grant_mcp(c, "gmail:work")
        come_due()
        recheck(c, "replay")  # a replay cycle never looks again
        assert len(looks) == 1
        cycle(c, "live")
        assert len(looks) == 2 and len(calls) == 1 and len(held()) == 2
        # The new verdict set its own time; nothing is looked at twice, before or after a restart.
        cycle(c, "live")
        c = Core(path, backend)
        cycle(c, "live")
        assert len(looks) == 2 and len(calls) == 1
        assert not c.trace(e["id"])["receipts"]


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_hold_already_answered_or_looked_at_enough_is_not_looked_at_again(
    monkeypatch, tmp_path, backend
):
    from lounge import agent, service
    from lounge.runner import handle, seed
    from lounge.scenes import SCENES
    from test_retrieval import Scripted

    looks = []

    def model(*a):
        looks.append(1)
        return Scripted(steps=[["read_prior_state", {}]])

    monkeypatch.setattr(agent, "live_model", model)
    c = Core(tmp_path / "db", backend)
    seed(c)
    e = handle(c, SCENES["promise_17"], "live")
    (v,) = c.trace(e["id"])["verdicts"]
    assert v["decision"] == "hold" and len(looks) == 1

    def come_due():
        c.q(
            "UPDATE timers SET due=? WHERE json_extract(data,'$.decision')='hold'",
            stamp(seconds=-90),
        )

    # Looked at as often as allowed: each look holds again, and after the last the item waits for the user.
    for _ in range(service.LOOKS + 2):
        come_due()
        service.recheck(c, "live")
    assert len(looks) == 1 + service.LOOKS
    assert not c.q("SELECT 1 FROM timers WHERE json_extract(data,'$.decision')='hold'")
    # A hold whose item moved on (an approval asked for it) is never looked at again.
    c2 = Core(tmp_path / "db2", backend)
    seed(c2)
    e2 = handle(c2, SCENES["promise_17"], "live")
    (v2,) = c2.trace(e2["id"])["verdicts"]
    c2.q("UPDATE timers SET due=? WHERE id=?", stamp(seconds=-90), v2["id"])
    monkeypatch.setattr(
        c2,
        "trace",
        lambda event, t=c2.trace: dict(t(event), approval_requests=[{"id": "x"}]),
    )
    service.recheck(c2, "live")
    assert len(looks) == 2 + service.LOOKS and not c2.q("SELECT 1 FROM timers")
    # A hold on an older revision is never looked at again; the newer one is judged on its own.
    c3 = Core(tmp_path / "db3", backend)
    seed(c3)
    scene = SCENES["promise_17"]
    old = handle(c3, scene, "live")
    moved = scene["payload"]["read_mail"].replace("17일", "18일")
    handle(
        c3,
        dict(scene, payload=dict(scene["payload"], source_version=2, read_mail=moved)),
        "live",
    )
    assert len(c3.q("SELECT 1 FROM events")) == 2
    before = len(looks)
    # The ledger drops the older revision's timer; one left behind (an earlier store) is still never looked at.
    assert not c3.q("SELECT 1 FROM timers WHERE event=?", old["id"])
    (ov,) = c3.trace(old["id"])["verdicts"]
    c3.q(
        "INSERT INTO timers VALUES(?,?,?,?)",
        ov["id"],
        old["id"],
        stamp(seconds=-90),
        canonical(ov),
    )
    service.recheck(c3, "live")
    assert len(looks) == before and not c3.q(
        "SELECT 1 FROM timers WHERE event=?", old["id"]
    )


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_notice_from_before_keys_is_cleared_only_by_its_own_event(
    monkeypatch, tmp_path, backend
):
    from lounge import agent
    from lounge.connections import grant_mcp
    from lounge.runner import handle, seed
    from lounge.scenes import SCENES
    from lounge.service import recheck
    from test_retrieval import Scripted

    monkeypatch.setattr(
        agent,
        "live_model",
        lambda *a: Scripted(steps=[["read_prior_state", {}], ["read_mail", {}]]),
    )
    c = Core(tmp_path / "db", backend)
    seed(c)
    scene = SCENES["promise_17"]

    def event(n, account):
        return handle(
            c,
            dict(
                scene,
                payload=dict(
                    scene["payload"], source_account=account, external_id=f"k{n}"
                ),
            ),
            "live",
        )

    with mcp_server(monkeypatch, synthetic_mcp([])):
        mine, other = event(1, "gmail:work"), event(2, "gmail:home")
        # As an earlier version left them: no key, known on the devices by the source alone.
        c.q("DELETE FROM bridge_queue WHERE kind='access'")
        for e in (mine, other):
            c.enqueue_bridge(
                "access",
                dict(source="메일", state="not_connected", message="메일 권한"),
                e["id"],
            )
        grant_mcp(c, "gmail:work")
        c.q(
            "UPDATE timers SET due=? WHERE json_extract(data,'$.decision')='hold'",
            stamp(seconds=-90),
        )
        recheck(c, "live")
    rows = c.q(
        "SELECT event,body_json FROM bridge_queue WHERE kind='access' ORDER BY seq"
    )
    oks = [(ev, json.loads(b)) for ev, b in rows if json.loads(b)["state"] == "ok"]
    # One old line stands for both accounts on the devices: the work read does not clear it while home's is open.
    assert not [b for _, b in oks if "key" not in b]
    shown = {}
    for _, b in rows:  # the Mac's reducer: by key, else by source
        b = json.loads(b)
        k = b.get("key") or b["source"]
        shown.pop(k, None) if b["state"] == "ok" else shown.__setitem__(
            k, b.get("message")
        )
    assert list(shown) == ["메일"]
    # Home is granted and read in turn: now every event the old line stood for is read, and the line goes.
    with mcp_server(monkeypatch, synthetic_mcp([])):
        grant_mcp(c, "gmail:home")
        c.q("UPDATE timers SET due=? WHERE event=?", stamp(seconds=-90), other["id"])
        recheck(c, "live")
    shown = {}
    for (b,) in c.q(
        "SELECT body_json FROM bridge_queue WHERE kind='access' ORDER BY seq"
    ):
        b = json.loads(b)
        k = b.get("key") or b["source"]
        shown.pop(k, None) if b["state"] == "ok" else shown.__setitem__(
            k, b.get("message")
        )
    assert shown == {}


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_an_old_notice_only_this_event_left_is_cleared_when_it_is_read(
    monkeypatch, tmp_path, backend
):
    from lounge import agent
    from lounge.connections import grant_mcp
    from lounge.runner import handle, seed
    from lounge.scenes import SCENES
    from lounge.service import recheck
    from test_retrieval import Scripted

    monkeypatch.setattr(
        agent,
        "live_model",
        lambda *a: Scripted(steps=[["read_prior_state", {}], ["read_mail", {}]]),
    )
    c = Core(tmp_path / "db", backend)
    seed(c)
    scene = SCENES["promise_17"]
    with mcp_server(monkeypatch, synthetic_mcp([])):
        e = handle(
            c,
            dict(scene, payload=dict(scene["payload"], source_account="gmail:work")),
            "live",
        )
        c.q("DELETE FROM bridge_queue WHERE kind='access'")
        c.enqueue_bridge(
            "access",
            dict(source="메일", state="not_connected", message="메일 권한"),
            e["id"],
        )
        grant_mcp(c, "gmail:work")
        c.q(
            "UPDATE timers SET due=? WHERE json_extract(data,'$.decision')='hold'",
            stamp(seconds=-90),
        )
        recheck(c, "live")
    oks = [
        json.loads(b)
        for (b,) in c.q("SELECT body_json FROM bridge_queue WHERE kind='access'")
    ]
    assert {"source": "메일", "state": "ok"} in oks


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_replay_hold_is_never_looked_at_by_a_live_cycle(
    monkeypatch, tmp_path, backend
):
    from lounge import agent
    from lounge.connections import grant_mcp
    from lounge.runner import handle, seed
    from lounge.scenes import SCENES
    from lounge.service import cycle

    models, calls = [], []
    monkeypatch.setattr(agent, "live_model", lambda *a: models.append(1))
    # The replay's recorded steps: it reads and holds for missing information.
    hold = dict(
        decision="hold",
        reason_code="info_missing",
        rationale="내용이 부족합니다.",
        evidence_ids=["$source"],
    )
    monkeypatch.setattr(
        agent,
        "lookup",
        lambda *a: [
            ["read_prior_state", {}],
            ["read_mail", {}],
            ["submit_verdict", hold],
        ],
    )
    c = Core(tmp_path / "db", backend)
    seed(c)
    scene = SCENES["promise_17"]
    with mcp_server(monkeypatch, synthetic_mcp(calls)):
        e = handle(
            c,
            dict(scene, payload=dict(scene["payload"], source_account="gmail:work")),
            "replay",
        )
        (v,) = c.trace(e["id"])["verdicts"]
        assert (v["decision"], v["mode"]) == ("hold", "replay")
        grant_mcp(c, "gmail:work")
        c.q("UPDATE timers SET due=?", stamp(seconds=-90))
        cycle(c, "live")
    assert (
        not models
        and not calls
        and not c.q("SELECT 1 FROM receipts WHERE event=?", e["id"])
    )
    # The replay's own look again stays a replay's.
    assert c.q("SELECT 1 FROM timers WHERE event=?", e["id"])


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_the_meeting_time_is_not_taken_for_what_is_due(monkeypatch, tmp_path, backend):
    from lounge import agent
    from lounge.connections import grant_mcp
    from lounge.runner import handle, seed
    from lounge.scenes import SCENES
    from test_retrieval import Scripted

    calendar = "고객 제안 회의 12월 14일 10:00-11:00. 참석자: client@example.invalid."
    mail = "제안서 PDF는 담당자 민준이 12월 18일까지 고객에게 보내기로 했습니다."

    def ids(a, name):
        return [x["evidence_id"] for x in a.json(name)]

    def verdict(*picked):
        def args(a):
            claims = [
                dict(
                    evidence_id=ids(a, n)[0],
                    kind="deadline",
                    value=v,
                    quote=q,
                    polarity="positive",
                )
                for n, v, q in picked
            ]
            return dict(
                decision="ask",
                reason_code="eligible_due_soon",
                rationale="회의 후속",
                question="12월 18일까지 보낼까요?",
                evidence_ids=ids(a, "read_mail"),
                claims=claims,
            )

        return args

    meeting = (
        "read_calendar",
        "12월 14일 10:00-11:00",
        "고객 제안 회의 12월 14일 10:00-11:00.",
    )
    due = ("read_mail", "12월 18일", mail)
    steps = [
        ["read_prior_state", {}],
        ["read_calendar", {}],
        ["read_mail", {}],
        ["submit_verdict", verdict(meeting, due)],
    ]
    monkeypatch.setattr(agent, "live_model", lambda *a: Scripted(steps=steps))
    c = Core(tmp_path / "db", backend)
    seed(c)
    scene = SCENES["promise_17"]
    with mcp_server(monkeypatch, synthetic_mcp([], mail=mail, calendar=calendar)):
        grant_mcp(c, "gmail:work")
        e = handle(
            c,
            dict(scene, payload=dict(scene["payload"], source_account="gmail:work")),
            "live",
        )
    t = c.trace(e["id"])
    (v,) = t["verdicts"]
    # The meeting's own time is set aside; what is due, from the mail, is the deadline the verdict keeps.
    assert v["decision"] == "ask" and [x["value"] for x in v["claims"]] == ["12월 18일"]


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_task_due_date_in_the_calendar_entry_is_kept_and_the_meeting_time_is_not(
    monkeypatch, tmp_path, backend
):
    from lounge import agent
    from lounge.connections import grant_mcp
    from lounge.runner import handle, seed
    from lounge.scenes import SCENES
    from test_retrieval import Scripted

    meeting = "편집 회의를 12월 16일 오전 10시에 마쳤습니다."
    agreement = "은서 담당자가 12월 23일까지 편집본을 보내기로 했습니다."

    def submit(a):
        def key(n):
            return a.json(n)[0]["evidence_id"]

        def claim(value, quote):
            return dict(
                evidence_id=key("read_calendar"),
                kind="deadline",
                value=value,
                quote=quote,
                polarity="positive",
            )

        return dict(
            decision="ask",
            reason_code="eligible_due_soon",
            rationale="회의 후속",
            question="12월 23일까지 편집본을 보낼까요?",
            evidence_ids=[key("read_calendar")],
            claims=[
                claim("12월 16일 오전 10시", meeting),
                claim("12월 23일", agreement),
            ],
        )

    steps = [
        ["read_prior_state", {}],
        ["read_calendar", {}],
        ["read_mail", {}],
        ["submit_verdict", submit],
    ]
    monkeypatch.setattr(agent, "live_model", lambda *a: Scripted(steps=steps))
    c = Core(tmp_path / "db", backend)
    seed(c)
    scene = SCENES["promise_17"]
    with mcp_server(
        monkeypatch,
        synthetic_mcp(
            [], calendar=meeting + " " + agreement, mail="합의대로 진행합니다."
        ),
    ):
        grant_mcp(c, "gmail:work")
        e = handle(
            c,
            dict(scene, payload=dict(scene["payload"], source_account="gmail:work")),
            "live",
        )
    (v,) = c.trace(e["id"])["verdicts"]
    assert v["decision"] == "ask" and [x["value"] for x in v["claims"]] == ["12월 23일"]


@pytest.mark.parametrize(
    "sentence, kept",
    [
        ("편집 회의를 12월 16일 오전 10시에 마쳤습니다.", False),
        ("12월 16일 오전 10시까지 편집 회의를 진행했습니다.", False),
        ("고객 제안 회의 12월 14일 10:00-11:00.", False),
        ("은서 담당자가 12월 23일까지 편집본을 보내기로 했습니다.", True),
        ("편집본 제출일은 12월 23일입니다.", True),
        ("회의 자료는 12월 16일까지 공유합니다.", True),
    ],
)
def test_a_calendar_sentence_counts_as_due_only_when_it_gives_work(sentence, kept):
    from lounge.agent import DUE_BY

    assert bool(DUE_BY.search(sentence)) == kept


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_deadline_claim_that_names_no_date_is_left_out(
    monkeypatch, tmp_path, backend
):
    from lounge import agent
    from lounge.connections import grant_mcp
    from lounge.runner import handle, seed
    from lounge.scenes import SCENES
    from test_retrieval import Scripted

    mail = "제안서 PDF는 12월 18일까지 고객에게 보내기로 했습니다."

    def submit(a):
        ev = a.json("read_mail")[0]["evidence_id"]
        return dict(
            decision="ask",
            reason_code="eligible_due_soon",
            rationale="회의 후속",
            question="12월 18일까지 보낼까요?",
            evidence_ids=[ev],
            claims=[
                dict(
                    evidence_id=ev,
                    kind="deadline",
                    value="12월 18일",
                    quote=mail,
                    polarity="positive",
                ),
                dict(
                    evidence_id=ev,
                    kind="deadline",
                    value="없음",
                    quote=mail,
                    polarity="positive",
                ),
            ],
        )

    steps = [["read_prior_state", {}], ["read_mail", {}], ["submit_verdict", submit]]
    monkeypatch.setattr(agent, "live_model", lambda *a: Scripted(steps=steps))
    c = Core(tmp_path / "db", backend)
    seed(c)
    scene = SCENES["promise_17"]
    with mcp_server(monkeypatch, synthetic_mcp([], mail=mail)):
        grant_mcp(c, "gmail:work")
        e = handle(
            c,
            dict(scene, payload=dict(scene["payload"], source_account="gmail:work")),
            "live",
        )
    (v,) = c.trace(e["id"])["verdicts"]
    assert v["decision"] == "ask" and [x["value"] for x in v["claims"]] == ["12월 18일"]


@pytest.mark.parametrize("backend", ["ref", "rust"])
@pytest.mark.parametrize("asked, decision", [("금요일", "ask"), ("수요일", "hold")])
def test_a_weekday_deadline_is_kept_and_checked(
    monkeypatch, tmp_path, backend, asked, decision
):
    from lounge import agent
    from lounge.connections import grant_mcp
    from lounge.runner import handle, seed
    from lounge.scenes import SCENES
    from test_retrieval import Scripted

    mail = "편집본은 금요일까지 보내기로 했습니다."

    def submit(a):
        ev = a.json("read_mail")[0]["evidence_id"]
        return dict(
            decision="ask",
            reason_code="eligible_due_soon",
            rationale="회의 후속",
            question=f"{asked}까지 보낼까요?",
            evidence_ids=[ev],
            claims=[
                dict(
                    evidence_id=ev,
                    kind="deadline",
                    value=asked,
                    quote=mail,
                    polarity="positive",
                )
            ],
        )

    steps = [["read_prior_state", {}], ["read_mail", {}], ["submit_verdict", submit]]
    monkeypatch.setattr(agent, "live_model", lambda *a: Scripted(steps=steps))
    c = Core(tmp_path / "db", backend)
    seed(c)
    scene = SCENES["promise_17"]
    with mcp_server(monkeypatch, synthetic_mcp([], mail=mail)):
        grant_mcp(c, "gmail:work")
        e = handle(
            c,
            dict(scene, payload=dict(scene["payload"], source_account="gmail:work")),
            "live",
        )
    (v,) = c.trace(e["id"])["verdicts"]
    # A value with no date in it is not nothing: it is kept and read against its quote.
    assert v["decision"] == decision
    if decision == "ask":
        assert [x["value"] for x in v["claims"]] == ["금요일"]


@pytest.mark.parametrize("backend", ["ref", "rust"])
@pytest.mark.parametrize("attendees", [1, 2])
def test_a_mail_to_one_of_several_attendees_is_asked_about_first(
    monkeypatch, tmp_path, backend, attendees
):
    from lounge import agent
    from lounge.connections import grant_mcp
    from lounge.runner import handle, seed
    from lounge.scenes import SCENES
    from test_retrieval import Scripted

    mail = "제안서 PDF는 12월 18일까지 보내기로 했습니다."

    def ev(a):
        return [a.json("read_mail")[0]["evidence_id"]]

    def submit(a):
        return dict(
            decision="act",
            reason_code="eligible_due_soon",
            rationale="회의 후속",
            evidence_ids=ev(a),
            claims=[
                dict(
                    evidence_id=ev(a)[0],
                    kind="deadline",
                    value="12월 18일",
                    quote=mail,
                    polarity="positive",
                )
            ],
        )

    def send(a):
        return dict(
            to="b@example.invalid",
            subject="후속",
            body="제안서 PDF는 12월 18일까지 보내드리겠습니다.",
            evidence_ids=ev(a),
        )

    steps = [
        ["read_prior_state", {}],
        ["read_mail", {}],
        ["submit_verdict", submit],
        [
            "write_draft",
            dict(kind="email", content="제안서 PDF는 12월 18일까지 보내드리겠습니다."),
        ],
        ["send_email", send],
    ]
    monkeypatch.setattr(agent, "live_model", lambda *a: Scripted(steps=steps))
    c = Core(tmp_path / "db", backend)
    seed(c)
    scene = SCENES["promise_17"]
    listed = ["b@example.invalid", "a@example.invalid"][:attendees]
    payload = dict(scene["payload"], source_account="gmail:work", attendees=listed)
    with mcp_server(monkeypatch, synthetic_mcp([], mail=mail)):
        grant_mcp(c, "gmail:work")
        e = handle(c, dict(scene, payload=payload), "live")
    t = c.trace(e["id"])
    asked = [
        b["body"]
        for b in t["bridge"]
        if b["type"] == "card" and b["body"].get("reason") == "recipient"
    ]
    assert not t["receipts"]
    if attendees == 1:
        # The only attendee: the proposal waits for approval as before.
        assert [r["args"]["to"] for r in t["approval_requests"]] == [
            "b@example.invalid"
        ] and not asked
    else:
        # Several: nothing waits for approval on the model's pick; the card asks who it is for.
        assert not t["approval_requests"] and asked and asked[0]["decision"] == "ask"


def followup_run(monkeypatch, tmp_path, backend, attendees, send):
    from lounge import agent
    from lounge.connections import grant_mcp
    from lounge.runner import handle, seed
    from lounge.scenes import SCENES
    from test_retrieval import Scripted

    mail = "제안서 PDF는 12월 18일까지 보내기로 했습니다."

    def submit(a):
        ref = a.json("read_mail")[0]["ref"]
        return dict(
            decision="act",
            reason_code="eligible_due_soon",
            rationale="회의 후속",
            evidence_ids=[ref],
            claims=[
                dict(
                    evidence_id=ref,
                    kind="deadline",
                    value="12월 18일",
                    quote=mail,
                    polarity="positive",
                )
            ],
        )

    steps = [
        ["read_prior_state", {}],
        ["read_mail", {}],
        ["submit_verdict", submit],
        [
            "write_draft",
            dict(kind="email", content="제안서 PDF는 12월 18일까지 보내드리겠습니다."),
        ],
    ] + ([["send_email", send]] if send else [])
    monkeypatch.setattr(agent, "live_model", lambda *a: Scripted(steps=steps))
    c = Core(tmp_path / "db", backend)
    seed(c)
    scene = SCENES["promise_17"]
    payload = dict(scene["payload"], source_account="gmail:work", attendees=attendees)
    with mcp_server(monkeypatch, synthetic_mcp([], mail=mail)):
        grant_mcp(c, "gmail:work")
        e = handle(c, dict(scene, payload=payload), "live")
    return c, e


@pytest.mark.parametrize("backend", ["ref", "rust"])
@pytest.mark.parametrize("choice", ["approve", "reject"])
def test_a_proposal_citing_short_names_waits_with_the_full_ids_and_resumes(
    monkeypatch, tmp_path, backend, choice
):
    from lounge.executor import tick
    from lounge.runner import resolve

    def send(a):
        return dict(
            to="b@example.invalid",
            subject="후속",
            body="제안서 PDF는 12월 18일까지 보내드리겠습니다.",
            evidence_ids=[a.json("read_mail")[0]["ref"]],
        )

    c, e = followup_run(monkeypatch, tmp_path, backend, ["b@example.invalid"], send)
    t = c.trace(e["id"])
    (r,) = t["approval_requests"]
    # The request holds the evidence the run read under its own id, not the short name the model wrote.
    assert r["evidence_ids"] == [
        x["id"] for x in t["evidence"] if x["id"] in r["evidence_ids"]
    ] and all(len(i) > 8 for i in r["evidence_ids"])
    resolve(c, r, choice)
    tick(c, stamp(seconds=11))
    receipts = c.trace(e["id"])["receipts"]
    assert len(receipts) == (1 if choice == "approve" else 0)


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_proposal_citing_a_name_the_run_never_gave_waits_for_nothing(
    monkeypatch, tmp_path, backend
):
    def send(a):
        return dict(
            to="b@example.invalid",
            subject="후속",
            body="제안서 PDF는 12월 18일까지 보내드리겠습니다.",
            evidence_ids=["e9"],
        )

    c, e = followup_run(monkeypatch, tmp_path, backend, ["b@example.invalid"], send)
    t = c.trace(e["id"])
    assert not t["approval_requests"] and not t["receipts"]


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_drafted_reply_with_several_attendees_and_no_proposal_asks_who_by_name(
    monkeypatch, tmp_path, backend
):
    c, e = followup_run(
        monkeypatch, tmp_path, backend, ["a@example.invalid", "b@example.invalid"], None
    )
    t = c.trace(e["id"])
    asked = [
        b["body"]
        for b in t["bridge"]
        if b["type"] == "card" and b["body"].get("reason") == "recipient"
    ]
    assert not t["approval_requests"] and len(asked) == 1
    assert (
        asked[0]["candidates"] == ["a@example.invalid", "b@example.invalid"]
        and "Who should receive" in asked[0]["question"]
    )


@pytest.mark.parametrize(
    "text, owner",
    [
        ("서윤 담당자 교정 일정 안내", set()),
        ("서윤 담당자 번역 일정 안내", set()),
        ("고객 담당자 교정 일정", set()),
        ("담당자 민준이 보냅니다", {"민준"}),
        ("민준 담당자가 보냅니다", {"민준"}),
        ("담당자 은서가 12월 23일까지", {"은서"}),
        ("편집 담당은 은서입니다", {"은서"}),
        ("담당 민준 님께", {"민준"}),
        ("담당자: 서윤 교정", {"서윤"}),
    ],
)
def test_who_a_line_puts_in_charge_is_a_name_not_the_work(text, owner):
    from lounge.retrieval import owners

    assert owners(text) == owner


@pytest.mark.parametrize("backend", ["ref", "rust"])
@pytest.mark.parametrize(
    "subject, stops",
    [("서윤 담당자 교정 일정 안내", None), ("담당자 지우가 교정 일정 안내", "person")],
)
def test_a_reply_about_proofreading_is_not_stopped_for_a_person(
    monkeypatch, tmp_path, backend, subject, stops
):
    from lounge import agent
    from lounge.connections import grant_mcp
    from lounge.runner import handle, seed
    from lounge.scenes import SCENES
    from test_retrieval import Scripted

    mail = "서윤 담당자가 12월 18일까지 교정본을 보내기로 했습니다."

    def ev(a):
        return [a.json("read_mail")[0]["ref"]]

    def submit(a):
        return dict(
            decision="act",
            reason_code="eligible_due_soon",
            rationale="회의 후속",
            evidence_ids=ev(a),
            claims=[
                dict(
                    evidence_id=ev(a)[0],
                    kind="deadline",
                    value="12월 18일",
                    quote=mail,
                    polarity="positive",
                )
            ],
        )

    def send(a):
        return dict(
            to="b@example.invalid",
            subject=subject,
            body="서윤 담당자가 12월 18일까지 교정본을 보내드리겠습니다.",
            evidence_ids=ev(a),
        )

    steps = [
        ["read_prior_state", {}],
        ["read_mail", {}],
        ["submit_verdict", submit],
        [
            "write_draft",
            dict(
                kind="email",
                content="서윤 담당자가 12월 18일까지 교정본을 보내드리겠습니다.",
            ),
        ],
        ["send_email", send],
    ]
    monkeypatch.setattr(agent, "live_model", lambda *a: Scripted(steps=steps))
    c = Core(tmp_path / "db", backend)
    seed(c)
    scene = SCENES["promise_17"]
    payload = dict(
        scene["payload"], source_account="gmail:work", attendees=["b@example.invalid"]
    )
    with mcp_server(monkeypatch, synthetic_mcp([], mail=mail)):
        grant_mcp(c, "gmail:work")
        e = handle(c, dict(scene, payload=payload), "live")
    t = c.trace(e["id"])
    cards = [
        b["body"]
        for b in t["bridge"]
        if b["type"] == "card" and b["body"].get("reason")
    ]
    if stops:
        # A wrong person in charge is still stopped, and the card says it is the person, not a date.
        assert not t["approval_requests"] and [x["reason"] for x in cards] == ["person"]
        assert "person responsible" in cards[0]["question"]
    else:
        assert [r["args"]["subject"] for r in t["approval_requests"]] == [
            subject
        ] and not cards


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_the_user_picks_who_a_drafted_reply_goes_to_and_it_still_waits_for_approval(
    monkeypatch, tmp_path, backend
):
    from lounge.daemon import incoming
    from lounge.executor import tick
    from lounge.runner import choose_recipient, resolve

    people = ["a@example.invalid", "b@example.invalid"]
    c, e = followup_run(monkeypatch, tmp_path, backend, people, None)
    t = c.trace(e["id"])
    (asked,) = [
        b["body"]
        for b in t["bridge"]
        if b["type"] == "card" and b["body"].get("reason") == "recipient"
    ]
    assert asked["candidates"] == people and not t["approval_requests"]
    with pytest.raises(Exception):
        choose_recipient(c, asked["verdict_id"], 2)
    # The device sends only the place in the list; the host reads the address from the event.
    incoming(
        c,
        dict(
            type="choose_recipient",
            body=dict(verdict_id=asked["verdict_id"], index=1, device="iphone"),
        ),
    )
    t = c.trace(e["id"])
    (r,) = t["approval_requests"]
    assert (
        r["args"]["to"] == "b@example.invalid"
        and r["args"]["body"] == "제안서 PDF는 12월 18일까지 보내드리겠습니다."
    )
    # The card that asked is closed on both devices.
    assert c.q(
        "SELECT 1 FROM bridge_queue WHERE kind='decided' AND json_extract(body_json,'$.id')=?",
        asked["verdict_id"],
    )
    assert not t["receipts"]
    with pytest.raises(Exception):
        choose_recipient(c, asked["verdict_id"], 0)
    resolve(c, r, "approve")
    tick(c, stamp(seconds=11))
    # The user's pick is what runs, once, and is checked again before it does.
    (rec,) = c.trace(e["id"])["receipts"]
    assert rec["state"] == "done"


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_recipient_card_with_no_one_to_pick_offers_no_list(
    monkeypatch, tmp_path, backend
):
    from lounge.runner import ask_recipient

    c, e = followup_run(monkeypatch, tmp_path, backend, ["b@example.invalid"], None)
    (v,) = c.trace(e["id"])["verdicts"]
    ask_recipient(c, c.get("events", e["id"]), v)
    (card,) = [
        b["body"]
        for b in c.trace(e["id"])["bridge"]
        if b["type"] == "card" and b["body"].get("reason") == "recipient"
    ]
    assert "candidates" not in card and "confirm the recipient" in card["question"]


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_a_pick_arriving_after_the_draft_was_set_aside_asks_for_nothing(
    monkeypatch, tmp_path, backend
):
    from lounge.daemon import incoming

    c, e = followup_run(
        monkeypatch, tmp_path, backend, ["a@example.invalid", "b@example.invalid"], None
    )
    (v,) = c.trace(e["id"])["verdicts"]
    incoming(c, dict(type="correct", body=dict(verdict_id=v["id"], decision="silent")))
    # The card closes on both devices once the user sets it aside.
    assert c.q(
        "SELECT 1 FROM bridge_queue WHERE kind='decided' AND json_extract(body_json,'$.id')=?",
        v["id"],
    )
    with pytest.raises(Exception):
        incoming(
            c, dict(type="choose_recipient", body=dict(verdict_id=v["id"], index=1))
        )
    t = c.trace(e["id"])
    assert not t["approval_requests"] and not t["receipts"]


@pytest.mark.parametrize(
    "draft, asked, problems",
    [
        (
            "문의하신 디자인 시안 마감은 12월 20일입니다.",
            "디자인 시안 마감은 언제인가요?",
            [],
        ),
        (
            "디자인 견적서 제출은 12월 24일입니다.",
            "디자인 시안 마감은 언제인가요?",
            ["원문이 물은 업무의 값으로 답하지 않음"],
        ),
        (
            "방문자 명단 제출 기한은 12월 23일입니다.",
            "방문자 명단 제출 기한을 다시 알려 주세요.",
            [],
        ),
        (
            "2026-12-23로 변경합니다.",
            "방문자 명단 제출 기한을 다시 알려 주세요.",
            ["날짜를 근거 문장과 같은 형식(12월 23일)으로 쓰지 않음"],
        ),
        (
            "물은 업무의 이름과 날짜를 함께 쓴다. 12월 20일",
            "",
            ["받는 사람에게 쓰는 존댓말 문장이 아님"],
        ),
        (
            "[작성자 이름]님, 디자인 시안 마감은 12월 20일입니다.",
            "",
            ["채우지 않은 자리표시"],
        ),
        (
            "요청은 act로 처리됩니다. 디자인 시안 마감은 12월 20일입니다.",
            "",
            ["라운지 내부 판단 용어"],
        ),
        (
            "# 후속 메일 초안\n디자인 시안 마감은 12월 20일입니다.",
            "",
            ["제목 기호·구분선 같은 메모 형식"],
        ),
        (
            "디자인 시안 마감은 12월 20일입니다. 디자인 시안 마감을 다시 확인해 주시겠어요?",
            "디자인 시안 마감은 언제인가요?",
            ["원문이 물은 것을 상대에게 되물음"],
        ),
        (
            "디자인 시안 마감은 12월 20일입니다. 자료 위치를 알려 주시겠어요?",
            "디자인 시안 마감은 언제인가요?",
            [],
        ),
        (
            "디자인 시안은 12월 24일, 디자인 견적서는 12월 20일입니다.",
            "디자인 시안 마감은 언제인가요?",
            ["다른 업무의 날짜·값을 이 업무의 것으로 씀"],
        ),
        # A bare value is no sentence to a person.
        (
            "12월 20일",
            "디자인 시안 마감은 언제인가요?",
            ["받는 사람에게 쓰는 존댓말 문장이 아님"],
        ),
        # A greeting is a sentence, but the answer next to it is still a bare value.
        (
            "안녕하세요. 12월 20일",
            "디자인 시안 마감은 언제인가요?",
            ["받는 사람에게 쓰는 존댓말 문장이 아님"],
        ),
    ],
)
def test_a_drafted_mail_answers_what_was_asked_in_words_for_the_reader(
    draft, asked, problems
):
    from lounge.agent import mail_wording

    claims = [
        dict(
            kind="deadline",
            value="12월 20일",
            quote="디자인 시안 마감은 12월 20일입니다.",
        ),
        dict(
            kind="deadline",
            value="12월 24일",
            quote="디자인 견적서 제출은 12월 24일입니다.",
        ),
        dict(
            kind="deadline",
            value="12월 23일",
            quote="방문자 명단 제출 기한을 12월 23일로 변경합니다.",
        ),
        dict(
            kind="deadline",
            value="12월 19일",
            quote="방문자 명단을 12월 19일까지 드리겠습니다.",
            polarity="negative",
        ),
    ]
    assert [
        p
        for p in mail_wording(draft, claims, asked)
        if p != "판정이 근거로 든 최신 날짜가 빠짐"
    ] == problems


@pytest.mark.parametrize(
    "said, problems",
    [
        # The meeting's own time, as the calendar entry gives it, next to the work agreed there.
        ("12월 16일 오후 2시에 도서관 도록 인쇄 회의를 마쳤습니다.", []),
        # The same words with a date no record gives them.
        (
            "12월 18일 오후 2시에 도서관 도록 인쇄 회의를 마쳤습니다.",
            ["다른 업무의 날짜·값을 이 업무의 것으로 씀"],
        ),
    ],
)
def test_a_follow_up_may_give_the_meeting_its_own_time_from_the_records(said, problems):
    from lounge.agent import mail_wording

    agreed = "유나 담당자가 12월 27일까지 인쇄 견적서를 전달하기로 했습니다."
    claims = [
        dict(kind="deadline", polarity="positive", quote=agreed, value="12월 27일")
    ]
    read = [
        "12월 16일 오후 2시에 도서관 도록 인쇄 회의를 마쳤습니다.",
        "회의 합의입니다. " + agreed,
    ]
    assert mail_wording(said + "\n" + agreed, claims, "", read) == problems


@pytest.mark.parametrize("payload,want", [
    ({"body": "본문에만 있는 내용"}, "본문에만 있는 내용"),
    ({"text": "요약", "body": "상세 조건"}, "요약\n상세 조건"),
    ({"text": "중복", "body": "중복"}, "중복"),
])
def test_live_source_preserves_supplied_body(payload, want):
    from lounge.connections import source_text

    event = dict(source="mail", kind="mail_received", subject="제목", payload=payload)
    assert source_text(event, "read_source", "live") == want
