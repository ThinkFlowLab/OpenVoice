use reqwest::{
    Client,
    multipart::{Form, Part},
    redirect::Policy,
};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    env, io,
    num::NonZeroU16,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

#[derive(Clone)]
pub struct Worker {
    client: Client,
    endpoint: String,
    /// The faster speech model (`speed: "fast"`, and live partials), if any.
    fast: Option<String>,
    chat: Option<String>,
    /// Python's `contexts`: what each model's server reports as its
    /// context (`max_model_len`), once a lookup has worked.
    contexts: Arc<Mutex<HashMap<(String, String), Value>>>,
    polish: bool,
    summarize: bool,
    mt: Option<String>,
    /// The embedding model's endpoint, while notes are on.
    embed: Option<String>,
    seconds: usize,
    models: Arc<Models>,
    /// `--app` only, unless OPENVOICE_WARM_UP=0: when each stage was last
    /// warmed.
    warmed: Option<Arc<Mutex<HashMap<&'static str, Instant>>>>,
    /// Each stage's API key and its server's base URL with a final slash,
    /// longest first, as Python's `Keys`: a request gets the key of the
    /// first base it starts with, and only that one.
    keys: Arc<Vec<(String, String)>>,
}

// Python's warm-up: a model warmed this recently is not warmed again when a
// session opens; at start-up, tries every 5 s for 10 minutes, as the app
// may still be starting the servers.
const WARM_GAP: Duration = Duration::from_secs(30);
const WARM_RETRY: Duration = Duration::from_secs(5);
const WARM_TRIES: usize = 120;

/// The model each request names: the configured ones with `--app`, the
/// runner's stub names otherwise.
#[derive(Clone)]
pub struct Models {
    pub asr: String,
    /// The fast speech model, named only when there is a fast endpoint.
    pub fast: String,
    /// Clean-up.
    pub llm: String,
    /// Summaries: the text model with `--app`, its own stub name otherwise.
    pub summary: String,
    pub mt: String,
    /// Notes' embeddings, while notes are on.
    pub embed: String,
}

impl Models {
    fn stubs() -> Self {
        Self {
            asr: "experimental-stub".into(),
            fast: String::new(),
            llm: "experimental-polish-stub".into(),
            summary: crate::summary::MODEL.into(),
            mt: crate::translate::MODEL.into(),
            embed: String::new(),
        }
    }
}

// The Python host's local defaults (host/router), which the app relies on.
const ASR_URL: &str = "http://127.0.0.1:8100";
const ASR_MODEL: &str = "Qwen/Qwen3-ASR-1.7B";
const LLM_URL: &str = "http://127.0.0.1:8101";
const LLM_MODEL: &str = "mlx-community/Qwen3-4B-Instruct-2507-4bit";
const ASR_FAST_URL: &str = "http://127.0.0.1:8103";
const ASR_FAST_MODEL: &str = "Qwen3-ASR-1.7B-4bit";
const EMBED_URL: &str = "http://127.0.0.1:8106";
const EMBED_MODEL: &str = "Qwen/Qwen3-Embedding-0.6B";
/// An embedding reply's size limit. Python reads any size; 32 passages of
/// a 4,096-wide model are about 3 MB.
const EMBEDDINGS: usize = 64 << 20;
/// A chat request's size limit before the dictionary's terms are added.
const CHAT_BODY: usize = 8192;
/// A model list's size limit (`/v1/health`, and the context lookups).
/// Cloud lists are large: OpenRouter's was 977 KB in December 2026.
const MODEL_LIST: usize = 16 << 20;
/// A recognition's or completion's size limit. Python reads any size. Four
/// hours of Chinese is about 430 KB even with every character escaped as
/// `\uXXXX`, and a cloud reasoning model adds its reasoning to the reply.
const REPLY: usize = 4 << 20;

/// One stage as the Python host reads it (host/router): its server's base
/// URL (without `/v1`), model and API key.
pub struct Route {
    base: String,
    model: String,
    key: Option<String>,
}

impl Route {
    pub fn model(&self) -> &str {
        &self.model
    }
}

