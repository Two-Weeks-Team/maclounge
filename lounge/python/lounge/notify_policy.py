"""Each person's notification rule (notification plan H): when to tell them, how often, and what always gets through.

A rule is versioned per person in the ledger's store_items (ns "notify_policy"): saving names the version it was
edited from, so a second device editing the same version at the same time is refused, and restoring writes the old
rule again as a new version. A rule decides each event by the person's own clock:
  - an important promise (a customer commitment, or a deadline within a day) is told at once when the rule keeps the
    exception, whatever the hour or count;
  - otherwise nothing is told in the quiet hours (it waits for their end), more than max_per_day a local day, or
    closer than min_gap_minutes to the last one told: those wait for the next digest.
preview() reads past events and their labels only and shows the current and the proposed rule side by side. A proposal
changes nothing until it is approved against the version it was made from; a rejected one is never applied, and
proposing again shows the rejections. Nothing here sends anything.
"""

import json
import re
from datetime import datetime, time, timedelta, timezone
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from cottage.core import canonical, require, sha, stamp, uid
from cottage.revisions import COURTESY, META, OWNER, norm

NS, LOG, PROPOSALS, LABELS = (
    "notify_policy",
    "notify_log",
    "notify_proposals",
    "notify_label",
)
DEFAULT = dict(
    timezone="Asia/Seoul",
    quiet=["22:00", "08:00"],
    max_per_day=8,
    min_gap_minutes=0,
    digest_at="09:00",
    important_override=True,
)
FIELDS = set(DEFAULT)


class Stale(ValueError):
    code = "stale"


class Unsafe(ValueError):
    """The rule would tell an important promise after its deadline: it is not saved, however it is asked for."""

    code = "important_lost"


def clock(value):
    require(isinstance(value, str), "time")
    h, _, m = value.partition(":")
    require(h.isdigit() and m.isdigit() and int(h) < 24 and int(m) < 60, "time")
    return time(int(h), int(m))


def whole(value):
    return isinstance(value, int) and not isinstance(value, bool) and value >= 0


def check(policy):
    """The rule as stored, or ValueError naming the first field that is not one."""
    require(isinstance(policy, dict) and set(policy) <= FIELDS, "fields")
    p = dict(DEFAULT, **policy)
    try:
        ZoneInfo(p["timezone"])
    except (ZoneInfoNotFoundError, ValueError, TypeError):
        raise ValueError("timezone")
    require(isinstance(p["quiet"], list) and len(p["quiet"]) == 2, "quiet")
    for t in p["quiet"] + [p["digest_at"]]:
        clock(t)
    require(whole(p["max_per_day"]) and whole(p["min_gap_minutes"]), "count")
    require(isinstance(p["important_override"], bool), "important_override")
    return p


def person_key(person):
    require(
        isinstance(person, str) and 0 < len(person) <= 64 and ":" not in person,
        "person",
    )
    return person


def versions(c, person):
    rows = c.q(
        "SELECT data FROM store_items WHERE ns=? AND key LIKE ? ORDER BY key",
        NS,
        person_key(person) + ":%",
    )
    return [json.loads(d) for (d,) in rows]


def current(c, person):
    """The person's rule now: the newest saved version, or the default as version 0."""
    rows = versions(c, person)
    if rows:
        return rows[-1]
    return dict(
        person=person, version=0, policy=check({}), hash=sha(canonical(check({})))
    )


def save(c, person, policy, base_version, author="user", reason="", proposal_id=None):
    """A new version made from base_version. Refused (Stale) when another save came first."""
    p = check(policy)
    with c.tx():
        now = current(c, person)
        if base_version != now["version"]:
            raise Stale("stale")
        # Saving, restoring and approving are held to the same protection: no important promise pushed past its due.
        if preview(c, person, p)["important_lost"]:
            raise Unsafe("important_lost")
        row = dict(
            person=person,
            version=now["version"] + 1,
            parent=now["version"],
            policy=p,
            hash=sha(canonical(p)),
            author=author,
            reason=reason,
            proposal_id=proposal_id,
            created_at=stamp(),
        )
        c.q(
            "INSERT INTO store_items(ns,key,data) VALUES(?,?,?)",
            NS,
            f"{person}:{row['version']:06d}",
            canonical(row),
        )
        return row


