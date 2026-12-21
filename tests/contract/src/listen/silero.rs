//! Positive VAD through /v1/listen. No detector or worker internals.
use super::{close, send, session, stop, Check, Host, Message, Reply, Stub};
use serde_json::{json, Value};
use sha1::{Digest, Sha1};
use std::io::Read;

const PCM_BYTES: usize = 15_604;
const PCM_SHA1: &str = "eea14a1aa395e7f1dfd0af7daf6b4fd57ed4af19";
const LEAD_MS: u64 = 400;
const TRAIL_MS: u64 = 1200;
const BYTES_PER_MS: usize = 32;
const REPLY: &str = crate::privacy::SILERO;

pub(crate) fn load(path: &str) -> Result<Vec<u8>, String> {
    let mut pcm = Vec::new();
    std::fs::File::open(path)
        .and_then(|file| file.take(PCM_BYTES as u64 + 1).read_to_end(&mut pcm))
        .map_err(|e| format!("read Silero fixture {path}: {e}"))?;
    if pcm.len() != PCM_BYTES || format!("{:x}", Sha1::digest(&pcm)) != PCM_SHA1 {
        return Err("expected the documented hello.pcm length and SHA-1".into());
    }
    Ok(pcm)
}

#[derive(Clone, Copy)]
enum Phase {
    Started(u64),
    Silence,
    Ended,
    Transcribed,
    Finished,
}

// Later speech events can interleave with earlier recognition. Track IDs
// independently and stop only after a natural end overlapping the clip.
#[derive(Default)]
struct Session {
    phases: Vec<Phase>,
    natural_end: bool,
}

impl Session {
    fn observe(&mut self, v: &Value) -> Check {
        use Phase::*;
        let id = v["utterance"]
            .as_u64()
            .filter(|&n| n > 0)
            .ok_or("expected a numbered speech event")?;
        let kind = v["type"].as_str().ok_or("missing event type")?;
        if kind == "speech_start" && id == self.phases.len() as u64 + 1 {
            self.phases.push(Started(
                v["start_ms"]
                    .as_u64()
                    .ok_or("missing speech start offset")?,
            ));
            return Ok(());
        }
        let phase = self
            .phases
            .get_mut((id - 1) as usize)
            .ok_or("event before speech_start")?;
        *phase = match (*phase, kind) {
            (Started(start), "speech_end" | "speech_dropped") => {
                let end = v["end_ms"].as_u64().ok_or("missing speech end offset")?;
                let clip_end = LEAD_MS + (PCM_BYTES as u64).div_ceil(BYTES_PER_MS as u64);
                if v["start_ms"] != start || end <= start || end > clip_end + TRAIL_MS {
                    return Err(format!("invalid {kind} span for utterance {id}"));
                }
                if kind == "speech_dropped" {
                    Finished
                } else if start < clip_end && end > LEAD_MS {
                    self.natural_end = true;
                    Ended
                } else {
                    Silence
                }
            }
            (Silence, "final") if v["result"]["raw"] == "" && v["result"]["text"] == "" => Finished,
            (Ended, "transcript") if v["raw"] == REPLY => Transcribed,
            (Transcribed, "final")
                if v["result"]["mode"] == "transcribe"
                    && v["result"]["raw"] == REPLY
                    && v["result"]["text"] == REPLY =>
            {
                Finished
            }
            _ => return Err(format!("unexpected {kind} or content for utterance {id}")),
        };
        Ok(())
    }

    fn complete(&self) -> Check {
        if !self.natural_end
            || self
                .phases
                .iter()
                .any(|phase| !matches!(phase, Phase::Finished))
        {
            return Err("missing natural speech end or matching transcript and final".into());
        }
        Ok(())
    }
}

pub(super) fn run(host: &Host, asr: &Stub, pcm: &[u8]) -> Check {
    asr.set(Reply::VadSpeech(REPLY));
    let mut ws = session(host, "silero", json!({"mode":"transcribe"}))?;
    send(
        &mut ws,
        Message::binary(vec![0; LEAD_MS as usize * BYTES_PER_MS]),
    )?;
    for frame in pcm.chunks(100 * BYTES_PER_MS) {
        send(&mut ws, Message::binary(frame.to_vec()))?;
    }
    send(
        &mut ws,
        Message::binary(vec![0; TRAIL_MS as usize * BYTES_PER_MS]),
    )?;

    let mut events = Session::default();
    loop {
        let v = crate::read_event(&mut ws)?;
        if v["type"] == "done" {
            break;
        }
        let already_stopped = events.natural_end;
        events.observe(&v)?;
        if !already_stopped && events.natural_end {
            stop(&mut ws)?;
        }
    }
    events.complete()?;
    close(&mut ws, 1000)?;
    println!("PASS Silero speech start and end before stop, transcript and final");
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_interleaved_utterances_and_dropped_blip() {
        let mut s = Session::default();
        for (n, start, end) in [(1, 10, 100), (2, 180, 615), (3, 620, 1360)] {
            s.observe(&json!({"type":"speech_start","utterance":n,"start_ms":start}))
                .unwrap();
            let kind = if n == 1 {
                "speech_dropped"
            } else {
                "speech_end"
            };
            s.observe(&json!({"type":kind,"utterance":n,"start_ms":start,"end_ms":end}))
                .unwrap();
        }
        for n in [2, 3] {
            s.observe(&json!({"type":"transcript","utterance":n,"raw":REPLY}))
                .unwrap();
            s.observe(&json!({"type":"final","utterance":n,"result":{"mode":"transcribe","raw":REPLY,"text":REPLY}})).unwrap();
        }
        s.complete().unwrap();
    }

    #[test]
    fn padding_and_dropped_speech_cannot_pass() {
        let mut s = Session::default();
        for v in [
            json!({"type":"speech_start","utterance":1,"start_ms":10}),
            json!({"type":"speech_end","utterance":1,"start_ms":10,"end_ms":320}),
            json!({"type":"final","utterance":1,"result":{"raw":"","text":""}}),
            json!({"type":"speech_start","utterance":2,"start_ms":480}),
            json!({"type":"speech_dropped","utterance":2,"start_ms":480,"end_ms":600}),
        ] {
            s.observe(&v).unwrap();
        }
        assert!(!s.natural_end);
        assert!(s.complete().is_err());
    }

    #[test]
    fn rejects_missing_or_mismatched_events() {
        let mut s = Session::default();
        s.observe(&json!({"type":"speech_start","utterance":1,"start_ms":240}))
            .unwrap();
        assert!(s.complete().is_err());
        assert!(s
            .observe(&json!({"type":"speech_end","utterance":2,"start_ms":240,"end_ms":1200}))
            .is_err());
        s.observe(&json!({"type":"speech_end","utterance":1,"start_ms":240,"end_ms":1200}))
            .unwrap();
        assert!(s.natural_end);
        assert!(s.complete().is_err());
        assert!(s.observe(&json!({"type":"final","utterance":1})).is_err());
        assert!(s.observe(&json!({"type":"error","utterance":1})).is_err());
    }
}
