# Host

Local Personal Host: the core of Open Voice.

- `sessions/` — voice sessions: capture / interrupt / return results
- `jobs/` — durable jobs: queue / resume / cancel
- `router/` — provider router: language / capability / privacy policy
- `devices/` — device registry: pairing / grants / revocation
- `workers/` — local model workers: recognition / text model / synthesis
- `storage/` — host-owned storage: SQLite memory / job state / audio files
- `cloud/` — optional cloud provider, per-stage opt-in
