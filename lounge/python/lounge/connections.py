"""Optional input connectors. No connector is called during replay."""

import asyncio
import ipaddress
import json
import os
import re
import socket
from datetime import datetime, timedelta
from importlib.util import find_spec
from pathlib import Path
from urllib.parse import urljoin, urlsplit
from xml.etree import ElementTree

import httpx
from bs4 import BeautifulSoup
from cottage import revisions
from cottage.core import canonical, require, scrub, stamp

PROVIDERS = {
    "openai": ("langchain_openai", "OPENAI_API_KEY"),
    "anthropic": ("langchain_anthropic", "ANTHROPIC_API_KEY"),
    "google_genai": ("langchain_google_genai", "GOOGLE_API_KEY"),
    "ollama": ("langchain_ollama", None),
    # Apple's on-device model, chosen only by name; see foundation.py.
    "apple": (None, None),
}


def model_status():
    value = os.environ.get("LOUNGE_MODEL", "")
    provider, _, model = value.partition(":")
    valid = bool(
        re.fullmatch(r"[a-z][a-z0-9_]*", provider)
        and re.fullmatch(r"[A-Za-z0-9_./:-]+", model)
    )
    module, key = PROVIDERS.get(provider, (None, None))
    installed = find_spec(module) is not None if module else None
    if provider == "apple":
        from .foundation import available

        installed = model == "foundation" and available() is None
    configured = bool(os.getenv(key)) if key else None
    return dict(
        valid_format=valid,
        provider=provider if provider in PROVIDERS else None,
        adapter_installed=installed,
        key_present=configured,
        ready=valid and installed is True and configured is not False,
        verified_connection=False,
    )


def live_model(override=None):
    from langchain.chat_models import init_chat_model

    info = model_status()
    require(info["valid_format"], "LOUNGE_MODEL requires provider:model")
    name = os.environ["LOUNGE_MODEL"]
    if override:
        require(
            override.partition(":")[0] == name.partition(":")[0], "different provider"
        )
        name = override
    if name.partition(":")[0] == "apple":
        from .foundation import FoundationChatModel

        require(name == "apple:foundation", "apple:foundation only")
        return FoundationChatModel()
    if name.partition(":")[0] in ("ollama",):
        return init_chat_model(name)
    # A provider outside this Mac: no hidden retries, and every request it sends is counted against the day's budget
    # before it leaves (model_journal).
    from .model_journal import clients

    sync, async_ = clients(name)
    return init_chat_model(
        name, max_retries=0, http_client=sync, http_async_client=async_
    )


def download(client, url):
    # Pin the resolved public address, retaining the original hostname for TLS.
    target = httpx.URL(url)
    require(
        target.scheme == "https"
        and target.host
        and not target.userinfo
        and target.port in (None, 443),
        "public HTTPS only",
    )
    answers = socket.getaddrinfo(target.host, 443, type=socket.SOCK_STREAM)
    ips = [ipaddress.ip_address(a[4][0]) for a in answers]
    require(
        ips and all(ip.is_global and not ip.is_multicast for ip in ips),
        "public addresses only",
    )
    address = next((ip for ip in ips if ip.version == 4), ips[0])
    host = target.raw_host.decode()
    with client.stream(
        "GET",
        target.copy_with(host=str(address)),
        headers={"Host": host},
        extensions={"sni_hostname": host},
        follow_redirects=False,
    ) as r:
        r.raise_for_status()
        media = r.headers.get("content-type", "").partition(";")[0].lower()
        require(
            media
            in (
                "text/html",
                "application/rss+xml",
                "application/atom+xml",
                "application/xml",
                "text/xml",
            ),
            "unsupported content type",
        )
        data = bytearray()
        for chunk in r.iter_bytes():
            data.extend(chunk)
            require(len(data) <= 2_000_000, "document too long")
    return media, bytes(data)


def article(data):
    page = BeautifulSoup(data, "html.parser")
    for el in page.select("script,style,noscript,form,nav,footer"):
        el.decompose()
    main = (
        page.select_one("article,main,div.body,.support_project_detail")
        or page.body
        or page
    )
    text = main.get_text(" ", strip=True)
    require(text, "empty source")
    return (page.title or main).get_text(" ", strip=True)[:180], text[:20000]


def entries(url, media, data):
    if media == "text/html":
        title, body = article(data)
        yield url, title, body
        return
    require(
        b"<!doctype" not in data.lower()
        and b"<!entity" not in data.lower()
        and b"\0" not in data,
        "unsupported XML",
    )
    xml = ElementTree.fromstring(data)
    for row in (xml.findall(".//{*}item") + xml.findall(".//{*}entry"))[:30]:
        link = row.find("{*}link")
        if link is None:
            continue
        href = urljoin(url, (link.get("href") or link.text or "").strip())
        title = (row.findtext("{*}title") or "").strip()
        if not title or not href.startswith("https://"):
            continue
        body = next(
            (
                row.findtext("{*}" + tag)
                for tag in ("content", "description", "summary")
                if row.findtext("{*}" + tag)
            ),
            title,
        )
        yield (
            href,
            title[:180],
            BeautifulSoup(body, "html.parser").get_text(" ", strip=True)[:20000],
        )


