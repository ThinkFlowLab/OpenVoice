// Model credentials follow the stage even on a shared server (#330).
use super::*;

/// Accepts one model request, including its credentials and payload.
pub(super) fn accept(listener: &TcpListener) -> (TcpStream, String, Option<String>, Vec<u8>) {
    let end = Instant::now() + Duration::from_secs(5);
    let stream = loop {
        match listener.accept() {
            Ok((stream, _)) => break stream,
            Err(e) if e.kind() == ErrorKind::WouldBlock && Instant::now() < end => {
                sleep(Duration::from_millis(5))
            }
            other => panic!("no request: {other:?}"),
        }
    };
    stream.set_nonblocking(false).unwrap();
    deadlines(&stream);
    let mut reader = BufReader::new(stream.try_clone().unwrap());
    let mut line = String::new();
    reader.read_line(&mut line).unwrap();
    let path = line.split(' ').nth(1).unwrap().to_owned();
    let mut auth = None;
    let mut len = 0;
    loop {
        let mut header = String::new();
        reader.read_line(&mut header).unwrap();
        let header = header.trim_end();
        if header.is_empty() {
            break;
        }
        if let Some((name, value)) = header.split_once(": ") {
            if name.eq_ignore_ascii_case("authorization") {
                auth = Some(value.to_owned());
            } else if name.eq_ignore_ascii_case("content-length") {
                len = value.parse().unwrap();
            }
        }
    }
    assert!(len <= 1 << 20);
    let mut body = vec![0; len];
    reader.read_exact(&mut body).unwrap();
    (stream, path, auth, body)
}

fn health(addr: SocketAddr) -> Value {
    let mut stream = TcpStream::connect_timeout(&addr, WAIT).unwrap();
    deadlines(&stream);
    write!(
        stream,
        "GET /v1/health HTTP/1.1\r\nHost: {addr}\r\nConnection: close\r\n\r\n"
    )
    .unwrap();
    let mut response = String::new();
    stream.read_to_string(&mut response).unwrap();
    serde_json::from_str(response.split_once("\r\n\r\n").unwrap().1).unwrap()
}

