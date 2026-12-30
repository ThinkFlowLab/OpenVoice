// POST /v1/translate and POST /v1/summarize: typed text, no audio.
use super::*;
use std::thread;

struct Text {
    host: Host,
    mt: TcpListener,
    llm: TcpListener,
}

impl Text {
    fn launch() -> Self {
        let listener = || {
            let l = TcpListener::bind("127.0.0.1:0").unwrap();
            l.set_nonblocking(true).unwrap();
            l
        };
        let (mt, llm) = (listener(), listener());
        let host = Host::configured(|cmd, addr| {
            cmd.args(["--contract-asr", "--contract-mt", "--contract-summarize"])
                .env("OPENVOICE_ASR_URL", format!("http://{addr}"))
                .env(
                    "OPENVOICE_MT_URL",
                    format!("http://{}", mt.local_addr().unwrap()),
                )
                .env(
                    "OPENVOICE_LLM_URL",
                    format!("http://{}", llm.local_addr().unwrap()),
                );
        });
        Self { host, mt, llm }
    }

    fn idle(&self) {
        for listener in [&self.host.stub, &self.mt, &self.llm] {
            assert_eq!(listener.accept().unwrap_err().kind(), ErrorKind::WouldBlock);
        }
    }
}

pub(super) fn post(host: &Host, path: &str, body: &str) -> thread::JoinHandle<(u16, Value)> {
    post_typed(host, path, "application/json", body)
}

fn post_typed(
    host: &Host,
    path: &str,
    content_type: &str,
    body: &str,
) -> thread::JoinHandle<(u16, Value)> {
    let (addr, path, content_type, body) = (
        host.addr,
        path.to_owned(),
        content_type.to_owned(),
        body.to_owned(),
    );
    thread::spawn(move || {
        let mut stream = TcpStream::connect_timeout(&addr, WAIT).unwrap();
        deadlines(&stream);
        write!(
            stream,
            "POST {path} HTTP/1.1\r\nHost: {addr}\r\nConnection: close\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\n\r\n{body}",
            body.len()
        )
        .unwrap();
        let mut response = String::new();
        stream.read_to_string(&mut response).unwrap();
        let (head, json) = response.split_once("\r\n\r\n").unwrap();
        (
            head[9..12].parse().unwrap(),
            serde_json::from_str(json).unwrap(),
        )
    })
}

fn failed(response: (u16, Value), status: u16, code: &str) {
    assert_eq!(response.0, status, "{}", response.1);
    assert_eq!(response.1["error"]["code"], code);
}

