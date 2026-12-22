// Each stage's API key goes to its own server and to no other, as
// Python's `Keys` (#318).
use super::*;

/// Accepts one request and returns its path and Authorization header.
fn accept(listener: &TcpListener) -> (TcpStream, String, Option<String>) {
    let end = Instant::now() + Duration::from_secs(5);
    let stream = loop {
        match listener.accept() {
            Ok((stream, _)) => break stream,
            Err(e) if e.kind() == ErrorKind::WouldBlock && Instant::now() < end => {
                sleep(Duration::from_millis(5))
            }
            other => panic!("no request: {other:?}"),
        }
    };
    stream.set_nonblocking(false).unwrap();
    deadlines(&stream);
    let mut reader = BufReader::new(stream.try_clone().unwrap());
    let mut line = String::new();
    reader.read_line(&mut line).unwrap();
    let path = line.split(' ').nth(1).unwrap().to_owned();
    let mut auth = None;
    loop {
        let mut header = String::new();
        reader.read_line(&mut header).unwrap();
        let header = header.trim_end();
        if header.is_empty() {
            break;
        }
        if let Some((name, value)) = header.split_once(": ")
            && name.eq_ignore_ascii_case("authorization")
        {
            auth = Some(value.to_owned());
        }
    }
    (stream, path, auth)
}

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
    serde_json::from_str(response.split_once("\r\n\r\n").unwrap().1).unwrap()
}

#[test]
fn each_stage_sends_only_its_own_key() {
    let other = TcpListener::bind("127.0.0.1:0").unwrap();
    other.set_nonblocking(true).unwrap();
    let other_url = format!("http://localhost:{}", other.local_addr().unwrap().port());
    let host = Host::configured(move |command, addr| {
        let url = format!("http://127.0.0.1:{}", addr.port());
        command
            .arg("--app")
            // Two stages on one server, one path inside the other: the
            // longer base wins, as in Python.
            .env("OPENVOICE_ASR_URL", format!("{url}/a"))
            .env("OPENVOICE_ASR_MODEL", "fixture/asr")
            .env("OPENVOICE_ASR_KEY", "key-asr")
            .env("OPENVOICE_ASR_FAST_URL", format!("{url}/a/b/"))
            .env("OPENVOICE_ASR_FAST_MODEL", "fixture/fast")
            .env("OPENVOICE_ASR_FAST_KEY", "key-fast")
            // Translation on the text model's server, as another model,
            // takes the text model's key.
            .env("OPENVOICE_LLM_URL", &other_url)
            .env("OPENVOICE_LLM_MODEL", "fixture/llm")
            .env("OPENVOICE_LLM_KEY", "key-llm")
            .env("OPENVOICE_MT_MODEL", "fixture/mt");
    });
    let addr = host.addr;
    let client = std::thread::spawn(move || health(addr));
    let mut seen = Vec::new();
    for listener in [&host.stub, &host.stub, &other, &other] {
        let (stream, path, auth) = accept(listener);
        reply(stream, 200, r#"{"data":[]}"#);
        seen.push((path, auth));
    }
    seen.sort();
    let bearer = |key: &str| Some(format!("Bearer {key}"));
    assert_eq!(
        seen,
        [
            ("/a/b/v1/models".to_owned(), bearer("key-fast")),
            ("/a/v1/models".to_owned(), bearer("key-asr")),
            ("/v1/models".to_owned(), bearer("key-llm")),
            ("/v1/models".to_owned(), bearer("key-llm")),
        ]
    );
    let value = client.join().unwrap();
    assert_eq!(value["backends"]["llm"]["host"], "localhost");
    assert_eq!(value["backends"]["mt"]["model"], "fixture/mt");
    assert_eq!(value["backends"]["asr"]["local"], true);
    // No key in the report.
    assert!(!value.to_string().contains("key-"));
}

#[test]
fn a_stage_without_a_key_sends_none() {
    let host = Host::configured(|command, addr| {
        let url = format!("http://127.0.0.1:{}", addr.port());
        command
            .arg("--app")
            .env("OPENVOICE_ASR_URL", &url)
            .env("OPENVOICE_ASR_FAST_URL", "none")
            .env("OPENVOICE_LLM_URL", format!("{url}/text"))
            .env("OPENVOICE_LLM_KEY", "key-llm")
            .env("OPENVOICE_MT_URL", format!("{url}/translation"));
    });
    let addr = host.addr;
    let client = std::thread::spawn(move || health(addr));
    let mut seen = Vec::new();
    for _ in 0..3 {
        let (stream, path, auth) = accept(&host.stub);
        reply(stream, 200, r#"{"data":[]}"#);
        seen.push((path, auth));
    }
    seen.sort();
    assert_eq!(
        seen,
        [
            (
                "/text/v1/models".to_owned(),
                Some("Bearer key-llm".to_owned())
            ),
            ("/translation/v1/models".to_owned(), None),
            ("/v1/models".to_owned(), None),
        ]
    );
    client.join().unwrap();
}
