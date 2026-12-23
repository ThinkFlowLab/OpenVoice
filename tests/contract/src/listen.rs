pub(crate) mod backpressure;
pub(crate) mod silero;

use crate::{
    connect_ws, expect_event, http,
    models::{Reply, Stub, ASR, CHAT},
    Host,
};
use serde_json::{json, Value};
use tungstenite::{Message, WebSocket};

pub(crate) type Socket = WebSocket<http::Wire>;
type Check = Result<(), String>;

fn send(ws: &mut Socket, msg: Message) -> Check {
    ws.send(msg).map_err(|e| format!("send frame: {e}"))
}

fn start(ws: &mut Socket, model: &str, options: Value, partials: bool) -> Check {
    let msg = json!({"type":"start","audio":{"encoding":"pcm_s16le","sample_rate":16000,"channels":1},
        "vad":{"model":model,"partials":partials},"options":options});
    send(ws, Message::text(msg.to_string()))?;
    let ready = expect_event(ws, "ready")?;
    if !nonempty(&ready["request_id"]) {
        return Err(format!("missing ready request_id: {ready}"));
    }
    Ok(())
}

pub(crate) fn session(host: &Host, model: &str, options: Value) -> Result<Socket, String> {
    let mut ws = connect_ws(host, None)?;
    start(&mut ws, model, options, false)?;
    Ok(ws)
}

fn nonempty(v: &Value) -> bool {
    v.as_str().is_some_and(|s| !s.trim().is_empty())
}

pub(crate) fn close(ws: &mut Socket, code: u16) -> Check {
    match ws
        .read()
        .map_err(|e| format!("expected close {code}: {e}"))?
    {
        Message::Close(Some(frame)) if u16::from(frame.code) == code => Ok(()),
        msg => Err(format!("expected close {code}, got {msg:?}")),
    }
}

