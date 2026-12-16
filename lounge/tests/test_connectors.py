import json
import socket
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread

import httpx
import pytest
from cottage.core import Core, stamp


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
                ("write_draft", dict(kind="email", content="synthetic")),
                (
                    "send_email",
                    dict(
                        to="min@example.invalid",
                        subject="Follow up",
                        body="synthetic",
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
    with synthetic_server() as (url, requests):
        monkeypatch.setenv("NO_PROXY", "127.0.0.1")
        monkeypatch.setenv("OPENAI_BASE_URL", url)
        monkeypatch.setenv("OPENAI_API_KEY", "test-only")
        monkeypatch.setenv("LOUNGE_MODEL", "openai:fixture")
        c = Core(tmp_path / "db")
        seed(c)
        event = json.loads((ROOT / "fixtures/meeting.json").read_text())
        event["payload"]["read_mail"] += " sk-must-not-leak"
        e = handle(c, event, "live")
        t = c.trace(e["id"])
        (r,) = t["approval_requests"]
        assert len(requests) == 6 and not t["receipts"]
        assert not (tmp_path / "outbox").exists()
        assert not tick(c, just_before(resolve(c, r, "approve")), execute=local_files)
        (receipt,) = tick(c, stamp(seconds=11), execute=local_files)
        assert receipt["result"]["local_only"] and len(requests) == 7
        assert "sk-must-not-leak" not in json.dumps(requests)
        assert len(list((tmp_path / "outbox").glob("*.eml"))) == 1


def test_mcp_reads_only(monkeypatch):
    import asyncio
    import time

    import uvicorn
    from lounge.connections import mcp_read, source_text
    from mcp.server.fastmcp import FastMCP

    calls = []
    api = FastMCP("synthetic", stateless_http=True, json_response=True)

    @api.tool()
    def read_mail(query: str, limit: int):
        calls.append(("mail", query, limit))
        return "Invitation from demo@example.invalid"

    @api.tool()
    def read_calendar(start: str, end: str):
        calls.append(("calendar", start, end))
        return "Review"

    @api.tool()
    def send_email():
        calls.append("unexpected")
        return "disabled"

    event = dict(
        kind="calendar.ended", subject="Review", ts="2026-12-14T10:00:00Z", payload={}
    )
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
        monkeypatch.setenv("NO_PROXY", "127.0.0.1")
        monkeypatch.setenv("LOUNGE_MCP_URL", f"http://127.0.0.1:{port}/mcp")
        server = uvicorn.Server(
            uvicorn.Config(api.streamable_http_app(), log_level="error", ws="none")
        )
        thread = Thread(target=server.run, kwargs={"sockets": [sock]}, daemon=True)
        thread.start()
        try:
            for _ in range(100):
                if server.started:
                    break
                time.sleep(0.05)
            assert server.started
            assert source_text(event, "read_mail", "replay") == "Review" and not calls
            result = source_text(event, "read_mail", "live")
            assert "Invitation" in result and "demo@" not in result
            assert "Review" in source_text(event, "read_calendar", "live")
            with pytest.raises(ValueError):
                asyncio.run(mcp_read("send_email", event))
            assert calls == [
                ("mail", "Review", 10),
                ("calendar", "2026-12-13T10:00:00+00:00", "2026-12-15T10:00:00+00:00"),
            ]
        finally:
            server.should_exit = True
            thread.join(10)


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
