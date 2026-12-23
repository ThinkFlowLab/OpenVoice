//! The user's notes folders (OPENVOICE_NOTES): off without a settings file,
//! and its index deleted; on, the notes are embedded by the `embed` route,
//! counted in /v1/capabilities, their terms listed and indexed again on
//! request.
use crate::{
    http::request,
    models::{Stub, ASR, CHAT},
    Host, TempDir,
};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

const MODEL: &str = "contract-embed";

/// The embedding server: each request's texts, answered with one vector
/// per text, listed in reverse order with its `index`.
struct Embedder {
    url: String,
    seen: Arc<Mutex<Vec<Vec<String>>>>,
    stop: Arc<AtomicBool>,
    thread: Option<thread::JoinHandle<Result<(), String>>>,
}

impl Embedder {
    fn start() -> Result<Self, String> {
        let listener = TcpListener::bind(("127.0.0.1", 0)).map_err(|e| e.to_string())?;
        let url = format!(
            "http://{}",
            listener.local_addr().map_err(|e| e.to_string())?
        );
        listener.set_nonblocking(true).map_err(|e| e.to_string())?;
        let seen = Arc::new(Mutex::new(Vec::new()));
        let stop = Arc::new(AtomicBool::new(false));
        let (log, done) = (seen.clone(), stop.clone());
        let thread = thread::spawn(move || {
            while !done.load(Ordering::SeqCst) {
                match listener.accept() {
                    Ok((stream, _)) => serve(stream, &log)?,
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                        thread::sleep(Duration::from_millis(10))
                    }
                    Err(e) => return Err(e.to_string()),
                }
            }
            Ok(())
        });
        Ok(Self {
            url,
            seen,
            stop,
            thread: Some(thread),
        })
    }

    fn seen(&self) -> Vec<Vec<String>> {
        self.seen.lock().unwrap().clone()
    }

    fn finish(mut self) -> Result<(), String> {
        self.stop.store(true, Ordering::SeqCst);
        match self.thread.take().map(|t| t.join()) {
            Some(Ok(result)) => result.map_err(|e| format!("embedding stub: {e}")),
            Some(Err(_)) => Err("embedding stub panicked".into()),
            None => Ok(()),
        }
    }
}

fn serve(stream: std::net::TcpStream, seen: &Mutex<Vec<Vec<String>>>) -> Result<(), String> {
    stream.set_nonblocking(false).map_err(|e| e.to_string())?;
    stream
        .set_read_timeout(Some(Duration::from_secs(5)))
        .map_err(|e| e.to_string())?;
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    reader.read_line(&mut line).map_err(|e| e.to_string())?;
    let mut len = 0;
    loop {
        let mut header = String::new();
        reader.read_line(&mut header).map_err(|e| e.to_string())?;
        if header.trim().is_empty() {
            break;
        }
        if let Some(n) = header.to_ascii_lowercase().strip_prefix("content-length:") {
            len = n.trim().parse().map_err(|_| "bad content-length")?;
        }
    }
    let mut body = vec![0; len];
    reader.read_exact(&mut body).map_err(|e| e.to_string())?;
    if line.trim() != "POST /v1/embeddings HTTP/1.1" {
        return Err(format!("unexpected embedding request {}", line.trim()));
    }
    let request: Value = serde_json::from_slice(&body).map_err(|e| e.to_string())?;
    if request["model"] != MODEL {
        return Err("embedding request names another model".into());
    }
    let texts: Vec<String> =
        serde_json::from_value(request["input"].clone()).map_err(|e| e.to_string())?;
    let data: Vec<Value> = texts
        .iter()
        .enumerate()
        .rev()
        .map(|(i, t)| json!({"index": i, "embedding": [t.len() as f64, 1.0, 0.0, 0.5]}))
        .collect();
    seen.lock().unwrap().push(texts);
    let body = json!({"object": "list", "data": data}).to_string();
    let mut stream = reader.into_inner();
    write!(
        stream,
        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    )
    .map_err(|e| e.to_string())
}

fn capabilities(host: &Host) -> Result<Value, String> {
    let (status, caps) = request(
        host.port,
        "GET",
        "/v1/capabilities",
        "application/json",
        &[],
    )?;
    if status != 200 {
        return Err(format!("capabilities: HTTP {status}"));
    }
    Ok(caps["notes"].clone())
}

/// The capabilities' `notes` once `done` holds, within 15 s.
fn notes_when(host: &Host, done: impl Fn(&Value) -> bool) -> Result<Value, String> {
    let deadline = Instant::now() + Duration::from_secs(15);
    loop {
        let notes = capabilities(host)?;
        if done(&notes) {
            return Ok(notes);
        }
        if Instant::now() > deadline {
            return Err(format!("notes never got there: {notes}"));
        }
        thread::sleep(Duration::from_millis(50));
    }
}

