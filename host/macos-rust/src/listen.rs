mod segment;
pub(crate) mod silero;
use crate::{
    context::{self, Context, Style},
    dictionary::Dictionary,
    polish,
    replacements::Replacements,
    summary, translate,
    worker::Worker,
};
use axum::{
    extract::ws::{CloseFrame, Message, WebSocket, WebSocketUpgrade},
    response::Response,
};
use segment::{Boundary, Model, Press, Segmenter};
use serde_json::{Value, json};
use std::collections::VecDeque;
use std::{
    pin::Pin,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::{
    sync::Semaphore,
    time::{Instant, timeout, timeout_at},
};

const MAX_PENDING: usize = 8;
// As Python: a session lasts as long as the client keeps sending; only 30 s
// without a frame ends it. Memory stays bounded: one utterance holds at most
// the audio limit, and at most MAX_PENDING wait for recognition.
const IDLE: Duration = Duration::from_secs(30);
const MAX_FRAME: usize = 64000;
// The start message carries the options, a dictionary of up to 500 terms
// included: up to 1 MiB, as /v1/dictate's options. Other controls stay small.
const MAX_START: usize = 1 << 20;
const MAX_CONTROL: usize = 4096;
// About 0.6 s of new utterance audio between live partials, as in Python.
const PARTIAL_BYTES: usize = 19200;
const BAD: &str = "bad_request";
const UNSUPPORTED: &str = "unsupported_option";
const DISCONNECTED: &str = "disconnected";
type Result<T> = std::result::Result<T, &'static str>;

#[derive(Clone)]
pub struct Sessions {
    slots: Arc<Semaphore>,
    worker: Option<Worker>,
}

impl Sessions {
    pub fn new(worker: Option<Worker>) -> Self {
        Self {
            slots: Arc::new(Semaphore::new(4)),
            worker,
        }
    }

    pub fn upgrade(self, ws: WebSocketUpgrade, denied: Option<&'static str>) -> Response {
        ws.max_frame_size(MAX_START)
            .max_message_size(MAX_START)
            .on_upgrade(move |mut socket| async move {
                if let Some(code) = denied {
                    finish(&mut socket, Err(code)).await;
                    return;
                }
                let Ok(_permit) = self.slots.try_acquire() else {
                    finish(&mut socket, Err("rate_limited")).await;
                    return;
                };
                let result = capture(&mut socket, self.worker.as_ref()).await;
                finish(&mut socket, result).await;
            })
    }
}

async fn send(ws: &mut WebSocket, message: Message) -> Result<()> {
    timeout(Duration::from_secs(2), ws.send(message))
        .await
        .map_err(|_| DISCONNECTED)?
        .map_err(|_| DISCONNECTED)
}

async fn event(ws: &mut WebSocket, value: Value) -> Result<()> {
    send(ws, Message::Text(value.to_string().into())).await
}

async fn finish(ws: &mut WebSocket, result: Result<()>) {
    let (value, code) = match result {
        Err(DISCONNECTED) => return,
        Ok(()) => (json!({"type":"done"}), 1000),
        Err(reason) => (
            json!({"type":"error","error":{
                "code":reason,"message":"Listen session rejected.","retryable":reason=="rate_limited"
            }}),
            1008,
        ),
    };
    if event(ws, value).await.is_ok() {
        let _ = send(
            ws,
            Message::Close(Some(CloseFrame {
                code,
                reason: "".into(),
            })),
        )
        .await;
    }
}

async fn receive(ws: &mut WebSocket) -> Result<Message> {
    let until = Instant::now() + IDLE;
    loop {
        // A ready socket can win timeout_at even after the deadline.
        if Instant::now() >= until {
            return Err(BAD);
        }
        if let Some(frame) = frame(timeout_at(until, ws.recv()).await.map_err(|_| BAD)?)? {
            return Ok(frame);
        }
    }
}

/// The next frame other than ping or pong, however long it takes.
async fn next_frame(ws: &mut WebSocket) -> Result<Message> {
    loop {
        if let Some(frame) = frame(ws.recv().await)? {
            return Ok(frame);
        }
    }
}

fn frame(received: Option<std::result::Result<Message, axum::Error>>) -> Result<Option<Message>> {
    match received {
        None | Some(Ok(Message::Close(_))) => Err(DISCONNECTED),
        Some(Err(_)) => Err(BAD),
        Some(Ok(Message::Ping(_) | Message::Pong(_))) => Ok(None),
        Some(Ok(frame)) => Ok(Some(frame)),
    }
}

fn control(frame: Message) -> Result<Value> {
    control_within(frame, MAX_CONTROL)
}

fn control_within(frame: Message, limit: usize) -> Result<Value> {
    let Message::Text(data) = frame else {
        return Err(BAD);
    };
    if data.len() > limit {
        return Err(BAD);
    }
    serde_json::from_str(&data).map_err(|_| BAD)
}

#[derive(PartialEq)]
pub(crate) enum Mode {
    Transcribe,
    Polish,
    /// `target`: a code from `translate::LANGUAGES`.
    Translate {
        clean_up: bool,
        target: &'static str,
    },
    Summarize(summary::Form),
    EmptyOnly,
}

pub(crate) struct Start {
    vad: Option<(Model, usize)>,
    partials: bool,
    options: Options,
}

pub(crate) struct Options {
    pub(crate) id: String,
    pub(crate) mode: Mode,
    replacements: Replacements,
    /// `speed: "fast"`: the fast speech model, which this host must have.
    fast: bool,
    dictionary: Dictionary,
    /// The requested language, "auto" by default.
    language: String,
    /// Polish only: where the text goes picks the style.
    style: Style,
    /// Polish only: the request's style, dictionary and context as Python
    /// sends them to the clean-up model (`settings` in its JSON envelope).
    pub(crate) settings: String,
}

fn start(value: Value, worker: Option<&Worker>) -> Result<Start> {
    if value["type"] != "start"
        || value["audio"] != json!({"encoding":"pcm_s16le","channels":1,"sample_rate":16000})
    {
        return Err(BAD);
    }
    if value.as_object().ok_or(BAD)?.keys().any(|k| {
        !matches!(
            k.as_str(),
            "type" | "audio" | "options" | "vad" | "speakers"
        )
    }) || value.get("speakers").is_some_and(|s| s != false)
    {
        return Err(UNSUPPORTED);
    }
    // Like Python (`msg.get("vad") or {}`), an omitted or null `vad` takes
    // the defaults: Silero, partials on, 512 ms.
    let defaults = serde_json::Map::new();
    let vad = match value.get("vad") {
        None | Some(Value::Null) => &defaults,
        Some(given) => given.as_object().ok_or(BAD)?,
    };
    if vad
        .keys()
        .any(|k| !matches!(k.as_str(), "model" | "partials" | "end_silence_ms"))
    {
        return Err(UNSUPPORTED);
    }
    // Like Python, partials are on unless turned off.
    let partials = match vad.get("partials") {
        None => true,
        Some(flag) => flag.as_bool().ok_or(BAD)?,
    };
    let end_ms = match vad.get("end_silence_ms") {
        None => 512,
        Some(ms) => ms
            .as_u64()
            .filter(|n| (200..=4000).contains(n))
            .ok_or(UNSUPPORTED)? as usize,
    };
    // Like the Python host, an omitted model means Silero.
    let vad = match vad.get("model").map(Value::as_str) {
        None | Some(Some("silero")) => Some((Model::Silero, end_ms)),
        Some(Some("level")) => Some((Model::Level, end_ms)),
        Some(Some("off")) => None,
        _ => return Err(UNSUPPORTED),
    };
    let options = options(value.get("options"), worker)?;
    Ok(Start {
        vad,
        partials,
        options,
    })
}

/// `DictateOptions` this host supports, shared by /v1/listen and /v1/dictate.
pub(crate) fn options(given: Option<&Value>, worker: Option<&Worker>) -> Result<Options> {
    let can_polish = worker.is_some_and(Worker::can_polish);
    static NEXT: AtomicU64 = AtomicU64::new(1);
    let value = given.unwrap_or(&Value::Null);
    let options = given.map(|v| v.as_object().ok_or(BAD)).transpose()?;
    let summarizing = value["mode"] == "summarize";
    let translating = value["mode"] == "translate";
    if options.is_some_and(|opts| {
        opts.keys().any(|k| match k.as_str() {
            "mode" | "request_id" | "replacements" | "speed" | "dictionary" | "language"
            | "history" | "context" => false,
            "form" => !summarizing,
            "output_language" | "clean_up" => !translating,
            _ => true,
        })
    }) {
        return Err(UNSUPPORTED);
    }
    let mode = match value.get("mode") {
        None if can_polish => Mode::Polish,
        None => Mode::EmptyOnly,
        Some(mode) if mode == "polish" && can_polish => Mode::Polish,
        Some(mode) if mode == "transcribe" => Mode::Transcribe,
        _ if summarizing && worker.is_some_and(Worker::can_summarize) => {
            let form = match value.get("form") {
                None => summary::Form::Paragraph,
                Some(v) if v == "paragraph" => summary::Form::Paragraph,
                Some(v) if v == "bullets" => summary::Form::Bullets,
                _ => return Err(BAD),
            };
            Mode::Summarize(form)
        }
        _ if translating && worker.is_some_and(Worker::can_translate) => {
            // As Python: a malformed tag is invalid; a missing, empty or
            // unknown target is a supported option this host lacks.
            let given = match value.get("output_language") {
                None => return Err(UNSUPPORTED),
                Some(tag) => tag.as_str().ok_or(BAD)?,
            };
            if !given.is_empty() && !context::valid_language(given) {
                return Err(BAD);
            }
            let target = translate::LANGUAGES
                .iter()
                .find(|(code, _)| *code == given)
                .map(|(code, _)| *code)
                .ok_or(UNSUPPORTED)?;
            let clean_up = match value.get("clean_up") {
                None => true,
                Some(flag) => flag.as_bool().ok_or(BAD)?,
            };
            Mode::Translate { clean_up, target }
        }
        _ => return Err(UNSUPPORTED),
    };
    let id = match value.get("request_id") {
        Some(id) => id
            .as_str()
            .filter(|s| !s.trim().is_empty() && s.chars().count() <= 64)
            .ok_or(BAD)?
            .to_owned(),
        None => format!("experimental-{}", NEXT.fetch_add(1, Ordering::Relaxed)),
    };
    let entries = value.get("replacements");
    // As Python, replacements apply after transcription, clean-up or a
    // summary, and before translation.
    if entries.is_some()
        && !matches!(
            mode,
            Mode::Transcribe | Mode::Polish | Mode::Translate { .. }
        )
        && !summarizing
    {
        return Err(UNSUPPORTED);
    }
    let replacements = Replacements::parse(entries).ok_or(BAD)?;
    if summarizing && !replacements.supported_for_summary() {
        return Err(UNSUPPORTED);
    }
    let dictionary = Dictionary::parse(value.get("dictionary")).ok_or(BAD)?;
    // As Python: a value outside the two is invalid; "fast" without a fast
    // model is a supported option this host lacks.
    let fast = match value.get("speed") {
        None => false,
        Some(v) if v == "accurate" => false,
        Some(v) if v == "fast" => true,
        _ => return Err(BAD),
    };
    if fast && !worker.is_some_and(Worker::has_fast) {
        return Err(UNSUPPORTED);
    }
    let language = match value.get("language") {
        None => "auto",
        Some(tag) => tag
            .as_str()
            .filter(|t| context::valid_language(t))
            .ok_or(BAD)?,
    };
    let style = Context::parse(value.get("context")).ok_or(BAD)?.style();
    // Python infers a style only for polish; translate's clean-up has none.
    let hinted = if mode == Mode::Polish {
        style
    } else {
        Style::Neutral
    };
    let settings = settings(hinted, value.get("dictionary"), value.get("context"));
    if !context::valid_history(value.get("history")) {
        return Err(BAD);
    }
    Ok(Options {
        id,
        mode,
        replacements,
        fast,
        dictionary,
        language: language.to_owned(),
        style,
        settings,
    })
}

/// Python's `options.model_dump(include={"style", "instructions",
/// "dictionary", "context"}, exclude_unset=True)` as `json.dumps` writes it:
/// fields in the model's order, and only those the request set. The style
/// is there when the context picked casual or formal, as in Python's flow.
/// The values were checked by `options`, so they are strings and lists.
pub(crate) fn settings(
    style: Style,
    dictionary: Option<&Value>,
    context: Option<&Value>,
) -> String {
    fn value(out: &mut String, v: &Value) {
        match v {
            Value::String(s) => polish::py_string(out, s),
            Value::Array(items) => {
                out.push('[');
                for (i, item) in items.iter().enumerate() {
                    if i > 0 {
                        out.push_str(", ");
                    }
                    value(out, item);
                }
                out.push(']');
            }
            Value::Object(fields) => object(out, fields, &["term", "aliases"]),
            other => out.push_str(&other.to_string()),
        }
    }
    fn object(out: &mut String, fields: &serde_json::Map<String, Value>, order: &[&str]) {
        out.push('{');
        let mut first = true;
        for key in order {
            if let Some(v) = fields.get(*key) {
                if !first {
                    out.push_str(", ");
                }
                first = false;
                polish::py_string(out, key);
                out.push_str(": ");
                value(out, v);
            }
        }
        out.push('}');
    }
    let mut out = String::from("{");
    let field = |out: &mut String, key: &str| {
        if out.len() > 1 {
            out.push_str(", ");
        }
        polish::py_string(out, key);
        out.push_str(": ");
    };
    if let Some(hint) = style.hint() {
        field(&mut out, "style");
        polish::py_string(&mut out, hint);
    }
    if let Some(d) = dictionary {
        field(&mut out, "dictionary");
        value(&mut out, d);
    }
    if let Some(Value::Object(c)) = context {
        field(&mut out, "context");
        let order = [
            "app_id",
            "app_name",
            "field_kind",
            "text_before",
            "selected_text",
            "url_host",
        ];
        object(&mut out, c, &order);
    }
    out.push('}');
    out
}

async fn capture(ws: &mut WebSocket, worker: Option<&Worker>) -> Result<()> {
    let seconds = worker.map_or(0, Worker::seconds);
    let config = start(control_within(receive(ws).await?, MAX_START)?, worker)?;
    if config.options.mode == Mode::Transcribe && worker.is_none() {
        return Err(UNSUPPORTED);
    }
    if let Some(worker) = worker {
        let mode = &config.options.mode;
        worker.warm_session(
            config.options.fast,
            matches!(mode, Mode::Polish | Mode::Summarize(_)),
            matches!(mode, Mode::Translate { .. }),
        );
    }
    event(ws, json!({"type":"ready","request_id":config.options.id})).await?;
    let mut session = Session {
        ws,
        stopped: false,
        segmenter: config
            .vad
            .map(|(model, end_ms)| Segmenter::new(model, end_ms, seconds)),
        pending: VecDeque::new(),
        press: Press::new(seconds),
        worker,
        partial: None,
        partial_from: 0,
    };
    loop {
        if let Some((n, pcm)) = session.pending.pop_front() {
            recognize(&mut session, worker.ok_or(UNSUPPORTED)?, n, &pcm, &config).await?;
        } else if session.stopped {
            return Ok(());
        } else {
            session.idle(&config).await?;
        }
    }
}

type Request<'a> = Pin<Box<dyn Future<Output = Option<String>> + Send + 'a>>;

// One live partial at most: a recognition of the open utterance so far.
struct Partial<'a> {
    n: usize,
    request: Request<'a>,
}

