"""Long-term goals: follow one commitment across days until its result is confirmed.

A goal follows the current revision of one commitment. Its graph runs plan -> read -> propose -> wait -> verify ->
finish under thread_id owner/room/goal, checkpointed in the ledger, so a restarted host continues where it stopped.
Nothing here runs an effect: approvals and execution stay with the event flows and the executor. The goal waits for
them, re-reads the ledger before every step, and only calls itself done after the receipt says so.

Every node may run again after a restart, so the part before an interrupt only reads. The cards a goal adds carry a
fixed ID and are added at most once.
"""

from datetime import datetime, timedelta
from typing import TypedDict

from cottage.core import stamp
from cottage.persistence import CottageCheckpointSaver, CottageStore
from cottage.revisions import OWNER, SETTLED, head
from langgraph.graph import END, StateGraph
from langgraph.types import Command, interrupt
from lounge.telemetry import untraced

STEPS = ["read", "propose", "wait", "verify"]
# A request expires 24 hours after it is made. The goal reminds the user once, halfway there.
REMIND_BEFORE_EXPIRY = timedelta(hours=12)
BUDGET = 2


class Goal(TypedDict, total=False):
    owner: str
    room: str
    goal: str
    object_key: str
    budget: int
    plans: list
    done: list
    replans: int
    revision: int
    event_id: str
    request_id: str
    asked_at: str
    reminded: list
    replan: bool
    outcome: str


PERSONAL = "personal"


def thread(owner, room, goal):
    return f"{owner}/{room}/{goal}"


def config(g):
    return {"configurable": {"thread_id": thread(g["owner"], g["room"], g["goal"])}}


def when(text):
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


def current_request(c, event):
    """The request of this revision still open to a decision. One per goal: a revised one is never waited on."""
    closed = {
        d["id"]
        for d in c.data("SELECT data FROM approval_decisions WHERE event=?", event)
        if d["type"] in ("needs_review", "edit")
    }
    asked = c.data(
        "SELECT data FROM approval_requests WHERE event=? ORDER BY rowid", event
    )
    open_ = [r for r in asked if r["id"] not in closed]
    return open_[-1] if open_ else None


def decision(c, request):
    rows = c.data("SELECT data FROM approval_decisions WHERE id=?", request)
    return rows[0] if rows else None


def receipt(c, request):
    rows = c.data("SELECT data FROM receipts WHERE request_id=?", request)
    return rows[0] if rows else None


def unresolved(c, key, owner=OWNER):
    """The latest revision of a commitment while the ledger still holds it open, or None.

    Only the ledger answers. A HandoffV1 offer lists the open items that stood when it was offered, so it is never read
    here. Approved is not handled: a settled receipt for a request of the latest revision is, and so is a commitment
    the owner resolved or left ambiguous."""
    rows = c.q(
        "SELECT revision,event_id,status FROM object_heads WHERE owner=? AND object_key=?",
        owner,
        key,
    )
    if not rows or rows[0][2] != "open":
        return None
    revision, event, _ = rows[0]
    corrections = c.q(
        "SELECT json_extract(data,'$.detail.decision') FROM signals"
        " WHERE event=? AND json_extract(data,'$.kind')='correction' ORDER BY rowid DESC LIMIT 1",
        event,
    )
    if corrections and corrections[0][0] in ("hold", "silent"):
        return None
    for r in c.data("SELECT data FROM approval_requests WHERE event=?", event):
        if (got := receipt(c, r["id"])) and got["state"] in SETTLED:
            return None
    return dict(object_key=key, revision=revision, event_id=event)


def reply_result_title(result):
    """A completed executor step can be a simulation or a local file, even on recovery."""
    result = result if isinstance(result, dict) else {}
    path = result.get("path")
    if result.get("mock") is True or (
        isinstance(path, str) and path.startswith("mock/")
    ):
        return "Simulation complete. No email was sent."
    if result.get("local_only") is True or (
        isinstance(path, str) and path.startswith("outbox/") and path.endswith(".eml")
    ):
        return "Reply saved as a file on this Mac. No email was sent."
    if result.get("delivered") == "mail" and result.get("id"):
        return "The connected service received the reply."
    return "Task complete. Reply delivery is unconfirmed."


def card_once(c, id, event, **body):
    if not c.q(
        "SELECT 1 FROM bridge_queue WHERE kind='card' AND json_extract(body_json,'$.id')=?",
        id,
    ):
        c.enqueue_bridge("card", dict(id=id, **body), event)


