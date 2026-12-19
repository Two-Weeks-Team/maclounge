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
    if e.get("source") == "feed":
        return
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
        if data.get("source") == "feed" or account_of(data) != account:
            continue
        p = data.get("payload") or {}
        mail = data.get("source") == "mail"
        if kind == "thread" and not (mail and thread and p.get("thread_id") == thread):
            continue
        if kind == "mail" and not mail:
            continue
        if kind == "mail":
            # A mail's attachments are part of what it says.
            for name, text in attachments(data):
                yield eid, data, f"attachment:{name}", text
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
    # A model may translate a search into English even though the request and
    # its correction are in Korean. Reuse the request's own words only within
    # the current mail thread, never for an account-wide or calendar search.
    original = body(e)
    if (
        kind in ("thread", "attachment")
        and e.get("source") == "mail"
        and (e.get("payload") or {}).get("thread_id")
        and re.search(r"[가-힣]", original)
        and re.search(r"[A-Za-z]", question)
        and not re.search(r"[가-힣]", question)
    ):
        want.update(terms(original))
    found = []
    for eid, data, source, text in candidates(c, e, kind, as_of):
        best = None
        for start, end, line, quoted in lines(text):
            score = len(want & terms(line))
            if score and (best is None or (not quoted, score) > (not best[3], best[4])):
                best = (start, end, line, quoted, score)
        if best and (eid, source, best[0]) not in seen:
            found.append((eid, data, source, best))
    # The question picks what bears on it; among those the sender's own newest words come first, since a later
    # record is what a correction looks like.
    top = max((x[3][4] for x in found), default=0)
    best_at = max((x[1].get("ts", "") for x in found if x[3][4] == top), default="")
    # A record newer than the best match stays even when it scores lower: an attachment or a short later note is
    # how a date gets corrected.
    found = [x for x in found if x[3][4] * 2 >= top or x[1].get("ts", "") > best_at]
    found.sort(key=lambda x: (not x[3][3], x[1].get("ts", "")), reverse=True)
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


# What a value says, read the same way in a claim, a question, a draft and the evidence.
DATE = re.compile(
    r"(?:(\d{4})\s*[년./-]\s*)?(\d{1,2})\s*(?:월|[./-])\s*(\d{1,2})\s*일?"
)
MONEY = re.compile(
    r"(\d[\d,]*(?:\.\d+)?)\s*(억|천만|백만|만|천)?\s*(원|달러|USD|\$)", re.I
)
UNITS = {
    "억": 10**8,
    "천만": 10**7,
    "백만": 10**6,
    "만": 10**4,
    "천": 10**3,
    None: 1,
    "": 1,
}
CLOCK = re.compile(
    r"(\d{1,2})\s*시(?!간)(?:\s*(\d{1,2})\s*분|\s*(반))?|(\d{1,2}):(\d{2})"
)
DONE = re.compile(
    r"승인\s*(?:이|은|을)?\s*(?:됐|되었|된|됨|했|하였|함|완료|받았|받음|났)|approved",
    re.I,
)
ASKED = re.compile(
    r"승인\s*(?:해\s*주|요청|부탁|바랍|하실|할까|해도\s*될|을\s*기다|대기)|검토\s*(?:부탁|해\s*주)|확인\s*(?:부탁|해\s*주)|\?",
    re.I,
)


def facts(text):
    """The dates, amounts and clock times a text states, as comparable values."""
    out = set()
    for year, month, day in DATE.findall(text):
        if 1 <= int(month) <= 12 and 1 <= int(day) <= 31:
            out.add(("date", int(month), int(day)))
    for number, scale, currency in MONEY.findall(text):
        unit = "KRW" if currency == "원" else "USD"
        out.add(
            (
                "money",
                unit,
                round(float(number.replace(",", "")) * UNITS[scale or None]),
            )
        )
    for hour, minute, half, h2, m2 in CLOCK.findall(DATE.sub(" ", text)):
        h, m = (
            (int(h2), int(m2))
            if h2
            else (int(hour), int(minute or (30 if half else 0)))
        )
        out.add(("time", h, m))
    return out


def sentences(text):
    """Each sentence with whether it is quoted or forwarded, so a quote is read in its whole sentence."""
    out = []
    for _, _, line, quoted in lines(text):
        for part in re.split(r"(?<=[.!?。])\s+", line):
            if part.strip():
                out.append((" ".join(part.split()), quoted))
    return out


