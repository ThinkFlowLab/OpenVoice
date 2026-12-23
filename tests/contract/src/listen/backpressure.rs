//! Backpressure (#318): with utterances waiting for a slow recognizer, a
//! session pauses reading instead of failing, and recognizes every one of
//! them in order once the recognizer catches up. As Python's
//! QUEUED_UTTERANCES, which docs/subsystems/voice-sessions.md documents.
use super::{send, stop, Check, Host, Message, Socket, Stub, CHAT};
use crate::models::read_request;
use serde_json::{json, Value};
use std::io::Write;
use std::net::TcpListener;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

/// More than the eight a session used to hold before ending: the ninth
/// waiting behind the one in recognition ended it with rate_limited.
const UTTERANCES: usize = 10;
/// How long the recognizer holds the first utterance.
const HOLD: Duration = Duration::from_millis(1500);

/// A recognizer that answers the k-th upload "Utterance k.", holding the
/// first one for HOLD.
struct Recognizer {
    url: String,
    calls: Arc<AtomicUsize>,
    stop: Arc<AtomicBool>,
    thread: Option<thread::JoinHandle<Result<(), String>>>,
}

impl Recognizer {
    fn start() -> Result<Self, String> {
        let listener = TcpListener::bind(("127.0.0.1", 0)).map_err(|e| e.to_string())?;
        let url = format!(
            "http://{}",
            listener.local_addr().map_err(|e| e.to_string())?
        );
        listener.set_nonblocking(true).map_err(|e| e.to_string())?;
        let calls = Arc::new(AtomicUsize::new(0));
        let stop = Arc::new(AtomicBool::new(false));
        let (count, done) = (calls.clone(), stop.clone());
        let thread = thread::spawn(move || {
            while !done.load(Ordering::SeqCst) {
                let mut stream = match listener.accept() {
                    Ok((stream, _)) => stream,
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                        thread::sleep(Duration::from_millis(5));
                        continue;
                    }
                    Err(e) => return Err(e.to_string()),
                };
                let request = read_request(&mut stream).map_err(|e| e.to_string())?;
                let body = if request.starts_with(b"POST /v1/audio/transcriptions ") {
                    let k = count.fetch_add(1, Ordering::SeqCst) + 1;
                    if k == 1 {
                        thread::sleep(HOLD);
                    }
                    json!({"text": format!("Utterance {k}."), "language": "en"})
                } else {
                    json!({"data": []})
                }
                .to_string();
                // The host may have gone: a failed reply is no stub error.
                let _ = write!(
                    stream,
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
            }
            Ok(())
        });
        Ok(Self {
            url,
            calls,
            stop,
            thread: Some(thread),
        })
    }

    fn finish(mut self) -> Result<(), String> {
        self.stop.store(true, Ordering::SeqCst);
        match self.thread.take().map(|t| t.join()) {
            Some(Ok(result)) => result.map_err(|e| format!("recognizer stub: {e}")),
            Some(Err(_)) => Err("recognizer stub panicked".into()),
            None => Ok(()),
        }
    }
}

/// One utterance for the level detector: 256 ms of speech, then 320 ms of
/// silence, more than the 200 ms that ends it.
fn utterance() -> Vec<u8> {
    let speech = [7000i16.to_le_bytes(), (-7000i16).to_le_bytes()]
        .concat()
        .repeat(256 * 8);
    [speech, vec![0; 320 * 32]].concat()
}

fn open(host: &Host) -> Result<Socket, String> {
    let mut ws = crate::connect_ws(host, None)?;
    let start = json!({"type":"start","audio":{"encoding":"pcm_s16le","sample_rate":16000,"channels":1},
        "vad":{"model":"level","partials":false,"end_silence_ms":200},
        "options":{"mode":"transcribe"}});
    send(&mut ws, Message::text(start.to_string()))?;
    crate::expect_event(&mut ws, "ready")?;
    Ok(ws)
}

pub fn run(command: &str) -> Check {
    let recognizer = Recognizer::start()?;
    let chat = Stub::start(CHAT)?;
    let host = Host::start_with(
        command,
        None,
        &[
            ("OPENVOICE_ASR_URL", recognizer.url.as_str()),
            ("OPENVOICE_ASR_FAST_URL", "none"),
            ("OPENVOICE_LLM_URL", &chat.url),
            ("OPENVOICE_MT_URL", &chat.url),
        ],
    )?;
    let mut ws = open(&host)?;
    // All of it while the first is being recognized; the host may stop
    // reading part way, so what it has not read waits in the socket.
    for _ in 0..UTTERANCES {
        send(&mut ws, Message::binary(utterance()))?;
    }
    stop(&mut ws)?;
    let deadline = Instant::now() + Duration::from_secs(30);
    let mut finals = Vec::new();
    let mut ended = 0;
    loop {
        if Instant::now() > deadline {
            return Err("backpressure: the session never finished".into());
        }
        let event: Value = crate::read_event(&mut ws)?;
        match event["type"].as_str() {
            Some("speech_end") => ended += 1,
            Some("final") => {
                finals.push((event["utterance"].clone(), event["result"]["raw"].clone()))
            }
            Some("done") => break,
            Some("error") => return Err(format!("backpressure: the session failed: {event}")),
            _ => {}
        }
    }
    super::close(&mut ws, 1000)?;
    let want: Vec<(Value, Value)> = (1..=UTTERANCES)
        .map(|k| (json!(k), json!(format!("Utterance {k}."))))
        .collect();
    if ended != UTTERANCES || finals != want {
        return Err(format!(
            "backpressure: expected {UTTERANCES} utterances recognized in order, got {ended} ended and finals {finals:?}"
        ));
    }
    let calls = recognizer.calls.load(Ordering::SeqCst);
    if calls != UTTERANCES {
        return Err(format!(
            "backpressure: {calls} uploads for {UTTERANCES} utterances"
        ));
    }
    host.finish(false)?;
    recognizer.finish()?;
    chat.finish()?;
    println!(
        "PASS backpressure: {UTTERANCES} utterances behind a slow recognizer, none dropped, in order"
    );
    Ok(())
}
