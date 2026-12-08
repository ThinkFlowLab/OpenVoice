"""Check the HTTP operations and WebSocket documented in the host API spec."""
from pathlib import Path

import yaml
from starlette.routing import Route, WebSocketRoute

from .app import create_app

SPEC = Path(__file__).resolve().parents[2] / "docs" / "openapi.yaml"
HTTP_METHODS = {"get", "put", "post", "delete", "options", "head", "patch", "trace"}
LISTEN = "/v1/listen"


def test_http_operations_match_openapi():
    paths = yaml.safe_load(SPEC.read_text(encoding="utf-8"))["paths"]
    documented = {
        (method.upper(), path)
        for path, operations in paths.items()
        for method in operations.keys() & HTTP_METHODS
    }
    # OpenAPI represents the WebSocket handshake as GET with a 101 response.
    assert "101" in paths[LISTEN]["get"]["responses"]
    documented.remove(("GET", LISTEN))

    served = {
        (method, route.path)
        for route in create_app().routes
        if isinstance(route, Route)
        for method in route.methods
    }
    assert served == documented, f"only served: {served - documented}; only documented: {documented - served}"


def test_listen_is_the_only_websocket():
    websockets = {route.path for route in create_app().routes if isinstance(route, WebSocketRoute)}
    assert websockets == {LISTEN}
