"""Synthetic data only. Exercise the CLI and public transition with an offline gh."""
import hashlib
import json
from pathlib import Path
import subprocess

import pytest

ROOT = Path(__file__).resolve().parents[2]
SHA = "a" * 40
OLD = hashlib.sha256(b"old").hexdigest()
NEW = hashlib.sha256(b"new").hexdigest()
NAME = "OpenVoice-0.1.2-arm64.dmg"
# macOS keeps sha256sum in /sbin; Linux in /usr/bin.
SYSTEM = "/usr/bin:/bin:/usr/sbin:/sbin"


def samples(identity):
    return dict(identity=identity, machine=dict(mac="test-1", chip="Apple M2", ram_gib=16, os_build="test",
                protocol="textedit-16gb-arm64-v1", model_sha256="1"*64,
                settings_sha256="2"*64, fixture_sha256="3"*64),
                cold=[[ms, "exactly-once"] for ms in (300, 500, 200, 100, 400)],
                warm=[[ms, "exactly-once"] for ms in range(1, 51)])


@pytest.fixture
def pair(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    Path(".github").symlink_to(ROOT / ".github")
    Path("artifacts").mkdir()
    Path("artifacts", NAME).write_bytes(b"new")
    Path("old.dmg").write_bytes(b"old")
    Path("latest.json").write_text(json.dumps(dict(tag_name="macos-v0.1.1", draft=False, prerelease=False,
        assets=[dict(name="OpenVoice-0.1.1-arm64.dmg", digest="sha256:"+OLD, state="uploaded")])))
    return dict(baseline=samples(dict(tag="macos-v0.1.1", sha256=OLD)),
                candidate=samples(dict(version="0.1.2", sha=SHA, sha256=NEW, run="42", attempt="1")))


def verify(data, baseline=False):
    Path("receipt.json").write_text(json.dumps(data))
    args = ["baseline" if baseline else "compare", "receipt.json", "latest.json"]
    args += ["old.dmg"] if baseline else ["artifacts/"+NAME, "--sha", SHA, "--version", "0.1.2",
                                          "--run", "42", "--attempt", "1"]
    return subprocess.run(["python3", "-I", ".github/release/gate.py", *args]).returncode


def test_bootstrap_only(pair):
    del pair["candidate"]
    assert verify(pair, True) == 0
    assert verify(pair) != 0
    Path("old.dmg").write_bytes(b"other")
    assert verify(pair, True) != 0


@pytest.mark.parametrize("cold,warm,passes", [(0, 0, True), (-1, -1, True), (1, -1, False), (-1, 1, False)])
def test_independent_medians(pair, cold, warm, passes):
    pair["candidate"]["cold"][0][0] += cold
    pair["candidate"]["warm"][25][0] += warm  # half a millisecond at the median
    assert (verify(pair) == 0) == passes


@pytest.mark.parametrize("error", ["missing", "duplicate", "wrong", True, None])
def test_paste(pair, error):
    pair["candidate"]["warm"][49][1] = error
    assert verify(pair) != 0


@pytest.mark.parametrize("field", ["sha", "sha256", "version", "run", "attempt"])
def test_identity(pair, field):
    pair["candidate"]["identity"][field] = "other"
    assert verify(pair) != 0


@pytest.mark.parametrize("error", ["stale-tag", "old-bytes", "rebuilt", "hardware", "missing"])
def test_current_artifacts(pair, error):
    if error == "stale-tag":
        pair["baseline"]["identity"]["tag"] = "macos-v0.1.0"
    elif error == "old-bytes":
        pair["baseline"]["identity"]["sha256"] = "0" * 64
    elif error == "rebuilt":
        Path("artifacts", NAME).write_bytes(b"rebuilt")
    elif error == "hardware":
        for run in pair.values():
            run["machine"]["ram_gib"] = 32
    else:
        del pair["baseline"]
    assert verify(pair) != 0


def test_evidence(pair):
    pair["baseline"]["machine"]["mac"] = "another"
    assert verify(pair) != 0
    pair["baseline"]["machine"]["mac"] = "test-1"
    pair["candidate"]["cold"][0][0] = True
    assert verify(pair) != 0
    pair["candidate"]["cold"].pop(0)
    assert verify(pair) != 0


@pytest.mark.parametrize("case", ["equal", "stale-draft", "changed-latest", "changed-upload", "no-secret", "slow",
                                  "unclear-publish"])
def test_publish(pair, case, tmp_path):
    if case == "slow":
        pair["candidate"]["cold"][0][0] += 1
    Path("receipt.json").write_text(json.dumps(pair))
    Path("public").write_bytes(Path("latest.json").read_bytes())
    Path("gh").write_text("""#!/bin/bash
set -eu
case "$*" in
  *commits/dev*) echo "$GITHUB_SHA";;
  *commits/main*) echo "$SHA";;
  *matching-refs*) echo '[]';;
  *releases/latest*) cat public;;
  *'releases?per_page=100'*)
    list='[{"id":8,"draft":false,"tag_name":"macos-v0.1.1"},{"id":9,"draft":true,"tag_name":"macos-v0.1.3"}]'
    [[ "$CASE" != stale-draft || -e created ]] || list='[{"id":7,"draft":true,"tag_name":"macos-v0.1.2"}]'
    if [[ -e created ]]; then
      draft=$([[ -e published ]] && echo false || echo true)
      list=$(jq -c --argjson d "$draft" '. + [{id:123,draft:$d,tag_name:"macos-v0.1.2"}]' <<< "$list")
    fi
    jq -r "${@: -1}" <<< "$list";;
  *'DELETE '*) echo "${@: -1}" >> deleted;;
  'release create'*) touch created; if [[ "$CASE" == changed-latest ]]; then echo '{}' > public; fi;;
  'release view'*) echo 123;;
  *'PATCH '*) touch published; [[ "$CASE" == unclear-publish ]] && echo '{}' || echo '{"draft":false,"prerelease":false}';;
  *releases/123)
    [[ "$CASE" != changed-upload ]] || NEW=bad
    sum=$(sha256sum "artifacts/$NAME.sha256" | cut -d' ' -f1)
    jq -n --arg sha "$SHA" --arg name "$NAME" --arg dmg "sha256:$NEW" --arg sum "sha256:$sum" '
      {draft:true,tag_name:"macos-v0.1.2",target_commitish:$sha,assets:[
        {name:$name,digest:$dmg,state:"uploaded"},{name:($name+".sha256"),digest:$sum,state:"uploaded"}]}';;
  *) exit 2;;
esac
""")
    Path("gh").chmod(0o700)
    env = dict(PATH=f"{tmp_path}:{SYSTEM}", GH_TOKEN="" if case == "no-secret" else "test",
               GITHUB_REPOSITORY="test/test", RUNNER_TEMP=str(tmp_path), RUN="42", ATTEMPT="1",
               VERSION="0.1.2", SHA=SHA, GITHUB_SHA=SHA, CASE=case, NEW=NEW, NAME=NAME)
    result = subprocess.run(["bash", ".github/release/publish.sh"], env=env)
    ok = case in ("equal", "stale-draft")
    assert (result.returncode == 0) == ok
    assert Path("published").exists() == (ok or case == "unclear-publish")
    # A failed attempt removes its draft; a published release (even one whose reply was unclear) stays.
    deleted = Path("deleted").read_text().split() if Path("deleted").exists() else []
    assert deleted == {"stale-draft": ["repos/test/test/releases/7"], "changed-latest": ["repos/test/test/releases/123"],
                       "changed-upload": ["repos/test/test/releases/123"], "slow": ["repos/test/test/releases/123"]
                       }.get(case, [])


def git(*args, cwd):
    return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", *args],
                          cwd=cwd, check=True, capture_output=True, text=True).stdout.strip()


