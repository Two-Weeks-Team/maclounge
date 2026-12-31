use super::{digest, hash, id, now, revision, scrub, Core};
use anyhow::{ensure, Context, Result};
use chrono::{Duration, SecondsFormat, Utc};
use rusqlite::params;
use serde_json::{json, Value};

pub(crate) fn field<'a>(v: &'a Value, k: &str) -> Result<&'a str> {
    v[k].as_str().context(format!("missing {k}"))
}
fn later(seconds: i64) -> String {
    (Utc::now() + Duration::seconds(seconds)).to_rfc3339_opts(SecondsFormat::Millis, true)
}

impl Core {
    // Nested calls can join a transaction held by the Python graph runner.
    pub(crate) fn atomic<T>(&self, f: impl FnOnce() -> Result<T>) -> Result<T> {
        self.0.execute_batch("SAVEPOINT ledger")?;
        match f() {
            Ok(v) => {
                self.0.execute_batch("RELEASE ledger")?;
                Ok(v)
            }
            Err(e) => {
                self.0.execute_batch("ROLLBACK TO ledger; RELEASE ledger")?;
                Err(e)
            }
        }
    }
    pub(crate) fn get(&self, table: &str, key: &str) -> Result<Value> {
        let raw: String = self.0.query_row(
            &format!("SELECT data FROM {table} WHERE id=?"),
            [key],
            |r| r.get(0),
        )?;
        Ok(serde_json::from_str(&raw)?)
    }
    fn append(&self, table: &str, event: &str, mut row: Value) -> Result<Value> {
        row["id"] = json!(id());
        self.0.execute(
            &format!("INSERT INTO {table}(id,event,data) VALUES(?,?,?)"),
            params![row["id"].as_str(), event, row.to_string()],
        )?;
        Ok(row)
    }
    pub(crate) fn queue(&self, kind: &str, body: &Value, event: &str) -> Result<()> {
        // The cat's state names its event, so the Mac can tell one task from the next.
        let mut body = body.clone();
        if kind == "cat_state" && !event.is_empty() && body.get("event").is_none() {
            body["event"] = json!(event);
            // The meeting or mail subject the lounge cards already show, so a person can tell tasks apart.
            if matches!(body["state"].as_str(), Some("work" | "wait")) {
                let subject: Option<String> = self
                    .0
                    .query_row(
                        "SELECT json_extract(data,'$.subject') FROM events WHERE id=?",
                        [event],
                        |r| r.get(0),
                    )
                    .ok()
                    .flatten();
                if let Some(subject) = subject.filter(|s| !s.is_empty()) {
                    body["title"] = json!(subject.chars().take(40).collect::<String>());
                }
            }
        }
        self.0.execute(
            "INSERT INTO bridge_queue(kind,body_json,created_at,event) VALUES(?,?,?,?)",
            params![kind, body.to_string(), now(), event],
        )?;
        if kind == "receipt" && !event.is_empty() {
            if matches!(
                body["state"].as_str(),
                Some("done" | "failed" | "cancelled" | "blocked" | "unknown")
            ) {
                revision::withdraw_suggestions(self, event)?;
            }
            // An approved action keeps its task running until the receipt settles.
            let running = matches!(body["state"].as_str(), Some("pending_undo" | "executing"));
            self.queue(
                "cat_state",
                &json!({"state": if running { "work" } else { "sleep" }}),
                event,
            )?;
        }
        Ok(())
    }
    pub fn ingest(&self, mut e: Value) -> Result<Value> {
        self.atomic(|| {
            if e["id"].is_null() {
                e["id"] = json!(id());
            }
            if e["ts"].is_null() {
                e["ts"] = json!(now());
            }
            if e["payload"].is_null() {
                e["payload"] = json!({});
            }
            if matches!(field(&e, "source")?, "mac" | "mac_ax") {
                fn sanitize(v: &mut Value) {
                    match v {
                        Value::String(s) => *s = scrub(s).0,
                        Value::Array(a) => a.iter_mut().for_each(sanitize),
                        Value::Object(o) => o.values_mut().for_each(sanitize),
                        _ => (),
                    }
                }
                for k in ["subject", "url", "payload"] {
                    sanitize(&mut e[k]);
                }
            }
            revision::ingest(self, e)
        })
    }
    pub fn add_evidence(&self, v: Value) -> Result<Value> {
        let eid = field(&v, "event_id")?;
        let raw = field(&v, "excerpt")?;
        let (text, mut removed) = scrub(raw);
        let (source, extra) = scrub(field(&v, "source_ref")?);
        removed.extend(extra);
        removed.sort();
        removed.dedup();
        self.append("evidence",eid,json!({"event_id":eid,"source_ref":source,"revision":hash(raw),"fetched_at":now(),"fresh_until":later(3600),"excerpt":text.chars().take(1000).collect::<String>(),"discarded":removed}))
    }
    fn verify(&self, event: &str, row: &Value) -> Result<()> {
        let ids = row["evidence_ids"].as_array().context("evidence")?;
        ensure!(!ids.is_empty(), "evidence");
        for k in ids {
            ensure!(
                self.get("evidence", k.as_str().context("id")?)?["event_id"] == event,
                "evidence"
            );
        }
        Ok(())
    }
    pub fn record_verdict(&self, v: Value) -> Result<Value> {
        self.atomic(|| {
            let eid = field(&v, "event_id")?.to_owned();
            self.verify(&eid, &v)?;
            ensure!(matches!(
                field(&v, "decision")?,
                "act" | "ask" | "hold" | "silent"
            ));
            if v["decision"] == "ask" {
                ensure!(!field(&v, "question")?.is_empty());
            }
            let obj = self.append("verdicts", &eid, v)?;
            if obj["decision"] == "silent" {
                self.record_silence(field(&obj, "id")?)?;
            }
            if obj["decision"] == "hold" {
                self.0.execute(
                    "INSERT INTO timers VALUES(?,?,?,?)",
                    params![
                        field(&obj, "id")?,
                        eid,
                        field(&obj, "recheck_at")?,
                        obj.to_string()
                    ],
                )?;
            }
            Ok(obj)
        })
    }
    pub fn record_silence(&self, key: &str) -> Result<Value> {
        let v = self.get("verdicts", key)?;
        ensure!(v["decision"] == "silent");
        self.append("silence_receipts",field(&v,"event_id")?,json!({"verdict_id":key,"reason_code":v["reason_code"],"evidence_ids":v["evidence_ids"]}))
    }
    pub fn request_approval(&self, mut r: Value) -> Result<Value> {
        self.atomic(|| {
            let v = self.get("verdicts", field(&r, "verdict_id")?)?;
            ensure!(v["decision"] == "act");
            let event = field(&v, "event_id")?;
            self.verify(event, &r)?;
            let tool = field(&r, "tool")?.to_owned();
            let required: &[&str] = match tool.as_str() {
                "send_email" => &["to", "subject", "body"],
                "create_event" => &["title", "start", "end", "description"],
                "storage_action" => &["kind", "root", "path", "identity", "sha256"],
                _ => anyhow::bail!("disabled tool"),
            };
            let args = &r["args"];
            ensure!(
                args.as_object().context("arguments")?.len() == required.len()
                    && required.iter().all(|k| args[k].is_string()),
                "arguments"
            );
            if tool == "send_email" {
                let to = field(args, "to")?;
                ensure!(
                    to.contains('@')
                        && !to.contains(['\n', '\r', ',', ';'])
                        && !field(args, "subject")?.contains(['\n', '\r']),
                    "address"
                );
            } else if tool == "storage_action" {
                // A file the Mac listed: no command, no pattern, nothing outside the root it names.
                let path = field(args, "path")?;
                let identity = field(args, "identity")?;
                let sha = field(args, "sha256")?;
                ensure!(
                    matches!(field(args, "kind")?, "inspect" | "trash" | "restore")
                        && field(args, "root")?.starts_with('/')
                        && path
                            .split('/')
                            .all(|p| !p.is_empty() && p != "." && p != "..")
                        && !path.chars().any(|c| c.is_control())
                        && identity.split(':').count() == 4
                        && identity
                            .split(':')
                            .all(|p| !p.is_empty() && p.chars().all(|c| c.is_ascii_digit()))
                        && sha.len() == 64
                        && sha.chars().all(|c| matches!(c, '0'..='9' | 'a'..='f')),
                    "storage"
                );
            } else {
                ensure!(
                    chrono::DateTime::parse_from_rfc3339(field(args, "end")?)?
                        > chrono::DateTime::parse_from_rfc3339(field(args, "start")?)?,
                    "time"
                );
            }
            r["digest"] = json!(digest(&r));
            r["summary"] = json!(tool);
            r["expires_at"] = json!(later(86400));
            let obj = self.append("approval_requests", event, r)?;
            let mut body = obj.clone();
            body["preview"] = obj["args"].clone();
            self.queue("approval_request", &body, event)?;
            self.queue(
                "cat_state",
                &json!({"state":"wait","verdict_id":v["id"]}),
                event,
            )?;
            Ok(obj)
        })
    }
    pub fn decide(&self, d: Value) -> Result<Value> {
        self.atomic(||{
   let key=field(&d,"request_id")?;
   let r=self.get("approval_requests",key)?;
   ensure!(r["digest"]==d["digest"] && r["digest"]==digest(&r),"digest");
   let v=self.get("verdicts",field(&r,"verdict_id")?)?;
   let event=field(&v,"event_id")?;
   let choice=field(&d,"type")?;
   ensure!(matches!(choice,"approve"|"reject"|"edit") && matches!(field(&d,"device")?,"mac"|"iphone"|"cli"));
   ensure!(choice=="reject" || field(&r,"expires_at")?>now().as_str(),"expired");
   ensure!(self.0.query_row("SELECT count(*) FROM approval_decisions WHERE id=?",[key],|r|r.get::<_,i64>(0))?==0,"settled");
   ensure!(choice=="reject" || revision::current(self,event)?,"revised");
   let mut record=json!({"request_id":key,"device":d["device"],"digest":r["digest"],"type":choice,"at":now(),"message":scrub(d["message"].as_str().unwrap_or("")).0});
   let mut replacement=None;
   if choice!="approve"{
    if choice=="edit"{
     // Storage actions are approved as listed or refused, never rewritten.
     ensure!(r["tool"]!="storage_action","edit");
     let updated=self.request_approval(json!({"verdict_id":v["id"],"tool":r["tool"],"args":d["edited_args"],"evidence_ids":r["evidence_ids"]}))?;
     record["replacement"]=updated["id"].clone();record["edited_args"]=d["edited_args"].clone();replacement=Some(updated);
    }
    if record["message"]!="expired"{
     self.append("signals",event,json!({"at":now(),"kind":if choice=="edit"{"edit"}else{"rejection"},"event_id":event,"ref_id":key,"flow_id":v["flow_id"],"node_id":v["node_id"],"version":v["version"],"detail":{"tool":r["tool"],"hash":hash(&d.to_string())}}))?;
    }
   }
   self.0.execute("INSERT INTO approval_decisions VALUES(?,?,?)",params![key,event,record.to_string()])?;
   self.queue("decided",&json!({"request_id":key}),event)?;
   if choice=="reject"{self.queue("cat_state",&json!({"state":"sleep"}),event)?;}
   if choice!="approve"{return Ok(replacement.unwrap_or(record));}
   let rec=json!({"id":id(),"request_id":key,"state":"pending_undo","digest":r["digest"],"undo_until":later(10),"result":{},"idempotency_key":r["digest"]});
   self.0.execute("INSERT INTO receipts VALUES(?,?,?,?)",params![field(&rec,"id")?,event,rec.to_string(),key])?;
   self.queue("receipt",&rec,event)?;
   Ok(rec)
  })
    }
    /// at: when the host received the cancel. A cancel stored in time stays valid when handled later.
    pub fn cancel(&self, key: &str, at: Option<&str>) -> Result<Value> {
        self.atomic(|| {
            let (event, text): (String, String) = self.0.query_row(
                "SELECT event,data FROM receipts WHERE request_id=?",
                [key],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?;
            let mut rec: Value = serde_json::from_str(&text)?;
            // at comes from the host daemon's own clock, never from a device.
            let current = now();
            let at = at.unwrap_or(&current);
            ensure!(
                rec["state"] == "pending_undo" && field(&rec, "undo_until")? > at,
                "too late"
            );
            rec["state"] = json!("cancelled");
            self.0.execute(
                "UPDATE receipts SET data=? WHERE request_id=?",
                params![rec.to_string(), key],
            )?;
            self.queue("receipt", &rec, &event)?;
            Ok(rec)
        })
    }
}
