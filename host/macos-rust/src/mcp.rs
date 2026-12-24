// MCP servers as respond-mode tools, as Python's mcp_tools.py: the host is
// an MCP client, and every server's tools are offered to the model.
//
// OPENVOICE_MCP names a JSON file in the common `mcpServers` format (see
// host/mcp.example.json): a server is a `command` (stdio, newline-delimited
// JSON-RPC) or a `url` (streamable HTTP). Optional per server: "confirm":
// "auto" (ask the user unless the tool declares readOnlyHint) or "always",
// and "notes". A server that fails to start is skipped with a warning.
//
// Unlike Python: "python" is not replaced by the host's interpreter (the
// app writes an absolute path), and HTTP servers get no SSE stream of their
// own: each request's answer is read, as JSON or as an SSE body.
use regex::Regex;
use serde_json::{Value, json};
use std::{
    path::Path,
    process::Stdio,
    sync::{Arc, LazyLock},
    time::Duration,
};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    process::{Child, ChildStdin, ChildStdout, Command},
    sync::Mutex,
    time::timeout,
};

/// Tool output fed back to a 4B model; longer results crowd out the conversation.
const RESULT_CHARS: usize = 4000;
const PROTOCOL: &str = "2025-06-18";
const START: Duration = Duration::from_secs(20);
const CALL: Duration = Duration::from_secs(60);
const MAX_MESSAGE: usize = 4 << 20;

struct Pipe {
    _child: Child,
    stdin: ChildStdin,
    stdout: BufReader<ChildStdout>,
    next: u64,
}

struct Http {
    client: reqwest::Client,
    url: String,
    headers: Vec<(String, String)>,
    session: Option<String>,
    next: u64,
}

enum Link {
    Stdio(Pipe),
    Http(Http),
}

type Connection = Arc<Mutex<Link>>;

struct Tool {
    name: String,
    server: String,
    tool: String,
    confirm: bool,
    notes: bool,
    spec: Value,
    link: Connection,
}

#[derive(Default)]
pub struct Mcp {
    tools: Vec<Tool>,
}

impl Link {
    async fn request(&mut self, method: &str, params: Value) -> Result<Value, String> {
        match self {
            Link::Stdio(s) => s.request(method, params).await,
            Link::Http(h) => h.request(method, params).await,
        }
    }

    async fn notify(&mut self, method: &str) -> Result<(), String> {
        let message = json!({"jsonrpc": "2.0", "method": method});
        match self {
            Link::Stdio(s) => s.write(&message).await,
            Link::Http(h) => h.post(&message).await.map(|_| ()),
        }
    }
}

fn answer(message: Value) -> Result<Value, String> {
    if let Some(error) = message.get("error") {
        return Err(format!(
            "error {}",
            error["code"].as_i64().unwrap_or_default()
        ));
    }
    message
        .get("result")
        .cloned()
        .ok_or_else(|| "no result".into())
}

impl Pipe {
    async fn write(&mut self, message: &Value) -> Result<(), String> {
        let mut line = message.to_string();
        line.push('\n');
        self.stdin
            .write_all(line.as_bytes())
            .await
            .map_err(|_| "write failed".to_owned())?;
        self.stdin.flush().await.map_err(|_| "write failed".into())
    }

    async fn request(&mut self, method: &str, params: Value) -> Result<Value, String> {
        self.next += 1;
        let id = self.next;
        self.write(&json!({"jsonrpc": "2.0", "id": id, "method": method, "params": params}))
            .await?;
        loop {
            let mut line = Vec::new();
            let read = (&mut self.stdout)
                .take(MAX_MESSAGE as u64)
                .read_until(b'\n', &mut line)
                .await
                .map_err(|_| "read failed".to_owned())?;
            if read == 0 {
                return Err("the server exited".into());
            }
            let Ok(message) = serde_json::from_slice::<Value>(&line) else {
                continue; // a log line on stdout
            };
            if message.get("id") == Some(&json!(id)) && message.get("method").is_none() {
                return answer(message);
            }
            if let (Some(other), Some(_)) = (message.get("id"), message.get("method")) {
                // A request from the server (ping, sampling): answered empty
                // or refused, so it never waits on us.
                let reply = if message["method"] == "ping" {
                    json!({"jsonrpc": "2.0", "id": other, "result": {}})
                } else {
                    json!({"jsonrpc": "2.0", "id": other,
                           "error": {"code": -32601, "message": "Not supported"}})
                };
                self.write(&reply).await?;
            }
        }
    }
}

