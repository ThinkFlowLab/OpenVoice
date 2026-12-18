"""Check the flat, local blueprint proposed in #293 without executing any prompts."""
import json
import os
from pathlib import Path

import pytest
from jsonschema import Draft202012Validator, ValidationError
from referencing import Registry, Resource
from ruamel.yaml import YAML
from ruamel.yaml.constructor import DuplicateKeyError

schemas = Path(os.environ["FACTORY_SCHEMAS"]).resolve()
registry = Registry().with_resources(
    (path.as_uri(), Resource.from_contents(json.loads(path.read_text())))
    for path in schemas.glob("*.schema.json")
)


def validate(kind, text):
    data = YAML(typ="safe").load(text)
    uri = (schemas / f"{kind}.schema.json").as_uri()
    Draft202012Validator({"$ref": uri}, registry=registry).validate(data)
    return data


def worker(path):
    start, metadata, body = path.read_text().split("---\n", 2)
    assert not start and body.strip(), path
    data = validate("worker", metadata)
    assert "spawnableBy" not in data, path
    return data


def test_factory():
    factory = validate("factory", Path("factory.yaml").read_text())
    runners = {p.stem: validate("runner", p.read_text()) for p in Path("runners").glob("*.yaml")}
    workers = {p.parent.name: worker(p) for p in Path("workers").glob("*/worker.md")}
    graph = factory["blueprint"]
    assert [name for name, w in workers.items() if w.get("workerRole") == "foreman"] == [graph["worker"]]
    for w in workers.values():
        assert (w.get("runner") or factory["workerDefaults"]["runner"]) in runners

    stages = graph["stages"]
    assert graph["start"]["to"] == "triage" and stages["triage"]["to"] == "spec"
    assert "maintainer" in stages["spec"]["gates"]
    assert [edge["stage"] for edge in stages["spec"]["to"]] == ["end", "implement"]
    assert all(stage["worker"] in workers for stage in stages.values())
    pending, seen = [graph["start"]["to"]], set()
    while pending:
        name = pending.pop()
        if name in seen:
            continue
        seen.add(name)
        if name != "end":
            edges = stages[name]["to"]
            pending.extend([edges] if isinstance(edges, str) else [edge["stage"] for edge in edges])
    assert seen == set(stages) | {"end"}


def test_unknown_key():
    with pytest.raises(ValidationError):
        validate("worker", "workerRole: verify\ntypo: true")


def test_duplicate_key():
    with pytest.raises(DuplicateKeyError):
        validate("worker", "workerRole: verify\nworkerRole: review")
