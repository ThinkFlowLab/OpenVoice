// POST /v1/dictate: one finished recording, processed like one /v1/listen
// utterance by `listen::process`. Only WAV PCM16 16 kHz mono is decoded.
use crate::{
    listen::{self, Failure, Mode, Options, Waiter},
    worker::Worker,
};
use axum::{
    Json,
    body::{Bytes, to_bytes},
    extract::Request,
    http::{StatusCode, header},
    response::{IntoResponse, Response},
};
use serde_json::{Value, json};
use std::{sync::Arc, time::Duration};
use tokio::{sync::Semaphore, time::timeout};

pub(crate) const UPLOAD: Duration = Duration::from_secs(60);

#[derive(Clone)]
pub struct Dictate {
    pub(crate) worker: Option<Worker>,
    pub(crate) slots: Arc<Semaphore>,
}

impl Dictate {
    /// `slots`: shared with the other HTTP requests that run a model, as
    /// Python's one `slot()` for all of them.
    pub fn new(worker: Option<Worker>, slots: Arc<Semaphore>) -> Self {
        Self { worker, slots }
    }

    pub async fn handle(self, req: Request) -> Response {
        let Ok(_permit) = self.slots.try_acquire() else {
            return busy();
        };
        match self.dictate(req).await {
            Ok(result) => Json(result).into_response(),
            Err(response) => response,
        }
    }

    async fn dictate(&self, req: Request) -> Result<Value, Response> {
        let max_pcm = self.worker.as_ref().map_or(0, Worker::seconds) * 32000;
        let (audio, given) = read_form(req, max_pcm, UPLOAD).await?;
        let options =
            listen::options(given.as_ref(), self.worker.as_ref()).map_err(option_error)?;
        let worker = self.worker_for(&options)?;
        let pcm = decode(audio.as_deref(), max_pcm)?;
        processed(worker, pcm, &options).await
    }

    /// The worker, when this host offers the options' mode.
    pub(crate) fn worker_for(&self, options: &Options) -> Result<&Worker, Response> {
        self.worker
            .as_ref()
            .filter(|_| options.mode != Mode::EmptyOnly)
            .ok_or_else(|| {
                fail(
                    StatusCode::BAD_REQUEST,
                    "unsupported_option",
                    "Mode is unavailable on this host.",
                )
            })
    }
}

/// One recording's `DictateResult`, or the response to its failure.
pub(crate) async fn processed(
    worker: &Worker,
    pcm: &[u8],
    options: &Options,
) -> Result<Value, Response> {
    match listen::process(&mut Waiter::Direct, worker, 1, pcm, options).await {
        Ok(Ok(result)) => Ok(result),
        Ok(Err(Failure::Recognition(code))) => {
            let status = if code == "backend_unavailable" {
                StatusCode::SERVICE_UNAVAILABLE
            } else {
                StatusCode::BAD_GATEWAY
            };
            Err(fail(status, code, "Recognition failed."))
        }
        Err(_) => Err(internal()),
    }
}

pub(crate) fn internal() -> Response {
    fail(
        StatusCode::INTERNAL_SERVER_ERROR,
        "internal",
        "Processing failed.",
    )
}

/// All four request slots are taken.
pub(crate) fn busy() -> Response {
    let mut response = fail(
        StatusCode::TOO_MANY_REQUESTS,
        "rate_limited",
        "Too many requests.",
    );
    response
        .headers_mut()
        .insert(header::RETRY_AFTER, header::HeaderValue::from_static("1"));
    response
}

fn too_long() -> Response {
    fail(
        StatusCode::PAYLOAD_TOO_LARGE,
        "audio_too_long",
        "Audio exceeds the length limit.",
    )
}

pub(crate) fn bad(message: &str) -> Response {
    fail(StatusCode::BAD_REQUEST, "bad_request", message)
}