// Pends forever without a partial, so a select can always include it.
async fn partial_done(slot: &mut Option<Partial<'_>>) -> (usize, Option<String>) {
    match slot {
        Some(partial) => (partial.n, (&mut partial.request).await),
        None => std::future::pending().await,
    }
}

pub(crate) struct Session<'a> {
    ws: &'a mut WebSocket,
    stopped: bool,
    segmenter: Option<Segmenter>,
    pending: VecDeque<(usize, Vec<u8>)>,
    press: Press,
    worker: Option<&'a Worker>,
    partial: Option<Partial<'a>>,
    // Utterance bytes, pre-roll included, when the last partial started.
    partial_from: usize,
}

impl<'a> Session<'a> {
    // The open utterance and its audio so far, pre-roll included.
    fn open(&self) -> Option<(usize, &[u8])> {
        match &self.segmenter {
            Some(segmenter) => segmenter.open(),
            None => self.press.open(),
        }
    }

    // Python checks after each 32 ms chunk; this checks after each message
    // and sends everything heard so far.
    fn schedule(&mut self, config: &Start) {
        let Some(worker) = self
            .worker
            .filter(|_| config.partials && self.partial.is_none())
        else {
            return;
        };
        let Some((n, audio)) = self.open() else {
            return;
        };
        if audio.len() < self.partial_from + PARTIAL_BYTES {
            return;
        }
        let heard = audio.len();
        // Silence never reaches the worker, as for final recognition.
        let pcm = audio.iter().any(|&b| b != 0).then(|| audio.to_vec());
        self.partial_from = heard;
        if let Some(pcm) = pcm {
            // As Python, partials use the fast model whenever there is one,
            // with the dictionary's terms.
            let prompt = config.options.dictionary.prompt();
            let language = config.options.language.clone();
            self.partial = Some(Partial {
                n,
                request: Box::pin(async move {
                    worker
                        .recognize(&pcm, worker.has_fast(), prompt.as_deref(), &language)
                        .await
                        .ok()
                        .map(|r| r.0)
                }),
            });
        }
    }

