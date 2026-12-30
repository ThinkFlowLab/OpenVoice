use super::*;

fn loud(ms: usize) -> Vec<u8> {
    7000i16.to_le_bytes().repeat(16 * ms)
}

fn open(host: &Host, vad: Value) -> Socket {
    let mut ws = host.connect("", &[]);
    let mut msg = start();
    msg["vad"] = vad;
    ready(&mut ws, msg);
    ws
}

fn send(ws: &mut Socket, data: &[u8]) {
    ws.send(Message::binary(data.to_vec())).unwrap();
}

fn speech(ws: &mut Socket, kind: &str, n: u64) -> Value {
    let e = event(ws, kind);
    assert_eq!(e["utterance"], n);
    e
}

fn recognized(ws: &mut Socket, n: u64, raw: &str) {
    assert_eq!(speech(ws, "transcript", n)["raw"], raw);
    assert_eq!(speech(ws, "final", n)["result"]["text"], raw);
}

fn text(raw: &str) -> String {
    json!({"text":raw,"language":"en"}).to_string()
}

fn idle(host: &Host) {
    sleep(Duration::from_millis(200));
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
}

#[test]
fn push_to_talk_partial_by_default_then_final() {
    let host = Host::launch(false, true);
    let mut ws = open(&host, json!({"model":"off"}));
    let audio = loud(960);
    send(&mut ws, &audio);
    assert_eq!(speech(&mut ws, "speech_start", 1)["start_ms"], 0);
    reply(host.upload(&audio), 200, &text("so far"));
    assert_eq!(
        event(&mut ws, "partial"),
        json!({"type":"partial","utterance":1,"text":"so far"})
    );
    stop(&mut ws);
    assert_eq!(speech(&mut ws, "speech_end", 1)["end_ms"], 960);
    reply(host.upload(&audio), 200, &text("so far and done"));
    recognized(&mut ws, 1, "so far and done");
    done(&mut ws);
}

// For mlx_asr.py, which serves a waiting final before queued partials
// (#334): a partial says what it is, a final says nothing, and the worker's
// own times come back in `timings_ms`, never past the round trip.
#[test]
fn partials_say_so_and_the_workers_own_times_are_kept() {
    let host = Host::launch(false, true);
    let mut ws = open(&host, json!({"model":"off"}));
    let audio = loud(960);
    send(&mut ws, &audio);
    speech(&mut ws, "speech_start", 1);
    let path = "/v1/audio/transcriptions";
    let (stream, _, work) = worker_request_work(&host.stub, "POST", path, 99_999);
    assert_eq!(work.as_deref(), Some("partial"));
    reply(stream, 200, &text("so far"));
    speech(&mut ws, "partial", 1);
    stop(&mut ws);
    speech(&mut ws, "speech_end", 1);
    let (stream, _, work) = worker_request_work(&host.stub, "POST", path, 99_999);
    assert_eq!(work, None);
    let times = json!({"asr_queue":3_600_000,"asr_infer":0,"decode":7});
    let answer = json!({"text":"done","language":"en","timings_ms":times,"asr_tokens":2});
    reply(stream, 200, &answer.to_string());
    speech(&mut ws, "transcript", 1);
    let timings = speech(&mut ws, "final", 1)["result"]["timings_ms"].clone();
    assert_eq!(timings["asr_infer"], 0);
    assert!(timings["asr"].is_u64() && timings["decode"] != 7);
    assert!(timings.get("asr_queue").is_none());
    done(&mut ws);
}

#[test]
fn one_partial_at_a_time_after_enough_new_audio_and_misses_are_silent() {
    let host = Host::launch(false, true);
    let mut ws = open(&host, json!({"model":"off","partials":true}));
    send(&mut ws, &loud(400));
    speech(&mut ws, "speech_start", 1);
    idle(&host);
    send(&mut ws, &loud(300));
    let first = host.upload(&loud(700));
    // In flight: more audio starts no second request.
    send(&mut ws, &loud(700));
    idle(&host);
    reply(first, 200, &text(" "));
    sleep(Duration::from_millis(200));
    // 1,400 ms heard, 700 ms of it new since the last partial.
    send(&mut ws, &loud(32));
    reply(host.upload(&loud(1432)), 500, "{}");
    sleep(Duration::from_millis(200));
    stop(&mut ws);
    // Neither the blank nor the failed partial produced an event.
    speech(&mut ws, "speech_end", 1);
    reply(host.upload(&loud(1432)), 200, &text("final"));
    recognized(&mut ws, 1, "final");
    done(&mut ws);
}

