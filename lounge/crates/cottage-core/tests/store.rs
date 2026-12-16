use cottage_core::{Core, VERSION};
use rusqlite::Connection;

fn temp(name: &str) -> std::path::PathBuf {
    let dir = std::env::temp_dir().join(format!("cottage-store-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir.join("lounge.db")
}

#[test]
fn open_refuses_missing_old_and_future_stores() {
    let path = temp("refuse");
    assert!(Core::open(&path).is_err(), "open must not create a store");
    assert!(!path.exists());
    for version in [1, VERSION + 1] {
        let db = Connection::open(&path).unwrap();
        db.pragma_update(None, "user_version", version).unwrap();
        drop(db);
        let error = Core::open(&path).err().expect("version check").to_string();
        assert!(error.contains("version"), "{error}");
        let db = Connection::open(&path).unwrap();
        let kept: i64 = db
            .pragma_query_value(None, "user_version", |r| r.get(0))
            .unwrap();
        assert_eq!(kept, version, "refused store must stay as it was");
    }
}

#[test]
fn create_builds_the_same_schema_once() {
    let path = temp("create");
    drop(Core::create(&path).unwrap());
    let c = Core::open(&path).unwrap();
    let version = c.query("PRAGMA user_version", vec![]).unwrap();
    assert_eq!(version[0][0], serde_json::json!(VERSION));
    let tables = c
        .query("SELECT count(*) FROM sqlite_schema WHERE name IN ('commitment_links','revisions','object_heads')", vec![])
        .unwrap();
    assert_eq!(tables[0][0], serde_json::json!(3));
    drop(c);
    assert!(
        Core::create(&path).is_err(),
        "create must not reuse a store"
    );
}
