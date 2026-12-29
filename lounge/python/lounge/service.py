import os
import shutil
import subprocess
import sys
import threading
import time

from cottage import revisions
from cottage.oslock import lock
from cottage.core import stamp

from .daemon import drain
from .executor import local_files, lookup, mock, recipient, tick
from .graph.goals import advance
from .graph.improve import improve
from .runner import drive, process, resolve, resume_or_stop
from .sources import focus, report, urgent_now


# One HTTP client per recipient for the life of the process; a cycle runs twice a second.
RECIPIENTS = {}


def delivery(mode):
    """How approved actions leave: the replay mock, a synthetic recipient the user named, or local files.

    LOUNGE_RECIPIENT_URL names a recipient on this machine for tests; no real mail or calendar is reached.
    """
    if mode == "replay":
        return mock, lookup
    url = os.environ.get("LOUNGE_RECIPIENT_URL")
    if url:
        from .adapters.guest import local_only

        url = local_only(url)
        if url not in RECIPIENTS:
            RECIPIENTS[url] = recipient(url)
        return RECIPIENTS[url]
    return local_files, lookup


def cycle(c, mode):
    if mode == "live" and getattr(c, "cache_host", None) is not None:
        c.cache_host.poll()
    drain(c)
    from langgraph.types import Command

    for key, event, data in c.q(
        "SELECT id,event,data FROM timers WHERE json_extract(data,'$.wait') IS NOT NULL AND json_extract(data,'$.legacy_v1') IS NULL AND (due<=? OR (json_extract(data,'$.wait')='next' AND EXISTS (SELECT 1 FROM events WHERE processed=0 AND id!=timers.event)))",
        stamp(),
    ):
        import json

        pending = json.loads(data)
        c.q("DELETE FROM timers WHERE id=?", key)
        drive(
            c,
            c.get("events", event),
            pending["flow"],
            pending["mode"],
            Command(resume=True),
        )
    recheck(c, mode)
    # Cards the owner's notification rule kept go out when it says (see notify_policy).
    from .notify_policy import release

    # While the owner is focused (or the last cycle saw focus), kept cards wait for the focus summary.
    release(
        c,
        focused=mode == "live"
        and (bool(getattr(c, "focused", False)) or focus(c, dict(kind="")) >= FOCUS_S),
    )
    for r in c.data(
        "SELECT a.data FROM approval_requests a LEFT JOIN approval_decisions d ON d.id=a.id WHERE d.id IS NULL AND json_extract(a.data,'$.expires_at')<=?",
        stamp(),
    ):
        resolve(c, r, "reject", message="expired")
    for r in c.data(
        "SELECT a.data FROM approval_requests a JOIN approval_decisions d ON a.id=d.id JOIN verdicts v ON v.id=json_extract(a.data,'$.verdict_id') WHERE json_extract(d.data,'$.type') NOT IN ('edit','needs_review') AND json_extract(a.data,'$.legacy_v1') IS NULL AND NOT EXISTS (SELECT 1 FROM signals s WHERE json_extract(s.data,'$.kind')='resume_failed' AND json_extract(s.data,'$.ref_id')=a.id) AND NOT EXISTS (SELECT 1 FROM node_runs n WHERE n.event=a.event AND json_extract(n.data,'$.run_id')=json_extract(v.data,'$.run_id') AND json_extract(n.data,'$.node_id')=json_extract(v.data,'$.node_id') AND json_extract(n.data,'$.outcome')='ok')"
    ):
        resume_or_stop(c, r)
    tick(c, execute=delivery(mode)[0])
    # Long-term goals read what the flows and the executor left and move on; they run no effect themselves.
    advance(c)
    for fire in sorted(c.rhythm_due(stamp()), key=lambda f: f["ts"]):
        if fire["name"] == "nightly_improve":
            try:
                improve(c, defer=True)
            except Exception as error:
                c.enqueue_bridge(
                    "error", dict(operation="improve", error=type(error).__name__)
                )
        elif fire["name"] == "morning_brief":
            c.publish_morning()
        elif fire["name"] == "day_report" and mode == "live":
            c.ingest(report(c))
    if mode == "live":
        attend(c)
    for e in c.next_pending_events(1):
        try:
            if (
                mode == "live"
                and focus(c, e) >= 1500
                and not urgent_now(c, e)
                and e["kind"] not in ("day_report", "focus_summary")
            ):
                e["payload"]["focused"] = True
            process(c, e, mode)
        except Exception as error:
            c.q("UPDATE events SET processed=-1 WHERE id=?", e["id"])
            c.enqueue_bridge(
                "error", dict(event_id=e["id"], error=type(error).__name__), e["id"]
            )
            print("event failed", e["id"], type(error).__name__, file=sys.stderr)