@pytest.fixture
def history(tmp_path):
    """main at D1; dev moves on to D2 (another file), then D3 (the build workflow); X is off dev."""
    repo = tmp_path / "repo"
    workflow = repo / ".github/workflows/macos-candidate.yml"
    workflow.parent.mkdir(parents=True)
    git("init", "-q", "-b", "dev", cwd=repo)
    shas = {}
    for name, path, text in [("D1", workflow, "build v1"), ("D2", repo / "notes.md", "docs"),
                             ("D3", workflow, "build v2")]:
        path.write_text(text)
        git("add", "-A", cwd=repo)
        git("commit", "-q", "-m", name, cwd=repo)
        shas[name] = git("rev-parse", "HEAD", cwd=repo)
    git("checkout", "-q", "-b", "side", shas["D1"], cwd=repo)
    (repo / "notes.md").write_text("elsewhere")
    git("add", "-A", cwd=repo)
    git("commit", "-q", "-m", "X", cwd=repo)
    shas["X"] = git("rev-parse", "HEAD", cwd=repo)
    return repo, shas


@pytest.mark.parametrize("event,branch,built,dev,change,passes", [
    ("workflow_run", "dev", "D1", "D1", None, True),
    ("workflow_run", "dev", "D1", "D2", None, True),  # dev moved on, the build workflow didn't
    ("workflow_run", "dev", "D1", "D3", None, False),  # the build workflow changed: rebuild and remeasure
    ("workflow_run", "dev", "X", "D2", None, False),  # built from a commit dev doesn't contain
    ("workflow_dispatch", "main", "D1", "D2", None, True),
    ("workflow_dispatch", "main", "D1", "D3", None, False),
    ("workflow_dispatch", "feature", "D1", "D1", None, False),
    ("workflow_run", "feature", "D1", "D1", None, False),
    ("workflow_run", "dev", "D1", "D1", dict(run_attempt=2), False),
    ("workflow_run", "dev", "D1", "D1", dict(conclusion="failure"), False),
    ("workflow_run", "dev", "D1", "D1", dict(path=".github/workflows/ci.yml"), False),
    ("workflow_run", "dev", "D1", "D1", dict(head_repository=dict(full_name="fork/test")), False),
])
def test_candidate_run(history, event, branch, built, dev, change, passes):
    repo, shas = history
    run = dict(path=".github/workflows/macos-candidate.yml", head_repository=dict(full_name="test/test"),
               conclusion="success", status="completed", run_attempt=1, event=event, head_branch=branch,
               head_sha=shas[built])
    run.update(change or {})
    result = candidate(repo, run, artifacts(f"OpenVoice-macos-{shas['D1']}-1"), shas["D1"], shas[dev])
    assert result.returncode == (0 if passes else 1)