    // A missed partial is harmless: the transcript follows.
    async fn deliver(&mut self, n: usize, text: Option<String>, config: &Start) -> Result<()> {
        let Some(text) = text.and_then(|raw| config.options.replacements.apply(&raw)) else {
            return Ok(());
        };
        if text.trim().is_empty() || self.open().map(|open| open.0) != Some(n) {
            return Ok(());
        }
        event(self.ws, json!({"type":"partial","utterance":n,"text":text})).await
    }

    async fn idle(&mut self, config: &Start) -> Result<()> {
        tokio::select! {
            incoming = receive(self.ws) => self.input(incoming?, config).await,
            (n, text) = partial_done(&mut self.partial) => {
                self.partial = None;
                self.deliver(n, text, config).await
            }
        }
    }

    async fn input(&mut self, frame: Message, config: &Start) -> Result<()> {
        self.frame(frame, config).await?;
        self.schedule(config);
        Ok(())
    }

    async fn frame(&mut self, frame: Message, config: &Start) -> Result<()> {
        let events = match frame {
            Message::Binary(bytes) => {
                if bytes.is_empty() || bytes.len() % 2 != 0 || bytes.len() > MAX_FRAME {
                    return Err(BAD);
                }
                if config.options.mode == Mode::EmptyOnly {
                    return Err(UNSUPPORTED);
                }
                match &mut self.segmenter {
                    Some(segmenter) => segmenter.feed(&bytes),
                    None => self.press.feed(&bytes),
                }
            }
            frame => {
                if control(frame)? != json!({"type":"stop"}) {
                    return Err(BAD);
                }
                self.stopped = true;
                match &mut self.segmenter {
                    Some(segmenter) => segmenter.stop(),
                    None => self.press.stop(),
                }
            }
        };
        for boundary in events {
            match boundary {
                Boundary::Start { n, start_ms } => {
                    self.partial = None;
                    self.partial_from = 0;
                    event(
                        self.ws,
                        json!({"type":"speech_start","utterance":n,"start_ms":start_ms}),
                    )
                    .await?;
                }
                Boundary::Finish {
                    n,
                    start_ms,
                    end_ms,
                    pcm,
                } => {
                    // Cancel a partial still running: none may follow speech_end.
                    self.partial = None;
                    let kind = if let Some(audio) = pcm {
                        // Stop can move one active span into the FIFO. No more audio follows.
                        let limit = MAX_PENDING + usize::from(self.stopped);
                        if self.pending.len() >= limit {
                            return Err("rate_limited");
                        }
                        self.pending.push_back((n, audio));
                        "speech_end"
                    } else {
                        "speech_dropped"
                    };
                    event(
                        self.ws,
                        json!({"type":kind,"utterance":n,"start_ms":start_ms,"end_ms":end_ms}),
                    )
                    .await?;
                }
            }
        }
        Ok(())
    }