/// OPENVOICE_<STAGE>_URL, _MODEL and _KEY, with defaults, as Python reads
/// them: the server the user chose, on this Mac or off it. A key goes only
/// over https, or to a server on this Mac; otherwise startup stops. Errors
/// never echo a setting's value.
fn app_route(stage: &str, url: &str, model: &str, key: Option<&str>) -> io::Result<Route> {
    let var = |suffix: &str| env::var_os(format!("OPENVOICE_{stage}_{suffix}"));
    let text = |suffix: &str| -> io::Result<Option<String>> {
        var(suffix)
            .map(|v| {
                v.into_string()
                    .map_err(|_| io::Error::other(format!("Invalid OPENVOICE_{stage}_{suffix}")))
            })
            .transpose()
    };
    // As Python, a trailing slash is dropped.
    let base = text("URL")?
        .unwrap_or_else(|| url.into())
        .trim_end_matches('/')
        .to_owned();
    let invalid = || io::Error::other(format!("Invalid OPENVOICE_{stage}_URL"));
    let parsed = reqwest::Url::parse(&base).map_err(|_| invalid())?;
    // A base URL only: no credentials, query or fragment, which a request
    // URL built on it would carry somewhere unintended.
    if !matches!(parsed.scheme(), "http" | "https")
        || parsed.host_str().is_none()
        || !parsed.username().is_empty()
        || parsed.password().is_some()
        || parsed.query().is_some()
        || parsed.fragment().is_some()
        || base.chars().any(|c| c.is_whitespace() || c.is_control())
    {
        return Err(invalid());
    }
    let model = match text("MODEL")? {
        None => model.to_owned(),
        Some(name) if !name.trim().is_empty() => name,
        Some(_) => return Err(io::Error::other(format!("Invalid OPENVOICE_{stage}_MODEL"))),
    };
    let key = match text("KEY")? {
        None => key.map(str::to_owned),
        Some(key) => Some(key),
    }
    .filter(|k| !k.is_empty());
    if key
        .as_deref()
        .is_some_and(|k| k.chars().any(|c| c.is_control() || c.is_whitespace()))
    {
        return Err(io::Error::other(format!("Invalid OPENVOICE_{stage}_KEY")));
    }
    if key.is_some() && !local(&base) && parsed.scheme() != "https" {
        return Err(io::Error::other(format!(
            "OPENVOICE_{stage}_URL must use https to send its API key off this device."
        )));
    }
    Ok(Route { base, model, key })
}

const UNAVAILABLE: &str = "backend_unavailable";
const FAILED: &str = "asr_failed";

// Parse the port alone and rebuild the endpoint. Never pass an environment
// URL to a resolver or allow URL normalization to change its authority.
fn port(value: &std::ffi::OsStr, url: bool) -> io::Result<NonZeroU16> {
    let digits = value.to_str().and_then(|s| {
        if url {
            s.strip_prefix("http://127.0.0.1:")
        } else {
            Some(s)
        }
    });
    digits
        .and_then(|s| s.parse::<NonZeroU16>().ok().filter(|n| n.to_string() == s))
        .ok_or_else(|| io::Error::other("Invalid experimental worker port"))
}

fn client(timeout: Duration) -> io::Result<Client> {
    Client::builder()
        .no_proxy()
        .redirect(Policy::none())
        .timeout(timeout)
        // Reuse up to 20 idle connections, as Python's httpx. A new
        // connection per request filled the ephemeral ports with
        // TIME_WAIT at ~2,000 requests/s. Idle ones are dropped after
        // 4 s, before llama-server closes them at 5 s, so a request
        // never goes out on a connection the server is closing.
        .pool_max_idle_per_host(20)
        .pool_idle_timeout(Duration::from_secs(4))
        .build()
        .map_err(|_| io::Error::other("Worker client initialization failed"))
}

impl Worker {
    /// `--app`: the model servers the app starts, read as the Python host
    /// reads them. Speech at 8100, the text model at 8101, and translation
    /// on the text model unless OPENVOICE_MT_URL names another.
    pub fn app(seconds: usize, timeout: Duration) -> io::Result<Self> {
        if [
            "OPENVOICE_EXPERIMENTAL_ASR_PORT",
            "OPENVOICE_EXPERIMENTAL_LLM_PORT",
            "OPENVOICE_EXPERIMENTAL_MT_PORT",
        ]
        .iter()
        .any(|k| env::var_os(k).is_some())
        {
            return Err(io::Error::other(
                "--app takes OPENVOICE_<STAGE>_URL, not experimental ports",
            ));
        }
        let asr = app_route("ASR", ASR_URL, ASR_MODEL, None)?;
        let llm = app_route("LLM", LLM_URL, LLM_MODEL, None)?;
        // Translation defaults to the text model, with its key when it uses
        // the text model's server.
        let same =
            env::var("OPENVOICE_MT_URL").map_or(true, |url| url.trim_end_matches('/') == llm.base);
        let mt = app_route(
            "MT",
            &llm.base,
            &llm.model,
            llm.key.as_deref().filter(|_| same),
        )?;
        // As Python: on by default at 8103; "none" turns it off.
        let fast = if env::var_os("OPENVOICE_ASR_FAST_URL").is_some_and(|v| v == "none") {
            None
        } else {
            Some(app_route("ASR_FAST", ASR_FAST_URL, ASR_FAST_MODEL, None)?)
        };
        let mut keys: Vec<(String, String)> = [Some(&asr), Some(&llm), Some(&mt), fast.as_ref()]
            .into_iter()
            .flatten()
            .filter_map(|r| Some((format!("{}/", r.base), r.key.clone()?)))
            .collect();
        keys.sort_by_key(|(base, _)| std::cmp::Reverse(base.len()));
        let transcriptions = |r: &Route| format!("{}/v1/audio/transcriptions", r.base);
        let chat = |r: &Route| format!("{}/v1/chat/completions", r.base);
        Ok(Self {
            client: client(timeout)?,
            endpoint: transcriptions(&asr),
            fast: fast.as_ref().map(transcriptions),
            chat: Some(chat(&llm)),
            contexts: Arc::default(),
            polish: true,
            summarize: true,
            mt: Some(chat(&mt)),
            embed: None,
            seconds,
            warmed: (env::var_os("OPENVOICE_WARM_UP").is_none_or(|v| v != "0")).then(Arc::default),
            keys: Arc::new(keys),
            models: Arc::new(Models {
                asr: asr.model,
                fast: fast.map(|r| r.model).unwrap_or_default(),
                summary: llm.model.clone(),
                llm: llm.model,
                mt: mt.model,
                embed: String::new(),
            }),
        })
    }

