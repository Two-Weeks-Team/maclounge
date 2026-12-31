//! Revisions of a commitment. Mirrors python/cottage/revisions.py; the identity comes from there.
use super::{hash, id, ledger::field, now, Core};
use anyhow::{Context, Result};
use rusqlite::{params, OptionalExtension};
use serde_json::{json, Value};

const OWNER: &str = "local";
const QUESTION: &str = "이 내용이 어느 약속을 바꾸는지 확인해 주세요.";

struct Head {
    revision: i64,
    event_id: String,
    semantic: String,
    version: Option<i64>,
    message_id: Option<String>,
}

fn text(v: &Value) -> Option<&str> {
    v.as_str()
}

fn head(c: &Core, key: &str) -> Result<Option<Head>> {
    Ok(c.0
        .query_row(
            "SELECT h.revision,h.event_id,r.semantic_hash,r.source_version,e.data FROM object_heads h \
             JOIN revisions r ON r.owner=h.owner AND r.object_key=h.object_key AND r.revision=h.revision \
             JOIN events e ON e.id=h.event_id WHERE h.owner=? AND h.object_key=?",
            params![OWNER, key],
            |r| {
                let data: String = r.get(4)?;
                let version: Option<String> = r.get(3)?;
                Ok(Head {
                    revision: r.get(0)?,
                    event_id: r.get(1)?,
                    semantic: r.get(2)?,
                    version: version.and_then(|v| v.parse().ok()),
                    message_id: serde_json::from_str::<Value>(&data)
                        .ok()
                        .and_then(|d| d["payload"]["message_id"].as_str().map(str::to_owned)),
                })
            },
        )
        .optional()?)
}

/// One of unchanged, revised, resolved, older, ambiguous.
fn classify(previous: Option<&Head>, i: &Value) -> &'static str {
    let Some(p) = previous else { return "revised" };
    let semantic = i["semantic"].as_str() == Some(p.semantic.as_str());
    if let (Some(a), Some(b)) = (p.version, i["version"].as_i64()) {
        if b < a {
            return "older";
        }
        if b == a {
            return if semantic { "unchanged" } else { "ambiguous" };
        }
        // The provider counts a change the kept fields do not show: a new revision, so what was scheduled on the
        // older one stops and the latest source is read again.
        if i["sent_by_owner"] != true {
            return "revised";
        }
    }
    if semantic {
        return "unchanged";
    }
    if i["sent_by_owner"] == true {
        let answers =
            text(&i["in_reply_to"]).is_some() && text(&i["in_reply_to"]) == p.message_id.as_deref();
        return if answers { "resolved" } else { "ambiguous" };
    }
    "revised"
}

