// The user's notes folders, indexed as Python's host/sessions/notes.py
// (#318, notes step 1): the settings file, the embedding server, the
// index file both hosts share, and the routes the app uses.
use super::*;
use std::{
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
    process::Command,
    sync::{Arc, Mutex},
};

/// A host request's status and JSON body.
fn call(host: &Host, method: &str, path: &str) -> (u16, Value) {
    let mut stream = TcpStream::connect_timeout(&host.addr, WAIT).unwrap();
    deadlines(&stream);
    write!(
        stream,
        "{method} {path} HTTP/1.1\r\nHost: {}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
        host.addr
    )
    .unwrap();
    let mut response = String::new();
    stream.read_to_string(&mut response).unwrap();
    let status = response[9..12].parse().unwrap();
    let body = response.split_once("\r\n\r\n").unwrap().1;
    (status, serde_json::from_str(body).unwrap())
}

/// A new, empty folder of this test's own.
fn folder(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("openvoice-notes-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir.canonicalize().unwrap()
}

/// The embedding server: each request's texts, answered with a vector per
/// text (in reverse order, by `index`) while `up`; 500 otherwise.
pub(super) struct Embedder {
    url: String,
    seen: Arc<Mutex<Vec<Vec<String>>>>,
    up: Arc<Mutex<bool>>,
}

fn embedder() -> Embedder {
    embedder_with(|t| vec![t.len() as f64, 0.0, 0.0, 3.0])
}

/// A bag of words in 32 dimensions, of what follows "Query: " in a query.
pub(super) fn words(text: &str) -> Vec<f64> {
    let text = text.rsplit_once("Query: ").map_or(text, |(_, q)| q);
    let mut v = vec![0.0; 32];
    for word in text
        .to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
    {
        let hash = word.bytes().fold(0xcbf29ce484222325u64, |h, b| {
            (h ^ u64::from(b)).wrapping_mul(0x100000001b3)
        });
        v[(hash % 32) as usize] += 1.0;
    }
    v
}

pub(super) fn embedder_with(vector: fn(&str) -> Vec<f64>) -> Embedder {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let seen = Arc::new(Mutex::new(Vec::new()));
    let up = Arc::new(Mutex::new(true));
    let (log, ok) = (seen.clone(), up.clone());
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(stream) = stream else { return };
            deadlines(&stream);
            let mut reader = BufReader::new(stream);
            let mut line = String::new();
            reader.read_line(&mut line).unwrap();
            let mut len = 0;
            loop {
                let mut header = String::new();
                reader.read_line(&mut header).unwrap();
                if header.trim().is_empty() {
                    break;
                }
                if let Some(n) = header.to_ascii_lowercase().strip_prefix("content-length: ") {
                    len = n.trim().parse().unwrap();
                }
            }
            let mut body = vec![0; len];
            reader.read_exact(&mut body).unwrap();
            let stream = reader.into_inner();
            if line.starts_with("GET /v1/models ") {
                reply(stream, 200, r#"{"data":[{"id":"fixture/embed"}]}"#);
                continue;
            }
            assert_eq!(line.trim(), "POST /v1/embeddings HTTP/1.1");
            let request: Value = serde_json::from_slice(&body).unwrap();
            assert_eq!(request["model"], "fixture/embed");
            let texts: Vec<String> = serde_json::from_value(request["input"].clone()).unwrap();
            log.lock().unwrap().push(texts.clone());
            if !*ok.lock().unwrap() {
                reply(stream, 500, "{}");
                continue;
            }
            let data: Vec<Value> = texts
                .iter()
                .enumerate()
                .rev()
                .map(|(i, t)| json!({"index": i, "embedding": vector(t)}))
                .collect();
            reply(stream, 200, &json!({"data": data}).to_string());
        }
    });
    Embedder { url, seen, up }
}

