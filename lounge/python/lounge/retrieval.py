"""Agentic retrieval over the ledger: what this account already holds about a commitment, current revisions only.

The agent decides whether and what to look up. What it may read and what it may claim are decided here, outside the
model: the scope is the event's own account, a superseded revision or a record dated after the question is never
returned, and every claim in a verdict must quote a current record it cited, read the same way the record does.
"""

import json
import re

from cottage import revisions
from cottage.core import canonical

KINDS = ("thread", "mail", "calendar", "attachment")
PER_CALL = 5
CALLS = 3  # lookups per run; after that the agent decides with what it has
NS = "retrieved"  # evidence id -> the record it was copied from, so forgetting the record removes the copy
QUOTED = re.compile(r"^\s*(?:>|\|)")
FORWARD = re.compile(
    r"^-+\s*(?:original message|forwarded message|원본 메시지|전달된 메시지)|^(?:on .+ wrote:|.+님이 작성:)",
    re.I,
)
NEGATED = re.compile(
    r"않|(?<![가-힣])안\s|아니|아닌|미승인|불가|취소|보류|없던|철회|not\b|n't|declin|reject",
    re.I,
)
WORD = re.compile(r"[0-9]+|[A-Za-z]{2,}|[가-힣]{2,}")


def scope(e):
    """What a run on this event may look up: the account the event came from, nothing else."""
    return dict(account=revisions.identity(e)["account"])


def account_of(data):
    return revisions.identity(data)["account"]


def lines(text):
    """Each line with its offsets and whether it is quoted or forwarded text rather than the sender's own words."""
    out, start, inside = [], 0, False
    for raw in text.splitlines(keepends=True):
        line = raw.rstrip("\r\n")
        if FORWARD.search(line.strip()):
            inside = True
        out.append((start, start + len(line), line, inside or bool(QUOTED.match(line))))
        start += len(raw)
    return out


def terms(text):
    out = set()
    for w in WORD.findall(text.lower()):
        out.add(w)
        if re.fullmatch(r"[가-힣]+", w) and len(w) > 2:
            out.update(
                w[i : i + 2] for i in range(len(w) - 1)
            )  # 회의록은 / 회의록 still meet
    return out


def body(data):
    p = data.get("payload") or {}
    parts = [
        p[k] for k in ("text", "body") if isinstance(p.get(k), str) and p[k].strip()
    ]
    # The subject only stands in when there is no text: it would otherwise outrank the sentence it heads.
    return "\n".join(parts) or data.get("subject") or ""


def attachments(data):
    p = data.get("payload") or {}
    return [
        (a.get("name") or "첨부", a["text"])
        for a in p.get("attachments") or []
        if isinstance(a, dict) and isinstance(a.get("text"), str)
    ]


def candidates(c, e, kind, as_of):
    """Current records of this account the kind covers, as (event, source, text) without the event itself."""
    account = scope(e)["account"]
    thread = (e.get("payload") or {}).get("thread_id")
    rows = c.q(
        "SELECT e.id, e.data FROM events e JOIN revisions r ON r.event_id=e.id"
        " JOIN object_heads h ON h.owner=r.owner AND h.object_key=r.object_key AND h.event_id=e.id"
        " WHERE e.id!=? AND json_extract(e.data,'$.ts')<=? ORDER BY json_extract(e.data,'$.ts') DESC LIMIT 2000",
        e["id"],
        as_of,
    )
    for eid, raw in rows:
        data = json.loads(raw)
        if account_of(data) != account:
            continue
        p = data.get("payload") or {}
        mail = data.get("source") == "mail"
        if kind == "thread" and not (mail and thread and p.get("thread_id") == thread):
            continue
        if kind == "mail" and not mail:
            continue
        if kind == "calendar" and data.get("source") != "calendar":
            continue
        if kind == "attachment":
            if thread and p.get("thread_id") != thread:
                continue
            for name, text in attachments(data):
                yield eid, data, f"attachment:{name}", text
            continue
        yield eid, data, data.get("source") or kind, body(data)


