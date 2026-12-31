import hashlib
import json
import os
import re
import sys
import threading
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
from pathlib import Path

from uuid6 import uuid7

from .history import History
from .persistence import Persistence
from .proposals import Proposals
from .store import open_current, prepare

try:
    from . import _core
except ImportError:
    _core = None
BACKEND = "rust" if _core and not os.getenv("LOUNGE_REF") else "ref"
HOME = Path(
    os.environ.get(
        "LOUNGE_HOME",
        Path.home()
        / (
            "Library/Application Support/Lounge"
            if sys.platform == "darwin"
            else ".lounge"
        ),
    )
)


def uid():
    return str(uuid7())


def stamp(t=None, **delta):
    return (
        ((t or datetime.now(timezone.utc)) + timedelta(**delta))
        .astimezone(timezone.utc)
        .isoformat(timespec="milliseconds")
        .replace("+00:00", "Z")
    )


def canonical(v):
    return json.dumps(
        v, ensure_ascii=False, separators=(",", ":"), sort_keys=True, allow_nan=False
    )


def sha(s):
    return hashlib.sha256(s.encode()).hexdigest()


def digest(r):
    return sha(canonical({k: r[k] for k in ("tool", "args", "evidence_ids")}))


def require(yes, msg="invalid"):
    if not yes:
        raise ValueError(msg)


RULES = dict(
    email_address=r"(?i)[\w.%+-]+@[\w.-]+\.[a-z]{2,}",
    token=r"(?i)(?:sk-|ghp_|xox)[\w./+=-]+",
    resident=r"\b\d{6}-\d{7}\b",
    card=r"\b(?:\d[ -]?){15}\d\b",
    secret=r"[A-Za-z0-9+/=_-]{32,}",
    phone=r"\+?\d[\d ().-]{7,}\d",
)


DATE = r"\d{4}(?:[-/]\d{1,2}[-/]\d{1,2}|\. ?\d{1,2}\. ?\d{1,2}\.?)"


def mask_keeping_dates(s, name):
    """Hide matches of a number rule but keep a calendar date it also covers, such as 2026-12-17."""
    count = 0

    def one(m):
        nonlocal count
        text = m.group(0)
        if re.fullmatch(DATE, text):
            return text
        head = re.match(rf"{DATE}\s+", text)
        if head:
            rest, n = mask_keeping_dates(text[head.end() :], name)
            count += n
            return head.group(0) + rest
        tail = re.search(rf"\s+{DATE}$", text)
        if tail:
            rest, n = mask_keeping_dates(text[: tail.start()], name)
            count += n
            return rest + tail.group(0)
        count += 1
        return f"[removed:{name}]"

    return re.sub(RULES[name], one, s), count


def scrub(s):
    if BACKEND == "rust":
        return _core.scrub(s)
    removed = []
    for name, pattern in RULES.items():
        if name in ("card", "phone"):
            s, n = mask_keeping_dates(s, name)
        else:
            s, n = re.subn(pattern, f"[removed:{name}]", s)
        if n:
            removed.append(name)
    return s, removed


def clean(v):
    if isinstance(v, str):
        return scrub(v)[0]
    if isinstance(v, dict):
        return {scrub(k)[0]: clean(x) for k, x in v.items()}
    if isinstance(v, list):
        return list(map(clean, v))
    return v


TABLES = "evidence verdicts drafts silence_receipts approval_requests approval_decisions receipts node_runs tools signals preferences".split()
ACTIONS = {
    "send_email": {"to", "subject", "body"},
    "create_event": {"title", "start", "end", "description"},
    "run_mac_action": {"kind", "target"},
    # A file the Mac listed, by its root, its path under it, its identity and its content. No command, no pattern.
    "storage_action": {"kind", "root", "path", "identity", "sha256"},
}
STORAGE_KINDS = ("inspect", "trash", "restore")


# What the lounge keeps beside its ledger: never a cleanup folder, never a cleanup file.
KEPT = {
    "AGENTS.md",
    "backups",
    "cottaged.sock",
    "drafts",
    "host-generation",
    "mock",
    "outbox",
    "runner.lock",
    "skills",
    "smtp.jsonl",
    "storage-roots.json",
    "token",
}