fn notes_host(data: &Path, settings: &Path, embed: &str) -> Host {
    let (data, settings, embed) = (data.to_owned(), settings.to_owned(), embed.to_owned());
    Host::configured(move |command, addr| {
        command
            .env("OPENVOICE_EXPERIMENTAL_ASR_PORT", addr.port().to_string())
            .env("OPENVOICE_DATA_DIR", data)
            .env("OPENVOICE_NOTES", settings)
            .env("OPENVOICE_EMBED_URL", embed)
            .env("OPENVOICE_EMBED_MODEL", "fixture/embed");
    })
}

/// The capabilities' `notes`, once `done` holds (within 6 s).
fn notes_when(host: &Host, done: impl Fn(&Value) -> bool) -> Value {
    let end = Instant::now() + WAIT;
    loop {
        let notes = capabilities(host)["notes"].clone();
        if done(&notes) || Instant::now() > end {
            return notes;
        }
        sleep(Duration::from_millis(20));
    }
}

/// The index file's passages, as the sqlite3 tool shows them.
fn rows(db: &Path) -> String {
    let out = Command::new("/usr/bin/sqlite3")
        .arg(db)
        .arg("SELECT path, heading, text, terms, hex(vector) FROM passages ORDER BY id")
        .output()
        .unwrap();
    assert!(out.status.success());
    String::from_utf8(out.stdout).unwrap()
}

