use crate::parse_status;
use serde_json::Value;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::time::Duration;

// A peer sending a byte just before every idle timeout must not keep a test alive.
pub struct Wire {
    socket: TcpStream,
    deadline: std::time::Instant,
}

impl Wire {
    pub fn connect(port: u16, seconds: u64) -> Result<Self, String> {
        let deadline = std::time::Instant::now() + Duration::from_secs(seconds);
        let socket =
            TcpStream::connect_timeout(&([127, 0, 0, 1], port).into(), Duration::from_secs(2))
                .map_err(|e| format!("connect host: {e}"))?;
        Ok(Self { socket, deadline })
    }

    fn timeout(&self) -> std::io::Result<Duration> {
        let remaining = self
            .deadline
            .saturating_duration_since(std::time::Instant::now());
        if remaining.is_zero() {
            return Err(std::io::Error::new(
                std::io::ErrorKind::TimedOut,
                "host deadline",
            ));
        }
        Ok(remaining.min(Duration::from_secs(5)))
    }

    pub fn response(self) -> Result<Vec<u8>, String> {
        const CAP: u64 = 4 * 1024 * 1024;
        let mut bytes = Vec::new();
        self.take(CAP + 1)
            .read_to_end(&mut bytes)
            .map_err(|e| format!("HTTP read: {e}"))?;
        if bytes.len() as u64 > CAP {
            return Err("HTTP response exceeds fixture limit".into());
        }
        Ok(bytes)
    }
}

impl Read for Wire {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        self.socket.set_read_timeout(Some(self.timeout()?))?;
        self.socket.read(buf)
    }
}
impl Write for Wire {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        self.socket.set_write_timeout(Some(self.timeout()?))?;
        self.socket.write(buf)
    }
    fn flush(&mut self) -> std::io::Result<()> {
        self.socket.flush()
    }
}
pub fn request(
    port: u16,
    method: &str,
    path: &str,
    content_type: &str,
    body: &[u8],
) -> Result<(u16, Value), String> {
    let mut stream = Wire::connect(port, 5)?;
    let headers = format!("{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len());
    stream
        .write_all(headers.as_bytes())
        .and_then(|_| stream.write_all(body))
        .map_err(|e| e.to_string())?;
    let response = stream.response()?;
    let end = response
        .windows(4)
        .position(|w| w == b"\r\n\r\n")
        .ok_or("missing HTTP headers")?;
    let head = std::str::from_utf8(&response[..end]).map_err(|e| e.to_string())?;
    let status = parse_status(head)?;
    if status == 204 && !response[end + 4..].is_empty() {
        return Err("204 response must have an empty body".into());
    }
    let json = if status == 204 && response[end + 4..].is_empty() {
        Value::Null
    } else {
        serde_json::from_slice(&response[end + 4..])
            .map_err(|e| format!("invalid JSON response: {e}"))?
    };
    Ok((status, json))
}

pub fn wav(seconds: u32) -> Vec<u8> {
    let data_len = 16000u32 * seconds * 2;
    let mut out = Vec::new();
    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&(36 + data_len).to_le_bytes());
    out.extend_from_slice(b"WAVEfmt ");
    out.extend_from_slice(&16u32.to_le_bytes());
    out.extend_from_slice(&1u16.to_le_bytes());
    out.extend_from_slice(&1u16.to_le_bytes());
    out.extend_from_slice(&16000u32.to_le_bytes());
    out.extend_from_slice(&32000u32.to_le_bytes());
    out.extend_from_slice(&2u16.to_le_bytes());
    out.extend_from_slice(&16u16.to_le_bytes());
    out.extend_from_slice(b"data");
    out.extend_from_slice(&data_len.to_le_bytes());
    for i in 0..data_len / 2 {
        let sample: i16 = if i % 32 < 16 { 7000 } else { -7000 };
        out.extend_from_slice(&sample.to_le_bytes());
    }
    crate::privacy::mark(&mut out[44..], crate::privacy::HEAD);
    out
}

pub fn multipart(audio: &[u8], options: &str) -> Vec<u8> {
    let mut body = b"--contract-boundary\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"sample.wav\"\r\nContent-Type: audio/wav\r\n\r\n".to_vec();
    body.extend_from_slice(audio);
    body.extend_from_slice(
        b"\r\n--contract-boundary\r\nContent-Disposition: form-data; name=\"options\"\r\n\r\n",
    );
    body.extend_from_slice(options.as_bytes());
    body.extend_from_slice(b"\r\n--contract-boundary--\r\n");
    body
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn expired_deadline_rejects_even_available_data() {
        let listener = std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let mut wire = Wire::connect(listener.local_addr().unwrap().port(), 1).unwrap();
        let (mut peer, _) = listener.accept().unwrap();
        peer.write_all(b"data").unwrap();
        wire.deadline = std::time::Instant::now();
        assert_eq!(
            wire.read(&mut [0; 4]).unwrap_err().kind(),
            std::io::ErrorKind::TimedOut
        );
    }
}
