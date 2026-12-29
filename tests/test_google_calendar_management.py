from __future__ import annotations

from pathlib import Path
from typing import Any

import pytest
from fastapi.testclient import TestClient

from server import config
import server.main as main_mod
from server.integrations import gcal
from server.main import app


class _FakeResponse:
    def __init__(self, status_code: int, payload: dict[str, Any] | None = None, text: str = "") -> None:
        self.status_code = status_code
        self._payload = payload or {}
        self.text = text

    def json(self) -> dict[str, Any]:
        return self._payload


class _FakeHTTPClient:
    def __init__(self, handler) -> None:
        self._handler = handler
        self.calls: list[tuple[str, str, dict[str, Any]]] = []

    async def get(self, url: str, **kwargs: Any) -> _FakeResponse:
        self.calls.append(("GET", url, kwargs))
        return self._handler("GET", url, kwargs)

    async def post(self, url: str, **kwargs: Any) -> _FakeResponse:
        self.calls.append(("POST", url, kwargs))
        return self._handler("POST", url, kwargs)

    async def patch(self, url: str, **kwargs: Any) -> _FakeResponse:
        self.calls.append(("PATCH", url, kwargs))
        return self._handler("PATCH", url, kwargs)

    async def delete(self, url: str, **kwargs: Any) -> _FakeResponse:
        self.calls.append(("DELETE", url, kwargs))
        return self._handler("DELETE", url, kwargs)