def restore(c, person, to_version, base_version):
    """The rule of to_version again, as a new version; the same events then get the same outcomes."""
    old = next((v for v in versions(c, person) if v["version"] == to_version), None)
    if to_version == 0:
        old = dict(policy=check({}))
    require(old is not None, "version")
    return save(c, person, old["policy"], base_version, reason=f"restore {to_version}")


def when(ts):
    return datetime.fromisoformat(ts.replace("Z", "+00:00")).astimezone(timezone.utc)


def important(e):
    """A customer promise, or a deadline within a day of the event."""
    from .graph.compile import commitment

    p = e.get("payload") or {}
    if p.get("important") is True or commitment(p) == "customer":
        return True
    due = p.get("due_at")
    if isinstance(due, str):
        try:
            return when(due) - when(e["ts"]) <= timedelta(days=1)
        except ValueError:
            return False
    return False


def due_of(e):
    due = (e.get("payload") or {}).get("due_at")
    try:
        return when(due) if isinstance(due, str) else None
    except ValueError:
        return None


def quiet_end(policy, at):
    """When the quiet hours holding at (a local time) end, or None when it is not quiet."""
    start, end = (clock(t) for t in policy["quiet"])
    t = at.timetz().replace(tzinfo=None)
    inside = (start <= t or t < end) if start > end else (start <= t < end)
    if not inside or start == end:
        return None
    day = at.date() if t < end else at.date() + timedelta(days=1)
    return datetime.combine(day, end, at.tzinfo)


def next_digest(p, at):
    """The first digest time after at, by the person's clock, moved to the end of the quiet hours when it falls in them."""
    nxt = datetime.combine(at.date(), clock(p["digest_at"]), at.tzinfo)
    if nxt <= at:
        nxt += timedelta(days=1)
    return quiet_end(p, nxt) or nxt


def one(p, e, told_on, last):
    """How rule p tells event e, given how many were told on each local day and the last one told."""
    zone = ZoneInfo(p["timezone"])
    at = when(e["ts"]).astimezone(zone)
    if important(e) and p["important_override"]:
        kind, notify = "tell", at
    elif (end := quiet_end(p, at)) is not None:
        kind, notify = "wait", end
    elif told_on.get(at.date().isoformat(), 0) >= p["max_per_day"] or (
        last is not None
        and at - last.astimezone(zone) < timedelta(minutes=p["min_gap_minutes"])
    ):
        kind, notify = "digest", next_digest(p, at)
    else:
        kind, notify = "tell", at
    return dict(
        event_id=e["id"],
        outcome=kind,
        notify_at=notify.astimezone(timezone.utc).isoformat().replace("+00:00", "Z"),
        local_day=at.date().isoformat(),
        important=important(e),
    )


def outcomes(policy, events):
    """How a rule tells each event, in time order: tell (now), wait (quiet hours, told at their end) or digest (the next
    digest). Pure: the same rule and events give the same outcomes."""
    p = check(policy)
    told_on, last, out = {}, None, []
    for e in sorted(events, key=lambda x: (x["ts"], x["id"])):
        row = one(p, e, told_on, last)
        if row["outcome"] == "tell":
            told_on[row["local_day"]] = told_on.get(row["local_day"], 0) + 1
            last = when(row["notify_at"])
        out.append(row)
    return out


def ratio(n, d):
    """A share, or None (unmeasured) when nothing was there to count."""
    return None if d == 0 else round(n / d, 4)


def metrics(rows, events, labels):
    """Interventions and their daily mean, fatigue and unnecessary shares of the judged interventions, and important
    promises told after their deadline. Unlabeled events count toward nothing judged; a zero denominator is None."""
    by = {e["id"]: e for e in events}
    told = [r for r in rows if r["outcome"] == "tell"]
    days = {r["local_day"] for r in rows}
    judged = [r for r in told if r["event_id"] in labels]
    needed = [r for r in rows if r["important"]]
    late = [
        r
        for r in needed
        if (due := due_of(by[r["event_id"]])) is not None and when(r["notify_at"]) > due
    ]
    return dict(
        interventions=len(told),
        per_day=ratio(len(told), len(days)),
        fatigue=ratio(
            sum(labels[r["event_id"]] == "fatigue" for r in judged), len(judged)
        ),
        missed_before_due=ratio(
            len(late), len([r for r in needed if due_of(by[r["event_id"]])])
        ),
        unnecessary=ratio(
            sum(labels[r["event_id"]] == "unnecessary" for r in judged), len(judged)
        ),
        judged=len(judged),
        days=len(days),
    )