def build_goal_graph(c):
    def plan(s):
        replans = s.get("replans", 0) + (1 if s.get("replan") else 0)
        if replans > s.get("budget", BUDGET):
            return dict(replan=False, replans=replans, outcome="budget")
        # Only the steps after the last one still valid run again; the history of earlier plans stays.
        remaining = (
            [x for x in STEPS if x not in s.get("done", [])]
            if not s.get("replan")
            else STEPS
        )
        return dict(
            replan=False,
            replans=replans,
            done=[] if s.get("replan") else s.get("done", []),
            plans=s.get("plans", [])
            + [dict(at=stamp(), steps=remaining, revision=s.get("revision"))],
            outcome=None,
        )

    def read(s):
        h = head(c, s["object_key"])
        if h is None:
            return dict(outcome="gone")
        (state,) = c.q(
            "SELECT status FROM object_heads WHERE owner=? AND object_key=?",
            s["owner"],
            s["object_key"],
        )[0]
        if state == "resolved":
            # The user already answered it themselves: nothing more to propose, approve or send.
            return dict(
                revision=h["revision"], event_id=h["event_id"], outcome="resolved"
            )
        return dict(
            revision=h["revision"], event_id=h["event_id"], done=s["done"] + ["read"]
        )

    def propose(s):
        r = current_request(c, s["event_id"])
        if r is None:
            # The event's own flow has not asked yet. Wait for it, or for a newer revision.
            answer = interrupt(dict(wait="request", revision=s["revision"]))
            return dict(replan=answer.get("kind") == "revision")
        return dict(request_id=r["id"], done=s["done"] + ["propose"])

    def wait(s):
        d = decision(c, s["request_id"])
        if d is None or d["type"] == "needs_review":
            if d is not None:
                return dict(replan=True)
            expires = when(c.get("approval_requests", s["request_id"])["expires_at"])
            due = (expires - REMIND_BEFORE_EXPIRY).isoformat()
            answer = interrupt(
                dict(
                    wait="decision",
                    request=s["request_id"],
                    revision=s["revision"],
                    due=due,
                )
            )
            if answer.get("kind") == "revision":
                return dict(replan=True)
            if answer.get("kind") == "tick" and s["request_id"] not in s.get(
                "reminded", []
            ):
                return dict(reminded=s.get("reminded", []) + [s["request_id"]])
            return {}
        if d["type"] == "edit" and d.get("replacement"):
            # An edited draft is a new request for the same promise: wait on that one instead.
            return dict(request_id=d["replacement"])
        return dict(done=s["done"] + ["wait"])

    def remind(s):
        card_once(
            c,
            "goal-remind:" + s["request_id"],
            s["event_id"],
            decision="ask",
            title="Your decision is pending",
            question="Review the prepared reply. This is the last reminder.",
            goal=thread(s["owner"], s["room"], s["goal"]),
        )
        return {}

    def verify(s):
        d = decision(c, s["request_id"])
        if d["type"] != "approve":
            # A request left past its time is closed by the host, not refused by the user.
            expired = d.get("message") == "expired"
            return dict(
                outcome="expired" if expired else "rejected",
                done=s["done"] + ["verify"],
            )
        r = receipt(c, s["request_id"])
        follow = (r or {}).get("result") or {}
        if r and r["state"] == "blocked" and follow.get("replacement"):
            # The phone did not confirm the run, so the host asked again: wait on that request, as for an edited draft.
            return dict(
                request_id=follow["replacement"],
                done=[x for x in s["done"] if x != "wait"],
            )
        if r is None or r["state"] not in SETTLED:
            # Done only after the receipt is read again and says so.
            answer = interrupt(
                dict(wait="result", request=s["request_id"], revision=s["revision"])
            )
            return dict(replan=answer.get("kind") == "revision")
        return dict(outcome=r["state"], done=s["done"] + ["verify"])

    def finish(s):
        g = thread(s["owner"], s["room"], s["goal"])
        completed = receipt(c, s["request_id"]) if s.get("outcome") == "done" else None
        titles = dict(
            done=reply_result_title((completed or {}).get("result")),
            budget="Work stopped after repeated changes. Review this item manually.",
            unknown="Could not confirm the result. No retry was sent.",
            rejected="You rejected the reply. Work stopped.",
            expired="The approval expired. Nothing was sent.",
            resolved="You replied directly. This task is complete.",
        )
        if s.get("outcome") in titles and s["room"] != PERSONAL:
            # The owner hears it once, from the personal goal. A room gets its own line in its own history.
            from lounge import rooms

            rooms.post(
                c,
                s["room"],
                "lounge",
                f"goal-finish:{s['goal']}:{s.get('revision')}:{s['outcome']}",
                titles[s["outcome"]],
                goal_id=s["goal"],
                revision=s.get("revision"),
            )
        elif s.get("outcome") in titles:
            card_once(
                c,
                f"goal-finish:{g}:{s.get('revision')}:{s['outcome']}",
                s.get("event_id"),
                title=titles[s["outcome"]],
                goal=g,
            )
        CottageStore(c).put(
            ("goals", s["owner"], s["room"]),
            s["goal"],
            dict(
                room=s["room"],
                object_key=s["object_key"],
                outcome=s.get("outcome"),
                revision=s.get("revision"),
                at=stamp(),
            ),
        )
        return {}

    def after(name):
        def route(s):
            if s.get("outcome"):
                return "finish"
            if s.get("replan"):
                return "plan"
            if name == "wait":
                if "wait" in s["done"]:
                    return "verify"
                if s["request_id"] in s.get("reminded", []) and not reminded_card(s):
                    return "remind"
                return "wait"
            if name == "propose" and "propose" not in s["done"]:
                return "propose"
            if name == "verify" and "wait" not in s["done"]:
                return "wait"
            if name == "verify" and "verify" not in s["done"]:
                return "verify"
            return dict(plan="read", read="propose", propose="wait", verify="finish")[
                name
            ]

        return route

    def reminded_card(s):
        return bool(
            c.q(
                "SELECT 1 FROM bridge_queue WHERE kind='card' AND json_extract(body_json,'$.id')=?",
                "goal-remind:" + s["request_id"],
            )
        )

    g = StateGraph(Goal)
    for name, fn in [
        ("plan", plan),
        ("read", read),
        ("propose", propose),
        ("wait", wait),
        ("remind", remind),
        ("verify", verify),
        ("finish", finish),
    ]:
        g.add_node(name, fn)
    g.set_entry_point("plan")
    for name in ("plan", "read", "propose", "wait", "verify"):
        g.add_conditional_edges(name, after(name))
    g.add_edge("remind", "wait")
    g.add_edge("finish", END)
    return g.compile(checkpointer=CottageCheckpointSaver(c), store=CottageStore(c))


