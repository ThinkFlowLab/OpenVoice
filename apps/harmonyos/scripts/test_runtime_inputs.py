"""Offline input checks use tiny local fixtures, not downloaded runtimes."""
import hashlib
import json

import pytest

import runtime_inputs


@pytest.fixture
def inputs(tmp_path, monkeypatch):
    lock = {"archives": [], "wheels": []}
    for section in lock:
        directory = tmp_path / section
        directory.mkdir()
        file = directory / (section + ".fixture")
        file.write_bytes(section.encode())
        lock[section].append({"file": file.name, "sha256": hashlib.sha256(file.read_bytes()).hexdigest()})
    manifest = tmp_path / "lock.json"
    manifest.write_text(json.dumps(lock), encoding="utf-8")
    monkeypatch.setattr(runtime_inputs, "LOCK", manifest)
    return tmp_path


def test_pinned_inputs_match(inputs):
    assert runtime_inputs.verify_inputs(inputs / "archives", inputs / "wheels") == 2


@pytest.mark.parametrize("section", ["archives", "wheels"])
@pytest.mark.parametrize("failure", ["missing", "mismatched"])
def test_bad_input_fails(inputs, section, failure):
    file = inputs / section / (section + ".fixture")
    if failure == "missing":
        file.unlink()
    else:
        file.write_bytes(b"changed")
    with pytest.raises(ValueError, match=file.name.replace(".", r"\.")):
        runtime_inputs.verify_inputs(inputs / "archives", inputs / "wheels")
