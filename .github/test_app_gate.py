"""Run the production App gate step with explicit dependency results."""

import os
from pathlib import Path
import subprocess

import pytest
import yaml


JOBS = yaml.safe_load(Path(__file__).with_name("workflows").joinpath("ci.yml").read_text(encoding="utf-8"))["jobs"]
GATE = JOBS["app"]
STEP = GATE["steps"][0]


def test_required_app_gate_wiring():
    assert GATE["needs"] == ["changes", "app-build"]
    assert GATE["if"] == "${{ always() }}"
    assert "if" not in STEP
    assert STEP["env"] == {
        "CHANGES_RESULT": "${{ needs.changes.result }}",
        "APP_SELECTED": "${{ needs.changes.outputs.app }}",
        "FACTORY_SELECTED": "${{ needs.changes.outputs.factory }}",
        "APP_BUILD_RESULT": "${{ needs.app-build.result }}",
    }
    assert JOBS["app-build"]["needs"] == "changes"
    assert JOBS["app-build"]["if"] == "needs.changes.outputs.app == 'true'"


@pytest.mark.parametrize(
    ("changes", "app", "factory", "build", "exit_code"),
    [
        pytest.param("success", "true", "false", "success", 0, id="app-passed"),
        pytest.param("success", "false", "false", "skipped", 0, id="intentional-skip"),
        pytest.param("success", "true", "true", "success", 0, id="conservative-selection"),
        pytest.param("failure", "", "", "skipped", 1, id="selection-failed"),
        pytest.param("failure", "false", "", "skipped", 1, id="partial-selection-failed"),
        pytest.param("cancelled", "false", "false", "skipped", 1, id="selection-cancelled"),
        pytest.param("success", "", "false", "skipped", 1, id="app-selection-missing"),
        pytest.param("success", "FALSE", "false", "skipped", 1, id="app-selection-invalid"),
        pytest.param("success", "false", "", "skipped", 1, id="incomplete-selection"),
        pytest.param("success", "false", "unknown", "skipped", 1, id="factory-selection-invalid"),
        pytest.param("success", "true", "false", "skipped", 1, id="selected-build-skipped"),
        pytest.param("success", "true", "false", "failure", 1, id="app-build-failed"),
        pytest.param("success", "true", "false", "cancelled", 1, id="app-build-cancelled"),
        pytest.param("success", "false", "false", "success", 1, id="selection-result-disagree"),
    ],
)
def test_required_app_gate_result(changes, app, factory, build, exit_code):
    result = subprocess.run(
        ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", STEP["run"]],
        env=os.environ | {
            "CHANGES_RESULT": changes,
            "APP_SELECTED": app,
            "FACTORY_SELECTED": factory,
            "APP_BUILD_RESULT": build,
        },
        capture_output=True,
        text=True,
        check=False,
    )
    assert result.returncode == exit_code, result.stdout + result.stderr
