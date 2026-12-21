use crate::TempDir;
use std::fs::{File, OpenOptions};
use std::io::{Read, Seek};
use std::process::Command;

pub const HEAD: &[u8] = b"OVpcmCanary42XYZab";
pub const TAIL: &[u8] = b"OVpcmTail78QRSxyzt";
pub const FIRST: &str = "Marigoldcanarysix.";
pub const SECOND: &str = "Junipercanarynine.";
pub const LIVE: &str = "Cedarcanaryseven.";
pub const SILERO: &str = "Hazelcanaryeight.";

// Spacing of 20 bytes puts one copy on a Base64 block boundary for any prefix.
pub fn mark(pcm: &mut [u8], marker: &[u8]) {
    for offset in [0, 20, 40] {
        pcm[offset..offset + marker.len()].copy_from_slice(marker);
    }
}

fn contains(bytes: &[u8], pattern: &[u8]) -> bool {
    bytes
        .windows(pattern.len())
        .any(|w| w.eq_ignore_ascii_case(pattern))
}

fn scan(bytes: &[u8]) -> Result<(), String> {
    for text in [
        FIRST,
        SECOND,
        LIVE,
        SILERO,
        "contract speech.",
        "See you at three.",
        "um hi there",
        "say btw btwx",
        "the plan for next week is to move the delivery",
        "Delivery moves to Friday",
    ] {
        if contains(bytes, text.trim_end_matches('.').as_bytes()) {
            return Err("transcript marker".into());
        }
    }
    for (marker, encoded) in [
        (HEAD, "T1ZwY21DYW5hcnk0MlhZWmFi"),
        (TAIL, "T1ZwY21UYWlsNzhRUlN4eXp0"),
    ] {
        let hex = marker
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<String>();
        if contains(bytes, marker)
            || contains(bytes, hex.as_bytes())
            || contains(bytes, encoded.as_bytes())
        {
            return Err("audio marker".into());
        }
    }
    Ok(())
}

// Anonymous files cannot fill a pipe or keep a reader waiting for descendant EOF.
pub struct Logs([File; 2]);
impl Logs {
    pub fn capture(cmd: &mut Command) -> std::io::Result<Self> {
        let tmp = TempDir::new().map_err(std::io::Error::other)?;
        let open = |name: &str| {
            let path = tmp.0.join(name);
            let file = OpenOptions::new()
                .create_new(true)
                .read(true)
                .write(true)
                .open(&path)?;
            std::fs::remove_file(path)?;
            Ok::<_, std::io::Error>(file)
        };
        let logs = Self([open("stdout")?, open("stderr")?]);
        cmd.stdout(logs.0[0].try_clone()?)
            .stderr(logs.0[1].try_clone()?);
        Ok(logs)
    }

    pub fn check(&mut self) -> Result<[usize; 2], String> {
        const LIMIT: u64 = 8 * 1024 * 1024;
        let mut sizes = [0; 2];
        for (i, file) in self.0.iter_mut().enumerate() {
            let name = ["stdout", "stderr"][i];
            let mut bytes = Vec::new();
            file.rewind()
                .and_then(|_| file.take(LIMIT + 1).read_to_end(&mut bytes))
                .map_err(|e| format!("read host {name}: {e}"))?;
            if bytes.len() as u64 > LIMIT {
                return Err(format!("host {name} exceeds capture limit"));
            }
            scan(&bytes).map_err(|what| format!("privacy: {what} in host {name}"))?;
            sizes[i] = bytes.len();
        }
        Ok(sizes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn captured_leaks_fail_without_echoing_content() {
        for (redirect, channel, marker) in [
            ("", "stdout", FIRST),
            (">&2", "stderr", std::str::from_utf8(TAIL).unwrap()),
        ] {
            let mut cmd = Command::new("sh");
            cmd.args(["-c", &format!("printf '%s' {redirect} '{marker}'")]);
            let mut logs = Logs::capture(&mut cmd).unwrap();
            assert!(cmd.status().unwrap().success());
            let error = logs.check().unwrap_err();
            assert!(error.contains(channel) && !error.contains(marker));
        }
    }

    #[test]
    fn binary_encoded_and_clean_logs() {
        scan(b"request_id=xyz bytes=64000 asr_failed 503").unwrap();
        for bytes in [
            &b"\xff\x00OVpcmCanary42XYZab"[..],
            b"T1ZwY21UYWlsNzhRUlN4eXp0",
            b"4F5670636D43616E617279343258595A6162",
            b"cedarcanaryseven",
        ] {
            assert!(scan(bytes).is_err());
        }
    }
}
