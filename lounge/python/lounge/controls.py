import logging
import shutil
from pathlib import Path

from cottage.core import canonical, require, scrub, sha, stamp
from cottage.revisions import withdraw_suggestions

from . import retrieval
from .paths import DATA

log = logging.getLogger(__name__)


def correct(c, id, decision, note=""):
    require(decision in ("act", "ask", "hold", "silent"))
    v = c.get("verdicts", id)
    event = v["event_id"]
    with c.tx():
        c.record_signal(
            dict(
                kind="correction",
                event_id=event,
                ref_id=id,
                flow_id=v.get("flow_id"),
                version=v.get("version"),
                node_id=v.get("node_id"),
                detail=dict(decision=decision, hash=sha(note)),
            )
        )
        if decision in ("silent", "hold"):
            # The user set this item aside: its card closes on both devices, and a reply drafted for it is not sent.
            withdraw_suggestions(c, event)
            c.enqueue_bridge("decided", dict(id=id, verdict_id=id), event)
        return c.add(
            "preferences",
            event,
            dict(
                text=scrub(note or f"{v['reason_code']} → {decision}")[0][:300].replace(
                    "\n", " "
                ),
                status="candidate",
                origin=[id],
                confirmed_at=None,
            ),
        )


def profile(c):
    root = c.home
    path = root / "AGENTS.md"
    base = root / "profile.md"
    if not base.exists():
        base.write_text((path if path.exists() else DATA / "AGENTS.md").read_text())
    notes = c.data(
        "SELECT data FROM preferences WHERE json_extract(data,'$.status')='confirmed' ORDER BY rowid"
    )
    head = "# 확정된 선호"
    content = base.read_text()
    if head not in content:
        content += "\n" + head
    path.write_text(
        content.replace(head, head + "".join("\n- " + n["text"] for n in notes), 1)
    )


def pref(c, id, action):
    with c.tx():
        p = c.get("preferences", id)
        require(p["status"] == "candidate" and action in ("confirm", "reject"))
        p.update(
            status="confirmed" if action == "confirm" else "rejected",
            confirmed_at=stamp() if action == "confirm" else None,
        )
        c.q("UPDATE preferences SET data=? WHERE id=?", canonical(p), id)
        if action == "confirm":
            profile(c)
        return p


ROOM_TABLES = "calls results assignments read_cursors messages room_goals grants members rooms identities".split()


def forget_in_rooms(c, keys):
    """What rooms hold about the forgotten commitments: the tasks, with the excerpts they showed and the answers to
    them, what was written about the commitments, the frames still waiting for the devices, and the goal threads.
    Other commitments and the rooms themselves stay."""
    for key in keys:
        for room_id, seq in c.q(
            "SELECT room_id,seq FROM messages WHERE goal_id=?", key
        ):
            # Kept, with its text forgotten: a device that reads the line again sees no gap in the room.
            c.q(
                "UPDATE bridge_queue SET body_json=json_set(body_json,'$.text',?) WHERE kind='room_line' AND json_extract(body_json,'$.room_id')=? AND json_extract(body_json,'$.seq')=?",
                FORGOTTEN,
                room_id,
                seq,
            )
        c.q("UPDATE messages SET body=? WHERE goal_id=?", FORGOTTEN, key)
        for (aid,) in c.q("SELECT id FROM assignments WHERE goal_id=?", key):
            c.q(
                "DELETE FROM bridge_queue WHERE kind='room_handoff' AND json_extract(body_json,'$.assignment_id')=?",
                aid,
            )
        # Answers and calls go with their tasks.
        c.q("DELETE FROM assignments WHERE goal_id=?", key)
        c.q("DELETE FROM room_goals WHERE object_key=?", key)
        c.q(
            "DELETE FROM bridge_queue WHERE kind='room_info' AND instr(body_json,?)>0",
            key,
        )
        for (thread,) in c.q(
            "SELECT DISTINCT thread FROM checkpoints WHERE substr(thread,-length(?)-1)=?",
            key,
            "/" + key,
        ):
            c.cp_delete_thread(thread)


FORGOTTEN = "(잊은 내용)"


SQLITE = b"SQLite format 3\x00"
# Tables every ledger version has, beside events: a file without them is someone else's database.
LEDGER = {
    "events",
    "verdicts",
    "approval_requests",
    "receipts",
    "bridge_queue",
    "checkpoints",
}
WAL = (b"\x37\x7f\x06\x82", b"\x37\x7f\x06\x83")
PENDING = ".forget-pending.json"


