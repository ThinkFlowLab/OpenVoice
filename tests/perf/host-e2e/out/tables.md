Commit 1ec062c (dirty), Mac18,1 (Apple M6, 32 GB, 12 cores), macOS 27.3, Now drawing from 'Battery Power'.
Python 3.12.16, version: 1.2.0 (build 13368, commit 7b923e60a), Rust binary sha256 9215024a97104c6c…
Clips (s): {'short': 1.18, 'medium': 3.82, 'long': 45.0, 'job': 66.8, 'handsfree': 6.12}
Run 2026-12-20 16:50:46 to 2026-12-20 16:55:53; sleep during run: none; throughput rounds 2026-12-20 16:55:55 to 2026-12-20 17:00:21, sleep: none.

| Scenario (median / p95, ms) | Python | Rust | Python ÷ Rust | Better | n |
|---|---|---|---|---|---|
| Startup to first 200 | 209.7 / 213.5 | 9.8 / 14.3 | 21.32× | Rust | 5 |
| dictate/real/short | 122.9 / 124.8 | 121.7 / 124.3 | 1.01× | Rust | 20 |
| dictate/real/medium | 229.4 / 231.1 | 228.5 / 233.2 | 1.00× | Rust | 20 |
| dictate/real/long | 2608.8 / 2619.5 | 2606.6 / 2621.1 | 1.00× | Rust | 10 |
| dictate/stub/short | 1.3 / 1.6 | 0.9 / 1.0 | 1.46× | Rust | 100 |
| dictate/stub/long | 3.9 / 4.4 | 3.2 / 3.5 | 1.23× | Rust | 20 |
| push_to_talk/real/short connect→ready | 1.0 / 1.0 | 0.7 / 1.0 | 1.34× | Rust | 20 |
| push_to_talk/real/short stop→final | 121.9 / 122.8 | 121.4 / 123.6 | 1.00× | Rust | 20 |
| push_to_talk/stub/short connect→ready | 0.6 / 0.6 | 0.4 / 0.5 | 1.33× | Rust | 100 |
| push_to_talk/stub/short stop→final | 0.9 / 1.1 | 0.3 / 0.3 | 3.25× | Rust | 100 |
| hands_free/stub/partials=off speech_end lag | 2.1 / 15.2 | 2.4 / 17.4 | 0.88× | Python | 10 |
| hands_free/stub/partials=off speech_end→final | 2.4 / 4.3 | 0.7 / 1.0 | 3.34× | Rust | 10 |
| hands_free/real/partials=on speech_end lag | 2.4 / 5.6 | 2.7 / 11.7 | 0.89× | Python | 10 |
| hands_free/real/partials=on speech_end→final | 160.1 / 182.8 | 159.2 / 182.4 | 1.01× | Rust | 10 |
| job/real/66.8s POST→done | 3069.0 / 3085.1 | 3063.3 / 3070.6 | 1.00× | Rust | 3 |
| throughput/stub 4 clients latency | 3.2 / 4.1 | 1.9 / 2.3 | 1.63× | Rust | 7086 |

| Resource | Python | Rust | Python ÷ Rust |
|---|---|---|---|
| Idle RSS after start (MiB, median) | 67.0 | 5.7 | 11.7× |
| Peak RSS, real-model host (MiB) | 139.2 | 15.6 | 8.9× |
| CPU time over the run, real-model host (s) | 1.35 | 1.16 | 1.2× |
| Peak RSS, stub-model host (MiB) | 130.9 | 12.2 | 10.7× |
| CPU time over the run, stub-model host (s) | 14.16 | 7.23 | 2.0× |
| CPU per audio second, hands_free/stub/partials=off (ms) | 22.9 | 30.1 | 0.8× |
| CPU per audio second, hands_free/real/partials=on (ms) | 24.5 | 29.4 | 0.8× |
| Throughput, 4 clients, stub (req/s, higher is better) | 1195.7 | 2019.0 | Rust 1.69× higher |
| Throughput per round (req/s) | 1203, 1196, 1169 | 2019, 2049, 1982 | |
| Throughput CPU per request (ms) | 0.66 | 0.13 | |
| Throughput 429s / errors | 0 / 0 | 0 / 0 | |
| Earlier single 15 s round: ok / errors | 16730 / 0 | 12654 / 16546 | |

Same output check (real model):
- dictate/real/short: identical text
- dictate/real/medium: identical text
- dictate/real/long: identical text
- hands_free/real/partials=on: Python ['Good morning, team.', 'The bill passed on the first try.'], Rust ['Good morning, team.', 'The bill passed on the first try.']; partials per run Python [5, 5, 5, 5, 5], Rust [5, 5, 5, 5, 5]
- job words: Python [182, 182, 182], Rust [182, 182, 182]