impl Http {
    async fn post(&mut self, message: &Value) -> Result<Option<Value>, String> {
        let mut request = self
            .client
            .post(&self.url)
            .header("Content-Type", "application/json")
            .header("Accept", "application/json, text/event-stream")
            .body(message.to_string());
        for (k, v) in &self.headers {
            request = request.header(k, v);
        }
        if let Some(session) = &self.session {
            request = request
                .header("Mcp-Session-Id", session)
                .header("MCP-Protocol-Version", PROTOCOL);
        }
        let mut response = request.send().await.map_err(|_| "request failed")?;
        if !response.status().is_success() {
            return Err(format!("HTTP {}", response.status().as_u16()));
        }
        if let Some(session) = response
            .headers()
            .get("mcp-session-id")
            .and_then(|v| v.to_str().ok())
        {
            self.session = Some(session.to_owned());
        }
        let sse = response
            .headers()
            .get("content-type")
            .and_then(|v| v.to_str().ok())
            .is_some_and(|t| t.starts_with("text/event-stream"));
        let wanted = message.get("id").cloned();
        let mut body = Vec::new();
        while let Some(chunk) = response.chunk().await.map_err(|_| "read failed")? {
            body.extend_from_slice(&chunk);
            if body.len() > MAX_MESSAGE {
                return Err("too large".into());
            }
            // An SSE stream may stay open after the answer.
            if sse
                && wanted.is_some()
                && let Some(found) = sse_answer(&body, &wanted)
            {
                return Ok(Some(found));
            }
        }
        if wanted.is_none() {
            return Ok(None);
        }
        if sse {
            return sse_answer(&body, &wanted)
                .map(Some)
                .ok_or_else(|| "no answer".into());
        }
        serde_json::from_slice(&body)
            .map(Some)
            .map_err(|_| "invalid JSON".into())
    }

    async fn request(&mut self, method: &str, params: Value) -> Result<Value, String> {
        self.next += 1;
        let message =
            json!({"jsonrpc": "2.0", "id": self.next, "method": method, "params": params});
        answer(self.post(&message).await?.ok_or("no answer")?)
    }
}

fn sse_answer(body: &[u8], wanted: &Option<Value>) -> Option<Value> {
    let text = String::from_utf8_lossy(body);
    text.split('\n')
        .filter_map(|l| l.trim_end_matches('\r').strip_prefix("data:"))
        .filter_map(|d| serde_json::from_str::<Value>(d.trim()).ok())
        .find(|m| m.get("id") == wanted.as_ref() && m.get("method").is_none())
}

async fn connect(config: &Value) -> Result<Link, String> {
    if let Some(url) = config["url"].as_str().filter(|u| !u.is_empty()) {
        let headers = config["headers"]
            .as_object()
            .map(|h| {
                h.iter()
                    .filter_map(|(k, v)| Some((k.clone(), v.as_str()?.to_owned())))
                    .collect()
            })
            .unwrap_or_default();
        let client = reqwest::Client::builder()
            .timeout(CALL)
            .build()
            .map_err(|_| "no HTTP client")?;
        return Ok(Link::Http(Http {
            client,
            url: url.to_owned(),
            headers,
            session: None,
            next: 0,
        }));
    }
    let command = config["command"].as_str().ok_or("no command or url")?;
    let mut process = Command::new(command);
    for arg in config["args"].as_array().into_iter().flatten() {
        process.arg(arg.as_str().ok_or("args must be strings")?);
    }
    // As the MCP SDK (`get_default_environment`), with or without `env`: a
    // few of the host's variables, never a shell function, then the
    // server's own. Nothing else of the host's, such as a model's API key.
    process.env_clear();
    for key in ["HOME", "LOGNAME", "PATH", "SHELL", "TERM", "USER"] {
        if let Some(v) = std::env::var_os(key).filter(|v| !v.as_encoded_bytes().starts_with(b"()"))
        {
            process.env(key, v);
        }
    }
    match &config["env"] {
        Value::Null => {}
        Value::Object(env) => {
            for (k, v) in env {
                process.env(k, v.as_str().ok_or("env values must be strings")?);
            }
        }
        // As Python's StdioServerParameters, which refuses it: skipped.
        _ => return Err("env must be an object".to_string()),
    }
    if let Some(cwd) = config["cwd"].as_str() {
        process.current_dir(cwd);
    }
    let mut child = process
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit())
        .kill_on_drop(true)
        .spawn()
        .map_err(|e| format!("could not start: {}", e.kind()))?;
    let stdin = child.stdin.take().ok_or("no stdin")?;
    let stdout = BufReader::new(child.stdout.take().ok_or("no stdout")?);
    Ok(Link::Stdio(Pipe {
        _child: child,
        stdin,
        stdout,
        next: 0,
    }))
}

