// POST /v1/dictate, black-box over raw HTTP with the same ASR stub.
use super::*;

pub(super) const BOUNDARY: &str = "dictate-boundary";

pub(super) fn wav(pcm: &[u8], channels: u8) -> Vec<u8> {
    let mut out = b"RIFF".to_vec();
    out.extend((36 + pcm.len() as u32).to_le_bytes());
    out.extend(b"WAVEfmt \x10\0\0\0\x01\0");
    out.extend([channels, 0, 0x80, 0x3e, 0, 0, 0, 0x7d, 0, 0, 2, 0, 16, 0]);
    out.extend(b"data");
    out.extend((pcm.len() as u32).to_le_bytes());
    out.extend(pcm);
    out
}

pub(super) fn form(audio: Option<&[u8]>, options: Option<&str>) -> Vec<u8> {
    let mut body = Vec::new();
    if let Some(audio) = audio {
        body.extend(format!("--{BOUNDARY}\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n").bytes());
        body.extend(audio);
        body.extend(b"\r\n");
    }
    if let Some(options) = options {
        body.extend(format!("--{BOUNDARY}\r\nContent-Disposition: form-data; name=\"options\"\r\n\r\n{options}\r\n").bytes());
    }
    body.extend(format!("--{BOUNDARY}--\r\n").bytes());
    body
}

fn send(addr: SocketAddr, head: &str, body: &[u8]) -> (u16, String, Value) {
    let mut stream = TcpStream::connect_timeout(&addr, WAIT).unwrap();
    deadlines(&stream);
    write!(
        stream,
        "POST /v1/dictate HTTP/1.1\r\nHost: {addr}\r\nConnection: close\r\n{head}\r\n"
    )
    .unwrap();
    stream.write_all(body).unwrap();
    let mut response = String::new();
    stream.read_to_string(&mut response).unwrap();
    let (headers, json) = response.split_once("\r\n\r\n").unwrap();
    let status = headers[9..12].parse().unwrap();
    (
        status,
        headers.to_owned(),
        serde_json::from_str(json).unwrap(),
    )
}

fn post(addr: SocketAddr, body: &[u8]) -> (u16, Value) {
    let head = format!(
        "Content-Type: multipart/form-data; boundary={BOUNDARY}\r\nContent-Length: {}\r\n",
        body.len()
    );
    let (status, _, value) = send(addr, &head, body);
    (status, value)
}

fn failed(response: (u16, Value), status: u16, code: &str) {
    assert_eq!(response.0, status, "{}", response.1);
    let error = &response.1["error"];
    assert_eq!(error["code"], code);
    assert_eq!(error["retryable"], status >= 500 || status == 429);
    assert!(error["message"].as_str().is_some_and(|m| !m.is_empty()));
}

pub(super) fn speech(ms: usize) -> Vec<u8> {
    [7000i16.to_le_bytes(), (-7000i16).to_le_bytes()]
        .concat()
        .repeat(8 * ms)
}

#[test]
fn transcribes_with_replacements_and_the_supplied_request_id() {
    let host = Host::launch(false, true);
    let pcm = speech(1000);
    let options = r#"{"mode":"transcribe","request_id":"d1","replacements":[{"say":"btw","write":"by the way"}]}"#;
    let addr = host.addr;
    let body = form(Some(&wav(&pcm, 1)), Some(options));
    let client = std::thread::spawn(move || post(addr, &body));
    reply(
        host.upload(&pcm),
        200,
        r#"{"text":"btw it works","language":"en"}"#,
    );
    let (status, result) = client.join().unwrap();
    assert_eq!(status, 200);
    assert_eq!(result["request_id"], "d1");
    assert_eq!(result["raw"], "btw it works");
    assert_eq!(result["text"], "by the way it works");
    assert_eq!(
        (&result["mode"], &result["language"]),
        (&json!("transcribe"), &json!("en"))
    );
    assert_eq!(result["warnings"], json!([]));
    assert!(result["timings_ms"]["total"].is_u64());
}