def history(c, person, days=14):
    """Past events and this person's labels on them, read only."""
    events = c.data(
        "SELECT data FROM events WHERE json_extract(data,'$.ts')>=? ORDER BY rowid",
        stamp(days=-days),
    )
    labels = {
        s["event_id"]: s["detail"]["label"]
        for s in c.signals_since(stamp(days=-days - 1))
        if s.get("kind") == LABELS and (s.get("detail") or {}).get("person") == person
    }
    return events, labels


def label(c, person, event_id, value):
    """A person's judgment of one notification: needed, unnecessary or fatigue."""
    require(value in ("needed", "unnecessary", "fatigue"), "label")
    return c.record_signal(
        dict(kind=LABELS, event_id=event_id, detail=dict(person=person, label=value))
    )


def preview(c, person, proposed, days=14):
    """The current and the proposed rule on the same past events, side by side: what changes for which event, both
    measures (expected: computed on past events, not observed), and what would be lost. Reads only."""
    now = current(c, person)
    after = check(proposed)
    events, labels = history(c, person, days)
    before_rows, after_rows = outcomes(now["policy"], events), outcomes(after, events)
    changed = [
        dict(event_id=a["event_id"], before=a["outcome"], after=b["outcome"])
        for a, b in zip(before_rows, after_rows)
        if (a["outcome"], a["notify_at"]) != (b["outcome"], b["notify_at"])
    ]
    by = {e["id"]: e for e in events}
    lost = [
        b["event_id"]
        for a, b in zip(before_rows, after_rows)
        if a["important"]
        and (due := due_of(by[a["event_id"]])) is not None
        and when(a["notify_at"]) <= due < when(b["notify_at"])
    ]
    return dict(
        person=person,
        base_version=now["version"],
        kind="expected",
        events=len(events),
        changed=changed,
        important_lost=lost,
        before=metrics(before_rows, events, labels),
        after=metrics(after_rows, events, labels),
        rejected_before=[
            dict(id=p["id"], reason=p.get("reason", ""))
            for p in proposals(c, person)
            if p["status"] == "rejected"
        ],
    )


def proposals(c, person=None):
    rows = [
        json.loads(d)
        for (d,) in c.q(
            "SELECT data FROM store_items WHERE ns=? ORDER BY rowid", PROPOSALS
        )
    ]
    return [p for p in rows if person in (None, p["person"])]


def put_proposal(c, p):
    c.q(
        "INSERT OR REPLACE INTO store_items(ns,key,data) VALUES(?,?,?)",
        PROPOSALS,
        p["id"],
        canonical(p),
    )
    return p


def propose(c, person, policy, reason=""):
    """A pending change with its preview; nothing applies until it is approved."""
    view = preview(c, person, policy)
    return put_proposal(
        c,
        dict(
            id=uid(),
            person=person,
            policy=check(policy),
            base_version=view["base_version"],
            preview=view,
            reason=reason,
            status="pending",
            created_at=stamp(),
        ),
    )


def decide(c, proposal_id, decision, reason=""):
    """Approve against the version the proposal was made from, or reject. A proposal that would leave an important
    promise told after its deadline is blocked; a stale one is refused, marked stale and never applied."""
    require(decision in ("approve", "reject"), "decision")
    stale = None
    with c.tx():
        p = next((x for x in proposals(c) if x["id"] == proposal_id), None)
        require(p is not None and p["status"] == "pending", "settled")
        if decision == "reject":
            p.update(
                status="rejected",
                reason=reason or p.get("reason", ""),
                decided_at=stamp(),
            )
            return put_proposal(c, p)
        view = preview(c, p["person"], p["policy"])
        if view["important_lost"]:
            p.update(
                status="blocked",
                decided_at=stamp(),
                important_lost=view["important_lost"],
            )
            return put_proposal(c, p)
        if p["base_version"] != view["base_version"]:
            # Another save came first: this proposal was made from a rule that is no longer the current one.
            p.update(status="stale", decided_at=stamp())
            stale = put_proposal(c, p)
        else:
            v = save(
                c, p["person"], p["policy"], p["base_version"], "ai", reason, p["id"]
            )
            p.update(status="approved", decided_at=stamp(), version=v["version"])
            return put_proposal(c, p)
    raise Stale("stale", stale["id"])


