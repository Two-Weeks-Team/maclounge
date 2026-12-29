"""The socket ACK means durable delivery to inbox. Only the ledger can settle a decision."""

import asyncio
import json
import logging
import os
from pathlib import Path

from cottage.core import HOME, Core, canonical, require, stamp, uid

from .controls import correct
from .host_transport import BOUND, admit, claim, endpoint, generation, reading

log = logging.getLogger(__name__)


def allow_storage_roots(c, roots):
    """The folders the person allowed on the Mac for cleanup proposals, kept beside this ledger. An empty list closes
    them all. Only real, absolute folders are kept; nothing else ever reads this file as a list of places to act."""
    require(isinstance(roots, list) and len(roots) <= 8)
    kept = []
    for r in roots:
        require(isinstance(r, str) and os.path.isabs(r) and "\x00" not in r)
        kept.append(r)
    path = Path(c.home) / "storage-roots.json"
    tmp = path.with_name(".storage-roots.json.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(dict(roots=kept), f)
    os.replace(tmp, path)


def incoming(c, f):
    kind = f["type"]
    b = f["body"]
    if kind == "event":
        # The Mac's own disk readings and the files it lists for cleanup come as mac_storage, kept as sent: their
        # numbers and paths are what the flows check, and nothing else may use that source.
        require(
            b["source"] in ("mac", "mac_ax")
            or (
                b["source"] == "mac_storage"
                and b["kind"] in ("storage_pressure", "storage_candidate")
            )
        )
        c.ingest(b)
    elif kind == "storage_roots":
        from .storage_actions import publish

        allow_storage_roots(c, b["roots"])
        # The Mac learns what was applied (the lounge's own folders are never among them) from this, not from its send.
        publish(c, applied=f["id"])
    elif kind == "storage_candidate":
        # One file the person picked on the Mac, by its path under the allowed folder. Kept as sent (a path, not
        # prose), and only ever read by the cleanup flow, which reads the file itself before asking.
        require(
            isinstance(b["path"], str)
            and isinstance(b["id"], str)
            and b["want"] in b["kinds"]
            and set(b["kinds"]) <= {"inspect", "trash", "restore"}
        )
        c.ingest(
            dict(
                source="mac_storage",
                kind="storage_candidate",
                subject="Cleanup candidate",
                payload=dict(
                    external_id=b["id"],
                    candidates=[dict(path=b["path"], want=b["want"], kinds=b["kinds"])],
                ),
            )
        )
    elif kind == "approval_decision":
        c.decide(b)
    elif kind == "amend":
        from .runner import amend

        # The host's own clock decides whether the change came before the run.
        amend(
            c,
            b["request_id"],
            b["args"],
            b.get("device", "mac"),
            at=f.get("received_at"),
        )
    elif kind == "choose_recipient":
        from .runner import choose_recipient

        # The pick is the attendee's place in the event's own list; the host reads the address from there.
        choose_recipient(c, b["verdict_id"], b["index"], b.get("device", "mac"))
    elif kind == "cancel":
        c.cancel(
            c.get("receipts", b["receipt_id"])["request_id"], at=f.get("received_at")
        )
    elif kind == "correct":
        correct(c, b["verdict_id"], b["decision"], b.get("note", ""))
    elif kind == "ignored":
        v = c.get("verdicts", b["verdict_id"])
        c.record_signal(
            dict(
                kind="ignored",
                ref_id=v["id"],
                flow_id=v["flow_id"],
                version=v["version"],
                event_id=v["event_id"],
                node_id=v["node_id"],
                detail={},
            )
        )
    elif kind == "phone_confirm":
        from .phone_confirm import reply

        # The host's own clock decides whether the answer came in time.
        reply(c, b, now=f.get("received_at"))
    elif kind == "proposal_decision":
        require(b["type"] in ("approve", "reject"))
        c.decide_proposal(b["proposal_id"], b["type"], reason=b.get("reason", ""))
    else:
        raise ValueError("unknown frame")


# The frame types a host takes, shared with cottaged.

ROOM_FRAMES = ("room_post", "room_handoff", "room_paste", "room_stop")


def room_frame(c, id, data):
    """A room frame runs outside one ledger transaction: writing in a room starts the goal graph, whose checkpoints
    take their own. Every room step is idempotent by its IDs, so a stop before the frame is marked read only repeats
    a step that changes nothing the second time."""
    from .room_feed import incoming as room

    try:
        f = json.loads(data)
        room(c, f["type"], f["body"])
    except (ValueError, TypeError, KeyError, IndexError):
        c.enqueue_bridge("error", dict(ref=id, error="invalid or settled"))
    except Exception:  # noqa: BLE001 - see unreadable()
        unreadable(c, id)
        return
    c.q("UPDATE inbox SET data='' WHERE id=?", id)


def unreadable(c, id):
    """A frame that failed in a way nobody expected is refused and marked read, so it cannot stop the host each time it
    starts, nor hold every approved run behind an unread inbox. The Mac is told, and the user can send it again."""
    log.exception("inbox frame %s failed", id)
    with c.tx():
        c.enqueue_bridge("error", dict(ref=id, error="failed"))
        c.q("UPDATE inbox SET data='' WHERE id=?", id)


def stale_frame(data, current):
    """A request decided against an earlier ledger, still waiting in the inbox when the generation changed."""
    try:
        f = json.loads(data)
        stamped = f["body"].get("generation")
        return f["type"] in BOUND and stamped is not None and stamped != current
    except (ValueError, TypeError, KeyError, AttributeError):
        return False


def drain(c):
    # Rotation takes the same lock: no generation can change while a frame is being read and applied, room frames
    # included, which run outside one ledger transaction.
    with reading(c):
        drained(c)


def drained(c):
    handled = False
    current = generation(Path(c.file).parent)
    for id, data in c.q(
        "SELECT id,data FROM inbox WHERE data!='' ORDER BY rowid LIMIT 100"
    ):
        handled = True
        try:
            kind = json.loads(data).get("type")
        except (ValueError, AttributeError):
            kind = None  # Refused below, the same way as before.
        if stale_frame(data, current):
            with c.tx():
                # Taken before the generation changed: refused here, never run, and the Mac is told which one.
                if c.q("SELECT id FROM inbox WHERE id=? AND data!=''", id):
                    c.enqueue_bridge("error", dict(ref=id, error="old_generation"))
                    c.q("UPDATE inbox SET data='' WHERE id=?", id)
            continue
        if kind == "cache_work":
            # Like rooms, AC seals and Core commits cannot share an outer transaction.
            # Every operation can resume by the exact offer, never from a spool of grants.
            from .cache_work import respond

            try:
                reply = respond(c, json.loads(data), current)
                with c.tx():
                    if reply:
                        c.enqueue_bridge("cache_work_reply", reply)
                    c.q("UPDATE inbox SET data='' WHERE id=?", id)
            except Exception:
                unreadable(c, id)
            continue
        if kind in ROOM_FRAMES:
            room_frame(c, id, data)
            continue
        try:
            with c.tx():
                if not c.q("SELECT id FROM inbox WHERE id=? AND data!=''", id):
                    continue
                try:
                    f = json.loads(data)
                    incoming(c, f)
                except (ValueError, TypeError, KeyError, IndexError):
                    c.enqueue_bridge("error", dict(ref=id, error="invalid or settled"))
                c.q("UPDATE inbox SET data='' WHERE id=?", id)
        except Exception:  # noqa: BLE001 - its writes were rolled back
            unreadable(c, id)
    if handled:
        # A correction, a decision or a room step can change what every room shows.
        from .room_feed import refresh

        refresh(c)


async def client(c, reader, writer):

    def send(kind, body, seq=0):
        writer.write(
            (
                canonical(
                    dict(v=1, type=kind, body=body, seq=seq, id=uid(), ts=stamp())
                )
                + "\n"
            ).encode()
        )

    cursor = None
    try:
        while True:
            try:
                line = await asyncio.wait_for(reader.readline(), 0.2)
                if not line:
                    break
                f = json.loads(line)
                require(
                    f["v"] == 1 and len(f["id"]) == 36 and isinstance(f["body"], dict)
                )
                # Read for every frame: a generation can change while this connection stays open.
                current = generation(Path(c.file).parent)
                ok, reason = admit(f, current)
                if reason == "old_generation" and c.q(
                    "SELECT 1 FROM inbox WHERE id=?", f["id"]
                ):
                    # Delivered before the new generation began: this is only a repeat, and the ack says so.
                    ok, reason = True, None
                if f["type"] == "hello":
                    cursor = f["body"].get("after_seq", 0)
                elif ok:
                    # The host's own clock decides whether a cancel came in time.
                    c.q(
                        "INSERT OR IGNORE INTO inbox VALUES(?,?)",
                        f["id"],
                        canonical(dict(f, received_at=stamp())),
                    )
                send(
                    "ack",
                    dict(ref=f["id"], ok=ok) | ({"reason": reason} if reason else {}),
                )
                if f["type"] == "hello":
                    send(
                        "hello_ack",
                        dict(
                            backend="python-ref", core_version="1", generation=current
                        ),
                    )
            except asyncio.TimeoutError:
                pass
            if cursor is not None:
                for row in c.next_bridge(cursor):
                    cursor = row["seq"]
                    send(row["type"], row["body"], cursor)
            await writer.drain()
    except (ValueError, KeyError, ConnectionError, TypeError):
        pass
    finally:
        writer.close()


async def serve(home=HOME):
    os.umask(0o077)
    c = Core(home / "lounge.db", "ref")
    generation(Path(c.file).parent)
    path = endpoint(home)
    claim(path)
    server = await asyncio.start_unix_server(
        lambda r, w: client(c, r, w), path, limit=131072
    )
    path.chmod(0o600)
    async with server:
        await server.serve_forever()