def retrieve(c, e, kind, question, as_of, seen=()):
    """Up to PER_CALL records of the event's account that bear on the question, each as its best line with the source,
    revision, span and time. Quoted or forwarded lines come last and say so. Records already returned are skipped."""
    if kind not in KINDS:
        raise ValueError("kind")
    want = terms(question)
    found = []
    for eid, data, source, text in candidates(c, e, kind, as_of):
        best = None
        for start, end, line, quoted in lines(text):
            score = len(want & terms(line))
            if score and (best is None or (not quoted, score) > (not best[3], best[4])):
                best = (start, end, line, quoted, score)
        if best and (eid, source, best[0]) not in seen:
            found.append((eid, data, source, best))
    found.sort(key=lambda x: (not x[3][3], x[3][4], x[1].get("ts", "")), reverse=True)
    out = []
    for eid, data, source, (start, end, line, quoted, _) in found[:PER_CALL]:
        key = c.q("SELECT object_key, revision FROM revisions WHERE event_id=?", eid)[0]
        out.append(
            dict(
                event=eid,
                source=source,
                object_key=key[0],
                revision=key[1],
                at=data.get("ts"),
                span=[start, end],
                quoted=quoted,
                text=line,
            )
        )
    return out


def record(c, eid, item):
    """The line becomes evidence of the event being judged, remembered as a copy of its record."""
    ev = c.add_evidence(
        dict(
            event_id=eid,
            source_ref=f"{item['source']}#{item['span'][0]}-{item['span'][1]}",
            excerpt=item["text"],
        )
    )
    keep = {
        k: item[k]
        for k in ("event", "object_key", "revision", "span", "quoted", "at", "source")
    }
    c.q(
        "INSERT OR REPLACE INTO store_items(ns,key,data) VALUES(?,?,?)",
        NS,
        ev["id"],
        canonical(keep),
    )
    return ev


def copied(c, evidence_id):
    rows = c.q("SELECT data FROM store_items WHERE ns=? AND key=?", NS, evidence_id)
    return json.loads(rows[0][0]) if rows else None


def stale(c, evidence_ids):
    """Cited copies whose record was superseded or forgotten since it was read."""
    out = []
    for i in evidence_ids:
        item = copied(c, i)
        if item and (
            not c.q("SELECT 1 FROM events WHERE id=?", item["event"])
            or not revisions.current(c, item["event"])
        ):
            out.append(i)
    return out


def digits(s):
    return re.findall(r"\d+", s)


def check_claims(c, eid, evidence_ids, claims):
    """Each claim must quote a line of evidence it cites and read as that line does. Returns (kept, problems)."""
    kept, problems = [], []
    for claim in claims:
        ev = claim.get("evidence_id")
        quote = " ".join(str(claim.get("quote") or "").split())
        value = str(claim.get("value") or "")
        rows = (
            c.q("SELECT data FROM evidence WHERE event=? AND id=?", eid, ev)
            if ev in evidence_ids
            else []
        )
        if not rows or not quote:
            problems.append(dict(claim=claim, reason="not cited"))
            continue
        excerpt = json.loads(rows[0][0])["excerpt"]
        where = [
            (s, t, q)
            for s, t, line, q in lines(excerpt)
            if quote in " ".join(line.split())
        ]
        item = copied(c, ev)
        if not where:
            problems.append(dict(claim=claim, reason="quote not in evidence"))
        elif all(q for *_, q in where) or (item or {}).get("quoted"):
            problems.append(dict(claim=claim, reason="quoted text"))
        elif not set(digits(value)) <= set(digits(quote)):
            problems.append(dict(claim=claim, reason="value not in quote"))
        elif claim.get("polarity", "positive") == "positive" and NEGATED.search(quote):
            problems.append(dict(claim=claim, reason="quote says otherwise"))
        else:
            kept.append(dict(claim, quote=quote))
    return kept, problems


def forget_copies(c, event):
    """Copies of a forgotten record leave with it, from whichever event's evidence they were read into."""
    for (key,) in c.q(
        "SELECT key FROM store_items WHERE ns=? AND json_extract(data,'$.event')=?",
        NS,
        event,
    ):
        c.q("DELETE FROM evidence WHERE id=?", key)
        c.q("DELETE FROM store_items WHERE ns=? AND key=?", NS, key)