FOCUS_S = 1500

# A held item is looked at again when its time comes, at most this many times in all; after that it waits for the user.
RECHECK = ("source_unavailable", "info_missing")
LOOKS = 3


def readable(c, e):
    """Whether a live read of this event's own mail and calendar could be granted now. Nothing is read to find out."""
    from .connections import mcp_grant

    grant = mcp_grant(c)
    account = (e.get("payload") or {}).get("source_account")
    return bool(grant) and not grant["revoked_at"] and grant["account"] == account


def meeting_over(e):
    """Whether the meeting a reminder announced has started, by the start time the calendar gave.

    An all-day meeting (a date with no time) counts as started only once that day is over. Without a start time
    nothing is assumed: the reminder's own time says nothing about when the meeting begins."""
    from datetime import date, datetime, timedelta, timezone

    value = str((e.get("payload") or {}).get("start") or "")
    if not value:
        return False
    try:
        if len(value) == 10:
            # A whole day, in this Mac's local time.
            start = datetime.combine(
                date.fromisoformat(value) + timedelta(days=1), datetime.min.time()
            ).astimezone()
        else:
            start = datetime.fromisoformat(value.replace("Z", "+00:00"))
            # A calendar row without an offset is in this Mac's local time.
            start = start if start.tzinfo else start.astimezone()
    except ValueError:
        return False
    return datetime.now(timezone.utc) >= start


def recheck(c, mode):
    """The look again a hold promised. Only live, only for a hold a live run made, and only for the item's current revision whose latest verdict is
    this hold, with nothing asked, approved or done for it since. The timer is consumed before the look, so a failed or
    repeated cycle never looks twice; the new verdict sets its own. A source still not readable under a grant waits
    another hour without a model call."""
    if mode != "live":
        return
    import json


    now = stamp()
    # A checklist made from a meeting's notification alone is done again as soon as its sources can be read.
    due = c.q(
        "SELECT id,event,data,due FROM timers WHERE (due<=? AND json_extract(data,'$.decision')='hold'"
        " AND json_extract(data,'$.reason_code') IN (?,?)) OR json_extract(data,'$.resume')='notice_only'"
        " ORDER BY due",
        now,
        *RECHECK,
    )
    for key, event, data, when in due:
        held = json.loads(data)
        if held.get("mode") != mode:
            # A replay's hold is a replay's: a live cycle never takes it to a model or a connected source.
            continue
        e = c.get("events", event)
        if e and e.get("kind") == "calendar.upcoming" and meeting_over(e):
            # Preparation for a meeting that has already started helps no one, whether it waited on a hold or on
            # access after a checklist: the promise ends here. Other work, a meeting's follow-up included, goes on.
            c.q("DELETE FROM timers WHERE id=?", key)
            continue
        if when > now and not (e and readable(c, e)):
            continue
        with c.tx():
            c.q("DELETE FROM timers WHERE id=?", key)
            if not e or not revisions.current(c, event):
                continue
            t = c.trace(event)
            if (
                not t["verdicts"]
                or t["verdicts"][-1]["id"] != key
                or t["approval_requests"]
                or t["receipts"]
                or sum(v["decision"] == "hold" for v in t["verdicts"]) > LOOKS
            ):
                continue
            if held["reason_code"] == "source_unavailable" and not readable(c, e):
                c.q(
                    "INSERT INTO timers VALUES(?,?,?,?)",
                    key,
                    event,
                    stamp(hours=1),
                    data,
                )
                continue
        try:
            process(c, e, mode)
        except Exception as error:
            print("recheck failed", event, type(error).__name__, file=sys.stderr)


