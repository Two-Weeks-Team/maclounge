"""A synthetic mail and calendar recipient for local tests. It is not a mail server or a calendar, and nothing it
receives leaves this machine.

It keeps every delivery by its idempotency key, counts each attempt, and can be told to take the next deliveries and
then answer too late, the way a response is lost on a real network.

Run: python recipient.py --home DIR --port N   (binds 127.0.0.1)
"""

import argparse
import json
import sqlite3
import threading
import time
from datetime import UTC, datetime
from pathlib import Path

from fastapi import FastAPI, Header, HTTPException

KINDS = {
    "mail": {"to", "subject", "body"},
    "events": {"title", "start", "end", "description"},
}


def create(home):
    home = Path(home)
    home.mkdir(mode=0o700, parents=True, exist_ok=True)
    db = sqlite3.connect(
        home / "recipient.db", check_same_thread=False, isolation_level=None
    )
    db.execute(
        "CREATE TABLE IF NOT EXISTS deliveries(key TEXT PRIMARY KEY, kind TEXT, body TEXT, attempts INTEGER, at TEXT)"
    )
    lock = threading.Lock()
    state = dict(lose=0, delay=3.0)
    app = FastAPI(title="synthetic-recipient")

    @app.post("/{kind}")
    def deliver(kind: str, body: dict, idempotency_key: str = Header()):
        if kind not in KINDS:
            raise HTTPException(404, "kind")
        if set(body) != KINDS[kind]:
            raise HTTPException(422, "fields")
        with lock:
            row = db.execute(
                "SELECT kind,body FROM deliveries WHERE key=?", (idempotency_key,)
            ).fetchone()
            text = json.dumps(body, ensure_ascii=False, sort_keys=True)
            if row and row != (kind, text):
                raise HTTPException(409, "conflict")
            if row:
                db.execute(
                    "UPDATE deliveries SET attempts=attempts+1 WHERE key=?",
                    (idempotency_key,),
                )
            else:
                at = datetime.now(UTC).isoformat()
                db.execute(
                    "INSERT INTO deliveries VALUES(?,?,?,1,?)",
                    (idempotency_key, kind, text, at),
                )
            lose = state["lose"] > 0
            state["lose"] -= lose
        if lose:
            time.sleep(
                state["delay"]
            )  # Stored, but the answer comes after the caller stopped waiting.
        return dict(id=idempotency_key, kind=kind)

    @app.get("/deliveries/{key}")
    def lookup(key: str):
        row = db.execute(
            "SELECT kind,body,attempts FROM deliveries WHERE key=?", (key,)
        ).fetchone()
        if row is None:
            raise HTTPException(404, "none")
        return dict(id=key, kind=row[0], body=json.loads(row[1]), attempts=row[2])

    @app.get("/deliveries")
    def all_deliveries():
        rows = db.execute(
            "SELECT key,kind,attempts FROM deliveries ORDER BY at"
        ).fetchall()
        return [dict(id=k, kind=kind, attempts=a) for k, kind, a in rows]

    @app.post("/control/lose")
    def lose(body: dict):
        state["lose"] = int(body.get("count", 1))
        return state

    return app


def main():
    import uvicorn

    p = argparse.ArgumentParser()
    p.add_argument("--home", required=True)
    p.add_argument("--port", type=int, required=True)
    a = p.parse_args()
    uvicorn.run(create(a.home), host="127.0.0.1", port=a.port, log_level="warning")


if __name__ == "__main__":
    main()