    /// A request to one of the stages' servers, with that server's key.
    fn post(&self, url: &str) -> reqwest::RequestBuilder {
        self.authorized(self.client.post(url), url)
    }

    fn get(&self, url: &str) -> reqwest::RequestBuilder {
        self.authorized(self.client.get(url), url)
    }

    fn authorized(&self, request: reqwest::RequestBuilder, url: &str) -> reqwest::RequestBuilder {
        match self
            .keys
            .iter()
            .find(|(base, _)| url.starts_with(base.as_str()))
        {
            Some((_, key)) => request.bearer_auth(key),
            None => request,
        }
    }

    pub fn models(&self) -> &Models {
        &self.models
    }

    /// Python's `embed` route: OPENVOICE_EMBED_URL, _MODEL and _KEY.
    pub fn embed_route() -> io::Result<Route> {
        app_route("EMBED", EMBED_URL, EMBED_MODEL, None)
    }

    /// Notes are on: embeddings join the stages (health, warm-up).
    pub fn add_embed(&mut self, route: Route) {
        if let Some(key) = &route.key {
            let keys = Arc::make_mut(&mut self.keys);
            keys.push((format!("{}/", route.base), key.clone()));
            keys.sort_by_key(|(base, _)| std::cmp::Reverse(base.len()));
        }
        self.embed = Some(format!("{}/v1/embeddings", route.base));
        Arc::make_mut(&mut self.models).embed = route.model;
    }

