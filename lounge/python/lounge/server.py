import asyncio
import os
import secrets

from cottage.core import require, stamp
from fastapi import FastAPI, Request, WebSocket
from fastapi.responses import FileResponse, JSONResponse

from .graph.improve import replay
from .graph.spec import SCHEMAS
from .paths import ROOT


def token_for(c):
    p = c.home / "token"
    if not p.exists():
        try:
            with os.fdopen(
                os.open(p, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w"
            ) as f:
                f.write(secrets.token_urlsafe(32))
        except FileExistsError:
            pass
    token = p.read_text().strip()
    require(len(token) >= 32)
    return token


def app_for(c):
    token = token_for(c)
    app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)

    def valid(r):
        return secrets.compare_digest(
            r.headers.get("Authorization", "").encode(), ("Bearer " + token).encode()
        ) or secrets.compare_digest(
            r.cookies.get("lounge", "").encode(), token.encode()
        )

    def origin(r):
        return r.headers.get("origin") in (
            None,
            "http://127.0.0.1:7788",
        ) and r.headers.get("host") in ("127.0.0.1:7788", "testserver")

    @app.middleware("http")
    async def guard(request: Request, call_next):
        if not origin(request):
            return JSONResponse({}, 403)
        authorized = valid(request)
        if not authorized and not request.url.path.startswith("/canvas/"):
            return JSONResponse({}, 401)
        r = await call_next(request)
        if authorized:
            r.set_cookie("lounge", token, httponly=True, samesite="strict")
        r.headers["Cache-Control"] = "no-store"
        r.headers["X-Frame-Options"] = "DENY"
        r.headers["Content-Security-Policy"] = (
            "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self' ws://127.0.0.1:7788"
        )
        return r

    @app.exception_handler(ValueError)
    async def bad(request, exc):
        code = getattr(exc, "code", str(exc))
        return JSONResponse(
            dict(code=code, node_id=getattr(exc, "node_id", "")),
            409 if code == "stale" else 422,
        )

    @app.get("/flows")
    def flows():
        return [
            dict(
                id=f,
                name=a["spec"]["name"],
                active_version=a["version"],
                trigger=a["spec"]["trigger"],
            )
            for (f,) in c.q("SELECT DISTINCT flow_id FROM graph_versions")
            for a in [c.active_graph(f)]
        ]

    @app.post("/condition")
    def condition(body: dict):
        from .graph.spec import parse_condition

        return parse_condition(body.get("expr"))

    @app.get("/schemas")
    def schemas():
        return SCHEMAS

    @app.get("/flows/{flow}/versions")
    def versions(flow):
        return [
            {k: v for k, v in a.items() if k != "spec"}
            for a in c.list_graph_versions(flow)
        ]

    @app.get("/flows/{flow}/versions/{version}")
    def graph(flow, version: int):
        return c.graph_version(flow, version)["spec"]

    @app.put("/flows/{flow}")
    def save(flow, body: dict):
        return c.put_graph_version(flow, body, body.pop("base_version", None))

    @app.post("/flows/{flow}/rollback")
    def rollback(flow, body: dict):
        return c.rollback(
            flow, body.get("to_version", 0), body.get("reason", "rollback")
        )

    @app.get("/flows/{flow}/heat")
    def heat(flow, since: str = "7d"):
        return c.node_heat(
            flow,
            c.active_graph(flow)["version"],
            stamp(days=-7) if since == "7d" else since,
        )

    @app.get("/flows/{flow}/events")
    def events(flow):
        return [
            dict(id=e["id"], subject=e["subject"])
            for e in c.data("SELECT data FROM events ORDER BY rowid DESC LIMIT 200")
            if e["kind"] in c.active_graph(flow)["spec"]["trigger"]["event_kinds"]
        ]

    @app.post("/flows/{flow}/replay")
    def dry(flow, body: dict):
        v = body.get("version") or c.active_graph(flow)["version"]
        return replay(graph(flow, v), c.get("events", body.get("event_id")))

    @app.get("/proposals")
    def proposals(status: str = "pending"):
        if status == "pending":
            return c.pending_proposals()
        return c.data(
            "SELECT data FROM graph_proposals WHERE json_extract(data,'$.status')=?",
            status,
        )

    @app.get("/proposals/{id}")
    def proposal(id):
        return c.get("graph_proposals", id)

    @app.post("/proposals/{id}/decision")
    def decide(id, body: dict):
        v = c.decide_proposal(
            id, body.get("decision"), body.get("patch"), body.get("reason", "")
        )
        return dict(status=proposal(id)["status"], version=v and v["version"])

    # Each person's notification rule (notify_policy): read, save against a version, preview, restore, propose and
    # decide. A preview reads past events only; nothing is applied before an approval names its base version.
    from . import notify_policy as policy

    @app.get("/people/{person}/policy")
    def rule(person):
        return dict(
            current=policy.current(c, person), versions=policy.versions(c, person)
        )

    @app.put("/people/{person}/policy")
    def save_rule(person, body: dict):
        return policy.save(
            c,
            person,
            body.get("policy"),
            body.get("base_version"),
            "user",
            body.get("reason", ""),
        )

    @app.post("/people/{person}/policy/preview")
    def preview_rule(person, body: dict):
        return policy.preview(c, person, body.get("policy"))

    @app.post("/people/{person}/policy/restore")
    def restore_rule(person, body: dict):
        return policy.restore(
            c, person, body.get("to_version"), body.get("base_version")
        )

    @app.get("/people/{person}/policy/proposals")
    def rule_proposals(person):
        return policy.proposals(c, person)

    @app.post("/people/{person}/policy/proposals")
    def propose_rule(person, body: dict):
        return policy.propose(c, person, body.get("policy"), body.get("reason", ""))

    @app.post("/policy-proposals/{id}/decision")
    def decide_rule(id, body: dict):
        return policy.decide(c, id, body.get("decision"), body.get("reason", ""))

    @app.post("/people/{person}/labels")
    def label_rule(person, body: dict):
        return policy.label(c, person, body.get("event_id"), body.get("label"))

    @app.get("/people/{person}/policy/observed")
    def observed_rule(person, version: int):
        return policy.observed(c, person, version)

    @app.websocket("/live")
    async def live(ws: WebSocket):
        if not valid(ws) or not origin(ws):
            return await ws.close(code=1008)
        await ws.accept()
        cursor = c.q("SELECT coalesce(max(seq),0) FROM bridge_queue")[0][0]
        while True:
            try:
                await asyncio.wait_for(ws.receive_text(), 0.25)
            except asyncio.TimeoutError:
                pass
            except Exception:
                return
            for row in c.next_bridge(cursor):
                cursor = row["seq"]
                # "decided" also tells of approval requests; only a decided flow proposal goes to the canvas.
                if row["type"] in ("version", "proposal", "node_run") or (
                    row["type"] == "decided"
                    and (row.get("body") or {}).get("proposal_id")
                ):
                    await ws.send_json(row)

    @app.get("/canvas/{path:path}")
    def assets(path):
        base = (ROOT / "canvas/dist").resolve()
        f = (base / path).resolve()
        if not f.is_relative_to(base) or not f.is_file():
            f = base / "index.html"
        if not f.exists():
            return JSONResponse(dict(code="build canvas first"), 404)
        return FileResponse(f)

    return app