def kept_by_lounge(home, real):
    """Whether a real path is the lounge's own: its folder, a folder holding it, its ledger, settings or kept files."""
    if home is None:
        return False
    home = os.path.realpath(home)
    if real == home or home.startswith(real.rstrip(os.sep) + os.sep):
        return True
    if not real.startswith(home + os.sep):
        return False
    first = real[len(home) + 1 :].split(os.sep)[0]
    return first in KEPT or first.startswith(("lounge.db", ".storage-roots", "."))


def storage_roots(home=None):
    """Folders storage actions may touch, as real paths: those in LOUNGE_STORAGE_ROOTS and those the Mac allowed for
    this ledger (storage-roots.json beside it, written only from the Mac's own frame). None unless one is named.

    A whole disk, the ledger's folder, a folder holding it, and what the lounge keeps beside it are never allowed."""
    named = [
        r for r in os.environ.get("LOUNGE_STORAGE_ROOTS", "").split(os.pathsep) if r
    ]
    if home is not None:
        try:
            kept = json.loads((Path(home) / "storage-roots.json").read_text())
            named += [r for r in kept.get("roots", []) if isinstance(r, str)]
        except (OSError, ValueError, AttributeError):
            pass
    out = []
    for r in named:
        real = os.path.realpath(r)
        if (
            os.path.isabs(r)
            and real != "/"
            and os.path.isdir(real)
            and real not in out
            and not kept_by_lounge(home, real)
        ):
            out.append(real)
    return out


KST = timezone(timedelta(hours=9))  # Asia/Seoul, the rhythm zone. No daylight saving.
DATE_FORMS = [
    (r"(\d{4})\s*년\s*(\d{1,2})\s*월\s*(\d{1,2})\s*일", "ymd"),
    (r"(?<!\d)(\d{4})\s*[-./]\s*(\d{1,2})\s*[-./]\s*(\d{1,2})(?!\d)", "ymd"),
    (r"(?<!\d)(\d{1,2})\s*월\s*(\d{1,2})\s*일", "md"),
    (r"(?<![\d/.])(\d{1,2})/(\d{1,2})(?![\d/])", "md"),
    (
        r"(?<![\d월])(\d{1,2})\s*일(?!\s*(?:간|동안|째|차|이내|이상|이하|마다|만에|정도|쯤|가량|씩|(?:후|뒤|전|내)(?:에|로|까지|부터|는|엔)?(?![가-힣])))",
        "d",
    ),
]


def days(text):
    """Calendar dates a text names, as (year, month, day) with None for a part it leaves out.
    Relative words such as 내일 name none."""
    found = set()
    for pattern, parts in DATE_FORMS:
        for m in re.finditer(pattern, text):
            values = dict(zip(parts, map(int, m.groups())))
            if 1 <= values.get("m", 1) <= 12 and 1 <= values["d"] <= 31:
                found.add((values.get("y"), values.get("m"), values["d"]))
        # Each date is read once, by its fullest form.
        text = re.sub(pattern, lambda m: " " * len(m.group(0)), text)
    return found


def in_source(source, ref):
    """The full dates a source can mean, read on the day it arrived (KST). A date without a year is this
    year's, or next year's too once it has passed; a day without a month is this month's or the next."""
    out = set()
    for y, m, d in source:
        months = (
            [m]
            if m
            else [ref.month, ref.month % 12 + 1]
            if d < ref.day
            else [ref.month]
        )
        for month in months:
            if y:
                out.add((y, month, d))
                continue
            years = [ref.year]
            if (month, d) < (ref.month, ref.day) or (not m and month < ref.month):
                years.append(ref.year + 1)
            out |= {(year, month, d) for year in years}
    return out


def named_in(dates, source, ref):
    """Every date a draft names must be one its sources name. A part the draft leaves out matches any."""
    known = in_source(source, ref)
    return all(
        any(
            d == kd and (m is None or m == km) and (y is None or y == ky)
            for ky, km, kd in known
        )
        for y, m, d in dates
    )