def reads(claim, sentence):
    """Why the sentence does not say what the claim says it does, or None."""
    value = " ".join(str(claim.get("value") or "").split())
    positive = claim.get("polarity", "positive") != "negative"
    said = facts(value)
    if said and not said <= facts(sentence):
        return "value not in quote"
    if not said and value and value not in sentence:
        return "value not in quote"
    negated = bool(NEGATED.search(sentence))
    if claim.get("kind") == "approval":
        done = bool(DONE.search(sentence)) and not negated
        if positive and not done:
            return (
                "approval only requested"
                if ASKED.search(sentence)
                else "quote says otherwise"
            )
        if not positive and done:
            return "quote says otherwise"
        return None
    if positive and negated:
        return "quote says otherwise"
    if not positive and not negated:
        return "quote says otherwise"
    return None


def event_of(c, event):
    rows = c.data("SELECT data FROM events WHERE id=?", event)
    return rows[0] if rows else None


def ancestors(c, x, account, limit=50):
    """The message ids this mail answers, following in_reply_to within the same account."""
    out, seen = [], set()
    while x and limit:
        p = x.get("payload", {})
        parent = p.get("in_reply_to")
        if not parent or parent in seen:
            break
        seen.add(parent)
        out.append(parent)
        rows = c.data(
            "SELECT data FROM events WHERE json_extract(data,'$.source')='mail' AND json_extract(data,'$.payload.message_id')=? ORDER BY rowid DESC",
            parent,
        )
        x = next((r for r in rows if account_of(r) == account), None)
        limit -= 1
    return out


def bare_subject(x):
    return re.sub(
        r"^(?:\s*(?:re|fw|fwd|회신|답장|전달)\s*:\s*)+",
        "",
        str(x.get("subject") or ""),
        flags=re.I,
    ).strip()


def linked(c, a, b):
    """Whether two records of one account are about the same thread of work, on evidence the records carry: the same
    item key, the same thread with the same subject, or one answering the other. Two records with no such link are
    not taken for the same work, however alike their words."""
    if not a or not b or account_of(a) != account_of(b):
        return False
    if (a.get("source") == "feed") != (b.get("source") == "feed"):
        return False
    pa, pb = a.get("payload", {}), b.get("payload", {})
    ka, kb = (
        pa.get("external_id") or a.get("url"),
        pb.get("external_id") or b.get("url"),
    )
    if ka and ka == kb:
        return True
    ta, tb = pa.get("thread_id"), pb.get("thread_id")
    if ta and ta == tb and bare_subject(a) == bare_subject(b):
        return True
    if a.get("source") == "feed":
        return False
    account = account_of(a)
    ma, mb = pa.get("message_id"), pb.get("message_id")
    return bool(
        (mb and mb in ancestors(c, a, account))
        or (ma and ma in ancestors(c, b, account))
    )


def newer_says_otherwise(c, claim, cited, quote):
    """For an approval: the newest record linked to the cited one that states the same value about the same work. A
    later cancellation or refusal there stands over the earlier approval; a later approval again restores it."""
    said = facts(str(claim.get("value") or ""))
    work = subject(quote) - SORT_WORDS
    latest = None
    for x in c.data("SELECT data FROM events ORDER BY rowid"):
        if x["id"] == cited["id"] or str(x.get("ts") or "") <= str(
            cited.get("ts") or ""
        ):
            continue
        if not linked(c, cited, x):
            continue
        # The same text a search reads: the message's text and body.
        for s, q in sentences(body(x)):
            if (
                q
                or (said and not said <= facts(s))
                or not (work & (subject(s) - SORT_WORDS))
            ):
                continue
            if latest is None or str(x.get("ts") or "") >= latest[0]:
                latest = (str(x.get("ts") or ""), s)
    return latest is not None and reads(claim, latest[1]) is not None


