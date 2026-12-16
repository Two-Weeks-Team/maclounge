import os
import shutil
import subprocess
import sys
import threading
import time

from cottage.oslock import lock
from cottage.core import stamp

from .daemon import drain
from .executor import local_files, lookup, mock, recipient, tick
from .graph.goals import advance
from .graph.improve import improve
from .runner import drive, process, resolve, resume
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
    for r in c.data(
        "SELECT a.data FROM approval_requests a LEFT JOIN approval_decisions d ON d.id=a.id WHERE d.id IS NULL AND json_extract(a.data,'$.expires_at')<=?",
        stamp(),
    ):
        resolve(c, r, "reject", message="expired")
    for r in c.data(
        "SELECT a.data FROM approval_requests a JOIN approval_decisions d ON a.id=d.id JOIN verdicts v ON v.id=json_extract(a.data,'$.verdict_id') WHERE json_extract(d.data,'$.type') NOT IN ('edit','needs_review') AND json_extract(a.data,'$.legacy_v1') IS NULL AND NOT EXISTS (SELECT 1 FROM node_runs n WHERE n.event=a.event AND json_extract(n.data,'$.run_id')=json_extract(v.data,'$.run_id') AND json_extract(n.data,'$.node_id')=json_extract(v.data,'$.node_id') AND json_extract(n.data,'$.outcome')='ok')"
    ):
        resume(c, r)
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
        if not held:
            return
        subjects = [c.get("events", event)["subject"] for _, event in held]
        for key, _ in held:
            c.q("DELETE FROM timers WHERE id=?", key)
        c.enqueue_bridge(
            "card",
            dict(
                id="focus-" + held[0][0],
                title=f"집중하는 동안 {len(held)}건을 미뤄 두었어요",
                one_line=" · ".join(subjects),
                held=[event for _, event in held],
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


def run(c, mode, canvas=True):
    if mode == "live":
        from .connections import live_model

        live_model()  # Validate provider and credentials before claiming work.
    with (c.home / "runner.lock").open("a") as held:
        lock(held, wait=False)
        find = delivery(mode)[1]
        c.recover(lambda key: find(c, key))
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
            stop.set()
            if daemon.poll() is None:
                daemon.terminate()
            daemon.wait()
