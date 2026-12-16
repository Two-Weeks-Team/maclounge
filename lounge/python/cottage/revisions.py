"""Tell a repeated item from a changed commitment.

identity() is pure and shared by both ledgers: it names the object an event belongs to and hashes the
facts that matter. ingest() is the reference ledger's half; the Rust ledger implements the same rules
from the same identity.
"""

import unicodedata

from . import core as _c

OWNER = "local"
# Fields that identify or date a message. They never count as a change of the commitment itself.
META = {
    "source_version",
    "fetched_at",
    "received_at",
    "source_account",
    "external_id",
    "occurrence",
    "message_id",
    "thread_id",
    "in_reply_to",
    "calendar_uid",
    "quoted",
    "sent_by_owner",
}
VERDICTS = ("unchanged", "revised", "resolved", "older", "ambiguous")
QUESTION = "이 내용이 어느 약속을 바꾸는지 확인해 주세요."


def norm(v):
    if isinstance(v, str):
        return " ".join(unicodedata.normalize("NFC", v).split())
    if isinstance(v, dict):
        return {norm(k): norm(x) for k, x in v.items()}
    if isinstance(v, list):
        return [norm(x) for x in v]
    return v


def legacy_key(e):
    return _c.sha("|".join(e[k] or "" for k in ("source", "kind", "url", "subject")))


def identity(e):
    p = e.get("payload") or {}
    account = p.get("source_account")
    account = account if isinstance(account, str) and ":" in account[1:] else "local:me"
    facts = dict(
        kind=e["kind"],
        subject=e["subject"],
        url=e.get("url"),
        payload={k: v for k, v in p.items() if k not in META},
    )
    version = p.get("source_version")
    # Only a provider's integer counter has an order. Other version strings are opaque.
    version = version if type(version) is int else None
    message = p.get("message_id") if e["source"] == "mail" else None
    if message:
        key = f"mail:{account}:{message}"
    elif p.get("external_id") or p.get("occurrence"):
        key = f"{e['source']}:{account}:{p.get('external_id', '')}/{p.get('occurrence', '')}#{e['kind']}"
    elif e.get("url"):
        key = f"{e['source']}:{account}:url:{e['url']}#{e['kind']}"
    else:
        key = f"legacy:{legacy_key(e)}"
    text = lambda k: p.get(k) if isinstance(p.get(k), str) else None  # noqa: E731
    return dict(
        owner=OWNER,
        account=account,
        object_key=key,
        message_id=message,
        thread_id=text("thread_id") if message else None,
        in_reply_to=text("in_reply_to") if message else None,
        calendar_uid=text("calendar_uid") if message else None,
        occurrence=text("occurrence"),
        sent_by_owner=p.get("sent_by_owner") is True and bool(message),
        version=version,
        semantic=_c.sha(_c.canonical(norm(facts))),
        legacy=None,
    )


def legacy(c, e, i):
    """A v1 event for the same item has no revision yet. Its facts let the first v2 copy count as a repeat."""
    for old in c.data("SELECT data FROM events WHERE dedupe_key=?", legacy_key(e)):
        if not c.q("SELECT 1 FROM revisions WHERE event_id=?", old["id"]):
            prior = identity(old)
            if prior["object_key"] == i["object_key"]:
                return dict(
                    event_id=old["id"],
                    semantic=prior["semantic"],
                    version=prior["version"],
                )
    return None


def classify(previous, incoming):
    """previous: the current revision row, or None. Returns one of VERDICTS."""
    if previous is None:
        return "revised"
    a, b = previous.get("version"), incoming["version"]
    if a is not None and b is not None:
        if b < a:
            return "older"
        if b == a:
            return (
                "unchanged"
                if incoming["semantic"] == previous["semantic"]
                else "ambiguous"
            )
    if incoming["semantic"] == previous["semantic"]:
        return "unchanged"
    if incoming["sent_by_owner"]:
        # The owner's own reply closes the commitment only when it answers the latest revision.
        return (
            "resolved"
            if incoming["in_reply_to"]
            and incoming["in_reply_to"] == previous.get("message_id")
            else "ambiguous"
        )
    return "revised"


def head(c, key):
    rows = c.q(
        "SELECT h.revision,h.event_id,r.semantic_hash,r.source_version,e.data FROM object_heads h"
        " JOIN revisions r ON r.owner=h.owner AND r.object_key=h.object_key AND r.revision=h.revision"
        " JOIN events e ON e.id=h.event_id WHERE h.owner=? AND h.object_key=?",
        OWNER,
        key,
    )
    if not rows:
        return None
    rev, event, semantic, version, data = rows[0]
    payload = _c.json.loads(data).get("payload") or {}
    return dict(
        revision=rev,
        event_id=event,
        semantic=semantic,
        version=int(version) if version is not None else None,
        message_id=payload.get("message_id"),
    )