def attend(c):
    """Tell the devices when focus starts and ends. After it ends, one card lists what waited."""
    focused = focus(c, dict(kind="")) >= FOCUS_S
    if focused == getattr(c, "focused", None):
        return
    c.focused = focused
    with c.tx():
        c.enqueue_bridge("attention", dict(focused=focused))
        held = (
            []
            if focused
            else c.q(
                "SELECT id,event FROM timers WHERE json_extract(data,'$.reason_code')='focus' ORDER BY due"
            )
        )
        # A timer outlives its verdict when a newer decision resolves the item.
        # Drain obsolete timers in the same transaction, even if none remain.
        pending = []
        for key, event in held:
            trace = (
                c.trace(event)
                if c.get("events", event) and revisions.current(c, event)
                else None
            )
            if (
                trace
                and trace["verdicts"]
                and trace["verdicts"][-1]["id"] == key
                and not trace["approval_requests"]
                and not trace["receipts"]
            ):
                pending.append((key, event))
            else:
                c.q("DELETE FROM timers WHERE id=?", key)
        held = pending
        if not focused and not held:
            # Nothing held by focus: cards kept by the owner's rule that fell due meanwhile go out as usual.
            from .notify_policy import release

            release(c)
            return
        if not held:
            return
        from .notify_policy import take_due

        # Cards the owner's rule kept that fell due during focus join this one card instead of a card each.
        kept = take_due(c)
        count = len(held) + len(kept)
        subjects = [c.get("events", event)["subject"] for _, event in held]
        for key, _ in held:
            c.q("DELETE FROM timers WHERE id=?", key)
        c.enqueue_bridge(
            "card",
            dict(
                id="focus-" + held[0][0],
                title=f"{count} {'item' if count == 1 else 'items'} held during focus",
                one_line=" · ".join(subjects + [str(x["title"]) for x in kept]),
                held=[event for _, event in held],
                items=kept,
            ),
        )
        c.enqueue_bridge("cat_state", dict(state="bring", key="focus-" + held[0][0]))


def feed_loop(c, stop):
    from .connections import refresh

    while not stop.is_set():
        try:
            refresh(c)
        except Exception as error:
            c.enqueue_bridge(
                "error", dict(operation="feeds", error=type(error).__name__)
            )
        stop.wait(1800)


def storage_receipt(c, r):
    rows = c.q(
        "SELECT 1 FROM approval_requests WHERE id=? AND json_extract(data,'$.tool')='storage_action'",
        r.get("request_id"),
    )
    return bool(rows)


def run(c, mode, canvas=True, *, cache_tasks=None):
    if mode == "live":
        from .connections import live_model

        live_model()  # Validate provider and credentials before claiming work.
    with (c.home / "runner.lock").open("a") as held:
        lock(held, wait=False)
        # Only a trusted, in-process provider can bind a C4 offer to current appointments.
        # A phone, frame, environment variable or ordinary replay cannot grant that access.
        c.cache_host = None
        if mode != "live" or cache_tasks is not None:
            c.cache_inputs = None
        if mode == "live" and cache_tasks is None:
            from .cache_host import CacheHost

            CacheHost.start(c)
        elif mode == "live":
            from .cache_work import CacheWork

            CacheWork.attach(c, cache_tasks)
        else:
            c.cache_work = None
        find = delivery(mode)[1]
        from .executor import routed

        settled = c.recover(lambda key: routed(c, key, find))
        if any(storage_receipt(c, r) for r in settled or []):
            from .storage_actions import publish

            publish(c)
        native = shutil.which("cottaged") if c.backend == "rust" else None
        daemon = subprocess.Popen(
            [native, str(c.home)]
            if native
            else [sys.executable, "-m", "lounge.cli", "daemon"]
        )
        stop = threading.Event()
        try:
            if mode == "live" and os.getenv("LOUNGE_FEEDS"):
                threading.Thread(target=feed_loop, args=(c, stop), daemon=True).start()
            if canvas:
                import uvicorn

                from .server import app_for

                threading.Thread(
                    target=uvicorn.run,
                    args=(app_for(c),),
                    kwargs=dict(host="127.0.0.1", port=7788),
                    daemon=True,
                ).start()
            while daemon.poll() is None:
                cycle(c, mode)
                time.sleep(0.5)
            raise RuntimeError("socket daemon stopped")
        finally:
            c.cache_host = c.cache_work = None
            stop.set()
            if daemon.poll() is None:
                daemon.terminate()
            daemon.wait()