class Copy:
    """A ledger copy an upgrade left behind, opened as plain SQLite, so forgetting reaches it too."""

    def __init__(self, path):
        import sqlite3

        self.db = sqlite3.connect(str(path), isolation_level=None, timeout=1)
        try:
            for pragma in ("foreign_keys=ON", "secure_delete=ON"):
                self.db.execute("PRAGMA " + pragma)
            self.tables = {
                name
                for (name,) in self.db.execute(
                    "SELECT name FROM sqlite_master WHERE type='table'"
                )
            }
        except BaseException:
            self.db.close()
            raise

    def q(self, sql, *args):
        return self.db.execute(sql, args).fetchall()

    def cp_delete_thread(self, thread):
        for table in ("checkpoint_writes", "checkpoints"):
            if table in self.tables:
                self.q(f"DELETE FROM {table} WHERE thread=?", thread)


def head(path, n=16):
    with open(path, "rb") as f:
        return f.read(n)


def ask_backups(home, events, everything=False):
    """Record that the upgrade copies are to forget these events, all of each copy when everything, before the ledger
    forgets them. The record outlives a stop at any later point, so the copies are still reached by the next forget,
    even when the events are already gone from the ledger. It decides nothing alone: an entry applies only once its
    events are gone from the ledger, so a forget that rolled back leaves every copy as it was."""
    import json

    from cottage.store import backup_candidates

    home = Path(home)
    record = home / "backups" / PENDING
    names = [
        str(p.relative_to(home))
        for p in backup_candidates(home)
        if not p.name.endswith(("-wal", "-shm"))
    ]
    if not names:
        return
    pending = json.loads(record.read_text()) if record.is_file() else {}
    for name in names:
        pending[name] = sorted(
            {*pending.get(name, []), *events, *(["*"] if everything else [])}
        )
    tmp = record.with_name(PENDING + ".tmp")
    tmp.write_text(json.dumps(pending, ensure_ascii=False, indent=1))
    tmp.replace(record)


def live_events(c):
    return {e for (e,) in c.q("SELECT id FROM events")}


def still_asked(home, event):
    """Whether the copies still wait to forget this event, as a forget that stopped part way left them."""
    import json

    record = Path(home) / "backups" / PENDING
    if not record.is_file():
        return False
    return any(
        "*" in events or event in events
        for events in json.loads(record.read_text()).values()
    )


