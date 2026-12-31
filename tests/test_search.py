from __future__ import annotations

from pathlib import Path

from fastapi.testclient import TestClient

from server import main as server_main, sync
from server.integrations import gcal


def test_unified_search_empty_query_returns_empty():
    client = TestClient(server_main.app)
    resp = client.get("/api/v1/search", params={"q": "   ", "scope": "all"})
    assert resp.status_code == 200
    assert resp.json() == {
        "query": "",
        "scope": "all",
        "events": [],
        "reminders": [],
        "cards": [],
        "notes": [],
    }


def test_unified_search_scopes_and_multi_token_matching(monkeypatch, tmp_path: Path):
    note_file = tmp_path / "Kaltura Notes.md"
    note_file.write_text("# Kaltura\n\nCheck VideoAnt captioning options.\n", encoding="utf-8")

    async def fake_get_calendars(_cfg):
        return {"calendars": [{"id": "primary", "account": "work", "name": "Work"}]}

    async def fake_search_events(**kwargs):
        assert kwargs["query"] == "kaltura melissa"
        return [
            {
                "id": "ev-1",
                "account": "work",
                "calendarId": "primary",
                "summary": "Kaltura Workflow with Melissa",
                "start": "2027-01-05T14:00:00-06:00",
                "end": "2027-01-05T15:00:00-06:00",
            }
        ]

    async def fake_get_reminders(_cfg):
        return {
            "items": [
                {"id": "rem-1", "title": "Email Melissa", "notes": "Ask about Kaltura access", "listTitle": "Work"},
                {"id": "rem-2", "title": "Buy milk", "notes": "", "listTitle": "Personal"},
            ]
        }

    async def fake_get_trello(_cfg):
        return {
            "cards": [
                {
                    "id": "card-1",
                    "name": "Kaltura pilot",
                    "desc": "",
                    "boardName": "Teaching",
                    "listName": "Doing",
                    "checklists": [{"name": "Follow-ups", "items": [{"name": "Confirm with Melissa"}]}],
                },
                {"id": "card-2", "name": "Unrelated card", "desc": "", "boardName": "Home", "listName": "To Do"},
            ]
        }

    monkeypatch.setattr(server_main, "load_config", lambda: {"obsidian_vault_path": str(tmp_path), "obsidian_vault_name": "Test"})
    monkeypatch.setattr(sync.sync_hub, "get_calendars", fake_get_calendars)
    monkeypatch.setattr(sync.sync_hub, "get_reminders", fake_get_reminders)
    monkeypatch.setattr(sync.sync_hub, "get_trello", fake_get_trello)
    monkeypatch.setattr(gcal, "search_events", fake_search_events)

    client = TestClient(server_main.app)

    # All scope finds event, reminder, and Trello card matching multi-token query.
    resp_all = client.get("/api/v1/search", params={"q": "kaltura melissa", "scope": "all"})
    assert resp_all.status_code == 200
    body = resp_all.json()
    assert [e["id"] for e in body["events"]] == ["ev-1"]
    assert [r["id"] for r in body["reminders"]] == ["rem-1"]
    assert [c["id"] for c in body["cards"]] == ["card-1"]

    # Events-only scope skips tasks and notes.
    resp_ev = client.get("/api/v1/search", params={"q": "kaltura melissa", "scope": "events"})
    assert resp_ev.status_code == 200
    assert [e["id"] for e in resp_ev.json()["events"]] == ["ev-1"]
    assert resp_ev.json()["reminders"] == []
    assert resp_ev.json()["cards"] == []
    assert resp_ev.json()["notes"] == []

    # Notes-only scope returns vault match.
    resp_notes = client.get("/api/v1/search", params={"q": "videoant", "scope": "notes"})
    assert resp_notes.status_code == 200
    assert len(resp_notes.json()["notes"]) == 1
    assert "Kaltura Notes.md" in resp_notes.json()["notes"][0]["relPath"]
    assert resp_notes.json()["events"] == []
