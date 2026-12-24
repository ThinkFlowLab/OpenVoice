// Speaker labels (Labs): `speakers: true` in a listen session. The host's
// test labeller hears each 32 ms as one voice, by its first sample's sign:
// positive for S1, negative for S2, zero for silence.
use super::*;

pub(super) fn labelled(labs: &str, labeller: &str) -> Host {
    let (labs, labeller) = (labs.to_owned(), labeller.to_owned());
    Host::configured(move |command, addr| {
        command
            .env("OPENVOICE_EXPERIMENTAL_ASR_PORT", addr.port().to_string())
            .env("OPENVOICE_LABS", labs)
            .env("OPENVOICE_EXPERIMENTAL_SPEAKERS", labeller);
    })
}

/// `sample` for `ms` milliseconds.
pub(super) fn voice(sample: i16, ms: usize) -> Vec<u8> {
    sample.to_le_bytes().repeat(16 * ms)
}

/// A level-VAD session that asks for labels.
fn open(host: &Host, speakers: bool) -> Socket {
    let mut ws = host.connect("", &[]);
    let mut input = start();
    input["vad"] = json!({"model": "level", "partials": false, "end_silence_ms": 512});
    input["speakers"] = json!(speakers);
    ready(&mut ws, input);
    ws
}

/// One sentence: 0.32 s of quiet, `sample` for a second, then the pause
/// that ends it. Returns its transcript and final.
fn sentence(host: &Host, ws: &mut Socket, sample: i16) -> (Value, Value) {
    let audio = [voice(0, 320), voice(sample, 1024), voice(0, 640)].concat();
    for part in audio.chunks(32000) {
        ws.send(Message::binary(part.to_vec())).unwrap();
    }
    event(ws, "speech_start");
    event(ws, "speech_end");
    let (stream, _) = request(&host.stub, "/v1/audio/transcriptions", 99_999);
    reply(stream, 200, r#"{"text":"Hi there.","language":"en"}"#);
    (event(ws, "transcript"), event(ws, "final"))
}

#[test]
fn speaker_labels_stay_off_without_labs() {
    for labs in ["", "0"] {
        let host = labelled(labs, "fake");
        let listen = &capabilities(&host)["listen"];
        assert_eq!(listen["speakers"], false);
        assert_eq!(listen["speaker_model"], Value::Null);
        let mut ws = host.connect("", &[]);
        let mut input = start();
        input["speakers"] = json!(true);
        ws.send(Message::text(input.to_string())).unwrap();
        failure(&mut ws, "unsupported_option", false);
    }
}

#[test]
fn speakers_must_be_a_boolean() {
    let host = labelled("1", "fake");
    let mut ws = host.connect("", &[]);
    let mut input = start();
    input["speakers"] = json!("yes");
    ws.send(Message::text(input.to_string())).unwrap();
    failure(&mut ws, "bad_request", false);
}

#[test]
fn speaker_labels_need_an_opt_in_per_session() {
    let host = labelled("1", "fake");
    let mut ws = open(&host, false);
    let (transcript, last) = sentence(&host, &mut ws, 7000);
    assert!(transcript.get("speaker").is_none());
    assert!(last.get("speaker").is_none());
    stop(&mut ws);
    done(&mut ws);
}

#[test]
fn listen_labels_speakers_by_time_span() {
    let host = labelled("1", "fake");
    let listen = &capabilities(&host)["listen"];
    assert_eq!(listen["speakers"], true);
    assert_eq!(listen["speaker_model"], "nemotron-3-diarization-q8_0");
    let mut ws = open(&host, true);
    let mut labels = Vec::new();
    for sample in [7000, -7000, 7000] {
        let (transcript, last) = sentence(&host, &mut ws, sample);
        assert_eq!(transcript["speaker"], last["speaker"]);
        assert_eq!(last["result"]["raw"], "Hi there.");
        labels.push(last["speaker"].clone());
    }
    // Each sentence gets its own speaker, not the one before or after.
    assert_eq!(
        labels,
        [
            json!({"id": "S1", "score": 1.0}),
            json!({"id": "S2", "score": 1.0}),
            json!({"id": "S1", "score": 1.0})
        ]
    );
    stop(&mut ws);
    done(&mut ws);
}

#[test]
fn listen_push_to_talk_label_spans_the_whole_press() {
    let host = labelled("1", "fake");
    let mut ws = host.connect("", &[]);
    let mut input = start();
    input["speakers"] = json!(true);
    ready(&mut ws, input);
    // 31 pieces of each voice: all of it is labelled, so nothing waits.
    let audio = [voice(7000, 32 * 31), voice(-7000, 32 * 31)].concat();
    let mut ws = send_audio(ws, &[audio[..31744].to_vec(), audio[31744..].to_vec()]);
    let (stream, _) = request(&host.stub, "/v1/audio/transcriptions", 99_999);
    reply(stream, 200, r#"{"text":"Hi there.","language":"en"}"#);
    event(&mut ws, "transcript");
    // Both people spoke in one press: a tie goes to the first.
    assert_eq!(
        event(&mut ws, "final")["speaker"],
        json!({"id": "S1", "score": 0.5, "also": ["S2"]})
    );
    done(&mut ws);
}

#[test]
fn listen_slow_labeller_still_sends_final() {
    let host = labelled("1", "stuck");
    let mut ws = open(&host, true);
    for _ in 0..2 {
        let began = Instant::now();
        let (transcript, last) = sentence(&host, &mut ws, 7000);
        assert!(transcript.get("speaker").is_none());
        assert!(last.get("speaker").is_none());
        // At most the labeller's wait, 1.5 s, plus a little.
        assert!(
            began.elapsed() < Duration::from_millis(2500),
            "{:?}",
            began.elapsed()
        );
    }
    stop(&mut ws);
    done(&mut ws);
}

/// As Python's ws_fail: a labeller that cannot open is a host error,
/// retryable, and closes the session with 1011.
#[test]
fn a_labeller_that_cannot_open_is_a_host_error() {
    let host = labelled("1", "broken");
    let mut ws = host.connect("", &[]);
    let mut input = start();
    input["speakers"] = json!(true);
    ws.send(Message::text(input.to_string())).unwrap();
    let e = event(&mut ws, "error");
    assert_eq!(e["error"]["code"], "internal");
    assert_eq!(e["error"]["retryable"], true);
    close(&mut ws, 1011);
}

/// More than 30 s of audio waiting for the diarizer stops labelling for
/// the rest of the session; the session itself goes on.
#[test]
fn a_labeller_that_falls_far_behind_stops() {
    let host = labelled("1", "slow");
    let mut ws = open(&host, true);
    let (_, first) = sentence(&host, &mut ws, 7000);
    assert_eq!(first["speaker"]["id"], "S1");
    // 40 s of quiet at once: the test labeller takes 0.2 s for each 2 s.
    for _ in 0..20 {
        ws.send(Message::binary(voice(0, 2000))).unwrap();
    }
    let (transcript, last) = sentence(&host, &mut ws, 7000);
    assert!(transcript.get("speaker").is_none());
    assert!(last.get("speaker").is_none());
    assert_eq!(last["result"]["raw"], "Hi there.");
    stop(&mut ws);
    done(&mut ws);
}
