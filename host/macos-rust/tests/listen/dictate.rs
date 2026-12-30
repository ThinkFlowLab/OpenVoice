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

pub(super) fn post(addr: SocketAddr, body: &[u8]) -> (u16, Value) {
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

// As Python: a dictation goes through the same noise removal as a session.
#[test]
fn a_cough_written_as_words_is_removed_before_replacements() {
    let host = Host::launch(false, true);
    let pcm = speech(1000);
    let options = r#"{"mode":"transcribe","replacements":[{"say":"btw","write":"by the way"}]}"#;
    let addr = host.addr;
    let body = form(Some(&wav(&pcm, 1)), Some(options));
    let client = std::thread::spawn(move || post(addr, &body));
    reply(
        host.upload(&pcm),
        200,
        r#"{"text":"(coughs) Cough. btw it works","language":"en"}"#,
    );
    let (status, result) = client.join().unwrap();
    assert_eq!(status, 200);
    assert_eq!(result["raw"], "(coughs) Cough. btw it works");
    assert_eq!(result["text"], "by the way it works");
    assert_eq!(result["warnings"], json!(["noise_removed"]));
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
fn recognition_failure_never_calls_cleanup() {
    let p = Polish::launch();
    let pcm = speech(100);
    for (status, body, expected, code) in [
        (503, "{}", 503, "backend_unavailable"),
        (200, r#"{"text":["invalid"]}"#, 502, "asr_failed"),
    ] {
        let addr = p.host.addr;
        let form = form(Some(&wav(&pcm, 1)), Some(r#"{"mode":"polish"}"#));
        let client = std::thread::spawn(move || post(addr, &form));
        reply(p.host.upload(&pcm), status, body);
        let response = client.join().unwrap();
        assert!(response.1.get("text").is_none());
        failed(response, expected, code);
        p.no_extra_calls();
    }
}

#[test]
fn mono_wav_at_duration_limit_reaches_recognition_intact() {
    let host = Host::launch(false, true);
    let pcm: Vec<u8> = (0..48_000u32)
        .flat_map(|sample| (sample as u16).to_le_bytes())
        .collect();
    let opts = Some(r#"{"mode":"transcribe"}"#);
    let addr = host.addr;
    let body = form(Some(&wav(&pcm, 1)), opts);
    let client = std::thread::spawn(move || post(addr, &body));
    reply(
        host.upload(&pcm),
        200,
        r#"{"text":"The audio is ready.","language":"en"}"#,
    );
    let (status, value) = client.join().unwrap();
    assert_eq!(status, 200);
    assert_eq!(value["raw"], "The audio is ready.");
    assert_eq!(value["text"], "The audio is ready.");
    assert_eq!(value["warnings"], json!([]));
    let mut over = pcm;
    over.extend([1, 0]);
    failed(
        post(addr, &form(Some(&wav(&over, 1)), opts)),
        413,
        "audio_too_long",
    );
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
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

// As Python: a retry with the same request_id within 10 minutes gets the
// kept result, not a second recognition.
#[test]
fn a_retry_with_the_same_request_id_gets_the_kept_result() {
    let host = Host::launch(false, true);
    let (addr, pcm) = (host.addr, speech(100));
    let dictate = |id: Option<&str>, audio: &[u8]| {
        let options = match id {
            Some(id) => format!(r#"{{"mode":"transcribe","request_id":"{id}"}}"#),
            None => r#"{"mode":"transcribe"}"#.to_owned(),
        };
        let body = form(Some(audio), Some(&options));
        std::thread::spawn(move || post(addr, &body))
    };
    let heard = |text: &str| json!({"text":text,"language":"en"}).to_string();
    let clip = wav(&pcm, 1);
    let client = dictate(Some("abc"), &clip);
    reply(host.upload(&pcm), 200, &heard("first"));
    let (status, first) = client.join().unwrap();
    assert_eq!((status, &first["text"]), (200, &json!("first")));
    // The same id: the kept result, whatever the retry carries.
    for audio in [&clip[..], b"", b"not audio"] {
        assert_eq!(
            dictate(Some("abc"), audio).join().unwrap(),
            (200, first.clone())
        );
    }
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
    // Another id, and no id, are recognized.
    for id in [Some("abd"), None, None] {
        let client = dictate(id, &clip);
        reply(host.upload(&pcm), 200, &heard("again"));
        assert_eq!(client.join().unwrap().1["text"], "again");
    }
}

// As Python: of two requests at once with one id, the second waits for the
// first and takes its result. A failure is not kept: the second then runs.
#[test]
fn requests_at_once_with_one_request_id_recognize_once() {
    let host = Host::launch(false, true);
    let (addr, pcm) = (host.addr, speech(100));
    let body = form(
        Some(&wav(&pcm, 1)),
        Some(r#"{"mode":"transcribe","request_id":"same"}"#),
    );
    let send = || {
        let body = body.clone();
        std::thread::spawn(move || post(addr, &body))
    };
    let heard = r#"{"text":"once","language":"en"}"#;
    let clients = [send(), send(), send()];
    let stream = host.upload(&pcm);
    sleep(Duration::from_millis(300));
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
    reply(stream, 200, heard);
    let results: Vec<_> = clients.into_iter().map(|c| c.join().unwrap()).collect();
    assert_eq!(results[0].1["text"], "once");
    assert!(results.iter().all(|r| *r == results[0]), "{results:?}");
    // A failed recognition: the one waiting for it runs its own.
    let body = form(
        Some(&wav(&pcm, 1)),
        Some(r#"{"mode":"transcribe","request_id":"fails"}"#),
    );
    let send = || {
        let body = body.clone();
        std::thread::spawn(move || post(addr, &body))
    };
    let clients = [send(), send()];
    reply(host.upload(&pcm), 500, "{}");
    reply(host.upload(&pcm), 200, heard);
    let mut statuses: Vec<_> = clients.into_iter().map(|c| c.join().unwrap().0).collect();
    statuses.sort();
    assert_eq!(statuses, [200, 502]);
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
        json!(["transcribe", "polish", "translate", "respond", "summarize"])
    );
    let pcm = speech(1000);
    let addr = host.addr;
    let body = form(Some(&wav(&pcm, 1)), Some(r#"{"mode":"polish"}"#));
    let client = std::thread::spawn(move || post(addr, &body));

    let (stream, upload) = request(&host.stub, "/v1/audio/transcriptions", 99_999);
    let field = b"name=\"model\"\r\n\r\nfixture/asr\r\n";
    assert!(upload.windows(field.len()).any(|w| w == field));
    reply(stream, 200, r#"{"text":"um hi there","language":"en"}"#);

    models(&host);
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

#[test]
fn app_mode_routes_fast_speech_and_sends_dictionary_terms() {
    let fast = TcpListener::bind("127.0.0.1:0").unwrap();
    fast.set_nonblocking(true).unwrap();
    let fast_url = format!("http://127.0.0.1:{}", fast.local_addr().unwrap().port());
    let host = Host::configured(move |command, addr| {
        let url = format!("http://127.0.0.1:{}", addr.port());
        command
            .arg("--app")
            .env("OPENVOICE_ASR_URL", &url)
            .env("OPENVOICE_ASR_MODEL", "fixture/asr")
            .env("OPENVOICE_ASR_FAST_URL", &fast_url)
            .env("OPENVOICE_ASR_FAST_MODEL", "fixture/fast")
            .env("OPENVOICE_LLM_URL", &url)
            .env("OPENVOICE_LLM_MODEL", "fixture/llm");
    });
    assert_eq!(capabilities(&host)["speeds"], json!(["accurate", "fast"]));
    let field =
        |name: &str, value: &str| format!("name=\"{name}\"\r\n\r\n{value}\r\n").into_bytes();
    let has = |body: &[u8], part: &[u8]| body.windows(part.len()).any(|w| w == part);
    let dictionary = r#"[{"term":"Qwen3","aliases":["qwen 3"]},{"term":"vLLM"}]"#;

    // Fast speech, with the terms as the recognizer's prompt. In polish
    // mode an alias sends the transcript to the clean-up model with the
    // dictionary, as in Python, and the guard lets the term replace it.
    let addr = host.addr;
    let options = format!(r#"{{"mode":"polish","speed":"fast","dictionary":{dictionary}}}"#);
    let body = form(Some(&wav(&speech(1000), 1)), Some(&options));
    let client = std::thread::spawn(move || post(addr, &body));
    let (stream, upload) = request(&fast, "/v1/audio/transcriptions", 99_999);
    assert!(has(&upload, &field("model", "fixture/fast")));
    assert!(has(&upload, &field("prompt", "Qwen3, vLLM")));
    reply(
        stream,
        200,
        r#"{"text":"we run qwen 3 on vllm","language":"en"}"#,
    );
    models(&host);
    let (stream, chat) = request(&host.stub, "/v1/chat/completions", 1 << 20);
    let chat: Value = serde_json::from_slice(&chat).unwrap();
    let envelope: Value =
        serde_json::from_str(chat["messages"][1]["content"].as_str().unwrap()).unwrap();
    assert_eq!(
        envelope,
        json!({"settings":{"dictionary":[{"term":"Qwen3","aliases":["qwen 3"]},{"term":"vLLM"}]},
            "transcript":"we run qwen 3 on vllm"})
    );
    reply(stream, 200, &completion("We run Qwen3 on vLLM.", "stop"));
    let (status, result) = client.join().unwrap();
    assert_eq!(status, 200, "{result}");
    assert_eq!(result["raw"], "we run qwen 3 on vllm");
    assert_eq!(result["text"], "We run Qwen3 on vLLM.");
    assert_eq!(
        result["models"],
        json!({"asr":"fixture/fast","llm":"fixture/llm"})
    );

    // Accurate speech, and Hy-MT2's terminology prompt for translation.
    let options =
        format!(r#"{{"mode":"translate","output_language":"fr","dictionary":{dictionary}}}"#);
    let body = form(Some(&wav(&speech(1000), 1)), Some(&options));
    let client = std::thread::spawn(move || post(addr, &body));
    let (stream, upload) = request(&host.stub, "/v1/audio/transcriptions", 99_999);
    assert!(has(&upload, &field("model", "fixture/asr")));
    reply(stream, 200, r#"{"text":"Qwen3 runs well","language":"en"}"#);
    models(&host);
    let (stream, chat) = request(&host.stub, "/v1/chat/completions", 8192);
    let chat: Value = serde_json::from_slice(&chat).unwrap();
    let prompt = chat["messages"][0]["content"].as_str().unwrap();
    assert!(
        prompt.starts_with(
            "Reference the following translations:\nQwen3 translates to Qwen3\nvLLM translates to vLLM\n\n"
        ),
        "{prompt}"
    );
    reply(stream, 200, &completion("Qwen3 fonctionne bien", "stop"));
    let (status, result) = client.join().unwrap();
    assert_eq!(status, 200, "{result}");
    assert_eq!(result["text"], "Qwen3 fonctionne bien");
    assert_eq!(
        fast.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock,
        "accurate speech must not reach the fast model"
    );
}

#[test]
fn accurate_and_fast_speech_keep_their_keys_on_one_endpoint() {
    let host = Host::configured(|command, addr| {
        let url = format!("http://{addr}");
        command
            .arg("--app")
            .env("OPENVOICE_ASR_URL", &url)
            .env("OPENVOICE_ASR_MODEL", "fixture/asr")
            .env("OPENVOICE_ASR_KEY", "asr-key")
            .env("OPENVOICE_ASR_FAST_URL", &url)
            .env("OPENVOICE_ASR_FAST_MODEL", "fixture/fast")
            .env("OPENVOICE_ASR_FAST_KEY", "fast-key");
    });
    for (speed, model, key) in [
        ("accurate", "fixture/asr", "Bearer asr-key"),
        ("fast", "fixture/fast", "Bearer fast-key"),
    ] {
        let options = json!({"mode":"transcribe","speed":speed}).to_string();
        let body = form(Some(&wav(&speech(1000), 1)), Some(&options));
        let addr = host.addr;
        let client = std::thread::spawn(move || post(addr, &body));
        let (stream, path, auth, body) = keys::accept(&host.stub);
        assert_eq!(path, "/v1/audio/transcriptions");
        assert_eq!(auth.as_deref(), Some(key));
        let field = format!("name=\"model\"\r\n\r\n{model}\r\n");
        assert!(body.windows(field.len()).any(|w| w == field.as_bytes()));
        reply(stream, 200, r#"{"text":"Hello there.","language":"en"}"#);
        assert_eq!(client.join().unwrap().0, 200);
    }
}

#[test]
fn app_mode_without_a_fast_model_refuses_fast_speech() {
    let host = Host::configured(|command, addr| {
        command
            .arg("--app")
            .env(
                "OPENVOICE_ASR_URL",
                format!("http://127.0.0.1:{}", addr.port()),
            )
            .env("OPENVOICE_ASR_FAST_URL", "none");
    });
    assert_eq!(capabilities(&host)["speeds"], json!(["accurate"]));
    let body = form(
        Some(&wav(&speech(1000), 1)),
        Some(r#"{"mode":"transcribe","speed":"fast"}"#),
    );
    failed(post(host.addr, &body), 400, "unsupported_option");
}

#[test]
fn app_mode_takes_the_apps_language_context_and_history() {
    let host = Host::configured(|command, addr| {
        let url = format!("http://127.0.0.1:{}", addr.port());
        command
            .arg("--app")
            .env("OPENVOICE_ASR_URL", &url)
            .env("OPENVOICE_ASR_FAST_URL", "none")
            .env("OPENVOICE_LLM_URL", &url);
    });
    assert_eq!(
        capabilities(&host)["languages"],
        json!(["auto", "en", "zh"])
    );
    let field =
        |name: &str, value: &str| format!("name=\"{name}\"\r\n\r\n{value}\r\n").into_bytes();
    let has = |body: &[u8], part: &[u8]| body.windows(part.len()).any(|w| w == part);
    let addr = host.addr;
    let dictate = |options: Value| {
        let body = form(Some(&wav(&speech(1000), 1)), Some(&options.to_string()));
        std::thread::spawn(move || post(addr, &body))
    };

    // The options HostListenSession sends. A terminal: Python's literal
    // style, with no clean-up call. A server naming no language leaves it
    // to the transcript, and "auto" is not sent.
    let client = dictate(json!({
        "mode":"polish","language":"auto","speed":"accurate",
        "history":[{"role":"user","content":"earlier"}],
        "context":{"app_id":"com.apple.Terminal"}
    }));
    let (stream, upload) = request(&host.stub, "/v1/audio/transcriptions", 99_999);
    assert!(!has(&upload, b"name=\"language\""));
    reply(
        stream,
        200,
        r#"{"text":"Git status for this branch, please."}"#,
    );
    let (status, result) = client.join().unwrap();
    assert_eq!(status, 200, "{result}");
    assert_eq!(result["text"], "git status for this branch, please");
    assert_eq!(result["language"], "en");
    assert_eq!(result["warnings"], json!([]));
    assert_eq!(result["models"], json!({"asr":"Qwen/Qwen3-ASR-1.7B"}));

    // A chosen language goes to the recognizer and stands when it names none.
    let client = dictate(json!({"mode":"transcribe","language":"zh"}));
    let (stream, upload) = request(&host.stub, "/v1/audio/transcriptions", 99_999);
    assert!(has(&upload, &field("language", "zh")));
    reply(stream, 200, r#"{"text":"hello"}"#);
    let (status, result) = client.join().unwrap();
    assert_eq!(status, 200, "{result}");
    assert_eq!(result["language"], "zh");
    assert_eq!(result["warnings"], json!([]));

    // The app sends its shortcuts in polish mode too: applied after
    // clean-up, as in Python.
    let client = dictate(json!({"mode":"polish","language":"auto",
        "replacements":[{"say":"btw","write":"by the way"}]}));
    let (stream, _) = request(&host.stub, "/v1/audio/transcriptions", 99_999);
    reply(
        stream,
        200,
        r#"{"text":"Um, btw the build is green for you and me."}"#,
    );
    models(&host);
    let (stream, _) = request(&host.stub, "/v1/chat/completions", 1 << 20);
    reply(
        stream,
        200,
        &completion("Btw the build is green for you and me.", "stop"),
    );
    let (status, result) = client.join().unwrap();
    assert_eq!(status, 200, "{result}");
    assert_eq!(
        result["text"],
        "By the way the build is green for you and me."
    );
    assert_eq!(result["warnings"], json!([]));

    // In translate mode too: the shortcut goes in first, and what it wrote
    // is kept as written, after the dictionary's terms, as in Python.
    let client = dictate(
        json!({"mode":"translate","output_language":"fr","language":"auto",
        "dictionary":[{"term":"OpenVoice"}],
        "replacements":[{"say":"my email","write":"sam@example.com"},{"say":"unused","write":"never"}]}),
    );
    let (stream, _) = request(&host.stub, "/v1/audio/transcriptions", 99_999);
    reply(
        stream,
        200,
        r#"{"text":"Send the file to my email today."}"#,
    );
    models(&host);
    let (stream, chat) = request(&host.stub, "/v1/chat/completions", 1 << 20);
    let chat: Value = serde_json::from_slice(&chat).unwrap();
    assert_eq!(
        chat["messages"][0]["content"],
        "Reference the following translations:\nOpenVoice translates to OpenVoice\n\
         sam@example.com translates to sam@example.com\n\nTranslate the following text into French. \
         Note that you must ONLY output the translated result without any additional explanation:\
         \n\nSend the file to sam@example.com today."
    );
    reply(
        stream,
        200,
        &completion("Envoie le fichier à sam@example.com aujourd'hui.", "stop"),
    );
    let (status, result) = client.join().unwrap();
    assert_eq!(status, 200, "{result}");
    assert_eq!(result["raw"], "Send the file to my email today.");
    assert_eq!(
        result["text"],
        "Envoie le fichier à sam@example.com aujourd'hui."
    );
    assert_eq!(result["warnings"], json!([]));

    for (options, code) in [
        (
            json!({"mode":"transcribe","language":"en_US"}),
            "bad_request",
        ),
        (json!({"mode":"transcribe","language":null}), "bad_request"),
        (
            json!({"mode":"transcribe","context":{"field_kind":"notes"}}),
            "bad_request",
        ),
        (
            json!({"mode":"transcribe","history":[{"role":"system","content":"x"}]}),
            "bad_request",
        ),
        (
            json!({"mode":"transcribe","style":"formal"}),
            "unsupported_option",
        ),
    ] {
        let body = form(Some(&wav(&speech(1000), 1)), Some(&options.to_string()));
        failed(post(host.addr, &body), 400, code);
    }
}

// Before its first clean-up, and again before its first translation, the
// host asks the server for the model's context, as Python's `room` does.
fn models(host: &Host) {
    let (stream, _) = worker_request(&host.stub, "GET", "/v1/models", 0);
    reply(stream, 200, r#"{"data":[]}"#);
}
