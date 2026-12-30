use super::*;

fn input() -> Value {
    let mut value = start();
    value["options"]["mode"] = json!("translate");
    value["options"]["output_language"] = json!("fr");
    value
}

struct Mt {
    discovered: std::cell::Cell<bool>,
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
            discovered: Default::default(),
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

    // The first translation asks the server for the model's context, as
    // Python's `room` does; a list without the model leaves no cap.
    fn discover(&self) {
        if !self.discovered.replace(true) {
            let (stream, _) = worker_request(&self.mt, "GET", "/v1/models", 0);
            reply(stream, 200, r#"{"data":[]}"#);
        }
    }

    fn pending(&self, source: &str) -> TcpStream {
        self.pending_into(source, "French")
    }

    fn pending_into(&self, source: &str, language: &str) -> TcpStream {
        self.discover();
        let (stream, body) = request(&self.mt, "/v1/chat/completions", 1 << 20);
        let payload: Value = serde_json::from_slice(&body).unwrap();
        let prompt = format!(
            "Translate the following text into {language}. Note that you should only output the translated result without any additional explanation:\n\n{source}"
        );
        assert!(
            payload
                == json!({
                    "model":"experimental-mt-stub","temperature":0,"max_tokens":2*source.chars().count()+64,
                    "messages":[{"role":"user","content":prompt}]
                }),
            "{payload}"
        );
        stream
    }

    /// A spoken self-correction goes to the clean-up model first.
    fn cleanup(&self, source: &str, edit: &str) {
        let (stream, body) = request(&self.polish, "/v1/chat/completions", 1 << 20);
        let payload: Value = serde_json::from_slice(&body).unwrap();
        let envelope: Value =
            serde_json::from_str(payload["messages"][1]["content"].as_str().unwrap()).unwrap();
        assert_eq!(envelope, json!({"settings":{},"transcript":source}));
        reply(stream, 200, &completion(edit, "stop"));
    }

    fn finish(&self, ws: Socket, raw: &str, lang: &str, expected: Option<&str>, attempted: bool) {
        self.finish_with(ws, raw, lang, expected, attempted, false);
    }

    /// `noisy`: the noise filter changed the transcript first, as Python's.
    fn finish_with(
        &self,
        mut ws: Socket,
        raw: &str,
        lang: &str,
        expected: Option<&str>,
        attempted: bool,
        noisy: bool,
    ) {
        let value = event(&mut ws, "final");
        assert_eq!(value["utterance"], 1);
        let result = &value["result"];
        assert_eq!(result["request_id"], "case");
        assert_eq!(result["mode"], "translate");
        assert!(result.get("output_language").is_none());
        assert_eq!(result["language"], lang);
        assert!(result["raw"] == raw && result["text"] == expected.unwrap_or(raw));
        let mut warnings = Vec::new();
        if noisy {
            warnings.push("noise_removed");
        }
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

    fn finish_cleaned(&self, mut ws: Socket, raw: &str, expected: &str) {
        let value = event(&mut ws, "final");
        let result = &value["result"];
        assert!(
            result["raw"] == raw && result["text"] == expected,
            "{result}"
        );
        assert_eq!(result["warnings"], json!([]));
        assert_eq!(result["models"]["llm"], "experimental-polish-stub");
        assert_eq!(result["models"]["mt"], "experimental-mt-stub");
        done(&mut ws);
        self.idle();
    }
}

fn pair_input() -> Value {
    let mut value = start();
    value["options"] = json!({"mode":"translate","translation_pair":["en","zh"]});
    value
}

#[test]
fn pair_switches_in_one_session() {
    check_pair_session(
        ["en", "zh"],
        [
            (
                "Please send the file",
                "en",
                "zh",
                "Simplified Chinese",
                "请发文件",
            ),
            ("请发文件", "zh", "en", "English", "Please send the file"),
        ],
    );
}

#[test]
fn traditional_chinese_pair_switches_on_recognizer_labels() {
    check_pair_session(
        ["zh-Hant", "en"],
        [
            ("请发文件", "zh", "en", "English", "Send the file"),
            (
                "Send the file",
                "en",
                "zh-Hant",
                "Traditional Chinese",
                "請發文件",
            ),
        ],
    );
}

#[test]
fn french_german_pair_uses_recognizer_labels() {
    check_pair_session(
        ["fr", "de"],
        [
            ("Bonjour", "fr", "de", "German", "Hallo"),
            ("Hallo", "de", "fr", "French", "Bonjour"),
        ],
    );
}

#[test]
fn paired_json_language_overrides_the_prefix_and_is_normalized() {
    let t = Mt::launch(false);
    for label in ["english", "en-US"] {
        let mut ws = send_audio(t.start(pair_input()), &[vec![1; 640]]);
        reply(
            t.host.upload(&[1; 640]),
            200,
            &json!({"text":"language Chinese<asr_text>Hello","language":label}).to_string(),
        );
        assert_eq!(event(&mut ws, "transcript")["language"], "en");
        reply(
            t.pending_into("Hello", "Simplified Chinese"),
            200,
            &completion("你好", "stop"),
        );
        let result = &event(&mut ws, "final")["result"];
        assert_eq!(result["language"], "en");
        assert_eq!(result["output_language"], "zh");
        done(&mut ws);
    }
    t.idle();
}

#[test]
fn pair_reads_the_language_in_a_recognizer_prefix() {
    let t = Mt::launch(false);
    let mut value = pair_input();
    value["options"]["translation_pair"] = json!(["fr", "de"]);
    let mut ws = send_audio(t.start(value), &[vec![1; 640]]);
    reply(
        t.host.upload(&[1; 640]),
        200,
        r#"{"text":"language French<asr_text>Bonjour"}"#,
    );
    assert_eq!(event(&mut ws, "transcript")["language"], "fr");
    reply(
        t.pending_into("Bonjour", "German"),
        200,
        &completion("Hallo", "stop"),
    );
    assert_eq!(event(&mut ws, "final")["result"]["output_language"], "de");
    done(&mut ws);
    t.idle();
}

fn check_pair_session(pair: [&str; 2], cases: [(&str, &str, &str, &str, &str); 2]) {
    let t = Mt::launch(false);
    let mut value = pair_input();
    value["options"]["translation_pair"] = json!(pair);
    value["vad"]["model"] = json!("level");
    let mut ws = t.start(value);
    let audio = [(-6000i16).to_le_bytes().repeat(16 * 300), vec![0; 32 * 600]].concat();
    for (index, (raw, language, target, name, translated)) in cases.into_iter().enumerate() {
        let n = index + 1;
        ws.send(Message::binary(audio.clone())).unwrap();
        assert_eq!(event(&mut ws, "speech_start")["utterance"], n);
        assert_eq!(event(&mut ws, "speech_end")["utterance"], n);
        let (asr, _) = request(&t.host.stub, "/v1/audio/transcriptions", 1 << 22);
        reply(
            asr,
            200,
            &json!({"text":raw,"language":language}).to_string(),
        );
        assert_eq!(event(&mut ws, "transcript")["language"], language);
        reply(
            t.pending_into(raw, name),
            200,
            &completion(translated, "stop"),
        );
        let final_event = event(&mut ws, "final");
        assert_eq!(final_event["utterance"], n);
        let result = &final_event["result"];
        assert_eq!(result["language"], language);
        assert_eq!(result["output_language"], target);
        assert_eq!(result["text"], translated);
    }
    stop(&mut ws);
    done(&mut ws);
    t.idle();
}

#[test]
fn pair_dictate_and_failure() {
    let t = Mt::launch(false);
    let pcm = dictate::speech(1000);
    let mut options = pair_input()["options"].clone();
    options["translation_pair"] = json!(["zh", "en"]);
    for (reply_text, expected, warnings) in [
        ("", "你好", json!(["translate_failed"])),
        ("Hello", "Hello", json!([])),
    ] {
        let body = dictate::form(Some(&dictate::wav(&pcm, 1)), Some(&options.to_string()));
        let addr = t.host.addr;
        let client = std::thread::spawn(move || dictate::post(addr, &body));
        reply(
            t.host.upload(&pcm),
            200,
            r#"{"text":"你好","language":"zh"}"#,
        );
        reply(
            t.pending_into("你好", "English"),
            200,
            &completion(reply_text, "stop"),
        );
        let (status, result) = client.join().unwrap();
        assert_eq!(status, 200);
        assert_eq!(result["output_language"], "en");
        assert_eq!(result["text"], expected);
        assert_eq!(result["warnings"], warnings);
    }
    t.idle();
}

#[test]
fn pair_uses_speech_before_replacements() {
    let t = Mt::launch(false);
    let mut value = pair_input();
    value["options"]["replacements"] = json!([{"say":"team","write":"项目团队"}]);
    let mut ws = t.recognize("team", "en", value);
    t.discover();
    let (stream, body) = request(&t.mt, "/v1/chat/completions", 1 << 20);
    let payload: Value = serde_json::from_slice(&body).unwrap();
    let prompt = payload["messages"][0]["content"].as_str().unwrap();
    assert!(prompt.contains("into Simplified Chinese."));
    assert!(prompt.ends_with("项目团队"));
    reply(stream, 200, &completion("项目团队", "stop"));
    assert_eq!(event(&mut ws, "final")["result"]["output_language"], "zh");
    done(&mut ws);
    t.idle();
}

#[test]
fn every_python_target_and_no_implicit_polish() {
    let t = Mt::launch(true);
    let caps = capabilities(&t.host);
    assert_eq!(
        caps["modes"],
        json!(["transcribe", "polish", "translate", "respond"])
    );
    assert_eq!(caps["output_languages"].as_array().unwrap().len(), 35);
    assert_eq!(caps["output_languages"][0], "ar");
    let pairs = caps["translation_pairs"].as_array().unwrap();
    assert!(pairs.contains(&json!(["en", "zh"])));
    assert!(pairs.contains(&json!(["de", "fr"])));
    // The four Chinese codes cannot be distinguished reliably from speech.
    assert_eq!(pairs.len(), 35 * 34 / 2 - 6);
    assert!(pairs.contains(&json!(["en", "zh-Hant"])));
    assert!(!pairs.contains(&json!(["zh", "zh-Hans"])));
    assert!(!pairs.contains(&json!(["yue", "zh-Hant"])));
    // Only clear hesitations go first; "I mean" and repeats are left to
    // the translation unless the speaker corrected themselves.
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
    for (code, name) in [
        ("de", "German"),
        ("zh-Hant", "Traditional Chinese"),
        ("ja", "Japanese"),
    ] {
        let mut value = input();
        value["options"]["output_language"] = json!(code);
        let ws = t.recognize("See you at three.", "en", value);
        reply(
            t.pending_into("See you at three.", name),
            200,
            &completion("…", "stop"),
        );
        t.finish(ws, "See you at three.", "en", Some("…"), true);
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
    for (options, code) in [
        (json!({"mode":"translate"}), "unsupported_option"),
        (
            json!({"mode":"translate","output_language":""}),
            "unsupported_option",
        ),
        (
            json!({"mode":"translate","output_language":"FR"}),
            "unsupported_option",
        ),
        (
            json!({"mode":"translate","output_language":"klingon"}),
            "unsupported_option",
        ),
        (
            json!({"mode":"transcribe","output_language":"fr"}),
            "unsupported_option",
        ),
        (
            json!({"mode":"translate","output_language":"fr","instructions":"short"}),
            "unsupported_option",
        ),
        (
            json!({"mode":"translate","output_language":null}),
            "bad_request",
        ),
        (
            json!({"mode":"translate","output_language":"f"}),
            "bad_request",
        ),
        (
            json!({"mode":"translate","output_language":"fr_FR"}),
            "bad_request",
        ),
    ] {
        let mut value = input();
        value["options"] = options;
        reject(&t.host, value, code);
    }
    let mut value = input();
    for (pair, code) in [
        (json!(null), "bad_request"),
        (json!(["en"]), "bad_request"),
        (json!(["en", 4]), "bad_request"),
        (json!(["en", "z"]), "bad_request"),
        (json!(["en", "en"]), "unsupported_option"),
        (json!(["zh", "zh-Hans"]), "unsupported_option"),
        (json!(["zh-Hant", "yue"]), "unsupported_option"),
        (json!(["en", "xx"]), "unsupported_option"),
    ] {
        let mut request = pair_input();
        request["options"]["translation_pair"] = pair;
        reject(&t.host, request, code);
    }
    value["options"]["translation_pair"] = json!(["en", "fr"]);
    reject(&t.host, value, "unsupported_option");
    let mut value = pair_input();
    value["options"]["mode"] = json!("respond");
    let agent = Mt::launch(true);
    reject(&agent.host, value, "unsupported_option");
    agent.idle();
    let mut value = input();
    value["vad"]["partials"] = json!("true");
    reject(&t.host, value, "bad_request");
    let mut value = input();
    value["options"]["clean_up"] = json!("false");
    reject(&t.host, value, "bad_request");
    let disabled = Polish::launch();
    assert!(
        capabilities(&disabled.host)
            .get("translation_pairs")
            .is_none()
    );
    assert!(
        capabilities(&disabled.host)
            .get("output_languages")
            .is_none()
    );
    reject(&disabled.host, input(), "unsupported_option");
    disabled.no_extra_calls();
    t.idle();
}

// As Python: any language, any length; English and Chinese lose their
// hesitations first (the sources here are Python's `unfill`).
#[test]
fn preparation_matches_python() {
    let t = Mt::launch(true);
    let long = "a".repeat(4097);
    let escaped = format!("test {}", "\\".repeat(4050));
    for (raw, lang, source) in [
        ("See you, um, at three.", "en", "See you at three."),
        ("uhhh see you at three.", "en", "see you at three."),
        ("um, uh, hi there", "en", "hi there"),
        ("嗯，明天见。", "zh", "明天见。"),
        ("明天呃见", "en", "明天见"),
        ("Hallo, äh, morgen.", "de", "Hallo, äh, morgen."),
        (long.as_str(), "en", long.as_str()),
        (escaped.as_str(), "en", escaped.as_str()),
    ] {
        let ws = t.recognize(raw, lang, input());
        reply(t.pending(source), 200, &completion("ok", "stop"));
        t.finish(ws, raw, lang, Some("ok"), true);
    }
    // Only hesitation, as Python: noise, so nothing is translated.
    let ws = t.recognize("um", "en", input());
    t.finish_with(ws, "um", "en", Some(""), false, true);
    // A language read from neither the recognizer nor the transcript:
    // translated as heard.
    let raw = "um see you";
    let ws = t.recognize(raw, "auto", input());
    reply(t.pending(raw), 200, &completion("ok", "stop"));
    t.finish(ws, raw, "auto", Some("ok"), true);
}

// A spoken self-correction is resolved by the guarded clean-up first; a
// refused edit leaves the source as it was.
#[test]
fn a_self_correction_is_cleaned_before_translation() {
    let t = Mt::launch(true);
    let raw = "at two, no, three.";
    let ws = t.recognize(raw, "en", input());
    context(&t.polish);
    t.cleanup(raw, "at three.");
    reply(
        t.pending("at three."),
        200,
        &completion("à trois heures.", "stop"),
    );
    t.finish_cleaned(ws, raw, "à trois heures.");
    let raw = "Sorry, I mean Jake.";
    let ws = t.recognize(raw, "en", input());
    t.cleanup(raw, "Jake.");
    reply(
        t.pending(raw),
        200,
        &completion("Désolé, je veux dire Jake.", "stop"),
    );
    t.finish_cleaned(ws, raw, "Désolé, je veux dire Jake.");
    // Without clean_up, or without a clean-up model, no clean-up call.
    let mut value = input();
    value["options"]["clean_up"] = json!(false);
    let ws = t.recognize("at two, no, three.", "en", value);
    reply(
        t.pending("at two, no, three."),
        200,
        &completion("ok", "stop"),
    );
    t.finish(ws, "at two, no, three.", "en", Some("ok"), true);
    let bare = Mt::launch(false);
    let ws = bare.recognize("at two, no, three.", "en", input());
    reply(
        bare.pending("at two, no, three."),
        200,
        &completion("ok", "stop"),
    );
    bare.finish(ws, "at two, no, three.", "en", Some("ok"), true);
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
        completion("  ", "stop"),
        completion("Salut", "length"),
        completion(&"é".repeat(49), "stop"),
        format!("{}{}", " ".repeat(4 << 20), completion("Salut", "stop")),
    ] {
        let ws = t.recognize(raw, "en", input());
        reply(t.pending("hi"), 200, &body);
        t.finish(ws, raw, "en", None, true);
    }
    // As Python, an absent finish reason means stop.
    let ws = t.recognize(raw, "en", input());
    reply(
        t.pending("hi"),
        200,
        r#"{"choices":[{"message":{"content":"salut"}}]}"#,
    );
    t.finish(ws, raw, "en", Some("salut"), true);
    // The boundary uses Unicode scalar counts and the shorter prepared source.
    let boundary = "é".repeat(48);
    let ws = t.recognize(raw, "en", input());
    reply(t.pending("hi"), 200, &completion(&boundary, "stop"));
    t.finish(ws, raw, "en", Some(&boundary), true);
}

#[test]
fn translation_response_matrix_for_dictation_listen_and_typed_text() {
    let t = Mt::launch(true);
    let raw = "Um, send the report to my email.";
    let typed = "Send the report to sam@example.test.";
    let translated = "Envoyez le rapport à sam@example.test.";
    let options = json!({"mode":"translate","request_id":"case","output_language":"fr",
        "replacements":[{"say":"my email","write":"sam@example.test"}]});
    let mut case = 0;
    for (status, response, expected) in [
        (200, completion(translated, "stop"), Some(translated)),
        (200, completion("Envoyez le rapport", "length"), None),
        (200, completion(" \n", "stop"), None),
        (
            200,
            r#"{"choices":[{"message":{"content":null}}]}"#.into(),
            None,
        ),
        (
            200,
            r#"{"choices":[{"message":{"content":{"text":"bonjour"}}}]}"#.into(),
            None,
        ),
        (200, r#"{"choices":[]}"#.into(), None),
        (200, "{invalid".into(), None),
        (503, "{}".into(), None),
        (0, String::new(), None), // connection closed without a response
        (200, completion(&"x".repeat(400), "stop"), None),
    ] {
        for entrypoint in ["dictate", "listen", "typed"] {
            let (client, ws) = match entrypoint {
                "dictate" => {
                    let addr = t.host.addr;
                    // An id of its own: a result is kept under its id.
                    case += 1;
                    let mut options = options.clone();
                    options["request_id"] = json!(format!("case {case}"));
                    let body = dictate::form(
                        Some(&dictate::wav(&[1; 640], 1)),
                        Some(&options.to_string()),
                    );
                    let client = std::thread::spawn(move || dictate::post(addr, &body));
                    reply(
                        t.host.upload(&[1; 640]),
                        200,
                        &json!({"text":raw,"language":"en"}).to_string(),
                    );
                    (Some(client), None)
                }
                "listen" => {
                    let mut value = input();
                    value["options"] = options.clone();
                    (None, Some(t.recognize(raw, "en", value)))
                }
                "typed" => (
                    Some(text::post(
                        &t.host,
                        "/v1/translate",
                        &json!({"text":typed,"output_language":"fr",
                    "dictionary":[{"term":"sam@example.test"}]})
                        .to_string(),
                    )),
                    None,
                ),
                _ => unreachable!(),
            };
            t.discover();
            let (stream, body) = request(&t.mt, "/v1/chat/completions", 1 << 20);
            let payload: Value = serde_json::from_slice(&body).unwrap();
            let source = if entrypoint == "typed" {
                typed
            } else {
                "send the report to sam@example.test."
            };
            let prompt = payload["messages"][0]["content"].as_str().unwrap();
            assert!(prompt.starts_with("Reference the following translations:\nsam@example.test translates to sam@example.test\n\n"));
            assert!(prompt.contains("into French."));
            assert!(prompt.ends_with(&format!("\n\n{source}")));
            assert_eq!(payload["max_tokens"], 2 * source.chars().count() + 64);
            if status == 0 {
                drop(stream);
            } else {
                reply(stream, status, &response);
            }
            if let Some(ws) = ws {
                t.finish(ws, raw, "en", expected, true);
            } else {
                let (status, result) = client.unwrap().join().unwrap();
                if entrypoint == "typed" {
                    if let Some(text) = expected {
                        assert_eq!(
                            (
                                status,
                                &result["source"],
                                &result["text"],
                                &result["output_language"]
                            ),
                            (200, &json!(typed), &json!(text), &json!("fr"))
                        );
                    } else {
                        assert_eq!(status, 502);
                        assert_eq!(result["error"]["code"], "mt_failed");
                        assert!(result.get("text").is_none());
                    }
                } else {
                    assert_eq!(status, 200, "{result}");
                    assert_eq!(result["raw"], raw);
                    assert_eq!(result["text"], expected.unwrap_or(raw));
                    assert_eq!(result["language"], "en");
                    assert_eq!(
                        result["warnings"],
                        if expected.is_some() {
                            json!([])
                        } else {
                            json!(["translate_failed"])
                        }
                    );
                }
                t.idle();
            }
        }
    }
}

#[test]
fn max_tokens_is_capped_at_the_models_context() {
    let t = Mt::launch(false);
    t.discovered.set(true);
    let raw = "See you at three.";
    let ws = t.recognize(raw, "en", input());
    let (stream, _) = worker_request(&t.mt, "GET", "/v1/models", 0);
    // A cloud-sized list, over the old 16 KiB limit, the model last.
    let mut rows: Vec<Value> = (0..400)
        .map(|i| json!({"id": format!("cloud/other-model-{i:04}"), "max_model_len": 8}))
        .collect();
    rows.push(json!({"id": "experimental-mt-stub", "max_model_len": 200}));
    let list = json!({ "data": rows }).to_string();
    assert!(list.len() > 16 << 10);
    reply(stream, 200, &list);
    let (stream, body) = request(&t.mt, "/v1/chat/completions", 1 << 20);
    let payload: Value = serde_json::from_slice(&body).unwrap();
    // What the context leaves after the prompt, under the 98 wanted.
    let wanted = 2 * raw.chars().count() as u64 + 64;
    let sent = budget(&payload, 200, wanted).unwrap();
    assert!(sent < wanted);
    assert_eq!(payload["max_tokens"], sent);
    reply(stream, 200, &completion("À trois heures.", "stop"));
    t.finish(ws, raw, "en", Some("À trois heures."), true);
    // Known now: no second lookup.
    let ws = t.recognize(raw, "en", input());
    let (stream, body) = request(&t.mt, "/v1/chat/completions", 1 << 20);
    assert_eq!(
        serde_json::from_slice::<Value>(&body).unwrap()["max_tokens"],
        sent
    );
    reply(stream, 200, &completion("À trois heures.", "stop"));
    t.finish(ws, raw, "en", Some("À trois heures."), true);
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

// Python's `unfill` normalizes spacing and punctuation around what it
// removes; with clean_up off the transcript goes as heard. The sources
// are Python's.
#[test]
fn normalization_matches_python_unfill() {
    let t = Mt::launch(true);
    // The source with and without clean-up, from Python: the noise filter
    // goes first in both (a trailing comma, a leading mark, runs of spaces).
    for (raw, cleaned, uncleaned) in [
        ("Hello,", "Hello", "Hello"),
        ("Hello   world.", "Hello world.", "Hello world."),
        ("Well , hello.", "Well, hello.", "Well , hello."),
        ("Again. . Can we?", "Again. Can we?", "Again. . Can we?"),
        ("Um, hello,", "hello", "Um, hello"),
        ("um hello  world", "hello world", "um hello world"),
        ("um  hello", "hello", "um hello"),
        ("hello !", "hello!", "hello !"),
        ("why ?", "why?", "why ?"),
        (".leading", "leading", "leading"),
        (",leading", "leading", "leading"),
        ("tab\tword", "tab\tword", "tab\tword"),
        ("line\nnext", "line\nnext", "line\nnext"),
        ("Hello., world", "Hello., world", "Hello., world"),
        ("Hello.,world", "Hello.,world", "Hello.,world"),
        ("Hello!, world", "Hello!, world", "Hello!, world"),
        ("Hello?,world", "Hello?,world", "Hello?,world"),
        ("Um, hello., world", "hello., world", "Um, hello., world"),
        ("Hello. , world", "Hello., world", "Hello. , world"),
        ("Hello., um, world", "Hello. world", "Hello., um, world"),
        ("Again. Hmm. Later.", "Again. Later.", "Again. Hmm. Later."),
        ("Again. . Later.", "Again. Later.", "Again. . Later."),
        ("Again! . Later.", "Again! Later.", "Again! . Later."),
        ("Again? . Later.", "Again? Later.", "Again? . Later."),
        ("Again.。Later.", "Again.Later.", "Again.。Later."),
        ("Again! 。Later.", "Again!Later.", "Again! 。Later."),
        ("Again？。Later.", "Again？Later.", "Again？。Later."),
    ] {
        for cleanup in [true, false] {
            let mut value = input();
            value["options"]["clean_up"] = json!(cleanup);
            let ws = t.recognize(raw, "en", value);
            let expected = if cleanup { cleaned } else { uncleaned };
            reply(t.pending(expected), 200, &completion("Bonjour.", "stop"));
            t.finish_with(ws, raw, "en", Some("Bonjour."), true, uncleaned != raw);
        }
    }
    // Python strips the recognizer's surrounding whitespace first.
    for (heard, raw) in [("  leading", "leading"), ("trailing ", "trailing")] {
        let mut ws = send_audio(t.start(input()), &[vec![1; 640]]);
        reply(
            t.host.upload(&[1; 640]),
            200,
            &json!({"text":heard,"language":"en"}).to_string(),
        );
        assert_eq!(event(&mut ws, "transcript")["raw"], raw);
        reply(t.pending(raw), 200, &completion("Bonjour.", "stop"));
        t.finish(ws, raw, "en", Some("Bonjour."), true);
    }
}
