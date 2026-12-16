"""Validate the two native TextEdit runs. Only compare can qualify a candidate."""
import argparse
import hashlib
import json
import re
import statistics
from pathlib import Path


def require(condition, why):
    if not condition:
        raise ValueError(why)


def unique(pairs):
    require(len(dict(pairs)) == len(pairs), "duplicate JSON key")
    return dict(pairs)


def read(path):
    return json.loads(path.read_text(), object_pairs_hook=unique)


def check_run(run, identity):
    require(run.keys() == {"identity", "machine", "cold", "warm"}, "unexpected or missing fields")
    require(run["identity"] == identity, "wrong artifact, version or run")
    machine = run["machine"]
    require(machine.keys() == {"mac", "chip", "os_build", "ram_gib", "model_sha256", "settings_sha256",
                               "fixture_sha256", "protocol"}, "missing comparison metadata")
    require(type(machine["ram_gib"]) is int and machine["ram_gib"] == 16, "16 GB required")
    require(machine["protocol"] == "textedit-16gb-arm64-v1", "wrong protocol")
    for key in ("mac", "chip", "os_build"):
        require(isinstance(machine[key], str) and machine[key].strip(), key)
    require(re.fullmatch(r"Apple M[0-9]+.*", machine["chip"]), "Apple silicon required")
    for key in ("model_sha256", "settings_sha256", "fixture_sha256"):
        require(re.fullmatch("[0-9a-f]{64}", machine[key]), key)

    medians = {}
    for phase, count in (("cold", 5), ("warm", 50)):
        rows = run[phase]
        require(type(rows) is list and len(rows) == count, f"expected {count} {phase} trials")
        times = []
        for row in rows:
            require(type(row) is list and len(row) == 2 and row[1] == "exactly-once",
                    f"{phase} paste failed")
            ms = row[0]
            require(type(ms) is int and 0 < ms < 2**52, "invalid milliseconds")
            times.append(ms)
        medians[phase] = statistics.median(times)
        print(f"{phase} n={count} min/median/max ms {min(times)}/{medians[phase]}/{max(times)}")
    return medians


def image(path):
    with path.open("rb") as f:
        h = hashlib.sha256()
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    require(path.stat().st_size > 0, "empty DMG")
    return h.hexdigest()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["baseline", "compare"])
    parser.add_argument("receipt", type=Path)
    parser.add_argument("latest", type=Path)
    parser.add_argument("dmg", type=Path)
    for option in ("sha", "version", "run", "attempt"):
        parser.add_argument("--" + option)
    a = parser.parse_args()
    data, latest = read(a.receipt), read(a.latest)
    tag = latest["tag_name"]
    require(latest["draft"] is False and latest["prerelease"] is False and
            re.fullmatch(r"macos-v0\.1\.[0-9]+", tag), "expected public macOS Latest")
    asset, = [x for x in latest["assets"] if x["name"].endswith(".dmg")]
    require(asset["name"] == f"OpenVoice-{tag[7:]}-arm64.dmg" and asset["state"] == "uploaded"
            and re.fullmatch("sha256:[0-9a-f]{64}", asset["digest"]), "invalid Latest asset")
    old = {"tag": tag, "sha256": asset["digest"][7:]}
    print("Latest", tag)
    baseline = check_run(data["baseline"], old)
    digest = image(a.dmg)
    if a.mode == "baseline":
        require(data.keys() == {"baseline"} and digest == old["sha256"], "wrong baseline DMG")
        print("Baseline only. No publication.")
        return

    require(data.keys() == {"baseline", "candidate"}, "expected a paired receipt")
    require(re.fullmatch("[0-9a-f]{40}", a.sha) and re.fullmatch(r"0\.1\.[0-9]+", a.version)
            and int(a.version.split(".")[-1]) > int(tag.split(".")[-1]), "stale candidate")
    for value in (a.run, a.attempt):
        require(re.fullmatch("[1-9][0-9]*", value), "invalid run or attempt")
    require(digest != old["sha256"], "same DMG")
    require(data["baseline"]["machine"] == data["candidate"]["machine"], "unmatched conditions")
    print("Candidate", a.version, a.sha, a.run, a.attempt, digest)
    candidate = check_run(data["candidate"], {"version": a.version, "sha": a.sha, "sha256": digest,
                                              "run": a.run, "attempt": a.attempt})
    for phase in baseline:
        require(candidate[phase] <= baseline[phase], f"{phase} regression")


if __name__ == "__main__":
    main()
