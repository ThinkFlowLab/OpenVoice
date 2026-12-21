use super::*;

fn input() -> Value {
    let mut value = start();
    value["options"]["mode"] = json!("translate");
    value["options"]["output_language"] = json!("fr");
    value
}

struct Mt {
    host: Host,
    mt: TcpListener,
    polish: TcpListener,
    trap: TcpListener,
}

impl Mt {
    fn launch(with_polish: bool) -> Self {
        let listener = || {
            let l = TcpListener::bind("127.0.0.1:0").unwrap();
            l.set_nonblocking(true).unwrap();
            l
        };
        let (mt, polish, trap) = (listener(), listener(), listener());
        let host = Host::configured(|cmd, addr| {
            cmd.args(["--contract-asr", "--contract-mt"])
                .env("OPENVOICE_ASR_URL", format!("http://{addr}"))
                .env(
                    "OPENVOICE_MT_URL",
                    format!("http://{}", mt.local_addr().unwrap()),
                );
            if with_polish {
                cmd.arg("--contract-polish").env(
                    "OPENVOICE_LLM_URL",
                    format!("http://{}", polish.local_addr().unwrap()),
                );
            }
            for key in ["HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy"] {
                cmd.env(key, format!("http://{}", trap.local_addr().unwrap()));
            }
        });
        Self {
            host,
            mt,
            polish,
            trap,
        }
    }

    fn idle(&self) {
        for listener in [&self.host.stub, &self.mt, &self.polish, &self.trap] {
            assert_eq!(listener.accept().unwrap_err().kind(), ErrorKind::WouldBlock);
        }
    }

    fn start(&self, value: Value) -> Socket {
        let mut ws = self.host.connect("", &[]);
        ready(&mut ws, value);
        ws
    }

    fn recognize(&self, raw: &str, lang: &str, value: Value) -> Socket {
        let mut ws = send_audio(self.start(value), &[vec![1; 640]]);
        reply(
            self.host.upload(&[1; 640]),
            200,
            &json!({"text":raw,"language":lang}).to_string(),
        );
        let event = event(&mut ws, "transcript");
        assert_eq!(event["utterance"], 1);
        assert!(event["raw"] == raw && event["language"] == lang);
        ws
    }

    fn pending(&self, source: &str) -> TcpStream {
        let (stream, body) = request(&self.mt, "/v1/chat/completions", 1 << 20);
        let payload: Value = serde_json::from_slice(&body).unwrap();
        let prompt = format!(
            "Translate the following text into French. Note that you should only output the translated result without any additional explanation:\n\n{source}"
        );
        assert!(
            payload
                == json!({
                    "model":"experimental-mt-stub","temperature":0,"max_tokens":2*source.chars().count()+64,
                    "messages":[{"role":"user","content":prompt}]
                })
        );
        stream
    }

    fn finish(
        &self,
        mut ws: Socket,
        raw: &str,
        lang: &str,
        expected: Option<&str>,
        attempted: bool,
    ) {
        let value = event(&mut ws, "final");
        assert_eq!(value["utterance"], 1);
        let result = &value["result"];
        assert_eq!(result["request_id"], "case");
        assert_eq!(result["mode"], "translate");
        assert_eq!(result["language"], lang);
        assert!(result["raw"] == raw && result["text"] == expected.unwrap_or(raw));
        let mut warnings = Vec::new();
        if lang == "auto" && !raw.is_empty() {
            warnings.push("language_uncertain");
        }
        if expected.is_none() {
            warnings.push("translate_failed");
        }
        assert_eq!(result["warnings"], json!(warnings));
        assert_eq!(result["models"]["mt"].is_string(), attempted);
        assert_eq!(result["timings_ms"]["translate"].is_u64(), attempted);
        assert!(result["models"].get("llm").is_none());
        done(&mut ws);
        self.idle();
    }
}