def graph(c):
    if not hasattr(c, "goal_graph"):
        c.goal_graph = build_goal_graph(c)
    return c.goal_graph


def signal(c, s, wanted, now, asked=True):
    """What changed in the ledger for the step a goal waits on, or None to leave it asleep. asked=False says no
    request was added since the goal last looked, so a goal waiting for one need not look for it again."""
    h = head(c, s["object_key"])
    if h and h["revision"] != wanted.get("revision"):
        return dict(kind="revision")
    if wanted["wait"] == "decision" and (d := decision(c, wanted["request"])):
        if d["type"] == "edit":
            return dict(kind="decision", request=wanted["request"])
    if wanted["wait"] == "request" and asked and current_request(c, s["event_id"]):
        return dict(kind="request")
    if wanted["wait"] == "decision":
        if decision(c, wanted["request"]):
            return dict(kind="decision", request=wanted["request"])
        if when(now) >= when(wanted["due"]) and wanted["request"] not in s.get(
            "reminded", []
        ):
            return dict(kind="tick", at=now)
    if wanted["wait"] == "result":
        r = receipt(c, wanted["request"])
        if r and r["state"] in SETTLED:
            return dict(kind="result")
    return None


@untraced
def start(c, object_key, room=PERSONAL, owner=OWNER, budget=BUDGET):
    if room != PERSONAL:
        c.q(
            "INSERT OR IGNORE INTO room_goals VALUES(?,?,?,?)",
            room,
            owner,
            object_key,
            stamp(),
        )
    g = dict(
        owner=owner, room=room, goal=object_key, object_key=object_key, budget=budget
    )
    if graph(c).get_state(config(g)).values:
        return False
    graph(c).invoke(g, config(g))
    return True


def followed(c):
    """Every goal the ledger keeps: the owner's personal one for each commitment, and each room's own."""
    out = [
        (owner, PERSONAL, key)
        for owner, key in c.q(
            "SELECT owner,object_key FROM object_heads ORDER BY owner,object_key"
        )
    ]
    out += [
        (owner, room, key)
        for room, owner, key in c.q(
            "SELECT room_id,owner,object_key FROM room_goals ORDER BY created_at,room_id"
        )
    ]
    return out


