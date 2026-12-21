// POST /v1/translate and POST /v1/summarize: typed text in, as Python's
// `translate_text` and `summarize_text`. The same model, prompt and checks
// as translate and summarize modes, without audio.
use crate::{dictate::fail, dictionary::Dictionary, summary::Form, translate, worker::Worker};
use axum::{
    Json,
    body::to_bytes,
    extract::Request,
    http::{StatusCode, header},
    response::{IntoResponse, Response},
};
use serde_json::{Map, Value, json};
use std::{
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::Instant,
};
use tokio::sync::Semaphore;

// A request is at most 8,000 characters of text and 500 dictionary entries
// of up to 11 strings of 100 characters each; 4 MiB bounds both with JSON
// escaping.
const BODY: usize = 4 << 20;
const TEXT_CHARS: usize = 8000;

static NEXT: AtomicU64 = AtomicU64::new(1);

#[derive(Clone)]
pub struct Text {
    worker: Option<Worker>,
    slots: Arc<Semaphore>,
}

impl Text {
    pub fn new(worker: Option<Worker>, slots: Arc<Semaphore>) -> Self {
        Self { worker, slots }
    }

    pub async fn translate(self, req: Request) -> Response {
        let started = Instant::now();
        let Ok(_slot) = self.slots.clone().try_acquire_owned() else {
            return busy();
        };
        let fields = match body(
            req,
            &["request_id", "text", "output_language", "dictionary"],
        )
        .await
        {
            Ok(fields) => fields,
            Err(response) => return response,
        };
        let (Some(id), Some(text), Some(target), Some(dictionary)) = (
            request_id(&fields),
            source_text(&fields),
            fields
                .get("output_language")
                .and_then(Value::as_str)
                .filter(|s| tag(s)),
            Dictionary::parse(fields.get("dictionary")),
        ) else {
            return invalid();
        };
        let Some(worker) = self.worker.as_ref().filter(|w| w.can_translate()) else {
            return unsupported("This host has no translation model.");
        };
        if translate::name(target).is_none() {
            return unsupported("Unsupported output_language.");
        }
        let Some(translation) = worker.translate(text, target, &dictionary, &[]).await else {
            return fail(
                StatusCode::BAD_GATEWAY,
                "mt_failed",
                "The translation model returned no usable translation.",
            );
        };
        let ms = started.elapsed().as_millis();
        Json(json!({
            "request_id": id, "source": text, "text": translation, "output_language": target,
            "warnings": [], "timings_ms": {"translate": ms, "total": ms},
            "models": {"mt": worker.models().mt},
        }))
        .into_response()
    }

    pub async fn summarize(self, req: Request) -> Response {
        let started = Instant::now();
        let Ok(_slot) = self.slots.clone().try_acquire_owned() else {
            return busy();
        };
        let fields = match body(req, &["request_id", "text", "form", "dictionary"]).await {
            Ok(fields) => fields,
            Err(response) => return response,
        };
        let form = match fields.get("form") {
            None => Some(("paragraph", Form::Paragraph)),
            Some(Value::String(s)) if s == "paragraph" => Some(("paragraph", Form::Paragraph)),
            Some(Value::String(s)) if s == "bullets" => Some(("bullets", Form::Bullets)),
            Some(_) => None,
        };
        let (Some(id), Some(text), Some((form_name, form)), Some(dictionary)) = (
            request_id(&fields),
            source_text(&fields),
            form,
            Dictionary::parse(fields.get("dictionary")),
        ) else {
            return invalid();
        };
        let Some(worker) = self.worker.as_ref().filter(|w| w.can_summarize()) else {
            return unsupported("This host has no text model for summaries.");
        };
        let mut warnings = Vec::new();
        let mut models = json!({});
        let mut output = text.to_owned();
        if !crate::summary::worth_summarizing(text) {
            warnings.push("summary_not_needed");
        } else {
            models["llm"] = json!(worker.models().summary);
            // The summary checks are per language, as in summarize mode: typed
            // text names none, so it is read from the text.
            let language = crate::context::spoken_language(text).unwrap_or("auto");
            match worker.summarize(text, form, language, &dictionary).await {
                Some(summary) => output = summary,
                // Fail soft, as the spoken mode does: the app can still show the text.
                None => warnings.push("summarize_failed"),
            }
        }
        let ms = started.elapsed().as_millis();
        Json(json!({
            "request_id": id, "source": text, "text": output, "form": form_name,
            "warnings": warnings, "timings_ms": {"summarize": ms, "total": ms}, "models": models,
        }))
        .into_response()
    }
}

