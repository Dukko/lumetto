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


def test_plan_focus_blocks_rules_and_dedupe():
    from datetime import date
    from server import timeblocks

    wed = date(2026, 12, 30)
    sat = date(2027, 1, 2)
    two_tasks = [
        {"start": "2026-12-30T09:00:00-06:00", "end": "2026-12-30T09:45:00-06:00"},
        {"start": "2026-12-30T10:00:00-06:00", "end": "2026-12-30T10:45:00-06:00"},
    ]
    focus = timeblocks.plan_focus_blocks(two_tasks, target_date=wed, tz_name="America/Chicago")
    assert len(focus) == 1
    assert focus[0]["title"] == "Focus Time"
    assert focus[0]["taskCount"] == 2
    assert focus[0]["start"] == "2026-12-30T09:00:00-06:00"
    assert focus[0]["end"] == "2026-12-30T10:45:00-06:00"

    # Single task -> none
    assert timeblocks.plan_focus_blocks([two_tasks[0]], target_date=wed, tz_name="America/Chicago") == []

    # Weekend -> none
    assert timeblocks.plan_focus_blocks(two_tasks, target_date=sat, tz_name="America/Chicago") == []

    # All-day OOO -> none
    ooo = [{"eventType": "outOfOffice", "allDay": True, "start": "2026-12-30", "end": "2026-12-31"}]
    assert timeblocks.plan_focus_blocks(two_tasks, target_date=wed, existing_events=ooo, tz_name="America/Chicago") == []

    # Existing overlapping Focus Time -> skipped
    existing = [{"summary": "Focus Time", "allDay": False, "start": "2026-12-30T09:30:00-06:00", "end": "2026-12-30T10:30:00-06:00"}]
    assert timeblocks.plan_focus_blocks(two_tasks, target_date=wed, existing_events=existing, tz_name="America/Chicago") == []


def test_organize_day_apply_focus_blocks_only(monkeypatch):
    created_events: list[dict] = []

    async def fake_create_event(**kwargs):
        created_events.append(kwargs)
        return {"id": "focus-ev-1", "calendarId": kwargs["calendar_id"], "start": kwargs["start"], "end": kwargs["end"]}

    invalidated: list[tuple[str, str]] = []
    monkeypatch.setattr(entitlements, "require_pro_feature", lambda _cfg, _feat: None)
    monkeypatch.setattr(sync.sync_hub, "invalidate", lambda source, action="": invalidated.append((source, action)))
    monkeypatch.setattr(gcal, "create_event", fake_create_event)

    client = TestClient(server_main.app)
    resp = client.post(
        "/api/v1/timeblocks/organize-day/apply",
        json={
            "account": "work",
            "calendarId": "primary",
            "blocks": [],
            "focusAccount": "work",
            "focusCalendarId": "work-focus-cal",
            "focusBlocks": [
                {
                    "title": "Focus Time",
                    "start": "2026-12-30T09:00:00-06:00",
                    "end": "2026-12-30T10:45:00-06:00",
                    "description": "Protected focus block scheduled by Lumetto (2 tasks · 1 h 45 min)",
                }
            ],
        },
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body["created"] == []
    assert len(body["focusCreated"]) == 1
    assert body["errors"] == []
    assert len(created_events) == 1
    assert created_events[0]["summary"] == "Focus Time"
    assert created_events[0]["account"] == "work"
    assert created_events[0]["calendar_id"] == "work-focus-cal"
    assert ("calendar", "organize_day_applied") in invalidated


def test_organize_day_skips_excluded_unplannable_titles(monkeypatch):
    from datetime import date, datetime
    from zoneinfo import ZoneInfo
    from server import preferences, timeblocks

    wed = date(2026, 12, 30)
    plan = timeblocks.plan_organize_day(
        [],
        [
            {"id": "r-reset", "source": "reminder", "title": "  daily   reset (10 min) ", "due": "2026-12-30T20:00:00-06:00"},
            {"id": "c-reset", "source": "trello", "title": "DAILY RESET (10 MIN)", "due": "2026-12-30T20:00:00-06:00"},
            {"id": "c-work", "source": "trello", "title": "Draft syllabus (30m)", "due": "2026-12-30T10:00:00-06:00"},
        ],
        target_date=wed,
        tz_name="America/Chicago",
        excluded_task_titles={"Daily Reset (10 min)"},
        now=datetime(2026, 12, 30, 8, 0, tzinfo=ZoneInfo("America/Chicago")),
    )
    assert [b["taskId"] for b in plan["blocks"]] == ["c-work"]

    async def fake_cal(_cfg, **_kwargs):
        return {"events": []}

    async def fake_trello(_cfg):
        return {
            "cards": [
                {"id": "c-pref", "name": "Evening wind down", "due": "2027-01-04T20:00:00-06:00"},
                {"id": "c-arg", "name": "Morning journal", "due": "2027-01-04T08:00:00-06:00"},
                {"id": "c-keep", "name": "Review grant budget (30m)", "due": "2027-01-04T11:00:00-06:00"},
            ]
        }

    async def fake_rem(_cfg):
        return {"items": []}

    monkeypatch.setattr(entitlements, "require_pro_feature", lambda _cfg, _feat: None)
    monkeypatch.setattr(sync.sync_hub, "get_calendar", fake_cal)
    monkeypatch.setattr(sync.sync_hub, "get_trello", fake_trello)
    monkeypatch.setattr(sync.sync_hub, "get_reminders", fake_rem)
    monkeypatch.setattr(
        preferences,
        "get_preferences",
        lambda groups=None: {
            "items": [
                {"group": "newItems", "key": "unplannable:evening wind down", "value": "Evening wind down"},
                {"group": "newItems", "key": "unplannable:cleared task", "value": None},
            ]
        },
    )

    client = TestClient(server_main.app)
    resp = client.post(
        "/api/v1/timeblocks/organize-day",
        json={
            "date": "2027-01-04",
            "account": "work",
            "calendarId": "primary",
            "excludeTitles": ["Morning Journal"],
        },
    )
    assert resp.status_code == 200
    body = resp.json()
    assert [b["taskId"] for b in body["blocks"]] == ["c-keep"]
