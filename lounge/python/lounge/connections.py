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
from cottage.core import canonical, require, scrub, sha

PROVIDERS = {
    "openai": ("langchain_openai", "OPENAI_API_KEY"),
    "anthropic": ("langchain_anthropic", "ANTHROPIC_API_KEY"),
    "google_genai": ("langchain_google_genai", "GOOGLE_API_KEY"),
    "ollama": ("langchain_ollama", None),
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
    return init_chat_model(name)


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
            with c.tx():
                if c.q(
                    "SELECT 1 FROM events WHERE dedupe_key=?",
                    sha("|".join(("feed", "posting", href, title))),
                ):
                    continue
                result, _ = c.ingest(
                    dict(
                        source="feed",
                        kind="posting",
                        subject=title,
                        url=href,
                        payload=dict(text=scrub(body)[0]),
                    )
                )
                count += int(result == "New")
    return count


async def mcp_read(name, event):
    from langchain_mcp_adapters.client import MultiServerMCPClient

    url = os.environ["LOUNGE_MCP_URL"]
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
    require(name in ("read_mail", "read_calendar"), "read tool required")
    client = MultiServerMCPClient(
        {"lounge": {"transport": "streamable_http", "url": url}}
    )
    async with asyncio.timeout(15):
        tools = await client.get_tools(server_name="lounge")
        selected = [t for t in tools if t.name == name]
        require(len(selected) == 1, "missing read tool")
        if name == "read_mail":
            args = dict(query=scrub(event["subject"])[0][:200], limit=10)
        else:
            when = datetime.fromisoformat(event["ts"])
            args = dict(
                start=(when - timedelta(days=1)).isoformat(),
                end=(when + timedelta(days=1)).isoformat(),
            )
        result = await selected[0].ainvoke(args)
        return scrub(canonical(result)[:20000])[0]


def source_text(event, name, mode):
    payload = event["payload"]
    if name in payload:
        return str(payload[name])
    if mode == "live":
        if name in ("read_mail", "read_calendar") and os.getenv("LOUNGE_MCP_URL"):
            return asyncio.run(mcp_read(name, event))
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
    return payload.get("text") or event["subject"]
