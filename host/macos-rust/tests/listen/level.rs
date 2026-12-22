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
fn slow_worker_bounds_pending_audio_and_disconnect_cancels() {
    let host = Host::launch(false, true);
    let input = [pcm(8000, 192), pcm(0, 512)].concat();
    for overflow in [false, true] {
        let mut ws = open(&host);
        audio(&mut ws, &input);
        span(&mut ws, 1, 0, 704, "speech_end");
        let mut worker = host.upload(&input);
        for n in 2..=9 {
            audio(&mut ws, &input);
            span(&mut ws, n, (n - 1) * 704, n * 704, "speech_end");
        }
        if overflow {
            audio(&mut ws, &input);
            utterance(&mut ws, "speech_start", 10);
            failure(&mut ws, "rate_limited", false);
        }
        drop(ws);
        assert_eq!(worker.read(&mut [0]).unwrap(), 0);
        assert_eq!(
            host.stub.accept().unwrap_err().kind(),
            ErrorKind::WouldBlock
        );
    }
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

fn saturated_stop(host: &Host) -> (Socket, TcpStream) {
    queue_until_stop(host, start())
}

fn queue_until_stop(host: &Host, mut msg: Value) -> (Socket, TcpStream) {
    let mut ws = host.connect("", &[]);
    msg["vad"]["model"] = json!("level");
    ready(&mut ws, msg);
    audio(&mut ws, &segment(1));
    span(&mut ws, 1, 0, 704, "speech_end");
    let first = host.upload(&segment(1));
    for n in 2..=9 {
        audio(&mut ws, &segment(n));
        span(&mut ws, n, (n - 1) * 704, n * 704, "speech_end");
    }
    audio(&mut ws, &segment(10));
    assert_eq!(utterance(&mut ws, "speech_start", 10)["start_ms"], 6336);
    stop(&mut ws);
    // Stop must acknowledge the tail without waiting for the blocked ASR.
    let end = utterance(&mut ws, "speech_end", 10);
    assert_eq!(end["start_ms"], 6336);
    assert_eq!(end["end_ms"], 6528);
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
    (ws, first)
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
        for n in 2..=10 {
            let stream = host.upload(&segment(n));
            let raw = n.to_string();
            reply(
                stream,
                200,
                &json!({"text":raw,"language":"en"}).to_string(),
            );
            recognized(&mut ws, n, &raw);
        }
        done(&mut ws);
        assert_eq!(
            host.stub.accept().unwrap_err().kind(),
            ErrorKind::WouldBlock
        );
    }
}

#[test]
fn saturated_stop_disconnect_and_invalid_input_release_session() {
    let host = Host::launch(false, true);
    let _held: Vec<_> = (0..3).map(|_| host.ready()).collect();
    for invalid in [false, true] {
        let (mut ws, mut first) = saturated_stop(&host);
        if invalid {
            stop(&mut ws);
            failure(&mut ws, "bad_request", false);
        }
        drop(ws);
        first
            .set_read_timeout(Some(Duration::from_secs(1)))
            .unwrap();
        assert_eq!(first.read(&mut [0]).unwrap(), 0);
        assert_eq!(
            host.stub.accept().unwrap_err().kind(),
            ErrorKind::WouldBlock
        );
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
    for n in 3..=10 {
        let raw = n.to_string();
        reply(
            host.upload(&segment(n)),
            200,
            &json!({"text":raw,"language":"en"}).to_string(),
        );
        recognized(&mut ws, n, &raw);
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