def logged(c, person):
    return [
        json.loads(d)
        for (d,) in c.q(
            "SELECT data FROM store_items WHERE ns=? AND key LIKE ? ORDER BY rowid",
            LOG,
            person + ":%",
        )
    ]


def apply(c, person, event):
    """How the person's rule now tells one arriving event, recorded so what happens after a change can be observed.
    An event already decided for this person is not decided again: the first record stands (duplicate), whichever
    version made it. The day's count and the gap are the person's, across every version: saving the same rule again
    does not give the day a new allowance."""
    rule = current(c, person)
    rows = logged(c, person)
    earlier = next((r for r in rows if r["event_id"] == event["id"]), None)
    if earlier:
        return dict(earlier, duplicate=True)
    told = [r for r in rows if r["outcome"] == "tell"]
    told_on = {}
    for r in told:
        told_on[r["local_day"]] = told_on.get(r["local_day"], 0) + 1
    last = max((when(r["notify_at"]) for r in told), default=None)
    row = dict(
        one(rule["policy"], event, told_on, last),
        person=person,
        version=rule["version"],
        at=stamp(),
    )
    c.q(
        "INSERT INTO store_items(ns,key,data) VALUES(?,?,?)",
        LOG,
        f"{person}:{rule['version']:06d}:{event['id']}",
        canonical(row),
    )
    return row


def observed(c, person, version):
    """The measures of what one version actually decided (kind observed), from the events it decided."""
    rows = [r for r in logged(c, person) if r["version"] == version]
    events = [c.get("events", r["event_id"]) for r in rows]
    _, labels = history(c, person, 3650)
    return dict(kind="observed", version=version, **metrics(rows, events, labels))


# Delivery: a card for the person who owns this Mac goes out when their rule says, not before. Without a saved rule
# nothing changes: every card goes out at once, as it always has.
OUTBOX = "notify_outbox"


def owner():
    import os

    return os.environ.get("LOUNGE_PERSON") or "나"


def send(c, e, frames):
    for kind, body in frames:
        c.enqueue_bridge(kind, body, e["id"])


def told_state(c, person, skip=None):
    """What the person was already told: how many on each local day and the last time, across every version."""
    told = [
        r for r in logged(c, person) if r["outcome"] == "tell" and r["event_id"] != skip
    ]
    told_on = {}
    for r in told:
        told_on[r["local_day"]] = told_on.get(r["local_day"], 0) + 1
    return told_on, max((when(r["notify_at"]) for r in told), default=None)


def put_item(c, item):
    c.q(
        "INSERT OR REPLACE INTO store_items(ns,key,data) VALUES(?,?,?)",
        OUTBOX,
        item["event_id"] + ":" + item["verdict_id"],
        canonical(item),
    )
    return item


def deliver(c, e, verdict, frames):
    """Send a card now, or keep it until the owner's rule says. An urgent event or a direct question goes at once. A
    verdict already sent or kept is never sent again; a newer verdict on the same event replaces a kept one and keeps
    its time. Returns how it went: now, kept (with when), or duplicate."""
    person = owner()
    mine = [x for x in outbox(c) if x["event_id"] == e["id"]]
    if any(x["verdict_id"] == verdict["id"] for x in mine):
        return dict(delivery="duplicate")
    for x in mine:
        if x["status"] == "kept":
            put_item(c, dict(x, status="replaced", at=stamp()))
    item = dict(
        event_id=e["id"], verdict_id=verdict["id"], person=person, frames=frames
    )
    direct = bool(e.get("urgent")) or (e.get("payload") or {}).get("direct") is True
    if direct or not versions(c, person):
        send(c, e, frames)
        put_item(
            c,
            dict(item, status="sent", sent_at=stamp(), notify_at=stamp(), version=None),
        )
        return dict(delivery="now")
    row = apply(c, person, e)
    item.update(
        version=row["version"], notify_at=row["notify_at"], outcome=row["outcome"]
    )
    if row["outcome"] == "tell" and when(row["notify_at"]) <= when(stamp()):
        send(c, e, frames)
        put_item(c, dict(item, status="sent", sent_at=stamp()))
        return dict(delivery="now", notify_at=row["notify_at"])
    put_item(c, dict(item, status="kept"))
    return dict(delivery="kept", notify_at=row["notify_at"])