async fn start_server(config: &Value) -> Result<(Link, Vec<Value>), String> {
    let mut link = connect(config).await?;
    link.request(
        "initialize",
        json!({"protocolVersion": PROTOCOL, "capabilities": {},
               "clientInfo": {"name": "openvoice", "version": env!("CARGO_PKG_VERSION")}}),
    )
    .await?;
    link.notify("notifications/initialized").await?;
    let mut tools = Vec::new();
    let mut cursor: Option<String> = None;
    loop {
        let params = match &cursor {
            Some(c) => json!({"cursor": c}),
            None => json!({}),
        };
        let page = link.request("tools/list", params).await?;
        tools.extend(page["tools"].as_array().cloned().unwrap_or_default());
        match page["nextCursor"].as_str() {
            Some(next) if !next.is_empty() && tools.len() < 1000 => cursor = Some(next.into()),
            _ => break,
        }
    }
    Ok((link, tools))
}

fn clean(s: &str) -> String {
    static UNSAFE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[^A-Za-z0-9_-]").unwrap());
    UNSAFE.replace_all(s, "_").chars().take(64).collect()
}

impl Mcp {
    /// The servers in the file at `path`; one bad server never stops the host.
    pub async fn start(path: &Path) -> Self {
        let mut mcp = Self::default();
        let servers = match std::fs::read(path)
            .ok()
            .and_then(|b| serde_json::from_slice::<Value>(&b).ok())
        {
            Some(file) => file["mcpServers"].as_object().cloned().unwrap_or_default(),
            None => {
                eprintln!("OPENVOICE_MCP: not a readable JSON file; no MCP tools");
                return mcp;
            }
        };
        for (server, config) in &servers {
            let (link, listed) = match timeout(START, start_server(config)).await {
                Ok(Ok(started)) => started,
                Ok(Err(why)) => {
                    eprintln!("MCP server {server} skipped: {why}");
                    continue;
                }
                Err(_) => {
                    eprintln!("MCP server {server} skipped: no answer in time");
                    continue;
                }
            };
            let notes = match &config["notes"] {
                Value::Null => false,
                Value::Bool(b) => *b,
                _ => {
                    eprintln!("MCP server {server}: notes must be true or false; using false");
                    false
                }
            };
            let policy = config["confirm"].as_str().unwrap_or("auto");
            if !matches!(policy, "auto" | "always") {
                eprintln!(
                    "MCP server {server}: confirm {policy:?} is not supported; using \"auto\""
                );
            }
            let link = Arc::new(Mutex::new(link));
            for tool in &listed {
                let Some(name) = tool["name"].as_str() else {
                    continue;
                };
                let read_only = tool["annotations"]["readOnlyHint"] == true;
                mcp.add(
                    server,
                    name,
                    tool["description"].as_str().unwrap_or_default(),
                    tool.get("inputSchema").cloned(),
                    link.clone(),
                    policy == "always" || !read_only,
                    notes,
                );
            }
        }
        mcp
    }

    #[allow(clippy::too_many_arguments)]
    fn add(
        &mut self,
        server: &str,
        tool: &str,
        description: &str,
        schema: Option<Value>,
        link: Connection,
        confirm: bool,
        notes: bool,
    ) {
        // Plain tool names unless two servers clash; checked on the cleaned
        // name, so "open.url" and "open_url" never replace each other.
        let base = if self.contains(&clean(tool)) {
            clean(&format!("{server}__{tool}"))
        } else {
            clean(tool)
        };
        let mut name = base.clone();
        let mut n = 2;
        while self.contains(&name) {
            name = format!("{}_{n}", base.chars().take(60).collect::<String>());
            n += 1;
        }
        let description: String = description.chars().take(1000).collect();
        let spec = json!({"type": "function", "function": {
            "name": name,
            "description": if description.is_empty() { tool.to_owned() } else { description },
            "parameters": schema.filter(|s| !s.is_null()).unwrap_or_else(|| json!({"type": "object", "properties": {}})),
        }});
        self.tools.push(Tool {
            name,
            server: server.into(),
            tool: tool.into(),
            confirm,
            notes,
            spec,
            link,
        });
    }

    fn find(&self, name: &str) -> Option<&Tool> {
        self.tools.iter().find(|t| t.name == name)
    }

    pub fn contains(&self, name: &str) -> bool {
        self.find(name).is_some()
    }

    /// Python's `specs_for`: the specs to offer; with the user's notes in
    /// the prompt, only servers allowed to see them.
    pub fn specs_for(&self, notes: bool) -> Vec<Value> {
        self.tools
            .iter()
            .filter(|t| !notes || t.notes)
            .map(|t| t.spec.clone())
            .collect()
    }

    pub fn names(&self) -> Vec<String> {
        let mut names: Vec<String> = self.tools.iter().map(|t| t.name.clone()).collect();
        names.sort();
        names
    }

    pub fn needs_confirm(&self, name: &str) -> bool {
        self.find(name).is_some_and(|t| t.confirm)
    }

