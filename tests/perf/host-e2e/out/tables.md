Commit 0f33662, Mac18,1 (Apple M6, 32 GB, 12 cores), macOS 27.3, Now drawing from 'AC Power'.
Python 3.12.16, version: 1.2.0 (build 13368, commit 7b923e60a), Rust binary sha256 3b1199908d025482…
Clips (s): {'short': 1.18, 'medium': 3.82, 'long': 45.0, 'job': 66.8, 'handsfree': 6.12}
Run 2026-12-21 14:51:19 to 2026-12-21 14:56:26; sleep during run: none; throughput rounds 2026-12-21 14:56:28 to 2026-12-21 15:00:43, sleep: none.
WARNING: the throughput rounds measured other code: commit 0f33662 (dirty), Rust binary sha256 3b1199908d025482…

| Scenario (median / p95, ms) | Python | Rust | Python ÷ Rust | Better | n (Python / Rust if they differ) |
|---|---|---|---|---|---|
| Startup to first 200 | 213.2 / 220.3 | 9.7 / 13.4 | 21.89× | Rust | 5 |
| dictate/real/short | 121.9 / 128.6 | 121.8 / 125.7 | 1.00× | Rust | 20 |
| dictate/real/medium | 227.8 / 230.1 | 227.4 / 230.1 | 1.00× | Rust | 20 |
| dictate/real/long | 2614.5 / 2624.1 | 2611.1 / 2619.8 | 1.00× | Rust | 10 |
| dictate/stub/short | 1.3 / 1.5 | 0.8 / 1.0 | 1.68× | Rust | 100 |
| dictate/stub/long | 3.7 / 4.0 | 2.8 / 5.0 | 1.34× | Rust | 20 |
| push_to_talk/real/short connect→ready | 1.0 / 2.1 | 0.7 / 0.8 | 1.37× | Rust | 20 |
| push_to_talk/real/short stop→final | 122.1 / 123.1 | 120.7 / 121.3 | 1.01× | Rust | 20 |
| push_to_talk/stub/short connect→ready | 0.6 / 0.6 | 0.4 / 0.5 | 1.34× | Rust | 100 |
| push_to_talk/stub/short stop→final | 0.9 / 1.5 | 0.2 / 0.2 | 5.07× | Rust | 100 |
| hands_free/stub/partials=off speech_end lag | 2.4 / 2.8 | 2.0 / 2.5 | 1.21× | Rust | 10 |
| hands_free/stub/partials=off speech_end→final | 3.3 / 19.3 | 0.4 / 0.9 | 8.66× | Rust | 10 |
| hands_free/real/partials=on speech_end lag | 2.5 / 14.0 | 2.0 / 2.1 | 1.25× | Rust | 10 |
| hands_free/real/partials=on speech_end→final | 158.2 / 179.3 | 157.9 / 181.2 | 1.00× | Rust | 10 |
| job/real/66.8s POST→done | 3018.6 / 3059.3 | 3009.4 / 3050.3 | 1.00× | Rust | 3 |
| throughput/stub 4 clients latency | 3.3 / 4.3 | 1.7 / 2.3 | 1.92× | Rust | 6800 / 13316 |

| Resource | Python | Rust | Python ÷ Rust |
|---|---|---|---|
| Idle RSS after start (MiB, median) | 67.1 | 6.3 | 10.7× |
| Peak RSS, real-model host (MiB) | 134.5 | 15.6 | 8.6× |
| CPU time over the run, real-model host (s) | 1.31 | 0.41 | 3.2× |
| Peak RSS, stub-model host (MiB) | 132.5 | 13.6 | 9.7× |
| CPU time over the run, stub-model host (s) | 14.18 | 4.12 | 3.4× |
| CPU per audio second, hands_free/stub/partials=off (ms) | 22.6 | 8.8 | 2.6× |
| CPU per audio second, hands_free/real/partials=on (ms) | 24.9 | 8.8 | 2.8× |
| Throughput, 4 clients, stub (req/s, higher is better) | 1132.3 | 2296.1 | Rust 2.03× higher |
| Throughput per round (req/s) | 1169, 1132, 1124 | 2092, 2296, 2322 | |
| Throughput CPU per request (ms) | 0.68 | 0.11 | |
| Throughput 429s / errors | 0 / 0 | 0 / 0 | |
| Single 15 s soak round: ok / errors | 16732 / 0 | 32282 / 0 | |

Same output check, over every sample of both hosts:
- dictate/real/short: identical (20 + 20 samples)
- dictate/real/medium: identical (20 + 20 samples)
- dictate/real/long: identical (10 + 10 samples)
- dictate/stub/short: identical (100 + 100 samples)
- dictate/stub/long: identical (20 + 20 samples)
- push_to_talk/real/short: identical (20 + 20 samples)
- push_to_talk/stub/short: identical (100 + 100 samples)
- hands_free/stub/partials=off: identical (5 + 5 samples)
- hands_free/real/partials=on: identical (5 + 5 samples)
- job/real/66.8s: identical (3 + 3 samples)
- hands_free/real/partials=on: partials per run Python [5, 5, 5, 5, 5], Rust [5, 5, 5, 5, 5]
