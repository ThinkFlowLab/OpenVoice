use serde_json::json;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::Mutex;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};
use std::thread::{self, JoinHandle};
use std::time::Duration;

pub struct Stub {
    pub url: String,
    stop: Arc<AtomicBool>,
    state: Arc<Mutex<State>>,
    thread: Option<JoinHandle<std::io::Result<()>>>,
}
impl Stub {
    pub fn start(route: &'static str) -> Result<Self, String> {
        Self::bind(route, 0)
    }

    pub fn bind(route: &'static str, port: u16) -> Result<Self, String> {
        let listener =
            TcpListener::bind(("127.0.0.1", port)).map_err(|e| format!("bind model stub: {e}"))?;
        let url = format!(
            "http://{}",
            listener.local_addr().map_err(|e| e.to_string())?
        );
        listener.set_nonblocking(true).map_err(|e| e.to_string())?;
        let stop = Arc::new(AtomicBool::new(false));
        let state = Arc::new(Mutex::new(State::default()));
        let (thread_stop, thread_state) = (stop.clone(), state.clone());
        let thread = thread::spawn(move || {
            while !thread_stop.load(Ordering::SeqCst) {
                match listener.accept() {
                    Ok((stream, _)) => {
                        serve_mock(stream, route, &thread_state)?;
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                        thread::sleep(Duration::from_millis(10))
                    }
                    Err(e) => return Err(e),
                }
            }
            Ok(())
        });
        Ok(Self {
            url,
            stop,
            state,
            thread: Some(thread),
        })
    }

    // An accidental I/O failure can look like a deliberate model outage.
    pub fn finish(mut self) -> Result<(), String> {
        self.join()
    }

    fn join(&mut self) -> Result<(), String> {
        self.stop.store(true, Ordering::SeqCst);
        if let Some(thread) = self.thread.take() {
            thread
                .join()
                .map_err(|_| "model stub panicked")?
                .map_err(|e| format!("model stub {}: {e}", self.url))?;
        }
        Ok(())
    }
}
impl Drop for Stub {
    fn drop(&mut self) {
        if let Err(e) = self.join() {
            eprintln!("{e}")
        }
    }
}

pub const ASR: &str = "/v1/audio/transcriptions";
pub const CHAT: &str = "/v1/chat/completions";

#[derive(Clone, Copy, Default)]
pub enum Reply {
    Speech(&'static str),
    // Public speech has no synthetic markers. VAD can trim or transform it.
    VadSpeech(&'static str),
    Text(&'static str),
    #[default]
    Fail,
    Unavailable,
    Truncate,
    Checkpoint,
    Resume,
}

#[derive(Default)]
struct State {
    reply: Reply,
    calls: usize,
    held: Option<TcpStream>,
}

impl Stub {
    pub fn set(&self, reply: Reply) {
        *self.state.lock().unwrap() = State {
            reply,
            ..State::default()
        };
    }

    pub fn holding_tail(&self) -> bool {
        self.state.lock().unwrap().held.is_some()
    }

    pub fn calls(&self) -> usize {
        self.state.lock().unwrap().calls
    }
}

pub fn read_request(stream: &mut TcpStream) -> std::io::Result<Vec<u8>> {
    // BSD sockets can inherit O_NONBLOCK from the listener. Read the full upload.
    stream.set_nonblocking(false)?;
    stream.set_read_timeout(Some(Duration::from_secs(3)))?;
    stream.set_write_timeout(Some(Duration::from_secs(3)))?;
    let mut request = Vec::new();
    let mut buf = [0u8; 8192];
    let mut total = None;
    let deadline = std::time::Instant::now() + Duration::from_secs(5);
    loop {
        if std::time::Instant::now() >= deadline {
            return Err(std::io::Error::new(
                std::io::ErrorKind::TimedOut,
                "stub upload deadline",
            ));
        }
        let n = stream.read(&mut buf)?;
        if n == 0 {
            return if request.is_empty() {
                Ok(request)
            } else {
                Err(std::io::Error::other("partial model request"))
            };
        }
        request.extend_from_slice(&buf[..n]);
        if total.is_none() {
            if let Some(end) = request.windows(4).position(|w| w == b"\r\n\r\n") {
                let headers = String::from_utf8_lossy(&request[..end]);
                let len = headers
                    .lines()
                    .filter_map(|line| line.split_once(':'))
                    .find(|(key, _)| key.eq_ignore_ascii_case("content-length"))
                    .and_then(|(_, value)| value.trim().parse::<usize>().ok());
                if request.starts_with(b"POST ") && len.unwrap_or(0) == 0 {
                    return Err(std::io::Error::other(
                        "model POST needs a body and Content-Length",
                    ));
                }
                let len = len.unwrap_or(0);
                total = Some(len.saturating_add(end + 4));
            }
        }
        if request.len() > 4_000_000 {
            return Err(std::io::Error::other("mock request too large"));
        }
        if total.is_some_and(|n| request.len() >= n) {
            break;
        }
    }
    Ok(request)
}

fn serve_mock(mut stream: TcpStream, route: &str, state: &Mutex<State>) -> std::io::Result<()> {
    let request = read_request(&mut stream)?;
    if request.is_empty() {
        return Ok(());
    }
    let (status, body) = if request.starts_with(format!("POST {route} ").as_bytes()) {
        let reply = {
            let mut state = state.lock().unwrap();
            state.calls += 1;
            if route == ASR
                && !matches!(
                    state.reply,
                    Reply::Checkpoint | Reply::Resume | Reply::VadSpeech(_)
                )
                && !request
                    .windows(crate::privacy::HEAD.len())
                    .any(|w| w == crate::privacy::HEAD)
            {
                return Err(std::io::Error::other("missing synthetic PCM in ASR upload"));
            }
            match state.reply {
                Reply::Checkpoint | Reply::Resume => {
                    use crate::privacy::{FIRST, HEAD, SECOND, TAIL};
                    let has = |m: &[u8]| request.windows(m.len()).any(|w| w == m);
                    match (state.reply, state.calls, has(HEAD), has(TAIL)) {
                        (Reply::Checkpoint, 1, true, false) => Reply::Speech(FIRST),
                        (Reply::Checkpoint, 2, false, true) => {
                            // Withhold the response until the first host is reaped.
                            state.held = Some(stream);
                            return Ok(());
                        }
                        (Reply::Resume, 1, false, true) => Reply::Speech(SECOND),
                        _ => Reply::Fail,
                    }
                }
                reply => reply,
            }
        };
        match reply {
            Reply::Checkpoint | Reply::Resume=>unreachable!(),
            Reply::Speech(raw) | Reply::VadSpeech(raw) => ("200 OK", json!({"text":raw,"language":"en"})),
            Reply::Text(text) => ("200 OK",json!({"choices":[{"message":{"role":"assistant","content":text},"finish_reason":"stop"}]})),
            Reply::Fail => ("500 Internal Server Error",json!({"error":"failed"})),
            Reply::Unavailable => ("503 Service Unavailable",json!({"error":"loading"})),
            Reply::Truncate => return stream.write_all(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 100\r\nConnection: close\r\n\r\n{"),
        }
    } else if request.starts_with(b"GET /v1/models ") {
        ("200 OK", json!({"data":[]}))
    } else {
        ("404 Not Found", json!({}))
    };
    let body = body.to_string();
    write!(stream, "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}", body.len(), body)
}