#[test]
fn embeddings_use_their_own_key_on_the_text_server() {
    let dir = folder("embed-key");
    let notes = dir.join("notes");
    std::fs::create_dir(&notes).unwrap();
    std::fs::write(notes.join("launch.md"), "We ship the launch on Monday.").unwrap();
    let settings = dir.join("notes.json");
    std::fs::write(&settings, json!({"folders":[notes]}).to_string()).unwrap();
    let host = Host::configured(|command, addr| {
        let url = format!("http://{addr}");
        command
            .arg("--app")
            .env("OPENVOICE_DATA_DIR", dir.join("data"))
            .env("OPENVOICE_NOTES", &settings)
            .env("OPENVOICE_LLM_URL", &url)
            .env("OPENVOICE_LLM_KEY", "text-key")
            .env("OPENVOICE_EMBED_URL", &url)
            .env("OPENVOICE_EMBED_MODEL", "fixture/embed")
            .env("OPENVOICE_EMBED_KEY", "embed-key");
    });
    let (stream, path, auth, body) = keys::accept(&host.stub);
    assert_eq!(path, "/v1/embeddings");
    assert_eq!(auth.as_deref(), Some("Bearer embed-key"));
    let body: Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(body["model"], "fixture/embed");
    reply(
        stream,
        200,
        r#"{"data":[{"index":0,"embedding":[1.0,0.0]}]}"#,
    );
    assert_eq!(
        notes_when(&host, |n| n["indexing"] == "ready" && n["passages"] == 1)["passages"],
        1
    );
    drop(host);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn notes_are_off_and_their_index_deleted_without_a_settings_file() {
    let data = folder("off");
    std::fs::write(data.join("notes.sqlite"), "an index from before").unwrap();
    let dir = data.clone();
    let host = Host::configured(move |command, addr| {
        command
            .env("OPENVOICE_EXPERIMENTAL_ASR_PORT", addr.port().to_string())
            .env("OPENVOICE_DATA_DIR", dir);
    });
    assert_eq!(capabilities(&host)["notes"], json!({"enabled": false}));
    assert!(!data.join("notes.sqlite").exists());
    let off = json!({"error": {"code": "notes_off", "retryable": false,
        "message": "Notes are off: set OPENVOICE_NOTES to a valid settings file."}});
    assert_eq!(call(&host, "GET", "/v1/notes/terms"), (409, off.clone()));
    assert_eq!(call(&host, "POST", "/v1/notes/reindex"), (409, off));
    std::fs::remove_dir_all(data).unwrap();
}

#[test]
fn notes_are_indexed_listed_and_indexed_again() {
    let dir = folder("index");
    let (notes, data) = (dir.join("notes"), dir.join("data"));
    std::fs::create_dir(&notes).unwrap();
    std::fs::write(
        notes.join("launch.md"),
        "# Launch\n\nWe ship the launch on Monday. Sam owns the demo of openJiuwen.",
    )
    .unwrap();
    std::fs::write(
        notes.join("cat.txt"),
        "My cat likes fish and sleeps all day.",
    )
    .unwrap();
    std::fs::write(
        notes.join("more.md"),
        "Then Sam met Priya about openJiuwen.",
    )
    .unwrap();
    let settings = dir.join("notes.json");
    std::fs::write(
        &settings,
        json!({"folders": [notes], "exclude_terms": ["priya"], "extra_terms": ["WorkSwarm"]})
            .to_string(),
    )
    .unwrap();
    let embed = embedder();
    let host = notes_host(&data, &settings, &embed.url);

    let ready = |n: &Value| n["indexing"] == "ready" && n["files"] == 3;
    assert_eq!(
        notes_when(&host, ready),
        json!({"enabled": true, "files": 3, "passages": 3, "skipped": 0, "indexing": "ready"})
    );
    // One request per note, in path order; a heading leads its passage.
    assert_eq!(
        *embed.seen.lock().unwrap(),
        [
            vec!["My cat likes fish and sleeps all day.".to_owned()],
            vec![
                "Launch\nWe ship the launch on Monday. Sam owns the demo of openJiuwen.".to_owned()
            ],
            vec!["Then Sam met Priya about openJiuwen.".to_owned()],
        ]
    );
    // Python's rows: its JSON for terms, its float32 vectors divided by
    // their norm ([n, 0, 0, 3] / sqrt(n² + 9)).
    let db = data.join("notes.sqlite");
    let vector = |n: f32| {
        let norm = (n * n + 9.0).sqrt();
        [n / norm, 0.0, 0.0, 3.0 / norm]
            .iter()
            .flat_map(|x| x.to_le_bytes())
            .map(|b| format!("{b:02X}"))
            .collect::<String>()
    };
    let path = |name: &str| notes.join(name).to_str().unwrap().to_owned();
    assert_eq!(
        rows(&db),
        format!(
            "{}||My cat likes fish and sleeps all day.|[]|{}\n\
             {}|Launch|We ship the launch on Monday. Sam owns the demo of openJiuwen.|[\"openJiuwen\"]|{}\n\
             {}||Then Sam met Priya about openJiuwen.|[\"Sam\", \"Priya\", \"openJiuwen\"]|{}\n",
            path("cat.txt"),
            vector("My cat likes fish and sleeps all day.".len() as f32),
            path("launch.md"),
            vector(
                "Launch\nWe ship the launch on Monday. Sam owns the demo of openJiuwen.".len()
                    as f32
            ),
            path("more.md"),
            vector("Then Sam met Priya about openJiuwen.".len() as f32),
        )
    );
    assert_eq!(
        std::fs::metadata(&db).unwrap().permissions().mode() & 0o777,
        0o600
    );

    // As Python's test_term_list_counts_files_and_applies_edits.
    let (status, terms) = call(&host, "GET", "/v1/notes/terms");
    assert_eq!(status, 200);
    assert_eq!(
        terms,
        json!({"terms": [
            {"term": "openJiuwen", "alias": "open jiuwen", "files": 2},
            {"term": "Sam", "alias": null, "files": 1},
        ], "excluded": ["priya"], "extra": ["WorkSwarm"]})
    );

    // Reindex: only what changed is embedded again; a deleted note goes.
    embed.seen.lock().unwrap().clear();
    std::fs::write(notes.join("cat.txt"), "My cat now likes chicken.").unwrap();
    std::fs::remove_file(notes.join("more.md")).unwrap();
    assert_eq!(
        call(&host, "POST", "/v1/notes/reindex"),
        (202, json!({"started": true}))
    );
    let after = notes_when(&host, |n| n["files"] == 2 && n["indexing"] == "ready");
    assert_eq!(after["passages"], 2, "{after}");
    assert_eq!(
        *embed.seen.lock().unwrap(),
        [vec!["My cat now likes chicken.".to_owned()]]
    );
    let (_, terms) = call(&host, "GET", "/v1/notes/terms");
    assert_eq!(
        terms["terms"],
        json!([{"term": "openJiuwen", "alias": "open jiuwen", "files": 1}])
    );

    // A restart keeps the index: nothing is embedded again.
    drop(host);
    embed.seen.lock().unwrap().clear();
    let host = notes_host(&data, &settings, &embed.url);
    assert_eq!(
        notes_when(&host, |n| n["indexing"] == "ready")["passages"],
        2
    );
    sleep(Duration::from_millis(200));
    assert!(embed.seen.lock().unwrap().is_empty());
    drop(host);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn a_failing_embedding_server_fails_the_pass_until_the_next() {
    let dir = folder("failing");
    let notes = dir.join("notes");
    std::fs::create_dir(&notes).unwrap();
    std::fs::write(notes.join("a.md"), "Alpha project notes.").unwrap();
    let settings = dir.join("notes.json");
    std::fs::write(&settings, json!({"folders": [notes]}).to_string()).unwrap();
    let embed = embedder();
    *embed.up.lock().unwrap() = false;
    let mut host = notes_host(&dir.join("data"), &settings, &embed.url);
    let mut stderr = BufReader::new(host.child.stderr.take().unwrap());
    let mut line = String::new();
    stderr.read_line(&mut line).unwrap();
    assert_eq!(line, "Notes scan stopped: HTTPStatusError\n");
    assert_eq!(
        notes_when(&host, |n| n["indexing"] == "failed"),
        json!({"enabled": true, "files": 0, "passages": 0, "skipped": 0, "indexing": "failed"})
    );
    *embed.up.lock().unwrap() = true;
    assert_eq!(call(&host, "POST", "/v1/notes/reindex").0, 202);
    let ready = notes_when(&host, |n| n["indexing"] == "ready");
    assert_eq!(
        (&ready["files"], &ready["passages"]),
        (&json!(1), &json!(1)),
        "{ready}"
    );
    host.child.stderr = Some(stderr.into_inner());
    drop(host);
    std::fs::remove_dir_all(dir).unwrap();
}

// /v1/health lists the embedding model while notes are on, as Python's.
#[test]
fn health_lists_the_embedding_model_while_notes_are_on() {
    let dir = folder("health");
    let settings = dir.join("notes.json");
    std::fs::write(
        &settings,
        json!({"folders": [dir.join("none")]}).to_string(),
    )
    .unwrap();
    let embed = embedder();
    let host = notes_host(&dir.join("data"), &settings, &embed.url);
    let addr = host.addr;
    let client = std::thread::spawn(move || {
        let mut stream = TcpStream::connect_timeout(&addr, WAIT).unwrap();
        deadlines(&stream);
        write!(
            stream,
            "GET /v1/health HTTP/1.1\r\nHost: {addr}\r\nConnection: close\r\n\r\n"
        )
        .unwrap();
        let mut response = String::new();
        stream.read_to_string(&mut response).unwrap();
        serde_json::from_str::<Value>(response.split_once("\r\n\r\n").unwrap().1).unwrap()
    });
    let (stream, _) = worker_request(&host.stub, "GET", "/v1/models", 0);
    reply(stream, 200, r#"{"data":[{"id":"experimental-stub"}]}"#);
    let value = client.join().unwrap();
    assert_eq!(
        value["backends"]["embed"],
        json!({"ok": true, "model": "fixture/embed", "local": true, "host": "127.0.0.1"})
    );
    drop(host);
    std::fs::remove_dir_all(dir).unwrap();
}

/// The text model: each chat request's body, answered "Monday." as a
/// stream; its model list is empty.
fn chat() -> (String, Arc<Mutex<Vec<Value>>>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    let seen = Arc::new(Mutex::new(Vec::new()));
    let log = seen.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(stream) = stream else { return };
            deadlines(&stream);
            let mut reader = BufReader::new(stream);
            let mut line = String::new();
            reader.read_line(&mut line).unwrap();
            let mut len = 0;
            loop {
                let mut header = String::new();
                reader.read_line(&mut header).unwrap();
                if header.trim().is_empty() {
                    break;
                }
                if let Some(n) = header.to_ascii_lowercase().strip_prefix("content-length: ") {
                    len = n.trim().parse().unwrap();
                }
            }
            let mut body = vec![0; len];
            reader.read_exact(&mut body).unwrap();
            let stream = reader.into_inner();
            if line.starts_with("GET ") {
                reply(stream, 200, r#"{"data":[]}"#);
                continue;
            }
            log.lock()
                .unwrap()
                .push(serde_json::from_slice(&body).unwrap());
            reply(
                stream,
                200,
                "data: {\"choices\":[{\"delta\":{\"content\":\"Monday.\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n",
            );
        }
    });
    (url, seen)
}

fn post(host: &Host, path: &str, body: &Value) -> Value {
    let mut stream = TcpStream::connect_timeout(&host.addr, WAIT).unwrap();
    deadlines(&stream);
    let body = body.to_string();
    write!(
        stream,
        "POST {path} HTTP/1.1\r\nHost: {}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        host.addr,
        body.len()
    )
    .unwrap();
    let mut response = String::new();
    stream.read_to_string(&mut response).unwrap();
    assert!(response.starts_with("HTTP/1.1 200 "), "{response}");
    serde_json::from_str(response.split_once("\r\n\r\n").unwrap().1).unwrap()
}

/// A host with notes, web lookups and a text model, once its two notes are
/// indexed.
fn agent(dir: &Path, settings: &Path, embed: &Embedder) -> (Host, Arc<Mutex<Vec<Value>>>) {
    agent_with(dir, settings, embed, |_| {})
}

/// The same, with `more` set on the host's command.
pub(super) fn agent_with(
    dir: &Path,
    settings: &Path,
    embed: &Embedder,
    more: impl FnOnce(&mut Command),
) -> (Host, Arc<Mutex<Vec<Value>>>) {
    let (llm, bodies) = chat();
    let (data, settings_path, embed_url) =
        (dir.join("data"), settings.to_owned(), embed.url.clone());
    let host = Host::configured(move |command, addr| {
        command
            .args(["--contract-asr", "--contract-polish"])
            .env("OPENVOICE_ASR_URL", format!("http://{addr}"))
            .env("OPENVOICE_LLM_URL", llm)
            .env("OPENVOICE_TOOLS", "1")
            .env("OPENVOICE_DATA_DIR", data)
            .env("OPENVOICE_NOTES", settings_path)
            .env("OPENVOICE_EMBED_URL", embed_url)
            .env("OPENVOICE_EMBED_MODEL", "fixture/embed");
        more(command);
    });
    notes_when(&host, |n| n["indexing"] == "ready" && n["files"] == 2);
    (host, bodies)
}

pub(super) fn two_notes(name: &str) -> (PathBuf, PathBuf, PathBuf) {
    let dir = folder(name);
    let notes = dir.join("notes");
    std::fs::create_dir(&notes).unwrap();
    std::fs::write(
        notes.join("launch.md"),
        "# Launch\n\nWe ship the launch on Monday. Sam owns the demo.",
    )
    .unwrap();
    std::fs::write(
        notes.join("cat.txt"),
        "My cat likes fish and sleeps all day.",
    )
    .unwrap();
    let settings = dir.join("notes.json");
    std::fs::write(
        &settings,
        json!({"folders": [notes], "min_score": 0.3}).to_string(),
    )
    .unwrap();
    (dir, notes, settings)
}

// A listen session in respond mode looks in the notes too.
#[test]
fn a_spoken_request_is_answered_from_the_notes() {
    let (dir, notes, settings) = two_notes("listen");
    let embed = embedder_with(words);
    let (host, bodies) = agent(&dir, &settings, &embed);
    let mut ws = host.connect("", &[]);
    let mut input = start();
    input["options"] = json!({"mode": "respond", "request_id": "case"});
    ready(&mut ws, input);
    let mut ws = send_audio(ws, &[vec![3; 640]]);
    reply(
        host.upload(&[3; 640]),
        200,
        &json!({"text": "When do we ship the launch?", "language": "en"}).to_string(),
    );
    event(&mut ws, "transcript");
    assert_eq!(event(&mut ws, "delta")["text"], "Monday.");
    let r = event(&mut ws, "final")["result"].clone();
    assert_eq!(r["notes"], json!([notes.join("launch.md")]), "{r}");
    assert_eq!(r["models"]["embed"], "fixture/embed");
    assert!(r["timings_ms"]["notes"].is_u64());
    done(&mut ws);
    let body = bodies.lock().unwrap().remove(0);
    assert!(body.get("tools").is_none(), "{body}");
    drop(host);
    std::fs::remove_dir_all(dir).unwrap();
}

// As Python's respond with notes: matching passages go in the prompt and
// keep the web lookups away; a follow-up to an answer from notes that
// matches nothing is told so, and still gets no lookups.
#[test]
fn respond_answers_from_the_notes() {
    let (dir, notes, settings) = two_notes("respond");
    let embed = embedder_with(words);
    let (host, bodies) = agent(&dir, &settings, &embed);

    let first = post(
        &host,
        "/v1/respond",
        &json!({"request_id": "r1", "text": "when do we ship the launch"}),
    );
    assert_eq!(first["text"], "Monday.");
    assert_eq!(first["notes"], json!([notes.join("launch.md")]));
    assert_eq!(first["models"]["embed"], "fixture/embed");
    assert!(first["timings_ms"]["notes"].is_u64());
    let body = bodies.lock().unwrap().remove(0);
    assert!(body.get("tools").is_none(), "{body}");
    let user = body["messages"].as_array().unwrap().last().unwrap()["content"]
        .as_str()
        .unwrap()
        .to_owned();
    assert_eq!(
        user,
        "when do we ship the launch\n\nFrom the user's notes:\n\n[notes/launch.md - Launch]\nWe ship the launch on Monday. Sam owns the demo."
    );
    let query = embed.seen.lock().unwrap().last().unwrap().clone();
    assert_eq!(
        query,
        [
            "Instruct: Given a request or a dictated sentence, retrieve passages from the user's notes about the same subject\nQuery: when do we ship the launch"
        ]
    );

    // A follow-up that matches nothing, after an answer from notes.
    let history = json!([{"role": "user", "content": "when do we ship the launch"},
                         {"role": "assistant", "content": "Monday."}]);
    let second = post(
        &host,
        "/v1/respond",
        &json!({"request_id": "r2", "text": "wifi password please", "history": history}),
    );
    assert!(second.get("notes").is_none(), "{second}");
    assert_eq!(second["models"]["embed"], "fixture/embed");
    let body = bodies.lock().unwrap().remove(0);
    assert!(body.get("tools").is_none(), "{body}");
    let user = body["messages"].as_array().unwrap().last().unwrap()["content"]
        .as_str()
        .unwrap()
        .to_owned();
    assert!(user.ends_with("(Nothing in the user's notes matched this request. About the user, their notes or their plans, answer only from what this conversation already says, or say you don't know.)"), "{user}");

    // Without notes in play, the lookups are offered.
    let third = post(
        &host,
        "/v1/respond",
        &json!({"request_id": "r3", "text": "wifi password please"}),
    );
    assert!(third.get("notes").is_none(), "{third}");
    let body = bodies.lock().unwrap().remove(0);
    assert!(body["tools"].is_array(), "{body}");
    drop(host);
    std::fs::remove_dir_all(dir).unwrap();
}

/// The recognizer request's `prompt` field, if any.
fn asr_prompt(body: &[u8]) -> Option<String> {
    let body = String::from_utf8_lossy(body);
    let (_, rest) = body.split_once("name=\"prompt\"\r\n\r\n")?;
    Some(rest.split_once("\r\n--")?.0.to_owned())
}

// As Python's learn_terms (#318, notes step 3): in a dictation session,
// the terms of the notes an utterance matches go to the recognizer for the
// utterances after it, after the user's own.
#[test]
fn a_dictation_session_spells_the_next_utterance_from_the_notes() {
    let dir = folder("dictation");
    let notes = dir.join("notes");
    std::fs::create_dir(&notes).unwrap();
    std::fs::write(
        notes.join("launch.md"),
        "# Launch\n\nWe ship the launch with openJiuwen and WorkSwarm.",
    )
    .unwrap();
    std::fs::write(
        notes.join("cat.txt"),
        "My cat likes fish and sleeps all day.",
    )
    .unwrap();
    let settings = dir.join("notes.json");
    std::fs::write(
        &settings,
        json!({"folders": [notes], "min_score": 0.3, "extra_terms": ["WorkSwarm", "Nowhere"]})
            .to_string(),
    )
    .unwrap();
    let embed = embedder_with(words);
    let (host, _) = agent(&dir, &settings, &embed);

    let mut ws = host.connect("", &[]);
    let mut input = start();
    input["vad"] = json!({"model":"level","partials":false,"end_silence_ms":200});
    input["options"] = json!({"mode": "polish", "request_id": "case",
        "dictionary": [{"term": "Qwen3"}, {"term": "workswarm"}]});
    ready(&mut ws, input);
    let one = |sample: i16| [sample.to_le_bytes().repeat(16 * 192), vec![0; 2 * 16 * 192]].concat();
    let mut utterance = |n: u64, sample: i16, raw: &str| {
        ws.send(Message::binary(one(sample))).unwrap();
        event(&mut ws, "speech_start");
        event(&mut ws, "speech_end");
        let (stream, body) = request(&host.stub, "/v1/audio/transcriptions", 99_999);
        reply(
            stream,
            200,
            &json!({"text": raw, "language": "en"}).to_string(),
        );
        event(&mut ws, "transcript");
        assert_eq!(event(&mut ws, "final")["utterance"], n);
        asr_prompt(&body)
    };

    // The user's own terms only, until an utterance matches a note.
    assert_eq!(
        utterance(1, 7000, "when do we ship the launch").as_deref(),
        Some("Qwen3, workswarm")
    );
    let query = "Instruct: Given a request or a dictated sentence, retrieve passages from the user's notes about the same subject\nQuery: when do we ship the launch";
    let end = Instant::now() + WAIT;
    while !embed.seen.lock().unwrap().iter().any(|t| t == &[query]) {
        assert!(Instant::now() < end, "no query");
        sleep(Duration::from_millis(10));
    }
    sleep(Duration::from_millis(200));
    // Its terms and the extra terms it mentions, without the user's own.
    assert_eq!(
        utterance(2, 7001, "ok").as_deref(),
        Some("Qwen3, workswarm, openJiuwen")
    );
    stop(&mut ws);
    done(&mut ws);
    // "ok" is too short to look up.
    assert_eq!(
        embed
            .seen
            .lock()
            .unwrap()
            .iter()
            .filter(|t| t[0].contains("Query: "))
            .count(),
        1
    );
    drop(host);
    std::fs::remove_dir_all(dir).unwrap();
}