def check_claims(c, eid, evidence_ids, claims):
    """Each claim must quote evidence it cites, from the sender's own words, and the whole sentence around the quote
    must say what the claim says: the same date, amount and time, the same direction, and an approval only when the
    sentence says it was given. Returns (kept, problems)."""
    kept, problems = [], []
    here = event_of(c, eid)

    def thread(event):
        rows = c.q("SELECT data FROM events WHERE id=?", event)
        payload = json.loads(rows[0][0]).get("payload", {}) if rows else {}
        return payload.get("source_account"), payload.get("thread_id")

    own_thread = thread(eid)
    for claim in claims:
        ev = claim.get("evidence_id")
        quote = " ".join(str(claim.get("quote") or "").split())
        rows = (
            c.q("SELECT data FROM evidence WHERE event=? AND id=?", eid, ev)
            if ev in evidence_ids
            else []
        )
        if not rows or not quote:
            problems.append(dict(claim=claim, reason="not cited"))
            continue
        item = copied(c, ev)
        # A record from another thread speaks about other work: true there, it is not a fact about this one.
        theirs = thread(item["event"]) if item else own_thread
        if own_thread[1] and theirs[1] and theirs != own_thread:
            problems.append(dict(claim=claim, reason="another thread"))
            continue
        cited = event_of(c, item["event"]) if item else None
        if (
            claim.get("kind") == "approval"
            and cited
            and cited["id"] != eid
            and not linked(c, here, cited)
        ):
            # An approval from another record counts only when that record is linked to this work.
            problems.append(dict(claim=claim, reason="not linked to this work"))
            continue
        excerpt = json.loads(rows[0][0])["excerpt"]
        around = [(s, q) for s, q in sentences(excerpt) if quote in s]
        if not around and quote in " ".join(str(excerpt).split()):
            # A quote of several whole sentences, word for word: each sentence it holds is read on its own, and the
            # claim stands only if one of them says what it says.
            around = [(s, q) for s, q in sentences(excerpt) if s in quote]
        if not around:
            problems.append(dict(claim=claim, reason="quote not in evidence"))
            continue
        own = [s for s, q in around if not q and not (item or {}).get("quoted")]
        if not own:
            problems.append(dict(claim=claim, reason="quoted text"))
            continue
        why = [reads(claim, s) for s in own]
        if (
            all(why)
            and len(own) > 1
            and claim.get("kind") == "other"
            and (here or {}).get("source") == "feed"
            and (here or {}).get("kind") == "posting"
            and " ".join(str(claim.get("value") or "").split()) == " ".join(own)
        ):
            # A public post restated whole, several of its own sentences at once, word for word: no single sentence
            # holds the value, so each sentence is read as its own claim and every one must pass the same checks.
            parts = [reads(dict(claim, value=s), s) for s in own]
            why = [next((w for w in parts if w), None)]
        if all(why):
            problems.append(dict(claim=claim, reason=why[0]))
        elif (
            claim.get("kind") == "approval"
            and claim.get("polarity", "positive") != "negative"
            and cited
            and newer_says_otherwise(c, claim, cited, quote)
        ):
            problems.append(dict(claim=claim, reason="a newer record says otherwise"))
        else:
            kept.append(dict(claim, quote=quote))

    # A claim that an older record no longer holds stands when a newer record the verdict also cites, in the sender's
    # own words, states another value of the same kind: a later record is what a correction looks like.
    def at(ev):
        item = copied(c, ev) or {}
        return item.get("at") or ""

    for p in list(problems):
        old = p["claim"]
        if not (
            p["reason"] == "quote says otherwise"
            and old.get("polarity") == "negative"
            and old.get("kind") in ("deadline", "date", "amount", "person")
        ):
            continue
        newer = [
            k
            for k in kept
            if k.get("kind") == old.get("kind")
            and same_work(str(k.get("quote")), str(old.get("quote")))
            and k.get("polarity", "positive") != "negative"
            and facts(str(k.get("value"))) != facts(str(old.get("value")))
            and at(k.get("evidence_id")) > at(old.get("evidence_id"))
        ]
        if newer:
            problems.remove(p)
            kept.append(dict(old, superseded_by=newer[0]["evidence_id"]))
    # The same correction cited with both values as standing: the older record's value is the one replaced, as if the
    # claim had said so, and a question or draft stating it is refused as a replaced value.
    for old in list(kept):
        if old.get("polarity", "positive") == "negative" or old.get("superseded_by"):
            continue
        if old.get("kind") not in ("deadline", "date", "amount"):
            continue
        newer = [
            k
            for k in kept
            if k is not old
            and k.get("kind") == old.get("kind")
            and k.get("polarity", "positive") != "negative"
            and not k.get("superseded_by")
            and corrects(str(k.get("quote")), str(old.get("quote")))
            and facts(str(k.get("value"))) != facts(str(old.get("value")))
            and at(k.get("evidence_id")) > at(old.get("evidence_id"))
        ]
        if newer:
            kept[kept.index(old)] = dict(
                old, polarity="negative", superseded_by=newer[0]["evidence_id"]
            )
    # A value also pinned to a sentence that states no value of its kind, such as the question it answers ("마감은
    # 언제인가요?"), when another kept claim already grounds that very value in a record: the extra quote adds
    # nothing and claims nothing else, so it is left out rather than failing the verdict.
    for p in list(problems):
        claim = p["claim"]
        said = facts(str(claim.get("value") or ""))
        sorts = {f[0] for f in said}
        if (
            p["reason"] == "value not in quote"
            and said
            and not {f for f in facts(str(claim.get("quote") or "")) if f[0] in sorts}
            and any(
                k.get("kind") == claim.get("kind")
                and k.get("polarity", "positive") == claim.get("polarity", "positive")
                and not k.get("superseded_by")
                and said <= facts(str(k.get("value") or ""))
                for k in kept
            )
        ):
            problems.remove(p)
    return kept, problems


