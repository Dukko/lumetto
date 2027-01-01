from __future__ import annotations

from fastapi.testclient import TestClient

import server.main as main_mod
from server.main import app


def test_trust_cf_access_accepts_user_email_or_service_token(monkeypatch):
    monkeypatch.setattr(
        main_mod,
        "load_config",
        lambda: {
            "require_api_token": True,
            "trust_cf_access": True,
            "timezone": "America/Chicago",
            "google_client_id": "",
            "google_client_secret": "",
            "trello_api_key": "",
            "trello_token": "",
            "obsidian_vault_path": "",
            "obsidian_vault_name": "Obsidian",
            "skykeep_bin": "",
        },
    )
    client = TestClient(app)

    # Interactive Cloudflare Access user login (email + JWT) -> allowed
    r_user = client.get(
        "/api/v1/preferences",
        headers={
            "Cf-Access-Jwt-Assertion": "stub.jwt.token",
            "Cf-Access-Authenticated-User-Email": "user@example.com",
        },
    )
    assert r_user.status_code == 200

    # Cloudflare Access Service Token (client-id + JWT, no email) -> allowed
    r_service = client.get(
        "/api/v1/preferences",
        headers={
            "Cf-Access-Jwt-Assertion": "stub.jwt.token",
            "CF-Access-Client-Id": "abc123.access",
        },
    )
    assert r_service.status_code == 200

    # Service Token header without Cloudflare-injected JWT -> rejected
    r_no_jwt = client.get(
        "/api/v1/preferences",
        headers={"CF-Access-Client-Id": "abc123.access"},
    )
    assert r_no_jwt.status_code == 401

    # No auth headers -> rejected
    r_none = client.get("/api/v1/preferences")
    assert r_none.status_code == 401