/// The request's JSON object, refused as Python's strict models refuse it:
/// anything but an object, or a key not in `allowed`.
async fn body(req: Request, allowed: &[&str]) -> Result<Map<String, Value>, Response> {
    let json = req
        .headers()
        .get(header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .is_none_or(|v| {
            v.split(';')
                .next()
                .is_some_and(|t| t.trim().eq_ignore_ascii_case("application/json"))
        });
    let bytes = to_bytes(req.into_body(), BODY).await.map_err(|_| {
        fail(
            StatusCode::PAYLOAD_TOO_LARGE,
            "bad_request",
            "The request is too large.",
        )
    })?;
    let fields = serde_json::from_slice::<Value>(&bytes)
        .ok()
        .filter(|_| json)
        .and_then(|v| match v {
            Value::Object(fields) => Some(fields),
            _ => None,
        })
        .ok_or_else(invalid)?;
    if fields.keys().any(|k| !allowed.contains(&k.as_str())) {
        return Err(invalid());
    }
    Ok(fields)
}

/// The request's id (at most 64 characters), or a new one when it gives
/// none or an empty one, as Python's `req.request_id or uuid4().hex`.
fn request_id(fields: &Map<String, Value>) -> Option<String> {
    match fields.get("request_id") {
        None => Some(next_id()),
        Some(Value::String(s)) if s.chars().count() <= 64 => {
            Some(if s.is_empty() { next_id() } else { s.clone() })
        }
        Some(_) => None,
    }
}

fn next_id() -> String {
    format!("experimental-{}", NEXT.fetch_add(1, Ordering::Relaxed))
}

/// The text: 1 to 8,000 characters.
fn source_text(fields: &Map<String, Value>) -> Option<&str> {
    fields
        .get("text")?
        .as_str()
        .filter(|s| (1..=TEXT_CHARS).contains(&s.chars().count()))
}

/// Python's language pattern: `^[a-zA-Z]{2,8}(-[a-zA-Z0-9]{1,8})*$`.
fn tag(value: &str) -> bool {
    let mut parts = value.split('-');
    let first = parts.next().unwrap_or_default();
    (2..=8).contains(&first.len())
        && first.chars().all(|c| c.is_ascii_alphabetic())
        && parts.all(|p| (1..=8).contains(&p.len()) && p.chars().all(|c| c.is_ascii_alphanumeric()))
}

fn invalid() -> Response {
    fail(
        StatusCode::BAD_REQUEST,
        "bad_request",
        "Invalid request or options.",
    )
}

fn unsupported(message: &str) -> Response {
    fail(StatusCode::BAD_REQUEST, "unsupported_option", message)
}

fn busy() -> Response {
    let mut response = fail(
        StatusCode::TOO_MANY_REQUESTS,
        "rate_limited",
        "Too many active sessions.",
    );
    response
        .headers_mut()
        .insert(header::RETRY_AFTER, header::HeaderValue::from_static("1"));
    response
}

#[cfg(test)]
mod tests {
    use super::tag;

    #[test]
    fn language_tags_follow_pythons_pattern() {
        for ok in ["en", "zh", "zh-Hans", "pt-BR", "yue", "abcdefgh-1"] {
            assert!(tag(ok), "{ok}");
        }
        for bad in [
            "",
            "e",
            "abcdefghi",
            "en-",
            "en--US",
            "en_US",
            "中文",
            "en-abcdefghi",
        ] {
            assert!(!tag(bad), "{bad}");
        }
    }
}
