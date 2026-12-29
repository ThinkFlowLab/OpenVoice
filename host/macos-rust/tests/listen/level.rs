use super::*;

fn open(host: &Host) -> Socket {
    let mut ws = host.connect("", &[]);
    let mut msg = start();
    msg["vad"]["model"] = json!("level");
    ready(&mut ws, msg);
    ws
}

fn pcm(sample: i16, ms: usize) -> Vec<u8> {
    sample.to_le_bytes().repeat(16 * ms)
}

fn audio(ws: &mut Socket, data: &[u8]) {
    for part in data.chunks(64000) {
        ws.send(Message::binary(part.to_vec())).unwrap();
    }
}

fn utterance(ws: &mut Socket, kind: &str, n: u64) -> Value {
    let e = event(ws, kind);
    assert_eq!(e["utterance"], n);
    e
}

fn span(ws: &mut Socket, n: u64, from: u64, to: u64, kind: &str) {
    assert_eq!(utterance(ws, "speech_start", n)["start_ms"], from);
    let e = utterance(ws, kind, n);
    assert_eq!(e["start_ms"], from);
    assert_eq!(e["end_ms"], to);
}

fn recognized(ws: &mut Socket, n: u64, raw: &str) {
    assert_eq!(utterance(ws, "transcript", n)["raw"], raw);
    let r = &utterance(ws, "final", n)["result"];
    assert_eq!(r["raw"], raw);
    assert_eq!(r["text"], raw);
    assert!(r["request_id"].as_str().is_some_and(|s| !s.is_empty()));
}