#[test]
fn french_only_and_no_implicit_polish() {
    let t = Mt::launch(true);
    let caps = capabilities(&t.host);
    assert_eq!(caps["modes"], json!(["transcribe", "polish", "translate"]));
    assert_eq!(caps["output_languages"], json!(["fr"]));
    for (raw, source, cleanup) in [
        ("See you at three.", "See you at three.", None),
        ("Um, see you at three.", "see you at three.", Some(true)),
        ("um see you at three.", "see you at three.", None),
        (
            "I mean, uh, at three.",
            "I mean, uh, at three.",
            Some(false),
        ),
        ("You know, go go now.", "You know, go go now.", None),
    ] {
        let mut value = input();
        if let Some(flag) = cleanup {
            value["options"]["clean_up"] = json!(flag);
        }
        let ws = t.recognize(raw, "en", value);
        reply(
            t.pending(source),
            200,
            &completion("  À trois heures.  ", "stop"),
        );
        t.finish(ws, raw, "en", Some("À trois heures."), true);
    }
}

#[test]
fn rejects_unsupported_targets_and_options_before_upload() {
    let t = Mt::launch(false);
    assert_eq!(
        capabilities(&t.host)["modes"],
        json!(["transcribe", "translate"])
    );
    let reject = |host: &Host, value: Value, code: &str| {
        let mut ws = host.connect("", &[]);
        ws.send(Message::text(value.to_string())).unwrap();
        failure(&mut ws, code, false);
    };
    for options in [
        json!({"mode":"translate"}),
        json!({"mode":"translate","output_language":null}),
        json!({"mode":"translate","output_language":"FR"}),
        json!({"mode":"translate","output_language":"de"}),
        json!({"mode":"translate","output_language":""}),
        json!({"mode":"transcribe","output_language":"fr"}),
        json!({"mode":"translate","output_language":"fr","instructions":"short"}),
    ] {
        let mut value = input();
        value["options"] = options;
        reject(&t.host, value, "unsupported_option");
    }
    let mut value = input();
    value["vad"]["partials"] = json!("true");
    reject(&t.host, value, "bad_request");
    let mut value = input();
    value["options"]["clean_up"] = json!("false");
    reject(&t.host, value, "bad_request");
    let disabled = Polish::launch();
    assert!(
        capabilities(&disabled.host)
            .get("output_languages")
            .is_none()
    );
    reject(&disabled.host, input(), "unsupported_option");
    disabled.no_extra_calls();
    t.idle();
}

#[test]
fn unsupported_preparation_preserves_raw_without_worker_calls_after_asr() {
    let t = Mt::launch(true);
    for (raw, lang) in [
        ("See you, um, at three.", "en"),
        ("uhhh see you at three.", "en"),
        ("um, uh, hi there", "en"),
        ("at two, no, three.", "en"),
        ("Sorry, I mean Jake.", "en"),
        ("嗯，明天见。", "zh"),
        ("明天呃见", "en"),
        ("See you at three.", "auto"),
        ("um", "en"),
    ] {
        let ws = t.recognize(raw, lang, input());
        t.finish(ws, raw, lang, None, false);
    }
    let long = "a".repeat(4097);
    t.finish(t.recognize(&long, "en", input()), &long, "en", None, false);
    // As Python, a source that escapes to more than 8 KiB of JSON still
    // goes to the model: replacements may make it up to 32 KiB.
    let escaped = format!("test {}", "\\".repeat(4050));
    let ws = t.recognize(&escaped, "en", input());
    reply(t.pending(&escaped), 200, &completion("essai", "stop"));
    t.finish(ws, &escaped, "en", Some("essai"), true);
}

#[test]
fn empty_sessions_silence_and_empty_recognition_skip_mt() {
    let t = Mt::launch(true);
    let mut ws = t.start(input());
    stop(&mut ws);
    done(&mut ws);
    t.idle();
    let silent = send_audio(t.start(input()), &[vec![0; 640]]);
    t.finish(silent, "", "auto", Some(""), false);
    t.finish(t.recognize("", "en", input()), "", "en", Some(""), false);
}

#[test]
fn invalid_replies_keep_original_instead_of_prepared_source() {
    let t = Mt::launch(true);
    let raw = "Um, hi";
    for body in [
        "{".into(),
        "{}".into(),
        r#"{"choices":[]}"#.into(),
        r#"{"choices":[{"message":{"content":42},"finish_reason":"stop"}]}"#.into(),
        r#"{"choices":[{"message":{"content":"salut"}}]}"#.into(),
        completion("  ", "stop"),
        completion("Salut", "length"),
        completion(&"é".repeat(49), "stop"),
        format!("{}{}", " ".repeat(16384), completion("Salut", "stop")),
    ] {
        let ws = t.recognize(raw, "en", input());
        reply(t.pending("hi"), 200, &body);
        t.finish(ws, raw, "en", None, true);
    }
    // The boundary uses Unicode scalar counts and the shorter prepared source.
    let boundary = "é".repeat(48);
    let ws = t.recognize(raw, "en", input());
    reply(t.pending("hi"), 200, &completion(&boundary, "stop"));
    t.finish(ws, raw, "en", Some(&boundary), true);
}