def refresh(c, client=None):
    if client is None:
        with httpx.Client(trust_env=False, timeout=10) as local:
            return refresh(c, local)
    urls = json.loads(Path(os.environ["LOUNGE_FEEDS"]).read_text())
    require(
        type(urls) is list
        and 1 <= len(urls) <= 20
        and all(type(x) is str for x in urls),
        "feed list",
    )
    count = 0
    for url in urls:
        for href, title, body in entries(url, *download(client, url)):
            title = scrub(title)[0]
            href = scrub(href)[0]
            event = dict(
                source="feed",
                kind="posting",
                subject=title,
                url=href,
                payload=dict(text=scrub(body)[0]),
            )
            # Polling skips a posting whose facts are unchanged; a changed one becomes a new revision.
            with c.tx():
                if revisions.known(c, event):
                    continue
                result, _ = c.ingest(event)
                count += int(result == "New")
    return count


# The only MCP tools Lounge calls, with the arguments it sends. A server may list others; none is ever called.
MCP_READS = {
    "read_mail": {"query": "string", "limit": "integer"},
    "read_calendar": {"start": "string", "end": "string"},
}


MCP_TIMEOUT_S = 15


class SourceUnavailable(RuntimeError):
    """The source could not be read as granted. The event is held, never judged on a guess."""


ACCESS = {
    "not granted": "not_connected",
    "revoked": "revoked",
    "other account": "other_account",
    "address changed": "address_changed",
    "address not allowed": "address_changed",
}
WHAT = {"read_mail": "메일", "read_calendar": "일정", "read_source": "원문"}
# The grant is given from the Mac's terminal today (README: lounge mcp grant); the notice names that, not a screen
# the apps do not have.
GRANT = "In Terminal on your Mac, run lounge mcp grant --account <account>."
SAYS = {
    "not_connected": "No permission to read {what}. " + GRANT,
    "revoked": "Access to {what} ended. Grant permission again to resume. "
    + GRANT,
    "other_account": "This account needs separate permission to read {what}. Nothing was read.",
    "address_changed": "The connection for {what} has changed. Verify the address before retrying.",
    "unavailable": "Could not read {what}. Retrying in one hour.",
}
# Where permission, not a passing failure, keeps a meeting's calendar and mail unread.
PERMISSION_STATES = ("not_connected", "revoked", "other_account")
SAYS_BOTH = {
    "not_connected": "No permission to read the calendar and email. " + GRANT,
    "revoked": "Access to the calendar and email ended. " + GRANT,
    "other_account": "This account needs separate permission to read the calendar and email. Nothing was read.",
}


def access_notice(name, reason):
    """What the user needs to know when a source was not read: which source, and whether it waits on their
    permission or only on a later try. The reason's own text is not shown."""
    state = ACCESS.get(reason, "unavailable")
    what = WHAT.get(name, name)
    # The source identifier resolves outstanding notices on previously paired devices.
    label = {
        "read_mail": "email",
        "read_calendar": "the calendar",
        "read_source": "the source",
    }.get(name, name)
    return dict(source=what, state=state, message=SAYS[state].format(what=label))


def mcp_url():
    url = os.environ.get("LOUNGE_MCP_URL", "")
    parts = urlsplit(url)
    require(
        parts.scheme == "http"
        and parts.hostname in ("127.0.0.1", "::1")
        and parts.port
        and not parts.username
        and not parts.password
        and not parts.query
        and not parts.fragment,
        "loopback MCP only",
    )
    return url


def mcp_grant(c):
    rows = c.q("SELECT data FROM store_items WHERE ns='connections' AND key='mcp'")
    return json.loads(rows[0][0]) if rows else None


def schema(tool):
    s = tool.args_schema
    return s if isinstance(s, dict) else s.model_json_schema()


def fingerprint(tools):
    """Names, descriptions and input schemas of every tool the server lists. Any change means a new grant."""
    return revisions._c.sha(
        canonical(sorted([t.name, t.description or "", schema(t)] for t in tools))
    )


def reads_as_expected(tool):
    s = schema(tool)
    props = s.get("properties", {})
    expected = MCP_READS[tool.name]
    return set(props) == set(expected) and all(
        props[k].get("type") == v for k, v in expected.items()
    )


async def mcp_tools(url):
    from langchain_mcp_adapters.client import MultiServerMCPClient

    client = MultiServerMCPClient(
        {"lounge": {"transport": "streamable_http", "url": url}}
    )
    return await client.get_tools(server_name="lounge")