    /// Python's `embed(texts)`: the vectors, in the order of the texts. An
    /// error names what Python raises.
    pub async fn embed(&self, texts: &[String]) -> Result<Vec<Vec<f32>>, &'static str> {
        let Some(endpoint) = &self.embed else {
            return Err("KeyError");
        };
        let body = json!({"model": self.models.embed, "input": texts});
        let mut response = self
            .post(endpoint)
            .header("Content-Type", "application/json")
            .body(body.to_string())
            .send()
            .await
            .map_err(|e| {
                if e.is_timeout() {
                    "ReadTimeout"
                } else {
                    "ConnectError"
                }
            })?;
        if !response.status().is_success() {
            return Err("HTTPStatusError");
        }
        let mut bytes = Vec::new();
        loop {
            match response.chunk().await {
                Ok(Some(chunk)) if bytes.len() + chunk.len() <= EMBEDDINGS => {
                    bytes.extend_from_slice(&chunk)
                }
                Ok(Some(_)) => return Err("ValueError"),
                Ok(None) => break,
                Err(_) => return Err("ReadError"),
            }
        }
        let value: Value = serde_json::from_slice(&bytes).map_err(|_| "JSONDecodeError")?;
        let rows = value["data"].as_array().ok_or("TypeError")?;
        let mut indexed = Vec::with_capacity(rows.len());
        for row in rows {
            let index = row.get("index").and_then(Value::as_f64).ok_or("KeyError")?;
            let vector = row
                .get("embedding")
                .and_then(Value::as_array)
                .ok_or("KeyError")?
                .iter()
                .map(|x| x.as_f64().map(|x| x as f32).ok_or("ValueError"))
                .collect::<Result<Vec<f32>, _>>()?;
            indexed.push((index, vector));
        }
        // As Python's sorted: stable.
        indexed.sort_by(|a, b| a.0.total_cmp(&b.0));
        Ok(indexed.into_iter().map(|(_, v)| v).collect())
    }

    pub fn configured(
        bridge: bool,
        polish: bool,
        translate: bool,
        summarize: bool,
        seconds: usize,
        timeout: Duration,
    ) -> io::Result<Option<Self>> {
        let needs_llm = polish || summarize;
        let direct = env::var_os("OPENVOICE_EXPERIMENTAL_ASR_PORT");
        let url = env::var_os("OPENVOICE_ASR_URL");
        let llm = env::var_os("OPENVOICE_LLM_URL");
        let mt = env::var_os("OPENVOICE_MT_URL");
        if ["OPENVOICE_ASR_KEY", "OPENVOICE_LLM_KEY", "OPENVOICE_MT_KEY"]
            .iter()
            .any(|k| env::var_os(k).is_some())
        {
            return Err(io::Error::other("Worker credentials are unsupported"));
        }
        // Keep the old runner alias inert without --contract-mt. With the
        // flag, the MT URL is independently required and validated.
        if (translate && !bridge) || env::var_os("OPENVOICE_EXPERIMENTAL_MT_PORT").is_some() {
            return Err(io::Error::other("Conflicting or disabled MT settings"));
        }
        // Without polish or summary, an LLM URL is accepted only as the
        // runner's shared text stub (equal to the MT URL), and is unused.
        if (needs_llm && !bridge)
            || (!needs_llm && llm.is_some() && llm != mt)
            || (!translate && mt.is_some() && mt != llm)
            || env::var_os("OPENVOICE_EXPERIMENTAL_LLM_PORT").is_some()
        {
            return Err(io::Error::other("Conflicting or disabled LLM settings"));
        }
        let asr = match (bridge, &direct, &url) {
            (_, None, None) if llm.is_none() && mt.is_none() => return Ok(None),
            (false, Some(p), None) => port(p, false)?,
            (true, None, Some(base)) => port(base, true)?,
            _ => return Err(io::Error::other("Conflicting or disabled ASR settings")),
        };
        let chat_url = |base: &std::ffi::OsStr| -> io::Result<String> {
            let p = port(base, true)?;
            if p == asr {
                return Err(io::Error::other("Conflicting worker ports"));
            }
            Ok(format!("http://127.0.0.1:{p}/v1/chat/completions"))
        };
        let chat = match llm {
            Some(base) if needs_llm => Some(chat_url(&base)?),
            None if needs_llm => return Err(io::Error::other("Missing LLM endpoint")),
            _ => None,
        };
        let mt = if translate {
            Some(chat_url(
                mt.as_deref()
                    .ok_or_else(|| io::Error::other("Missing MT endpoint"))?,
            )?)
        } else {
            None
        };
        Ok(Some(Self {
            client: client(timeout)?,
            endpoint: format!("http://127.0.0.1:{asr}/v1/audio/transcriptions"),
            fast: None,
            chat,
            contexts: Arc::default(),
            polish,
            summarize,
            mt,
            embed: None,
            seconds,
            warmed: None,
            keys: Arc::default(),
            models: Arc::new(Models::stubs()),
        }))
    }

    /// Python's `/v1/health`: each stage's server is asked for its models
    /// (`GET /v1/models`, 3 s), and a stage is up when its model is listed.
    /// Speech is what the host cannot do without, so the host is `down`
    /// without it; without the text model only the modes that need it
    /// suffer (`degraded`). Translation is listed only when it is another
    /// model than the text one.
    pub async fn health(&self) -> Value {
        let base = |endpoint: &str| {
            endpoint
                .strip_suffix("/v1/audio/transcriptions")
                .or_else(|| endpoint.strip_suffix("/v1/chat/completions"))
                .or_else(|| endpoint.strip_suffix("/v1/embeddings"))
                .unwrap_or(endpoint)
                .to_owned()
        };
        // Without polish, the text endpoint serves only summaries.
        let text = if self.polish {
            &self.models.llm
        } else {
            &self.models.summary
        };
        let mut stages = vec![("asr", base(&self.endpoint), self.models.asr.as_str())];
        if let Some(chat) = &self.chat {
            stages.push(("llm", base(chat), text));
        }
        if let Some(fast) = &self.fast {
            stages.push(("asr_fast", base(fast), &self.models.fast));
        }
        if let Some(embed) = &self.embed {
            stages.push(("embed", base(embed), &self.models.embed));
        }
        if let Some(mt) = &self.mt
            && (Some(mt), &self.models.mt) != (self.chat.as_ref(), text)
        {
            stages.push(("mt", base(mt), &self.models.mt));
        }
        let probe = |i: usize| {
            let stage = stages.get(i);
            async move {
                let Some((name, url, model)) = stage else {
                    return false;
                };
                let model = model.to_string();
                if self
                    .listed(&format!("{url}/v1/models"))
                    .await
                    .contains(&model)
                {
                    return true;
                }
                // Some cloud servers (OpenRouter) keep speech and
                // embedding models in a list of their own; a server on this
                // Mac lists them all.
                let separate = if name.starts_with("asr") {
                    "/v1/audio/transcriptions/models"
                } else if *name == "embed" {
                    "/v1/embeddings/models"
                } else {
                    return false;
                };
                !local(url)
                    && self
                        .listed(&format!("{url}{separate}"))
                        .await
                        .contains(&model)
            }
        };
        // Concurrently, as Python's gather: one slow server costs 3 s at most.
        let (a, b, c, d, e) = tokio::join!(probe(0), probe(1), probe(2), probe(3), probe(4));
        let found = [a, b, c, d, e];
        let mut backends = serde_json::Map::new();
        // Where each runs: its server's host name, never its path or key.
        for ((name, url, model), ok) in stages.iter().zip(&found) {
            backends.insert(
                (*name).into(),
                json!({"ok":ok,"model":model,"local":local(url),"host":host(url)}),
            );
        }
        let up = |name: &str| backends.get(name).is_none_or(|b| b["ok"] == true);
        let status = if backends["asr"]["ok"] != true {
            "down"
        } else if up("llm") {
            "ok"
        } else {
            "degraded"
        };
        json!({"status":status,"backends":backends})
    }

    /// The model names a server lists, as Python's `listed`: none when it
    /// fails, answers other than 2xx, or sends anything but `data` rows
    /// with an `id`.
    async fn listed(&self, url: &str) -> Vec<String> {
        let request = self.get(url).timeout(Duration::from_secs(3));
        let Ok(mut response) = request.send().await else {
            return Vec::new();
        };
        if !response.status().is_success() {
            return Vec::new();
        }
        // A server can list every model it has (mlx_lm.server: the whole
        // cache), so the limit is larger than a reply's.
        let mut body = Vec::new();
        loop {
            match response.chunk().await {
                Ok(Some(chunk)) if body.len() + chunk.len() <= MODEL_LIST => {
                    body.extend_from_slice(&chunk)
                }
                Ok(None) => break,
                _ => return Vec::new(),
            }
        }
        let Ok(value) = serde_json::from_slice::<Value>(&body) else {
            return Vec::new();
        };
        let Some(rows) = value["data"].as_array() else {
            return Vec::new();
        };
        let mut names = Vec::new();
        for row in rows {
            match row.get("id") {
                Some(Value::String(id)) => names.push(id.clone()),
                Some(_) => (),
                None => return Vec::new(),
            }
        }
        names
    }

    /// A stage's endpoint and model: `asr`, `asr_fast`, `llm` or `mt`.
    fn stage(&self, name: &str) -> Option<(&str, &str)> {
        match name {
            "asr" => Some((&self.endpoint, &self.models.asr)),
            "asr_fast" => Some((self.fast.as_deref()?, &self.models.fast)),
            "llm" => Some((self.chat.as_deref()?, &self.models.llm)),
            "mt" => Some((self.mt.as_deref()?, &self.models.mt)),
            "embed" => Some((self.embed.as_deref()?, &self.models.embed)),
            _ => None,
        }
    }

    /// Translation on a model of its own, not the text one.
    fn separate_mt(&self) -> bool {
        self.mt.is_some() && self.stage("mt") != self.stage("llm")
    }

    /// Python's start-up warm-up: every stage, in the background, retried
    /// while its server is not up yet.
    pub fn warm_all(&self) {
        let mut names = vec!["asr", "asr_fast", "llm", "embed"];
        if self.separate_mt() {
            names.push("mt");
        }
        for name in names {
            self.warm(name, WARM_TRIES);
        }
    }

    /// Python's `warm_for`: when a listen session opens, the models it will
    /// use, while the user starts to speak.
    pub fn warm_session(&self, fast: bool, chat: bool, translate: bool, respond: bool) {
        self.warm(if fast { "asr_fast" } else { "asr" }, 1);
        if translate {
            self.warm(if self.separate_mt() { "mt" } else { "llm" }, 1);
        } else if chat {
            self.warm("llm", 1);
        }
        // Respond looks in the notes, while notes are on.
        if respond {
            self.warm("embed", 1);
        }
    }

    /// One tiny real request, in the background; failures are ignored (a
    /// real request reports them). Only servers on this Mac: a cloud model
    /// has no weights here to page in, and each warm-up would be billed.
    fn warm(&self, name: &'static str, tries: usize) {
        let Some(warmed) = &self.warmed else { return };
        let Some((endpoint, _)) = self.stage(name) else {
            return;
        };
        if !local(endpoint) {
            return;
        }
        {
            let mut warmed = warmed.lock().unwrap();
            if warmed.get(name).is_some_and(|at| at.elapsed() < WARM_GAP) {
                return;
            }
            warmed.insert(name, Instant::now());
        }
        let worker = self.clone();
        tokio::spawn(async move { worker.warm_up(name, tries).await });
    }

    async fn warm_up(&self, name: &str, tries: usize) {
        let Some((endpoint, model)) = self.stage(name) else {
            return;
        };
        for attempt in 1..=tries {
            let request = if name.starts_with("asr") {
                // 1 s of a quiet 4 kHz square wave, as Python's WARM_AUDIO.
                let Ok(file) = Part::bytes(wav(&[0x40, 0x00, 0xc0, 0xff].repeat(8000)))
                    .file_name("warm.wav")
                    .mime_str("audio/wav")
                else {
                    return;
                };
                self.post(endpoint).multipart(
                    Form::new()
                        .text("model", model.to_owned())
                        .part("file", file),
                )
            } else if name == "embed" {
                let body = json!({"model":model,"input":["hi"]});
                self.post(endpoint)
                    .header("Content-Type", "application/json")
                    .body(body.to_string())
            } else {
                let body = json!({"model":model,"messages":[{"role":"user","content":"Hi"}],"max_tokens":1});
                self.post(endpoint)
                    .header("Content-Type", "application/json")
                    .body(body.to_string())
            };
            // An answer, even an error status, ends it; only a server not
            // up yet is tried again.
            if let Ok(response) = request.send().await
                && response.bytes().await.is_ok()
            {
                return;
            }
            if attempt < tries {
                tokio::time::sleep(WARM_RETRY).await;
            }
        }
    }

    pub fn has_fast(&self) -> bool {
        self.fast.is_some()
    }

    /// The speech model a recognition names: the fast one only when asked
    /// for and present.
    pub fn asr_model(&self, fast: bool) -> &str {
        if fast && self.fast.is_some() {
            &self.models.fast
        } else {
            &self.models.asr
        }
    }

    /// `prompt`: the dictionary's terms, which the speech model takes as
    /// context, as from Python. `language`: the requested one, sent unless
    /// "auto", and reported when the server names none.
    pub async fn recognize(
        &self,
        pcm: &[u8],
        fast: bool,
        prompt: Option<&str>,
        requested: &str,
    ) -> Result<(String, String), &'static str> {
        let file = Part::bytes(wav(pcm))
            .file_name("input.wav")
            .mime_str("audio/wav")
            .map_err(|_| FAILED)?;
        let mut form = Form::new().text("model", self.asr_model(fast).to_owned());
        if requested != "auto" {
            form = form.text("language", requested.to_owned());
        }
        if let Some(prompt) = prompt {
            form = form.text("prompt", prompt.to_owned());
        }
        let endpoint = match &self.fast {
            Some(endpoint) if fast => endpoint,
            _ => &self.endpoint,
        };
        let data = response_json(
            self.post(endpoint).multipart(form.part("file", file)),
            REPLY,
        )
        .await?;
        let mut text = data["text"].as_str().ok_or(FAILED)?;
        // As Python: real servers (llama-server, vLLM) send no `language`.
        // Qwen3-ASR may prefix "language English<asr_text>"; otherwise the
        // language is unknown ("auto") rather than a failed recognition.
        let mut language = requested;
        if let Some((prefix, rest)) = text.split_once("<asr_text>")
            && let Some(name) = prefix.strip_prefix("language ")
        {
            text = rest.trim_matches(crate::noise::space);
            language = match name.trim() {
                "English" => "en",
                "Chinese" => "zh",
                _ => language,
            };
        }
        // Absent or null: keep the above. A string must be 1–32 bytes; any
        // other type is a malformed reply.
        match data.get("language") {
            None | Some(Value::Null) => (),
            Some(Value::String(given)) if (1..=32).contains(&given.len()) => language = given,
            Some(_) => return Err(FAILED),
        }
        // As Python's str.strip: the transcript without surrounding
        // whitespace, including the ASCII separators U+001C–U+001F.
        Ok((
            text.trim_matches(crate::noise::space).into(),
            language.into(),
        ))
    }
    /// OPENVOICE_MAX_AUDIO_SECONDS: the longest dictation or utterance.
    pub fn seconds(&self) -> usize {
        self.seconds
    }

    pub fn can_polish(&self) -> bool {
        self.polish && self.chat.is_some()
    }

    pub fn can_summarize(&self) -> bool {
        self.summarize && self.chat.is_some()
    }

    /// Python's `room(k, wanted)`: `wanted` output tokens, capped at the
    /// context the model's server reports, which vLLM would otherwise
    /// refuse. A lookup that fails is tried again next time; one that works
    /// is kept, even when it names no context. `None` where Python's `min`
    /// raises (a context given as text, a list or an object): the request
    /// then fails, as Python's does.
    pub(crate) async fn room(&self, endpoint: &str, model: &str, wanted: u64) -> Option<Value> {
        let key = (endpoint.to_owned(), model.to_owned());
        let known = self.contexts.lock().unwrap().get(&key).cloned();
        let context = match known {
            Some(context) => context,
            None => {
                let Some(found) = self.context(endpoint, model).await else {
                    return Some(json!(wanted));
                };
                self.contexts
                    .lock()
                    .unwrap()
                    .entry(key)
                    .or_insert(found)
                    .clone()
            }
        };
        capped(wanted, &context)
    }

    /// Python's lookup: `next((row.get("max_model_len") for row in
    /// r.json()["data"] if row["id"] == model), None)`, whatever the
    /// status. `None` where Python's raises: no JSON, no list of rows, or a
    /// row before the model's that is not an object with an `id`.
    async fn context(&self, endpoint: &str, model: &str) -> Option<Value> {
        let base = endpoint.strip_suffix("/chat/completions")?;
        let mut response = self
            .get(&format!("{base}/models"))
            .timeout(Duration::from_secs(3))
            .send()
            .await
            .ok()?;
        let mut body = Vec::new();
        while let Some(chunk) = response.chunk().await.ok()? {
            if body.len() + chunk.len() > MODEL_LIST {
                return None;
            }
            body.extend_from_slice(&chunk);
        }
        let data: Value = serde_json::from_slice(&body).ok()?;
        for row in data.get("data")?.as_array()? {
            if row.as_object()?.get("id")? == model {
                return Some(row.get("max_model_len").cloned().unwrap_or(Value::Null));
            }
        }
        Some(Value::Null)
    }

    pub async fn summarize(
        &self,
        source: &str,
        form: crate::summary::Form,
        dictionary: &crate::dictionary::Dictionary,
    ) -> Option<String> {
        if !self.can_summarize() {
            return None;
        }
        let endpoint = self.chat.as_deref()?;
        let limit = self.room(endpoint, &self.models.summary, 600).await?;
        let terms = dictionary.terms().collect::<Vec<_>>().join(", ");
        let body = crate::summary::request(source, form, limit, &self.models.summary, &terms);
        let data = self
            .chat_response(endpoint, body, CHAT_BODY + 2 * terms.len())
            .await?;
        let choice = &data["choices"][0];
        // Like Python, absent means stop. Explicit null or any other value fails.
        if choice
            .get("finish_reason")
            .is_some_and(|reason| reason != "stop")
        {
            return None;
        }
        // As Python: the tidied answer, kept only if the guard passes.
        let candidate = crate::summary::tidy(choice["message"]["content"].as_str()?);
        crate::summary::summarized(source, &candidate).then_some(candidate)
    }

    pub fn can_translate(&self) -> bool {
        self.mt.is_some()
    }

    /// `kept`: what replacements wrote, kept as written after the
    /// dictionary's terms, as Python's `[*opts.dictionary, *kept]`.
    /// Whether a clean-up model is configured, which translate mode uses
    /// to resolve a spoken self-correction first.
    pub fn has_chat(&self) -> bool {
        self.chat.is_some()
    }

    /// Python's `translate`: `source` into `target` (a code from
    /// `translate::LANGUAGES`), with the dictionary's terms and `kept`
    /// (what replacements wrote) as Hy-MT2's terminology. `None` when the
    /// model fails or its answer is empty or a runaway.
    pub async fn translate(
        &self,
        source: &str,
        target: &str,
        dictionary: &crate::dictionary::Dictionary,
        kept: &[&str],
    ) -> Option<String> {
        let endpoint = self.mt.as_ref()?;
        let language = crate::translate::name(target)?;
        let terms = dictionary
            .terms()
            .chain(kept.iter().copied())
            .map(|t| format!("{t} translates to {t}"))
            .collect::<Vec<_>>()
            .join("\n");
        // About 2 tokens per source character leaves room for any script.
        let wanted = 2 * source.chars().count() as u64 + 64;
        let body = json!({
            "model": self.models.mt,
            "messages": crate::translate::messages(source, language, &terms),
            "temperature": 0,
            "max_tokens": self.room(endpoint, &self.models.mt, wanted).await?,
        })
        .to_string();
        let data = self
            .chat_response(endpoint, body, CHAT_BODY + 2 * (terms.len() + source.len()))
            .await?;
        let choice = &data["choices"][0];
        // As Python: absent means stop.
        if choice
            .get("finish_reason")
            .is_some_and(|reason| reason != "stop")
        {
            return None;
        }
        let candidate = choice["message"]["content"].as_str()?;
        crate::translate::translated(source, candidate).then(|| candidate.trim().to_owned())
    }

    /// The clean-up model's edit of `raw`, or `None` when it fails or the
    /// guard refuses it, as Python's `clean`.
    pub async fn clean(
        &self,
        raw: &str,
        settings: &str,
        dictionary: &crate::dictionary::Dictionary,
    ) -> Option<String> {
        let endpoint = self.chat.as_ref()?;
        let body = json!({
            "model": self.models.llm,
            "messages": crate::polish::messages(raw, settings),
            "temperature": 0,
        })
        .to_string();
        // The options are at most 1 MiB, so this bounds the request.
        let data = self.chat_response(endpoint, body, 2 << 20).await?;
        let choice = &data["choices"][0];
        if choice
            .get("finish_reason")
            .is_some_and(|reason| reason != "stop")
        {
            return None;
        }
        let candidate = choice["message"]["content"].as_str()?;
        crate::polish::accepted(raw, candidate, dictionary).then(|| candidate.trim().to_owned())
    }

    /// A streamed chat completion on the text model (respond mode): the
    /// response, once the server accepted the request.
    /// `room` for respond's model on the chat endpoint; `wanted` when
    /// there is none, and the request then fails as it is sent.
    pub async fn chat_room(&self, wanted: u64) -> Option<Value> {
        match self.chat.as_deref() {
            Some(endpoint) => self.room(endpoint, &self.models.llm, wanted).await,
            None => Some(json!(wanted)),
        }
    }

    pub async fn chat_stream(&self, body: String) -> Option<reqwest::Response> {
        let endpoint = self.chat.as_ref()?;
        let response = self
            .post(endpoint)
            .header("Content-Type", "application/json")
            .body(body)
            .send()
            .await
            .ok()?;
        response.status().is_success().then_some(response)
    }

    /// `limit`: 8 KiB for the transcript's part, plus room for the terms
    /// (twice their size, for JSON escaping).
    async fn chat_response(&self, endpoint: &str, body: String, limit: usize) -> Option<Value> {
        if body.len() > limit {
            return None;
        }
        let request = self
            .post(endpoint)
            .header("Content-Type", "application/json")
            .body(body);
        response_json(request, REPLY).await.ok()
    }
}