#[test]
fn pair_rechecks_edited_text() {
    let t = Text::launch();
    for (index, (source, pair, target, name, answer)) in [
        (
            "请把这份文件发给我 by email, merci",
            ["en", "zh"],
            "en",
            "English",
            "Please email me the file.",
        ),
        (
            "Please send it to me",
            ["en", "zh"],
            "zh",
            "Simplified Chinese",
            "请发给我",
        ),
        (
            "Hello world",
            ["zh", "en"],
            "zh",
            "Simplified Chinese",
            "你好，世界",
        ),
        ("Bonjour", ["en", "zh"], "en", "English", ""),
    ]
    .into_iter()
    .enumerate()
    {
        let body = json!({"text":source,"translation_pair":pair});
        let client = post(&t.host, "/v1/translate", &body.to_string());
        if index == 0 {
            let (stream, _) = worker_request(&t.mt, "GET", "/v1/models", 0);
            reply(stream, 200, r#"{"data":[]}"#);
        }
        let (stream, body) = request(&t.mt, "/v1/chat/completions", 1 << 20);
        let payload: Value = serde_json::from_slice(&body).unwrap();
        let prompt = payload["messages"][0]["content"].as_str().unwrap();
        assert!(prompt.contains(&format!("into {name}.")));
        assert!(prompt.ends_with(source));
        reply(stream, 200, &completion(answer, "stop"));
        let response = client.join().unwrap();
        if answer.is_empty() {
            failed(response, 502, "mt_failed");
        } else {
            let (status, result) = response;
            assert_eq!(status, 200);
            assert_eq!(result["source"], source);
            assert_eq!(result["text"], answer);
            assert_eq!(result["output_language"], target);
        }
    }
    t.idle();
}

#[test]
fn typed_pair_accepts_an_explicit_source_language() {
    let t = Text::launch();
    for (index, language) in ["en", "english", "en-US"].into_iter().enumerate() {
        let body = json!({"text":"Hello","language":language,"translation_pair":["en","de"]});
        let client = post(&t.host, "/v1/translate", &body.to_string());
        if index == 0 {
            let (stream, _) = worker_request(&t.mt, "GET", "/v1/models", 0);
            reply(stream, 200, r#"{"data":[]}"#);
        }
        let (stream, body) = request(&t.mt, "/v1/chat/completions", 1 << 20);
        let payload: Value = serde_json::from_slice(&body).unwrap();
        let prompt = payload["messages"][0]["content"].as_str().unwrap();
        assert!(prompt.contains("into German."));
        reply(stream, 200, &completion("Hallo", "stop"));
        let (status, result) = client.join().unwrap();
        assert_eq!(status, 200);
        assert_eq!(result["output_language"], "de");
        assert_eq!(result["text"], "Hallo");
    }
    t.idle();
}

#[test]
fn rejects_invalid_typed_pairs_before_translation() {
    let t = Text::launch();
    for (pair, code) in [
        (json!(["en", "en"]), "unsupported_option"),
        (json!(["zh-Hant", "zh-Hans"]), "unsupported_option"),
        (json!("en-zh"), "bad_request"),
    ] {
        let body = json!({"text":"Hello","translation_pair":pair});
        failed(
            post(&t.host, "/v1/translate", &body.to_string())
                .join()
                .unwrap(),
            400,
            code,
        );
    }
    t.idle();
}

#[test]
fn translate_typed_text_as_translate_mode() {
    let t = Text::launch();
    let answer = post(
        &t.host,
        "/v1/translate",
        r#"{"request_id":"typed","text":"See you at three.","output_language":"fr","dictionary":[{"term":"OpenVoice"}]}"#,
    );
    // As translate mode: the model's context first, then the same prompt.
    let (stream, _) = worker_request(&t.mt, "GET", "/v1/models", 0);
    reply(stream, 200, r#"{"data":[]}"#);
    let (stream, body) = request(&t.mt, "/v1/chat/completions", 1 << 20);
    let payload: Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(payload["model"], "experimental-mt-stub");
    assert_eq!(payload["max_tokens"], 2 * "See you at three.".len() + 64);
    let prompt = payload["messages"][0]["content"].as_str().unwrap();
    assert!(
        prompt.starts_with(
            "Reference the following translations:\nOpenVoice translates to OpenVoice\n"
        )
    );
    assert!(prompt.ends_with("into French. Note that you must ONLY output the translated result without any additional explanation:\n\nSee you at three."));
    reply(stream, 200, &completion("À trois heures.", "stop"));
    let (status, result) = answer.join().unwrap();
    assert_eq!(status, 200, "{result}");
    assert_eq!(result["request_id"], "typed");
    assert_eq!(result["source"], "See you at three.");
    assert_eq!(result["text"], "À trois heures.");
    assert_eq!(result["output_language"], "fr");
    assert_eq!(result["warnings"], json!([]));
    assert_eq!(result["models"], json!({"mt":"experimental-mt-stub"}));
    assert!(result["timings_ms"]["translate"].is_u64() && result["timings_ms"]["total"].is_u64());
    t.idle();
}

#[test]
fn translate_failure_is_mt_failed_and_ids_are_made_when_missing() {
    let t = Text::launch();
    let answer = post(
        &t.host,
        "/v1/translate",
        r#"{"text":"Hello there.","output_language":"de"}"#,
    );
    let (stream, _) = worker_request(&t.mt, "GET", "/v1/models", 0);
    reply(stream, 200, r#"{"data":[]}"#);
    let (stream, _) = request(&t.mt, "/v1/chat/completions", 1 << 20);
    // Cut off: a part of the translation is never returned.
    reply(stream, 200, &completion("Hallo", "length"));
    failed(answer.join().unwrap(), 502, "mt_failed");

    let answer = post(
        &t.host,
        "/v1/translate",
        r#"{"request_id":"","text":"Hello there.","output_language":"de"}"#,
    );
    let (stream, _) = request(&t.mt, "/v1/chat/completions", 1 << 20);
    reply(stream, 200, &completion("Hallo zusammen.", "stop"));
    let (status, result) = answer.join().unwrap();
    assert_eq!(status, 200);
    assert!(
        result["request_id"]
            .as_str()
            .unwrap()
            .starts_with("experimental-")
    );
    t.idle();
}

#[test]
fn translation_context_lookup_retries_then_caches() {
    let source = r#"{"text":"Bonjour","output_language":"en"}"#;
    for failure in [None, Some("{invalid"), Some("{}")] {
        let t = Text::launch();
        for index in 0..3 {
            let client = post(&t.host, "/v1/translate", source);
            if index == 0 {
                let (stream, _) = worker_request(&t.mt, "GET", "/v1/models", 0);
                if let Some(body) = failure {
                    reply(stream, 200, body);
                } else {
                    drop(stream);
                }
            } else if index == 1 {
                let (stream, _) = worker_request(&t.mt, "GET", "/v1/models", 0);
                reply(
                    stream,
                    200,
                    r#"{"data":[{"id":"experimental-mt-stub","max_model_len":180}]}"#,
                );
            }
            let (stream, body) = request(&t.mt, "/v1/chat/completions", 1 << 20);
            let sent: Value = serde_json::from_slice(&body).unwrap();
            // Unknown at first: the 78 wanted. Then what the 180 the
            // lookup found leaves after the prompt, kept for the third.
            let expected = if index == 0 {
                78
            } else {
                let left = budget(&sent, 180, 78).unwrap();
                assert!(left < 78);
                left
            };
            assert_eq!(sent["max_tokens"], expected);
            reply(stream, 200, &completion("Hello.", "stop"));
            let (status, result) = client.join().unwrap();
            assert_eq!(status, 200);
            assert_eq!(result["text"], "Hello.");
            t.idle();
        }
    }
}

#[test]
fn invalid_typed_requests_never_reach_a_model() {
    let t = Text::launch();
    let long = "a".repeat(8001);
    for body in [
        "",
        "[]",
        "not json",
        r#"{"output_language":"fr"}"#,
        r#"{"text":"Hi"}"#,
        r#"{"text":"","output_language":"fr"}"#,
        &format!(r#"{{"text":"{long}","output_language":"fr"}}"#),
        r#"{"text":"Hi","output_language":"fr","extra":1}"#,
        r#"{"text":"Hi","output_language":"fr","language":"en"}"#,
        r#"{"text":"Hi","translation_pair":["en","fr"],"language":null}"#,
        r#"{"text":"Hi","translation_pair":["en","fr"],"language":"en--US"}"#,
        r#"{"text":"Hi","output_language":"f"}"#,
        r#"{"text":"Hi","output_language":"fr","dictionary":"OpenVoice"}"#,
        &format!(
            r#"{{"text":"Hi","output_language":"fr","request_id":"{}"}}"#,
            "x".repeat(65)
        ),
    ] {
        failed(
            post(&t.host, "/v1/translate", body).join().unwrap(),
            400,
            "bad_request",
        );
    }
    failed(
        post_typed(
            &t.host,
            "/v1/translate",
            "text/plain",
            r#"{"text":"Hi","output_language":"fr"}"#,
        )
        .join()
        .unwrap(),
        400,
        "bad_request",
    );
    // The request must choose a single target or a pair.
    failed(
        post(
            &t.host,
            "/v1/translate",
            r#"{"text":"Hi","output_language":"en","translation_pair":["en","fr"]}"#,
        )
        .join()
        .unwrap(),
        400,
        "unsupported_option",
    );
    // A well-formed language this host doesn't translate into.
    let response = post(
        &t.host,
        "/v1/translate",
        r#"{"text":"Hi","output_language":"xx"}"#,
    )
    .join()
    .unwrap();
    assert_eq!(
        response.1["error"]["message"],
        "Unsupported output_language."
    );
    failed(response, 400, "unsupported_option");
    for body in [
        r#"{"text":"Hi","form":"list"}"#,
        r#"{"text":"Hi","form":null}"#,
        r#"{"text":"Hi","output_language":"fr"}"#,
    ] {
        failed(
            post(&t.host, "/v1/summarize", body).join().unwrap(),
            400,
            "bad_request",
        );
    }
    t.idle();
}

#[test]
fn summarize_skips_short_text_and_fails_soft() {
    let t = Text::launch();
    // A short dictation is its own summary: no model call.
    let (status, result) = post(
        &t.host,
        "/v1/summarize",
        r#"{"request_id":"s","text":"Call Sam.","form":"bullets"}"#,
    )
    .join()
    .unwrap();
    assert_eq!(status, 200, "{result}");
    assert_eq!(result["text"], "Call Sam.");
    assert_eq!(result["source"], "Call Sam.");
    assert_eq!(result["form"], "bullets");
    assert_eq!(result["warnings"], json!(["summary_not_needed"]));
    assert_eq!(result["models"], json!({}));
    t.idle();

    let source = "We met with the design team this morning and talked through the new onboarding flow, \
        and everyone agreed that the permissions step should come before the model download, \
        because people kept getting stuck waiting for the download without knowing why the app \
        needed access to the microphone in the first place, so we will move it and test again next week.";
    let answer = post(
        &t.host,
        "/v1/summarize",
        &json!({"text": source}).to_string(),
    );
    let (stream, _) = worker_request(&t.llm, "GET", "/v1/models", 0);
    reply(stream, 200, r#"{"data":[]}"#);
    let (stream, _) = request(&t.llm, "/v1/chat/completions", 1 << 20);
    reply(stream, 503, "{}");
    let (status, result) = answer.join().unwrap();
    assert_eq!(status, 200, "{result}");
    assert_eq!(result["text"], source);
    assert_eq!(result["form"], "paragraph");
    assert_eq!(result["warnings"], json!(["summarize_failed"]));
    assert_eq!(result["models"]["llm"], "experimental-summary-stub");

    let answer = post(
        &t.host,
        "/v1/summarize",
        &json!({"text": source}).to_string(),
    );
    let (stream, _) = request(&t.llm, "/v1/chat/completions", 1 << 20);
    let summary = "The permissions step moves before the model download, to be tested next week.";
    reply(stream, 200, &completion(summary, "stop"));
    let (status, result) = answer.join().unwrap();
    assert_eq!(status, 200, "{result}");
    assert_eq!(result["text"], summary);
    assert_eq!(result["warnings"], json!([]));
    t.idle();
}

#[test]
fn malformed_translation_options_are_invalid_even_without_a_model() {
    let host = Host::launch(false, true);
    for body in [
        r#"{"text":"Hi","output_language":42}"#,
        r#"{"text":"Hi","output_language":"en_US"}"#,
        r#"{"text":"Hi","translation_pair":["en",false]}"#,
        r#"{"text":"Hi","translation_pair":["en","fr"],"language":"en--US"}"#,
    ] {
        failed(
            post(&host, "/v1/translate", body).join().unwrap(),
            400,
            "bad_request",
        );
    }
}

#[test]
fn text_endpoints_without_a_model_are_unsupported() {
    let host = Host::launch(false, true);
    failed(
        post(
            &host,
            "/v1/translate",
            r#"{"text":"Hi","output_language":"fr"}"#,
        )
        .join()
        .unwrap(),
        400,
        "unsupported_option",
    );
    failed(
        post(&host, "/v1/summarize", r#"{"text":"Hi"}"#)
            .join()
            .unwrap(),
        400,
        "unsupported_option",
    );
}