def artifacts(*names, expired=False):
    return dict(total_count=len(names), artifacts=[dict(name=name, expired=expired) for name in names])


def candidate(repo, run, listing, main, dev):
    (repo.parent / "run.json").write_text(json.dumps(run))
    (repo.parent / "artifacts.json").write_text(json.dumps(listing))
    env = dict(PATH=SYSTEM, GITHUB_REPOSITORY="test/test", SHA=main, ATTEMPT="1", GITHUB_SHA=dev)
    return subprocess.run(["bash", str(ROOT / ".github/release/candidate.sh"), str(repo.parent / "run.json"),
                           str(repo.parent / "artifacts.json")], cwd=repo, env=env, capture_output=True, text=True)


@pytest.mark.parametrize("built,expired,passes", [("D1", False, True), ("X", False, False), ("D1", True, False)])
def test_candidate_artifact(history, built, expired, passes):
    """main moved on (the run built another commit), or the artifact expired: say so, not "Artifact not found"."""
    repo, shas = history
    run = dict(path=".github/workflows/macos-candidate.yml", head_repository=dict(full_name="test/test"),
               conclusion="success", status="completed", run_attempt=1, event="workflow_run", head_branch="dev",
               head_sha=shas["D1"])
    result = candidate(repo, run, artifacts(f"OpenVoice-macos-{shas[built]}-1", expired=expired), shas["D1"],
                       shas["D1"])
    assert result.returncode == (0 if passes else 1)
    if not passes:
        assert f"OpenVoice-macos-{shas[built]}-1" in result.stderr and "main has moved" in result.stderr
