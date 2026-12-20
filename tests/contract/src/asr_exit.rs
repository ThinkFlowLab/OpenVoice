//! Disposable ASR process. Only the child owns the listener and accepted TCP
//! socket. A separate Unix socket on stdin carries the fixture protocol.
use crate::{models, privacy, Group};
use std::io::{self, Read, Write};
use std::net::TcpListener;
use std::os::fd::{AsFd, OwnedFd};
use std::os::unix::net::UnixStream;
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

pub const ARG: &str = "--asr-exit-child";
const EXIT: i32 = 73;
const TIMEOUT: Duration = Duration::from_secs(3);

pub struct Worker {
    group: Group,
    control: UnixStream,
    pub port: u16,
}

impl Worker {
    pub fn start() -> io::Result<Self> {
        let (mut control, child) = UnixStream::pair()?;
        control.set_read_timeout(Some(TIMEOUT))?;
        control.set_write_timeout(Some(TIMEOUT))?;
        child.set_read_timeout(Some(TIMEOUT))?;
        child.set_write_timeout(Some(TIMEOUT))?;
        let group = Group::spawn(
            Command::new(std::env::current_exe()?)
                .arg(ARG)
                .stdin(Stdio::from(OwnedFd::from(child)))
                .stdout(Stdio::null()),
        )?;
        let mut ready = [0; 2];
        control.read_exact(&mut ready)?;
        let port = u16::from_be_bytes(ready);
        if port == 0 {
            return Err(io::Error::other("invalid ASR listener port"));
        }
        Ok(Self {
            group,
            control,
            port,
        })
    }

    pub fn exit_during_request(mut self) -> io::Result<()> {
        expect_byte(&mut self.control, b'A')?;
        self.control.write_all(b"X")?;
        let deadline = Instant::now() + TIMEOUT;
        while !self.group.exited()? {
            if Instant::now() >= deadline {
                return Err(io::Error::new(
                    io::ErrorKind::TimedOut,
                    "ASR child did not exit",
                ));
            }
            thread::sleep(Duration::from_millis(10));
        }
        // Observe a natural exit first. The group guard cleans up and reaps
        // the reserved PID, but a forced kill cannot satisfy this check.
        let status = self.group.kill_and_reap()?;
        if status.code() != Some(EXIT) {
            return Err(io::Error::other(format!(
                "unexpected ASR child exit: {status}"
            )));
        }
        Ok(())
    }
}

fn expect_byte(control: &mut UnixStream, expected: u8) -> io::Result<()> {
    let mut byte = [0];
    control.read_exact(&mut byte)?;
    if byte[0] != expected {
        return Err(io::Error::other("wrong ASR handshake byte"));
    }
    Ok(())
}

fn marked_upload(request: &[u8]) -> bool {
    request.starts_with(format!("POST {} ", models::ASR).as_bytes())
        && request
            .windows(4)
            .position(|w| w == b"\r\n\r\n")
            .is_some_and(|end| {
                request[end + 4..]
                    .windows(privacy::HEAD.len())
                    .any(|w| w == privacy::HEAD)
            })
}

pub fn child() -> io::Result<()> {
    let mut control = UnixStream::from(io::stdin().as_fd().try_clone_to_owned()?);
    let listener = TcpListener::bind(("127.0.0.1", 0))?;
    listener.set_nonblocking(true)?;
    control.write_all(&listener.local_addr()?.port().to_be_bytes())?;
    // Includes the host's 15 s startup budget. The parent also owns a Group
    // guard so an early host/test failure does not wait for this deadline.
    let deadline = Instant::now() + Duration::from_secs(25);
    while Instant::now() < deadline {
        let mut stream = match listener.accept() {
            Ok((stream, _)) => stream,
            Err(e) if e.kind() == io::ErrorKind::WouldBlock => {
                thread::sleep(Duration::from_millis(10));
                continue;
            }
            Err(e) => return Err(e),
        };
        let request = models::read_request(&mut stream)?;
        if request.is_empty() {
            continue;
        }
        if request.starts_with(b"GET /v1/models ") {
            stream.write_all(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\nConnection: close\r\n\r\n{\"data\":[]}")?;
            continue;
        }
        if !marked_upload(&request) {
            return Err(io::Error::other("expected marked ASR upload"));
        }
        control.write_all(b"A")?;
        expect_byte(&mut control, b'X')?;
        // A pending TCP reset would invalidate the experiment. A peer that
        // half-closed its upload can still be waiting for the response.
        if let Some(error) = stream.take_error()? {
            return Err(io::Error::other(format!(
                "ASR connection failed before exit: {error}"
            )));
        }
        // Deliberately bypass destructors while the request is outstanding.
        // The OS closes the connection and listener on process exit.
        std::process::exit(EXIT);
    }
    Err(io::Error::new(io::ErrorKind::TimedOut, "no ASR upload"))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_asr_with_marker_in_body_can_trigger_exit() {
        let mut request = b"POST /v1/audio/transcriptions HTTP/1.1\r\nX-Test: ".to_vec();
        request.extend_from_slice(privacy::HEAD);
        request.extend_from_slice(b"\r\n\r\nother");
        assert!(!marked_upload(&request));
        request.extend_from_slice(privacy::HEAD);
        assert!(marked_upload(&request));
        request[0] = b'X';
        assert!(!marked_upload(&request));
    }
}