def grant_mcp(c, account):
    """Record the user's grant: this loopback server, this account, and the tool list as it is now."""
    require(isinstance(account, str) and ":" in account[1:], "account like gmail:work")
    url = mcp_url()
    tools = asyncio.run(asyncio.wait_for(mcp_tools(url), MCP_TIMEOUT_S))
    reads = [t for t in tools if t.name in MCP_READS]
    require(
        len(reads) == len(MCP_READS) and all(map(reads_as_expected, reads)),
        "server lacks the expected read tools",
    )
    grant = dict(
        id=revisions._c.uid(),
        url=url,
        account=account,
        fingerprint=fingerprint(tools),
        reads=sorted(MCP_READS),
        granted_at=stamp(),
        revoked_at=None,
    )
    c.q(
        "INSERT OR REPLACE INTO store_items(ns,key,data) VALUES('connections','mcp',?)",
        json.dumps(grant),
    )
    return dict(grant, fingerprint=grant["fingerprint"][:12])


def revoke_mcp(c):
    grant = mcp_grant(c)
    require(grant, "no MCP grant")
    grant["revoked_at"] = grant["revoked_at"] or stamp()
    c.q(
        "UPDATE store_items SET data=? WHERE ns='connections' AND key='mcp'",
        json.dumps(grant),
    )
    return dict(revoked_at=grant["revoked_at"])


def result_text(result):
    """MCP text content only. Anything else is not what was granted."""
    if isinstance(result, str):
        return result
    if isinstance(result, list) and all(
        isinstance(x, dict)
        and x.get("type") == "text"
        and isinstance(x.get("text"), str)
        for x in result
    ):
        return "\n".join(x["text"] for x in result)
    raise SourceUnavailable("unexpected result")


async def mcp_read(c, name, event):
    """One granted read for the granted account. Refused when the grant was revoked, the address or the tool list
    changed, the event belongs to another account, the server does not answer in 15 seconds, the tool fails or it
    returns anything but text. The text that comes back is untrusted data; nothing in it is followed."""
    require(name in MCP_READS, "read tool required")
    grant = mcp_grant(c)
    if not grant:
        raise SourceUnavailable("not granted")
    if grant["revoked_at"]:
        raise SourceUnavailable("revoked")

    def still_granted():
        # The very grant this read started under: a revoke, or a new grant for the same address and account,
        # ends it. Nothing read under it is used afterwards.
        now = mcp_grant(c)
        if not now or now["revoked_at"] or now.get("id") != grant.get("id"):
            raise SourceUnavailable("revoked")

    try:
        url = mcp_url()
    except ValueError as exc:
        raise SourceUnavailable("address not allowed") from exc
    if url != grant["url"]:
        raise SourceUnavailable("address changed")
    if (event.get("payload") or {}).get("source_account") != grant["account"]:
        raise SourceUnavailable("other account")
    if name == "read_mail":
        args = dict(query=scrub(event["subject"])[0][:200], limit=10)
    else:
        when = datetime.fromisoformat(event["ts"])
        args = dict(
            start=(when - timedelta(days=1)).isoformat(),
            end=(when + timedelta(days=1)).isoformat(),
        )
    try:
        async with asyncio.timeout(MCP_TIMEOUT_S):
            tools = await mcp_tools(url)
            still_granted()
            if fingerprint(tools) != grant["fingerprint"]:
                raise SourceUnavailable("tool list changed")
            (tool,) = [t for t in tools if t.name == name]
            # As a tool call the answer carries the tool's own error status, which a plain call turns into text.
            answer = await tool.ainvoke(
                dict(type="tool_call", name=name, args=args, id="lounge-read")
            )
    except SourceUnavailable:
        raise
    except TimeoutError as exc:
        raise SourceUnavailable("timeout") from exc
    except (
        Exception
    ) as exc:  # connection refused, a broken session or a tool error alike
        raise SourceUnavailable(type(exc).__name__) from exc
    still_granted()
    if getattr(answer, "status", "success") == "error":
        raise SourceUnavailable("tool error")
    return scrub(result_text(getattr(answer, "content", answer))[:20000])[0]


def source_text(event, name, mode, c=None):
    payload = event["payload"]
    # Live mail and calendar text comes only through the user's MCP grant. The event's own read_mail or
    # read_calendar field is a recorded fixture that only replay may use; live, it is never taken for an answer.
    if mode == "live" and name in MCP_READS:
        if c is None:
            raise SourceUnavailable("not granted")
        return asyncio.run(mcp_read(c, name, event))
    if name in payload:
        return str(payload[name])
    if mode == "live":
        if (
            name == "read_source"
            and event["kind"] == "user_share"
            and event["source"] == "paste"
            and event.get("url")
        ):
            with httpx.Client(trust_env=False, timeout=10) as client:
                media, data = download(client, event["url"])
            require(media == "text/html", "expected HTML")
            return article(data)[1]
    if name == "read_source" and isinstance(payload.get("body"), str):
        # A preview may accompany the actual body. Keep both, once each.
        parts = [payload.get("text"), payload["body"]]
        text = "\n".join(
            dict.fromkeys(x for x in parts if isinstance(x, str) and x.strip())
        )
        if text:
            return text
    return payload.get("text") or event["subject"]