#[test]
fn silence_is_an_empty_result_without_recognition() {
    let host = Host::launch(false, true);
    let (status, result) = post(
        host.addr,
        &form(Some(&wav(&[0; 32000], 1)), Some(r#"{"mode":"transcribe"}"#)),
    );
    assert_eq!(status, 200);
    assert_eq!((&result["raw"], &result["text"]), (&json!(""), &json!("")));
    assert!(
        result["request_id"]
            .as_str()
            .is_some_and(|id| !id.is_empty())
    );
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
}

#[test]
fn request_errors_fail_before_recognition() {
    let host = Host::launch(false, true);
    let addr = host.addr;
    let audio = wav(&speech(100), 1);
    let transcribe = Some(r#"{"mode":"transcribe"}"#);
    // Without a chat stub, the default polish mode is unavailable.
    failed(
        post(addr, &form(Some(&audio), None)),
        400,
        "unsupported_option",
    );
    failed(post(addr, &form(None, transcribe)), 400, "bad_request");
    failed(
        post(addr, &form(Some(&audio), Some("{"))),
        400,
        "bad_request",
    );
    failed(
        post(addr, &form(Some(&audio), Some("[]"))),
        400,
        "bad_request",
    );
    failed(
        post(addr, &form(Some(&audio), Some(r#"{"mode":"respond"}"#))),
        400,
        "unsupported_option",
    );
    failed(
        post(
            addr,
            &form(
                Some(&audio),
                Some(r#"{"mode":"transcribe","speed":"fast"}"#),
            ),
        ),
        400,
        "unsupported_option",
    );
    failed(
        post(addr, &form(Some(&wav(&speech(100), 2)), transcribe)),
        415,
        "bad_audio",
    );
    failed(
        post(addr, &form(Some(b"OggS not a wav"), transcribe)),
        415,
        "bad_audio",
    );
    failed(
        post(addr, &form(Some(&wav(&speech(3001), 1)), transcribe)),
        413,
        "audio_too_long",
    );
    let mut twice = form(Some(&audio), transcribe);
    let close = format!("--{BOUNDARY}--\r\n");
    twice.truncate(twice.len() - close.len());
    twice.extend(form(None, transcribe));
    failed(post(addr, &twice), 400, "bad_request");
    let body = form(Some(&audio), transcribe);
    let head = format!(
        "Content-Type: application/json\r\nContent-Length: {}\r\n",
        body.len()
    );
    let (status, _, value) = send(addr, &head, &body);
    failed((status, value), 400, "bad_request");
    // A declared oversize upload is refused before its body is sent.
    let head = format!(
        "Content-Type: multipart/form-data; boundary={BOUNDARY}\r\nContent-Length: 99999999\r\n"
    );
    let (status, _, value) = send(addr, &head, b"");
    failed((status, value), 413, "audio_too_long");
    // Access is checked before any body is read, so send none.
    let head = "Origin: http://example.com\r\nContent-Length: 0\r\n";
    let (status, _, value) = send(addr, head, b"");
    failed((status, value), 403, "forbidden_origin");
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
}

#[test]
fn worker_failures_are_retryable_gateway_errors() {
    let host = Host::launch(false, true);
    let pcm = speech(200);
    for (status, stub, code) in [
        (
            502,
            "HTTP/1.1 500 Stub\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}",
            "asr_failed",
        ),
        (
            503,
            "HTTP/1.1 503 Stub\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}",
            "backend_unavailable",
        ),
        (
            503,
            "HTTP/1.1 200 Stub\r\nContent-Length: 99\r\nConnection: close\r\n\r\n{\"te",
            "backend_unavailable",
        ),
    ] {
        let addr = host.addr;
        let body = form(Some(&wav(&pcm, 1)), Some(r#"{"mode":"transcribe"}"#));
        let client = std::thread::spawn(move || post(addr, &body));
        let mut stream = host.upload(&pcm);
        stream.write_all(stub.as_bytes()).unwrap();
        drop(stream);
        failed(client.join().unwrap(), status, code);
    }
}

#[test]
fn a_fifth_concurrent_request_is_rate_limited() {
    let host = Host::launch(false, true);
    let pcm = speech(100);
    let body = form(Some(&wav(&pcm, 1)), Some(r#"{"mode":"transcribe"}"#));
    let addr = host.addr;
    let clients: Vec<_> = (0..4)
        .map(|_| {
            let body = body.clone();
            std::thread::spawn(move || post(addr, &body))
        })
        .collect();
    let held: Vec<_> = (0..4).map(|_| host.upload(&pcm)).collect();
    let head = format!(
        "Content-Type: multipart/form-data; boundary={BOUNDARY}\r\nContent-Length: {}\r\n",
        body.len()
    );
    let (status, headers, value) = send(addr, &head, &body);
    assert!(headers.to_ascii_lowercase().contains("\r\nretry-after: 1"));
    failed((status, value), 429, "rate_limited");
    for stream in held {
        reply(stream, 200, r#"{"text":"ok","language":"en"}"#);
    }
    for client in clients {
        assert_eq!(client.join().unwrap().0, 200);
    }
}

// --app (#318): the model servers the app starts, each request naming the
// model the app configured. One stub serves speech and text here.
#[test]
fn app_mode_sends_the_configured_model_names() {
    let host = Host::configured(|command, addr| {
        let url = format!("http://127.0.0.1:{}", addr.port());
        command
            .arg("--app")
            .env("OPENVOICE_ASR_URL", format!("{url}/"))
            .env("OPENVOICE_ASR_MODEL", "fixture/asr")
            .env("OPENVOICE_LLM_URL", &url)
            .env("OPENVOICE_LLM_MODEL", "fixture/llm");
    });
    assert_eq!(
        capabilities(&host)["modes"],
        json!(["transcribe", "polish", "translate", "summarize"])
    );
    let pcm = speech(1000);
    let addr = host.addr;
    let body = form(Some(&wav(&pcm, 1)), Some(r#"{"mode":"polish"}"#));
    let client = std::thread::spawn(move || post(addr, &body));

    let (stream, upload) = request(&host.stub, "/v1/audio/transcriptions", 99_999);
    let field = b"name=\"model\"\r\n\r\nfixture/asr\r\n";
    assert!(upload.windows(field.len()).any(|w| w == field));
    reply(stream, 200, r#"{"text":"um hi there","language":"en"}"#);

    let (stream, chat) = request(&host.stub, "/v1/chat/completions", 8192);
    let chat: Value = serde_json::from_slice(&chat).unwrap();
    assert_eq!(chat["model"], "fixture/llm");
    reply(stream, 200, &completion("Hi there.", "stop"));

    let (status, result) = client.join().unwrap();
    assert_eq!(status, 200, "{result}");
    assert_eq!(result["text"], "Hi there.");
    assert_eq!(
        result["models"],
        json!({"asr":"fixture/asr","llm":"fixture/llm"})
    );
}