/// Python's `min(wanted, context or wanted)`: a context that is 0, null,
/// false or empty leaves `wanted`; a number or `true` (1) below it is sent
/// as given; text, a list or an object makes Python raise.
fn capped(wanted: u64, context: &Value) -> Option<Value> {
    let below = match context {
        Value::Null | Value::Bool(false) => false,
        Value::Bool(true) => wanted > 1,
        Value::Number(n) => match (n.as_u64(), n.as_i64(), n.as_f64()) {
            (Some(c), ..) => c != 0 && c < wanted,
            (None, Some(_), _) => true,
            (_, _, Some(c)) => c != 0.0 && c < wanted as f64,
            _ => false,
        },
        Value::String(s) if s.is_empty() => false,
        Value::Array(a) if a.is_empty() => false,
        Value::Object(o) if o.is_empty() => false,
        _ => return None,
    };
    Some(if below {
        context.clone()
    } else {
        json!(wanted)
    })
}

async fn response_json(
    request: reqwest::RequestBuilder,
    limit: usize,
) -> Result<Value, &'static str> {
    let mut response = request.send().await.map_err(|_| UNAVAILABLE)?;
    match response.status().as_u16() {
        200 => (),
        503 => return Err(UNAVAILABLE),
        _ => return Err(FAILED),
    }
    let mut body = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(|_| UNAVAILABLE)? {
        if body.len() + chunk.len() > limit {
            return Err(FAILED);
        }
        body.extend_from_slice(&chunk);
    }
    serde_json::from_slice(&body).map_err(|_| FAILED)
}