def grounded(event, excerpts, tool, args, home=None):
    """An action may only use the recipient and the dates its own sources name."""
    p = event["payload"]
    if tool == "storage_action":
        # Only a path the Mac listed for this event, with what may be done to it. Roots, identities and hashes are
        # removed from what an event keeps (they read as private), so the file itself is read now: it must be the one
        # named, and it is read again right before anything moves.
        found = [
            x
            for x in p.get("candidates", [])
            if isinstance(x, dict) and x.get("path") == args["path"]
        ]
        require(
            found
            and args["kind"] in found[0].get("kinds", ["inspect"])
            and args["root"] in storage_roots(home),
            "candidate",
        )
        if args["kind"] != "restore":
            from lounge.storage_actions import Refused, check

            try:
                fd = check(args, home)[0]
            except Refused:
                raise ValueError("candidate") from None
            os.close(fd)
        return
    source = days(" ".join(excerpts))
    ref = datetime.fromisoformat(event["ts"]).astimezone(KST)
    if tool == "send_email":
        people = set(p.get("attendees", [])) | {p.get("from"), p.get("reply_to")}
        require(args["to"] in people, "recipient")
        require(
            named_in(days(args["subject"] + " " + args["body"]), source, ref), "date"
        )
    if tool == "create_event":
        start = datetime.fromisoformat(args["start"]).astimezone(KST)
        named = days(args["title"] + " " + args["description"]) | {
            (start.year, start.month, start.day)
        }
        require(named_in(named, source, ref), "date")


def check_args(tool, args):
    require(
        tool in ACTIONS
        and set(args) == ACTIONS[tool]
        and all(isinstance(v, str) for v in args.values()),
        "arguments",
    )
    if tool == "send_email":
        require(
            re.fullmatch(r"[^@\s,;<>]+@[^@\s,;<>]+", args["to"])
            and not re.search(r"[\r\n]", args["subject"]),
            "address",
        )
    if tool == "create_event":
        start, end = map(datetime.fromisoformat, (args["start"], args["end"]))
        require(start.tzinfo and end.tzinfo and end > start, "time")
    if tool == "storage_action":
        parts = args["path"].split("/")
        require(
            args["kind"] in STORAGE_KINDS
            and os.path.isabs(args["root"])
            and os.path.realpath(args["root"]) == args["root"]
            and all(p not in ("", ".", "..") for p in parts)
            and not re.search(r"[\x00-\x1f]", args["path"])
            and re.fullmatch(r"\d+:\d+:\d+:\d+", args["identity"])
            and re.fullmatch(r"[a-f0-9]{64}", args["sha256"]),
            "storage",
        )
    if tool == "run_mac_action":
        require(args["kind"] in ("open_url", "reveal_file", "open_draft"))
        if args["kind"] == "open_url":
            require(args["target"].startswith("https://"))
        else:
            require(
                Path(args["target"])
                .resolve()
                .is_relative_to((HOME / "drafts").resolve())
            )