#[test]
fn failure_redirect_truncation_and_deadline_have_no_second_destination() {
    let t = Mt::launch(true);
    let raw = "um see you at three.";
    for kind in ["500", "redirect", "truncated", "timeout"] {
        let ws = t.recognize(raw, "en", input());
        let mut stream = t.pending("see you at three.");
        match kind {
            "500" => reply(stream, 500, "{}"),
            "redirect" => write!(
                stream,
                "HTTP/1.1 307 Redirect\r\nLocation: http://{}/again\r\nContent-Length: 0\r\n\r\n",
                t.trap.local_addr().unwrap()
            )
            .unwrap(),
            "truncated" => {
                write!(
                    stream,
                    "HTTP/1.1 200 OK\r\nContent-Length: 900\r\n\r\n{}",
                    completion("Salut", "stop")
                )
                .unwrap();
                drop(stream);
            }
            "timeout" => (),
            _ => unreachable!(),
        }
        t.finish(ws, raw, "en", None, true);
    }
}

#[test]
fn client_disconnect_cancels_mt() {
    let t = Mt::launch(false);
    let raw = "See you at three.";
    let ws = t.recognize(raw, "en", input());
    let mut stream = t.pending(raw);
    drop(ws);
    stream
        .set_read_timeout(Some(Duration::from_secs(1)))
        .unwrap();
    assert_eq!(stream.read(&mut [0]).unwrap(), 0);
    t.idle();
}

#[test]
fn unsupported_normalization_never_reaches_mt_unless_cleanup_disabled() {
    let t = Mt::launch(true);
    for raw in [
        "Hello,",
        "Hello   world.",
        "Well , hello.",
        "Again. . Can we?",
        "Um, hello,",
        "um hello  world",
        "um  hello",
        "hello !",
        "why ?",
        "  leading",
        ".leading",
        ",leading",
        "trailing ",
        "tab\tword",
        "line\nnext",
    ] {
        let ws = t.recognize(raw, "en", input());
        t.finish(ws, raw, "en", None, false);
    }
    for raw in ["Hello,", "Hello   world.", "Well , hello."] {
        let mut value = input();
        value["options"]["clean_up"] = json!(false);
        let ws = t.recognize(raw, "en", value);
        reply(t.pending(raw), 500, "{}");
        t.finish(ws, raw, "en", None, true);
    }
}

#[test]
fn sentence_boundary_cleanup_matches_unfill_for_adjacent_commas() {
    let t = Mt::launch(true);
    for (raw, cleaned) in [
        ("Hello., world", "Hello., world"),
        ("Hello.,world", "Hello.,world"),
        ("Hello!, world", "Hello!, world"),
        ("Hello?,world", "Hello?,world"),
        ("Um, hello., world", "hello., world"),
    ] {
        for cleanup in [true, false] {
            let mut value = input();
            value["options"]["clean_up"] = json!(cleanup);
            let ws = t.recognize(raw, "en", value);
            let expected = if cleanup { cleaned } else { raw };
            reply(t.pending(expected), 200, &completion("Bonjour.", "stop"));
            t.finish(ws, raw, "en", Some("Bonjour."), true);
        }
    }
}

#[test]
fn unsupported_sentence_normalization_skips_mt_unless_cleanup_disabled() {
    let t = Mt::launch(true);
    for raw in [
        "Hello. , world",
        "Hello., um, world",
        "Again. Hmm. Later.",
        "Again. . Later.",
        "Again! . Later.",
        "Again? . Later.",
        "Again.。Later.",
        "Again! 。Later.",
        "Again？。Later.",
    ] {
        let ws = t.recognize(raw, "en", input());
        t.finish(ws, raw, "en", None, false);
        let mut value = input();
        value["options"]["clean_up"] = json!(false);
        let ws = t.recognize(raw, "en", value);
        reply(t.pending(raw), 500, "{}");
        t.finish(ws, raw, "en", None, true);
    }
}