def calendar_heads(c, account, uid, occurrence):
    """The newest event with this UID and occurrence in the mail's own account, or in the one calendar known to belong
    to it: a Gmail account's Google Calendar of the same name. Any other pair is a different account as far as the
    ledger knows (accounts keep their provider), so a mail never moves another account's event or its approval.

    The calendar account is read from the head's own event, never parsed out of the key, so an account with colons or
    one whose name only begins like another's is never mistaken for it."""
    return [
        k
        for (k,) in c.q(
            CALENDAR_HEAD,
            OWNER,
            *calendars_of(account),
            *[f"{uid}/{occurrence or ''}#"] * 2,
        )
    ]


def calendars_of(account):
    provider, name = account.split(":", 1)
    return account, f"google:{name}" if provider == "gmail" else account


CALENDAR_HEAD = "WITH x AS (SELECT h.object_key k,h.updated_at u,CASE WHEN json_type(e.data,'$.payload.source_account')='text' AND instr(substr(json_extract(e.data,'$.payload.source_account'),2),':')>0 THEN json_extract(e.data,'$.payload.source_account') ELSE 'local:me' END a FROM object_heads h JOIN events e ON e.id=h.event_id WHERE h.owner=? AND h.object_key LIKE 'calendar:%') SELECT k FROM x WHERE a IN (?,?) AND substr(k,1,length('calendar:'||a||':'||?))='calendar:'||a||':'||? ORDER BY u DESC LIMIT 1"


def linked(c, account, message):
    keys = [
        k
        for (k,) in c.q(
            "SELECT object_key FROM commitment_links WHERE owner=? AND source_account=? AND message_id=? ORDER BY object_key",
            OWNER,
            account,
            message,
        )
    ]
    own = f"mail:{account}:{message}"
    if not keys and c.q(
        "SELECT 1 FROM object_heads WHERE owner=? AND object_key=?", OWNER, own
    ):
        keys = [own]
    return keys


def resolve(c, i):
    """Return (objects, basis). Several objects mean the message cannot be placed on one commitment."""
    if not i["message_id"]:
        return [i["object_key"]], None
    known = linked(c, i["account"], i["message_id"])
    if known:
        return known, None
    if i["calendar_uid"]:
        keys = calendar_heads(c, i["account"], i["calendar_uid"], i["occurrence"])
        if keys:
            return keys, "calendar_uid"
    if i["in_reply_to"]:
        keys = linked(c, i["account"], i["in_reply_to"])
        if keys:
            return keys, "reply_ref"
    if i["thread_id"]:
        keys = [
            k
            for (k,) in c.q(
                "SELECT DISTINCT object_key FROM commitment_links WHERE owner=? AND source_account=? AND thread_id=? ORDER BY object_key",
                OWNER,
                i["account"],
                i["thread_id"],
            )
        ]
        if keys:
            # Same thread without a reply reference: never merge on its own.
            return keys + [i["object_key"]], None
    return [i["object_key"]], None


def supersede(c, key, keep, verdict):
    """Stop every request and wait on older revisions of key. History stays."""
    now = _c.stamp()
    events = [
        e
        for (e,) in c.q(
            "SELECT event_id FROM revisions WHERE owner=? AND object_key=? AND event_id!=?",
            OWNER,
            key,
            keep,
        )
    ]
    for event in events:
        closed = False
        for r in c.data(
            "SELECT a.data FROM approval_requests a LEFT JOIN approval_decisions d ON d.id=a.id WHERE a.event=? AND d.id IS NULL",
            event,
        ):
            c.q(
                "INSERT INTO approval_decisions VALUES(?,?,?)",
                r["id"],
                event,
                _c.canonical(
                    dict(
                        request_id=r["id"],
                        digest=r["digest"],
                        type="needs_review",
                        at=now,
                        device="host",
                        message=verdict,
                    )
                ),
            )
            c.enqueue_bridge("decided", dict(request_id=r["id"]), event)
            closed = True
        for rec in c.data(
            "SELECT data FROM receipts WHERE event=? AND json_extract(data,'$.state')='pending_undo'",
            event,
        ):
            rec.update(state="blocked", result=dict(reason=verdict))
            c.q("UPDATE receipts SET data=? WHERE id=?", _c.canonical(rec), rec["id"])
            c.enqueue_bridge("receipt", rec, event)
        # The older revision waits for nothing now: its task leaves the cat, unless something of it still runs.
        if closed and not c.q(
            "SELECT 1 FROM receipts WHERE event=? AND json_extract(data,'$.state') IN ('pending_undo','executing')",
            event,
        ):
            c.enqueue_bridge("cat_state", dict(state="sleep"), event)
        c.q("DELETE FROM timers WHERE event=?", event)


