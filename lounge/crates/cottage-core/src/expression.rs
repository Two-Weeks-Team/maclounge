//! Evaluate a closed, canonical syntax tree. No function or object dispatch.
use anyhow::{Context, Result};
use serde_json::{json, Value};
fn truthy(v: &Value) -> bool {
    match v {
        Value::Null => false,
        Value::Bool(b) => *b,
        Value::Number(n) => n.as_f64() != Some(0.),
        Value::String(s) => !s.is_empty(),
        Value::Object(o) => !o.is_empty(),
        Value::Array(a) => !a.is_empty(),
    }
}
pub fn evaluate(t: &Value, env: &Value) -> Result<Value> {
    let op = t[0].as_str().context("operator")?;
    match op {
        "name" => Ok(env[t[1].as_str().context("field")?].clone()),
        "value" => Ok(t[1].clone()),
        "get" => Ok(evaluate(&t[1], env)?[t[2].as_str().context("field")?].clone()),
        "list" | "and" | "or" => {
            let rows = t[1]
                .as_array()
                .context("items")?
                .iter()
                .map(|v| evaluate(v, env))
                .collect::<Result<Vec<_>>>()?;
            Ok(match op {
                "list" => Value::Array(rows),
                "and" => json!(rows.iter().all(truthy)),
                _ => json!(rows.iter().any(truthy)),
            })
        }
        "not" => Ok(json!(!truthy(&evaluate(&t[1], env)?))),
        _ => {
            let a = evaluate(&t[1], env)?;
            let b = evaluate(&t[2], env)?;
            let order = match (&a, &b) {
                (Value::Number(x), Value::Number(y)) => x.as_f64().partial_cmp(&y.as_f64()),
                (Value::String(x), Value::String(y)) => Some(x.cmp(y)),
                _ => None,
            };
            let same = order.map(|x| x.is_eq()).unwrap_or(a == b);
            Ok(json!(match op {
                "eq" => same,
                "noteq" => !same,
                "in" => match &b {
                    Value::Array(items) => items.contains(&a),
                    Value::String(s) => a.as_str().is_some_and(|v| s.contains(v)),
                    _ => false,
                },
                "gt" => order.is_some_and(|x| x.is_gt()),
                "gte" => order.is_some_and(|x| x.is_ge()),
                "lt" => order.is_some_and(|x| x.is_lt()),
                "lte" => order.is_some_and(|x| x.is_le()),
                _ => anyhow::bail!("operator"),
            }))
        }
    }
}
