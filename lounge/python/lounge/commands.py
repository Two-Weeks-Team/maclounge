import difflib
import json
import os
import tempfile
import time
import webbrowser
from pathlib import Path

from cottage.core import HOME, Core, canonical, require

from .controls import correct, forget, pref
from .graph.improve import improve
from .paths import ROOT
from .quality import evaluate, personas
from .runner import resolve, seed
from .sources import imported, share


def parser(sub):
    init = sub.add_parser("init")
    init.add_argument("--preset", type=int, choices=range(1, 5))
    sub.add_parser("watch")
    sub.add_parser("canvas")
    sub.add_parser("doctor")
    sub.add_parser("feeds")
    for name in ("cancel", "explain", "approve", "correct"):
        p = sub.add_parser(name)
        p.add_argument("id")
        if name == "approve":
            g = p.add_mutually_exclusive_group()
            g.add_argument("--edit", type=Path)
            g.add_argument("--reject")
        if name == "correct":
            p.add_argument("decision")
            p.add_argument("--note", default="")
    p = sub.add_parser("improve")
    p.add_argument("--flow", default="meeting")
    p.add_argument("--now", action="store_true")
    p = sub.add_parser("share")
    p.add_argument("value")
    p = sub.add_parser("import")
    p.add_argument("--file", type=Path, default=HOME / "import.json")
    p.add_argument("--mail", action="store_true")
    p.add_argument("--calendar", action="store_true")
    p.add_argument("--since", default="28d")
    p = sub.add_parser(
        "mcp", help="grant, revoke or show the local MCP mail and calendar reads"
    )
    p.add_argument("action", choices=["grant", "revoke", "status"])
    p.add_argument(
        "--account", help="the one account these reads are for, like gmail:work"
    )
    p = sub.add_parser(
        "suggest",
        help="suggest one still-open promise from this ledger to the Mac, under a room rule you confirmed",
    )
    p.add_argument("event", help="the id of an event in this ledger")
    p.add_argument("--rules", type=Path, required=True, help="the confirmed room rule, as JSON")
    p.add_argument("--person", required=True)
    p.add_argument("--focus", choices=["on", "off"], required=True)
    p = sub.add_parser("urgent", help="let a deadline within 30 minutes through focus")
    p.add_argument("state", choices=["on", "off", "status"])
    p = sub.add_parser("skills", help="the packaged Agent Skills a run may use")
    p.add_argument("state", choices=["status", "restore"])
    p.add_argument("name", nargs="?")
    p = sub.add_parser("forget")
    g = p.add_mutually_exclusive_group(required=True)
    g.add_argument("--all", action="store_true")
    g.add_argument("--event")
    p = sub.add_parser("eval")
    p.add_argument("--out", type=Path)
    p.add_argument("--add")
    # Send the checked traces of synthetic events to the allowed LangSmith project; refused without an explicit opt-in.
    p.add_argument("--push", action="store_true")
    # langsmith-local: fix R01-R09 results in one process, score them with AgentEvals in another, uploading nothing.
    p.add_argument(
        "--engine",
        choices=["replay-metrics", "langsmith-local"],
        default="replay-metrics",
    )
    for name, ops in (
        ("graph", "list history show rollback export import diff edit"),
        ("proposals", "list show approve reject edit"),
        ("prefs", "list confirm reject"),
    ):
        p = sub.add_parser(name)
        p.add_argument("op", choices=ops.split(), default="list", nargs="?")
        p.add_argument("id", nargs="?")
        p.add_argument("--reason", default="")
        p.add_argument("--to", type=int)
        p.add_argument("--version", type=int)
        p.add_argument("--file", type=Path)


