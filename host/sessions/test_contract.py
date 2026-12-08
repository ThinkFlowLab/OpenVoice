"""The routes the host serves and the routes docs/openapi.yaml documents are the same set (docs/code-standards.md)."""
import re
from pathlib import Path

from .app import create_app

SPEC = Path(__file__).resolve().parents[2] / "docs" / "openapi.yaml"


def documented():
    # Path keys sit two spaces in under `paths:`; a plain scan keeps the test free of a YAML dependency.
    return set(re.findall(r"^  (/\S+):\s*$", SPEC.read_text(encoding="utf-8"), re.M))


def test_every_route_is_in_the_spec_and_every_spec_path_is_served():
    served = {route.path for route in create_app().routes if route.path.startswith("/v")}
    assert served == documented(), f"only served: {served - documented()}; only documented: {documented() - served}"