# Per ledger: each finished goal with the head revision and checkpoint it finished at, and each waiting goal with what
# it waits on, kept while its checkpoint stays the same. A host runs a cycle every half second; without these, every
# cycle would read every goal's checkpoint again. Both are checked against the checkpoints themselves, so a goal
# another process removed, such as by forgetting its commitment, starts again when the commitment comes back.
SEEN = {}


def marks(c):
    """Each started goal's latest checkpoint and its count of pending writes. Any process that moves a goal changes
    its mark, so a goal whose mark is unchanged still waits on exactly what it waited on."""
    latest = dict(c.q("SELECT thread,max(id) FROM checkpoints GROUP BY thread"))
    writes = dict(c.q("SELECT thread,count(*) FROM checkpoint_writes GROUP BY thread"))
    return {t: (cid, writes.get(t, 0)) for t, cid in latest.items()}


@untraced
def advance(c, now=None):
    """Starts a goal for every open commitment and moves each goal on by what the ledger shows. Safe to repeat."""
    now = now or stamp()
    finished, asleep = SEEN.setdefault((str(c.file), id(c)), ({}, {}))
    heads = {
        (owner, key): rev
        for owner, key, rev in c.q("SELECT owner,object_key,revision FROM object_heads")
    }
    seen = marks(c)
    began = False
    for owner, key in c.q(
        "SELECT owner,object_key FROM object_heads WHERE status='open'"
    ):
        # Started means a checkpoint exists, whoever made it and whatever this process saw before.
        if thread(owner, PERSONAL, key) not in seen:
            began |= start(c, key, owner=owner)
    if began:
        seen = marks(c)
    # A live event's requests are only ever added, never removed, so a goal waiting for one looks again only after its
    # own event's count grew. Counted per event, in one read per cycle: a ledger-wide mark such as the highest rowid
    # can stay the same when forgetting removed the last request and SQLite gives the next one the same rowid.
    asked = {
        event: n
        for event, n in c.q(
            "SELECT event,count(*) FROM approval_requests WHERE event IS NOT NULL GROUP BY event"
        )
    }

    def requests(values):
        return asked.get(values.get("event_id"), 0)

    moved = []
    for owner, room, key in followed(c):
        goal = (owner, room, key)
        mark = seen.get(thread(owner, room, key))
        if mark is None:
            continue  # Not started: no checkpoint to read.
        if finished.get(goal) == (heads.get((owner, key)), mark):
            continue
        held = asleep.pop(goal, None)
        if (
            held
            and held[0] == mark
            and signal(c, held[1], held[2], now, asked=held[3] != requests(held[1]))
            is None
        ):
            # Still waiting, and the ledger shows nothing new for it: the deadline, a new revision, a decision,
            # a request or a result are all checked without reading the checkpoint again.
            asleep[goal] = (*held[:3], requests(held[1]))
            continue
        cfg = config(dict(owner=owner, room=room, goal=key))
        st = graph(c).get_state(cfg)
        if not st.values:
            continue
        if not st.next:
            finished[goal] = (heads.get((owner, key)), mark)
            # A finished goal opens again only when a newer revision arrives.
            h = head(c, key)
            if (
                h
                and h["revision"] != st.values.get("revision")
                and st.values.get("outcome") != "budget"
            ):
                graph(c).invoke(dict(replan=True), cfg)
                finished.pop(goal, None)
                moved.append(key)
            continue
        waits = [i.value for t in st.tasks for i in t.interrupts]
        if not waits:
            # The host stopped inside a step before it reached a wait. Every step reads before it waits, so
            # running it again from the last checkpoint repeats nothing.
            graph(c).invoke(None, cfg)
            moved.append(key)
        elif value := signal(c, st.values, waits[0], now):
            graph(c).invoke(Command(resume=value), cfg)
            moved.append(key)
        else:
            asleep[goal] = (mark, st.values, waits[0], requests(st.values))
    return moved


def status(c, room=None):
    """One line per goal for the command line: commitment, room, revision, outcome and remaining steps."""
    out = []
    for owner, r, key in followed(c):
        if room is not None and r != room:
            continue
        st = graph(c).get_state(config(dict(owner=owner, room=r, goal=key)))
        if st.values:
            v = st.values
            out.append(
                dict(
                    goal=thread(owner, r, key),
                    room=r,
                    revision=v.get("revision"),
                    outcome=v.get("outcome"),
                    waiting=[
                        i.value.get("wait") for t in st.tasks for i in t.interrupts
                    ],
                    plans=len(v.get("plans", [])),
                )
            )
    return out
