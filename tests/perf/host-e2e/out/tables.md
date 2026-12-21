Commit 3bead46, Mac18,1 (Apple M6, 32 GB, 12 cores), macOS 27.3, Now drawing from 'AC Power'.
Python 3.12.16, version: 1.2.0 (build 13368, commit 7b923e60a), Rust binary sha256 2a330488223dbc65…
Clips (s): {'short': 1.18, 'medium': 3.82, 'long': 45.0, 'job': 66.8, 'handsfree': 6.12}
Run 2026-12-20 19:40:31 to 2026-12-20 19:45:39; sleep during run: none; throughput rounds 2026-12-20 19:45:41 to 2026-12-20 19:49:56, sleep: none.

| Scenario (median / p95, ms) | Python | Rust | Python ÷ Rust | Better | n |
|---|---|---|---|---|---|
| Startup to first 200 | 209.3 / 211.9 | 9.8 / 11.5 | 21.41× | Rust | 5 |
| dictate/real/short | 122.0 / 123.7 | 120.8 / 121.8 | 1.01× | Rust | 20 |
| dictate/real/medium | 228.9 / 230.2 | 228.3 / 231.3 | 1.00× | Rust | 20 |
| dictate/real/long | 2608.0 / 2626.8 | 2604.5 / 2631.9 | 1.00× | Rust | 10 |
| dictate/stub/short | 1.4 / 1.6 | 0.8 / 0.9 | 1.66× | Rust | 100 |
| dictate/stub/long | 3.8 / 4.5 | 2.7 / 2.8 | 1.38× | Rust | 20 |
| push_to_talk/real/short connect→ready | 1.0 / 1.1 | 0.7 / 0.8 | 1.36× | Rust | 20 |
| push_to_talk/real/short stop→final | 122.2 / 123.3 | 121.2 / 122.7 | 1.01× | Rust | 20 |
| push_to_talk/stub/short connect→ready | 0.6 / 0.6 | 0.4 / 0.5 | 1.33× | Rust | 100 |
| push_to_talk/stub/short stop→final | 0.9 / 1.1 | 0.2 / 0.2 | 5.09× | Rust | 100 |
| hands_free/stub/partials=off speech_end lag | 2.3 / 3.2 | 2.0 / 16.4 | 1.16× | Rust | 10 |
| hands_free/stub/partials=off speech_end→final | 3.2 / 18.0 | 0.3 / 0.9 | 12.82× | Rust | 10 |
| hands_free/real/partials=on speech_end lag | 2.3 / 2.5 | 2.0 / 18.2 | 1.13× | Rust | 10 |
| hands_free/real/partials=on speech_end→final | 158.5 / 182.2 | 157.6 / 180.4 | 1.01× | Rust | 10 |
| job/real/66.8s POST→done | 3050.7 / 3068.4 | 3023.3 / 3043.5 | 1.01× | Rust | 3 |
| throughput/stub 4 clients latency | 3.1 / 4.0 | 1.7 / 2.0 | 1.87× | Rust | 7236 |

| Resource | Python | Rust | Python ÷ Rust |
|---|---|---|---|
| Idle RSS after start (MiB, median) | 67.0 | 6.3 | 10.7× |
| Peak RSS, real-model host (MiB) | 138.7 | 15.4 | 9.0× |
| CPU time over the run, real-model host (s) | 1.30 | 0.40 | 3.2× |
| Peak RSS, stub-model host (MiB) | 133.9 | 13.6 | 9.8× |
| CPU time over the run, stub-model host (s) | 14.18 | 4.12 | 3.4× |
| CPU per audio second, hands_free/stub/partials=off (ms) | 22.9 | 8.5 | 2.7× |
| CPU per audio second, hands_free/real/partials=on (ms) | 24.2 | 8.8 | 2.7× |
| Throughput, 4 clients, stub (req/s, higher is better) | 1214.2 | 2339.0 | Rust 1.93× higher |
| Throughput per round (req/s) | 1217, 1214, 1213 | 2341, 2339, 2339 | |
| Throughput CPU per request (ms) | 0.66 | 0.10 | |
| Throughput 429s / errors | 0 / 0 | 0 / 0 | |
| Earlier single 15 s round: ok / errors | 16699 / 0 | 32661 / 0 | |

Same output check (real model):
- dictate/real/short: identical text
- dictate/real/medium: identical text
- dictate/real/long: identical text
- hands_free/real/partials=on: Python ['Good morning, team.', 'The bill passed on the first try.'], Rust ['Good morning, team.', 'The bill passed on the first try.']; partials per run Python [5, 5, 5, 5, 5], Rust [5, 5, 5, 5, 5]
- job words: Python [182, 182, 182], Rust [182, 182, 182]