def outbox(c):
    return [
        json.loads(d)
        for (d,) in c.q(
            "SELECT data FROM store_items WHERE ns=? ORDER BY rowid", OUTBOX
        )
    ]


def current_items(c):
    """Kept cards still standing: the event's latest verdict is theirs and still asks or acts; the rest are withdrawn."""
    out = []
    for item in outbox(c):
        if item["status"] != "kept":
            continue
        e = c.get("events", item["event_id"])
        verdicts = c.trace(item["event_id"])["verdicts"] if e else []
        latest = verdicts[-1] if verdicts else None
        if (
            not latest
            or latest["id"] != item["verdict_id"]
            or latest["decision"] not in ("ask", "act")
        ):
            put_item(c, dict(item, status="withdrawn", at=stamp()))
            continue
        out.append((item, e))
    return out


def entry(item):
    """One kept card as a line of a digest: its verdict, question, evidence and drafts, so each keeps its own path."""
    body = dict(item["frames"][0][1])
    return {
        k: body.get(k)
        for k in ("verdict_id", "decision", "title", "question", "evidence", "drafts")
    }


def due(c, now=None):
    """Kept cards whose time has come, timed again first when the rule changed (with what was already told today)."""
    now = now or stamp()
    out = []
    for item, e in current_items(c):
        rule = current(c, item["person"])
        if rule["version"] != item["version"]:
            # The rule changed (a new time zone, other quiet hours, the same rule saved again): the event is timed
            # again by it, counting what was already told today, so a resave does not free a new allowance.
            told_on, last = told_state(c, item["person"], skip=item["event_id"])
            fresh = one(rule["policy"], e, told_on, last)
            item = put_item(
                c,
                dict(
                    item,
                    version=rule["version"],
                    notify_at=fresh["notify_at"],
                    outcome=fresh["outcome"],
                ),
            )
        if when(item["notify_at"]) <= when(now):
            out.append((item, e))
    return out


def mark_sent(c, items, now, digest=None):
    for item, _ in items:
        put_item(c, dict(item, status="sent", sent_at=now, digest=digest))


def release(c, now=None, focused=False):
    """Kept cards whose time has come go out, once: one alone as its own card, several due together as one digest
    card (each with its own verdict, evidence and drafts) and one cat visit. While the owner is focused nothing kept
    goes out; the focus summary takes what fell due (see take_due). Survives a restart: everything is in the ledger."""
    now = now or stamp()
    if focused:
        return []
    ready = due(c, now)
    if not ready:
        return []
    if len(ready) == 1:
        item, e = ready[0]
        send(c, e, [tuple(f) for f in item["frames"]])
        mark_sent(c, ready, now)
        return ready
    first = ready[0][1]
    key = "digest-" + sha(canonical([i["verdict_id"] for i, _ in ready]))[:16]
    items = [entry(i) for i, _ in ready]
    c.enqueue_bridge(
        "card",
        dict(
            id=key,
            title=f"Pending items to review: {len(items)}",
            one_line=" · ".join(str(x["title"]) for x in items),
            items=items,
        ),
        first["id"],
    )
    c.enqueue_bridge("cat_state", dict(state="bring", key=key), first["id"])
    mark_sent(c, ready, now, key)
    return ready


def take_due(c, now=None):
    """What fell due while the owner was focused, for the one card that ends the focus; marked sent with it."""
    now = now or stamp()
    ready = due(c, now)
    mark_sent(c, ready, now, "focus")
    return [entry(i) for i, _ in ready]


