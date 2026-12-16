pub mod expression;
mod ledger;
mod revision;
use anyhow::{ensure, Result};
use regex::Regex;
use rusqlite::{
    params_from_iter,
    types::{Value as Sql, ValueRef},
    Connection, OpenFlags,
};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{path::Path, sync::LazyLock};
pub fn id() -> String {
    uuid::Uuid::now_v7().to_string()
}
pub fn now() -> String {
    chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Millis, true)
}
pub fn hash(s: &str) -> String {
    format!("{:x}", Sha256::digest(s))
}
pub fn digest(r: &Value) -> String {
    hash(&json!({"tool":r["tool"],"args":r["args"],"evidence_ids":r["evidence_ids"]}).to_string())
}
pub fn scrub(s: &str) -> (String, Vec<String>) {
    static RULES: LazyLock<Vec<(&str, Regex)>> = LazyLock::new(|| {
        [
            ("email_address", r"(?i)[\w.%+-]+@[\w.-]+\.[a-z]{2,}"),
            ("token", r"(?i)(?:sk-|ghp_|xox)[\w./+=-]+"),
            ("resident", r"\b\d{6}-\d{7}\b"),
            ("card", r"\b(?:\d[ -]?){15}\d\b"),
            ("secret", r"[A-Za-z0-9+/=_-]{32,}"),
            ("phone", r"\+?\d[\d ().-]{7,}\d"),
        ]
        .into_iter()
        .map(|(k, p)| (k, Regex::new(p).unwrap()))
        .collect()
    });
    let mut result = s.to_owned();
    let mut removed = vec![];
    for (k, re) in RULES.iter() {
        if *k == "phone" || *k == "card" {
            let mut count = 0;
            result = mask_keeping_dates(&result, re, k, &mut count);
            if count > 0 {
                removed.push(k.to_string());
            }
            continue;
        }
        if re.is_match(&result) {
            result = re
                .replace_all(&result, format!("[removed:{k}]"))
                .into_owned();
            removed.push(k.to_string());
        }
    }
    (result, removed)
}
/// Hide matches of a number rule but keep a calendar date it also covers, such as 2026-12-17.
fn mask_keeping_dates(s: &str, rule: &Regex, name: &str, count: &mut usize) -> String {
    static DATE: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"^\d{4}(?:[-/]\d{1,2}[-/]\d{1,2}|\. ?\d{1,2}\. ?\d{1,2}\.?)$").unwrap()
    });
    static HEAD: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"^\d{4}(?:[-/]\d{1,2}[-/]\d{1,2}|\. ?\d{1,2}\. ?\d{1,2}\.?)\s+").unwrap()
    });
    static TAIL: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"\s+\d{4}(?:[-/]\d{1,2}[-/]\d{1,2}|\. ?\d{1,2}\. ?\d{1,2}\.?)$").unwrap()
    });
    let mut out = String::with_capacity(s.len());
    let mut last = 0;
    for m in rule.find_iter(s) {
        out.push_str(&s[last..m.start()]);
        let text = m.as_str();
        if DATE.is_match(text) {
            out.push_str(text);
        } else if let Some(h) = HEAD.find(text) {
            out.push_str(h.as_str());
            out.push_str(&mask_keeping_dates(&text[h.end()..], rule, name, count));
        } else if let Some(t) = TAIL.find(text) {
            out.push_str(&mask_keeping_dates(&text[..t.start()], rule, name, count));
            out.push_str(t.as_str());
        } else {
            *count += 1;
            out.push_str(&format!("[removed:{name}]"));
        }
        last = m.end();
    }
    out.push_str(&s[last..]);
    out
}
/// Ledger schema version. The Python host upgrades older stores on a checked copy before use.
pub const VERSION: i64 = 4;
const MIGRATIONS: [&str; 4] = [
    include_str!("../../../python/cottage/migrations/001.sql"),
    include_str!("../../../python/cottage/migrations/002.sql"),
    include_str!("../../../python/cottage/migrations/003.sql"),
    include_str!("../../../python/cottage/migrations/004.sql"),
];
fn settle(db: &Connection) -> Result<()> {
    db.pragma_update(None, "journal_mode", "WAL")?;
    db.pragma_update(None, "secure_delete", "ON")?;
    Ok(())
}
fn connect(db: &Connection) -> Result<()> {
    db.busy_timeout(std::time::Duration::from_secs(10))?;
    db.pragma_update(None, "foreign_keys", "ON")?;
    Ok(())
}
pub struct Core(pub Connection);
impl Core {
    /// Open an existing store at the current version. Nothing is written before the check.
    pub fn open(path: &Path) -> Result<Self> {
        let db = Connection::open_with_flags(
            path,
            OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )?;
        connect(&db)?;
        let version: i64 = db.pragma_query_value(None, "user_version", |r| r.get(0))?;
        ensure!(
            version == VERSION,
            "store version {version}, expected {VERSION}"
        );
        settle(&db)?;
        Ok(Self(db))
    }
    /// Create a new store. Refuses a file that already holds tables.
    pub fn create(path: &Path) -> Result<Self> {
        let db = Connection::open(path)?;
        connect(&db)?;
        db.execute_batch("BEGIN IMMEDIATE")?;
        let built = (|| -> Result<()> {
            let version: i64 = db.pragma_query_value(None, "user_version", |r| r.get(0))?;
            let tables: i64 = db.query_row(
                "SELECT count(*) FROM sqlite_schema WHERE type='table'",
                [],
                |r| r.get(0),
            )?;
            ensure!(version == 0 && tables == 0, "store already exists");
            for sql in MIGRATIONS {
                db.execute_batch(sql)?;
            }
            db.pragma_update(None, "user_version", VERSION)?;
            Ok(())
        })();
        match built {
            Ok(()) => db.execute_batch("COMMIT")?,
            Err(e) => {
                db.execute_batch("ROLLBACK")?;
                return Err(e);
            }
        }
        settle(&db)?;
        Ok(Self(db))
    }
    // All user values travel as bound scalar parameters. Structured records use canonical JSON.
    pub fn query(&self, sql: &str, args: Vec<Value>) -> Result<Vec<Vec<Value>>> {
        let mut stmt = self.0.prepare(sql)?;
        let n = stmt.column_count();
        let values = args.into_iter().map(|v| match v {
            Value::String(s) => Sql::Text(s),
            Value::Null => Sql::Null,
            Value::Number(ref i) if i.is_i64() => Sql::Integer(i.as_i64().unwrap()),
            other => Sql::Text(other.to_string()),
        });
        let mut rows = stmt.query(params_from_iter(values))?;
        let mut out = vec![];
        while let Some(row) = rows.next()? {
            let mut values = vec![];
            for i in 0..n {
                values.push(match row.get_ref(i)? {
                    ValueRef::Text(s) => json!(std::str::from_utf8(s)?),
                    ValueRef::Integer(v) => json!(v),
                    ValueRef::Real(v) => json!(v),
                    ValueRef::Null => Value::Null,
                    _ => anyhow::bail!("unsupported blob"),
                });
            }
            out.push(values);
        }
        Ok(out)
    }
    pub fn claim_executable(&self, at: &str) -> Result<Value> {
        let tx = rusqlite::Transaction::new_unchecked(
            &self.0,
            rusqlite::TransactionBehavior::Immediate,
        )?;
        // A cancel or correction may still wait in the inbox. Publish nothing until it is read.
        let waiting: i64 =
            self.0
                .query_row("SELECT count(*) FROM inbox WHERE data!=''", [], |r| {
                    r.get(0)
                })?;
        if waiting > 0 {
            return Ok(json!([]));
        }
        let rows=self.query("UPDATE receipts SET data=json_set(data,'$.state','executing') WHERE json_extract(data,'$.state')='pending_undo' AND json_extract(data,'$.undo_until')<=? AND (json_extract(data,'$.phone.confirmed_at') IS NOT NULL OR NOT EXISTS (SELECT 1 FROM approval_decisions d WHERE d.id=receipts.request_id AND json_extract(d.data,'$.device')='iphone')) RETURNING request_id,data",vec![json!(at)])?;
        let mut claimed = vec![];
        for row in rows {
            let r: Value = serde_json::from_str(row[1].as_str().unwrap())?;
            let a=self.query("SELECT a.data,d.data FROM approval_requests a JOIN approval_decisions d ON a.id=d.id WHERE a.id=?",vec![row[0].clone()])?;
            ensure!(a.len() == 1, "missing approval");
            let req: Value = serde_json::from_str(a[0][0].as_str().unwrap())?;
            let dec: Value = serde_json::from_str(a[0][1].as_str().unwrap())?;
            ensure!(
                dec["type"] == "approve"
                    && dec["digest"] == digest(&req)
                    && r["digest"] == dec["digest"]
                    && req["digest"] == r["digest"],
                "invalid approval"
            );
            // One effect per intent: a second approval of the same work never runs.
            let twins: i64 = self.0.query_row(
                "SELECT count(*) FROM receipts x JOIN approval_requests a ON a.id=x.request_id WHERE x.id!=? \
                 AND json_extract(x.data,'$.state') IN ('executing','done','unknown') \
                 AND json_extract(a.data,'$.tool')=? AND json_extract(a.data,'$.args')=json(?)",
                rusqlite::params![r["id"].as_str(), req["tool"].as_str(), req["args"].to_string()],
                |x| x.get(0),
            )?;
            if twins > 0 {
                let mut blocked = r.clone();
                blocked["state"] = json!("blocked");
                blocked["result"] = json!({"reason":"duplicate"});
                self.0.execute(
                    "UPDATE receipts SET data=? WHERE id=?",
                    rusqlite::params![blocked.to_string(), r["id"].as_str()],
                )?;
                // Through queue(), so the cat's task settles too, as it does for every other receipt.
                let event: Option<String> = self.0.query_row(
                    "SELECT event FROM receipts WHERE id=?",
                    [r["id"].as_str()],
                    |x| x.get(0),
                )?;
                self.queue("receipt", &blocked, &event.unwrap_or_default())?;
                continue;
            }
            claimed.push(json!([req, r]));
        }
        tx.commit()?;
        Ok(json!(claimed))
    }
}