def execute(c, a):
    cmd = a.cmd
    if cmd == "init":
        path = HOME / "AGENTS.md"
        if not path.exists():
            if a.preset:
                text = personas()[a.preset - 1]
            else:
                target = input("Role (leave blank for presets) ").strip()
                if target:
                    text = (
                        personas()[0]
                        .replace("1인 창업자", target)
                        .replace("AI 제품 지원사업", input("Goal "))
                        .replace("집중 중에는 보류", input("Preference "))
                    )
                else:
                    text = personas()[
                        int(
                            input(
                                "1 Founder · 2 Researcher · 3 Developer · 4 Team lead "
                            )
                            or "1"
                        )
                        - 1
                    ]
            path.write_text(text)
        return str(path)
    if cmd == "suggest":
        from .notify_policy import suggest

        return suggest(
            c,
            a.event,
            person=a.person,
            rules=json.loads(a.rules.read_text()),
            focused=a.focus == "on",
        )
    if cmd == "mcp":
        from .connections import grant_mcp, mcp_grant, revoke_mcp

        if a.action == "grant":
            return grant_mcp(c, a.account)
        if a.action == "revoke":
            return revoke_mcp(c)
        grant = mcp_grant(c)
        return grant and dict(grant, fingerprint=grant["fingerprint"][:12])
    if cmd == "urgent":
        from .sources import set_urgent, urgent_enabled

        if a.state != "status":
            set_urgent(c, a.state == "on")
        return dict(urgent=urgent_enabled(c))
    if cmd == "skills":
        from . import skills

        restored = skills.restore(c, a.name) if a.state == "restore" else []
        return dict(skills.status(c), restored=restored)
    if cmd == "feeds":
        from .connections import refresh

        require(os.getenv("LOUNGE_FEEDS"), "LOUNGE_FEEDS required")
        return dict(new=refresh(c))
    if cmd == "doctor":
        from .connections import model_status

        return dict(
            backend=c.backend,
            socket=(HOME / "cottaged.sock").is_socket(),
            model_configured=bool(os.getenv("LOUNGE_MODEL")),
            canvas=(ROOT / "canvas/dist/index.html").exists(),
            model=model_status(),
            feeds_configured=bool(os.getenv("LOUNGE_FEEDS")),
            mcp_configured=bool(os.getenv("LOUNGE_MCP_URL")),
            tracing=False,
            home=str(HOME),
        )
    if cmd == "share":
        return c.ingest(share(a.value))
    if cmd == "import":
        rows = imported(a.file, a.since, a.mail, a.calendar)
        return [c.ingest(e)[0] for e in rows]
    if cmd == "canvas":
        from .server import token_for

        return webbrowser.open("http://127.0.0.1:7788/canvas/#" + token_for(c))
    if cmd == "watch":
        cursor = 0
        while True:
            for row in c.next_bridge(cursor):
                cursor = row["seq"]
                if row["type"] in (
                    "card",
                    "approval_request",
                    "receipt",
                    "proposal",
                    "error",
                ):
                    print(canonical(row), flush=True)
            time.sleep(0.5)
    if cmd == "eval":
        if getattr(a, "push", False):
            from . import trace_export

            why = trace_export.push_allowed()
            require(why is None, f"push refused: {why}")
            from langsmith import Client

            queued, refused = [], {}
            for (eid,) in c.q("SELECT id FROM events ORDER BY rowid"):
                try:
                    queued.append(trace_export.export(c, eid)["run"])
                except trace_export.Refused as r:
                    refused[r.code] = refused.get(r.code, 0) + 1
            sent = trace_export.flush(c, trace_export.langsmith_transport(Client()))
            return dict(
                queued=len(queued),
                sent=len(sent),
                refused=refused,
                status=trace_export.status(c),
            )
        if a.add:
            from .quality import observe

            event = share(a.add)
            expected = input("Expected decision ")
            require(expected in ("act", "ask", "hold", "silent"))
            require(os.getenv("LOUNGE_MODEL"), "new examples require configured model")
            with tempfile.TemporaryDirectory() as folder:
                db = Core(Path(folder) / "eval.db")
                seed(db)
                (Path(folder) / "AGENTS.md").write_text(
                    (HOME / "AGENTS.md").read_text()
                )
                res = observe(db, event, expected, "live")
            with (HOME / "extra.jsonl").open("a") as f:
                f.write(canonical(dict(event=event, result=res)) + "\n")
            return res
        folder = a.out or tempfile.mkdtemp(dir=HOME)
        if a.engine == "langsmith-local":
            from .evaluation import run_local

            report = run_local(folder)
            summary = {
                k: report[k] for k in ("count", "passed", "totals", "controls_caught")
            }
            require(
                report["passed"] == report["count"] and report["controls_caught"],
                "local evaluation failed",
            )
            return dict(path=str(folder), evaluation=summary)
        return dict(path=str(folder), metrics=evaluate(folder))
    if cmd == "forget":
        waiting = forget(c, a.event)
        # A locked or unreadable ledger copy in backups keeps the record until the next forget can reach it.
        return dict(deleted=True, backups_waiting=waiting) if waiting else "deleted"
    if cmd == "explain":
        return c.get("verdicts", a.id)
    if cmd == "correct":
        return correct(c, a.id, a.decision, a.note)
    if cmd == "prefs":
        return (
            c.data("SELECT data FROM preferences")
            if a.op == "list"
            else pref(c, a.id, a.op)
        )
    if cmd == "cancel":
        return c.cancel(a.id)
    if cmd == "approve":
        r = c.get("approval_requests", a.id)
        if a.edit:
            return resolve(c, r, "edit", edited_args=json.loads(a.edit.read_text()))
        return resolve(
            c, r, "approve" if a.reject is None else "reject", message=a.reject or ""
        )
    if cmd == "improve":
        return improve(c, a.flow)
    if cmd == "proposals":
        if a.op == "list":
            return c.pending_proposals()
        if a.op == "show":
            return c.get("graph_proposals", a.id)
        return c.decide_proposal(
            a.id, a.op, json.loads(a.file.read_text()) if a.file else None, a.reason
        )
    if cmd == "graph":
        if a.op == "list":
            return [f for (f,) in c.q("SELECT DISTINCT flow_id FROM graph_versions")]
        if a.op == "history":
            return c.list_graph_versions(a.id)
        if a.op == "rollback":
            return c.rollback(a.id, a.to, a.reason or "rollback")
        if a.op in ("import", "edit"):
            spec = json.loads((a.file or Path(a.id)).read_text())
            flow = spec["id"]
            if a.op == "edit":
                require(flow == a.id)
            return c.put_graph_version(
                flow, spec, a.version or len(c.list_graph_versions(flow))
            )
        spec = (
            c.graph_version(a.id, a.version) if a.version else c.active_graph(a.id)
        )["spec"]
        if a.op == "diff":

            def lines(s):
                return json.dumps(s, ensure_ascii=False, indent=2).splitlines()

            return list(
                difflib.unified_diff(
                    lines(spec), lines(c.graph_version(a.id, a.to)["spec"])
                )
            )
        return spec
    raise ValueError(cmd)