def forget_in_backups(home, event, ask=True, live=()):
    """The copies upgrades made hold the forgotten records too, so forgetting reaches them as well.

    Forgetting everything removes each copy; forgetting one event takes it, and what rooms hold about its
    commitments, out of each copy and rewrites the file, so nothing of it can be read back. Only a file that opens as
    a ledger, with its events, is touched: other commitments in a copy, a file the store did not make whatever its
    name, and the target of a link all stay. A copy that cannot be read now, because it is locked or unreadable, is
    left as it is and recorded in backups/.forget-pending.json; the next forget tries it again. Returns the copies
    still waiting, by path from home. With ask=False, only the copies still waiting are tried again.

    live names the events still in the ledger. A recorded event among them is not forgotten yet, as when the forget
    that recorded it rolled back or has yet to commit: it stays recorded and its copies stay as they are. A copy
    recorded to go whole goes only once none of the events recorded with it are live."""
    import json

    from cottage.store import backup_candidates

    home = Path(home)
    record = home / "backups" / PENDING
    pending = json.loads(record.read_text()) if record.is_file() else {}
    candidates = {
        str(p.relative_to(home)): p
        for p in backup_candidates(home)
        if not p.name.endswith(("-wal", "-shm"))
    }
    # A retry reaches only what still carries an upgrade's name, whatever the record says.
    pending = {k: v for k, v in pending.items() if k in candidates}
    for name in candidates if ask else []:
        asked = pending.get(name, [])
        pending[name] = (
            ["*"] if event is None or "*" in asked else sorted({*asked, event})
        )
    live = set(live)
    # Folders are tidied once a copy went whole, whether asked now or recorded by a forget that stopped.
    everything = False
    left = {}
    unfinished = (
        set()
    )  # Copies that could not be read now: shown to the user as still waiting.
    # Folders this forget emptied of the copies it removed: only those are taken away once empty.
    emptied = set()
    for name, asked in sorted(pending.items()):
        path = candidates[name]
        held = [e for e in asked if e != "*" and e in live]
        whole = "*" in asked and not held
        events = ["*"] if whole else [e for e in asked if e != "*" and e not in live]
        if held:
            # Not forgotten in the ledger: kept as recorded, and only what the ledger did forget is applied.
            left[name] = sorted({*held, *(["*"] if "*" in asked else [])})
        if not events:
            continue
        try:
            if head(path) != SQLITE:
                continue  # Not a ledger, whatever its name.
            copy = Copy(path)
            try:
                if not LEDGER <= copy.tables:
                    # Named like an upgrade's copy, yet not a ledger: kept, and shown as not checked.
                    log.warning("%s is not a ledger copy; it is kept as it is", name)
                    left[name] = asked
                    unfinished.add(name)
                    continue
                if events == ["*"]:
                    copy.q(
                        "BEGIN IMMEDIATE"
                    )  # Fails while anything else holds the copy.
                    copy.q("ROLLBACK")
                else:
                    scrub_copy(copy, events)
            finally:
                copy.db.close()
            if events == ["*"]:
                for f in (
                    path,
                    path.with_name(path.name + "-wal"),
                    path.with_name(path.name + "-shm"),
                ):
                    f.unlink(missing_ok=True)
                everything = True
                if path.parent != home / "backups":
                    emptied.add(path.parent)
        except Exception as e:  # noqa: BLE001 - kept and tried again, never removed unchecked
            log.warning("ledger copy %s waits to be forgotten: %s", name, e)
            left[name] = asked
            unfinished.add(name)
    if everything:
        for d in sorted(
            ({p.parent for p in backup_candidates(home)} | emptied) - {home / "backups"}
        ):
            if not d.is_dir() or d.is_symlink():
                continue
            for f in d.iterdir():
                # A write-ahead log whose ledger is gone holds pages of it and nothing to restore.
                if (
                    f.name.endswith("-wal")
                    and not f.with_name(f.name[:-4]).exists()
                    and head(f, 4) in WAL
                ):
                    f.unlink()
                    f.with_name(f.name[:-4] + "-shm").unlink(missing_ok=True)
            if not any(d.iterdir()):
                d.rmdir()
    if left:
        record.write_text(json.dumps(left, ensure_ascii=False, indent=1))
    else:
        record.unlink(missing_ok=True)
    return sorted(unfinished)


def forget_suggestions(c, event):
    from .notify_policy import SUGGESTIONS

    c.q(
        "DELETE FROM store_items WHERE ns=? AND json_extract(data,'$.event_id')=?",
        SUGGESTIONS,
        event,
    )


def scrub_copy(c, events):
    c.q("PRAGMA wal_checkpoint(TRUNCATE)")
    c.q("BEGIN IMMEDIATE")
    try:
        for event in events:
            keys = (
                [
                    k
                    for (k,) in c.q(
                        "SELECT DISTINCT object_key FROM revisions WHERE event_id=?",
                        event,
                    )
                ]
                if "revisions" in c.tables
                else []
            )
            if {
                "messages",
                "assignments",
                "room_goals",
                "bridge_queue",
                "checkpoints",
            } <= c.tables:
                forget_in_rooms(c, keys)
            if "checkpoints" in c.tables:
                for (thread,) in c.q(
                    "SELECT DISTINCT thread FROM checkpoints WHERE thread LIKE ?",
                    event + ":%",
                ):
                    c.cp_delete_thread(thread)
            if "graph_proposals" in c.tables:
                for (pid,) in c.q(
                    "SELECT id FROM graph_proposals WHERE instr(data,?)>0", event
                ):
                    c.q("DELETE FROM graph_proposals WHERE id=?", pid)
                    c.q("DELETE FROM graph_proposal_decisions WHERE id=?", pid)
            if "bridge_queue" in c.tables:
                c.q("DELETE FROM bridge_queue WHERE instr(body_json,?)>0", event)
            if "store_items" in c.tables:
                forget_suggestions(c, event)
            if {"store_items", "evidence"} <= c.tables:
                retrieval.forget_copies(c, event)
            c.q("DELETE FROM events WHERE id=?", event)
        c.q("COMMIT")
    except BaseException:
        c.q("ROLLBACK")
        raise
    c.q("VACUUM")
    c.q("PRAGMA wal_checkpoint(TRUNCATE)")