class Core(History, Persistence, Proposals):
    def __init__(self, path, backend=BACKEND):
        """path names the store, such as <home>/lounge.db. Its ledger file is <home>/v2/lounge.db."""
        self.path = Path(path)
        self.home = self.path.parent
        self.backend = backend
        self.lock = threading.RLock()
        self.depth = 0
        self.home.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.file = prepare(self.path)
        if backend == "rust":
            self.db = _core.Database(str(self.file))
        else:
            self.db = open_current(self.file)

    def q(self, sql, *args):
        with self.lock:
            if self.backend == "rust":
                return json.loads(self.db.query(sql, canonical(args)))
            return self.db.execute(sql, args).fetchall()

    @contextmanager
    def tx(self):
        with self.lock:
            outer = self.depth == 0
            if outer:
                self.q("BEGIN IMMEDIATE")
            marker = f"nested_{self.depth}"
            if not outer:
                self.q("SAVEPOINT " + marker)
            self.depth += 1
            try:
                yield
                if outer:
                    self.q("COMMIT")
                else:
                    self.q("RELEASE " + marker)
            except BaseException:
                if outer:
                    self.q("ROLLBACK")
                else:
                    self.q("ROLLBACK TO " + marker)
                    self.q("RELEASE " + marker)
                raise
            finally:
                self.depth -= 1

    def data(self, sql, *args):
        return [json.loads(r[0]) for r in self.q(sql, *args)]

    def get(self, table, id):
        require(table in TABLES + ["events", "graph_proposals"])
        rows = self.data(f"SELECT data FROM {table} WHERE id=?", id)
        require(rows, f"missing {table}")
        return rows[0]

    def add(self, table, event, fields, id=None):
        require(table in TABLES)
        obj = {**fields, "id": id or uid()}
        self.q(
            f"INSERT INTO {table}(id,event,data) VALUES(?,?,?)",
            obj["id"],
            event,
            canonical(obj),
        )
        return obj

    def trace(self, event):
        return {
            "event": self.get("events", event),
            "bridge": [
                dict(type=k, body=json.loads(b))
                for k, b in self.q(
                    "SELECT kind,body_json FROM bridge_queue WHERE event=? AND kind IN ('card','cat_state','receipt') ORDER BY seq",
                    event,
                )
            ],
            **{
                t: self.data(
                    f"SELECT data FROM {t} WHERE event=? ORDER BY rowid", event
                )
                for t in TABLES
            },
        }

    def native(self, op, row):
        with self.lock:
            return json.loads(self.db.ledger(op, canonical(row)))

    def ingest(self, new):
        e = dict(
            id=uid(),
            ts=stamp(datetime.fromisoformat(new["ts"])) if new.get("ts") else stamp(),
            source=new["source"],
            kind=new["kind"],
            subject=new["subject"],
            url=new.get("url"),
            payload=new.get("payload", {}),
        )
        if e["source"] in ("mac", "mac_ax"):
            e.update(clean({k: e[k] for k in ("subject", "url", "payload")}))
        from . import revisions

        e["identity"] = i = revisions.identity(e)
        with self.tx():
            i["legacy"] = revisions.legacy(self, e, i)
            if self.backend == "rust":
                result = self.native("ingest", e)
                return result["kind"], result["event"]
            return revisions.ingest(self, e)

    def next_pending_events(self, limit=10):
        return self.data(
            "SELECT data FROM events WHERE processed=0 ORDER BY rowid LIMIT ?", limit
        )

    def add_evidence(self, e):
        if self.backend == "rust":
            return self.native("add_evidence", e)
        text = e["excerpt"]
        excerpt, kinds = scrub(text)
        ref, extra = scrub(e["source_ref"])
        return self.add(
            "evidence",
            e["event_id"],
            dict(
                event_id=e["event_id"],
                source_ref=ref,
                revision=sha(text),
                fetched_at=stamp(),
                fresh_until=stamp(hours=1),
                excerpt=excerpt[:1000],
                discarded=sorted(set(kinds + extra)),
            ),
        )

    def verify(self, event, ids):
        require(
            ids
            and all(
                self.q("SELECT 1 FROM evidence WHERE event=? AND id=?", event, i)
                for i in ids
            ),
            "근거를 먼저 읽으세요",
        )

    def record_verdict(self, v):
        if self.backend == "rust":
            return self.native("record_verdict", v)
        with self.tx():
            self.verify(v["event_id"], v["evidence_ids"])
            require(v["decision"] in ("act", "ask", "hold", "silent"))
            if v["decision"] == "ask":
                require(v.get("question"))
            if v["decision"] == "hold":
                require(v.get("recheck_at"))
            obj = self.add("verdicts", v["event_id"], v)
            if obj["decision"] == "silent":
                self.record_silence(obj["id"])
            if obj["decision"] == "hold":
                self.q(
                    "INSERT INTO timers VALUES(?,?,?,?)",
                    obj["id"],
                    v["event_id"],
                    v["recheck_at"],
                    canonical(obj),
                )
            return obj

    def record_silence(self, id):
        v = self.get("verdicts", id)
        require(v["decision"] == "silent")
        return self.add(
            "silence_receipts",
            v["event_id"],
            dict(
                verdict_id=id,
                reason_code=v["reason_code"],
                evidence_ids=v["evidence_ids"],
            ),
        )

    def enqueue_bridge(self, kind, body, event=None):
        # The cat's state names its event, so the Mac can tell one task from the next.
        if kind == "cat_state" and event and "event" not in body:
            body = dict(body, event=event)
            # The meeting or mail subject the lounge cards already show, so a person can tell tasks apart.
            if body.get("state") in ("work", "wait"):
                rows = self.q(
                    "SELECT json_extract(data,'$.subject') FROM events WHERE id=?",
                    event,
                )
                if rows and rows[0][0]:
                    body["title"] = rows[0][0][:40]
        seq = self.q(
            "INSERT INTO bridge_queue(kind,body_json,created_at,event) VALUES(?,?,?,?) RETURNING seq",
            kind,
            canonical(body),
            stamp(),
            event,
        )[0][0]
        if kind == "receipt" and event:
            from . import revisions

            if body.get("state") in revisions.SETTLED:
                revisions.withdraw_suggestions(self, event)
            # An approved action keeps its task running until the receipt settles.
            running = body.get("state") in ("pending_undo", "executing")
            self.enqueue_bridge(
                "cat_state", dict(state="work" if running else "sleep"), event
            )
        return seq

    def next_bridge(self, after_seq=0, limit=100):
        return [
            dict(seq=s, type=k, body=json.loads(b))
            for s, k, b in self.q(
                "SELECT seq,kind,body_json FROM bridge_queue WHERE seq>? ORDER BY seq LIMIT ?",
                after_seq,
                limit,
            )
        ]

    def request_approval(self, r):
        v = self.get("verdicts", r["verdict_id"])
        event = v["event_id"]
        require(v["decision"] == "act")
        require(r["tool"] != "run_mac_action", "disabled connector")
        check_args(r["tool"], r["args"])
        self.ground(event, r["tool"], r["args"], r["evidence_ids"])
        if self.backend == "rust":
            return self.native("request_approval", r)
        self.verify(event, r["evidence_ids"])
        with self.tx():
            obj = self.add(
                "approval_requests",
                event,
                dict(
                    **r, digest=digest(r), summary=r["tool"], expires_at=stamp(hours=24)
                ),
            )
            self.enqueue_bridge(
                "approval_request", dict(obj, preview=obj["args"]), event
            )
            self.enqueue_bridge(
                "cat_state", dict(state="wait", verdict_id=v["id"]), event
            )
            return obj

    def ground(self, event, tool, args, evidence_ids):
        cited = [
            x["excerpt"]
            for x in self.trace(event)["evidence"]
            if x["id"] in evidence_ids
        ]
        grounded(self.get("events", event), cited, tool, args, self.home)

    def wait_decision(self, id):
        return next(
            iter(self.data("SELECT data FROM approval_decisions WHERE id=?", id)), None
        )

    def decide(self, d):
        from . import revisions

        with self.tx():
            id = d["request_id"]
            r = self.get("approval_requests", id)
            v = self.get("verdicts", r["verdict_id"])
            event = v["event_id"]
            kind = d["type"]
            if kind == "edit":
                check_args(r["tool"], d["edited_args"])
                self.ground(event, r["tool"], d["edited_args"], r["evidence_ids"])
            if self.backend == "rust":
                return self.native("decide", d)
            now = stamp()
            require(
                kind in ["approve", "reject", "edit"]
                and d["device"] in ["mac", "iphone", "cli"]
            )
            require(d["digest"] == r["digest"] == digest(r), "digest")
            require(not self.wait_decision(id), "settled")
            require(kind == "reject" or revisions.current(self, event), "revised")
            if r["expires_at"] <= now:
                require(kind == "reject", "expired")
            decision = dict(
                request_id=id,
                digest=r["digest"],
                type=kind,
                at=now,
                device=d["device"],
                message=scrub(d.get("message", ""))[0],
            )
            if kind != "approve" and not (
                kind == "reject" and decision["message"] == "expired"
            ):
                self.record_signal(
                    dict(
                        kind="edit" if kind == "edit" else "rejection",
                        ref_id=id,
                        event_id=event,
                        flow_id=v.get("flow_id"),
                        version=v.get("version"),
                        node_id=v.get("node_id"),
                        detail=dict(tool=r["tool"], hash=sha(canonical(d))),
                    )
                )
                if kind == "edit":
                    # The Mac's own actions and storage actions are approved as listed or refused, never rewritten.
                    require(r["tool"] not in ("run_mac_action", "storage_action"))
                    replacement = self.request_approval(
                        dict(
                            verdict_id=v["id"],
                            tool=r["tool"],
                            args=d["edited_args"],
                            evidence_ids=r["evidence_ids"],
                        )
                    )
                    decision.update(
                        replacement=replacement["id"], edited_args=d["edited_args"]
                    )
            self.q(
                "INSERT INTO approval_decisions VALUES(?,?,?)",
                id,
                event,
                canonical(decision),
            )
            self.enqueue_bridge("decided", dict(request_id=id), event)
            if kind == "reject":
                self.enqueue_bridge("cat_state", dict(state="sleep"), event)
            if kind != "approve":
                return replacement if kind == "edit" else decision
            rec = dict(
                id=uid(),
                request_id=id,
                digest=r["digest"],
                state="pending_undo",
                undo_until=stamp(seconds=10),
                result={},
                idempotency_key=r["digest"],
            )
            self.q(
                "INSERT INTO receipts VALUES(?,?,?,?)",
                rec["id"],
                event,
                canonical(rec),
                id,
            )
            self.enqueue_bridge("receipt", rec, event)
            return rec

    def transition(self, id, old, state, result):
        with self.tx():
            rec = self.get("receipts", id)
            require(rec["state"] == old, "state")
            rec.update(state=state, result=result)
            event = self.q(
                "UPDATE receipts SET data=? WHERE id=? RETURNING event",
                canonical(rec),
                id,
            )[0][0]
            self.enqueue_bridge("receipt", rec, event)
            return rec

    def cancel(self, request_id, at=None):
        """at: when the host received the cancel. A cancel stored in time stays valid when handled later."""
        if self.backend == "rust":
            return self.native("cancel", dict(request_id=request_id, at=at))
        with self.tx():
            rec = self.data("SELECT data FROM receipts WHERE request_id=?", request_id)[
                0
            ]
            # at comes from the host daemon's own clock, never from a device.
            at = at or stamp()
            require(at < rec["undo_until"], "too late")
            return self.transition(rec["id"], "pending_undo", "cancelled", {})

    def claim_executable(self, now):
        with self.lock:
            if self.backend == "rust":
                return json.loads(self.db.claim(now))
            with self.tx():
                out = []
                # A cancel or correction may still wait in the inbox. Publish nothing until it is read.
                if self.q("SELECT 1 FROM inbox WHERE data!='' LIMIT 1"):
                    return out
                for r in self.data(
                    "SELECT data FROM receipts WHERE json_extract(data,'$.state')='pending_undo' AND json_extract(data,'$.undo_until')<=?"
                    # A phone approval runs only once the same phone session confirmed it after the cancel wait.
                    " AND (json_extract(data,'$.phone.confirmed_at') IS NOT NULL OR NOT EXISTS (SELECT 1 FROM approval_decisions d"
                    " WHERE d.id=receipts.request_id AND json_extract(d.data,'$.device')='iphone'))",
                    now,
                ):
                    req = self.get("approval_requests", r["request_id"])
                    d = self.wait_decision(req["id"])
                    require(
                        d["type"] == "approve"
                        and digest(req) == req["digest"] == d["digest"] == r["digest"]
                    )
                    # One effect per intent: a second approval of the same work never runs.
                    if self.q(
                        "SELECT 1 FROM receipts x JOIN approval_requests a ON a.id=x.request_id WHERE x.id!=?"
                        " AND json_extract(x.data,'$.state') IN ('executing','done','unknown')"
                        " AND json_extract(a.data,'$.tool')=? AND json_extract(a.data,'$.args')=json(?)",
                        r["id"],
                        req["tool"],
                        canonical(req["args"]),
                    ):
                        self.transition(
                            r["id"], "pending_undo", "blocked", dict(reason="duplicate")
                        )
                        continue
                    out.append(
                        (req, self.transition(r["id"], "pending_undo", "executing", {}))
                    )
                return out

    def finish(self, id, ok, result):
        return self.transition(id, "executing", "done" if ok else "failed", result)

    def recover(self, lookup=None):
        """Settle runs that stopped while executing.

        lookup(key) returns the verified result, None when the effect surely did not happen, or raises
        when it cannot tell. Without a lookup nothing is known, so the run becomes unknown, never failed.
        """
        out = []
        with self.tx():
            for r in self.data(
                "SELECT data FROM receipts WHERE json_extract(data,'$.state')='executing'"
            ):
                try:
                    if lookup is None:
                        raise LookupError("no lookup")
                    result = lookup(r["idempotency_key"])
                except Exception as exc:
                    out.append(
                        self.transition(
                            r["id"],
                            "executing",
                            "unknown",
                            dict(error=type(exc).__name__),
                        )
                    )
                    result = None
                else:
                    out.append(
                        self.finish(
                            r["id"], bool(result), result or {"error": "interrupted"}
                        )
                    )
                if not result:
                    self.enqueue_bridge(
                        "card",
                        dict(
                            id=r["id"],
                            title="Execution stopped. Check the result.",
                            receipt_id=r["id"],
                        ),
                        self.q("SELECT event FROM receipts WHERE id=?", r["id"])[0][0],
                    )
        return out


def open(path=HOME / "lounge.db"):
    return Core(path)


if _core:
    _core.Core = Core