/// Reads a multipart upload of at most `max_pcm` bytes of audio plus 1 MiB
/// for options and framing: the `audio` part and the parsed `options`.
pub(crate) async fn read_form(
    req: Request,
    max_pcm: usize,
    upload: Duration,
) -> Result<(Option<Bytes>, Option<Value>), Response> {
    read_parts(req, max_pcm, upload, split_form).await
}

/// Reads such an upload and gives `split` its body and boundary.
pub(crate) async fn read_parts<T: Send + 'static>(
    req: Request,
    max_pcm: usize,
    upload: Duration,
    split: fn(&Bytes, &str) -> Result<T, Response>,
) -> Result<T, Response> {
    let limit = max_pcm + 44 + (1 << 20) + 4096;
    let boundary = req
        .headers()
        .get(header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .and_then(boundary);
    // Refuse a declared oversize upload before reading it. Other errors
    // wait for the whole body, so the client can read the response.
    let declared = req
        .headers()
        .get(header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok()?.parse::<usize>().ok());
    if declared.is_some_and(|n| n > limit) {
        return Err(too_long());
    }
    let body = match timeout(upload, to_bytes(req.into_body(), limit)).await {
        Err(_) => {
            return Err(fail(
                StatusCode::REQUEST_TIMEOUT,
                "upload_timeout",
                "Upload took too long.",
            ));
        }
        // Over the limit, or a broken upload that cannot be answered anyway.
        Ok(Err(_)) => return Err(too_long()),
        Ok(Ok(body)) => body,
    };
    let boundary = boundary.ok_or_else(|| bad("Expected multipart/form-data."))?;
    // Splitting the form scans the whole body, up to hundreds of MB for a
    // job. The host has one runtime thread, so do it off that thread.
    tokio::task::spawn_blocking(move || split(&body, &boundary))
        .await
        .unwrap_or_else(|_| Err(bad("Malformed multipart body.")))
}

/// The `audio` part and the parsed `options` of a multipart body.
fn split_form(body: &Bytes, boundary: &str) -> Result<(Option<Bytes>, Option<Value>), Response> {
    #[cfg(test)]
    tests::parse_gate(boundary);
    let parts = parts(body, boundary).ok_or_else(|| bad("Malformed multipart body."))?;
    let mut audio = None;
    let mut given = None;
    for (name, content) in parts {
        let slot = match name.as_str() {
            "audio" => &mut audio,
            "options" => &mut given,
            _ => continue,
        };
        if slot.replace(content).is_some() {
            return Err(bad("Repeated form field."));
        }
    }
    let given = given
        .map(|raw| serde_json::from_slice::<Value>(raw).map_err(|_| bad("Options must be JSON.")))
        .transpose()?;
    Ok((audio.map(|a| body.slice_ref(a)), given))
}

/// The PCM of a WAV upload of at most `max_pcm` bytes.
pub(crate) fn decode(audio: Option<&[u8]>, max_pcm: usize) -> Result<&[u8], Response> {
    let audio = audio.ok_or_else(|| bad("Missing audio."))?;
    let pcm = pcm(audio).ok_or_else(|| {
        fail(
            StatusCode::UNSUPPORTED_MEDIA_TYPE,
            "bad_audio",
            "Expected WAV PCM16 16 kHz mono.",
        )
    })?;
    if pcm.len() > max_pcm {
        return Err(too_long());
    }
    Ok(pcm)
}

pub(crate) fn option_error(code: &'static str) -> Response {
    let message = if code == "bad_request" {
        "Invalid options."
    } else {
        "Unsupported option."
    };
    fail(StatusCode::BAD_REQUEST, code, message)
}

pub(crate) fn fail(status: StatusCode, code: &str, message: &str) -> Response {
    let retryable = status.is_server_error()
        || status == StatusCode::REQUEST_TIMEOUT
        || status == StatusCode::TOO_MANY_REQUESTS;
    (
        status,
        Json(json!({"error":{"code":code,"message":message,"retryable":retryable}})),
    )
        .into_response()
}

fn boundary(content_type: &str) -> Option<String> {
    let mut params = content_type.split(';');
    if !params
        .next()?
        .trim()
        .eq_ignore_ascii_case("multipart/form-data")
    {
        return None;
    }
    let value = params.find_map(|p| {
        let (key, value) = p.split_once('=')?;
        key.trim()
            .eq_ignore_ascii_case("boundary")
            .then_some(value.trim())
    })?;
    let value = value
        .strip_prefix('"')
        .and_then(|v| v.strip_suffix('"'))
        .unwrap_or(value);
    (1..=70).contains(&value.len()).then(|| value.to_owned())
}

fn find(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    memchr::memmem::find(haystack, needle)
}

// Form fields as (name, content). Preamble and epilogue are ignored.
pub(crate) fn parts<'a>(body: &'a [u8], boundary: &str) -> Option<Vec<(String, &'a [u8])>> {
    let delimiter = format!("\r\n--{boundary}").into_bytes();
    // The first delimiter may open the body without a preceding CRLF.
    let mut rest = if body.starts_with(&delimiter[2..]) {
        &body[delimiter.len() - 2..]
    } else {
        &body[find(body, &delimiter)? + delimiter.len()..]
    };
    let mut fields = Vec::new();
    loop {
        if rest.starts_with(b"--") {
            return Some(fields);
        }
        rest = rest.strip_prefix(b"\r\n")?;
        let end = find(rest, b"\r\n\r\n")?;
        let headers = std::str::from_utf8(&rest[..end]).ok()?;
        rest = &rest[end + 4..];
        let size = find(rest, &delimiter)?;
        let name = headers.split("\r\n").find_map(|line| {
            let (key, value) = line.split_once(':')?;
            key.trim()
                .eq_ignore_ascii_case("content-disposition")
                .then(|| disposition_name(value))?
        })?;
        fields.push((name, &rest[..size]));
        rest = &rest[size + delimiter.len()..];
    }
}

