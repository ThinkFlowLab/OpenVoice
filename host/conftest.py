import pytest


@pytest.fixture(autouse=True)
def private_data_dir(tmp_path, monkeypatch):
    """Every test gets its own data folder and no notes, so a test host never touches ~/.openvoice."""
    monkeypatch.setenv("OPENVOICE_DATA_DIR", str(tmp_path / "openvoice-data"))
    monkeypatch.delenv("OPENVOICE_NOTES", raising=False)
    monkeypatch.setenv("OPENVOICE_WARM_UP", "0")  # tests that count model requests expect none of the host's own
