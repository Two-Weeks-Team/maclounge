"""Reproducible source selection. Store public originals only in a private review directory."""

import argparse
import hashlib
import json
import os
import time
from datetime import date, timedelta
from pathlib import Path

import httpx
from bs4 import BeautifulSoup
from cottage.core import canonical, require, stamp


def plan():
    for n in (405, 398, 397, 407, 406, 402, 391, 381, 348, 340, 339, 336):
        yield (
            "notice",
            f"https://www.bizinfo.go.kr/sii/siia/selectSIIA200Detail.do?pblancId=PBLN_000000000128{n}",
        )
    for i in range(12):
        day = date(2026, 12, 9) - timedelta(weeks=i)
        yield (
            "newsletter",
            f"https://this-week-in-rust.org/blog/{day:%Y/%m/%d}/this-week-in-rust-{681 - i}/",
        )
    for i in range(1, 14):
        yield "abstract", f"https://aclanthology.org/2024.acl-long.{i}/"
    for name in "pathlib asyncio sqlite3 json calendar logging argparse csv dataclasses functools itertools zoneinfo hashlib".split():
        yield "documentation", f"https://docs.python.org/3.12/library/{name}.html"


def extract(kind, raw):
    doc = BeautifulSoup(raw, "html.parser", from_encoding="utf-8")
    for node in doc.select("script,style,noscript,nav,footer,form"):
        node.decompose()
    title = doc.select_one(
        ".support_project_detail h2.title" if kind == "notice" else "title"
    )
    section = doc.select_one(
        dict(
            notice=".support_project_detail .view_cont",
            newsletter="article.post-content",
            abstract=".acl-abstract",
            documentation="div.body",
        )[kind]
    )
    require(title and section, "source layout or status page")
    text = "\n".join(" ".join(t.split()) for t in section.stripped_strings)
    require(len(text) >= 150, "short source")
    return " ".join(title.stripped_strings).strip(), text


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


def inspect(folder, row, n, kind, url):
    key = f"reading-{n:02d}"
    require((row["id"], row["kind"], row["url"]) == (key, kind, url), "source identity")
    raw = (folder / (key + ".html")).read_bytes()
    txt = (folder / (key + ".txt")).read_bytes()
    require(
        digest(raw) == row["sha256"] and digest(txt) == row["text_sha256"],
        "source hash",
    )
    title, body = extract(kind, raw)
    require(
        row["title"] == title and body.encode() == txt and bool(row["collected_utc"]),
        "source extraction",
    )


def check(folder):
    rows = [
        json.loads(line)
        for line in (folder / "manifest.jsonl").read_text().splitlines()
    ]
    require(len(rows) == len(list(plan())) == 50, "incomplete manifest")
    for n, (kind, url) in enumerate(plan()):
        inspect(folder, rows[n], n, kind, url)
    require(len({r["text_sha256"] for r in rows}) == 50, "duplicate texts")
    return rows


def collect(folder):
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    manifest = folder / "manifest.jsonl"
    # Keep completed records on interruption. Do not replace a previous snapshot.
    with httpx.Client(
        timeout=20,
        trust_env=False,
        headers={"User-Agent": "LoungeResearch/1.0 public reading sample"},
    ) as client:
        for n, (kind, url) in enumerate(plan()):
            key = f"reading-{n:02d}"
            meta = folder / (key + ".json")
            if meta.exists():
                inspect(folder, json.loads(meta.read_text()), n, kind, url)
                continue
            require(not manifest.exists(), "sealed directory")
            time.sleep(0.7)
            with client.stream("GET", url) as response:
                response.raise_for_status()
                require(
                    response.status_code == 200
                    and "text/html" in response.headers.get("content-type", ""),
                    "expected HTML",
                )
                raw = bytearray()
                for chunk in response.iter_bytes():
                    raw.extend(chunk)
                    require(len(raw) < 4_000_000, "oversize")
            raw = bytes(raw)
            title, body = extract(kind, raw)
            row = dict(
                id=key,
                kind=kind,
                url=url,
                title=title,
                collected_utc=stamp(),
                sha256=digest(raw),
                text_sha256=digest(body.encode()),
                bytes=len(raw),
            )
            (folder / (key + ".html")).write_bytes(raw)
            (folder / (key + ".txt")).write_text(body)
            meta.write_text(canonical(row))
            print(key, kind, len(raw), row["sha256"][:12], flush=True)
    if not manifest.exists():
        with manifest.open("x") as output:
            for i, _ in enumerate(plan()):
                print((folder / f"reading-{i:02d}.json").read_text(), file=output)


if __name__ == "__main__":
    os.umask(0o077)
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("op", choices=("collect", "check"))
    p.add_argument("folder", type=Path)
    args = p.parse_args()
    if args.op == "collect":
        collect(args.folder)
    rows = check(args.folder)
    print(
        "verified",
        len(rows),
        "sources",
        sum(r["bytes"] for r in rows),
        "bytes",
        digest((args.folder / "manifest.jsonl").read_bytes()),
    )
