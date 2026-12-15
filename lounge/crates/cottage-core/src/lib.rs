pub mod expression;
mod ledger;
use anyhow::{ensure, Result};
use regex::Regex;
use rusqlite::{
    params_from_iter,
    types::{Value as Sql, ValueRef},
    Connection,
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
        if re.is_match(&result) {
            result = re
                .replace_all(&result, format!("[removed:{k}]"))
                .into_owned();
            removed.push(k.to_string());
        }
    }
    (result, removed)
}
pub struct Core(pub Connection);
impl Core {
    pub fn open(path: &Path) -> Result<Self> {
        let db = Connection::open(path)?;
        db.execute_batch(include_str!("../../../python/cottage/schema.sql"))?;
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
        let tx = self.0.unchecked_transaction()?;
        let rows=self.query("UPDATE receipts SET data=json_set(data,'$.state','executing') WHERE json_extract(data,'$.state')='pending_undo' AND json_extract(data,'$.undo_until')<=? RETURNING request_id,data",vec![json!(at)])?;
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
            claimed.push(json!([req, r]));
        }
        tx.commit()?;
        Ok(json!(claimed))
    }
}