def feedback_hint(c, person, event):
    """Use explicit feedback on distinct public posts, never clicks or private records."""
    from .retrieval import WORD

    if event["source"] != "feed" or event["kind"] != "posting":
        return ""

    def words(item):
        payload = item.get("payload") or {}
        text = payload.get("text") or payload.get("body") or item.get("subject")
        if not isinstance(text, str):
            return frozenset()
        return frozenset(
            w
            for w in WORD.findall(text[:20000].casefold())
            if not w.isdecimal()
            and w
            not in {"to", "the", "and", "of", "for", "please", "주세요", "안내", "대한"}
        )

    topic = words(event)
    if len(topic) < 2:
        return ""
    account = (event.get("payload") or {}).get("source_account")
    if account is not None and not isinstance(account, str):
        return ""
    rows = c.q(
        "SELECT e.data,json_extract(s.data,'$.detail.label') FROM signals s JOIN events e ON e.id=s.event"
        " WHERE json_extract(s.data,'$.kind')=? AND json_extract(s.data,'$.detail.person')=?"
        " AND json_extract(s.data,'$.at')>=? AND json_extract(e.data,'$.source')='feed'"
        " AND json_extract(e.data,'$.kind')='posting' AND json_extract(e.data,'$.payload.source_account') IS ?"
        " AND e.id<>? ORDER BY s.rowid DESC LIMIT 200",
        LABELS,
        person,
        stamp(days=-14),
        account,
        event["id"],
    )
    votes = {}
    for data, value in rows:
        old = words(json.loads(data))
        if len(old & topic) >= 2:
            votes.setdefault(old, value)
    labels = {v for v in votes.values() if v in ("unnecessary", "needed")}
    if len(labels) != 1 or sum(v in labels for v in votes.values()) < 2:
        return ""
    return (
        "Recent feedback on similar public posts: "
        + labels.pop()
        + ". This is a weak preference, not evidence. Respect explicit goals and check the current facts independently."
        + " Use it only when the post leaves unclear whether it asks for the goal's own work."
        + " Help that is only indirect never makes a post relevant."
    )


# Suggestions (ML06.1): one card for a promise still open in the ledger, from sources the room allowed. A suggestion
# never asks for approval, never changes the person's own rule and never runs anything.
SUGGESTIONS = "team_suggestions"
THANKS = re.compile(r"감사|고마|고맙|thank", re.I)
DEADLINE = re.compile(r"마감|기한|납기|까지|\b(?:due|deadline)\b", re.I)


def just_thanks(text):
    # “감사 보고서” (audit report) and requests that start with thanks are not greetings.
    clauses = [s.strip() for s in re.split(r"[.!。~\n]+", text) if s.strip()]
    return bool(THANKS.search(text)) and all(
        words in ("감사", "고마워") or COURTESY.fullmatch(words) for words in clauses
    )


def promise_facts(event):
    """Compare delivery terms, not how important a personal alert would be."""
    from .graph.compile import DELIVER

    def terms(value):
        if not isinstance(value, str):
            return []
        # A due date can be separate from the delivery clause. Ignore adjacent room notes.
        return [
            norm(clause)
            for clause in re.split(r"\.(?=\s|$)|[!。\n]+", value)
            if DELIVER.search(clause) or DEADLINE.search(clause)
        ]

    facts = {}
    for key, value in (event.get("payload") or {}).items():
        if key in META:
            continue
        if key in ("due_at", "deadline", "recipient", "recipients", "attendees", "deliverable"):
            facts[key] = norm(value)
        elif clauses := terms(value):
            facts[key] = clauses
    return terms(event.get("subject")), facts


# A mention, question or negation is insufficient evidence of completion.
DONE = re.compile(
    r"(?:(?:고객(?:에게)?\s+전달\s+)?완료(?:했습니다|됐습니다|되었습니다|했어요)?|끝냈(?:습니다|어요)|처리했(?:습니다|어요)"
    r"|(?:(?:it(?: is|'s)|the (?:promised )?(?:task|report) is|I(?: have|'ve)) )?(?:done|finished))[.!]*",
    re.I,
)
LATER = re.compile(r"나중에|미루|미뤄|later|postpone", re.I)


