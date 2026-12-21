use crate::{
    http::{multipart, request, wav},
    models::{Reply, Stub, ASR, CHAT},
    privacy::{self, FIRST, SECOND},
    Host, TempDir,
};
use serde_json::Value;
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

const MULTIPART: &str = "multipart/form-data; boundary=contract-boundary";
const SHORT: &str = "contract speech.";

fn submit(host: &Host, audio: &[u8]) -> Result<String, String> {
    let (status, job) = request(
        host.port,
        "POST",
        "/v1/jobs",
        MULTIPART,
        &multipart(audio, r#"{"mode":"transcribe"}"#),
    )?;
    if status != 202
        || job["mode"] != "transcribe"
        || !matches!(job["status"].as_str(), Some("queued" | "running"))
    {
        return Err(format!(
            "unexpected job submission HTTP {status}, status {}",
            job["status"]
        ));
    }
    job["id"]
        .as_str()
        .filter(|s| {
            !s.is_empty()
                && s.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"-_.~".contains(&b))
        })
        .map(str::to_owned)
        .ok_or_else(|| "missing or invalid job path segment".into())
}

fn get(host: &Host, id: &str) -> Result<Value, String> {
    let (status, job) = request(
        host.port,
        "GET",
        &format!("/v1/jobs/{id}"),
        "application/json",
        &[],
    )?;
    if status != 200 || job["id"] != id || job["mode"] != "transcribe" {
        return Err(format!(
            "get job {id}: HTTP {status}, missing or mismatched identity"
        ));
    }
    Ok(job)
}

fn poll(host: &Host, id: &str, ready: impl Fn(&Value) -> bool) -> Result<Value, String> {
    let deadline = Instant::now() + Duration::from_secs(15);
    loop {
        let job = get(host, id)?;
        if ready(&job) {
            return Ok(job);
        }
        if !matches!(job["status"].as_str(), Some("queued" | "running"))
            || Instant::now() >= deadline
        {
            return Err(format!(
                "job {id} unexpected or timed-out status {}, progress {}",
                job["status"], job["progress"]
            ));
        }
        thread::sleep(Duration::from_millis(50));
    }
}

fn completed(job: &Value, text: &str, ms: u64) -> Result<(), String> {
    if job["status"] != "done"
        || job["raw"] != text
        || job["text"] != text
        || job["progress"]["done_ms"] != ms
        || job["progress"]["total_ms"] != ms
        || !job.get("error").is_some_and(Value::is_null)
    {
        return Err(format!(
            "incorrect completed job {}, status {}, progress {}",
            job["id"], job["status"], job["progress"]
        ));
    }
    Ok(())
}

fn delete(host: &Host, id: &str) -> Result<(), String> {
    let path = format!("/v1/jobs/{id}");
    let (status, _) = request(host.port, "DELETE", &path, "application/json", &[])?;
    if status != 204 {
        return Err(format!("delete job: HTTP {status}"));
    }
    let (status, _) = request(host.port, "GET", &path, "application/json", &[])?;
    if status != 404 {
        return Err(format!("deleted job returned HTTP {status}"));
    }
    Ok(())
}