fn strings(c: &Core, sql: &str, args: &[&dyn rusqlite::ToSql]) -> Result<Vec<String>> {
    let mut stmt = c.0.prepare(sql)?;
    let rows = stmt.query_map(args, |r| r.get::<_, String>(0))?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

fn linked(c: &Core, account: &str, message: &str) -> Result<Vec<String>> {
    let mut keys = strings(
        c,
        "SELECT object_key FROM commitment_links WHERE owner=? AND source_account=? AND message_id=? ORDER BY object_key",
        &[&OWNER, &account, &message],
    )?;
    let own = format!("mail:{account}:{message}");
    if keys.is_empty()
        && !strings(
            c,
            "SELECT object_key FROM object_heads WHERE owner=? AND object_key=?",
            &[&OWNER, &own],
        )?
        .is_empty()
    {
        keys.push(own);
    }
    Ok(keys)
}

/// The newest event with this UID and occurrence in the mail's own account, or in a Gmail account's Google
/// Calendar of the same name; see calendar_heads in revisions.py.
fn calendar(c: &Core, account: &str, uid: &str, occurrence: Option<&str>) -> Result<Vec<String>> {
    let paired = match account.split_once(':') {
        Some(("gmail", name)) => format!("google:{name}"),
        _ => account.to_owned(),
    };
    let tail = format!("{uid}/{}#", occurrence.unwrap_or(""));
    strings(c, "WITH x AS (SELECT h.object_key k,h.updated_at u,CASE WHEN json_type(e.data,'$.payload.source_account')='text' AND instr(substr(json_extract(e.data,'$.payload.source_account'),2),':')>0 THEN json_extract(e.data,'$.payload.source_account') ELSE 'local:me' END a FROM object_heads h JOIN events e ON e.id=h.event_id WHERE h.owner=? AND h.object_key LIKE 'calendar:%') SELECT k FROM x WHERE a IN (?,?) AND substr(k,1,length('calendar:'||a||':'||?))='calendar:'||a||':'||? ORDER BY u DESC LIMIT 1", &[&OWNER, &account, &paired, &tail, &tail])
}

fn resolve(c: &Core, i: &Value) -> Result<(Vec<String>, Option<&'static str>)> {
    let own = field(i, "object_key")?.to_owned();
    // Courtesy never places itself on a commitment: it neither revises one nor asks which one it changes.
    if i["courtesy"] == true {
        return Ok((vec![own], None));
    }
    let Some(message) = text(&i["message_id"]) else {
        return Ok((vec![own], None));
    };
    let account = field(i, "account")?;
    let known = linked(c, account, message)?;
    if !known.is_empty() {
        return Ok((known, None));
    }
    if let Some(uid) = text(&i["calendar_uid"]) {
        let keys = calendar(c, account, uid, text(&i["occurrence"]))?;
        if !keys.is_empty() {
            return Ok((keys, Some("calendar_uid")));
        }
    }
    if let Some(parent) = text(&i["in_reply_to"]) {
        let keys = linked(c, account, parent)?;
        if !keys.is_empty() {
            return Ok((keys, Some("reply_ref")));
        }
    }
    if let Some(thread) = text(&i["thread_id"]) {
        let mut keys = strings(
            c,
            "SELECT DISTINCT object_key FROM commitment_links WHERE owner=? AND source_account=? AND thread_id=? ORDER BY object_key",
            &[&OWNER, &account, &thread],
        )?;
        if !keys.is_empty() {
            keys.push(own);
            return Ok((keys, None));
        }
    }
    Ok((vec![own], None))
}

pub(crate) fn withdraw_suggestions(c: &Core, event: &str) -> Result<()> {
    for id in strings(
        c,
        "DELETE FROM bridge_queue WHERE event=? AND kind='card' AND json_extract(body_json,'$.id') GLOB 'suggest-*' RETURNING json_extract(body_json,'$.id')",
        &[&event],
    )? {
        c.queue("decided", &json!({"id":id}), event)?;
    }
    Ok(())
}

fn supersede(c: &Core, key: &str, keep: &str, verdict: &str) -> Result<()> {
    let at = now();
    for event in strings(
        c,
        "SELECT event_id FROM revisions WHERE owner=? AND object_key=? AND event_id!=?",
        &[&OWNER, &key, &keep],
    )? {
        withdraw_suggestions(c, &event)?;
        let mut closed = false;
        for raw in strings(
            c,
            "SELECT a.data FROM approval_requests a LEFT JOIN approval_decisions d ON d.id=a.id WHERE a.event=? AND d.id IS NULL",
            &[&event],
        )? {
            let r: Value = serde_json::from_str(&raw)?;
            let decision = json!({"request_id":r["id"],"digest":r["digest"],"type":"needs_review","at":at,"device":"host","message":verdict});
            c.0.execute(
                "INSERT INTO approval_decisions VALUES(?,?,?)",
                params![field(&r, "id")?, event, decision.to_string()],
            )?;
            c.queue("decided", &json!({"request_id":r["id"]}), &event)?;
            closed = true;
        }
        for raw in strings(
            c,
            "SELECT data FROM receipts WHERE event=? AND json_extract(data,'$.state')='pending_undo'",
            &[&event],
        )? {
            let mut rec: Value = serde_json::from_str(&raw)?;
            rec["state"] = json!("blocked");
            rec["result"] = json!({"reason":verdict});
            c.0.execute("UPDATE receipts SET data=? WHERE id=?", params![rec.to_string(), field(&rec, "id")?])?;
            c.queue("receipt", &rec, &event)?;
        }
        // The older revision waits for nothing now: its task leaves the cat, unless something of it still runs.
        let running: i64 = c.0.query_row(
            "SELECT count(*) FROM receipts WHERE event=? AND json_extract(data,'$.state') IN ('pending_undo','executing')",
            [&event],
            |x| x.get(0),
        )?;
        if closed && running == 0 {
            c.queue("cat_state", &json!({"state":"sleep"}), &event)?;
        }
        c.0.execute("DELETE FROM timers WHERE event=?", [&event])?;
    }
    Ok(())
}

fn record(
    c: &Core,
    event: &str,
    key: &str,
    rev: i64,
    verdict: &str,
    version: &Value,
    semantic: &str,
) -> Result<()> {
    let at = now();
    let seq: i64 =
        c.0.query_row("SELECT coalesce(max(seq),0)+1 FROM revisions", [], |r| {
            r.get(0)
        })?;
    let status = match verdict {
        "resolved" => "resolved",
        "ambiguous" => "ambiguous",
        _ => "open",
    };
    c.0.execute(
        "INSERT INTO object_heads VALUES(?,?,?,?,?,?) ON CONFLICT(owner,object_key) DO UPDATE SET \
         revision=excluded.revision,event_id=excluded.event_id,status=excluded.status,updated_at=excluded.updated_at",
        params![OWNER, key, rev, event, status, at],
    )?;
    c.0.execute(
        "INSERT INTO revisions VALUES(?,?,?,?,?,?,?,?,?)",
        params![
            OWNER,
            key,
            rev,
            event,
            version.as_i64().map(|v| v.to_string()),
            semantic,
            verdict,
            seq,
            at
        ],
    )?;
    Ok(())
}

fn evidence(c: &Core, event: &str, excerpt: &str) -> Result<Value> {
    c.add_evidence(json!({"event_id":event,"source_ref":"local","excerpt":excerpt}))
}

fn link(c: &Core, i: &Value, key: &str, evidence: &Value, basis: &str) -> Result<()> {
    c.0.execute(
        "INSERT OR IGNORE INTO commitment_links VALUES(?,?,?,?,?,?,?,?)",
        params![
            OWNER,
            field(i, "account")?,
            text(&i["thread_id"]),
            field(i, "message_id")?,
            key,
            field(evidence, "id")?,
            basis,
            now()
        ],
    )?;
    Ok(())
}

pub(crate) fn ingest(c: &Core, mut e: Value) -> Result<Value> {
    let i = e["identity"].clone();
    let semantic = field(&i, "semantic")?.to_owned();
    let (keys, basis) = resolve(c, &i)?;
    let single = keys.len() == 1;
    let key = if single {
        keys[0].clone()
    } else {
        field(&i, "object_key")?.to_owned()
    };
    let mut prev = head(c, &key)?;
    if prev.is_none() && i["legacy"].is_object() {
        let old = &i["legacy"];
        record(
            c,
            field(old, "event_id")?,
            &key,
            1,
            "revised",
            &old["version"],
            field(old, "semantic")?,
        )?;
        prev = head(c, &key)?;
    }
    let verdict = if single {
        classify(prev.as_ref(), &i)
    } else {
        "ambiguous"
    };
    if matches!(verdict, "unchanged" | "older") {
        let p = prev.context("head")?;
        let orig: Value = c.get("events", &p.event_id)?;
        let ev = evidence(c, &p.event_id, "Already received")?;
        if let (Some(b), Some(_)) = (basis, text(&i["message_id"])) {
            link(c, &i, &key, &ev, b)?;
        }
        let reason = if verdict == "unchanged" {
            "duplicate"
        } else {
            "older"
        };
        c.record_verdict(json!({"event_id":p.event_id,"decision":"silent","reason_code":reason,"rationale":"이미 처리한 항목입니다.","evidence_ids":[ev["id"]],"run_id":id()}))?;
        return Ok(json!({"kind":"Duplicate","event":orig}));
    }
    let rev = prev.as_ref().map_or(1, |p| p.revision + 1);
    let mut versions = json!({});
    for row in c.query(
        "SELECT flow_id,max(version) FROM graph_versions GROUP BY flow_id",
        vec![],
    )? {
        versions[row[0].as_str().context("flow")?] = row[1].clone();
    }
    let dedupe = hash(&format!("{OWNER}|{key}|{rev}"));
    e["graph_versions"] = versions;
    e["dedupe_key"] = json!(dedupe);
    e["revision"] = json!({"object_key":key,"revision":rev,"verdict":verdict});
    let eid = field(&e, "id")?.to_owned();
    let done = matches!(verdict, "resolved" | "ambiguous");
    c.0.execute(
        "INSERT INTO events(id,dedupe_key,data,processed) VALUES(?,?,?,?)",
        params![eid, dedupe, e.to_string(), done as i64],
    )?;
    record(c, &eid, &key, rev, verdict, &i["version"], &semantic)?;
    for k in &keys {
        supersede(c, k, &eid, verdict)?;
    }
    if let Some(b) = basis {
        let reference = text(&i["calendar_uid"])
            .or(text(&i["in_reply_to"]))
            .unwrap_or("");
        let ev = evidence(c, &eid, &format!("{b} {reference}"))?;
        link(c, &i, &key, &ev, b)?;
    }
    if verdict == "resolved" {
        let ev = evidence(c, &eid, "Owner replied to the latest revision")?;
        c.record_verdict(json!({"event_id":eid,"decision":"silent","reason_code":"resolved","rationale":"이미 회신한 약속입니다.","evidence_ids":[ev["id"]],"run_id":id()}))?;
    }
    if verdict == "ambiguous" {
        let ev = evidence(c, &eid, "Several commitments or an unclear order")?;
        c.record_verdict(json!({"event_id":eid,"decision":"ask","question":QUESTION,"reason_code":"ambiguous","evidence_ids":[ev["id"]],"run_id":id()}))?;
        c.queue(
            "card",
            &json!({"id":eid,"title":QUESTION,"question":QUESTION,"event_id":eid}),
            &eid,
        )?;
    }
    Ok(json!({"kind":"New","event":e}))
}

/// False when event belongs to an older revision of its commitment.
pub(crate) fn current(c: &Core, event: &str) -> Result<bool> {
    let headed: Option<String> = c
        .0
        .query_row(
            "SELECT h.event_id FROM revisions r JOIN object_heads h ON h.owner=r.owner AND h.object_key=r.object_key WHERE r.event_id=?",
            [event],
            |r| r.get(0),
        )
        .optional()?;
    Ok(headed.is_none_or(|h| h == event))
}
