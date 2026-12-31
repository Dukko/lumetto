from __future__ import annotations

from pathlib import Path

from fastapi.testclient import TestClient

from server import config
import server.main as main_mod
from server.main import app
from server.version import APP_VERSION


def test_self_hosted_unlocks_all_features_without_license(tmp_path: Path, monkeypatch):
    monkeypatch.setattr(config, "DATA_DIR", tmp_path)
    monkeypatch.setattr(config, "CONFIG_PATH", tmp_path / "config.json")
    monkeypatch.setattr(config, "CACHE_DB_PATH", tmp_path / "cache.db")
    monkeypatch.setattr(config, "PREFERENCES_PATH", tmp_path / "preferences.json")
    monkeypatch.setattr(config, "TIMEBLOCKS_PATH", tmp_path / "timeblocks.json")
    monkeypatch.setattr(config, "MIRROR_STATE_PATH", tmp_path / "mirror_state.json")
    monkeypatch.setattr(config, "AUTOPREP_STATE_PATH", tmp_path / "autoprep_state.json")
    monkeypatch.setattr(config, "API_TOKENS_PATH", tmp_path / "api_tokens.json")
    monkeypatch.setattr(config, "TOKENS_PATH", tmp_path / "google_tokens.json")
    config._config_file_cache = None

    monkeypatch.delenv("LUMETTO_EDITION", raising=False)
    monkeypatch.delenv("LUMETTO_PRO_LICENSE", raising=False)
    monkeypatch.delenv("LUMETTO_LICENSE_SECRET", raising=False)
    monkeypatch.setattr(main_mod, "load_config", config.load_config)

    client = TestClient(app)

    # 1. Core endpoints work out of the box
    r_health = client.get("/api/v1/health")
    assert r_health.status_code == 200
    assert r_health.json()["version"] == APP_VERSION

    r_ent = client.get("/api/v1/entitlements")
    assert r_ent.status_code == 200
    ent = r_ent.json()
    assert ent["tier"] == "pro"
    assert ent["licenseActive"] is True
    assert ent["licenseSource"] == "self_hosted"
    assert all(v is True for v in ent["proFeatures"].values())

    r_cap = client.post("/api/v1/capture/parse", json={"text": "Sync tomorrow 2pm @work", "defaultAccount": "personal"})
    assert r_cap.status_code == 200
    assert r_cap.json()["account"] == "work"

    r_prefs = client.get("/api/v1/preferences")
    assert r_prefs.status_code == 200

    r_conn = client.get("/api/v1/settings/connections")
    assert r_conn.status_code == 200
    assert r_conn.json()["edition"]["tier"] == "pro"

    r_overview = client.get("/api/v1/overview?days=3")
    assert r_overview.status_code == 200
    assert r_overview.json()["status"]["edition"]["tier"] == "pro"

    # 2. All 4 advanced feature groups work on self-hosted with zero license key
    assert client.post("/api/v1/timeblocks/plan", json={"totalMinutes": 60}).status_code == 200
    assert client.post("/api/v1/mirror/sync", json={"dryRun": True}).status_code == 200
    assert client.get("/api/v1/obsidian/health").status_code == 200
    assert client.get("/api/v1/ai/status").status_code == 200

    # 3. Legacy license endpoint stays backwards-compatible and returns self_hosted entitlements
    r_lic = client.post("/api/v1/entitlements/license", json={"licenseKey": ""})
    assert r_lic.status_code == 200
    assert r_lic.json()["tier"] == "pro"
    assert r_lic.json()["licenseSource"] == "self_hosted"


def test_generic_account_defaults_have_no_personal_data(tmp_path: Path, monkeypatch):
    monkeypatch.setattr(config, "DATA_DIR", tmp_path)
    monkeypatch.setattr(config, "CONFIG_PATH", tmp_path / "config.json")
    config._config_file_cache = None
    for k in ("LUMETTO_WORK_LABEL", "LUMETTO_WORK_EMAIL", "LUMETTO_PERSONAL_LABEL", "LUMETTO_PERSONAL_EMAIL"):
        monkeypatch.delenv(k, raising=False)
    meta = config.get_account_meta(config.load_config())
    assert meta["work"] == {"label": "Work", "email": ""}
    assert meta["personal"] == {"label": "Personal", "email": ""}
