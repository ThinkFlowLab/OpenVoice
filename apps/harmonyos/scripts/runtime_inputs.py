"""Check the pinned inputs for HarmonyOS PC's initial CPU runtime; never download or execute them."""
import argparse
import hashlib
import json
from pathlib import Path

LOCK = Path(__file__).with_name("runtime-inputs.json")


def sha256(file):
    with file.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def checked(file, digest):
    if not file.is_file() or sha256(file) != digest:
        raise ValueError(f"Missing or mismatched runtime input: {file.name}")
    return file


def verify_inputs(inputs, wheels):
    lock = json.loads(LOCK.read_text(encoding="utf-8"))
    for section, directory in (("archives", inputs), ("wheels", wheels)):
        for item in lock[section]:
            checked(directory / item["file"], item["sha256"])
    return len(lock["archives"]) + len(lock["wheels"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inputs", required=True, type=Path, help="Directory containing the pinned archives")
    parser.add_argument("--wheels", required=True, type=Path, help="Directory containing the pinned wheels")
    args = parser.parse_args()
    count = verify_inputs(args.inputs, args.wheels)
    print(f"Verified {count} CPU runtime inputs against their pinned SHA-256 hashes")
