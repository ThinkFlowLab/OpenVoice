import pytest

from . import load


STAGES = ("ASR", "ASR_FAST", "LLM", "MT", "EMBED", "TTS")


@pytest.fixture(autouse=True)
def clean_routes(monkeypatch):
    for stage in STAGES:
        for field in ("URL", "MODEL", "KEY"):
            monkeypatch.delenv(f"OPENVOICE_{stage}_{field}", raising=False)
    monkeypatch.delenv("OPENVOICE_LABS", raising=False)


@pytest.mark.parametrize("stage", STAGES)
@pytest.mark.parametrize("scheme", ["http", "https"])
def test_stage_key_requires_https_off_device(monkeypatch, stage, scheme):
    url = f"{scheme}://provider.example/api/"
    key = f"test-{stage.lower()}-key"
    monkeypatch.setenv("OPENVOICE_LABS", "1")
    monkeypatch.setenv(f"OPENVOICE_{stage}_URL", url)
    monkeypatch.setenv(f"OPENVOICE_{stage}_MODEL", "chosen-model")
    monkeypatch.setenv(f"OPENVOICE_{stage}_KEY", key)
    if scheme == "http":
        with pytest.raises(ValueError, match=f"OPENVOICE_{stage}_URL must use https") as error:
            load()
        assert key not in str(error.value)
    else:
        routes = load()
        route = routes[stage.lower()]
        assert (route.url, route.model, route.host, route.local) == (url.rstrip("/"), "chosen-model", "provider.example", False)
        assert route.headers == {"Authorization": f"Bearer {key}"} and key not in repr(route)
        for name, other in routes.items():
            if name != stage.lower() and not (stage == "LLM" and name == "mt"):
                assert other.headers == {}
        if stage == "LLM":
            assert routes["mt"].headers == route.headers and routes["mt"].url == route.url


@pytest.mark.parametrize("address, host, local", [
    ("127.0.0.1", "127.0.0.1", True),
    ("localhost", "localhost", True),
    ("[::1]", "::1", True),
    ("localhost.example.com", "localhost.example.com", False),
])
def test_loopback_key_guard(monkeypatch, address, host, local):
    monkeypatch.setenv("OPENVOICE_ASR_URL", f"http://{address}:8100")
    monkeypatch.setenv("OPENVOICE_ASR_KEY", "local-test-key")
    if local:
        route = load()["asr"]
        assert route.host == host and route.local is True
        assert route.headers == {"Authorization": "Bearer local-test-key"}
    else:
        with pytest.raises(ValueError, match="OPENVOICE_ASR_URL must use https"):
            load()


@pytest.mark.parametrize("labs, url", [
    ("0", "http://provider.example"), ("1", "none"), ("1", ""),
])
def test_inactive_tts_settings_are_ignored(monkeypatch, labs, url):
    monkeypatch.setenv("OPENVOICE_LABS", labs)
    monkeypatch.setenv("OPENVOICE_TTS_URL", url)
    monkeypatch.setenv("OPENVOICE_TTS_KEY", "tts-test-key")
    routes = load()
    assert "tts" not in routes
    assert all(route.headers == {} for route in routes.values())
