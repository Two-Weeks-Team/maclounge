"""room-guest: a relay that lets an app answer one room task without reaching the host.

The host shares only the projected fields of a task, under a principal token it issues for one app account, for a
short time. The app has four tools: list_assignments, read_assignment, post_result and get_status. The relay keeps
its own store and never sees the host ledger. Every result is checked here (principal, task, grant epoch, expiry,
duplicate ID) and again by the host when it collects it.

Run: python room_guest.py --home DIR --port N   (binds 127.0.0.1; the host token is written to DIR/host-token)
"""

import argparse
import hashlib
import json
import secrets
import sqlite3
import threading
from datetime import UTC, datetime, timedelta
from pathlib import Path

from fastapi import FastAPI, HTTPException, Request

ANSWER_LIMIT = 4000
SCHEMA = """
CREATE TABLE IF NOT EXISTS principals(app TEXT, account TEXT, token_hash TEXT, expires_at TEXT,
  PRIMARY KEY(app, account));
CREATE TABLE IF NOT EXISTS assignments(id TEXT PRIMARY KEY, app TEXT, account TEXT, room_id TEXT, revision INTEGER,
  grant_epoch INTEGER, purpose TEXT, fields TEXT, expires_at TEXT, status TEXT, read_at TEXT);
CREATE TABLE IF NOT EXISTS results(seq INTEGER PRIMARY KEY AUTOINCREMENT, assignment_id TEXT, result_id TEXT,
  revision INTEGER, grant_epoch INTEGER, answer TEXT, at TEXT, collected INTEGER DEFAULT 0,
  UNIQUE(assignment_id, result_id));
CREATE TABLE IF NOT EXISTS relay(key TEXT PRIMARY KEY, value TEXT);
"""


def now():
    return datetime.now(UTC)


def iso(t):
    return t.isoformat(timespec="milliseconds").replace("+00:00", "Z")