#[test]
fn drop_then_endpoint_then_flush_during_failed_recognition() {
    let host = Host::launch(false, true);
    let mut ws = open(&host);
    audio(&mut ws, &[pcm(7000, 160), pcm(0, 512)].concat());
    span(&mut ws, 1, 0, 672, "speech_dropped");
    let input = [pcm(80, 320), pcm(-6000, 192), pcm(0, 512)].concat();
    for part in input.chunks(730) {
        audio(&mut ws, part);
    }
    span(&mut ws, 2, 832, 1696, "speech_end");
    let pending = host.upload(&input[160 * 32..]);
    let last = [pcm(8000, 160), pcm(6000, 17), vec![1, 2]].concat();
    audio(&mut ws, &last);
    stop(&mut ws);
    span(&mut ws, 3, 1696, 1873, "speech_end");
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
    reply(pending, 503, "");
    let failure = utterance(&mut ws, "error", 2);
    assert_eq!(failure["error"]["code"], "backend_unavailable");
    assert_eq!(failure["error"]["retryable"], true);
    reply(host.upload(&last), 200, r#"{"text":"","language":"en"}"#);
    recognized(&mut ws, 3, "");
    done(&mut ws);
}

#[test]
fn cleanup_failure_then_recognition_error_do_not_end_listening() {
    let p = Polish::launch();
    let data = [pcm(7000, 192), pcm(0, 512)].concat();
    for (response, code) in [
        (Some((503, "{}")), "backend_unavailable"),
        (Some((200, r#"{"text":["invalid"]}"#)), "asr_failed"),
        (None, "backend_unavailable"),
    ] {
        let mut ws = p.host.connect("", &[]);
        let mut msg = start();
        msg["options"]["mode"] = json!("polish");
        msg["vad"]["model"] = json!("level");
        ready(&mut ws, msg);
        let first = "Um, first item is ready.";
        audio(&mut ws, &data);
        span(&mut ws, 1, 0, 704, "speech_end");
        reply(
            p.host.upload(&data),
            200,
            &json!({"text":first,"language":"en"}).to_string(),
        );
        assert_eq!(utterance(&mut ws, "transcript", 1)["raw"], first);
        reply(p.pending(first), 503, "{}");
        let final_result = utterance(&mut ws, "final", 1);
        assert_eq!(final_result["result"]["raw"], first);
        assert_eq!(final_result["result"]["text"], first);
        assert_eq!(final_result["result"]["warnings"], json!(["polish_failed"]));

        audio(&mut ws, &data);
        span(&mut ws, 2, 704, 1408, "speech_end");
        let worker = p.host.upload(&data);
        if let Some((status, body)) = response {
            reply(worker, status, body);
        } else {
            drop(worker);
        }
        let failed = utterance(&mut ws, "error", 2);
        assert_eq!(failed["error"]["code"], code);
        assert_eq!(failed["error"]["retryable"], true);
        p.no_extra_calls();

        let third = "Um, third item is ready.";
        audio(&mut ws, &data);
        span(&mut ws, 3, 1408, 2112, "speech_end");
        reply(
            p.host.upload(&data),
            200,
            &json!({"text":third,"language":"en"}).to_string(),
        );
        assert_eq!(utterance(&mut ws, "transcript", 3)["raw"], third);
        reply(
            p.pending(third),
            200,
            &completion("Third item is ready.", "stop"),
        );
        let final_result = utterance(&mut ws, "final", 3);
        assert_eq!(final_result["result"]["raw"], third);
        assert_eq!(final_result["result"]["text"], "Third item is ready.");
        assert_eq!(final_result["result"]["warnings"], json!([]));
        stop(&mut ws);
        done(&mut ws);
        p.no_extra_calls();
    }
}

#[test]
fn independent_room_levels_clocks_and_short_stops() {
    let host = Host::launch(false, true);
    let mut room = open(&host);
    let mut fresh = open(&host);
    audio(&mut room, &pcm(400, 1600));
    let signal = pcm(900, 192);
    audio(&mut room, &signal);
    stop(&mut room);
    done(&mut room);
    audio(&mut fresh, &signal);
    assert_eq!(utterance(&mut fresh, "speech_start", 1)["start_ms"], 0);
    stop(&mut fresh);
    assert_eq!(utterance(&mut fresh, "speech_end", 1)["end_ms"], 192);
    reply(
        host.upload(&signal),
        200,
        r#"{"text":"ok","language":"en"}"#,
    );
    recognized(&mut fresh, 1, "ok");
    done(&mut fresh);
    let mut short = open(&host);
    audio(&mut short, &pcm(6000, 96));
    stop(&mut short);
    span(&mut short, 1, 0, 96, "speech_dropped");
    done(&mut short);
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
}

#[test]
fn continuous_speech_at_and_over_advertised_limit() {
    let host = Host::launch(false, true);
    assert_eq!(capabilities(&host)["max_audio_seconds"], 3);
    for ms in [2976, 3000, 3040, 3104, 3200] {
        let mut ws = open(&host);
        let data = [pcm(6000, 2976), pcm(-7000, ms - 2976)].concat();
        audio(&mut ws, &data);
        span(&mut ws, 1, 0, 2976, "speech_end");
        let first = host.upload(&data[..95232]);
        stop(&mut ws);
        if ms >= 3072 {
            span(
                &mut ws,
                2,
                2976,
                ms as u64,
                if ms < 3168 {
                    "speech_dropped"
                } else {
                    "speech_end"
                },
            );
        }
        reply(first, 200, r#"{"text":"first","language":"en"}"#);
        recognized(&mut ws, 1, "first");
        if ms >= 3168 {
            reply(
                host.upload(&data[95232..]),
                200,
                r#"{"text":"tail","language":"en"}"#,
            );
            recognized(&mut ws, 2, "tail");
        }
        done(&mut ws);
        assert_eq!(
            host.stub.accept().unwrap_err().kind(),
            ErrorKind::WouldBlock
        );
    }
}

#[test]
fn invalid_frames_and_unbounded_silence() {
    let host = Host::launch(false, true);
    for len in [0, 3, 64002] {
        let mut ws = open(&host);
        ws.send(Message::binary(vec![0; len])).unwrap();
        failure(&mut ws, "bad_request", false);
    }
    // As Python: no total per session. Silence never reaches the worker.
    let mut ws = open(&host);
    audio(&mut ws, &pcm(0, 60000));
    audio(&mut ws, &pcm(0, 2000));
    stop(&mut ws);
    done(&mut ws);
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
}

#[test]
fn explicit_level_options_and_multiple_boundaries_in_one_message() {
    let host = Host::launch(false, true);
    for vad in [
        json!({"model":"level","partials":false,"end_silence_ms":4001}),
        json!({"model":"level","partials":false,"end_silence_ms":199}),
        json!({"model":"level","partials":false,"floor":0}),
    ] {
        let mut ws = host.connect("", &[]);
        let mut msg = start();
        msg["vad"] = vad;
        ws.send(Message::text(msg.to_string())).unwrap();
        failure(&mut ws, "unsupported_option", false);
    }
    let mut ws = host.connect("", &[]);
    let mut msg = start();
    msg["vad"] = json!({"model":"level","partials":false,"end_silence_ms":200});
    ready(&mut ws, msg);
    let one = [pcm(7000, 192), pcm(0, 192)].concat();
    audio(&mut ws, &one.repeat(2));
    span(&mut ws, 1, 0, 384, "speech_end");
    span(&mut ws, 2, 384, 768, "speech_end");
    for n in 1..=2 {
        reply(host.upload(&one), 200, r#"{"text":"ok","language":"en"}"#);
        recognized(&mut ws, n, "ok");
    }
    stop(&mut ws);
    done(&mut ws);
}

fn segment(n: u64) -> Vec<u8> {
    let mut data = pcm(6000 + n as i16, 192);
    if n < 10 {
        data.extend(pcm(0, 512));
    }
    data
}

// As Python: with four utterances waiting for recognition, the session
// stops reading until recognition catches up. Nothing is dropped and the
// session goes on (backpressure, #318).
fn saturated_stop(host: &Host) -> (Socket, TcpStream) {
    queue_until_stop(host, start())
}

/// Utterance 1 at the worker and 2 to 5 waiting: the session stops reading.
/// The rest of the audio and stop are sent; nothing of it is read yet.
fn queue_until_stop(host: &Host, mut msg: Value) -> (Socket, TcpStream) {
    let mut ws = host.connect("", &[]);
    msg["vad"]["model"] = json!("level");
    ready(&mut ws, msg);
    audio(&mut ws, &segment(1));
    span(&mut ws, 1, 0, 704, "speech_end");
    let first = host.upload(&segment(1));
    for n in 2..=5 {
        audio(&mut ws, &segment(n));
        span(&mut ws, n, (n - 1) * 704, n * 704, "speech_end");
    }
    for n in 6..=10 {
        audio(&mut ws, &segment(n));
    }
    stop(&mut ws);
    quiet(&mut ws);
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
    (ws, first)
}

/// No event: the session reads nothing more for now.
fn quiet(ws: &mut Socket) {
    ws.get_ref()
        .set_read_timeout(Some(Duration::from_millis(300)))
        .unwrap();
    match ws.read() {
        Err(tungstenite::Error::Io(e))
            if matches!(e.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut) => {}
        other => panic!("expected no event: {other:?}"),
    }
    deadlines(ws.get_ref());
}

/// With utterance `n` done, one waits less: the session reads again, and
/// utterance n + 5 starts and ends (the last one at stop).
fn resumed(ws: &mut Socket, n: u64) {
    match n + 5 {
        10 => {
            assert_eq!(utterance(ws, "speech_start", 10)["start_ms"], 6336);
            let end = utterance(ws, "speech_end", 10);
            assert_eq!(
                (&end["start_ms"], &end["end_ms"]),
                (&json!(6336), &json!(6528))
            );
        }
        m if m < 10 => span(ws, m, (m - 1) * 704, m * 704, "speech_end"),
        _ => {}
    }
}

fn answer(host: &Host, n: u64) -> String {
    let raw = n.to_string();
    reply(
        host.upload(&segment(n)),
        200,
        &json!({"text":raw,"language":"en"}).to_string(),
    );
    raw
}

#[test]
fn saturated_stop_drains_in_order() {
    let host = Host::launch(false, true);
    for stall in [false, true] {
        let (mut ws, mut first) = saturated_stop(&host);
        if stall {
            // The worker's three-second deadline must unblock the drain.
            failure(&mut ws, "backend_unavailable", true);
            assert_eq!(first.read(&mut [0]).unwrap(), 0);
        } else {
            reply(first, 200, r#"{"text":"1","language":"en"}"#);
            recognized(&mut ws, 1, "1");
        }
        resumed(&mut ws, 1);
        for n in 2..=10 {
            let raw = answer(&host, n);
            recognized(&mut ws, n, &raw);
            resumed(&mut ws, n);
        }
        done(&mut ws);
        assert_eq!(
            host.stub.accept().unwrap_err().kind(),
            ErrorKind::WouldBlock
        );
    }
}

// While it reads nothing, the session cannot see the client leave. As in
// Python, it goes on with what the client sent before leaving, as reading
// resumes, and stops at the end of it (or at a failed send), releasing its
// place. The work is bounded by the audio already sent.
#[test]
fn saturated_stop_disconnect_releases_session() {
    let host = Host::launch(false, true);
    let _held: Vec<_> = (0..3).map(|_| host.ready()).collect();
    for stall in [false, true] {
        let (ws, first) = saturated_stop(&host);
        drop(ws);
        if stall {
            // The three-second worker deadline ends the request.
            drop(first);
        } else {
            reply(first, 200, r#"{"text":"1","language":"en"}"#);
        }
        let mut uploads = 0;
        loop {
            let end = Instant::now() + Duration::from_secs(5);
            let stream = loop {
                match host.stub.accept() {
                    Ok((stream, _)) => break Some(stream),
                    Err(e) if e.kind() == ErrorKind::WouldBlock && Instant::now() < end => {
                        sleep(Duration::from_millis(20))
                    }
                    _ => break None,
                }
            };
            let Some(stream) = stream else { break };
            uploads += 1;
            stream.set_nonblocking(false).unwrap();
            deadlines(&stream);
            // A request the ending session cancels may leave its
            // connection empty.
            let mut reader = BufReader::new(stream);
            let mut line = String::new();
            if reader.read_line(&mut line).unwrap_or(0) == 0 {
                continue;
            }
            assert_eq!(line, "POST /v1/audio/transcriptions HTTP/1.1\r\n");
            let mut len = 0;
            loop {
                line.clear();
                reader.read_line(&mut line).unwrap();
                if line == "\r\n" {
                    break;
                }
                if let Some(n) = line.to_ascii_lowercase().strip_prefix("content-length: ") {
                    len = n.trim().parse().unwrap();
                }
            }
            let mut body = vec![0; len];
            if reader.read_exact(&mut body).is_ok() {
                reply(reader.into_inner(), 200, r#"{"text":"n","language":"en"}"#);
            }
        }
        assert!(uploads <= 9, "{uploads}");
        let mut next = open(&host);
        stop(&mut next);
        done(&mut next);
    }
}

#[test]
fn long_expansion_during_saturated_stop() {
    let host = Host::launch(false, true);
    let _held: Vec<_> = (0..3).map(|_| host.ready()).collect();
    let mut msg = start();
    msg["options"]["replacements"] = json!([{"say":"x","write":"by the way".repeat(200)}]);
    let (mut ws, first) = queue_until_stop(&host, msg);
    reply(first, 200, r#"{"text":"first","language":"en"}"#);
    recognized(&mut ws, 1, "first");
    resumed(&mut ws, 1);
    let raw = "x ".repeat(17);
    reply(
        host.upload(&segment(2)),
        200,
        &json!({"text":raw,"language":"en"}).to_string(),
    );
    assert_eq!(
        utterance(&mut ws, "transcript", 2),
        json!({"type":"transcript","utterance":2,"raw":raw.trim(),"language":"en"})
    );
    // As Python: the whole expansion, about 34 KiB.
    let text = &utterance(&mut ws, "final", 2)["result"]["text"];
    assert_eq!(text, &json!(vec!["by the way".repeat(200); 17].join(" ")));
    resumed(&mut ws, 2);
    for n in 3..=10 {
        let raw = answer(&host, n);
        recognized(&mut ws, n, &raw);
        resumed(&mut ws, n);
    }
    done(&mut ws);
    // With three permits still held, a new session proves the fourth was released.
    let mut next = shortcuts(&host, json!([]), "x");
    result(&mut next, "x");
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
}