    // Keep capturing while one request is outstanding. No spawned work
    // survives a disconnect. After stop only transport controls are valid.
    async fn wait<T>(&mut self, config: &Start, request: impl Future<Output = T>) -> Result<T> {
        tokio::pin!(request);
        while !self.stopped {
            tokio::select! {
                incoming = receive(self.ws) => self.input(incoming?,config).await?,
                (n, text) = partial_done(&mut self.partial) => {
                    self.partial = None;
                    self.deliver(n, text, config).await?;
                }
                result = &mut request => return Ok(result),
            }
        }
        // After stop the client has nothing more to send, so silence is no
        // error: the request is bounded by its own worker timeout (up to
        // 60 s). Only a frame other than ping or pong ends the session.
        tokio::select! {
            biased;
            incoming = next_frame(self.ws) => {
                incoming?;
                Err(BAD)
            }
            result = &mut request => Ok(result),
        }
    }
}

// A valid rule can exceed this host's limit for just one utterance.
// Only a failed send should interrupt the queue drain.
async fn expansion_error(ws: &mut WebSocket, n: usize) -> Result<()> {
    event(
        ws,
        json!({"type":"error","utterance":n,"error":{
            "code":UNSUPPORTED,"message":"Replacement output exceeds 32 KiB.","retryable":false
        }}),
    )
    .await
}

