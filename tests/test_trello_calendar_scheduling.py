from __future__ import annotations

from fastapi.testclient import TestClient

from server import entitlements, main as server_main, sync
from server.integrations import gcal


class FakeTrello:
    def __init__(self) -> None:
        self.updates: list[tuple[str, str | None]] = []

    async def update_card(self, card_id: str, **kwargs):
        self.updates.append((card_id, kwargs.get("due")))
        return {"id": card_id, "due": kwargs.get("due")}


def test_batch_timeblock_for_trello_updates_due_without_creating_event(monkeypatch):
    fake_trello = FakeTrello()
    created_events: list[dict] = []

    async def fake_create_event(**kwargs):
        created_events.append(kwargs)
        return {"id": "ev-should-not-exist", "start": kwargs["start"], "end": kwargs["end"]}

    async def fake_get_trello(_cfg):
        return {"cards": [{"id": "card-1", "due": "2026-12-28T10:00:00Z"}]}

    invalidated: list[tuple[str, str]] = []
    monkeypatch.setattr(entitlements, "require_pro_feature", lambda _cfg, _feat: None)
    monkeypatch.setattr(server_main, "_trello", lambda _cfg: fake_trello)
    monkeypatch.setattr(sync.sync_hub, "get_trello", fake_get_trello)
    monkeypatch.setattr(sync.sync_hub, "invalidate", lambda source, action="": invalidated.append((source, action)))
    monkeypatch.setattr(gcal, "create_event", fake_create_event)

    client = TestClient(server_main.app)
    resp = client.post(
        "/api/v1/timeblocks/batch",
        json={
            "title": "Write spec",
            "account": "work",
            "calendarId": "primary",
            "cardId": "card-1",
            "chunks": [
                {"start": "2026-12-29T16:00:00Z", "end": "2026-12-29T17:00:00Z"},
                {"start": "2026-12-29T14:00:00Z", "end": "2026-12-29T15:00:00Z"},
            ],
        },
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body["created"] == []
    assert body["links"] == []
    assert body["errors"] == []
    assert body["updatedCards"] == [
        {
            "cardId": "card-1",
            "due": "2026-12-29T14:00:00Z",
            "previousDue": "2026-12-28T10:00:00Z",
        }
    ]
    assert fake_trello.updates == [("card-1", "2026-12-29T14:00:00Z")]
    assert created_events == []
    assert ("trello", "card_scheduled") in invalidated


def test_organize_day_apply_separates_trello_and_reminders(monkeypatch):
    fake_trello = FakeTrello()
    created_events: list[dict] = []

    async def fake_create_event(**kwargs):
        created_events.append(kwargs)
        return {"id": f"ev-{len(created_events)}", "start": kwargs["start"], "end": kwargs["end"]}

    async def fake_get_trello(_cfg):
        return {"cards": [{"id": "card-42", "due": "2026-12-27T17:00:00Z"}]}

    saved_links: list[tuple[str, dict]] = []
    monkeypatch.setattr(entitlements, "require_pro_feature", lambda _cfg, _feat: None)
    monkeypatch.setattr(server_main, "_trello", lambda _cfg: fake_trello)
    monkeypatch.setattr(sync.sync_hub, "get_trello", fake_get_trello)
    monkeypatch.setattr(sync.sync_hub, "invalidate", lambda source, action="": None)
    monkeypatch.setattr(gcal, "create_event", fake_create_event)
    monkeypatch.setattr(server_main.timeblocks, "save_link", lambda key, data: (saved_links.append((key, data)) or {"eventKey": key, **data}))

    client = TestClient(server_main.app)
    resp = client.post(
        "/api/v1/timeblocks/organize-day/apply",
        json={
            "account": "work",
            "calendarId": "primary",
            "blocks": [
                {
                    "title": "Finish deck (2/2)",
                    "source": "trello",
                    "taskId": "card-42",
                    "start": "2026-12-29T15:00:00Z",
                    "end": "2026-12-29T16:00:00Z",
                },
                {
                    "title": "Finish deck (1/2)",
                    "source": "trello",
                    "taskId": "card-42",
                    "start": "2026-12-29T13:00:00Z",
                    "end": "2026-12-29T14:00:00Z",
                },
                {
                    "title": "Call dentist",
                    "source": "reminder",
                    "taskId": "rem-7",
                    "start": "2026-12-29T16:30:00Z",
                    "end": "2026-12-29T17:00:00Z",
                },
            ],
        },
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body["errors"] == []
    assert body["updatedCards"] == [
        {
            "cardId": "card-42",
            "due": "2026-12-29T13:00:00Z",
            "previousDue": "2026-12-27T17:00:00Z",
        }
    ]
    assert fake_trello.updates == [("card-42", "2026-12-29T13:00:00Z")]
    assert len(created_events) == 1
    assert created_events[0]["summary"] == "Call dentist"
    assert len(body["created"]) == 1
    assert len(saved_links) == 1
    assert saved_links[0][1]["source"] == "reminder"
