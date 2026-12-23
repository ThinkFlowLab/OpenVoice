mod asr_exit;
#[cfg(test)]
mod cleanup;
mod http;
mod jobs;
mod listen;
mod models;
mod notes;
mod privacy;
mod process;

use process::Group;
use std::env;
use std::fs;
use std::io::Write;
use std::net::{TcpListener, TcpStream};
use std::os::unix::{fs::DirBuilderExt, process::ExitStatusExt};
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Result<Self, String> {
        // Parallel fixtures can observe the same wall-clock tick.
        static NEXT: AtomicUsize = AtomicUsize::new(0);
        let sequence = NEXT.fetch_add(1, Ordering::Relaxed);
        let nonce = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_err(|e| e.to_string())?
            .as_nanos();
        let path = env::temp_dir().join(format!(
            "openvoice-contract-{}-{nonce}-{sequence}",
            std::process::id()
        ));
        fs::DirBuilder::new()
            .mode(0o700)
            .create(&path)
            .map_err(|e| format!("create test data directory: {e}"))?;
        Ok(Self(path))
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

struct Host {
    group: Group,
    port: u16,
    _data: Arc<TempDir>,
    logs: privacy::Logs,
}

impl Host {
    fn stop(&mut self, crash: bool) -> Result<(), String> {
        if self.group.exited().map_err(|e| e.to_string())? {
            let status = self.group.kill_and_reap().map_err(|e| e.to_string())?;
            return Err(format!("host exited unexpectedly: {status}"));
        }
        if !crash {
            self.group.terminate().map_err(|e| e.to_string())?;
            let deadline = Instant::now() + Duration::from_secs(3);
            while !self.group.exited().map_err(|e| e.to_string())? {
                if Instant::now() >= deadline {
                    return Err("host shutdown timed out".into());
                }
                thread::sleep(Duration::from_millis(20));
            }
        }
        let status = self.group.kill_and_reap().map_err(|e| e.to_string())?;
        if (crash && status.signal() == Some(libc::SIGKILL))
            || (!crash && (status.success() || status.signal() == Some(libc::SIGTERM)))
        {
            Ok(())
        } else {
            Err(format!("unexpected host shutdown: {status}"))
        }
    }

    fn finish(mut self, crash: bool) -> Result<(), String> {
        self.stop(crash)?;
        let [out, err] = self.logs.check()?;
        println!("Host capture checked (stdout {out} bytes, stderr {err} bytes)");
        Ok(())
    }

    fn start(command: &str, token: Option<&str>) -> Result<Self, String> {
        Self::start_with(command, token, &[])
    }
    fn start_with(
        command: &str,
        token: Option<&str>,
        envs: &[(&str, &str)],
    ) -> Result<Self, String> {
        Self::start_in(command, token, envs, Arc::new(TempDir::new()?))
    }
    fn start_in(
        command: &str,
        token: Option<&str>,
        envs: &[(&str, &str)],
        data: Arc<TempDir>,
    ) -> Result<Self, String> {
        let listener = TcpListener::bind(("127.0.0.1", 0)).map_err(|e| e.to_string())?;
        let port = listener.local_addr().map_err(|e| e.to_string())?.port();
        drop(listener);
        let mut process = Command::new("sh");
        process.arg("-c").arg(format!("exec {command}"));
        for (key, _) in env::vars_os() {
            if key.to_string_lossy().starts_with("OPENVOICE_") {
                process.env_remove(key);
            }
        }
        process.env("OPENVOICE_WARM_UP", "0");
        process.env("NO_PROXY", "127.0.0.1");
        process.envs(envs.iter().copied());
        process.env("OPENVOICE_HOST", "127.0.0.1");
        process.env("OPENVOICE_PORT", port.to_string());
        process.env("OPENVOICE_DATA_DIR", &data.0);
        if let Some(token) = token {
            process.env("OPENVOICE_TOKEN", token);
        }
        let logs =
            privacy::Logs::capture(&mut process).map_err(|e| format!("capture host logs: {e}"))?;
        let group =
            Group::spawn(process.stdin(Stdio::null())).map_err(|e| format!("start host: {e}"))?;
        let host = Self {
            group,
            port,
            _data: data,
            logs,
        };
        host.wait_ready()
    }

    fn wait_ready(mut self) -> Result<Self, String> {
        let deadline = Instant::now() + Duration::from_secs(15);
        loop {
            if self.group.exited().map_err(|e| e.to_string())? {
                let status = self.group.kill_and_reap().map_err(|e| e.to_string())?;
                return Err(format!("host exited before becoming ready: {status}"));
            }
            if TcpStream::connect_timeout(
                &([127, 0, 0, 1], self.port).into(),
                Duration::from_millis(200),
            )
            .is_ok()
            {
                return Ok(self);
            }
            if Instant::now() >= deadline {
                return Err("host did not become ready within 15 seconds".into());
            }
            thread::sleep(Duration::from_millis(50));
        }
    }
}

fn parse_status(response: &str) -> Result<u16, String> {
    let mut parts = response
        .lines()
        .next()
        .ok_or("empty HTTP response")?
        .split_whitespace();
    let version = parts.next().ok_or("missing HTTP version")?;
    if version != "HTTP/1.1" && version != "HTTP/1.0" {
        return Err("invalid HTTP version".into());
    }
    let code = parts
        .next()
        .ok_or("missing HTTP status")?
        .parse::<u16>()
        .map_err(|_| "invalid HTTP status".to_string())?;
    if !(100..=599).contains(&code) {
        return Err("invalid HTTP status".into());
    }
    Ok(code)
}

fn request_status(port: u16, host_header: &str, headers: &str) -> Result<u16, String> {
    let mut stream = http::Wire::connect(port, 5)?;
    let request = format!("GET /v1/capabilities HTTP/1.1\r\nHost: {host_header}\r\n{headers}Connection: close\r\n\r\n");
    stream
        .write_all(request.as_bytes())
        .map_err(|e| e.to_string())?;
    let response = stream.response()?;
    parse_status(std::str::from_utf8(&response).map_err(|e| e.to_string())?)
}

fn expect(
    host: &Host,
    label: &str,
    host_header: &str,
    headers: &str,
    expected: u16,
) -> Result<(), String> {
    let actual =
        request_status(host.port, host_header, headers).map_err(|e| format!("{label}: {e}"))?;
    if actual != expected {
        return Err(format!("{label}: expected {expected}, got {actual}"));
    }
    println!("PASS {label}");
    Ok(())
}

fn run(command: &str, fixture: Option<&str>) -> Result<(), String> {
    let speech = fixture.map(listen::silero::load).transpose()?;
    let host = Host::start(command, None)?;
    expect(&host, "loopback", "127.0.0.1", "", 200)?;
    expect(
        &host,
        "foreign origin without token",
        "127.0.0.1",
        "Origin: https://example.invalid\r\n",
        403,
    )?;
    expect(
        &host,
        "foreign host without token",
        "example.invalid",
        "",
        403,
    )?;
    host.finish(false)?;

    let host = Host::start(command, Some("contract-test-token"))?;
    expect(&host, "missing token", "127.0.0.1", "", 401)?;
    expect(
        &host,
        "wrong token",
        "127.0.0.1",
        "Authorization: Bearer wrong\r\n",
        401,
    )?;
    expect(
        &host,
        "valid token",
        "127.0.0.1",
        "Authorization: Bearer contract-test-token\r\n",
        200,
    )?;
    listen::auth(&host)?;
    host.finish(false)?;
    listen::run(command, speech.as_deref())?;
    listen::model_exit(command).map_err(|e| format!("ASR process exit: {e}"))?;
    listen::backpressure::run(command)?;
    jobs::run(command)?;
    notes::run(command)?;
    Ok(())
}

fn main() {
    let mut args = env::args().skip(1);
    let flag = args.next();
    if flag.as_deref() == Some(asr_exit::ARG) && args.len() == 0 {
        if let Err(e) = asr_exit::child() {
            eprintln!("ASR child: {e}")
        }
        std::process::exit(1);
    }
    let usage = || -> ! {
        eprintln!("usage: contract --host-cmd '<command>' [--silero-pcm PATH]");
        std::process::exit(2)
    };
    if flag.as_deref() != Some("--host-cmd") {
        usage()
    }
    let command = args
        .next()
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| usage());
    let fixture = match args.next().as_deref() {
        None => None,
        Some("--silero-pcm") if args.len() == 1 => args.next(),
        _ => usage(),
    };
    if let Err(error) = run(&command, fixture.as_deref()) {
        eprintln!("FAIL {error}");
        std::process::exit(1);
    }
    if fixture.is_some() {
        println!("All implemented contract checks passed.");
    } else {
        println!(
            "SKIP positive Silero speech (supply --silero-pcm PATH). All other checks passed."
        );
    }
}

