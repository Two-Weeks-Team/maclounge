use serde_json::Value;
use std::{fs, path::Path};
#[test]
fn golden() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let mut count = 0;
    for entry in fs::read_dir(root.join("fixtures/golden")).unwrap() {
        let f = entry.unwrap();
        let read = |p| serde_json::from_slice::<Value>(&fs::read(p).unwrap()).unwrap();
        let schema = read(root.join("schemas").join(f.file_name()));
        let row = read(f.path());
        let validator = jsonschema::validator_for(&schema).unwrap();
        validator.validate(&row).unwrap();
        assert_eq!(
            serde_json::from_str::<Value>(&row.to_string()).unwrap(),
            row
        );
        if f.file_name() == "approval_requests.json" {
            assert_eq!(row["digest"], cottage_core::digest(&row));
        }
        count += 1;
    }
    assert!(count >= 16);
}

#[test]
fn native_boundaries() -> anyhow::Result<()> {
    use cottage_core::{id, Core};
    use serde_json::json;
    let c = Core::create(Path::new(":memory:"))?;
    // The host computes the identity in python/cottage/revisions.py before the ledger sees an event.
    let identity = json!({"owner":"local","account":"local:me","object_key":"legacy:notice","message_id":null,"thread_id":null,"in_reply_to":null,"calendar_uid":null,"occurrence":null,"sent_by_owner":false,"version":null,"semantic":"s1","legacy":null});
    let e = json!({"id":id(),"source":"paste","kind":"user_share","subject":"notice","url":null,"payload":{},"identity":identity});
    let first = c.ingest(e.clone())?;
    assert_eq!(first["kind"], "New");
    assert_eq!(c.ingest(e.clone())?["kind"], "Duplicate");
    let ev = c.add_evidence(
        json!({"event_id":e["id"],"source_ref":"local","excerpt":"sk-secret user@example.invalid"}),
    )?;
    assert!(!ev["excerpt"].as_str().unwrap().contains("secret"));
    assert!(c
        .record_verdict(json!({"event_id":e["id"],"decision":"act","evidence_ids":[]}))
        .is_err());
    let v =
        c.record_verdict(json!({"event_id":e["id"],"decision":"act","evidence_ids":[ev["id"]]}))?;
    let r=c.request_approval(json!({"verdict_id":v["id"],"tool":"send_email","args":{"to":"user@example.invalid","subject":"review","body":"ok"},"evidence_ids":[ev["id"]]}))?;
    assert!(c
        .decide(json!({"request_id":r["id"],"type":"approve","device":"cli","digest":"bad"}))
        .is_err());
    let rec = c.decide(
        json!({"request_id":r["id"],"type":"approve","device":"cli","digest":r["digest"]}),
    )?;
    assert_eq!(rec["state"], "pending_undo");
    assert_eq!(
        c.cancel(r["id"].as_str().unwrap(), None)?["state"],
        "cancelled"
    );
    assert_eq!(c.claim_executable("2100-01-01T00:00:00.000Z")?, json!([]));
    Ok(())
}