fn check(label: &str, ok: bool, detail: impl std::fmt::Display) -> Result<(), String> {
    if !ok {
        return Err(format!("{label}: {detail}"));
    }
    println!("PASS {label}");
    Ok(())
}

fn write(path: &std::path::Path, text: &str) -> Result<(), String> {
    std::fs::write(path, text).map_err(|e| format!("write {}: {e}", path.display()))
}

pub fn run(command: &str) -> Result<(), String> {
    let asr = Stub::start(ASR)?;
    let chat = Stub::start(CHAT)?;
    let embed = Embedder::start()?;
    let folder = TempDir::new()?;
    let notes = folder.0.join("notes");
    std::fs::create_dir(&notes).map_err(|e| e.to_string())?;
    write(
        &notes.join("launch.md"),
        "# Launch\n\nWe ship the launch on Monday. Sam owns the demo of openJiuwen.",
    )?;
    write(
        &notes.join("cat.txt"),
        "My cat likes fish and sleeps all day.",
    )?;
    write(
        &notes.join("more.md"),
        "Then Sam met Priya about openJiuwen.",
    )?;
    let settings = folder.0.join("notes.json");
    write(
        &settings,
        &json!({"folders": [notes], "exclude_terms": ["priya"], "extra_terms": ["WorkSwarm"]})
            .to_string(),
    )?;
    let settings_path = settings.to_str().ok_or("temporary path is not UTF-8")?;
    let models = [
        ("OPENVOICE_ASR_URL", asr.url.as_str()),
        ("OPENVOICE_ASR_FAST_URL", "none"),
        ("OPENVOICE_LLM_URL", chat.url.as_str()),
        ("OPENVOICE_MT_URL", chat.url.as_str()),
        ("OPENVOICE_EMBED_URL", embed.url.as_str()),
        ("OPENVOICE_EMBED_MODEL", MODEL),
    ];
    let data = Arc::new(TempDir::new()?);
    let mut on = models.to_vec();
    on.push(("OPENVOICE_NOTES", settings_path));

    let host = Host::start_in(command, None, &on, data.clone())?;
    let ready = notes_when(&host, |n| n["indexing"] == "ready" && n["files"] == 3)?;
    check(
        "notes indexed",
        ready
            == json!({"enabled": true, "files": 3, "passages": 3, "skipped": 0, "indexing": "ready"}),
        &ready,
    )?;
    let expected = [
        "My cat likes fish and sleeps all day.",
        "Launch\nWe ship the launch on Monday. Sam owns the demo of openJiuwen.",
        "Then Sam met Priya about openJiuwen.",
    ]
    .map(|t| vec![t.to_owned()]);
    check(
        "notes embedded one by one in path order",
        embed.seen() == expected,
        format!("{:?}", embed.seen()),
    )?;
    let (status, terms) = request(host.port, "GET", "/v1/notes/terms", "application/json", &[])?;
    let want = json!({"terms": [
        {"term": "openJiuwen", "alias": "open jiuwen", "files": 2},
        {"term": "Sam", "alias": null, "files": 1},
    ], "excluded": ["priya"], "extra": ["WorkSwarm"]});
    check("notes terms", status == 200 && terms == want, &terms)?;
    write(&notes.join("cat.txt"), "My cat now likes chicken.")?;
    let (status, started) = request(
        host.port,
        "POST",
        "/v1/notes/reindex",
        "application/json",
        &[],
    )?;
    check(
        "notes reindex",
        status == 202 && started == json!({"started": true}),
        &started,
    )?;
    let deadline = Instant::now() + Duration::from_secs(15);
    while embed.seen().len() < 4 && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(50));
    }
    let again = notes_when(&host, |n| n["indexing"] == "ready")?;
    check(
        "only the changed note is embedded again",
        embed.seen()[3..] == [vec!["My cat now likes chicken.".to_owned()]]
            && again["passages"] == 3,
        format!("{:?} {again}", embed.seen()),
    )?;
    host.finish(false)?;
    check(
        "notes index kept in the data folder",
        data.0.join("notes.sqlite").is_file(),
        "no notes.sqlite",
    )?;

    // Off: nothing listed, nothing indexed, and the index goes.
    let host = Host::start_in(command, None, &models, data.clone())?;
    let off = capabilities(&host)?;
    check("notes off", off == json!({"enabled": false}), &off)?;
    check(
        "notes index deleted when off",
        !data.0.join("notes.sqlite").exists(),
        "notes.sqlite is still there",
    )?;
    for (method, path) in [("GET", "/v1/notes/terms"), ("POST", "/v1/notes/reindex")] {
        let (status, body) = request(host.port, method, path, "application/json", &[])?;
        check(
            &format!("{method} {path} while notes are off"),
            status == 409 && body["error"]["code"] == "notes_off",
            &body,
        )?;
    }
    host.finish(false)?;
    embed.finish()?;
    asr.finish()?;
    chat.finish()
}
