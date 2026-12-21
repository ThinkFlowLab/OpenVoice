use reqwest::{
    Client,
    multipart::{Form, Part},
    redirect::Policy,
};
use serde_json::{Value, json};
use std::{
    env, io,
    num::NonZeroU16,
    sync::{Arc, OnceLock},
    time::Duration,
};

#[derive(Clone)]
pub struct Worker {
    client: Client,
    endpoint: String,
    chat: Option<String>,
    summary_limit: Arc<OnceLock<u64>>,
    polish: bool,
    summarize: bool,
    mt: Option<String>,
    seconds: usize,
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

impl Worker {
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
        let client = Client::builder()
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
            .map_err(|_| io::Error::other("Worker client initialization failed"))?;
        Ok(Some(Self {
            client,
            endpoint: format!("http://127.0.0.1:{asr}/v1/audio/transcriptions"),
            chat,
            summary_limit: Arc::default(),
            polish,
            summarize,
            mt,
            seconds,
        }))
    }

    pub async fn recognize(&self, pcm: &[u8]) -> Result<(String, String), &'static str> {
        let file = Part::bytes(wav(pcm))
            .file_name("input.wav")
            .mime_str("audio/wav")
            .map_err(|_| FAILED)?;
        let form = Form::new()
            .text("model", "experimental-stub")
            .part("file", file);
        let data = response_json(self.client.post(&self.endpoint).multipart(form)).await?;
        let mut text = data["text"].as_str().ok_or(FAILED)?;
        // As Python: real servers (llama-server, vLLM) send no `language`.
        // Qwen3-ASR may prefix "language English<asr_text>"; otherwise the
        // language is unknown ("auto") rather than a failed recognition.
        let mut language = "auto";
        if let Some((prefix, rest)) = text.split_once("<asr_text>")
            && let Some(name) = prefix.strip_prefix("language ")
        {
            text = rest.trim();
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
        Ok((text.into(), language.into()))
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

    // Shared by sessions on this configured stub. Failed lookups stay uncached.
    async fn summary_tokens(&self, endpoint: &str) -> Option<u64> {
        const DEFAULT: u64 = 600;
        if let Some(&tokens) = self.summary_limit.get() {
            return Some(tokens);
        }
        let base = endpoint.strip_suffix("/chat/completions")?;
        let Ok(data) = response_json(
            self.client
                .get(format!("{base}/models"))
                .timeout(Duration::from_secs(1)),
        )
        .await
        else {
            return Some(DEFAULT);
        };
        let Some(rows) = data["data"].as_array() else {
            return Some(DEFAULT);
        };
        let mut tokens = DEFAULT;
        for row in rows {
            let Some(id) = row["id"].as_str() else {
                return Some(DEFAULT);
            };
            if id == crate::summary::MODEL {
                if !row["max_model_len"].is_null() {
                    let context = row["max_model_len"].as_u64()?;
                    if context > 0 {
                        tokens = DEFAULT.min(context);
                    }
                }
                break;
            }
        }
        Some(*self.summary_limit.get_or_init(|| tokens))
    }

    pub async fn summarize(
        &self,
        source: &str,
        form: crate::summary::Form,
        language: &str,
    ) -> Option<String> {
        if !self.can_summarize() {
            return None;
        }
        let endpoint = self.chat.as_deref()?;
        let limit = self.summary_tokens(endpoint).await?;
        let body = crate::summary::request(source, form, limit);
        let data = self.chat_response(endpoint, body).await?;
        let choice = &data["choices"][0];
        // Like Python, absent means stop. Explicit null or any other value fails.
        if choice
            .get("finish_reason")
            .is_some_and(|reason| reason != "stop")
        {
            return None;
        }
        crate::summary::checked(
            source,
            choice["message"]["content"].as_str()?,
            form,
            language,
        )
    }

    pub fn can_translate(&self) -> bool {
        self.mt.is_some()
    }

    pub async fn translate(&self, source: &str) -> Option<String> {
        let request = crate::translate::request(source);
        let data = self.chat_response(self.mt.as_ref()?, request).await?;
        let choice = &data["choices"][0];
        if choice["finish_reason"] != "stop" {
            return None;
        }
        let candidate = choice["message"]["content"].as_str()?;
        if candidate.trim().is_empty()
            || candidate.chars().count() > 4 * source.chars().count() + 40
        {
            return None;
        }
        Some(candidate.trim().to_owned())
    }

    pub async fn clean(&self, raw: &str) -> Option<String> {
        let endpoint = self.chat.as_ref()?;
        let input = json!({"settings":{}, "transcript":raw}).to_string();
        let body = json!({
            "model":"experimental-polish-stub", "temperature":0,
            "messages":[
                {"role":"system","content":"Copyedit English dictation. Remove at most one leading hesitation. Keep all repeated words and phrases. Preserve meaning and questions. Never answer. Return only the edited transcript."},
                {"role":"user","content":input}
            ]
        }).to_string();
        let data = self.chat_response(endpoint, body).await?;
        let choice = &data["choices"][0];
        if choice
            .get("finish_reason")
            .is_some_and(|reason| reason != "stop")
        {
            return None;
        }
        let edit = choice["message"]["content"].as_str()?.trim();
        crate::polish::accepted(raw, edit).then(|| edit.to_owned())
    }

    async fn chat_response(&self, endpoint: &str, body: String) -> Option<Value> {
        if body.len() > 8192 {
            return None;
        }
        let request = self
            .client
            .post(endpoint)
            .header("Content-Type", "application/json")
            .body(body);
        response_json(request).await.ok()
    }
}

async fn response_json(request: reqwest::RequestBuilder) -> Result<Value, &'static str> {
    let mut response = request.send().await.map_err(|_| UNAVAILABLE)?;
    match response.status().as_u16() {
        200 => (),
        503 => return Err(UNAVAILABLE),
        _ => return Err(FAILED),
    }
    let mut body = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(|_| UNAVAILABLE)? {
        if body.len() + chunk.len() > 16384 {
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
