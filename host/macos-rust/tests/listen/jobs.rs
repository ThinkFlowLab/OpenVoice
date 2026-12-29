// /v1/jobs, black-box: each test has its own data folder and ASR stub.
use super::dictate::{BOUNDARY, form, speech, wav};
use super::*;
use std::path::PathBuf;

struct Data(PathBuf);

impl Data {
    fn new() -> Self {
        static NEXT: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
        let n = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("ov-jobs-{}-{n}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir(&dir).unwrap();
        Self(dir)
    }

    fn job(&self, id: &str) -> PathBuf {
        self.0.join("jobs").join(id)
    }
}

impl Drop for Data {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn launch(data: &Data) -> Host {
    Host::configured(|cmd, addr| {
        cmd.env("OPENVOICE_EXPERIMENTAL_ASR_PORT", addr.port().to_string())
            .env("OPENVOICE_JOBS", "1")
            .env("OPENVOICE_DATA_DIR", &data.0);
    })
}

fn http(host: &Host, method: &str, path: &str, head: &str, body: &[u8]) -> (u16, Value) {
    let mut stream = TcpStream::connect_timeout(&host.addr, WAIT).unwrap();
    deadlines(&stream);
    write!(
        stream,
        "{method} {path} HTTP/1.1\r\nHost: {}\r\nConnection: close\r\nContent-Length: {}\r\n{head}\r\n",
        host.addr,
        body.len()
    )
    .unwrap();
    stream.write_all(body).unwrap();
    let mut response = String::new();
    stream.read_to_string(&mut response).unwrap();
    let (headers, json) = response.split_once("\r\n\r\n").unwrap();
    let value = if json.is_empty() {
        Value::Null
    } else {
        serde_json::from_str(json).unwrap()
    };
    (headers[9..12].parse().unwrap(), value)
}

fn submit(host: &Host, pcm: &[u8], options: &str) -> (u16, Value) {
    let head = format!("Content-Type: multipart/form-data; boundary={BOUNDARY}\r\n");
    http(
        host,
        "POST",
        "/v1/jobs",
        &head,
        &form(Some(&wav(pcm, 1)), Some(options)),
    )
}

fn get(host: &Host, id: &str) -> (u16, Value) {
    http(host, "GET", &format!("/v1/jobs/{id}"), "", b"")
}

fn poll(host: &Host, id: &str, status: &str) -> Value {
    let end = Instant::now() + Duration::from_secs(5);
    loop {
        let job = get(host, id).1;
        if job["status"] == status {
            return job;
        }
        assert!(Instant::now() < end, "job stayed {}", job["status"]);
        sleep(Duration::from_millis(20));
    }
}

// The next ASR upload, and the length of the PCM it carries.
fn piece(host: &Host) -> (TcpStream, usize) {
    let (stream, body) = request(&host.stub, "/v1/audio/transcriptions", 2_000_000);
    let wav = &body[body.windows(4).position(|w| w == b"RIFF").unwrap()..];
    (
        stream,
        u32::from_le_bytes(wav[40..44].try_into().unwrap()) as usize,
    )
}

fn text(raw: &str) -> String {
    json!({"text":raw,"language":"en"}).to_string()
}

const TRANSCRIBE: &str = r#"{"mode":"transcribe"}"#;

#[test]
fn jobs_are_off_unless_enabled_with_a_data_folder_and_worker() {
    let host = Host::launch(false, true);
    for (method, path) in [
        ("GET", "/v1/jobs"),
        ("POST", "/v1/jobs"),
        ("GET", &format!("/v1/jobs/{}", "a".repeat(32))),
        ("POST", &format!("/v1/jobs/{}/cancel", "a".repeat(32))),
        ("POST", &format!("/v1/jobs/{}/retry", "a".repeat(32))),
        ("DELETE", &format!("/v1/jobs/{}", "a".repeat(32))),
    ] {
        let (status, value) = http(&host, method, path, "", b"");
        assert_eq!((status, &value["error"]["code"]), (409, &json!("jobs_off")));
    }
    let data = Data::new();
    for envs in [
        vec![
            ("OPENVOICE_JOBS", "1"),
            ("OPENVOICE_EXPERIMENTAL_ASR_PORT", "9"),
        ],
        vec![
            ("OPENVOICE_JOBS", "1"),
            ("OPENVOICE_EXPERIMENTAL_ASR_PORT", "9"),
            ("OPENVOICE_DATA_DIR", "relative"),
        ],
        vec![
            ("OPENVOICE_JOBS", "1"),
            ("OPENVOICE_DATA_DIR", data.0.to_str().unwrap()),
        ],
        vec![
            ("OPENVOICE_JOBS", "1"),
            ("OPENVOICE_EXPERIMENTAL_ASR_PORT", "9"),
            ("OPENVOICE_DATA_DIR", data.0.to_str().unwrap()),
            ("OPENVOICE_MAX_JOB_SECONDS", "0"),
        ],
    ] {
        let status = Command::new(env!("CARGO_BIN_EXE_openvoice-macos-experiment"))
            .env_clear()
            .env("OPENVOICE_PORT", "0")
            .envs(envs)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .unwrap();
        assert!(!status.success());
    }
    assert!(!data.0.join("jobs").exists());
}

#[test]
fn a_job_completes_and_is_listed_then_deleted() {
    let data = Data::new();
    let host = launch(&data);
    assert_eq!(
        capabilities(&host)["jobs"],
        json!({"enabled":true,"modes":["transcribe"],"max_seconds":14400})
    );
    let pcm = speech(2000);
    let (status, job) = submit(&host, &pcm, TRANSCRIBE);
    assert_eq!(status, 202);
    let id = job["id"].as_str().unwrap().to_owned();
    assert_eq!(
        (&job["mode"], &job["progress"]["total_ms"]),
        (&json!("transcribe"), &json!(2000))
    );
    let (stream, len) = piece(&host);
    assert_eq!(len, pcm.len());
    reply(stream, 200, &text("short job"));
    let done = poll(&host, &id, "done");
    assert_eq!(
        (&done["raw"], &done["text"]),
        (&json!("short job"), &json!("short job"))
    );
    assert_eq!(done["progress"], json!({"done_ms":2000,"total_ms":2000}));
    assert!(done["error"].is_null());
    assert!(data.job(&id).join("job.json").exists());
    assert!(!data.job(&id).join("audio.pcm").exists());
    assert_eq!(
        http(&host, "POST", &format!("/v1/jobs/{id}/cancel"), "", b""),
        (200, done.clone())
    );
    let (status, list) = http(&host, "GET", "/v1/jobs", "", b"");
    assert_eq!((status, list["jobs"].as_array().unwrap().len()), (200, 1));
    assert_eq!(
        http(&host, "DELETE", &format!("/v1/jobs/{id}"), "", b"").0,
        204
    );
    assert!(!data.job(&id).exists());
    assert_eq!(get(&host, &id).0, 404);
}

#[test]
fn a_failed_piece_keeps_the_recording_and_retry_resumes_there() {
    let data = Data::new();
    let host = launch(&data);
    // 40 s of even tone: one cut in the first frame of the 25–35 s window.
    let pcm = speech(40_000);
    let id = submit(&host, &pcm, TRANSCRIBE).1["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let (stream, len) = piece(&host);
    assert_eq!(len, 2 * 400_800);
    reply(stream, 200, &text("one"));
    let (stream, len) = piece(&host);
    assert_eq!(len, pcm.len() - 2 * 400_800);
    reply(stream, 500, "{}");
    let failed = poll(&host, &id, "failed");
    assert_eq!(failed["text"], "one");
    assert!(failed["error"].as_str().is_some_and(|e| !e.is_empty()));
    assert_eq!(failed["progress"]["done_ms"], 25_050);
    assert!(data.job(&id).join("audio.pcm").exists());
    assert_eq!(
        http(&host, "POST", &format!("/v1/jobs/{id}/cancel"), "", b""),
        (200, failed.clone())
    );
    assert_eq!(std::fs::read(data.job(&id).join("audio.pcm")).unwrap(), pcm);
    let (status, queued) = http(&host, "POST", &format!("/v1/jobs/{id}/retry"), "", b"");
    assert_eq!((status, &queued["error"]), (202, &Value::Null));
    let (stream, len) = piece(&host);
    assert_eq!(len, pcm.len() - 2 * 400_800);
    reply(stream, 200, &text("two"));
    assert_eq!(poll(&host, &id, "done")["text"], "one two");
    let (status, value) = http(&host, "POST", &format!("/v1/jobs/{id}/retry"), "", b"");
    assert_eq!(
        (status, &value["error"]["code"]),
        (409, &json!("not_failed"))
    );
}

#[test]
fn cancel_drops_the_request_in_flight_and_keeps_the_text_so_far() {
    let data = Data::new();
    let host = launch(&data);
    let id = submit(&host, &speech(2000), TRANSCRIBE).1["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let (mut held, _) = piece(&host);
    let (status, job) = http(&host, "POST", &format!("/v1/jobs/{id}/cancel"), "", b"");
    assert_eq!(
        (status, &job["status"], &job["text"]),
        (200, &json!("cancelled"), &json!(""))
    );
    held.set_read_timeout(Some(Duration::from_secs(1))).unwrap();
    let closed = held.read(&mut [0; 1]);
    assert!(
        matches!(closed, Ok(0)) || closed.is_err_and(|e| e.kind() == ErrorKind::ConnectionReset)
    );
    assert!(!data.job(&id).join("audio.pcm").exists());
    assert_eq!(
        http(&host, "POST", &format!("/v1/jobs/{id}/cancel"), "", b""),
        (200, job)
    );
    sleep(Duration::from_millis(200));
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
}

// A cancel that cannot be saved must not look done: after a restart the
// job would run again. 500 as in Python, and a second try can succeed.
#[test]
fn a_cancel_that_cannot_be_saved_is_an_error_and_can_be_repeated() {
    use std::{fs::Permissions, os::unix::fs::PermissionsExt};
    let data = Data::new();
    let host = launch(&data);
    let id = submit(&host, &speech(2), TRANSCRIBE).1["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let _held = piece(&host);
    let folder = data.job(&id);
    let cancel = || http(&host, "POST", &format!("/v1/jobs/{id}/cancel"), "", b"");
    std::fs::set_permissions(&folder, Permissions::from_mode(0o500)).unwrap();
    let refused = cancel();
    let stored = get(&host, &id).1;
    // Restored before any assert, so the folder can always be removed.
    std::fs::set_permissions(&folder, Permissions::from_mode(0o700)).unwrap();
    assert_eq!(
        (refused.0, &refused.1["error"]["code"]),
        (500, &json!("internal"))
    );
    assert_eq!(stored["status"], "running");
    let (status, job) = cancel();
    assert_eq!((status, &job["status"]), (200, &json!("cancelled")));
    assert!(!folder.join("audio.pcm").exists());
}

#[test]
fn invalid_jobs_fail_before_anything_is_stored() {
    let data = Data::new();
    let host = launch(&data);
    let (status, value) = submit(&host, &speech(100), r#"{"mode":"summarize"}"#);
    assert_eq!(
        (status, &value["error"]["code"]),
        (400, &json!("unsupported_option"))
    );
    let (status, value) = submit(&host, &[], TRANSCRIBE);
    assert_eq!(
        (status, &value["error"]["code"]),
        (400, &json!("bad_audio"))
    );
    for id in ["../jobs", &"A".repeat(32), &"0".repeat(32)] {
        assert_eq!(get(&host, id).0, 404);
    }
    let missing = format!("/v1/jobs/{}", "a".repeat(32));
    for (method, path) in [
        ("GET", missing.clone()),
        ("POST", format!("{missing}/cancel")),
        ("POST", format!("{missing}/retry")),
        ("DELETE", missing),
    ] {
        let (status, value) = http(&host, method, &path, "", b"");
        assert_eq!(
            (status, &value["error"]["code"]),
            (404, &json!("not_found"))
        );
    }
    assert_eq!(std::fs::read_dir(data.0.join("jobs")).unwrap().count(), 0);
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
}

// A single quiet frame gives the fixture a unique cut, at 29.95 s.
fn two_piece_recording() -> Vec<u8> {
    let mut pcm = speech(40_000);
    pcm[29_900 * 32..30_000 * 32].fill(0);
    pcm
}

fn piece_audio(host: &Host, timeout: Duration) -> (TcpStream, Vec<u8>) {
    let end = Instant::now() + timeout;
    let stream = loop {
        match host.stub.accept() {
            Ok((stream, _)) => break stream,
            Err(e) if e.kind() == ErrorKind::WouldBlock && Instant::now() < end => {
                sleep(Duration::from_millis(5))
            }
            _ => panic!("no recognition request"),
        }
    };
    stream.set_nonblocking(false).unwrap();
    deadlines(&stream);
    let (stream, body) = read_request(stream, "POST", "/v1/audio/transcriptions", 2_000_000);
    let at = body.windows(4).position(|w| w == b"RIFF").unwrap();
    let len = u32::from_le_bytes(body[at + 40..at + 44].try_into().unwrap()) as usize;
    (stream, body[at + 44..at + 44 + len].to_vec())
}

#[test]
fn a_temporary_503_retries_only_the_unfinished_piece() {
    let data = Data::new();
    let host = launch(&data);
    let pcm = two_piece_recording();
    let (first, second) = pcm.split_at(29_950 * 32);
    let (status, job) = submit(&host, &pcm, TRANSCRIBE);
    assert_eq!(status, 202);
    let id = job["id"].as_str().unwrap();
    let (stream, received) = piece_audio(&host, WAIT);
    assert!(received == first);
    reply(stream, 200, &text("First piece."));
    let (stream, received) = piece_audio(&host, WAIT);
    assert!(received == second);
    reply(stream, 503, "{}");
    let current = get(&host, id).1;
    assert_eq!(current["status"], "running");
    assert_eq!(current["raw"], "First piece.");
    assert_eq!(
        current["progress"],
        json!({"done_ms":29950,"total_ms":40000})
    );
    assert!(std::fs::read(data.job(id).join("audio.pcm")).unwrap() == pcm);
    // The real host retries after five seconds; the request itself is the synchronization signal.
    let (stream, received) = piece_audio(&host, Duration::from_secs(9));
    assert!(received == second);
    reply(stream, 200, &text("Second piece."));
    let done = poll(&host, id, "done");
    assert_eq!(done["raw"], "First piece. Second piece.");
    assert_eq!(done["text"], "First piece. Second piece.");
    assert_eq!(done["progress"], json!({"done_ms":40000,"total_ms":40000}));
    assert!(!data.job(id).join("audio.pcm").exists());
}

#[test]
fn cancelled_or_deleted_queued_jobs_are_skipped() {
    for delete in [false, true] {
        let data = Data::new();
        let host = launch(&data);
        let audio = |n: u8| vec![n; 32_000];
        let first = submit(&host, &audio(1), TRANSCRIBE).1;
        let held = host.upload(&audio(1));
        let second = submit(&host, &audio(2), TRANSCRIBE).1;
        let third = submit(&host, &audio(3), TRANSCRIBE).1;
        let id = second["id"].as_str().unwrap();
        assert_eq!(get(&host, id).1["status"], "queued");
        assert_eq!(
            get(&host, third["id"].as_str().unwrap()).1["status"],
            "queued"
        );
        if delete {
            assert_eq!(
                http(&host, "DELETE", &format!("/v1/jobs/{id}"), "", b"").0,
                204
            );
        } else {
            let (status, job) = http(&host, "POST", &format!("/v1/jobs/{id}/cancel"), "", b"");
            assert_eq!((status, &job["status"]), (200, &json!("cancelled")));
        }
        reply(held, 200, &text("First recording."));
        reply(host.upload(&audio(3)), 200, &text("Third recording."));
        assert_eq!(
            poll(&host, first["id"].as_str().unwrap(), "done")["text"],
            "First recording."
        );
        assert_eq!(
            poll(&host, third["id"].as_str().unwrap(), "done")["text"],
            "Third recording."
        );
        if delete {
            assert_eq!(get(&host, id).0, 404);
        } else {
            assert_eq!(get(&host, id).1["status"], "cancelled");
        }
        assert!(!data.job(id).join("audio.pcm").exists());
        assert_eq!(
            host.stub.accept().unwrap_err().kind(),
            ErrorKind::WouldBlock
        );
    }
}

#[test]
fn a_failed_job_keeps_its_recording_and_the_next_job_runs() {
    let data = Data::new();
    let host = launch(&data);
    let first = speech(1000);
    let second = speech(500);
    let (status, job) = submit(&host, &first, TRANSCRIBE);
    assert_eq!(status, 202);
    let id = job["id"].as_str().unwrap();
    let held = host.upload(&first);
    let (status, queued) = submit(&host, &second, TRANSCRIBE);
    assert_eq!(status, 202);
    let next = queued["id"].as_str().unwrap();
    assert_eq!(get(&host, next).1["status"], "queued");

    reply(held, 200, r#"{"text":["invalid"]}"#);
    let failed = poll(&host, id, "failed");
    assert_eq!(failed["error"], "The speech model returned an error.");
    assert_eq!(failed["raw"], "");
    assert_eq!(failed["text"], "");
    assert_eq!(failed["progress"], json!({"done_ms":0,"total_ms":1000}));
    assert!(std::fs::read(data.job(id).join("audio.pcm")).unwrap() == first);

    reply(host.upload(&second), 200, &text("Second recording."));
    let done = poll(&host, next, "done");
    assert_eq!(done["raw"], "Second recording.");
    assert_eq!(done["text"], "Second recording.");
    assert_eq!(done["progress"], json!({"done_ms":500,"total_ms":500}));
    assert!(!data.job(next).join("audio.pcm").exists());
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
}

#[test]
fn restarted_host_resumes_the_unfinished_piece() {
    let data = Data::new();
    let pcm = two_piece_recording();
    let (first, second) = pcm.split_at(29_950 * 32);
    let id = {
        let host = launch(&data);
        let id = submit(&host, &pcm, TRANSCRIBE).1["id"]
            .as_str()
            .unwrap()
            .to_owned();
        let (stream, received) = piece_audio(&host, WAIT);
        assert!(received == first);
        reply(stream, 200, &text("First piece."));
        let (held, received) = piece_audio(&host, WAIT);
        assert!(received == second);
        assert_eq!(get(&host, &id).1["status"], "running");
        drop(host);
        drop(held);
        id
    };
    assert!(std::fs::read(data.job(&id).join("audio.pcm")).unwrap() == pcm);
    let host = launch(&data);
    let (stream, received) = piece_audio(&host, WAIT);
    assert!(received == second);
    reply(stream, 200, &text("Second piece."));
    let done = poll(&host, &id, "done");
    assert_eq!(done["raw"], "First piece. Second piece.");
    assert_eq!(done["text"], "First piece. Second piece.");
    assert_eq!(done["progress"], json!({"done_ms":40000,"total_ms":40000}));
    assert!(!data.job(&id).join("audio.pcm").exists());
}

// Posts the headers of an upload of `length` bytes, and expects the 429. No
// body: the host refuses before reading it, and unread body bytes would
// reset the connection before the reply is read.
fn refused(host: &Host, length: usize) {
    let mut stream = TcpStream::connect_timeout(&host.addr, WAIT).unwrap();
    deadlines(&stream);
    write!(
        stream,
        "POST /v1/jobs HTTP/1.1\r\nHost: {}\r\nConnection: close\r\nContent-Type: multipart/form-data; boundary={BOUNDARY}\r\nContent-Length: {length}\r\n\r\n",
        host.addr
    )
    .unwrap();
    let mut response = String::new();
    stream.read_to_string(&mut response).unwrap();
    let head = response
        .split_once("\r\n\r\n")
        .unwrap()
        .0
        .to_ascii_lowercase();
    assert!(head.starts_with("http/1.1 429"), "{head}");
    assert!(head.contains("\r\nretry-after: 1"), "{head}");
    assert!(response.contains("rate_limited"));
}

// Python's 429s carry Retry-After; so does a second concurrent upload here.
#[test]
fn a_second_concurrent_upload_gets_429_with_retry_after() {
    let data = Data::new();
    let host = launch(&data);
    let body = form(Some(&wav(&speech(1000), 1)), Some(TRANSCRIBE));
    // Hold the first upload open: headers and half the body.
    let mut first = TcpStream::connect_timeout(&host.addr, WAIT).unwrap();
    deadlines(&first);
    write!(
        first,
        "POST /v1/jobs HTTP/1.1\r\nHost: {}\r\nConnection: close\r\nContent-Type: multipart/form-data; boundary={BOUNDARY}\r\nContent-Length: {}\r\n\r\n",
        host.addr,
        body.len()
    )
    .unwrap();
    first.write_all(&body[..body.len() / 2]).unwrap();
    sleep(Duration::from_millis(200));
    refused(&host, body.len());
}

// As Python's `slot()` in `create_job`: an upload, which may run ffmpeg,
// takes one of the four request slots /v1/dictate takes from.
#[test]
fn an_upload_takes_one_of_the_four_request_slots() {
    let data = Data::new();
    let host = launch(&data);
    let (addr, pcm) = (host.addr, speech(100));
    let body = form(Some(&wav(&pcm, 1)), Some(TRANSCRIBE));
    let clients: Vec<_> = (0..4)
        .map(|_| {
            let body = body.clone();
            std::thread::spawn(move || super::dictate::post(addr, &body))
        })
        .collect();
    let held: Vec<_> = (0..4).map(|_| host.upload(&pcm)).collect();
    refused(&host, form(Some(b"OggS not a wav"), Some(TRANSCRIBE)).len());
    for stream in held {
        reply(stream, 200, &text("ok"));
    }
    for client in clients {
        assert_eq!(client.join().unwrap().0, 200);
    }
    // With the slots free again, the same host takes an upload.
    assert_eq!(submit(&host, &pcm, TRANSCRIBE).0, 202);
}

fn delete(host: &Host, id: &str) -> (u16, Value) {
    http(host, "DELETE", &format!("/v1/jobs/{id}"), "", b"")
}

// A removal that stops part way may have taken job.json already. The job
// is renamed aside first, so it is gone at once, whole, and the same DELETE
// can be sent again until the rest is removed, never a 404 with files
// left (#357).
#[test]
fn a_delete_that_stops_part_way_can_be_repeated() {
    use std::{fs::Permissions, os::unix::fs::PermissionsExt};
    let data = Data::new();
    let host = launch(&data);
    let id = submit(&host, &speech(2000), TRANSCRIBE).1["id"]
        .as_str()
        .unwrap()
        .to_owned();
    reply(piece(&host).0, 200, &text("short job"));
    poll(&host, &id, "done");
    // A folder inside it that can't be emptied stops the removal part way.
    let stuck = data.job(&id).join("stuck");
    std::fs::create_dir(&stuck).unwrap();
    std::fs::write(stuck.join("file"), b"x").unwrap();
    std::fs::set_permissions(&stuck, Permissions::from_mode(0o500)).unwrap();
    let first = delete(&host, &id);
    let after = get(&host, &id);
    let again = delete(&host, &id);
    let aside = data.0.join("jobs").join(format!(".deleted-{id}"));
    // Restored before any assert, so the folder can always be removed.
    std::fs::set_permissions(aside.join("stuck"), Permissions::from_mode(0o700)).unwrap();
    assert_eq!(
        (first.0, &first.1["error"]["code"]),
        (500, &json!("internal"))
    );
    assert_eq!(after.0, 404);
    assert!(!data.job(&id).exists());
    assert_eq!(again.0, 500);
    assert_eq!(delete(&host, &id).0, 204);
    assert!(!aside.exists());
    assert_eq!(delete(&host, &id).0, 404);
}

// A delete that fails before it removes anything must not leave a job
// that runs: it is saved as cancelled first, and a restart doesn't resume
// it (#357).
#[test]
fn a_failed_delete_of_a_running_job_leaves_it_cancelled_after_a_restart() {
    use std::{fs::Permissions, os::unix::fs::PermissionsExt};
    let data = Data::new();
    let jobs = data.0.join("jobs");
    let id = {
        let host = launch(&data);
        let id = submit(&host, &speech(2000), TRANSCRIBE).1["id"]
            .as_str()
            .unwrap()
            .to_owned();
        let _held = piece(&host);
        // The folder can't be renamed aside, so nothing is removed.
        std::fs::set_permissions(&jobs, Permissions::from_mode(0o500)).unwrap();
        let refused = delete(&host, &id);
        let stored = get(&host, &id).1;
        std::fs::set_permissions(&jobs, Permissions::from_mode(0o700)).unwrap();
        assert_eq!(
            (refused.0, &refused.1["error"]["code"]),
            (500, &json!("internal"))
        );
        assert_eq!(stored["status"], "cancelled");
        id
    };
    assert!(data.job(&id).join("job.json").exists());
    assert!(!data.job(&id).join("audio.pcm").exists());
    let host = launch(&data);
    sleep(Duration::from_millis(200));
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
    assert_eq!(get(&host, &id).1["status"], "cancelled");
    assert_eq!(delete(&host, &id).0, 204);
    assert!(!data.job(&id).exists());
}

// Left by an older host or a crash: a job folder without a readable
// job.json is no job, but DELETE still removes it. A start removes what a
// delete left aside. Unknown and invalid ids stay 404.
#[test]
fn leftover_job_folders_can_be_deleted_and_a_start_clears_deleted_ones() {
    let data = Data::new();
    let jobs = data.0.join("jobs");
    let (broken, deleted) = ("1".repeat(32), "2".repeat(32));
    std::fs::create_dir_all(jobs.join(&broken)).unwrap();
    std::fs::write(jobs.join(&broken).join("audio.pcm"), speech(1000)).unwrap();
    let aside = jobs.join(format!(".deleted-{deleted}"));
    std::fs::create_dir_all(aside.join("inner")).unwrap();
    std::fs::write(aside.join("inner").join("audio.pcm"), speech(1000)).unwrap();
    let host = launch(&data);
    assert!(!aside.exists());
    assert_eq!(get(&host, &broken).0, 404);
    assert_eq!(delete(&host, &broken).0, 204);
    assert!(!jobs.join(&broken).exists());
    assert_eq!(delete(&host, &"3".repeat(32)).0, 404);
    assert_eq!(delete(&host, &"A".repeat(32)).0, 404);
    assert_eq!(delete(&host, &format!(".deleted-{deleted}")).0, 404);
}

// `end` saves the status before it removes the recording, so a crash
// between the two leaves a done job with its audio. A restart removes it,
// and keeps a failed job's recording for its retry (#357).
#[test]
fn a_restart_removes_recordings_a_done_job_left() {
    let data = Data::new();
    let (done, failed) = {
        let host = launch(&data);
        let done = submit(&host, &speech(1000), TRANSCRIBE).1["id"]
            .as_str()
            .unwrap()
            .to_owned();
        reply(piece(&host).0, 200, &text("short job"));
        poll(&host, &done, "done");
        let failed = submit(&host, &speech(1000), TRANSCRIBE).1["id"]
            .as_str()
            .unwrap()
            .to_owned();
        reply(piece(&host).0, 200, r#"{"text":["invalid"]}"#);
        poll(&host, &failed, "failed");
        (done, failed)
    };
    let left = data.job(&done).join("audio.pcm");
    std::fs::write(&left, speech(1000)).unwrap();
    let host = launch(&data);
    assert_eq!(get(&host, &done).1["status"], "done");
    assert!(!left.exists());
    assert!(data.job(&failed).join("audio.pcm").exists());
}

// A job stored with omitted options means polish. Resumed on a host that
// can't polish, it fails instead of silently running as transcribe.
#[test]
fn a_resumed_job_fails_when_its_mode_is_no_longer_available() {
    let data = Data::new();
    let id = {
        let host = launch(&data);
        let id = submit(&host, &speech(2000), TRANSCRIBE).1["id"]
            .as_str()
            .unwrap()
            .to_owned();
        let _held = piece(&host);
        id
    };
    let path = data.job(&id).join("job.json");
    let mut stored: Value = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
    assert_eq!(stored["status"], "running");
    stored["options"] = json!({});
    std::fs::write(&path, stored.to_string()).unwrap();
    let host = launch(&data);
    let failed = poll(&host, &id, "failed");
    assert_eq!(failed["mode"], "polish");
    assert!(failed["error"].as_str().is_some_and(|e| !e.is_empty()));
    sleep(Duration::from_millis(200));
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
}

// The host has one runtime thread. Parsing a large job upload must not
// stall it: /v1/capabilities keeps answering while a 64 MB upload is
// handled. (/v1/health asks the model servers, so it is no probe here.)
#[test]
fn a_large_upload_does_not_stall_other_requests() {
    let data = Data::new();
    let host = launch(&data);
    let body = form(Some(&wav(&vec![1; 64 << 20], 1)), Some(TRANSCRIBE));
    let mut upload = TcpStream::connect_timeout(&host.addr, WAIT).unwrap();
    upload
        .set_read_timeout(Some(Duration::from_secs(60)))
        .unwrap();
    write!(
        upload,
        "POST /v1/jobs HTTP/1.1\r\nHost: {}\r\nConnection: close\r\nContent-Type: multipart/form-data; boundary={BOUNDARY}\r\nContent-Length: {}\r\n\r\n",
        host.addr,
        body.len()
    )
    .unwrap();
    upload.write_all(&body).unwrap();
    drop(body);
    let reply = std::thread::spawn(move || {
        let mut response = String::new();
        upload.read_to_string(&mut response).unwrap();
        response
    });
    let mut slowest = Duration::ZERO;
    let mut probes = 0;
    while !reply.is_finished() {
        let began = Instant::now();
        assert_eq!(http(&host, "GET", "/v1/capabilities", "", b"").0, 200);
        slowest = slowest.max(began.elapsed());
        probes += 1;
        sleep(Duration::from_millis(5));
    }
    let response = reply.join().unwrap();
    assert!(response.starts_with("HTTP/1.1 202"), "{}", &response[..80]);
    eprintln!("probes {probes}, slowest {slowest:?}");
    assert!(slowest < Duration::from_millis(250), "slowest {slowest:?}");
}

// As Python: anything but the plain WAV goes through the `ffmpeg` on the
// host's PATH, on every route that takes a recording. A stand-in here: what
// it writes is what gets recognized.
#[test]
fn other_formats_go_through_ffmpeg_on_every_upload_route() {
    use std::os::unix::fs::PermissionsExt;
    let data = Data::new();
    let pcm = speech(100);
    let out = data.0.join("out.pcm");
    std::fs::write(&out, &pcm).unwrap();
    let ffmpeg = data.0.join("ffmpeg");
    let script = format!(
        "#!/bin/sh\n/bin/cat > /dev/null\nexec /bin/cat '{}'\n",
        out.display()
    );
    std::fs::write(&ffmpeg, script).unwrap();
    std::fs::set_permissions(&ffmpeg, std::fs::Permissions::from_mode(0o755)).unwrap();
    let host = Host::configured(|cmd, addr| {
        cmd.env("OPENVOICE_EXPERIMENTAL_ASR_PORT", addr.port().to_string())
            .env("OPENVOICE_JOBS", "1")
            .env("OPENVOICE_DATA_DIR", &data.0)
            .env("PATH", &data.0);
    });
    let (addr, ogg) = (host.addr, &b"OggS not a wav"[..]);
    // /v1/dictate: also a WAV that is not PCM16, 16 kHz, mono.
    for upload in [ogg.to_vec(), wav(&speech(50), 2)] {
        let body = form(Some(&upload), Some(TRANSCRIBE));
        let client = std::thread::spawn(move || super::dictate::post(addr, &body));
        reply(host.upload(&pcm), 200, &text("heard"));
        let (status, result) = client.join().unwrap();
        assert_eq!((status, &result["text"]), (200, &json!("heard")));
    }
    let body = super::transcriptions::form(Some(ogg), &[("model", "transcribe")]);
    let client = std::thread::spawn(move || super::transcriptions::post(addr, &body));
    reply(host.upload(&pcm), 200, &text("heard"));
    assert_eq!(client.join().unwrap(), (200, json!({"text":"heard"})));
    let head = format!("Content-Type: multipart/form-data; boundary={BOUNDARY}\r\n");
    let body = form(Some(ogg), Some(TRANSCRIBE));
    let (status, job) = http(&host, "POST", "/v1/jobs", &head, &body);
    assert_eq!(status, 202, "{job}");
    let (stream, size) = piece(&host);
    assert_eq!(size, pcm.len());
    reply(stream, 200, &text("heard"));
    let id = job["id"].as_str().unwrap();
    assert_eq!(poll(&host, id, "done")["text"], "heard");
}
