import shutil

from cottage.core import canonical, require, scrub, sha, stamp

from .paths import DATA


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
    root = c.path.parent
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


def forget(c, event=None):
    root = c.path.parent
    with c.tx():
        events = [event] if event else [x for (x,) in c.q("SELECT id FROM events")]
        for eid in events:
            t = c.trace(eid)
            require(
                not any(r["state"] == "executing" for r in t["receipts"]), "executing"
            )
            for v in t["verdicts"]:
                path = root / "drafts" / v["id"]
                if path.is_dir():
                    shutil.rmtree(path)
            for r in t["receipts"]:
                for folder, suffix in (
                    ("mock", ".json"),
                    ("outbox", ".eml"),
                    ("outbox", ".ics"),
                ):
                    (root / folder / (r["idempotency_key"] + suffix)).unlink(
                        missing_ok=True
                    )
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
            c.q("DELETE FROM events WHERE id=?", eid)
        if event is None:
            for table in "store_items graph_proposals graph_proposal_decisions bridge_queue signals preferences timers seen inbox checkpoints checkpoint_writes".split():
                c.q("DELETE FROM " + table)
            for name in ("smtp.jsonl", "extra.jsonl"):
                (root / name).unlink(missing_ok=True)
        if (root / "profile.md").exists():
            profile(c)
    c.q("PRAGMA wal_checkpoint(TRUNCATE)")