SIZE = re.compile(r"(\d+(?:\.\d+)?)\s*(TB|GB|MB)(?![A-Za-z])", re.I)
PERCENT = re.compile(r"(\d+(?:\.\d+)?)\s*%")
SCALE = {"tb": 1e12, "gb": 1e9, "mb": 1e6}


def measures(text):
    """The disk sizes and shares a text states, to the hundredth of a gigabyte and the tenth of a point."""
    out = {
        ("size", round(float(n) * SCALE[u.lower()] / 1e7))
        for n, u in SIZE.findall(text)
    }
    return out | {("percent", round(float(n) * 10)) for n in PERCENT.findall(text)}


def supported(c, eid, evidence_ids, text):
    """The dates, amounts and times a question or draft states that no cited sentence in the sender's own words
    states, and an approval it asserts that no cited sentence gives for the same amount."""
    own = []
    for i in evidence_ids:
        rows = c.q("SELECT data FROM evidence WHERE event=? AND id=?", eid, i)
        item = copied(c, i) or {}
        if rows and not item.get("quoted"):
            own += [s for s, q in sentences(json.loads(rows[0][0])["excerpt"]) if not q]
    known = set().union(*(facts(s) | measures(s) for s in own)) if own else set()
    missing = sorted(facts(text) - known) + sorted(measures(text) - known)
    given = [facts(s) for s in own if DONE.search(s) and not NEGATED.search(s)]
    for s, _ in sentences(text):
        if DONE.search(s) and not NEGATED.search(s):
            amounts = {f for f in facts(s) if f[0] == "money"}
            # The approval and its amount must come from one sentence: an approval of another sum does not carry.
            if not any(amounts <= g for g in given):
                missing.append(("approval",))
                break
    return missing


def forget_copies(c, event):
    """Copies of a forgotten record leave with it, from whichever event's evidence they were read into."""
    for (key,) in c.q(
        "SELECT key FROM store_items WHERE ns=? AND json_extract(data,'$.event')=?",
        NS,
        event,
    ):
        c.q("DELETE FROM evidence WHERE id=?", key)
        c.q("DELETE FROM store_items WHERE ns=? AND key=?", NS, key)


PARTICLE = re.compile(r"(은|는|이|가|을|를|의|에|로|으로|도|와|과|까지|부터|에서)$")


def subject(text):
    """The words a sentence is about, without its values and endings: 디자인 시안 마감이 → 디자인, 시안, 마감."""
    out = set()
    for w in re.findall(r"[가-힣A-Za-z]{2,}", text):
        if w.endswith("니다") or w.endswith("어요") or w.endswith("세요"):
            continue
        w = PARTICLE.sub("", w)
        if len(w) >= 2:
            out.add(w.lower())
    return out


CHANGED = re.compile(
    r"바뀌|바꾸|변경|연기|미뤄|미루|당겨|당기|앞당|정정|수정|조정|대신"
)
# Words that say what kind of date a sentence gives, not which work it is about.
SORT_WORDS = {"마감", "기한", "제출", "일정", "날짜", "제출일", "마감일", "기일"}