pub(crate) fn stop(ws: &mut Socket) -> Check {
    send(ws, Message::text(r#"{"type":"stop"}"#))
}

pub(crate) fn done(ws: &mut Socket) -> Check {
    expect_event(ws, "done")?;
    close(ws, 1000)
}

fn check_error(event: &Value, code: &str, n: Option<u64>) -> Check {
    let error = &event["error"];
    if event.get("utterance") != n.map(Value::from).as_ref()
        || error["code"] != code
        || error["retryable"] != n.is_some()
        || !nonempty(&error["message"])
    {
        return Err(format!("expected {code} for {n:?}, got {event}"));
    }
    Ok(())
}

fn fatal(ws: &mut Socket, code: &str) -> Check {
    check_error(&expect_event(ws, "error")?, code, None)?;
    close(ws, 1008)
}

pub fn auth(host: &Host) -> Check {
    fatal(&mut connect_ws(host, None)?, "unauthorized")?;
    let token = Some("contract-test-token");
    let mut ws = connect_ws(host, token)?;
    send(&mut ws, Message::text("{}"))?;
    fatal(&mut ws, "bad_request")?;
    let mut ws = connect_ws(host, token)?;
    start(&mut ws, "off", json!({}), false)?;
    stop(&mut ws)?;
    done(&mut ws)?;
    println!("PASS WebSocket missing token, invalid start and authenticated empty session");
    Ok(())
}

fn pcm(ms: usize) -> Vec<u8> {
    let mut data = [7000i16.to_le_bytes(), (-7000i16).to_le_bytes()]
        .concat()
        .repeat(ms * 8);
    crate::privacy::mark(&mut data, crate::privacy::HEAD);
    // The last frame can span a push-to-talk split.
    let tail = data.len() - 64;
    crate::privacy::mark(&mut data[tail..], crate::privacy::HEAD);
    data
}

pub(crate) fn event(ws: &mut Socket, kind: &str, n: u64) -> Result<Value, String> {
    let v = expect_event(ws, kind)?;
    if v["utterance"] != n {
        return Err(format!("expected utterance {n}, got {v}"));
    }
    Ok(v)
}

fn span(ws: &mut Socket, n: u64, from: u64, to: u64) -> Check {
    let a = event(ws, "speech_start", n)?;
    let b = event(ws, "speech_end", n)?;
    if a["start_ms"] != from || b["start_ms"] != from || b["end_ms"] != to {
        return Err(format!("expected {from}..{to} ms, got {a} {b}"));
    }
    Ok(())
}

fn result(ws: &mut Socket, n: u64, mode: &str, raw: &str, text: &str, warnings: &[&str]) -> Check {
    if !raw.is_empty() {
        let transcript = event(ws, "transcript", n)?;
        if transcript["raw"] != raw || transcript["language"] != "en" {
            return Err(format!("unexpected transcript: {transcript}"));
        }
    }
    let v = event(ws, "final", n)?;
    let r = &v["result"];
    if r["mode"] != mode
        || r["raw"] != raw
        || r["text"] != text
        || r["warnings"] != json!(warnings)
        || (!raw.is_empty() && r["language"] != "en")
        || !nonempty(&r["request_id"])
        || !r["models"].is_object()
        || !r["timings_ms"].is_object()
    {
        return Err(format!("unexpected {mode} result: {r}"));
    }
    Ok(())
}

const CLEAN: &str = "See you at three.";
const FILLER: &str = "um hi there";
const LONG:&str="Um, the plan for next week is to move the delivery to Friday because the supplier needs more time to prepare the order. Sam will call the client on Monday and after that we will meet again on Wednesday to check that everything is ready.";
const SUMMARY: &str = "Delivery moves to Friday. Sam will call the client on Monday.";
// Chinese with English words and an accent: as Python, any text is summarized.
const MIXED: &str = "我们下周用 Qwen3 喝 café，然后把交付推迟到周五，因为供应商需要更多时间准备订单。周一小明会给客户打电话，之后我们周三再开会确认一切都准备好了，再决定要不要提前安排物流和仓库，并通知所有同事。";
const MIXED_SUMMARY: &str = "交付推迟到周五，周一给客户打电话。";
const BULLETS: &str = "- Delivery moves to Friday.\n- Sam calls the client on Monday.";

fn modes(host: &Host, asr: &Stub, chat: &Stub) -> Check {
    use Reply::*;
    for (label, opts, raw, reply, text, warnings) in [
        (
            "replacement",
            json!({"mode":"transcribe","replacements":[{"say":"BTW","write":"by the way"}]}),
            "say btw btwx",
            None,
            "say by the way btwx",
            &[] as &[&str],
        ),
        (
            // As Python matches: a say of only spaces replaces nothing, and
            // a hyphenated say or one with "ß" never finds its own text.
            "replacement as Python matches it",
            json!({"mode":"transcribe","replacements":[
                {"say":"  ","write":"x"},{"say":"e-mail","write":"email"},
                {"say":"Straße","write":"Main Street"},{"say":"my email","write":"sam@example.com"},
                {"say":"open voice","write":"OpenVoice"}]}),
            "My-email, e-mail and Straße. Open voice",
            None,
            "sam@example.com, e-mail and Straße. OpenVoice",
            &[],
        ),
        (
            "default polish",
            json!({}),
            FILLER,
            Some(Text("Hi there.")),
            "Hi there.",
            &[],
        ),
        (
            "clean",
            json!({"mode":"polish"}),
            CLEAN,
            None,
            CLEAN,
            &["polish_not_needed"],
        ),
        (
            "polish fallback",
            json!({}),
            FILLER,
            Some(Fail),
            FILLER,
            &["polish_failed"],
        ),
        (
            "translation",
            json!({"mode":"translate","output_language":"fr"}),
            CLEAN,
            Some(Text("À trois heures.")),
            "À trois heures.",
            &[],
        ),
        (
            "translation fallback",
            json!({"mode":"translate","output_language":"fr"}),
            CLEAN,
            Some(Fail),
            CLEAN,
            &["translate_failed"],
        ),
        (
            "summary",
            json!({"mode":"summarize"}),
            LONG,
            Some(Text(SUMMARY)),
            SUMMARY,
            &[],
        ),
        (
            "short summary",
            json!({"mode":"summarize"}),
            CLEAN,
            None,
            CLEAN,
            &["summary_not_needed"],
        ),
        (
            "summary fallback",
            json!({"mode":"summarize"}),
            LONG,
            Some(Fail),
            &LONG[4..],
            &["summarize_failed"],
        ),
        (
            "summary of mixed text",
            json!({"mode":"summarize"}),
            MIXED,
            Some(Text(MIXED_SUMMARY)),
            MIXED_SUMMARY,
            &[],
        ),
        // As Python, the guard does not check the form.
        (
            "summary in another form",
            json!({"mode":"summarize"}),
            LONG,
            Some(Text(BULLETS)),
            BULLETS,
            &[],
        ),
        // As Python: a cough or a sound written as words goes before any
        // mode; the transcript and `raw` keep what was heard.
        (
            "cough in a transcript",
            json!({"mode":"transcribe"}),
            "Cough. Book a room.",
            None,
            "Book a room.",
            &["noise_removed"],
        ),
        (
            "cough before polish",
            json!({}),
            "Cough. um hi there",
            Some(Text("Hi there.")),
            "Hi there.",
            &["noise_removed"],
        ),
        (
            "only a cough",
            json!({"mode":"polish"}),
            "Cough.",
            None,
            "",
            &["noise_removed", "polish_skipped_empty"],
        ),
        (
            "sound tag before translation",
            json!({"mode":"translate","output_language":"fr"}),
            "(coughs) See you at three.",
            Some(Text("À trois heures.")),
            "À trois heures.",
            &["noise_removed"],
        ),
        (
            "only hesitation",
            json!({"mode":"summarize"}),
            "Um, uh.",
            None,
            "",
            &["noise_removed"],
        ),
    ] {
        asr.set(Speech(raw));
        chat.set(reply.unwrap_or(Fail));
        let mode = opts["mode"].as_str().unwrap_or("polish");
        let mut ws = session(host, "off", opts.clone())?;
        send(&mut ws, Message::binary(pcm(500)))?;
        send(&mut ws, Message::binary(vec![0; 64000]))?;
        send(&mut ws, Message::binary(pcm(100)))?;
        stop(&mut ws)?;
        span(&mut ws, 1, 0, 2600)?;
        result(&mut ws, 1, mode, raw, text, warnings).map_err(|e| format!("{label}: {e}"))?;
        done(&mut ws)?;
        if asr.calls() == 0 || (chat.calls() > 0) != reply.is_some() {
            return Err(format!(
                "{label}: ASR calls {}, chat calls {}",
                asr.calls(),
                chat.calls()
            ));
        }
        println!("PASS WebSocket {label}");
    }
    Ok(())
}

fn empty_recognition(host: &Host, asr: &Stub, chat: &Stub) -> Check {
    for (label, reply) in [
        ("empty ASR", Some("")),
        ("whitespace ASR", Some(" \t ")),
        ("pure silence", None),
    ] {
        asr.set(Reply::Speech(reply.unwrap_or(CLEAN)));
        chat.set(Reply::Fail);
        let mut ws = session(host, "off", json!({"mode":"summarize"}))?;
        let audio = if reply.is_some() {
            pcm(500)
        } else {
            vec![0; 16000]
        };
        send(&mut ws, Message::binary(audio))?;
        stop(&mut ws)?;
        span(&mut ws, 1, 0, 500)?;
        // Successful ASR emits a transcript even when trimming leaves no text.
        if reply.is_some() {
            let t = event(&mut ws, "transcript", 1).map_err(|e| format!("{label}: {e}"))?;
            if t["raw"] != "" || t["language"] != "en" {
                return Err(format!("{label}: unexpected transcript: {t}"));
            }
        }
        let v = event(&mut ws, "final", 1).map_err(|e| format!("{label}: {e}"))?;
        let r = &v["result"];
        if r["mode"] != "summarize"
            || r["raw"] != ""
            || r["text"] != ""
            || r["warnings"] != json!([])
            || (reply.is_some() && r["language"] != "en")
            || !nonempty(&r["request_id"])
            || !r["models"].is_object()
            || !r["timings_ms"].is_object()
        {
            return Err(format!("{label}: unexpected result: {r}"));
        }
        done(&mut ws)?;
        if asr.calls() != usize::from(reply.is_some()) || chat.calls() != 0 {
            return Err(format!(
                "{label}: ASR calls {}, chat calls {}",
                asr.calls(),
                chat.calls()
            ));
        }
    }
    println!("PASS WebSocket empty and whitespace ASR versus pure silence");
    Ok(())
}

pub(crate) fn level_utterance(ws: &mut Socket, n: u64) -> Result<(Value, Value), String> {
    send(ws, Message::binary(pcm(640)))?;
    send(ws, Message::binary(vec![0; 32 * 960]))?;
    Ok((event(ws, "speech_start", n)?, event(ws, "speech_end", n)?))
}

fn recognition_error(v: &Value) -> Result<&str, String> {
    // The reference names both recognition failures, without choosing one
    // for a process that accepted audio and died before sending any response.
    let code = match v["error"]["code"].as_str() {
        Some(code @ ("asr_failed" | "backend_unavailable")) => code,
        _ => return Err("expected a recognition error for utterance 1".into()),
    };
    check_error(v, code, Some(1))?;
    Ok(code)
}

pub fn model_exit(command: &str) -> Check {
    let worker = crate::asr_exit::Worker::start().map_err(|e| format!("child readiness: {e}"))?;
    let port = worker.port;
    let chat = Stub::start(CHAT)?;
    let host = Host::start_with(
        command,
        None,
        &[
            ("OPENVOICE_ASR_URL", &format!("http://127.0.0.1:{port}")),
            ("OPENVOICE_ASR_FAST_URL", "none"),
            ("OPENVOICE_LLM_URL", &chat.url),
            ("OPENVOICE_MT_URL", &chat.url),
        ],
    )?;
    let mut ws = session(&host, "level", json!({"mode":"transcribe"}))?;
    level_utterance(&mut ws, 1)?;
    worker
        .exit_during_request()
        .map_err(|e| format!("child handshake or exit: {e}"))?;
    let failure = event(&mut ws, "error", 1)?;
    let code = recognition_error(&failure)?;

    // Restore service only after the first utterance failed. Keep the host,
    // endpoint and WebSocket unchanged.
    let restored = Stub::bind(ASR, port)?;
    restored.set(Reply::Speech(CLEAN));
    level_utterance(&mut ws, 2)?;
    result(&mut ws, 2, "transcribe", CLEAN, CLEAN, &[])?;
    stop(&mut ws)?;
    done(&mut ws)?;
    if restored.calls() == 0 {
        return Err("restored ASR never received audio".into());
    }
    host.finish(false)?;
    restored.finish()?;
    chat.finish()?;
    println!("PASS ASR process exited during recognition, retryable {code}, next utterance on same socket");
    Ok(())
}

fn level(host: &Host, asr: &Stub) -> Check {
    let mut ws = session(host, "level", json!({"mode":"transcribe"}))?;
    for (i, (reply, error)) in [
        (Reply::Fail, Some("asr_failed")),
        (Reply::Unavailable, Some("backend_unavailable")),
        (Reply::Truncate, Some("backend_unavailable")),
        (Reply::Speech(CLEAN), None),
    ]
    .into_iter()
    .enumerate()
    {
        asr.set(reply);
        let n = i as u64 + 1;
        let (start, end) = level_utterance(&mut ws, n)?;
        let base = 1600 * (n - 1);
        if start["start_ms"] != end["start_ms"]
            || !start["start_ms"]
                .as_u64()
                .is_some_and(|t| t >= base.saturating_sub(320) && t <= base + 96)
            || !end["end_ms"]
                .as_u64()
                .is_some_and(|t| (base + 640..=base + 1600).contains(&t))
        {
            return Err(format!("bad level offsets: {start} {end}"));
        }
        if let Some(code) = error {
            check_error(&event(&mut ws, "error", n)?, code, Some(n))?;
        } else {
            result(&mut ws, n, "transcribe", CLEAN, CLEAN, &[])?;
        }
        if asr.calls() == 0 {
            return Err(format!("no ASR call for utterance {n}"));
        }
    }
    stop(&mut ws)?;
    done(&mut ws)?;
    println!(
        "PASS level silence boundaries, ASR 500, 503, truncated reply and same-session recovery"
    );
    Ok(())
}

fn audio(host: &Host, asr: &Stub) -> Check {
    asr.set(Reply::Speech(CLEAN));
    let opts = json!({"mode":"transcribe"});
    let mut ws = session(host, "silero", opts.clone())?;
    send(&mut ws, Message::binary(vec![0; 32000]))?;
    stop(&mut ws)?;
    done(&mut ws)?;
    let mut ws = session(host, "off", opts.clone())?;
    send(&mut ws, Message::binary(vec![0; 3200]))?;
    stop(&mut ws)?;
    span(&mut ws, 1, 0, 100)?;
    result(&mut ws, 1, "transcribe", "", "", &[])?;
    done(&mut ws)?;
    if asr.calls() != 0 {
        return Err("silence reached ASR".into());
    }

    let mut ws = session(host, "off", opts.clone())?;
    asr.set(Reply::Speech(crate::privacy::LIVE));
    send(&mut ws, Message::binary(pcm(20)))?;
    stop(&mut ws)?;
    span(&mut ws, 1, 0, 20)?;
    let live = crate::privacy::LIVE;
    result(&mut ws, 1, "transcribe", live, live, &[])?;
    done(&mut ws)?;
    if asr.calls() != 1 {
        return Err("missing short press recognition".into());
    }
    asr.set(Reply::Speech(CLEAN));

    let mut ws = connect_ws(host, None)?;
    start(&mut ws, "off", opts, true)?;
    send(&mut ws, Message::binary(pcm(960)))?;
    let a = event(&mut ws, "speech_start", 1)?;
    let p = event(&mut ws, "partial", 1)?;
    if a["start_ms"] != 0 || p["text"] != CLEAN {
        return Err(format!("bad live events: {a} {p}"));
    }
    stop(&mut ws)?;
    let b = event(&mut ws, "speech_end", 1)?;
    if b["start_ms"] != 0 || b["end_ms"] != 960 {
        return Err(format!("bad span: {b}"));
    }
    result(&mut ws, 1, "transcribe", CLEAN, CLEAN, &[])?;
    done(&mut ws)?;
    println!("PASS Silero silence, push-to-talk silence, short press and live partial");
    Ok(())
}

pub fn run(command: &str, speech: Option<&[u8]>) -> Check {
    let asr = Stub::start(ASR)?;
    let chat = Stub::start(CHAT)?;
    let host = Host::start_with(
        command,
        None,
        &[
            ("OPENVOICE_ASR_URL", &asr.url),
            ("OPENVOICE_ASR_FAST_URL", "none"),
            ("OPENVOICE_LLM_URL", &chat.url),
            ("OPENVOICE_MT_URL", &chat.url),
            ("OPENVOICE_MAX_AUDIO_SECONDS", "3"),
        ],
    )?;
    for msg in [
        Message::binary(vec![0; 3]),
        Message::binary(vec![0; 64002]),
        Message::text("{"),
        Message::text(r#"{"type":"cancel"}"#),
    ] {
        let mut ws = session(&host, "off", json!({}))?;
        send(&mut ws, msg)?;
        fatal(&mut ws, "bad_request")?;
    }
    println!("PASS invalid audio and text frames");
    modes(&host, &asr, &chat)?;
    empty_recognition(&host, &asr, &chat)?;
    level(&host, &asr)?;
    audio(&host, &asr)?;
    if let Some(pcm) = speech {
        silero::run(&host, &asr, pcm).map_err(|e| format!("positive Silero: {e}"))?;
    }
    split(&host, &asr)?;
    dictate_errors(&host, &asr)?;
    host.finish(false)?;
    asr.finish()?;
    chat.finish()
}

fn dictate_errors(host: &Host, asr: &Stub) -> Check {
    for (seconds, reply, status, code) in [
        (5, Reply::Speech(CLEAN), 413, "audio_too_long"),
        (1, Reply::Fail, 502, "asr_failed"),
        (1, Reply::Unavailable, 503, "backend_unavailable"),
        (1, Reply::Truncate, 503, "backend_unavailable"),
    ] {
        asr.set(reply);
        let (actual, body) = http::request(
            host.port,
            "POST",
            "/v1/dictate",
            "multipart/form-data; boundary=contract-boundary",
            &http::multipart(&http::wav(seconds), r#"{"mode":"transcribe"}"#),
        )?;
        let error = &body["error"];
        if actual != status
            || error["code"] != code
            || error["retryable"] != (status >= 500)
            || !nonempty(&error["message"])
            || (status >= 500 && asr.calls() == 0)
        {
            return Err(format!(
                "expected dictate {status} {code}, got {actual} {body}"
            ));
        }
    }
    println!("PASS dictate 413, 502 and 503 including truncated ASR reply");
    Ok(())
}

fn split(host: &Host, asr: &Stub) -> Check {
    asr.set(Reply::Speech(CLEAN));
    let mut ws = session(host, "off", json!({"mode":"transcribe"}))?;
    for _ in 0..2 {
        send(&mut ws, Message::binary(pcm(1600)))?;
    }
    stop(&mut ws)?;
    // Capture and recognition may interleave. Each stream must stay ordered.
    let mut events = Vec::new();
    for _ in 0..8 {
        events.push(crate::read_event(&mut ws)?);
    }
    check_split(&events)?;
    done(&mut ws)?;
    println!("PASS push-to-talk split at three seconds with contiguous tail");
    Ok(())
}

fn check_split(events: &[Value]) -> Check {
    let mut starts = 0;
    let mut ends = 0;
    let mut transcripts = 0;
    let mut finals = 0;
    let mut offset = 0;
    for v in events {
        let n = v["utterance"].as_u64().ok_or("missing utterance")?;
        match v["type"].as_str() {
            Some("speech_start")
                if starts == ends && n == starts + 1 && v["start_ms"] == offset =>
            {
                starts = n
            }
            Some("speech_end") if n == ends + 1 && starts == n && v["start_ms"] == offset => {
                offset = v["end_ms"].as_u64().ok_or("missing end_ms")?;
                // Allow the last complete 32 ms window or a sample-exact cut.
                if (n == 1 && !(2968..=3000).contains(&offset)) || (n == 2 && offset != 3200) {
                    return Err(format!("incorrect split: {v}"));
                }
                ends = n;
            }
            Some("transcript")
                if n <= ends
                    && transcripts == finals
                    && n == transcripts + 1
                    && v["raw"] == CLEAN
                    && v["language"] == "en" =>
            {
                transcripts = n
            }
            Some("final")
                if n == transcripts
                    && n == finals + 1
                    && v["result"]["raw"] == CLEAN
                    && v["result"]["text"] == CLEAN =>
            {
                finals = n
            }
            _ => return Err(format!("unexpected split event: {v}")),
        }
    }
    if finals != 2 || starts != 2 {
        return Err("expected two complete utterances".into());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn worker_exit_requires_retryable_utterance_recognition_error() {
        for code in ["asr_failed", "backend_unavailable"] {
            let mut v =
                json!({"utterance":1,"error":{"code":code,"message":"failed","retryable":true}});
            assert_eq!(recognition_error(&v).unwrap(), code);
            v["utterance"] = Value::Null;
            assert!(recognition_error(&v).is_err());
            v["utterance"] = json!(1);
            v["error"]["retryable"] = json!(false);
            assert!(recognition_error(&v).is_err());
            v["error"]["retryable"] = json!(true);
            v["error"]["code"] = json!("internal");
            assert!(recognition_error(&v).is_err());
        }
    }
    #[test]
    fn split_allows_overlap_but_rejects_gaps_and_out_of_order_results() {
        let mut events = vec![
            json!({"type":"speech_start","utterance":1,"start_ms":0}),
            json!({"type":"speech_end","utterance":1,"start_ms":0,"end_ms":3000}),
            json!({"type":"speech_start","utterance":2,"start_ms":3000}),
            json!({"type":"speech_end","utterance":2,"start_ms":3000,"end_ms":3200}),
        ];
        for n in 1..=2 {
            events.push(json!({"type":"transcript","utterance":n,"raw":CLEAN,"language":"en"}));
            events.push(json!({"type":"final","utterance":n,"result":{"text":CLEAN,"raw":CLEAN}}));
        }
        check_split(&events).unwrap();
        events.swap(4, 6);
        assert!(check_split(&events).is_err());
        events.swap(4, 6);
        events[2]["start_ms"] = json!(3001);
        assert!(check_split(&events).is_err());
    }

    #[test]
    fn errors_distinguish_session_from_utterance() {
        let mut v = json!({"error":{"code":"asr_failed","retryable":true,"message":"failed"},"utterance":1});
        check_error(&v, "asr_failed", Some(1)).unwrap();
        assert!(check_error(&v, "asr_failed", None).is_err());
        v["error"]["retryable"] = json!(false);
        assert!(check_error(&v, "asr_failed", Some(1)).is_err());
    }
}