def _setup_client(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> TestClient:
    monkeypatch.setattr(config, "DATA_DIR", tmp_path)
    monkeypatch.setattr(config, "CONFIG_PATH", tmp_path / "config.json")
    monkeypatch.setattr(config, "CACHE_DB_PATH", tmp_path / "cache.db")
    monkeypatch.setattr(config, "API_TOKENS_PATH", tmp_path / "api_tokens.json")
    monkeypatch.setattr(config, "TOKENS_PATH", tmp_path / "google_tokens.json")
    config._config_file_cache = None
    config.save_config_updates(
        {
            "google_client_id": "test.apps.googleusercontent.com",
            "google_client_secret": "secret",
            "require_api_token": False,
        }
    )
    monkeypatch.setattr(main_mod, "load_config", config.load_config)

    async def _fake_token(account: str, client_id: str, client_secret: str) -> str:
        return f"tok-{account}"

    monkeypatch.setattr(gcal, "_get_access_token", _fake_token)
    monkeypatch.setattr(main_mod.sync_hub, "invalidate", lambda *args, **kwargs: None)
    return TestClient(app)


def test_create_and_subscribe_google_calendar(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    def handler(method: str, url: str, kwargs: dict[str, Any]) -> _FakeResponse:
        if method == "POST" and url.endswith("/calendars"):
            assert kwargs["json"]["summary"] == "Side Projects"
            return _FakeResponse(200, {"id": "side-123@group.calendar.google.com", "summary": "Side Projects"})
        if method == "PATCH" and "/users/me/calendarList/side-123" in url:
            assert kwargs["params"] == {"colorRgbFormat": "true"}
            assert kwargs["json"]["backgroundColor"] == "#6ba07d"
            assert kwargs["json"]["foregroundColor"] in ("#000000", "#ffffff")
            return _FakeResponse(
                200,
                {
                    "id": "side-123@group.calendar.google.com",
                    "summary": "Side Projects",
                    "backgroundColor": "#6ba07d",
                    "accessRole": "owner",
                    "primary": False,
                },
            )
        if method == "POST" and url.endswith("/users/me/calendarList"):
            assert kwargs["json"]["id"] == "en.usa#holiday@group.v.calendar.google.com"
            assert kwargs["json"]["summaryOverride"] == "US Holidays"
            return _FakeResponse(
                200,
                {
                    "id": "en.usa#holiday@group.v.calendar.google.com",
                    "summary": "Holidays in United States",
                    "summaryOverride": "US Holidays",
                    "backgroundColor": "#d49a3a",
                    "accessRole": "reader",
                    "primary": False,
                },
            )
        return _FakeResponse(404, text=f"unhandled {method} {url}")

    fake = _FakeHTTPClient(handler)
    monkeypatch.setattr(gcal, "get_http_client", lambda: fake)
    client = _setup_client(tmp_path, monkeypatch)

    resp = client.post(
        "/api/v1/calendar/calendars",
        json={"account": "work", "name": "Side Projects", "color": "#6ba07d"},
    )
    assert resp.status_code == 201
    data = resp.json()
    assert data["id"] == "side-123@group.calendar.google.com"
    assert data["name"] == "Side Projects"
    assert data["accessRole"] == "owner"
    assert data["readOnly"] is False

    sub_resp = client.post(
        "/api/v1/calendar/calendars/subscribe",
        json={
            "account": "personal",
            "calendarId": "en.usa#holiday@group.v.calendar.google.com",
            "name": "US Holidays",
            "color": "#d49a3a",
        },
    )
    assert sub_resp.status_code == 201
    sub = sub_resp.json()
    assert sub["name"] == "US Holidays"
    assert sub["accessRole"] == "reader"
    assert sub["readOnly"] is True


def test_update_owner_vs_shared_google_calendar(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    def handler(method: str, url: str, kwargs: dict[str, Any]) -> _FakeResponse:
        if method == "GET" and "owned-cal" in url:
            return _FakeResponse(200, {"id": "owned-cal", "summary": "Old", "accessRole": "owner", "primary": False})
        if method == "PATCH" and "/calendars/owned-cal" in url:
            assert kwargs["json"] == {"summary": "Renamed Owned"}
            return _FakeResponse(200, {"id": "owned-cal", "summary": "Renamed Owned"})
        if method == "PATCH" and "/users/me/calendarList/owned-cal" in url:
            assert kwargs["json"]["summaryOverride"] == ""
            assert kwargs["json"]["backgroundColor"] == "#6f9fcf"
            assert kwargs["params"] == {"colorRgbFormat": "true"}
            return _FakeResponse(
                200,
                {"id": "owned-cal", "summary": "Renamed Owned", "backgroundColor": "#6f9fcf", "accessRole": "owner"},
            )
        if method == "GET" and "shared-cal" in url:
            return _FakeResponse(200, {"id": "shared-cal", "summary": "Team", "accessRole": "reader", "primary": False})
        if method == "PATCH" and "/users/me/calendarList/shared-cal" in url:
            assert kwargs["json"] == {"summaryOverride": "My Team Label"}
            return _FakeResponse(
                200,
                {"id": "shared-cal", "summary": "Team", "summaryOverride": "My Team Label", "accessRole": "reader"},
            )
        return _FakeResponse(404, text=f"unhandled {method} {url}")

    fake = _FakeHTTPClient(handler)
    monkeypatch.setattr(gcal, "get_http_client", lambda: fake)
    client = _setup_client(tmp_path, monkeypatch)

    r1 = client.patch("/api/v1/calendar/calendars/work/owned-cal", json={"name": "Renamed Owned", "color": "#6f9fcf"})
    assert r1.status_code == 200
    assert r1.json()["name"] == "Renamed Owned"

    r2 = client.patch("/api/v1/calendar/calendars/work/shared-cal", json={"name": "My Team Label"})
    assert r2.status_code == 200
    assert r2.json()["name"] == "My Team Label"
    assert not any(m == "PATCH" and "/calendars/shared-cal" in u for m, u, _ in fake.calls)


def test_delete_google_calendar_guards_and_modes(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    def handler(method: str, url: str, kwargs: dict[str, Any]) -> _FakeResponse:
        if method == "GET" and "primary-alias" in url:
            return _FakeResponse(200, {"id": "primary-alias", "primary": True, "accessRole": "owner"})
        if method == "GET" and "shared-cal" in url:
            return _FakeResponse(200, {"id": "shared-cal", "primary": False, "accessRole": "reader"})
        if method == "GET" and "owned-cal" in url:
            return _FakeResponse(200, {"id": "owned-cal", "primary": False, "accessRole": "owner"})
        if method == "DELETE" and "/users/me/calendarList/shared-cal" in url:
            return _FakeResponse(204)
        if method == "DELETE" and "/calendars/owned-cal" in url:
            return _FakeResponse(204)
        return _FakeResponse(404, text=f"unhandled {method} {url}")

    fake = _FakeHTTPClient(handler)
    monkeypatch.setattr(gcal, "get_http_client", lambda: fake)
    client = _setup_client(tmp_path, monkeypatch)

    # Literal primary blocked
    assert client.delete("/api/v1/calendar/calendars/work/primary").status_code == 400
    # Email/ID alias of primary blocked
    assert client.delete("/api/v1/calendar/calendars/work/primary-alias").status_code == 400
    # Non-owner permanent delete blocked with 403
    assert client.delete("/api/v1/calendar/calendars/work/shared-cal?permanent=1").status_code == 403
    # Non-owner unsubscribe succeeds via calendarList DELETE
    r_unsub = client.delete("/api/v1/calendar/calendars/work/shared-cal?permanent=0")
    assert r_unsub.status_code == 200
    assert r_unsub.json()["permanent"] is False
    # Owner permanent delete succeeds via /calendars DELETE
    r_del = client.delete("/api/v1/calendar/calendars/work/owned-cal?permanent=1")
    assert r_del.status_code == 200
    assert r_del.json()["permanent"] is True


def test_capture_forwards_calendar_id(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    captured: dict[str, Any] = {}

    async def fake_create_event(**kwargs: Any) -> dict[str, Any]:
        captured.update(kwargs)
        return {"id": "evt-1", "calendarId": kwargs.get("calendar_id", "primary"), "summary": kwargs["summary"]}

    monkeypatch.setattr(gcal, "create_event", fake_create_event)
    client = _setup_client(tmp_path, monkeypatch)

    resp = client.post(
        "/api/v1/capture",
        json={"text": "Design review tomorrow 2pm @work", "defaultAccount": "work", "calendarId": "secondary-cal-id"},
    )
    assert resp.status_code == 201
    assert captured["calendar_id"] == "secondary-cal-id"
    assert resp.json()["created"]["calendarId"] == "secondary-cal-id"
