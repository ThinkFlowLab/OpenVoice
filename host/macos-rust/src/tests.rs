use super::*;
use std::{net::SocketAddr, time::Duration};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::TcpStream,
    time::timeout,
};

struct Server {
    addr: SocketAddr,
    task: tokio::task::JoinHandle<()>,
}

impl Drop for Server {
    fn drop(&mut self) {
        self.task.abort();
    }
}

impl Server {
    async fn start(token: &str) -> Self {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
        let addr = listener.local_addr().unwrap();
        let router = app(addr.port(), token.to_owned(), None, jobs::Jobs::off(), None);
        let task = tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
        Self { addr, task }
    }

    // Write wire headers directly to preserve duplicates and invalid UTF-8.
    async fn request(&self, target: &str, headers: &str, status: u16) -> Value {
        timeout(Duration::from_secs(3), async {
            let mut socket = TcpStream::connect(self.addr).await.unwrap();
            let request = format!("{target} HTTP/1.1\r\nConnection: close\r\n{headers}\r\n\r\n")
                .replace("$port", &self.addr.port().to_string());
            let bytes: Vec<u8> = request.chars().map(|c| c as u8).collect();
            socket.write_all(&bytes).await.unwrap();
            let mut response = String::new();
            socket.read_to_string(&mut response).await.unwrap();
            let (head, body) = response.split_once("\r\n\r\n").unwrap();
            assert_eq!(
                head.split_whitespace()
                    .nth(1)
                    .unwrap()
                    .parse::<u16>()
                    .unwrap(),
                status
            );
            assert!(
                head.to_ascii_lowercase()
                    .contains("content-type: application/json")
            );
            if target.starts_with("HEAD ") {
                assert!(body.is_empty());
                return Value::Null;
            }
            let value: Value = serde_json::from_str(body).unwrap();
            if status >= 400 {
                let code = match status {
                    401 => "unauthorized",
                    403 => "forbidden_origin",
                    _ => "bad_request",
                };
                assert_eq!(value["error"]["code"], code);
                assert_eq!(value["error"]["retryable"], false);
                assert!(
                    value["error"]["message"]
                        .as_str()
                        .is_some_and(|s| !s.is_empty())
                );
            }
            value
        })
        .await
        .unwrap()
    }
}

#[test]
fn startup_only_accepts_ipv4_loopback() {
    assert_eq!(address("127.0.0.1", "0").unwrap(), (Ipv4Addr::LOCALHOST, 0));
    for host in [
        "0.0.0.0",
        "::",
        "::1",
        "localhost",
        "127.0.0.1.example",
        "192.0.2.1",
    ] {
        assert!(address(host, "0").is_err());
    }
    for port in ["", "65536", "-1", "abc"] {
        assert!(address("127.0.0.1", port).is_err());
    }
}

#[tokio::test]
async fn reports_no_backends_or_audio_support() {
    let server = Server::start("").await;
    assert_eq!(
        server
            .request("GET /v1/health", "Host: 127.0.0.1:$port", 200)
            .await,
        json!({"status":"down","version":env!("CARGO_PKG_VERSION"),"backends":{}})
    );
    assert_eq!(
        server
            .request("GET /v1/capabilities", "Host: localhost:$port", 200)
            .await,
        json!({"contract":"0.9","modes":[],"listen":{"available":false},"max_audio_seconds":0,"jobs":{"enabled":false},"notes":{"enabled":false}})
    );
}

#[tokio::test]
async fn accepts_native_and_same_origin_clients() {
    let server = Server::start("").await;
    for host in ["127.0.0.1", "localhost", "[::1]"] {
        server
            .request("GET /v1/health", &format!("Host: {host}"), 200)
            .await;
        server
            .request(
                "GET /v1/capabilities",
                &format!("Host: {host}:$port\r\nOrigin: http://{host}:$port"),
                200,
            )
            .await;
    }
}

#[tokio::test]
async fn rejects_rebinding_and_ambiguous_hosts() {
    let server = Server::start("").await;
    for headers in [
        "",
        "Host: 127.0.0.1.example:$port",
        "Host: localhost:abc",
        "Host: localhost:0",
        "Host: localhost@other.example",
        "Host: [::1]:$port:123",
        "Host: localhost\r\nHost: localhost",
        "Host: other.example\r\nX-Forwarded-Host: localhost\r\nAuthorization: Bearer dummy",
    ] {
        server.request("GET /v1/health", headers, 403).await;
    }
    server
        .request("GET http://other.example/v1/health", "Host: localhost", 403)
        .await;
}

#[tokio::test]
async fn rejects_foreign_or_malformed_origins() {
    let server = Server::start("").await;
    for origin in [
        "null",
        "",
        "http://localhost:0",
        "http://127.0.0.1:$port",
        "https://localhost:$port",
        "localhost:$port",
        "http://localhost:$port/",
        "http://other.example",
        "\u{ff}",
        "http://localhost:$port\r\nOrigin: http://localhost:$port",
    ] {
        server
            .request(
                "GET /v1/capabilities",
                &format!("Host: localhost:$port\r\nOrigin: {origin}"),
                403,
            )
            .await;
    }
}

#[tokio::test]
async fn requires_one_correct_bearer_even_on_loopback() {
    let server = Server::start("fixture").await;
    for target in ["GET /v1/health", "GET /v1/capabilities", "GET /v1/listen"] {
        server
            .request(&format!("{target}?token=fixture"), "Host: localhost", 401)
            .await;
        for auth in [
            "Basic fixture",
            "Bearer Fixture",
            "Bearer  fixture",
            "Bearer fixture extra",
            "Bearer fixture\r\nAuthorization: Bearer fixture",
            "Bearer \u{ff}",
        ] {
            server
                .request(
                    target,
                    &format!("Host: localhost\r\nAuthorization: {auth}"),
                    401,
                )
                .await;
        }
    }
    for target in ["GET /v1/health", "GET /v1/capabilities"] {
        server.request(target, "Host: localhost:$port\r\nOrigin: http://other.example\r\nAuthorization: bEaReR fixture", 200).await;
    }
}

#[tokio::test]
async fn unknown_routes_and_methods() {
    let server = Server::start("").await;
    for target in ["GET /v1/listen", "GET /"] {
        server.request(target, "Host: localhost", 404).await;
    }
    for target in [
        "POST /v1/health",
        "HEAD /v1/capabilities",
        "GET /v1/dictate",
    ] {
        server.request(target, "Host: localhost", 405).await;
    }
}
