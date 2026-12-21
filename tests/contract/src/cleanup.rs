// The descendant owns a socket endpoint. EOF proves it stopped without
// looking up (or signalling) a potentially recycled PID in the test.
use super::*;
use std::io::Read;
use std::os::fd::OwnedFd;
use std::os::unix::net::UnixStream;

fn fixture(early: bool) -> (Host, UnixStream) {
    let (mut probe, writer) = UnixStream::pair().unwrap();
    // Set before spawn. A closed socket may reject changes to its timeout.
    probe
        .set_read_timeout(Some(Duration::from_secs(6)))
        .unwrap();
    let mut cmd = Command::new("sh");
    // The leader waits for the test to release it via stdin on early exit.
    // The orphan self-expires even if cleanup completely regresses.
    cmd.args([
        "-c",
        r#"
        (trap '' TERM; printf R >&2; exec sleep 4) &
        if [ "$1" = early ]; then read -r line; exit 17; fi
        wait
    "#,
        "fixture",
        if early { "early" } else { "normal" },
    ]);
    let logs = privacy::Logs::capture(&mut cmd).unwrap();
    let group = Group::spawn(
        cmd.stdin(Stdio::piped())
            .stderr(Stdio::from(OwnedFd::from(writer))),
    )
    .unwrap();
    drop(cmd);
    let host = Host {
        group,
        port: 0,
        _data: Arc::new(TempDir::new().unwrap()),
        logs,
    };
    let mut ready = [0];
    probe.read_exact(&mut ready).unwrap();
    assert_eq!(ready, *b"R");
    (host, probe)
}

fn assert_closed(mut probe: UnixStream, start: Instant) {
    // Even on failure, wait for the disposable sleeper before reporting.
    assert_eq!(probe.read(&mut [0]).unwrap(), 0);
    let elapsed = start.elapsed();
    assert!(
        elapsed < Duration::from_secs(2),
        "descendant held the socket for {elapsed:?}"
    );
}

#[test]
fn early_leader_exit() {
    let (mut host, probe) = fixture(true);
    let start = Instant::now();
    host.group.close_stdin();
    let result = host.wait_ready();
    assert_closed(probe, start);
    assert!(
        matches!(result,Err(e) if e.contains("exited before becoming ready") && e.contains("17"))
    );
}

#[test]
fn descendant_ignores_term() {
    let (host, probe) = fixture(false);
    let start = Instant::now();
    let result = host.finish(false);
    assert_closed(probe, start);
    result.unwrap();
}

#[test]
fn leader_already_exited_at_shutdown() {
    let (mut host, probe) = fixture(true);
    let start = Instant::now();
    host.group.close_stdin();
    while !host.group.exited().unwrap() {
        assert!(start.elapsed() < Duration::from_secs(1));
        thread::sleep(Duration::from_millis(10));
    }
    let result = host.finish(false);
    assert_closed(probe, start);
    assert!(matches!(result, Err(e) if e.contains("exited unexpectedly") && e.contains("17")));
}

#[test]
fn drop_cleans_only_its_own_group() {
    let (first, one) = fixture(false);
    let (other, two) = fixture(false);
    let start = Instant::now();
    drop(first);
    assert_closed(one, start);
    assert!(!other.group.exited().unwrap());
    let start = Instant::now();
    drop(other);
    assert_closed(two, start);
}

#[test]
fn exited_leader_without_descendants() {
    let mut group = Group::spawn(Command::new("sh").args(["-c", "exit 19"])).unwrap();
    let deadline = Instant::now() + Duration::from_secs(2);
    while !group.exited().unwrap() {
        assert!(Instant::now() < deadline);
        thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(group.kill_and_reap().unwrap().code(), Some(19));
    assert!(group.exited().is_err());
}