pub fn run(command: &str) -> Result<(), String> {
    let asr = Stub::start(ASR)?;
    let chat = Stub::start(CHAT)?;
    let data = Arc::new(TempDir::new()?);
    let settings = [
        ("OPENVOICE_JOBS", "1"),
        ("OPENVOICE_ASR_URL", asr.url.as_str()),
        ("OPENVOICE_ASR_FAST_URL", "none"),
        ("OPENVOICE_LLM_URL", chat.url.as_str()),
        ("OPENVOICE_MT_URL", chat.url.as_str()),
    ];
    asr.set(Reply::Speech(SHORT));
    let host = Host::start_in(command, None, &settings, data.clone())?;
    let (status, caps) = request(
        host.port,
        "GET",
        "/v1/capabilities",
        "application/json",
        &[],
    )?;
    if status != 200 || caps["jobs"]["enabled"] != true {
        return Err("jobs not enabled".into());
    }
    let audio = wav(5);
    let (status, invalid) = request(
        host.port,
        "POST",
        "/v1/jobs",
        MULTIPART,
        &multipart(&audio, r#"{"mode":"respond"}"#),
    )?;
    if status != 400 || invalid["error"]["code"] != "unsupported_option" || asr.calls() != 0 {
        return Err(format!("invalid job option: HTTP {status}"));
    }
    let short = submit(&host, &audio)?;
    let saved = poll(&host, &short, |job| job["status"] == "done")?;
    completed(&saved, SHORT, 5000)?;
    if asr.calls() != 1 {
        return Err("expected one short-job recognition".into());
    }

    // One quiet cut near 30 s. Distinct PCM in each piece exposes replay even
    // when the host discards duplicate recognition results.
    let mut long = wav(45);
    let pcm = &mut long[44..];
    pcm[29 * 32000..31 * 32000].fill(0);
    privacy::mark(&mut pcm[40 * 32000..], privacy::TAIL);
    asr.set(Reply::Checkpoint);
    let id = submit(&host, &long)?;
    if id == short {
        return Err("job ID reused".into());
    }
    let checkpoint = poll(&host, &id, |job| {
        job["status"] == "running"
            && asr.holding_tail()
            && job["progress"]["done_ms"].as_u64().is_some_and(|n| n > 0)
    })?;
    if checkpoint["raw"] != FIRST
        || checkpoint["text"] != FIRST
        || checkpoint["progress"]["total_ms"] != 45000
        || !checkpoint["progress"]["done_ms"]
            .as_u64()
            .is_some_and(|n| (25000..=35000).contains(&n))
        || asr.calls() != 2
    {
        return Err("missing first piece or incorrect running progress".into());
    }
    host.finish(true)?;
    if asr.calls() != 2 {
        return Err("extra ASR call before restart".into());
    }
    asr.set(Reply::Resume);
    let host = Host::start_in(command, None, &settings, data)?;
    let resumed = poll(&host, &id, |job| job["status"] == "done")?;
    let full = format!("{FIRST} {SECOND}");
    completed(&resumed, &full, 45000)?;
    completed(&get(&host, &short)?, SHORT, 5000)?;
    let (status, list) = request(host.port, "GET", "/v1/jobs", "application/json", &[])?;
    let jobs = list["jobs"].as_array().ok_or("missing job list")?;
    if status != 200 || jobs.len() != 2 || jobs[0]["id"] != short || jobs[1]["id"] != id {
        return Err(format!(
            "expected both jobs oldest first after restart, HTTP {status}"
        ));
    }
    completed(&jobs[0], SHORT, 5000)?;
    completed(&jobs[1], &full, 45000)?;
    delete(&host, &short)?;
    delete(&host, &id)?;
    host.finish(false)?;
    if asr.calls() != 1 || chat.calls() != 0 {
        return Err("expected only the unfinished ASR piece after restart".into());
    }
    asr.finish()?;
    chat.finish()?;
    println!("PASS jobs: invalid options, completed and interrupted jobs across restart, tail only, list and delete");
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn done_alone_cannot_hide_lost_or_replayed_work() {
        let full = format!("{FIRST} {SECOND}");
        let mut job = serde_json::json!({"status":"done","raw":full,"text":full,"progress":{"done_ms":45000,"total_ms":45000},"error":null});
        completed(&job, &full, 45000).unwrap();
        job["raw"] = Value::from(SECOND);
        assert!(completed(&job, &full, 45000).is_err());
        job["raw"] = Value::from(full.clone());
        job["text"] = Value::from(format!("{FIRST} {full}"));
        assert!(completed(&job, &full, 45000).is_err());
        job["text"] = Value::from(full.clone());
        job["progress"]["done_ms"] = Value::from(30000);
        assert!(completed(&job, &full, 45000).is_err());
    }
}