def attention(c, person, evidence, rules, focused=False):
    """How one piece of current evidence reaches the person: silent, ask, hold or propose.

    rules are the room's confirmed rules (confirmed, version, sources). Unconfirmed rules ask first; a source their list does
    not name or the ledger does not hold for this evidence, a commitment the ledger settled or replaced, thanks and done stay silent; later and focus hold. A
    proposed change to the person's own rule asks for their consent and saves nothing. Otherwise the latest revision
    is suggested once, as one card; an important correction is suggested once again. Nothing else is written."""
    from .graph.compile import commitment
    from .graph.goals import card_once, unresolved

    p = evidence.get("payload") or {}
    rows = c.q(
        "SELECT object_key FROM revisions WHERE owner=? AND event_id=?",
        OWNER,
        evidence.get("id"),
    )
    key = rows[0][0] if rows else None

    def out(decision, reason):
        return dict(decision=decision, reason=reason, object_key=key)

    if not isinstance(rules, dict) or rules.get("confirmed") is not True:
        return out("ask", "room_rules")
    # The source is the ledger's, not the caller's: the event this evidence names must be saved with the same source,
    # and the room's list must name it exactly. A list given in some other form allows nothing.
    sources = rules.get("sources")
    eid = evidence.get("id")
    found = c.data("SELECT data FROM events WHERE id=?", eid) if isinstance(eid, str) else []
    saved = found[0] if found else None
    if (
        not isinstance(sources, (list, tuple))
        or not all(isinstance(s, str) for s in sources)
        or not isinstance(saved, dict)
        or saved.get("source") != evidence.get("source")
        or saved.get("source") not in sources
    ):
        return out("silent", "not_allowed")
    # What is shown, how important it is and whether it is thanks, done or later come from the saved event. A quiet
    # word or a proposed rule change that came with this evidence is kept as well: it can only hold or ask.
    stored = saved.get("payload") if isinstance(saved.get("payload"), dict) else {}
    given = p if isinstance(p, dict) else {}
    if "notify_policy" in stored or "notify_policy" in given:
        return out("ask", "consent")
    if key is None or commitment(stored) != "customer":
        return out("silent", "no_commitment")
    head = unresolved(c, key)
    if head is None:
        return out("silent", "settled")
    if head["event_id"] != evidence["id"]:
        return out("silent", "superseded")
    said = [x["text"] for x in (stored, given) if isinstance(x.get("text"), str)]
    if any(just_thanks(t) for t in said):
        return out("silent", "thanks")
    if any(DONE.fullmatch(t.strip()) for t in said):
        return out("silent", "done")
    if any(LATER.search(t) for t in said):
        return out("hold", "later")
    if focused:
        return out("hold", "focus")
    slot = f"{person_key(person)}:{key}"
    with c.tx():
        # The earlier read keeps silent calls off the write lock. The CLI and
        # daemon may have committed a change before this BEGIN IMMEDIATE.
        head = unresolved(c, key)
        if head is None:
            return out("silent", "settled")
        if head["event_id"] != eid:
            return out("silent", "superseded")
        rows = c.q(
            "SELECT data FROM store_items WHERE ns=? AND key=?", SUGGESTIONS, slot
        )
        told = json.loads(rows[0][0]) if rows else None
        if told and told["revision"] == head["revision"]:
            return out("silent", "duplicate")
        if told:
            prior = c.data("SELECT data FROM events WHERE id=?", told["event_id"])
            if not prior or promise_facts(prior[0]) == promise_facts(saved):
                return out("silent", "minor_revision")
        c.q(
            "INSERT OR REPLACE INTO store_items(ns,key,data) VALUES(?,?,?)",
            SUGGESTIONS,
            slot,
            canonical(
                dict(head, person=person, rules=rules.get("version"), at=stamp())
            ),
        )
        card_once(
            c,
            f"suggest-{sha(canonical([slot, eid]))[:16]}:{head['revision']}",
            saved["id"],
            decision="ask",
            title="Still open: " + str(saved.get("subject") or key)[:60],
            one_line=str(saved.get("subject") or "")[:100],
            question="This promise is still open in the ledger. Nothing runs until you ask.",
            evidence=[dict(label=saved["source"])],
        )
    return out("propose", "unresolved")


def suggest(c, event_id, *, person, rules, focused):
    """Suggest one event's open promise to the person on this Mac, through the bridge queue the Mac app reads.

    Every input is explicit: the room's confirmed rules, the person, whether they are focused now and the id of an
    event in this ledger. Only the saved event is read; nothing is assumed, turned on or trusted from elsewhere, and
    nothing runs. Nothing calls this on its own: there is no stored confirmed room rule to call it with."""
    person_key(person)
    require(isinstance(focused, bool), "focused")
    found = (
        c.data("SELECT data FROM events WHERE id=?", event_id)
        if isinstance(event_id, str)
        else []
    )
    if not found:
        return dict(decision="silent", reason="not_found", object_key=None)
    return attention(c, person, found[0], rules, focused=focused)