def shown(c, events):
    """What the devices may hold of these events: the IDs their cards, confirmations and tasks go by."""
    import json

    ids = set()
    for eid in events:
        for (body,) in c.q("SELECT body_json FROM bridge_queue WHERE event=?", eid):
            b = json.loads(body)
            ids |= {
                b[k]
                for k in ("request_id", "proposal_id", "id", "verdict_id")
                if isinstance(b.get(k), str)
            }
        t = c.trace(eid)
        ids |= {x["id"] for part in ("approval_requests", "verdicts") for x in t[part]}
    return dict(all=False, ids=sorted(ids), events=sorted(events))


def forget(c, event=None):
    from .graph import goals

    root = c.home
    if (
        event
        and not c.q("SELECT 1 FROM events WHERE id=?", event)
        and still_asked(root, event)
    ):
        # Already gone from the ledger by a forget that stopped before it reached every copy: finish the copies.
        return forget_in_backups(root, event, ask=False, live=live_events(c))
    with c.tx():
        events = [event] if event else [x for (x,) in c.q("SELECT id FROM events")]
        traces = {eid: c.trace(eid) for eid in events}
        # Every event is checked before anything is removed: a refusal leaves the ledger and every file as they were.
        for t in traces.values():
            require(
                not any(r["state"] == "executing" for r in t["receipts"]), "executing"
            )
        gone = dict(all=True) if event is None else shown(c, events)
        # Files go last, once every row is gone and the devices are told, just before the commit.
        files, folders = [], []
        if event:
            forget_in_rooms(
                c,
                [
                    k
                    for (k,) in c.q(
                        "SELECT DISTINCT object_key FROM revisions WHERE event_id=?",
                        event,
                    )
                ],
            )
        for eid in events:
            t = traces[eid]
            folders += [root / "drafts" / v["id"] for v in t["verdicts"]]
            files += [
                root / folder / (r["idempotency_key"] + suffix)
                for r in t["receipts"]
                for folder, suffix in (
                    ("mock", ".json"),
                    ("outbox", ".eml"),
                    ("outbox", ".ics"),
                )
            ]
            for (thread,) in c.q(
                "SELECT DISTINCT thread FROM checkpoints WHERE thread LIKE ?",
                eid + ":%",
            ):
                c.cp_delete_thread(thread)
            for (pid,) in c.q(
                "SELECT id FROM graph_proposals WHERE instr(data,?)>0", eid
            ):
                c.q("DELETE FROM graph_proposals WHERE id=?", pid)
                c.q("DELETE FROM graph_proposal_decisions WHERE id=?", pid)
                c.q("DELETE FROM bridge_queue WHERE instr(body_json,?)>0", pid)
            forget_suggestions(c, eid)
            retrieval.forget_copies(c, eid)
            c.q("DELETE FROM events WHERE id=?", eid)
        if event is None:
            for table in "store_items graph_proposals graph_proposal_decisions bridge_queue signals preferences timers seen inbox checkpoints checkpoint_writes".split():
                c.q("DELETE FROM " + table)
            for table in ROOM_TABLES:
                c.q("DELETE FROM " + table)
            files += [root / name for name in ("smtp.jsonl", "extra.jsonl")]
        # The Mac drops the cards, phone confirmations and task names of what was forgotten, and the Mac and the
        # phone drop what they hold of rooms and take them again as the ledger has them now. Both are queued with the
        # forgetting itself: a stop before the commit keeps everything, after it the devices are told.
        c.enqueue_bridge("forgotten", gone)
        from .room_feed import resend

        resend(c)
        for path in folders:
            if path.is_dir():
                shutil.rmtree(path)
        for path in files:
            path.unlink(missing_ok=True)
        # Last before the commit: the copies are asked to forget too, so a stop after the commit is finished later.
        ask_backups(root, events, everything=event is None)
    # Goals the host already started are read again, so a commitment that comes back starts over.
    goals.SEEN.pop((str(c.file), id(c)), None)
    waiting = forget_in_backups(root, event, ask=False, live=live_events(c))
    c.q("PRAGMA wal_checkpoint(TRUNCATE)")
    # The profile is written from what is left; a failure here no longer keeps the copies from being forgotten.
    if (root / "profile.md").exists():
        profile(c)
    return waiting