#[test]
fn each_stage_sends_only_its_own_key() {
    let other = TcpListener::bind("127.0.0.1:0").unwrap();
    other.set_nonblocking(true).unwrap();
    let other_url = format!("http://localhost:{}", other.local_addr().unwrap().port());
    let host = Host::configured(move |command, addr| {
        let url = format!("http://127.0.0.1:{}", addr.port());
        command
            .arg("--app")
            // Nested paths on one server still use each stage's own key.
            .env("OPENVOICE_ASR_URL", format!("{url}/a"))
            .env("OPENVOICE_ASR_MODEL", "fixture/asr")
            .env("OPENVOICE_ASR_KEY", "key-asr")
            .env("OPENVOICE_ASR_FAST_URL", format!("{url}/a/b/"))
            .env("OPENVOICE_ASR_FAST_MODEL", "fixture/fast")
            .env("OPENVOICE_ASR_FAST_KEY", "key-fast")
            // Translation on the text model's server, as another model,
            // takes the text model's key.
            .env("OPENVOICE_LLM_URL", &other_url)
            .env("OPENVOICE_LLM_MODEL", "fixture/llm")
            .env("OPENVOICE_LLM_KEY", "key-llm")
            .env("OPENVOICE_MT_MODEL", "fixture/mt");
    });
    let addr = host.addr;
    let client = std::thread::spawn(move || health(addr));
    let mut seen = Vec::new();
    for listener in [&host.stub, &host.stub, &other, &other] {
        let (stream, path, auth, _) = accept(listener);
        reply(stream, 200, r#"{"data":[]}"#);
        seen.push((path, auth));
    }
    seen.sort();
    let bearer = |key: &str| Some(format!("Bearer {key}"));
    assert_eq!(
        seen,
        [
            ("/a/b/v1/models".to_owned(), bearer("key-fast")),
            ("/a/v1/models".to_owned(), bearer("key-asr")),
            ("/v1/models".to_owned(), bearer("key-llm")),
            ("/v1/models".to_owned(), bearer("key-llm")),
        ]
    );
    let value = client.join().unwrap();
    assert_eq!(value["backends"]["llm"]["host"], "localhost");
    assert_eq!(value["backends"]["mt"]["model"], "fixture/mt");
    assert_eq!(value["backends"]["asr"]["local"], true);
    // No key in the report.
    assert!(!value.to_string().contains("key-"));
}

#[test]
fn a_stage_without_a_key_sends_none() {
    let host = Host::configured(|command, addr| {
        let url = format!("http://127.0.0.1:{}", addr.port());
        command
            .arg("--app")
            .env("OPENVOICE_ASR_URL", &url)
            .env("OPENVOICE_ASR_FAST_URL", "none")
            .env("OPENVOICE_LLM_URL", format!("{url}/text"))
            .env("OPENVOICE_LLM_KEY", "key-llm")
            .env("OPENVOICE_MT_URL", format!("{url}/translation"));
    });
    let addr = host.addr;
    let client = std::thread::spawn(move || health(addr));
    let mut seen = Vec::new();
    for _ in 0..3 {
        let (stream, path, auth, _) = accept(&host.stub);
        reply(stream, 200, r#"{"data":[]}"#);
        seen.push((path, auth));
    }
    seen.sort();
    assert_eq!(
        seen,
        [
            (
                "/text/v1/models".to_owned(),
                Some("Bearer key-llm".to_owned())
            ),
            ("/translation/v1/models".to_owned(), None),
            ("/v1/models".to_owned(), None),
        ]
    );
    client.join().unwrap();
}

#[test]
fn text_and_translation_use_their_own_models_keys_and_contexts() {
    for (mt_base, mt_model, mt_key, expected_key) in [
        (None, None, None, Some("Bearer text-key")),
        (None, Some("other-model"), None, Some("Bearer text-key")),
        (None, None, Some("mt-key"), Some("Bearer mt-key")),
        (None, None, Some(""), None),
        (Some("/text"), None, None, None),
        (Some("/text"), None, Some("mt-key"), Some("Bearer mt-key")),
        (Some("/text/mt"), None, None, None),
        (
            Some("/mt"),
            Some("other-model"),
            Some("mt-key"),
            Some("Bearer mt-key"),
        ),
    ] {
        let host = Host::configured(|command, addr| {
            command
                .arg("--app")
                .env("OPENVOICE_LLM_URL", format!("http://{addr}/text"))
                .env("OPENVOICE_LLM_MODEL", "same-model")
                .env("OPENVOICE_LLM_KEY", "text-key");
            if let Some(base) = mt_base {
                command.env("OPENVOICE_MT_URL", format!("http://{addr}{base}"));
            }
            if let Some(model) = mt_model {
                command.env("OPENVOICE_MT_MODEL", model);
            }
            if let Some(key) = mt_key {
                command.env("OPENVOICE_MT_KEY", key);
            }
        });
        for (path, payload, base, model, key, cap, answer) in [
            (
                "/v1/summarize",
                json!({"text": "We agreed to ship on Monday and review the results with the team. Sam owns the demo and will share the slides before launch.".repeat(4)}),
                "/text",
                "same-model",
                Some("Bearer text-key"),
                13,
                "Sam owns the demo.",
            ),
            (
                "/v1/translate",
                json!({"text":"See you at three.","output_language":"fr"}),
                mt_base.unwrap_or("/text"),
                mt_model.unwrap_or("same-model"),
                expected_key,
                4096,
                "À trois heures.",
            ),
        ] {
            let client = text::post(&host, path, &payload.to_string());
            let translating = path == "/v1/translate";
            let (stream, path, auth, _) = accept(&host.stub);
            assert_eq!(path, format!("{base}/v1/models"));
            assert_eq!(auth.as_deref(), key);
            reply(
                stream,
                200,
                &json!({"data":[{"id":model,"max_model_len":cap}]}).to_string(),
            );
            let (stream, path, auth, body) = accept(&host.stub);
            assert_eq!(path, format!("{base}/v1/chat/completions"));
            assert_eq!(auth.as_deref(), key);
            let body: Value = serde_json::from_slice(&body).unwrap();
            assert_eq!(body["model"], model);
            // Each stage's own context: 4096 leaves translation the 98 it
            // wants; 13 leaves a summary's prompt no room, so no cap.
            let sent = if translating { json!(98) } else { Value::Null };
            assert_eq!(body["max_tokens"], sent);
            reply(stream, 200, &completion(answer, "stop"));
            assert_eq!(client.join().unwrap().0, 200);
        }

        let client = text::post(&host, "/v1/respond", r#"{"text":"Say hello."}"#);
        let (stream, path, auth, body) = accept(&host.stub);
        assert_eq!(path, "/text/v1/chat/completions");
        assert_eq!(auth.as_deref(), Some("Bearer text-key"));
        let body: Value = serde_json::from_slice(&body).unwrap();
        assert_eq!(body["model"], "same-model");
        assert_eq!(body["max_tokens"], 13);
        reply(stream, 200, &respond::streamed(&["Hello."], None, "stop"));
        assert_eq!(client.join().unwrap().1["text"], "Hello.");
    }
}

#[test]
fn a_key_only_override_has_its_own_health_and_startup_warm_up() {
    let host = Host::configured(|command, addr| {
        command
            .arg("--app")
            .env("OPENVOICE_WARM_UP", "1")
            .env("OPENVOICE_ASR_URL", format!("http://{addr}/speech"))
            .env("OPENVOICE_ASR_MODEL", "fixture/asr")
            .env("OPENVOICE_ASR_FAST_URL", "none")
            .env("OPENVOICE_LLM_URL", format!("http://{addr}/text"))
            .env("OPENVOICE_LLM_MODEL", "same-model")
            .env("OPENVOICE_LLM_KEY", "text-key")
            .env("OPENVOICE_MT_KEY", "mt-key");
    });
    let mut warm = Vec::new();
    for _ in 0..3 {
        let (stream, path, auth, body) = accept(&host.stub);
        reply(stream, 200, "{}");
        if path == "/text/v1/chat/completions" {
            let body: Value = serde_json::from_slice(&body).unwrap();
            assert_eq!(body["model"], "same-model");
            assert_eq!(body["max_tokens"], 1);
            warm.push(auth.unwrap());
        } else {
            assert_eq!(path, "/speech/v1/audio/transcriptions");
        }
    }
    warm.sort();
    assert_eq!(warm, ["Bearer mt-key", "Bearer text-key"]);

    let addr = host.addr;
    let client = std::thread::spawn(move || health(addr));
    for _ in 0..3 {
        let (stream, path, auth, _) = accept(&host.stub);
        match (path.as_str(), auth.as_deref()) {
            ("/speech/v1/models", None) => reply(stream, 200, r#"{"data":[{"id":"fixture/asr"}]}"#),
            ("/text/v1/models", Some("Bearer text-key")) => {
                reply(stream, 200, r#"{"data":[{"id":"same-model"}]}"#);
            }
            ("/text/v1/models", Some("Bearer mt-key")) => reply(stream, 403, "{}"),
            other => panic!("unexpected health probe: {other:?}"),
        }
    }
    let health = client.join().unwrap();
    assert_eq!(health["status"], "ok");
    assert_eq!(health["backends"]["llm"]["ok"], true);
    assert_eq!(health["backends"]["mt"]["ok"], false);
    assert!(!health.to_string().contains("-key"));
}
