from __future__ import annotations

import importlib.util
from pathlib import Path

from fastapi.testclient import TestClient

from server import main as server_main
from server.version import APP_BUILD, APP_VERSION, DISPLAY_VERSION

REPO_ROOT = Path(__file__).resolve().parent.parent


def _load_bump_module():
    path = REPO_ROOT / "scripts" / "bump_version.py"
    spec = importlib.util.spec_from_file_location("bump_version", path)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    import sys
    sys.modules[spec.name] = mod
    spec.loader.exec_module(mod)
    return mod


def test_all_targets_match_version_file():
    bv = _load_bump_module()
    assert bv.check_files(REPO_ROOT) == []


def test_bump_version_rules_and_tags():
    bv = _load_bump_module()
    base = bv.parse_version("1.0.0+13")
    assert base.marketing == "1.0"
    assert base.display == "1.0 (13)"
    assert base.build_tag == "v1.0-b13"
    assert base.release_tag == "v1.0.0"

    b = bv.bump(base, "build")
    assert (b.raw, b.build_tag) == ("1.0.0+14", "v1.0-b14")

    p = bv.bump(base, "patch")
    assert (p.raw, p.marketing, p.release_tag) == ("1.0.1+14", "1.0.1", "v1.0.1")

    m = bv.bump(base, "minor")
    assert (m.raw, m.marketing, m.release_tag) == ("1.1.0+14", "1.1", "v1.1.0")

    maj = bv.bump(base, "major")
    assert (maj.raw, maj.marketing, maj.release_tag) == ("2.0.0+14", "2.0", "v2.0.0")


def test_health_and_connections_expose_version(tmp_path: Path, monkeypatch):
    monkeypatch.setattr(server_main, "load_config", lambda: {
        "timezone": "America/Chicago",
        "require_api_token": False,
        "poll_interval_seconds": 90,
        "trello_api_key": "",
        "trello_token": "",
        "google_client_id": "",
        "google_client_secret": "",
        "google_redirect_uri": "",
        "ai_provider": "openai",
        "ai_api_base_url": "",
        "ai_api_key": "",
        "ai_default_model": "",
        "obsidian_vault_path": "",
        "skykeep_bin": "",
    })
    monkeypatch.setattr(server_main, "DATA_DIR", tmp_path, raising=False)
    client = TestClient(server_main.app)

    r_health = client.get("/api/v1/health")
    assert r_health.status_code == 200
    health = r_health.json()
    assert health["version"] == APP_VERSION
    assert health["build"] == APP_BUILD
    assert health["displayVersion"] == DISPLAY_VERSION

    r_conn = client.get("/api/v1/settings/connections")
    assert r_conn.status_code == 200
    assert r_conn.json()["appVersion"] == DISPLAY_VERSION
    assert r_conn.json()["appBuild"] == APP_BUILD

    r_cl = client.get("/api/v1/changelog")
    assert r_cl.status_code == 200
    cl = r_cl.json()
    assert cl["currentBuild"] == APP_BUILD
    assert cl["displayVersion"] == DISPLAY_VERSION
    assert isinstance(cl["releases"], list) and len(cl["releases"]) >= 1


def test_clean_changelog_entry():
    bv = _load_bump_module()
    assert bv.clean_changelog_entry("- feat(ux): add Lamp Focus beam") == "Add Lamp Focus beam"
    assert bv.clean_changelog_entry("fix(alerts): sync hidden calendars") == "Sync hidden calendars"