/// Where a session's recognition is waited for and its transcript sent.
pub(crate) enum Waiter<'s, 'a> {
    /// A /v1/listen session keeps capturing while requests run.
    Session(&'s mut Session<'a>, &'s Start),
    /// /v1/dictate awaits each request and sends no events.
    Direct,
}

impl Waiter<'_, '_> {
    async fn wait<T>(&mut self, request: impl Future<Output = T>) -> Result<T> {
        match self {
            Self::Session(session, config) => session.wait(config, request).await,
            Self::Direct => Ok(request.await),
        }
    }

    async fn transcript(&mut self, n: usize, raw: &str, language: &str) -> Result<()> {
        match self {
            Self::Session(session, _) => {
                event(
                    session.ws,
                    json!({"type":"transcript","utterance":n,"raw":raw,"language":language}),
                )
                .await
            }
            Self::Direct => Ok(()),
        }
    }
}

/// One utterance's failure, which never ends a session.
pub(crate) enum Failure {
    Recognition(&'static str),
    Expansion,
}

async fn recognize(
    session: &mut Session<'_>,
    worker: &Worker,
    n: usize,
    pcm: &[u8],
    config: &Start,
) -> Result<()> {
    let outcome = process(
        &mut Waiter::Session(session, config),
        worker,
        n,
        pcm,
        &config.options,
    )
    .await?;
    let value = match outcome {
        Ok(result) => json!({"type":"final","utterance":n,"result":result}),
        Err(Failure::Recognition(code)) => json!({"type":"error","utterance":n,
            "error":{"code":code,"message":"Recognition failed.","retryable":true}}),
        Err(Failure::Expansion) => return expansion_error(session.ws, n).await,
    };
    event(session.ws, value).await
}

/// Recognition, then the mode's processing: a `DictateResult`, or one
/// utterance's failure. `Err` only when the session itself must end.
pub(crate) async fn process(
    waiter: &mut Waiter<'_, '_>,
    worker: &Worker,
    n: usize,
    pcm: &[u8],
    options: &Options,
) -> Result<std::result::Result<Value, Failure>> {
    let began = Instant::now();
    let silence = pcm.iter().all(|&b| b == 0);
    let (raw, language) = if silence {
        (String::new(), options.language.clone())
    } else {
        let prompt = options.dictionary.prompt();
        let recognition = worker.recognize(pcm, options.fast, prompt.as_deref(), &options.language);
        match waiter.wait(recognition).await? {
            Ok(pair) => pair,
            Err(code) => return Ok(Err(Failure::Recognition(code))),
        }
    };
    let elapsed = began.elapsed().as_millis();
    let raw = if matches!(options.mode, Mode::Summarize(_)) {
        raw.trim()
    } else {
        raw.as_str()
    };
    // As Python: a recognizer that names no language (vLLM drops
    // Qwen3-ASR's prefix) leaves it to the transcript.
    let mut language = language;
    if !silence && language == "auto" {
        language = context::spoken_language(raw).unwrap_or("auto").to_owned();
    }
    if !silence {
        waiter.transcript(n, raw, &language).await?;
    }
    let mut text = if options.mode == Mode::Transcribe {
        let Some(expanded) = options.replacements.apply(raw) else {
            return Ok(Err(Failure::Expansion));
        };
        expanded
    } else {
        raw.to_owned()
    };
    let mut models = if silence {
        json!({})
    } else {
        json!({"asr":worker.asr_model(options.fast)})
    };
    let mut timings = json!({"asr":elapsed});
    let mut warnings = Vec::new();
    if !silence && language == "auto" {
        warnings.push("language_uncertain");
    }
    let mode = if options.mode == Mode::Polish {
        // Python's flow: the literal style needs no model; otherwise the
        // gate decides, and a failed or refused edit keeps the transcript.
        if raw.is_empty() {
            warnings.push("polish_skipped_empty");
        } else if options.style == Style::Literal {
            text = polish::literal(raw, &options.dictionary);
        } else if !polish::needs_polish(raw, &options.dictionary) {
            warnings.push("polish_not_needed");
        } else {
            let started = Instant::now();
            models["llm"] = json!(worker.models().llm);
            let candidate = waiter
                .wait(worker.clean(raw, &options.settings, &options.dictionary))
                .await?;
            timings["polish"] = json!(started.elapsed().as_millis());
            match candidate {
                Some(edit) => text = edit,
                None => warnings.push("polish_failed"),
            }
        }
        // After clean-up, so the model never sees the expansion.
        let Some(expanded) = options.replacements.apply(&text) else {
            return Ok(Err(Failure::Expansion));
        };
        text = expanded;
        "polish"
    } else if let Mode::Translate { clean_up, target } = options.mode {
        if !raw.is_empty() {
            // Python's flow: the raw transcript is translated, not a cleaned
            // one. Only clear hesitations go first, in English and Chinese
            // ("er" is a German word), and a spoken self-correction is
            // resolved by the guarded clean-up, which may only delete words.
            let started = Instant::now();
            models["mt"] = json!(worker.models().mt);
            let cleanable = clean_up && (language == "en" || language == "zh");
            let mut source = if cleanable {
                summary::unfill(raw)
            } else {
                raw.to_owned()
            };
            if cleanable && polish::corrected(&source) && worker.has_chat() {
                models["llm"] = json!(worker.models().llm);
                let edit = waiter
                    .wait(worker.clean(&source, &options.settings, &options.dictionary))
                    .await?;
                if let Some(edit) = edit {
                    source = edit;
                }
            }
            // The shortcuts next; what they wrote is kept as written, like a
            // dictionary term (an address must not be translated).
            let Some(source) = options.replacements.apply(&source) else {
                return Ok(Err(Failure::Expansion));
            };
            let kept = options.replacements.kept(&source);
            let candidate = waiter
                .wait(worker.translate(&source, target, &options.dictionary, &kept))
                .await?;
            timings["translate"] = json!(started.elapsed().as_millis());
            match candidate {
                Some(output) => text = output,
                None => warnings.push("translate_failed"),
            }
        }
        "translate"
    } else if let Mode::Summarize(form) = options.mode {
        if !raw.is_empty() {
            if let Some(prepared) = summary::prepare(raw, &language) {
                if prepared.noise_removed {
                    // First, as in Python, which removes noise before
                    // judging the language.
                    warnings.insert(0, "noise_removed");
                }
                text = prepared.text;
                if summary::worth_summarizing(&text) {
                    let started = Instant::now();
                    models["llm"] = json!(worker.models().summary);
                    let candidate = waiter
                        .wait(worker.summarize(&text, form, &language, &options.dictionary))
                        .await?;
                    timings["summarize"] = json!(started.elapsed().as_millis());
                    match candidate {
                        Some(output) => text = output,
                        None => warnings.push("summarize_failed"),
                    }
                } else if !text.is_empty() {
                    warnings.push("summary_not_needed");
                }
                let Some(expanded) = options.replacements.apply(&text) else {
                    return Ok(Err(Failure::Expansion));
                };
                text = expanded;
            } else {
                warnings.push("summarize_failed");
            }
        }
        "summarize"
    } else {
        "transcribe"
    };
    timings["total"] = json!(began.elapsed().as_millis());
    Ok(Ok(json!({
        "request_id":options.id,"raw":raw,"text":text,"mode":mode,"language":language,
        "warnings":warnings,"models":models,"timings_ms":timings
    })))
}
