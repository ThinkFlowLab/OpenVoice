use std::{
    ffi::OsString,
    io::{BufRead, BufReader},
    net::SocketAddr,
    os::unix::ffi::OsStringExt,
    process::{Command, Stdio},
};

fn command() -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_openvoice-macos-experiment"));
    cmd.env_clear().env("OPENVOICE_PORT", "0");
    cmd
}

#[test]
fn malformed_tokens_fail_closed_without_echoing_input() {
    for token in [
        OsString::from("fixture value"),
        OsString::from("fixture,second"),
        OsString::from_vec(b"fixture\xff".to_vec()),
    ] {
        let output = command().env("OPENVOICE_TOKEN", token).output().unwrap();
        assert!(!output.status.success());
        assert!(output.stdout.is_empty());
        let message = String::from_utf8_lossy(&output.stderr);
        assert!(message.contains("OPENVOICE_TOKEN"));
        assert!(!message.contains("fixture"));
    }
}

#[test]
fn binary_announces_only_ephemeral_loopback_address() {
    let mut child = command()
        .env("OPENVOICE_TOKEN", "fixture")
        .stderr(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut line = String::new();
    let read = BufReader::new(child.stderr.take().unwrap()).read_line(&mut line);
    let _ = child.kill();
    let output = child.wait_with_output().unwrap();
    read.unwrap();
    assert!(output.stdout.is_empty());
    assert!(!line.contains("fixture"));
    let addr: SocketAddr = line
        .trim()
        .strip_prefix("Experimental OpenVoice host listening on ")
        .unwrap()
        .parse()
        .unwrap();
    assert_eq!(addr.ip(), std::net::Ipv4Addr::LOCALHOST);
    assert_ne!(addr.port(), 0);
}

#[test]
fn worker_setting_requires_only_a_nonzero_port() {
    for invalid in [
        "0",
        "65536",
        "",
        "http://127.0.0.1:80",
        "example.org:80",
        "127.0.0.1:80/path",
    ] {
        let output = command()
            .env("OPENVOICE_EXPERIMENTAL_ASR_PORT", invalid)
            .output()
            .unwrap();
        assert!(!output.status.success());
        assert!(
            String::from_utf8_lossy(&output.stderr).contains("Invalid experimental worker port")
        );
    }
}

fn rejected(cmd: &mut Command) {
    let mut child = cmd
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while child.try_wait().unwrap().is_none() {
        if std::time::Instant::now() >= deadline {
            let _ = child.kill();
            let _ = child.wait();
            panic!("invalid configuration did not exit");
        }
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    let output = child.wait_with_output().unwrap();
    assert!(!output.status.success());
    assert!(output.stdout.is_empty());
    let message = String::from_utf8_lossy(&output.stderr);
    assert!(!message.contains("fixture") && !message.contains("listening"));
    assert!(
        message.contains("Invalid experimental worker port")
            || message.contains("Conflicting or disabled ASR settings")
            || message.contains("Worker credentials are unsupported")
            || message.contains("Conflicting or disabled LLM settings")
            || message.contains("Conflicting worker ports")
            || message.contains("Missing LLM endpoint")
            || message.contains("Missing MT endpoint")
            || message.contains("Conflicting or disabled MT settings")
    );
}

#[test]
fn contract_bridge_rejects_noncanonical_or_credentialed_urls() {
    for url in [
        "",
        "http://127.0.0.1",
        "https://127.0.0.1:80",
        "http://localhost:80",
        "http://127.1:80",
        "http://2130706433:80",
        "http://[::1]:80",
        "http://127.0.0.1.example:80",
        "http://192.0.2.1:80",
        "http://0.0.0.0:80",
        "http://fixture:fixture@127.0.0.1:80",
        "http://127.0.0.1:80@fixture.invalid",
        "http://127.0.0.1:0",
        "http://127.0.0.1:65536",
        "http://127.0.0.1:+80",
        "http://127.0.0.1:080",
        "http://127.0.0.1:80/",
        "http://127.0.0.1:80/v1",
        "http://127.0.0.1:80?fixture",
        "http://127.0.0.1:80#fixture",
        "http://127.0.0.1:80\n",
    ] {
        rejected(mt_command().env("OPENVOICE_MT_URL", url));
        rejected(polish_command().env("OPENVOICE_LLM_URL", url));
        rejected(
            command()
                .arg("--contract-asr")
                .env("OPENVOICE_ASR_URL", url),
        );
    }
    rejected(command().arg("--contract-asr").env(
        "OPENVOICE_ASR_URL",
        OsString::from_vec(b"fixture\xff".to_vec()),
    ));
}

#[test]
fn worker_configuration_never_falls_back() {
    let url = "http://127.0.0.1:8100";
    rejected(command().env("OPENVOICE_ASR_URL", url));
    rejected(
        command()
            .arg("--contract-asr")
            .env("OPENVOICE_EXPERIMENTAL_ASR_PORT", "8100"),
    );
    rejected(
        command()
            .arg("--contract-asr")
            .env("OPENVOICE_ASR_URL", url)
            .env("OPENVOICE_ASR_KEY", "fixture"),
    );
    for port in ["8100", "8101"] {
        rejected(
            command()
                .arg("--contract-asr")
                .env("OPENVOICE_ASR_URL", url)
                .env("OPENVOICE_EXPERIMENTAL_ASR_PORT", port),
        );
        rejected(
            command()
                .env("OPENVOICE_ASR_URL", url)
                .env("OPENVOICE_EXPERIMENTAL_ASR_PORT", port),
        );
    }
}

fn polish_command() -> Command {
    let mut cmd = command();
    cmd.args(["--contract-asr", "--contract-polish"])
        .env("OPENVOICE_ASR_URL", "http://127.0.0.1:8100");
    cmd
}

#[test]
fn polish_needs_separate_opt_in_and_unambiguous_endpoints() {
    let llm = "http://127.0.0.1:8200";
    rejected(
        command()
            .arg("--contract-asr")
            .env("OPENVOICE_ASR_URL", "http://127.0.0.1:8100")
            .env("OPENVOICE_LLM_URL", llm),
    );
    rejected(
        command()
            .arg("--contract-polish")
            .env("OPENVOICE_LLM_URL", llm),
    );
    rejected(&mut polish_command());
    rejected(
        polish_command()
            .env_remove("OPENVOICE_ASR_URL")
            .env("OPENVOICE_LLM_URL", llm),
    );
    rejected(polish_command().env("OPENVOICE_LLM_URL", "http://127.0.0.1:8100"));
    rejected(polish_command().env("OPENVOICE_MT_URL", llm));
    rejected(polish_command().env(
        "OPENVOICE_LLM_URL",
        OsString::from_vec(b"fixture\xff".to_vec()),
    ));
    for (name, value) in [
        ("OPENVOICE_LLM_KEY", "fixture"),
        ("OPENVOICE_MT_KEY", "fixture"),
        ("OPENVOICE_MT_URL", "http://127.0.0.1:8300"),
        ("OPENVOICE_MT_URL", "http://fixture.invalid:8300"),
        ("OPENVOICE_EXPERIMENTAL_LLM_PORT", "8200"),
    ] {
        rejected(
            polish_command()
                .env("OPENVOICE_LLM_URL", llm)
                .env(name, value),
        );
    }
}

fn accepted(cmd: &mut Command) {
    let mut child = cmd
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let mut line = String::new();
    let read = BufReader::new(child.stderr.take().unwrap()).read_line(&mut line);
    let _ = child.kill();
    let _ = child.wait();
    read.unwrap();
    assert!(
        line.starts_with("Experimental OpenVoice host listening on "),
        "{line}"
    );
}

fn mt_command() -> Command {
    let mut cmd = command();
    cmd.args(["--contract-asr", "--contract-mt"])
        .env("OPENVOICE_ASR_URL", "http://127.0.0.1:8100");
    cmd
}

#[test]
fn mt_requires_a_separate_explicit_endpoint() {
    let url = "http://127.0.0.1:8200";
    rejected(command().arg("--contract-mt").env("OPENVOICE_MT_URL", url));
    rejected(
        command()
            .arg("--contract-asr")
            .env("OPENVOICE_ASR_URL", "http://127.0.0.1:8100")
            .env("OPENVOICE_MT_URL", url),
    );
    rejected(&mut mt_command());
    rejected(
        mt_command()
            .arg("--contract-polish")
            .env("OPENVOICE_LLM_URL", url),
    );
    rejected(mt_command().env("OPENVOICE_MT_URL", "http://127.0.0.1:8100"));
    // The shared runner gives translation-only hosts the same stub as both
    // MT and LLM URL; a different, unused LLM URL is still refused.
    accepted(
        mt_command()
            .env("OPENVOICE_MT_URL", url)
            .env("OPENVOICE_LLM_URL", url),
    );
    rejected(
        mt_command()
            .env("OPENVOICE_MT_URL", url)
            .env("OPENVOICE_LLM_URL", "http://127.0.0.1:8300"),
    );
    rejected(mt_command().env(
        "OPENVOICE_MT_URL",
        OsString::from_vec(b"fixture\xff".to_vec()),
    ));
    rejected(
        mt_command()
            .env("OPENVOICE_MT_URL", url)
            .env("OPENVOICE_MT_KEY", "fixture"),
    );
    rejected(
        mt_command()
            .env("OPENVOICE_MT_URL", url)
            .env("OPENVOICE_EXPERIMENTAL_MT_PORT", "8200"),
    );
}

#[test]
fn summary_bridge_requires_asr_and_literal_llm() {
    let configured = || {
        let mut cmd = command();
        cmd.args(["--contract-asr", "--contract-summarize"])
            .env("OPENVOICE_ASR_URL", "http://127.0.0.1:8100");
        cmd
    };
    rejected(command().arg("--contract-summarize"));
    rejected(&mut configured());
    for url in [
        "http://localhost:8200",
        "http://127.0.0.1:8100",
        "http://fixture@127.0.0.1:8200",
        "http://127.0.0.1:08200",
        "http://192.0.2.1:8200",
    ] {
        rejected(configured().env("OPENVOICE_LLM_URL", url));
    }
    rejected(
        configured()
            .env("OPENVOICE_LLM_URL", "http://127.0.0.1:8200")
            .env("OPENVOICE_LLM_KEY", "fixture"),
    );
}

#[test]
fn audio_limit_and_worker_timeout_are_validated() {
    let cases = [
        (
            "OPENVOICE_MAX_AUDIO_SECONDS",
            ["0", "-1", "abc", "14401"].as_slice(),
        ),
        (
            "OPENVOICE_EXPERIMENTAL_WORKER_TIMEOUT_MS",
            ["0", "60001", "x"].as_slice(),
        ),
    ];
    for (name, values) in cases {
        for value in values {
            let output = command()
                .env("OPENVOICE_EXPERIMENTAL_ASR_PORT", "9")
                .env(name, value)
                .output()
                .unwrap();
            assert!(!output.status.success());
            assert!(output.stdout.is_empty());
            let message = String::from_utf8_lossy(&output.stderr);
            assert!(message.contains(&format!("Invalid {name}")) && !message.contains("listening"));
        }
    }
}

// --app (#318): read as the Python host reads its stages, on this Mac only.
fn app_command() -> Command {
    let mut cmd = command();
    cmd.arg("--app");
    cmd
}

fn rejected_with(cmd: &mut Command, expected: &str) {
    let output = cmd.output().unwrap();
    assert!(!output.status.success());
    assert!(output.stdout.is_empty());
    let message = String::from_utf8_lossy(&output.stderr);
    assert!(message.contains(expected), "{message}");
    assert!(!message.contains("fixture") && !message.contains("listening"));
}

#[test]
fn app_mode_takes_the_local_defaults_and_overrides() {
    accepted(&mut app_command());
    accepted(
        app_command()
            .env("OPENVOICE_ASR_URL", "http://127.0.0.1:9100/")
            .env("OPENVOICE_ASR_MODEL", "fixture/asr")
            .env("OPENVOICE_MT_URL", "http://127.0.0.1:9102")
            // Settings the app sends that this host doesn't use yet.
            .env("OPENVOICE_ASR_FAST_URL", "none")
            .env("OPENVOICE_APP_VERSION", "0.1.0"),
    );
}

#[test]
fn app_mode_refuses_cloud_stages_without_echoing_them() {
    rejected_with(
        app_command().env("OPENVOICE_LLM_KEY", "fixture"),
        "OPENVOICE_LLM_KEY: cloud stages are not supported yet",
    );
    for url in [
        "https://fixture.example/v1",
        "http://localhost:8100",
        "http://127.0.0.1:0",
        "http://127.0.0.1:8100/v1",
    ] {
        rejected_with(
            app_command().env("OPENVOICE_ASR_URL", url),
            "OPENVOICE_ASR_URL: only http://127.0.0.1:<port> is supported yet",
        );
    }
    rejected_with(
        app_command().env("OPENVOICE_LLM_MODEL", " "),
        "Invalid OPENVOICE_LLM_MODEL",
    );
    // The fast speech model too, unless turned off with "none".
    rejected_with(
        app_command().env("OPENVOICE_ASR_FAST_URL", "https://fixture.example/v1"),
        "OPENVOICE_ASR_FAST_URL: only http://127.0.0.1:<port> is supported yet",
    );
    rejected_with(
        app_command().env("OPENVOICE_ASR_FAST_KEY", "fixture"),
        "OPENVOICE_ASR_FAST_KEY: cloud stages are not supported yet",
    );
}

#[test]
fn app_mode_excludes_the_contract_settings() {
    rejected_with(
        app_command().arg("--contract-asr"),
        "--app excludes the --contract-* flags",
    );
    rejected_with(
        app_command().env("OPENVOICE_EXPERIMENTAL_ASR_PORT", "9100"),
        "--app takes OPENVOICE_<STAGE>_URL, not experimental ports",
    );
    rejected_with(
        app_command().arg("--app"),
        "Unexpected or repeated argument",
    );
}