def record(c, e, key, rev, verdict, i):
    now = _c.stamp()
    seq = c.q("SELECT coalesce(max(seq),0)+1 FROM revisions")[0][0]
    status = {"resolved": "resolved", "ambiguous": "ambiguous"}.get(verdict, "open")
    c.q(
        "INSERT INTO object_heads VALUES(?,?,?,?,?,?) ON CONFLICT(owner,object_key) DO UPDATE SET"
        " revision=excluded.revision,event_id=excluded.event_id,status=excluded.status,updated_at=excluded.updated_at",
        OWNER,
        key,
        rev,
        e["id"],
        status,
        now,
    )
    c.q(
        "INSERT INTO revisions VALUES(?,?,?,?,?,?,?,?,?)",
        OWNER,
        key,
        rev,
        e["id"],
        None if i["version"] is None else str(i["version"]),
        i["semantic"],
        verdict,
        seq,
        now,
    )


def evidence(c, event, text):
    return c.add_evidence(dict(event_id=event, source_ref="local", excerpt=text))


def ingest(c, e):
    i = e["identity"]
    keys, basis = resolve(c, i)
    single = len(keys) == 1
    key = keys[0] if single else i["object_key"]
    prev = head(c, key)
    if prev is None and i["legacy"]:
        # Adopt the v1 copy as revision 1 so the same item is not handled twice.
        old = i["legacy"]
        record(
            c,
            dict(id=old["event_id"]),
            key,
            1,
            "revised",
            dict(i, version=old["version"], semantic=old["semantic"]),
        )
        prev = head(c, key)
    verdict = classify(prev, i) if single else "ambiguous"
    if verdict in ("unchanged", "older"):
        orig = c.get("events", prev["event_id"])
        ev = evidence(c, orig["id"], "Already received")
        if basis and i["message_id"]:
            link(c, i, key, ev["id"], basis)
        c.record_verdict(
            dict(
                event_id=orig["id"],
                decision="silent",
                reason_code="duplicate" if verdict == "unchanged" else "older",
                rationale="이미 처리한 항목입니다.",
                evidence_ids=[ev["id"]],
                run_id=_c.uid(),
            )
        )
        return "Duplicate", orig
    rev = prev["revision"] + 1 if prev else 1
    e.update(
        dedupe_key=_c.sha(f"{OWNER}|{key}|{rev}"),
        revision=dict(object_key=key, revision=rev, verdict=verdict),
        graph_versions=dict(
            c.q("SELECT flow_id,max(version) FROM graph_versions GROUP BY flow_id")
        ),
    )
    done = verdict in ("resolved", "ambiguous")
    c.q(
        "INSERT INTO events(id,dedupe_key,data,processed) VALUES(?,?,?,?)",
        e["id"],
        e["dedupe_key"],
        _c.canonical(e),
        int(done),
    )
    record(c, e, key, rev, verdict, i)
    for k in keys:
        supersede(c, k, e["id"], verdict)
    if basis:
        link(
            c,
            i,
            key,
            evidence(c, e["id"], f"{basis} {i['calendar_uid'] or i['in_reply_to']}")[
                "id"
            ],
            basis,
        )
    if verdict == "resolved":
        ev = evidence(c, e["id"], "Owner replied to the latest revision")
        c.record_verdict(
            dict(
                event_id=e["id"],
                decision="silent",
                reason_code="resolved",
                rationale="이미 회신한 약속입니다.",
                evidence_ids=[ev["id"]],
                run_id=_c.uid(),
            )
        )
    if verdict == "ambiguous":
        ev = evidence(c, e["id"], "Several commitments or an unclear order")
        c.record_verdict(
            dict(
                event_id=e["id"],
                decision="ask",
                question=QUESTION,
                reason_code="ambiguous",
                evidence_ids=[ev["id"]],
                run_id=_c.uid(),
            )
        )
        c.enqueue_bridge(
            "card",
            dict(id=e["id"], title=QUESTION, question=QUESTION, event_id=e["id"]),
            e["id"],
        )
    return "New", e


def link(c, i, key, evidence_id, basis):
    c.q(
        "INSERT OR IGNORE INTO commitment_links VALUES(?,?,?,?,?,?,?,?)",
        OWNER,
        i["account"],
        i["thread_id"],
        i["message_id"],
        key,
        evidence_id,
        basis,
        _c.stamp(),
    )


def known(c, e):
    """True when the item's current revision already has these facts. Reads only."""
    i = identity(dict(e, url=e.get("url"), payload=e.get("payload", {})))
    prev = head(c, i["object_key"])
    return bool(prev) and prev["semantic"] == i["semantic"]


def current(c, event):
    """False when event belongs to an older revision of its commitment."""
    rows = c.q(
        "SELECT h.event_id FROM revisions r JOIN object_heads h ON h.owner=r.owner AND h.object_key=r.object_key WHERE r.event_id=?",
        event,
    )
    return not rows or rows[0][0] == event