#[test]
fn failed_fast_preview_does_not_prevent_accurate_polish() {
    let fast = TcpListener::bind("127.0.0.1:0").unwrap();
    fast.set_nonblocking(true).unwrap();
    let host = Host::configured(|cmd, addr| {
        let url = format!("http://{addr}");
        cmd.arg("--app")
            .env("OPENVOICE_ASR_URL", &url)
            .env("OPENVOICE_LLM_URL", &url)
            .env(
                "OPENVOICE_ASR_FAST_URL",
                format!("http://{}", fast.local_addr().unwrap()),
            );
    });
    for unavailable in [true, false] {
        let mut ws = host.connect("", &[]);
        let mut msg = start();
        msg["vad"]["partials"] = json!(true);
        msg["options"]["mode"] = json!("polish");
        ready(&mut ws, msg);
        let audio = loud(960);
        send(&mut ws, &audio);
        speech(&mut ws, "speech_start", 1);
        let (preview, _) = request(&fast, "/v1/audio/transcriptions", 99_999);
        if unavailable {
            reply(preview, 503, "{}");
        } else {
            drop(preview);
        }
        // A failed preview is silent. The completed utterance still uses the accurate worker.
        ws.get_ref()
            .set_read_timeout(Some(Duration::from_millis(200)))
            .unwrap();
        assert!(
            matches!(ws.read(), Err(tungstenite::Error::Io(e)) if matches!(e.kind(), ErrorKind::TimedOut | ErrorKind::WouldBlock))
        );
        deadlines(ws.get_ref());
        stop(&mut ws);
        speech(&mut ws, "speech_end", 1);
        let raw = "Um, the final item is ready.";
        reply(host.upload(&audio), 200, &text(raw));
        assert_eq!(speech(&mut ws, "transcript", 1)["raw"], raw);
        if unavailable {
            context(&host.stub);
        }
        let (stream, _) = request(&host.stub, "/v1/chat/completions", 1 << 20);
        reply(stream, 200, &completion("The final item is ready.", "stop"));
        let final_event = speech(&mut ws, "final", 1);
        assert_eq!(final_event["result"]["raw"], raw);
        assert_eq!(final_event["result"]["text"], "The final item is ready.");
        assert_eq!(final_event["result"]["warnings"], json!([]));
        done(&mut ws);
        assert_eq!(fast.accept().unwrap_err().kind(), ErrorKind::WouldBlock);
        assert_eq!(
            host.stub.accept().unwrap_err().kind(),
            ErrorKind::WouldBlock
        );
    }
}

#[test]
fn silence_and_disabled_partials_reach_no_worker() {
    let host = Host::launch(false, true);
    let mut ws = open(&host, json!({"model":"off"}));
    send(&mut ws, &vec![0; 32000]);
    speech(&mut ws, "speech_start", 1);
    idle(&host);
    let mut ws = open(&host, json!({"model":"off","partials":false}));
    send(&mut ws, &loud(960));
    speech(&mut ws, "speech_start", 1);
    idle(&host);
}

#[test]
fn ending_an_utterance_cancels_its_partial() {
    let host = Host::launch(false, true);
    let mut ws = open(&host, json!({"model":"level","end_silence_ms":200}));
    let audio = loud(704);
    send(&mut ws, &audio);
    speech(&mut ws, "speech_start", 1);
    let (mut partial, _) = request(&host.stub, "/v1/audio/transcriptions", 99_999);
    send(&mut ws, &vec![0; 192 * 32]);
    assert_eq!(speech(&mut ws, "speech_end", 1)["end_ms"], 896);
    // The host closed the partial's connection at once, well before the
    // three-second worker timeout would.
    partial
        .set_read_timeout(Some(Duration::from_secs(1)))
        .unwrap();
    let closed = partial.read(&mut [0; 1]);
    assert!(
        matches!(closed, Ok(0)) || closed.is_err_and(|e| e.kind() == ErrorKind::ConnectionReset)
    );
    reply(
        host.upload(&[audio, vec![0; 192 * 32]].concat()),
        200,
        &text("whole"),
    );
    recognized(&mut ws, 1, "whole");
    stop(&mut ws);
    done(&mut ws);
}

#[test]
fn next_utterance_partial_arrives_while_the_previous_final_waits() {
    let host = Host::launch(false, true);
    let mut ws = open(&host, json!({"model":"level","end_silence_ms":200}));
    // 10 loud then 10 quiet chunks: utterance 1 ends after 6 quiet ones.
    send(&mut ws, &[loud(320), vec![0; 320 * 32]].concat());
    speech(&mut ws, "speech_start", 1);
    assert_eq!(speech(&mut ws, "speech_end", 1)["end_ms"], 512);
    let first = host.upload(&[loud(320), vec![0; 192 * 32]].concat());
    send(&mut ws, &loud(704));
    assert_eq!(speech(&mut ws, "speech_start", 2)["start_ms"], 512);
    // Pre-roll: the four quiet chunks before onset.
    let utterance = [vec![0; 128 * 32], loud(704)].concat();
    reply(host.upload(&utterance), 200, &text("second so far"));
    assert_eq!(speech(&mut ws, "partial", 2)["text"], "second so far");
    reply(first, 200, &text("first"));
    recognized(&mut ws, 1, "first");
    stop(&mut ws);
    assert_eq!(speech(&mut ws, "speech_end", 2)["end_ms"], 1344);
    reply(host.upload(&utterance), 200, &text("second"));
    recognized(&mut ws, 2, "second");
    done(&mut ws);
}

// As Python: a partial is a transcription without coughs, and a cough alone
// sends none.
#[test]
fn partials_leave_out_coughs() {
    let host = Host::launch(false, true);
    let mut ws = open(&host, json!({"model":"off"}));
    let audio = loud(960);
    send(&mut ws, &audio);
    assert_eq!(speech(&mut ws, "speech_start", 1)["start_ms"], 0);
    reply(host.upload(&audio), 200, &text("Cough. so far"));
    assert_eq!(
        event(&mut ws, "partial"),
        json!({"type":"partial","utterance":1,"text":"So far"})
    );
    let more = loud(700);
    send(&mut ws, &more);
    reply(host.upload(&[audio, more].concat()), 200, &text("Cough."));
    sleep(Duration::from_millis(200));
    stop(&mut ws);
    // No partial for the cough: speech_end comes next.
    speech(&mut ws, "speech_end", 1);
    reply(host.upload(&loud(1660)), 200, &text("so far and done"));
    recognized(&mut ws, 1, "so far and done");
    done(&mut ws);
}
