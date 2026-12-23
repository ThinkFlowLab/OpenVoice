use super::*;

// The integer-only signal from src/listen/silero.rs: noise, with a 250 Hz
// triangle tone in 32 ms chunks 4 to 11 that Silero scores about 0.9.
pub(super) fn signal(chunks: usize) -> Vec<u8> {
    let mut seed = 12345u32;
    (0..chunks * 512)
        .flat_map(|i| {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            let noise = ((seed >> 16) as i32 - 32768) / 16;
            let phase = (i % 64) as i32;
            let tri = if phase < 32 { phase } else { 64 - phase } * 500 - 8000;
            let voiced = (4..12).contains(&(i / 512));
            ((noise + if voiced { tri } else { 0 }) as i16).to_le_bytes()
        })
        .collect()
}

#[test]
fn silero_is_the_default_and_silence_reaches_no_worker() {
    let host = Host::launch(false, true);
    // An explicit model, an omitted model, and (as in Python) an omitted or
    // null `vad` object all mean Silero.
    for case in 0..4 {
        let mut ws = host.connect("", &[]);
        let mut msg = start();
        match case {
            0 => msg["vad"]["model"] = json!("silero"),
            1 => drop(msg["vad"].as_object_mut().unwrap().remove("model")),
            2 => drop(msg.as_object_mut().unwrap().remove("vad")),
            _ => msg["vad"] = Value::Null,
        }
        ready(&mut ws, msg);
        ws.send(Message::binary(vec![0; 32000])).unwrap();
        stop(&mut ws);
        done(&mut ws);
    }
    assert_eq!(
        host.stub.accept().unwrap_err().kind(),
        ErrorKind::WouldBlock
    );
}

#[test]
fn silero_endpoints_a_voiced_span_before_stop() {
    let host = Host::launch(false, true);
    let mut ws = host.connect("", &[]);
    let mut msg = start();
    msg["vad"] = json!({"model":"silero","partials":false,"end_silence_ms":200});
    ready(&mut ws, msg);
    let input = [signal(16), vec![0; 640 * 32]].concat();
    for part in input.chunks(3200) {
        ws.send(Message::binary(part.to_vec())).unwrap();
    }
    let begin = event(&mut ws, "speech_start");
    assert_eq!(
        (&begin["utterance"], &begin["start_ms"]),
        (&json!(1), &json!(0))
    );
    let end = event(&mut ws, "speech_end");
    assert_eq!(
        (&end["utterance"], &end["start_ms"]),
        (&json!(1), &json!(0))
    );
    let end_ms = end["end_ms"].as_u64().unwrap() as usize;
    assert!((12 * 32..input.len() / 32).contains(&end_ms), "{end}");
    reply(
        host.upload(&input[..end_ms * 32]),
        200,
        r#"{"text":"voiced","language":"en"}"#,
    );
    assert_eq!(event(&mut ws, "transcript")["raw"], "voiced");
    assert_eq!(event(&mut ws, "final")["result"]["text"], "voiced");
    stop(&mut ws);
    done(&mut ws);
}
