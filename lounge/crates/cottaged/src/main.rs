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
                // The same list the Python host reads, so both take exactly the same frames.
                let valid = kind == "hello" || accepted().iter().any(|k| k == kind);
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
                send(&mut stream, "ack", &json!({"ref":key,"ok":valid}), 0)?;
                if kind == "hello" {
                    send(
                        &mut stream,
                        "hello_ack",
                        &json!({"backend":"rust","core_version":"1"}),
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
fn accepted() -> Vec<String> {
    let list: Value = serde_json::from_str(include_str!("../../../schemas/host-frames.json"))
        .expect("schemas/host-frames.json");
    list["accepted"]
        .as_array()
        .expect("accepted")
        .iter()
        .filter_map(|k| k.as_str().map(String::from))
        .collect()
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
