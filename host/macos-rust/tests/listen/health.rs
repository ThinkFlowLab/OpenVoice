// /v1/health as Python's: each stage's server lists its models, and the
// host reports which configured model is there (#318).
use super::*;

fn health(addr: SocketAddr) -> Value {
    let mut stream = TcpStream::connect_timeout(&addr, WAIT).unwrap();
    deadlines(&stream);
    write!(
        stream,
        "GET /v1/health HTTP/1.1\r\nHost: {addr}\r\nConnection: close\r\n\r\n"
    )
    .unwrap();
    let mut response = String::new();
    stream.read_to_string(&mut response).unwrap();
    assert!(response.starts_with("HTTP/1.1 200 "), "{response}");
    serde_json::from_str(response.split_once("\r\n\r\n").unwrap().1).unwrap()
}

fn listener() -> (TcpListener, String) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let url = format!("http://127.0.0.1:{}", listener.local_addr().unwrap().port());
    (listener, url)
}

fn models(listener: &TcpListener, status: u16, body: &str) {
    let (stream, _) = worker_request(listener, "GET", "/v1/models", 0);
    reply(stream, status, body);
}

fn backend(ok: bool, model: &str) -> Value {
    json!({"ok":ok,"model":model,"local":true,"host":"127.0.0.1"})
}

#[test]
fn app_mode_reports_each_stage_as_python_does() {
    let (fast, fast_url) = listener();
    let (mt, mt_url) = listener();
    let host = Host::configured(move |command, addr| {
        let url = format!("http://127.0.0.1:{}", addr.port());
        command
            .arg("--app")
            .env("OPENVOICE_APP_VERSION", "1.2.3")
            .env("OPENVOICE_ASR_URL", &url)
            .env("OPENVOICE_ASR_MODEL", "fixture/asr")
            .env("OPENVOICE_ASR_FAST_URL", &fast_url)
            .env("OPENVOICE_ASR_FAST_MODEL", "fixture/fast")
            .env("OPENVOICE_LLM_URL", &url)
            .env("OPENVOICE_LLM_MODEL", "fixture/llm")
            .env("OPENVOICE_MT_URL", &mt_url)
            .env("OPENVOICE_MT_MODEL", "fixture/mt");
    });
    // One server for speech and text, as the app may run: two lookups.
    let list =
        r#"{"object":"list","data":[{"id":"other"},{"id":"fixture/asr"},{"id":"fixture/llm"}]}"#;
    let addr = host.addr;
    let client = std::thread::spawn(move || health(addr));
    models(&host.stub, 200, list);
    models(&host.stub, 200, list);
    models(
        &fast,
        200,
        r#"{"data":[{"id":"fixture/fast","max_model_len":4096}]}"#,
    );
    models(&mt, 200, r#"{"data":[{"id":"fixture/mt"}]}"#);
    assert_eq!(
        client.join().unwrap(),
        json!({"status":"ok","version":"1.2.3","backends":{
            "asr":backend(true,"fixture/asr"),"llm":backend(true,"fixture/llm"),
            "asr_fast":backend(true,"fixture/fast"),"mt":backend(true,"fixture/mt")
        }})
    );

    // Without the text model: degraded. A failed or malformed list
    // names no model.
    let client = std::thread::spawn(move || health(addr));
    models(&host.stub, 200, r#"{"data":[{"id":"fixture/asr"}]}"#);
    models(&host.stub, 200, r#"{"data":[{"id":"fixture/asr"}]}"#);
    models(&fast, 503, r#"{"data":[{"id":"fixture/fast"}]}"#);
    models(
        &mt,
        200,
        r#"{"data":[{"id":"fixture/mt"},{"name":"no id"}]}"#,
    );
    let value = client.join().unwrap();
    assert_eq!(value["status"], "degraded", "{value}");
    for (name, ok) in [
        ("asr", true),
        ("llm", false),
        ("asr_fast", false),
        ("mt", false),
    ] {
        assert_eq!(value["backends"][name]["ok"], ok, "{name}");
    }

    // Without speech: down, whatever else answers.
    let client = std::thread::spawn(move || health(addr));
    models(&host.stub, 200, r#"{"data":[{"id":"fixture/llm"}]}"#);
    models(&host.stub, 200, r#"{"data":[{"id":"fixture/llm"}]}"#);
    models(&fast, 200, "{");
    models(&mt, 200, r#"{"data":{"id":"fixture/mt"}}"#);
    let value = client.join().unwrap();
    assert_eq!(value["status"], "down", "{value}");
    assert_eq!(value["backends"]["llm"]["ok"], true);
}

// Translation on the text model is not a stage of its own, and without a
// fast model there is none to report: the app shows the fast option only
// when `asr_fast` is listed.
#[test]
fn app_mode_lists_only_configured_stages() {
    let host = Host::configured(|command, addr| {
        let url = format!("http://127.0.0.1:{}", addr.port());
        command
            .arg("--app")
            .env("OPENVOICE_ASR_URL", &url)
            .env("OPENVOICE_ASR_MODEL", "fixture/asr")
            .env("OPENVOICE_ASR_FAST_URL", "none")
            .env("OPENVOICE_LLM_URL", &url)
            .env("OPENVOICE_LLM_MODEL", "fixture/llm");
    });
    let addr = host.addr;
    let client = std::thread::spawn(move || health(addr));
    let list = r#"{"data":[{"id":"fixture/asr"},{"id":"fixture/llm"}]}"#;
    models(&host.stub, 200, list);
    models(&host.stub, 200, list);
    let value = client.join().unwrap();
    assert_eq!(value["status"], "ok");
    assert_eq!(
        value["backends"],
        json!({"asr":backend(true,"fixture/asr"),"llm":backend(true,"fixture/llm")})
    );
    assert_eq!(value["version"], env!("CARGO_PKG_VERSION"));
}

// A server that never answers costs one 3 s timeout, not one per stage.
#[test]
fn a_silent_server_is_down_within_the_probe_timeout() {
    let host = Host::configured(|command, addr| {
        let url = format!("http://127.0.0.1:{}", addr.port());
        command
            .arg("--app")
            .env("OPENVOICE_ASR_URL", &url)
            .env("OPENVOICE_ASR_FAST_URL", &url)
            .env("OPENVOICE_LLM_URL", &url);
    });
    let started = Instant::now();
    let value = health(host.addr);
    let elapsed = started.elapsed();
    assert!(
        elapsed >= Duration::from_millis(2900) && elapsed < Duration::from_secs(5),
        "{elapsed:?}"
    );
    assert_eq!(value["status"], "down");
    for name in ["asr", "llm", "asr_fast"] {
        assert_eq!(value["backends"][name]["ok"], false);
    }
}