fn connect_ws(
    host: &Host,
    token: Option<&str>,
) -> Result<tungstenite::WebSocket<http::Wire>, String> {
    use tungstenite::client::IntoClientRequest;
    let stream = http::Wire::connect(host.port, 15)?;
    let mut req = format!("ws://127.0.0.1:{}/v1/listen", host.port)
        .into_client_request()
        .map_err(|e| e.to_string())?;
    if let Some(token) = token {
        req.headers_mut().insert(
            tungstenite::http::header::AUTHORIZATION,
            format!("Bearer {token}")
                .parse()
                .map_err(|e| format!("auth header: {e}"))?,
        );
    }
    let (socket, _) =
        tungstenite::client(req, stream).map_err(|e| format!("websocket handshake: {e}"))?;
    Ok(socket)
}

fn expect_event(
    ws: &mut tungstenite::WebSocket<http::Wire>,
    kind: &str,
) -> Result<serde_json::Value, String> {
    let value = read_event(ws).map_err(|e| format!("expected {kind}: {e}"))?;
    if value["type"] != kind {
        return Err(format!("expected {kind}, got {value}"));
    }
    Ok(value)
}

fn read_event(ws: &mut tungstenite::WebSocket<http::Wire>) -> Result<serde_json::Value, String> {
    use tungstenite::Message;
    // Ignore extensions and transport control frames, but bound unexpected traffic.
    for _ in 0..64 {
        let text = match ws.read().map_err(|e| e.to_string())? {
            Message::Text(text) => text,
            Message::Ping(_) | Message::Pong(_) => continue,
            _ => return Err("expected a JSON text frame".into()),
        };
        let v: serde_json::Value =
            serde_json::from_str(&text).map_err(|e| format!("invalid event JSON: {e}"))?;
        match v["type"].as_str().ok_or("missing event type")? {
            "ready" | "speech_start" | "speech_end" | "speech_dropped" | "partial"
            | "transcript" | "final" | "error" | "done" | "tool" | "delta" | "reset"
            | "confirm" => return Ok(v),
            _ => continue,
        }
    }
    Err("too many unrecognized frames".into())
}
#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Read;

    #[test]
    fn status_line_validation() {
        assert_eq!(parse_status("HTTP/1.1 200 OK\r\n\r\n").unwrap(), 200);
        assert_eq!(parse_status("HTTP/1.0 403 Forbidden\r\n\r\n").unwrap(), 403);
        for response in [
            "",
            "hello",
            "HTTP/2 200 OK",
            "HTTP/1.1 abc Bad",
            "HTTP/1.1 999 Bad",
        ] {
            assert!(parse_status(response).is_err());
        }
    }

    #[test]
    fn request_uses_http_and_reads_status() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(2)))
                .unwrap();
            let mut request = Vec::new();
            let mut buf = [0; 512];
            while !request.ends_with(b"\r\n\r\n") {
                let count = stream.read(&mut buf).unwrap();
                assert!(count > 0);
                request.extend_from_slice(&buf[..count]);
            }
            let request = String::from_utf8(request).unwrap();
            assert!(request.starts_with("GET /v1/capabilities HTTP/1.1\r\n"));
            assert!(request.contains("Host: 127.0.0.1\r\n"));
            stream
                .write_all(
                    b"HTTP/1.1 204 No Content\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                )
                .unwrap();
        });
        assert_eq!(request_status(port, "127.0.0.1", "").unwrap(), 204);
        server.join().unwrap();
    }

    #[test]
    fn test_data_directory_is_removed() {
        let dir = TempDir::new().unwrap();
        let path = dir.0.clone();
        fs::write(path.join("marker"), b"test").unwrap();
        drop(dir);
        assert!(!path.exists());
    }
}
