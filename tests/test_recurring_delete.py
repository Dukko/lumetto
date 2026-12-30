from __future__ import annotations

import asyncio
from unittest.mock import AsyncMock, MagicMock, patch

from fastapi.testclient import TestClient

from server import main
from server.integrations import gcal


class _FakeResponse:
    def __init__(self, status_code: int, payload: dict | None = None, text: str = ""):
        self.status_code = status_code
        self._payload = payload or {}
        self.text = text

    def json(self) -> dict:
        return self._payload


def test_delete_event_single_instance_skips_get() -> None:
    fake_client = MagicMock()
    fake_client.get = AsyncMock()
    fake_client.delete = AsyncMock(return_value=_FakeResponse(204))

    with (
        patch.object(gcal, "_get_access_token", AsyncMock(return_value="tok")),
        patch.object(gcal, "get_http_client", return_value=fake_client),
    ):
        deleted_id = asyncio.run(
            gcal.delete_event(
                account="work",
                calendar_id="primary",
                event_id="abc_20261229T150000Z",
                client_id="cid",
                client_secret="sec",
                scope="this",
            )
        )

    assert deleted_id == "abc_20261229T150000Z"
    fake_client.get.assert_not_called()
    fake_client.delete.assert_called_once()
    assert fake_client.delete.call_args.args[0].endswith("/events/abc_20261229T150000Z")


def test_delete_event_all_resolves_recurring_event_id() -> None:
    fake_client = MagicMock()
    fake_client.get = AsyncMock(
        return_value=_FakeResponse(200, {"id": "abc_20261229T150000Z", "recurringEventId": "master-xyz"})
    )
    fake_client.delete = AsyncMock(return_value=_FakeResponse(204))

    with (
        patch.object(gcal, "_get_access_token", AsyncMock(return_value="tok")),
        patch.object(gcal, "get_http_client", return_value=fake_client),
    ):
        deleted_id = asyncio.run(
            gcal.delete_event(
                account="work",
                calendar_id="primary",
                event_id="abc_20261229T150000Z",
                client_id="cid",
                client_secret="sec",
                scope="all",
            )
        )

    assert deleted_id == "master-xyz"
    fake_client.get.assert_called_once()
    assert fake_client.delete.call_args.args[0].endswith("/events/master-xyz")


def test_delete_event_all_strips_suffix_when_get_returns_404() -> None:
    fake_client = MagicMock()
    fake_client.get = AsyncMock(return_value=_FakeResponse(404))
    fake_client.delete = AsyncMock(return_value=_FakeResponse(204))

    with (
        patch.object(gcal, "_get_access_token", AsyncMock(return_value="tok")),
        patch.object(gcal, "get_http_client", return_value=fake_client),
    ):
        deleted_id = asyncio.run(
            gcal.delete_event(
                account="work",
                calendar_id="primary",
                event_id="abc_20261229T150000Z",
                client_id="cid",
                client_secret="sec",
                scope="all",
            )
        )

    assert deleted_id == "abc"
    assert fake_client.delete.call_args.args[0].endswith("/events/abc")


def test_delete_event_endpoint_passes_scope_all() -> None:
    mock_delete = AsyncMock(return_value="abc")
    mock_del_link = MagicMock()
    mock_invalidate = MagicMock()

    with (
        patch.object(main, "load_config", return_value={"google_client_id": "cid", "google_client_secret": "sec", "api_token": ""}),
        patch.object(main.gcal, "delete_event", mock_delete),
        patch.object(main.timeblocks, "delete_link", mock_del_link),
        patch.object(main.sync_hub, "invalidate", mock_invalidate),
    ):
        client = TestClient(main.app)
        resp = client.delete("/api/v1/calendar/events/work/primary/abc_20261229T150000Z?scope=all")

    assert resp.status_code == 200
    assert resp.json() == {"ok": True, "scope": "all", "deletedId": "abc"}
    assert mock_delete.call_args.kwargs["scope"] == "all"
    assert mock_del_link.call_count == 2
    mock_invalidate.assert_called_once_with("calendar", action="deleted")
