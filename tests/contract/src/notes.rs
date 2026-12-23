//! The user's notes folders (OPENVOICE_NOTES): off without a settings file,
//! and its index deleted; on, the notes are embedded by the `embed` route,
//! counted in /v1/capabilities, their terms listed and indexed again on
//! request. In a dictation session, the terms of the notes an utterance
//! matches spell the next utterances. Chinese names are terms, and a PDF's
//! text is indexed.
use crate::{http::request, Host, TempDir};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

const MODEL: &str = "contract-embed";

/// The embedding and text models' server. Each embedding request's texts
/// are answered with a bag of words per text (of what follows "Query: "),
/// listed in reverse order with its `index`. Each chat request's body is
/// answered "Monday." as a stream; the model list is empty. Each speech
/// upload but a warm-up is answered with the next of `heard`, and its
/// `prompt` field kept in `prompts` (served on a port of its own: the Rust
/// host takes no speech model on the text model's port).
struct Embedder {
    url: String,
    seen: Arc<Mutex<Vec<Vec<String>>>>,
    chats: Arc<Mutex<Vec<Value>>>,
    heard: Arc<Mutex<Vec<&'static str>>>,
    prompts: Arc<Mutex<Vec<Option<String>>>>,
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
        let chats = Arc::new(Mutex::new(Vec::new()));
        let heard = Arc::new(Mutex::new(Vec::new()));
        let prompts = Arc::new(Mutex::new(Vec::new()));
        let stop = Arc::new(AtomicBool::new(false));
        let (log, chat_log, done) = (seen.clone(), chats.clone(), stop.clone());
        let speech = Speech {
            heard: heard.clone(),
            prompts: prompts.clone(),
        };
        let thread = thread::spawn(move || {
            while !done.load(Ordering::SeqCst) {
                match listener.accept() {
                    Ok((stream, _)) => serve(stream, &log, &chat_log, &speech)?,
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
            chats,
            heard,
            prompts,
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

/// A bag of words in 64 dimensions.
fn words(text: &str) -> Vec<f64> {
    let text = text.rsplit_once("Query: ").map_or(text, |(_, q)| q);
    let mut v = vec![0.0; 64];
    for word in text
        .to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
    {
        let hash = word.bytes().fold(0xcbf29ce484222325u64, |h, b| {
            (h ^ u64::from(b)).wrapping_mul(0x100000001b3)
        });
        v[(hash % 64) as usize] += 1.0;
    }
    v
}

fn respond_with(stream: &mut std::net::TcpStream, kind: &str, body: &str) -> Result<(), String> {
    write!(
        stream,
        "HTTP/1.1 200 OK\r\nContent-Type: {kind}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    )
    .map_err(|e| e.to_string())
}

struct Speech {
    heard: Arc<Mutex<Vec<&'static str>>>,
    prompts: Arc<Mutex<Vec<Option<String>>>>,
}

/// A multipart upload's `prompt` field, if any.
fn prompt_field(body: &[u8]) -> Option<String> {
    let body = String::from_utf8_lossy(body);
    let (_, rest) = body.split_once("name=\"prompt\"")?;
    let (_, value) = rest.split_once("\r\n\r\n")?;
    Some(value.split_once("\r\n--")?.0.to_owned())
}

fn serve(
    stream: std::net::TcpStream,
    seen: &Mutex<Vec<Vec<String>>>,
    chats: &Mutex<Vec<Value>>,
    speech: &Speech,
) -> Result<(), String> {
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
    let mut stream = reader.into_inner();
    if line.starts_with("GET /v1/models ") {
        return respond_with(&mut stream, "application/json", r#"{"data":[]}"#);
    }
    if line.trim() == "POST /v1/audio/transcriptions HTTP/1.1" {
        let warm = body.windows(10).any(|w| w == b"\"warm.wav\"");
        let text = if warm {
            ""
        } else {
            speech.prompts.lock().unwrap().push(prompt_field(&body));
            let mut heard = speech.heard.lock().unwrap();
            if heard.is_empty() {
                return Err("unexpected speech upload".into());
            }
            heard.remove(0)
        };
        let reply = json!({"text": text, "language": "en"}).to_string();
        return respond_with(&mut stream, "application/json", &reply);
    }
    if line.trim() == "POST /v1/chat/completions HTTP/1.1" {
        chats
            .lock()
            .unwrap()
            .push(serde_json::from_slice(&body).map_err(|e| e.to_string())?);
        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"Monday.\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n";
        return respond_with(&mut stream, "text/event-stream", sse);
    }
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
        .map(|(i, t)| json!({"index": i, "embedding": words(t)}))
        .collect();
    seen.lock().unwrap().push(texts);
    let body = json!({"object": "list", "data": data}).to_string();
    respond_with(&mut stream, "application/json", &body)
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
    let embed = Embedder::start()?;
    // The speech model: the same stub on a port of its own.
    let speech = Embedder::start()?;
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
        ("OPENVOICE_ASR_URL", speech.url.as_str()),
        ("OPENVOICE_ASR_FAST_URL", "none"),
        ("OPENVOICE_LLM_URL", embed.url.as_str()),
        ("OPENVOICE_MT_URL", embed.url.as_str()),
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
    respond_from_notes(&host, &embed, &notes)?;
    dictation_from_notes(&host, &embed, &speech)?;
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
    names_and_pdf(command, &models, &embed)?;
    embed.finish()?;
    speech.finish()
}

/// A one-page PDF whose page shows `line` in Helvetica.
fn pdf(line: &str) -> Vec<u8> {
    let content = format!("BT /F1 12 Tf 72 760 Td 14 TL ({line}) Tj T* ET");
    let objects = [
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>".to_owned(),
        format!("<< /Length {} >>\nstream\n{content}\nendstream", content.len()),
        "<< /Type /Page /Parent 4 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 1 0 R >> >> \
         /Contents 2 0 R >>"
            .to_owned(),
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>".to_owned(),
        "<< /Type /Catalog /Pages 4 0 R >>".to_owned(),
    ];
    let mut out = String::from("%PDF-1.4\n");
    let mut offsets = Vec::new();
    for (i, body) in objects.iter().enumerate() {
        offsets.push(out.len());
        out += &format!("{} 0 obj\n{body}\nendobj\n", i + 1);
    }
    let xref = out.len();
    out += &format!("xref\n0 {}\n0000000000 65535 f \n", objects.len() + 1);
    for o in offsets {
        out += &format!("{o:010} 00000 n \n");
    }
    out += &format!(
        "trailer\n<< /Size {} /Root 5 0 R >>\nstartxref\n{xref}\n%%EOF\n",
        objects.len() + 1
    );
    out.into_bytes()
}

/// Chinese names in a note are terms, as jieba finds them; a PDF's text is
/// indexed.
fn names_and_pdf(command: &str, models: &[(&str, &str)], embed: &Embedder) -> Result<(), String> {
    let folder = TempDir::new()?;
    let notes = folder.0.join("notes");
    std::fs::create_dir(&notes).map_err(|e| e.to_string())?;
    write(
        &notes.join("会议.md"),
        "# 会议\n\n张伟和王芳明天去上海见阿里巴巴的人。",
    )?;
    std::fs::write(
        notes.join("plan.pdf"),
        pdf("Sam met Priya about openJiuwen."),
    )
    .map_err(|e| e.to_string())?;
    let settings = folder.0.join("notes.json");
    write(&settings, &json!({"folders": [notes]}).to_string())?;
    let mut on = models.to_vec();
    on.push((
        "OPENVOICE_NOTES",
        settings.to_str().ok_or("temporary path is not UTF-8")?,
    ));
    let before = embed.seen().len();
    let host = Host::start_in(command, None, &on, Arc::new(TempDir::new()?))?;
    let ready = notes_when(&host, |n| n["indexing"] == "ready" && n["files"] == 2)?;
    check(
        "a Chinese note and a PDF are indexed",
        ready["passages"] == 2 && ready["skipped"] == 0,
        &ready,
    )?;
    let seen = embed.seen()[before..].to_vec();
    check(
        "a PDF's text is embedded",
        seen == [
            vec!["Sam met Priya about openJiuwen.".to_owned()],
            vec!["会议\n张伟和王芳明天去上海见阿里巴巴的人。".to_owned()],
        ],
        format!("{seen:?}"),
    )?;
    let (status, terms) = request(host.port, "GET", "/v1/notes/terms", "application/json", &[])?;
    let want = json!([
        {"term": "openJiuwen", "alias": "open jiuwen", "files": 1},
        {"term": "Priya", "alias": null, "files": 1},
        {"term": "上海", "alias": null, "files": 1},
        {"term": "张伟", "alias": null, "files": 1},
        {"term": "王芳", "alias": null, "files": 1},
        {"term": "阿里巴巴", "alias": null, "files": 1},
    ]);
    check(
        "Chinese names and a PDF's terms are listed",
        status == 200 && terms["terms"] == want,
        &terms,
    )?;
    host.finish(false)
}

/// Respond with notes on: the matching passage goes in the prompt, the
/// result names its file and the embedding model; a follow-up to that
/// answer which matches nothing is told so.
fn respond_from_notes(
    host: &Host,
    embed: &Embedder,
    notes: &std::path::Path,
) -> Result<(), String> {
    let ask = |body: Value| -> Result<(Value, Value), String> {
        let before = embed.chats.lock().unwrap().len();
        let (status, result) = request(
            host.port,
            "POST",
            "/v1/respond",
            "application/json",
            body.to_string().as_bytes(),
        )?;
        if status != 200 {
            return Err(format!("respond: HTTP {status} {result}"));
        }
        let chats = embed.chats.lock().unwrap();
        let chat = chats
            .get(before)
            .cloned()
            .ok_or("respond: the text model was not asked")?;
        let user = chat["messages"]
            .as_array()
            .and_then(|m| m.last())
            .map(|m| m["content"].clone())
            .unwrap_or_default();
        Ok((result, user))
    };
    let launch = notes
        .join("launch.md")
        .canonicalize()
        .map_err(|e| e.to_string())?;
    let (result, user) =
        ask(json!({"request_id": "notes-1", "text": "when do we ship the launch"}))?;
    check(
        "respond names the notes it used",
        result["text"] == "Monday."
            && result["notes"] == json!([launch])
            && result["models"]["embed"] == MODEL
            && result["timings_ms"]["notes"].is_u64(),
        &result,
    )?;
    check(
        "respond puts the matching passage in the prompt",
        user == "when do we ship the launch\n\nFrom the user's notes:\n\n[notes/launch.md - Launch]\n\
                 We ship the launch on Monday. Sam owns the demo of openJiuwen.",
        &user,
    )?;
    let query = embed.seen().last().cloned().unwrap_or_default();
    check(
        "notes are searched with the query instruction",
        query
            == ["Instruct: Given a request or a dictated sentence, retrieve passages from the user's notes \
                 about the same subject\nQuery: when do we ship the launch"],
        format!("{query:?}"),
    )?;
    let history = json!([{"role": "user", "content": "when do we ship the launch"},
                         {"role": "assistant", "content": "Monday."}]);
    let (result, user) = ask(
        json!({"request_id": "notes-2", "text": "wifi password please",
                                    "history": history}),
    )?;
    check(
        "a follow-up that matches no note is told so",
        result.get("notes").is_none()
            && result["models"]["embed"] == MODEL
            && user.as_str().is_some_and(|u| u.ends_with(
                "(Nothing in the user's notes matched this request. About the user, their notes or their \
                 plans, answer only from what this conversation already says, or say you don't know.)",
            )),
        format!("{result} {user}"),
    )
}

/// As Python's learn_terms: in a polish session, the terms of the notes an
/// utterance matches go to the recognizer for the utterances after it,
/// after the user's own; a short utterance looks nothing up.
fn dictation_from_notes(host: &Host, embed: &Embedder, speech: &Embedder) -> Result<(), String> {
    use crate::listen::{done, event, level_utterance, session, stop};
    *speech.heard.lock().unwrap() = vec!["when do we ship the launch", "ok"];
    let before = embed.seen().len();
    let options = json!({"mode": "polish", "dictionary": [{"term": "Qwen3"}, {"term": "sam"}]});
    let mut ws = session(host, "level", options)?;
    level_utterance(&mut ws, 1)?;
    event(&mut ws, "transcript", 1)?;
    event(&mut ws, "final", 1)?;
    let query =
        "Instruct: Given a request or a dictated sentence, retrieve passages from the user's \
                 notes about the same subject\nQuery: when do we ship the launch";
    let deadline = Instant::now() + Duration::from_secs(15);
    while !embed.seen()[before..].iter().any(|t| t == &[query]) {
        if Instant::now() > deadline {
            return Err("the dictation never looked in the notes".into());
        }
        thread::sleep(Duration::from_millis(20));
    }
    let looked = embed.seen().len();
    // The lookup's reply, then the terms it found.
    thread::sleep(Duration::from_millis(300));
    level_utterance(&mut ws, 2)?;
    event(&mut ws, "transcript", 2)?;
    event(&mut ws, "final", 2)?;
    stop(&mut ws)?;
    done(&mut ws)?;
    let prompts = speech.prompts.lock().unwrap().clone();
    check(
        "a dictation spells the next utterance from the notes it matches",
        prompts
            == [
                Some("Qwen3, sam".into()),
                Some("Qwen3, sam, openJiuwen".into()),
            ],
        format!("{prompts:?}"),
    )?;
    thread::sleep(Duration::from_millis(300));
    check(
        "a short utterance looks nothing up",
        embed.seen().len() == looked,
        format!("{:?}", &embed.seen()[looked..]),
    )
}
