import re

from cottage.core import canonical, scrub, sha, stamp

from lounge import trajectory

from .spec import expr


def write_private(c, parts, content):
    """Write content under the ledger's own home, in folders only its owner can open. Returns the path."""
    path = c.home.joinpath(*parts)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    path.write_text(content)
    return path


def local_step(c, n, s):
    e = s["event"]
    eid = e["id"]
    ty = n["type"]
    p = n["params"]
    env = {**e["payload"], **s}
    reason = None
    if (
        ty == "attention"
        and e["kind"] == "page_dwell"
        and e["payload"].get("seconds", 0) < p["min_dwell_s"]
    ):
        reason = "user_pref"
    if ty == "filter" and not expr(p["if"], env):
        reason = "ineligible"
    if ty == "dedupe" and (key := expr(p["key"], env)):
        count, unit = re.fullmatch(r"(\d+)([smhd])", p["window"]).groups()
        since = stamp(seconds=-int(count) * dict(s=1, m=60, h=3600, d=86400)[unit])
        with c.tx():
            args = (s["flow"], sha(canonical(key)))
            earlier = c.q(
                "SELECT event FROM seen WHERE flow=? AND key=? AND at>=? AND event!=?",
                *args,
                since,
                eid,
            )
            # A newer revision of the same item is not a repeat of the older one.
            if earlier and not c.q(
                "SELECT 1 FROM revisions a JOIN revisions b ON a.owner=b.owner AND a.object_key=b.object_key"
                " WHERE a.event_id=? AND b.event_id=? AND b.revision>a.revision",
                earlier[0][0],
                eid,
            ):
                reason = "duplicate"
            else:
                c.q("INSERT OR REPLACE INTO seen VALUES(?,?,?,?)", *args, stamp(), eid)
    if reason or ty in ("draft", "read"):
        tool = p.get("tool", "read_calendar" if ty == "draft" else "read_prior_state")
        text = e["payload"].get(tool, e["payload"].get("text", e["subject"]))
        ev = c.add_evidence(dict(event_id=eid, source_ref=tool, excerpt=text))
        if not reason:
            trajectory.local(
                c, eid, s["run_id"], n["id"], tool, p, dict(evidence_id=ev["id"])
            )
        if ty == "read":
            return dict(s, evidence=ev)
        if reason or not s.get("verdict"):
            v = c.record_verdict(
                dict(
                    event_id=eid,
                    flow_id=s["flow"],
                    version=s["version"],
                    node_id=n["id"],
                    run_id=s["run_id"],
                    decision="silent" if reason else "act",
                    evidence_ids=[ev["id"]],
                    reason_code=reason or "user_pref",
                    rationale="Skipped by workflow conditions"
                    if reason
                    else "Saved meeting notes only.",
                )
            )
            s = dict(s, verdict=v, decision=v["decision"])
        if reason:
            c.enqueue_bridge("cat_state", dict(state="sleep"), eid)
            return dict(s, stop=True)
        vid = s["verdict"]["id"]
        content = scrub(
            e["subject"] + "\n" + text + "\n" + e["payload"].get("read_mail", "")
        )[0]
        write_private(c, ("drafts", vid, "note.md"), content)
        c.add(
            "drafts",
            eid,
            dict(
                verdict_id=vid,
                type="note",
                path="/drafts/" + vid + "/note.md",
                sha256=sha(content),
            ),
        )
        trajectory.local(
            c, eid, s["run_id"], n["id"], "write_draft", dict(kind="note"), dict(id=vid)
        )
    return s
