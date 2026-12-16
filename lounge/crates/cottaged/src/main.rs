use anyhow::{ensure, Result};
use cottage_core::{id, now, Core};
use serde_json::{json, Value};
use std::{
    fs,
    io::{BufRead, BufReader, Read, Write},
    os::unix::{
        fs::{FileTypeExt, PermissionsExt},
        net::{UnixListener, UnixStream},
    },
    path::{Path, PathBuf},
    thread,
    time::Duration,
};
fn send(s: &mut UnixStream, kind: &str, body: &Value, seq: i64) -> Result<()> {
    writeln!(
        s,
        "{}",
        json!({"v":1,"id":id(),"ts":now(),"type":kind,"body":body,"seq":seq})
    )?;
    Ok(())
}
fn handle(mut stream: UnixStream, path: &Path) -> Result<()> {
    let c = Core::open(path)?;
    let store = path.parent().unwrap_or(Path::new(".")).to_path_buf();
    let mut input = BufReader::new(stream.try_clone()?);
    stream.set_read_timeout(Some(Duration::from_millis(200)))?;
    let mut buf = Vec::new();
    let mut cursor = None;
    loop {
        match input
            .by_ref()
            .take(131073 - buf.len() as u64)
            .read_until(b'\n', &mut buf)
        {
            Ok(0) => return Ok(()),
            Err(e)
                if matches!(
                    e.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) =>
            {
                ()
            }
            Err(e) => return Err(e.into()),
            Ok(_) => {
                ensure!(buf.len() <= 131072);
                let f: Value = serde_json::from_slice(&buf)?;
                buf.clear();
                let key = f["id"].as_str().ok_or_else(|| anyhow::anyhow!("id"))?;
                ensure!(key.len() == 36 && f["v"] == 1 && f["body"].is_object());
                let kind = f["type"].as_str().unwrap_or("");
                // The same lists the Python host reads, so both take exactly the same frames.
                // Read for every frame: a generation can change while this connection stays open.
                let current = generation(&store)?;
                let mut reason = admit(kind, &f["body"], &current);
                if reason == Some("old_generation")
                    && !c
                        .query("SELECT 1 FROM inbox WHERE id=?", vec![json!(key)])?
                        .is_empty()
                {
                    // Delivered before the new generation began: this is only a repeat, and the ack says so.
                    reason = None;
                }
                let valid = reason.is_none();
                if kind == "hello" {
                    cursor = Some(f["body"]["after_seq"].as_i64().unwrap_or(0));
                } else if valid {
                    // The host's own clock decides whether a cancel came in time; device clocks are display only.
                    let mut stored = f.clone();
                    stored["received_at"] = json!(now());
                    c.query(
                        "INSERT OR IGNORE INTO inbox VALUES(?,?)",
                        vec![json!(key), json!(stored.to_string())],
                    )?;
                }
                let mut ack = json!({"ref":key,"ok":valid});
                if let Some(reason) = reason {
                    ack["reason"] = json!(reason);
                }
                send(&mut stream, "ack", &ack, 0)?;
                if kind == "hello" {
                    send(
                        &mut stream,
                        "hello_ack",
                        &json!({"backend":"rust","core_version":"1","generation":current}),
                        0,
                    )?;
                }
            }
        }
        if let Some(n) = cursor {
            for r in c.query(
                "SELECT seq,kind,body_json FROM bridge_queue WHERE seq>? ORDER BY seq LIMIT 100",
                vec![json!(n)],
            )? {
                let seq = r[0].as_i64().unwrap();
                send(
                    &mut stream,
                    r[1].as_str().unwrap(),
                    &serde_json::from_str(r[2].as_str().unwrap())?,
                    seq,
                )?;
                cursor = Some(seq);
            }
        }
    }
}
fn frames(list: &str) -> Vec<String> {
    let frames: Value = serde_json::from_str(include_str!("../../../schemas/host-frames.json"))
        .expect("schemas/host-frames.json");
    frames[list]
        .as_array()
        .expect("frame list")
        .iter()
        .filter_map(|k| k.as_str().map(String::from))
        .collect()
}

/// Why a frame from the Mac is refused, or None when it is taken. A generation-bound frame stamped with another
/// generation was decided against an earlier ledger; an unstamped one comes from an earlier Mac app.
fn admit(kind: &str, body: &Value, current: &str) -> Option<&'static str> {
    if kind == "hello" {
        return None;
    }
    if !frames("accepted").iter().any(|k| k == kind) {
        return Some("unknown_type");
    }
    match body["generation"].as_str() {
        Some(stamped)
            if stamped != current && frames("generation_bound").iter().any(|k| k == kind) =>
        {
            Some("old_generation")
        }
        _ => None,
    }
}

/// The generation of the ledger in this folder, made once and kept beside it, as the Python host does.
fn generation(store: &Path) -> Result<String> {
    let path = store.join("host-generation");
    if let Ok(text) = fs::read_to_string(&path) {
        return Ok(text.trim().to_string());
    }
    fs::create_dir_all(store)?;
    let value = id();
    let tmp = store.join("host-generation.tmp");
    fs::write(&tmp, format!("{value}\n"))?;
    fs::rename(&tmp, &path)?;
    Ok(value)
}

fn main() -> Result<()> {
    let home = PathBuf::from(
        std::env::args()
            .nth(1)
            .or_else(|| std::env::var("LOUNGE_HOME").ok())
            .ok_or_else(|| anyhow::anyhow!("pass Lounge home"))?,
    );
    unsafe {
        libc::umask(0o077);
    }
    fs::create_dir_all(&home)?;
    let sock = home.join("cottaged.sock");
    if let Ok(m) = fs::symlink_metadata(&sock) {
        ensure!(
            m.file_type().is_socket() && UnixStream::connect(&sock).is_err(),
            "socket in use"
        );
        fs::remove_file(&sock)?;
    }
    let listener = UnixListener::bind(&sock)?;
    fs::set_permissions(&sock, fs::Permissions::from_mode(0o600))?;
    for s in listener.incoming() {
        let path = home.join("v2").join("lounge.db");
        let s = s?;
        thread::spawn(move || {
            if handle(s, &path).is_err() {
                eprintln!("bridge client disconnected");
            }
        });
    }
    Ok(())
}