    pub fn label(&self, name: &str) -> String {
        self.find(name)
            .map(|t| format!("{}: {}", t.server, t.tool))
            .unwrap_or_default()
    }

    /// What the tool returned, and whether it worked: not when it is
    /// unknown, could not be reached, timed out or reported an error. The
    /// text is for the model, and may read like a failure when it is none.
    pub async fn call(&self, name: &str, args: &Value) -> (String, bool) {
        let Some(t) = self.find(name) else {
            return (format!("Unknown tool {name}."), false);
        };
        let call = async {
            t.link
                .lock()
                .await
                .request("tools/call", json!({"name": t.tool, "arguments": args}))
                .await
        };
        let result = match timeout(CALL, call).await {
            Ok(Ok(result)) => result,
            // Names only: arguments and results can hold private data.
            Ok(Err(why)) => {
                eprintln!("MCP {}.{} failed: {why}", t.server, t.tool);
                return (
                    format!("The {} tool failed. Tell the user it did not work.", t.tool),
                    false,
                );
            }
            Err(_) => {
                eprintln!("MCP {}.{} timed out", t.server, t.tool);
                return (
                    format!(
                        "The {} tool failed (timeout). Tell the user it did not work.",
                        t.tool
                    ),
                    false,
                );
            }
        };
        let (text, worked) = outcome(&result, &t.tool, t.confirm);
        if !worked {
            eprintln!("MCP {}.{} returned an error", t.server, t.tool);
        }
        (text, worked)
    }
}

/// What the model is told of a tool's result, and whether the tool worked:
/// by what its server reported, never by what the text reads like.
fn outcome(result: &Value, tool: &str, confirm: bool) -> (String, bool) {
    let text = result["content"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|part| match part["text"].as_str() {
            Some(text) if !text.is_empty() => text.to_owned(),
            _ => format!("[{}]", part["type"].as_str().unwrap_or_default()),
        })
        .collect::<Vec<_>>()
        .join("\n");
    let head = |n: usize| text.chars().take(n).collect::<String>();
    if result["isError"] == true {
        let told = format!(
            "The {tool} tool reported an error: {}. Tell the user it did not work.",
            head(500)
        );
        return (told, false);
    }
    if confirm {
        let told = format!(
            "Done. {} Tell the user in one short sentence what was done.",
            head(RESULT_CHARS)
        );
        return (told, true);
    }
    let out = head(RESULT_CHARS);
    (if out.is_empty() { "Done.".into() } else { out }, true)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_tool_worked_by_what_its_server_reported_not_by_its_text() {
        let says = "The send message tool failed. Tell the user it did not work.";
        let read = json!({"content": [{"type": "text", "text": says}], "isError": false});
        assert_eq!(outcome(&read, "read log", false), (says.to_owned(), true));
        let failed = json!({"content": [{"type": "text", "text": "busy"}], "isError": true});
        assert_eq!(
            outcome(&failed, "ring", true),
            (
                "The ring tool reported an error: busy. Tell the user it did not work.".to_owned(),
                false
            )
        );
        let done = json!({"content": [{"type": "text", "text": "rang Sam"}]});
        assert_eq!(
            outcome(&done, "ring", true),
            (
                "Done. rang Sam Tell the user in one short sentence what was done.".to_owned(),
                true
            )
        );
        assert_eq!(
            outcome(&json!({}), "ring", false),
            ("Done.".to_owned(), true)
        );
    }

    #[test]
    fn names_are_cleaned_and_kept_apart() {
        let mut mcp = Mcp::default();
        let link = || {
            Arc::new(Mutex::new(Link::Http(Http {
                client: reqwest::Client::new(),
                url: String::new(),
                headers: vec![],
                session: None,
                next: 0,
            })))
        };
        mcp.add("mac", "open.url", "", None, link(), true, false);
        mcp.add("web", "open_url", "Opens", None, link(), false, false);
        mcp.add("web", "open_url", "Again", None, link(), false, false);
        assert_eq!(
            mcp.names(),
            ["open_url", "web__open_url", "web__open_url_2"]
        );
        assert!(mcp.needs_confirm("open_url"));
        assert!(!mcp.needs_confirm("web__open_url"));
        assert_eq!(mcp.label("open_url"), "mac: open.url");
        assert_eq!(
            mcp.specs_for(false)[0]["function"]["description"],
            "open.url"
        );
        // As Python's specs_for: with notes in the prompt, only servers
        // that may see them.
        mcp.add("notes", "search", "", None, link(), false, true);
        let names = |specs: Vec<Value>| -> Vec<String> {
            specs
                .iter()
                .map(|s| s["function"]["name"].as_str().unwrap().to_owned())
                .collect()
        };
        assert_eq!(names(mcp.specs_for(false)).len(), 4);
        assert_eq!(names(mcp.specs_for(true)), ["search"]);
    }
}