def same_work(one, other):
    """Whether two sentences are about the same piece of work: the words naming the work, apart from the kind of date,
    are the same or one sentence's are part of the other's. 디자인 시안 마감 and 디자인 견적서 제출 share a word but
    are two pieces of work."""
    a, b = subject(one) - SORT_WORDS, subject(other) - SORT_WORDS
    return bool(a and b and (a <= b or b <= a))


# Words of a question that ask rather than name the work: 언제, 다시 알려 주세요, 무엇인가요.
ASKING_WORDS = re.compile(
    r"^(?:언제|다시|알려|무엇|어떻게|얼마|어디|누가|혹시)|(?:요|까|나)\??$"
)


def answers(question, claims):
    """The values of the current claims about the work the question names, as sets of facts: what a reply to the
    question has to say. Empty when the question names no work or no claim is about it."""
    work = {w for w in subject(question) - SORT_WORDS if not ASKING_WORDS.search(w)}
    if not work:
        return []
    out = []
    for k in claims:
        if k.get("polarity", "positive") == "negative" or k.get("superseded_by"):
            continue
        theirs = subject(str(k.get("quote") or "")) - SORT_WORDS
        said = facts(str(k.get("value") or ""))
        if said and theirs and (work <= theirs or theirs <= work):
            out.append(said)
    return out


def misattributed(content, claims, question="", sources=()):
    """The parts of a reply that give a piece of work a date or amount its own evidence does not: 시안 마감 with the
    견적서's date, or a date for the work asked about when only other work was cited. A part that names no work the
    claims or the question know is not judged here, and neither is one a sentence of the records read states as it
    is: the same dates for the same words ("12월 16일 … 인쇄 회의를 마쳤습니다" from the calendar entry)."""
    stated = [
        (facts(s), subject(s) - SORT_WORDS)
        for text in sources
        for s, quoted in sentences(text)
        if not quoted
    ]
    current = [
        k
        for k in claims
        if k.get("polarity", "positive") != "negative" and not k.get("superseded_by")
    ]
    works = [
        (
            subject(str(k.get("quote") or "")) - SORT_WORDS,
            facts(str(k.get("value") or "")),
        )
        for k in current
    ]
    asked = {w for w in subject(question) - SORT_WORDS if not ASKING_WORDS.search(w)}
    known = set().union(asked, *(w for w, _ in works))
    out = []
    for part in re.split(r"[,，;\n]|(?<=[.!?。])\s+|그리고", content):
        said = {f for f in facts(part) if f[0] in ("date", "money")}
        named = (subject(part) - SORT_WORDS) & known
        if not said or not named:
            continue
        if any(said <= f and (subject(part) - SORT_WORDS) <= w for f, w in stated):
            continue
        # The record sentence this part retells, by its words: when the part keeps most of that sentence's words but
        # not its date ("12월 27일 … 인쇄 회의를 마쳤습니다" for a meeting held on the 16th, with the 27th the
        # deadline of other work), the date belongs to another sentence. Sentences tied on words all count, so a
        # corrected date given twice in the same words is not taken for the older one.
        words = subject(part) - SORT_WORDS
        score = {
            i: len(words & w) / len(words | w)
            for i, (f, w) in enumerate(stated)
            if words & w
        }
        if score:
            top = max(score.values())
            best = [stated[i] for i, s in score.items() if s == top]
            if len(words & best[0][1]) * 2 >= len(words) and not any(
                said <= f for f, _ in best
            ):
                out.append(part.strip())
                continue
        own = set().union(
            *(value for w, value in works if w and (named <= w or w <= named))
        )
        if not said <= own:
            out.append(part.strip())
    return out


def corrects(newer, older):
    """Whether the newer sentence replaces what the older one said: about the very same work, or about part of it and
    saying that something changed. When it is not clear, neither value is taken as replaced."""
    a, b = subject(newer) - SORT_WORDS, subject(older) - SORT_WORDS
    return same_work(newer, older) and (a == b or bool(CHANGED.search(newer)))


def superseded(claims):
    """Values the verdict itself names as replaced: those of its negative date, amount or person claims that no positive
    claim also states. A negative approval claim says the approval is not given, not that its amount was replaced."""

    def values(negative):
        out = set()
        for x in claims:
            if (
                x.get("kind") != "approval"
                and (x.get("polarity") == "negative") == negative
            ):
                out |= facts(str(x.get("value") or ""))
        return out

    return values(True) - values(False)