def parse(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00"))


def digest(token):
    return hashlib.sha256(token.encode()).hexdigest()


def create(home, host_token):
    home = Path(home)
    home.mkdir(mode=0o700, parents=True, exist_ok=True)
    db = sqlite3.connect(
        home / "guest.db", check_same_thread=False, isolation_level=None
    )
    db.executescript(SCHEMA)
    lock = threading.Lock()
    app = FastAPI(title="room-guest")

    def q(sql, *args):
        return db.execute(sql, args).fetchall()

    def stopped():
        return bool(q("SELECT 1 FROM relay WHERE key='stopped'"))

    def bearer(request: Request):
        auth = request.headers.get("authorization", "")
        if not auth.startswith("Bearer "):
            raise HTTPException(401, "token")
        return auth[7:]

    def host(request: Request):
        if not secrets.compare_digest(bearer(request), host_token):
            raise HTTPException(401, "token")

    def principal(request: Request):
        rows = q(
            "SELECT app,account,expires_at FROM principals WHERE token_hash=?",
            digest(bearer(request)),
        )
        if not rows or parse(rows[0][2]) <= now() or stopped():
            raise HTTPException(401, "token")
        return rows[0][:2]

    def own(who, assignment_id):
        """The task, only for the principal it was shared with. Anyone else learns nothing, not even that it exists."""
        rows = q("SELECT * FROM assignments WHERE id=?", assignment_id)
        cols = [d[1] for d in db.execute("PRAGMA table_info(assignments)")]
        a = dict(zip(cols, rows[0])) if rows else None
        if a is None or (a["app"], a["account"]) != tuple(who):
            raise HTTPException(404, "assignment")
        if a["status"] == "open" and parse(a["expires_at"]) <= now():
            q("UPDATE assignments SET status='closed' WHERE id=?", assignment_id)
            a["status"] = "closed"
        return a

    # Host side ------------------------------------------------------------------------------------------------

    @app.post("/host/principal")
    def issue(body: dict, request: Request):
        """A token for one app account. An account that still holds a valid one keeps it, and the new task's time is
        added, so the user hands each app one token."""
        host(request)
        if stopped():
            raise HTTPException(409, "stopped")
        until = min(parse(body["until"]), now() + timedelta(hours=24))
        with lock:
            held = q(
                "SELECT expires_at FROM principals WHERE app=? AND account=?",
                body["app"],
                body["account"],
            )
            rotated = bool(held) and bool(body.get("rotate"))
            if held and parse(held[0][0]) > now() and not rotated:
                until = max(until, parse(held[0][0]))
                q(
                    "UPDATE principals SET expires_at=? WHERE app=? AND account=?",
                    iso(until),
                    body["app"],
                    body["account"],
                )
                return dict(token=None, expires_at=iso(until))
            token = secrets.token_urlsafe(32)
            q(
                "INSERT OR REPLACE INTO principals VALUES(?,?,?,?)",
                body["app"],
                body["account"],
                digest(token),
                iso(until),
            )
        return dict(token=token, expires_at=iso(until), rotated=rotated)

    @app.post("/host/share")
    def share(body: dict, request: Request):
        host(request)
        if stopped():
            raise HTTPException(409, "stopped")
        with lock:
            if q("SELECT 1 FROM assignments WHERE id=?", body["assignment_id"]):
                raise HTTPException(409, "shared")
            q(
                "INSERT INTO assignments VALUES(?,?,?,?,?,?,?,?,?,'open',NULL)",
                body["assignment_id"],
                body["app"],
                body["account"],
                body["room_id"],
                body["revision"],
                body["grant_epoch"],
                body["purpose"],
                json.dumps(body["fields"], ensure_ascii=False, sort_keys=True),
                body["expires_at"],
            )
        return dict(status="open")

    @app.get("/host/assignments/{assignment_id}")
    def held(assignment_id: str, request: Request):
        """Whether a share reached the relay, for a host whose answer was lost."""
        host(request)
        rows = q("SELECT status,read_at FROM assignments WHERE id=?", assignment_id)
        if not rows:
            return dict(status="absent", read=False)
        return dict(status=rows[0][0], read=bool(rows[0][1]))

    @app.post("/host/revoke")
    def revoke(body: dict, request: Request):
        host(request)
        rows = q("SELECT read_at FROM assignments WHERE id=?", body["assignment_id"])
        q(
            "UPDATE assignments SET status='closed' WHERE id=? AND status='open'",
            body["assignment_id"],
        )
        return dict(read=bool(rows and rows[0][0]))

    @app.post("/host/disconnect")
    def disconnect(request: Request):
        """Stop sharing: every token ends, open tasks close, and the host learns what was already read."""
        host(request)
        with lock:
            q("INSERT OR REPLACE INTO relay VALUES('stopped','1')")
            q("DELETE FROM principals")
            read = [
                r[0] for r in q("SELECT id FROM assignments WHERE read_at IS NOT NULL")
            ]
            closed = [r[0] for r in q("SELECT id FROM assignments WHERE status='open'")]
            q("UPDATE assignments SET status='closed' WHERE status='open'")
        return dict(closed=closed, read=read)

    @app.get("/host/results")
    def results(request: Request):
        host(request)
        rows = q(
            "SELECT seq,assignment_id,result_id,revision,grant_epoch,answer,at FROM results WHERE collected=0 ORDER BY seq"
        )
        keys = [
            "seq",
            "assignment_id",
            "result_id",
            "revision",
            "grant_epoch",
            "answer",
            "at",
        ]
        return [dict(zip(keys, r)) for r in rows]

    @app.post("/host/results/ack")
    def ack(body: dict, request: Request):
        host(request)
        for seq in body["seqs"]:
            q("UPDATE results SET collected=1 WHERE seq=?", seq)
        return dict(ok=True)

    # The four tools an app may call ------------------------------------------------------------------------------

    @app.post("/tools/list_assignments")
    def list_assignments(request: Request):
        who = principal(request)
        rows = q(
            "SELECT id,purpose,revision,expires_at FROM assignments WHERE app=? AND account=? AND status='open'",
            *who,
        )
        return [
            dict(assignment_id=i, purpose=p, revision=r, expires_at=e)
            for i, p, r, e in rows
            if parse(e) > now()
        ]

    @app.post("/tools/read_assignment")
    def read_assignment(body: dict, request: Request):
        a = own(principal(request), body["assignment_id"])
        if a["status"] != "open":
            raise HTTPException(410, "closed")
        q(
            "UPDATE assignments SET read_at=COALESCE(read_at,?) WHERE id=?",
            iso(now()),
            a["id"],
        )
        return dict(
            assignment_id=a["id"],
            room_id=a["room_id"],
            revision=a["revision"],
            grant_epoch=a["grant_epoch"],
            purpose=a["purpose"],
            fields=json.loads(a["fields"]),
            expires_at=a["expires_at"],
        )

    @app.post("/tools/post_result")
    def post_result(body: dict, request: Request):
        a = own(principal(request), body["assignment_id"])
        answer = body.get("answer")
        if not isinstance(answer, str) or not answer or len(answer) > ANSWER_LIMIT:
            raise HTTPException(422, "answer")
        with lock:
            same = q(
                "SELECT answer,revision FROM results WHERE assignment_id=? AND result_id=?",
                a["id"],
                body["result_id"],
            )
            if same:
                if same[0] != (answer, body["revision"]):
                    raise HTTPException(409, "conflict")
                return dict(status="stored", duplicate=True)
            if a["status"] != "open":
                raise HTTPException(410, "closed")
            if body.get("grant_epoch") != a["grant_epoch"]:
                raise HTTPException(409, "grant")
            q(
                "INSERT INTO results(assignment_id,result_id,revision,grant_epoch,answer,at) VALUES(?,?,?,?,?,?)",
                a["id"],
                body["result_id"],
                body["revision"],
                body["grant_epoch"],
                answer,
                iso(now()),
            )
            q("UPDATE assignments SET status='answered' WHERE id=?", a["id"])
        return dict(status="stored", duplicate=False)

    @app.post("/tools/get_status")
    def get_status(body: dict, request: Request):
        a = own(principal(request), body["assignment_id"])
        return dict(
            assignment_id=a["id"], status=a["status"], expires_at=a["expires_at"]
        )

    return app


def main():
    import os

    import uvicorn

    p = argparse.ArgumentParser()
    p.add_argument("--home", required=True)
    p.add_argument("--port", type=int, required=True)
    a = p.parse_args()
    home = Path(a.home)
    home.mkdir(mode=0o700, parents=True, exist_ok=True)
    token = secrets.token_urlsafe(32)
    path = home / "host-token"
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(token)
    uvicorn.run(create(home, token), host="127.0.0.1", port=a.port, log_level="warning")


if __name__ == "__main__":
    main()