// PCM16 LE mono, 16 kHz. The session cap keeps both RIFF sizes within u32.
fn wav(pcm: &[u8]) -> Vec<u8> {
    let len = pcm.len() as u32;
    let mut data = Vec::with_capacity(44 + pcm.len());
    data.extend(b"RIFF");
    data.extend((36 + len).to_le_bytes());
    data.extend(b"WAVEfmt ");
    data.extend(16u32.to_le_bytes());
    data.extend(1u16.to_le_bytes());
    data.extend(1u16.to_le_bytes());
    data.extend(16000u32.to_le_bytes());
    data.extend(32000u32.to_le_bytes());
    data.extend(2u16.to_le_bytes());
    data.extend(16u16.to_le_bytes());
    data.extend(b"data");
    data.extend(len.to_le_bytes());
    data.extend(pcm);
    data
}

/// A server's host name, as Python's `Route.host`: lowercase, IPv6
/// without brackets.
fn host(url: &str) -> String {
    reqwest::Url::parse(url)
        .ok()
        .and_then(|u| u.host_str().map(|h| h.trim_matches(['[', ']']).to_owned()))
        .unwrap_or_default()
}

/// On this Mac, as Python's `Route.local`.
fn local(url: &str) -> bool {
    matches!(host(url).as_str(), "127.0.0.1" | "localhost" | "::1")
}

#[cfg(test)]
mod room_tests {
    use super::capped;
    use serde_json::{Value, json};

    /// Python's `min(400, context or 400)` for each kind of JSON value, as
    /// Python 3.12 gives it; `None` where it raises.
    #[test]
    fn the_cap_is_pythons_min() {
        for (context, python) in [
            ("null", Some("400")),
            ("false", Some("400")),
            ("true", Some("true")),
            ("0", Some("400")),
            ("0.0", Some("400")),
            ("-0.0", Some("400")),
            (r#""""#, Some("400")),
            ("[]", Some("400")),
            ("{}", Some("400")),
            ("300", Some("300")),
            ("400", Some("400")),
            ("1000", Some("400")),
            ("-1", Some("-1")),
            ("300.5", Some("300.5")),
            ("1e3", Some("400")),
            (r#""4096""#, None),
            ("[1]", None),
            (r#"{"a":1}"#, None),
        ] {
            let context: Value = serde_json::from_str(context).unwrap();
            let python = python.map(|p| serde_json::from_str::<Value>(p).unwrap());
            assert_eq!(capped(400, &context), python, "{context}");
        }
        assert_eq!(capped(400, &json!(399)), Some(json!(399)));
    }
}