def stated_in(c, eid, evidence_ids, text):
    """Each date, amount or time the text states, with the cited own sentence that states it: (facts, sentence, id)."""
    out = []
    want = facts(text)
    for i in evidence_ids:
        rows = c.q("SELECT data FROM evidence WHERE event=? AND id=?", eid, i)
        item = copied(c, i) or {}
        if not rows or item.get("quoted"):
            continue
        for s, q in sentences(json.loads(rows[0][0])["excerpt"]):
            hit = facts(s) & want
            if hit and not q:
                out.append((hit, s, i))
    return out


# Who a sentence puts in charge: "담당자 민준이", "담당 민준", "민준 담당자가". A question word is not a name.
OWNER_AFTER = re.compile(
    r"담당(?:자)?(?:(는|은|이|가)\s+|\s*(:)\s*|\s+)([가-힣]{2,4}?)(?=님|씨|께서|이|가|은|는|입니다|이다|[^가-힣]|$)"
)
OWNER_BEFORE = re.compile(
    r"([가-힣]{2,4})\s*(?:님|씨)?\s*담당(?:자)?(?:가|는|이|로|인|입니다)"
)
VERB_END = re.compile(r"(니다|합니|됩니|요|다)$")
ASKING = re.compile(r"^(누구|누가|어느|어떤|무엇|뭐)")


def owners(text):
    out = set()
    for m in OWNER_AFTER.finditer(text):
        particle, colon, name = m.groups()
        after = text[m.end() :]
        taken = re.match(r"(?:님|씨|께서|이|가|은|는|입니다|이다)", after)
        if not particle and not colon and not taken:
            # "서윤 담당자 교정 일정": a name already stands before the title, and the word after it is what the
            # mail is about. With only a space between, a name after the title takes a particle or ends there.
            if re.search(r"[가-힣]{2,4}\s*(?:님|씨)?\s*$", text[: m.start()]):
                continue
            if re.match(r"\s+[가-힣]", after) and not re.match(r"\s*(?:님|씨)", after):
                continue
        if VERB_END.search(name):
            continue
        out.add(name)
    out |= {m.group(1) for m in OWNER_BEFORE.finditer(text)}
    return {
        name
        for name in (re.sub(r"(님|씨|께서|이|가|은|는)$", "", n) for n in out)
        if len(name) >= 2 and not ASKING.match(name)
    }


def owners_unsupported(c, eid, evidence_ids, text):
    """A person the text puts in charge whom no cited own sentence puts in charge. Being named in another role (a
    reviewer, say) in the same sentence does not make someone the one in charge."""
    named = set()
    for i in evidence_ids:
        rows = c.q("SELECT data FROM evidence WHERE event=? AND id=?", eid, i)
        item = copied(c, i) or {}
        if rows and not item.get("quoted"):
            for s, q in sentences(json.loads(rows[0][0])["excerpt"]):
                if not q:
                    named |= owners(s)
    return [("person", n) for n in sorted(owners(text) - named)]


def unread_newer(c, e, pairs, as_of):
    """Records of this thread, newer than the cited sentence a stated date, amount or time comes from, whose own words
    state another value of that kind about the same subject. pairs are (facts, sentence, evidence_id); a claim
    passes its value's facts and its quote. What was built on the older value is held until they are read."""
    out = set()
    for said, quote, ev in pairs:
        sorts = {f[0] for f in said}
        item = copied(c, ev) or {}
        since = item.get("at") or ""
        if not sorts or not since or not subject(str(quote)) - SORT_WORDS:
            continue
        for kind in ("thread", "attachment"):
            for eid, data, source, text in candidates(c, e, kind, as_of):
                if (data.get("ts") or "") <= since:
                    continue
                for _, _, line, quoted in lines(text):
                    other = {f for f in facts(line) if f[0] in sorts} - said
                    if other and not quoted and same_work(str(quote), line):
                        out.add(eid)
    return sorted(out)


def claim_pairs(kept):
    return [
        (facts(str(x.get("value") or "")), x.get("quote"), x.get("evidence_id"))
        for x in kept
        if x.get("polarity") != "negative" and not x.get("superseded_by")
    ]