fn disposition_name(value: &str) -> Option<String> {
    let mut params = value.split(';');
    if !params.next()?.trim().eq_ignore_ascii_case("form-data") {
        return None;
    }
    params.find_map(|p| {
        let (key, value) = p.trim().split_once('=')?;
        let value = value.strip_prefix('"')?.strip_suffix('"')?;
        key.eq_ignore_ascii_case("name").then(|| value.to_owned())
    })
}

// The data chunk of a RIFF WAVE file in PCM16, 16 kHz, mono.
fn pcm(wav: &[u8]) -> Option<&[u8]> {
    let mut rest = wav.strip_prefix(b"RIFF")?.get(4..)?.strip_prefix(b"WAVE")?;
    let mut format_ok = false;
    while rest.len() >= 8 {
        let (id, size) = (
            &rest[..4],
            u32::from_le_bytes(rest[4..8].try_into().ok()?) as usize,
        );
        let content = rest.get(8..8 + size)?;
        match id {
            b"fmt " => {
                // PCM, 1 channel, 16,000 Hz, 32,000 bytes/s, 2-byte frames, 16 bits.
                format_ok = *content.get(..16)?
                    == [1, 0, 1, 0, 0x80, 0x3e, 0, 0, 0, 0x7d, 0, 0, 2, 0, 16, 0];
            }
            b"data" => return (format_ok && size % 2 == 0).then_some(content),
            _ => {}
        }
        rest = rest.get(8 + size + size % 2..)?;
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Mutex, mpsc};

    // A parse with this boundary waits until the test releases it (#316).
    static GATE: Mutex<Option<(&str, mpsc::Receiver<()>)>> = Mutex::new(None);

    pub(super) fn parse_gate(boundary: &str) {
        let mut gate = GATE.lock().unwrap();
        if gate.as_ref().is_some_and(|(b, _)| *b == boundary) {
            let (_, release) = gate.take().unwrap();
            drop(gate);
            release
                .recv_timeout(Duration::from_secs(5))
                .expect("nothing else ran on the runtime thread while the form was parsed");
        }
    }

    // #316, deterministically: the form is split off the runtime thread.
    // The split waits for a task that only the runtime thread can run; split
    // on that thread, it would wait in vain and the test would fail after
    // 5 s, however fast the machine.
    #[test]
    fn a_form_is_parsed_off_the_runtime_thread() {
        const BOUNDARY: &str = "gate-316";
        let (release, gate) = mpsc::channel();
        *GATE.lock().unwrap() = Some((BOUNDARY, gate));
        let body = format!(
            "--{BOUNDARY}\r\nContent-Disposition: form-data; name=\"options\"\r\n\r\n{{}}\r\n--{BOUNDARY}--\r\n"
        );
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let (audio, given) = runtime
            .block_on(async move {
                let req = Request::builder()
                    .header(
                        header::CONTENT_TYPE,
                        format!("multipart/form-data; boundary={BOUNDARY}"),
                    )
                    .body(axum::body::Body::from(body))
                    .unwrap();
                let parse = tokio::spawn(read_form(req, 0, Duration::from_secs(5)));
                // Runs only while the runtime thread is free.
                tokio::spawn(async move { release.send(()).unwrap() });
                parse.await.unwrap()
            })
            .unwrap_or_else(|_| panic!("the form was refused"));
        assert!(audio.is_none());
        assert_eq!(given, Some(serde_json::json!({})));
    }

    fn wav(pcm: &[u8], format: [u8; 16]) -> Vec<u8> {
        let mut out = b"RIFF\0\0\0\0WAVE".to_vec();
        out.extend(b"LIST\x03\0\0\0abc\0");
        out.extend(b"fmt \x10\0\0\0");
        out.extend(format);
        out.extend(b"data");
        out.extend((pcm.len() as u32).to_le_bytes());
        out.extend(pcm);
        out
    }

    const PCM16: [u8; 16] = [1, 0, 1, 0, 0x80, 0x3e, 0, 0, 0, 0x7d, 0, 0, 2, 0, 16, 0];

    #[test]
    fn wav_needs_pcm16_16k_mono_and_skips_padded_chunks() {
        assert_eq!(pcm(&wav(&[1, 2, 3, 4], PCM16)), Some(&[1, 2, 3, 4][..]));
        let mut stereo = PCM16;
        stereo[2] = 2;
        assert_eq!(pcm(&wav(&[1, 2], stereo)), None);
        let mut float = PCM16;
        float[0] = 3;
        assert_eq!(pcm(&wav(&[1, 2], float)), None);
        assert_eq!(pcm(&wav(&[1, 2, 3], PCM16)), None);
        let truncated = wav(&[1, 2, 3, 4], PCM16);
        assert_eq!(pcm(&truncated[..truncated.len() - 1]), None);
        assert_eq!(pcm(b"OggS"), None);
    }

    #[test]
    fn multipart_fields_quoted_boundary_and_framing() {
        let body = b"preamble\r\n--b1\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n\r\n--b\0x\r\n--b1\r\ncontent-disposition: form-data; name=\"options\"\r\n\r\n{}\r\n--b1--\r\n";
        assert_eq!(
            boundary("multipart/form-data; boundary=\"b1\"").as_deref(),
            Some("b1")
        );
        assert_eq!(
            boundary("Multipart/Form-Data;charset=x; BOUNDARY=b1").as_deref(),
            Some("b1")
        );
        assert_eq!(boundary("application/json; boundary=b1"), None);
        assert_eq!(boundary("multipart/form-data"), None);
        let fields = parts(body, "b1").unwrap();
        assert_eq!(fields.len(), 2);
        assert_eq!(
            (fields[0].0.as_str(), fields[0].1),
            ("audio", &b"\r\n--b\0x"[..])
        );
        assert_eq!((fields[1].0.as_str(), fields[1].1), ("options", &b"{}"[..]));
        assert!(parts(&body[..body.len() - 10], "b1").is_none());
        assert!(parts(body, "other").is_none());
        assert!(parts(b"--b1\r\nX: y\r\n\r\nz\r\n--b1--", "b1").is_none());
    }
}
