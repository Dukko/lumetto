from __future__ import annotations

import asyncio
import json
import os
from pathlib import Path
from typing import Any

import pytest
from fastapi.testclient import TestClient

from server import config, entitlements
import server.main as main_mod
from server.integrations import ai_agent
from server.integrations.obsidian import ObsidianClient, ObsidianError, invalidate_obsidian_cache
from server.main import app


def _setup_temp_env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> TestClient:
    monkeypatch.setattr(config, "DATA_DIR", tmp_path)
    monkeypatch.setattr(config, "CONFIG_PATH", tmp_path / "config.json")
    monkeypatch.setattr(config, "CACHE_DB_PATH", tmp_path / "cache.db")
    monkeypatch.setattr(config, "PREFERENCES_PATH", tmp_path / "preferences.json")
    monkeypatch.setattr(config, "OBSIDIAN_LINKS_PATH", tmp_path / "obsidian_links.json")
    monkeypatch.setattr(config, "TIMEBLOCKS_PATH", tmp_path / "timeblocks.json")
    monkeypatch.setattr(config, "MIRROR_STATE_PATH", tmp_path / "mirror_state.json")
    monkeypatch.setattr(config, "AUTOPREP_STATE_PATH", tmp_path / "autoprep_state.json")
    monkeypatch.setattr(config, "API_TOKENS_PATH", tmp_path / "api_tokens.json")
    monkeypatch.setattr(config, "TOKENS_PATH", tmp_path / "google_tokens.json")
    config._config_file_cache = None
    monkeypatch.delenv("LUMETTO_EDITION", raising=False)
    monkeypatch.delenv("LUMETTO_PRO_LICENSE", raising=False)
    monkeypatch.setattr(main_mod, "load_config", config.load_config)
    return TestClient(app)


def test_generic_vault_indexes_any_folder_and_enforces_exclusions(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    invalidate_obsidian_cache()
    monkeypatch.setattr(config, "OBSIDIAN_LINKS_PATH", tmp_path / "links.json")

    vault = tmp_path / "MyVault"
    outside = tmp_path / "secret.md"
    outside.write_text("# Outside Secret\nShould never be readable.\n", encoding="utf-8")

    (vault / "Projects" / "Alpha").mkdir(parents=True)
    (vault / "Clients").mkdir(parents=True)
    (vault / "Meeting Notes").mkdir(parents=True)
    (vault / ".obsidian").mkdir(parents=True)
    (vault / "private").mkdir(parents=True)
    (vault / "backups").mkdir(parents=True)
    (vault / "templates").mkdir(parents=True)

    (vault / "README.md").write_text("# Home\nRoot index note.\n", encoding="utf-8")
    (vault / "Projects" / "Alpha" / "Roadmap.md").write_text(
        "---\ntitle: Alpha Roadmap\ntags: [project]\n---\n\nKickoff milestones for Q1.\n",
        encoding="utf-8",
    )
    (vault / "Clients" / "Acme.md").write_text(
        "---\ntitle: Acme Sync\ndate: 2026-12-26\ntags: [meeting]\n---\n\nDiscuss renewal.\n",
        encoding="utf-8",
    )
    (vault / ".obsidian" / "app.md").write_text("# Hidden\n", encoding="utf-8")
    (vault / "private" / "diary.md").write_text("# Private dir\n", encoding="utf-8")
    (vault / "backups" / "old.md").write_text("# Backup\n", encoding="utf-8")
    (vault / "templates" / "tpl.md").write_text("# Template\n", encoding="utf-8")
    (vault / "Projects" / "tax-PRIVATE-2026.md").write_text("# Private filename\n", encoding="utf-8")

    escape_link = vault / "Projects" / "escape.md"
    os.symlink(outside, escape_link)

    obs = ObsidianClient(str(vault), "MyVault")

    health = obs.health()
    assert health["connected"] is True
    assert health["noteCount"] == 3
    assert health["meetingNoteCount"] == 1
    assert "Granola" not in health["detail"]

    root_browse = obs.browse("")
    folder_names = [f["name"] for f in root_browse["folders"]]
    assert folder_names == ["Clients", "Projects"]
    assert [n["relPath"] for n in root_browse["notes"]] == ["README.md"]

    alpha_browse = obs.browse("Projects/Alpha")
    assert [b["name"] for b in alpha_browse["breadcrumbs"]] == ["Vault", "Projects", "Alpha"]
    assert [n["title"] for n in alpha_browse["notes"]] == ["Alpha Roadmap"]

    meetings = obs.search("", scope="meetings")
    assert [m["relPath"] for m in meetings] == ["Clients/Acme.md"]
    notes = obs.search("", scope="notes")
    assert sorted(n["relPath"] for n in notes) == ["Projects/Alpha/Roadmap.md", "README.md"]

    matches = obs.match_for_event("Acme Sync", "2026-12-26")
    assert [m["relPath"] for m in matches["exactMatches"]] == ["Clients/Acme.md"]

    for blocked in (
        ".obsidian/app.md",
        "private/diary.md",
        "backups/old.md",
        "templates/tpl.md",
        "Projects/tax-PRIVATE-2026.md",
        "Projects/escape.md",
        "../secret.md",
    ):
        with pytest.raises(ObsidianError) as exc_info:
            obs.read_note(blocked)
        assert exc_info.value.status_code == 403

    first = obs.create_prep_note(
        title="Q1 Kickoff",
        date_str="2026-12-28",
        account="work",
        body="## Agenda\n- Confirm dates\n",
    )
    assert first["created"] is True
    second = obs.create_prep_note(
        title="Q1 Kickoff",
        date_str="2026-12-28",
        account="work",
        body="## Agenda\n- Should NOT overwrite\n",
    )
    assert second["created"] is False
    assert "Confirm dates" in second["note"]["content"]
    assert "Should NOT overwrite" not in second["note"]["content"]


def test_self_hosted_entitlements_always_grant_all_features():
    ent = entitlements.get_entitlements({})
    assert ent["tier"] == "pro"
    assert ent["licenseActive"] is True
    assert ent["licenseSource"] == "self_hosted"
    assert set(ent["proFeatures"].keys()) == set(entitlements.PRO_FEATURES)
    assert all(ent["proFeatures"].values())
    for feature in entitlements.PRO_FEATURES:
        assert entitlements.has_pro_feature({}, feature) is True
        entitlements.require_pro_feature({}, feature)


class _FakeResp:
    def __init__(self, status_code: int, payload: dict[str, Any]):
        self.status_code = status_code
        self._payload = payload

    def json(self) -> dict[str, Any]:
        return self._payload


class _FakeAsyncClient:
    def __init__(self, responses: list[_FakeResp]):
        self._responses = list(responses)
        self.calls: list[dict[str, Any]] = []

    async def post(self, url: str, headers: dict[str, str], json: dict[str, Any], timeout: float):
        self.calls.append({"url": url, "headers": headers, "json": json})
        return self._responses.pop(0)


def _parse_sse_events(chunks: list[str]) -> list[tuple[str, dict[str, Any]]]:
    events: list[tuple[str, dict[str, Any]]] = []
    for raw in chunks:
        ev_name = ""
        data_line = ""
        for line in raw.strip().splitlines():
            if line.startswith("event: "):
                ev_name = line[7:]
            elif line.startswith("data: "):
                data_line = line[6:]
        if ev_name and data_line:
            events.append((ev_name, json.loads(data_line)))
    return events


def test_anthropic_and_openai_tool_loops(monkeypatch: pytest.MonkeyPatch):
    async def _fake_read_tool(name: str, args: dict[str, Any], cfg: dict[str, Any], sync_hub: Any):
        return f"Read {name}", {"ok": True, "echo": args}

    monkeypatch.setattr(ai_agent, "_run_read_tool", _fake_read_tool)

    # 1. Anthropic multi-round tool_use + propose action + tool_result + final text
    anth_client = _FakeAsyncClient(
        [
            _FakeResp(
                200,
                {
                    "content": [
                        {"type": "text", "text": "Checking your schedule. "},
                        {"type": "tool_use", "id": "tu_1", "name": "find_free_slots", "input": {"days": 2}},
                        {
                            "type": "tool_use",
                            "id": "tu_2",
                            "name": "propose_create_prep_note",
                            "input": {"title": "Sync", "date": "2026-12-28", "body": "## Agenda\n- Hi"},
                        },
                    ]
                },
            ),
            _FakeResp(
                200,
                {"content": [{"type": "text", "text": "Done — please approve the prep note."}]},
            ),
        ]
    )
    monkeypatch.setattr(ai_agent, "get_http_client", lambda: anth_client)

    async def _collect(cfg: dict[str, Any], model: str) -> list[str]:
        return [
            chunk
            async for chunk in ai_agent.stream_agent_chat(
                cfg,
                model=model,
                messages=[{"role": "user", "content": "Help me prep"}],
            )
        ]

    anth_events = _parse_sse_events(
        asyncio.run(
            _collect(
                {
                    "ai_provider": "anthropic",
                    "ai_api_key": "sk-ant-test",
                    "ai_api_base_url": "https://api.anthropic.com/v1",
                    "timezone": "UTC",
                },
                "claude-sonnet-4-5",
            )
        )
    )
    assert [e[0] for e in anth_events] == ["delta", "tool", "action", "delta", "done"]
    assert anth_events[1][1]["name"] == "find_free_slots"
    assert anth_events[2][1]["tool"] == "propose_create_prep_note"
    second_req = anth_client.calls[1]["json"]
    assert second_req["messages"][-1]["role"] == "user"
    tool_results = second_req["messages"][-1]["content"]
    assert [tr["tool_use_id"] for tr in tool_results] == ["tu_1", "tu_2"]

    # 2. OpenAI multi-round tool_calls + final text
    oai_client = _FakeAsyncClient(
        [
            _FakeResp(
                200,
                {
                    "choices": [
                        {
                            "message": {
                                "content": None,
                                "tool_calls": [
                                    {
                                        "id": "call_1",
                                        "type": "function",
                                        "function": {
                                            "name": "list_trello_cards",
                                            "arguments": "{}",
                                        },
                                    }
                                ],
                            }
                        }
                    ]
                },
            ),
            _FakeResp(
                200,
                {"choices": [{"message": {"content": "You have 0 urgent cards."}}]},
            ),
        ]
    )
    monkeypatch.setattr(ai_agent, "get_http_client", lambda: oai_client)
    oai_events = _parse_sse_events(
        asyncio.run(
            _collect(
                {
                    "ai_provider": "openai",
                    "ai_api_key": "sk-oai-test",
                    "ai_api_base_url": "https://api.openai.com/v1",
                    "timezone": "UTC",
                },
                "gpt-4o-mini",
            )
        )
    )
    assert [e[0] for e in oai_events] == ["tool", "delta", "done"]
    assert oai_events[0][1]["name"] == "list_trello_cards"


def test_calendar_defaults_and_preferences_since_paging(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    client = _setup_temp_env(tmp_path, monkeypatch)

    seen_accounts: list[str] = []

    async def _fake_get_calendar(cfg, *, start_iso, end_iso, accounts, **_kwargs):
        seen_accounts.extend(accounts)
        return {"events": [], "errors": {}}

    monkeypatch.setattr(main_mod.sync_hub, "get_calendar", _fake_get_calendar)
    r_cal = client.get("/api/v1/calendar/events")
    assert r_cal.status_code == 200
    assert seen_accounts == ["personal", "work"]

    r_patch1 = client.patch(
        "/api/v1/preferences",
        json={
            "device": "web",
            "items": [
                {
                    "group": "newItems",
                    "key": "contextMode",
                    "value": "focus",
                    "updatedAt": "2026-12-25T10:00:00Z",
                }
            ],
        },
    )
    assert r_patch1.status_code == 200
    v1 = r_patch1.json()["version"]

    r_patch2 = client.patch(
        "/api/v1/preferences",
        json={
            "device": "mac",
            "items": [
                {
                    "group": "calendars",
                    "key": "work/primary",
                    "value": True,
                    "updatedAt": "2026-12-25T10:05:00Z",
                }
            ],
        },
    )
    assert r_patch2.status_code == 200
    v2 = r_patch2.json()["version"]
    assert v2 > v1

    r_since = client.get(f"/api/v1/preferences?since={v1}")
    assert r_since.status_code == 200
    items = r_since.json()["items"]
    assert len(items) == 1
    assert items[0]["group"] == "calendars"
    assert items[0]["key"] == "work/primary"
    assert items[0]["value"] is True


def test_skykeep_disabled_by_default_and_opt_in_flow(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    from server.integrations import gcal, skykeep

    client = _setup_temp_env(tmp_path, monkeypatch)
    monkeypatch.delenv("LUMETTO_SKYKEEP_BIN", raising=False)
    skykeep.invalidate_health_cache()
    main_mod.sync_hub.cache.delete_prefix("reminders:")
    main_mod.sync_hub.cache.delete_prefix("icloud:")
    main_mod.sync_hub.cache.delete_prefix("calendar:")

    # 1. Default (disabled): zero subprocesses, clean responses, writes return 501
    r_health = client.get("/api/v1/reminders/health")
    assert r_health.status_code == 200
    assert r_health.json()["status"] == "disabled"
    assert r_health.json()["configured"] is False

    r_rems = client.get("/api/v1/reminders")
    assert r_rems.status_code == 200
    assert r_rems.json()["items"] == []
    assert r_rems.json()["configured"] is False
    assert r_rems.json()["source"] == "eventkit"

    assert client.post("/api/v1/reminders", json={"title": "Test"}).status_code == 501
    assert client.patch("/api/v1/reminders/r1", json={"completed": True}).status_code == 501
    assert client.delete("/api/v1/reminders/r1").status_code == 501

    async def _fake_gcal_list_calendars(**_kwargs):
        return {"calendars": [{"id": "primary", "account": "work", "name": "Work", "color": "#d49a3a"}], "errors": {}}

    async def _fake_gcal_list_events(**_kwargs):
        return {"events": [], "sources": {"work": "google"}, "errors": {}}

    monkeypatch.setattr(gcal, "list_calendars", _fake_gcal_list_calendars)
    monkeypatch.setattr(gcal, "list_events", _fake_gcal_list_events)

    r_cals_off = client.get("/api/v1/calendar/calendars?icloud=1")
    assert r_cals_off.status_code == 200
    assert [c["account"] for c in r_cals_off.json()["calendars"]] == ["work"]

    # 2. Opted in via LUMETTO_SKYKEEP_BIN
    fake_bin = tmp_path / "fake-skykeep"
    fake_bin.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    fake_bin.chmod(0o755)
    monkeypatch.setenv("LUMETTO_SKYKEEP_BIN", str(fake_bin))
    skykeep.invalidate_health_cache()
    main_mod.sync_hub.cache.delete_prefix("reminders:")
    main_mod.sync_hub.cache.delete_prefix("icloud:")
    main_mod.sync_hub.cache.delete_prefix("calendar:")

    monkeypatch.setattr(
        skykeep.SkyKeepClient,
        "get_reminders",
        lambda self: {
            "lists": [{"id": "l1", "title": "Personal"}],
            "items": [{"id": "r1", "title": "Buy milk", "listId": "l1", "completed": False, "source": "skykeep"}],
            "source": "skykeep",
            "configured": True,
        },
    )
    monkeypatch.setattr(
        skykeep.SkyKeepClient,
        "create_reminder",
        lambda self, **kw: {"id": "r2", "title": kw["title"], "completed": False, "source": "skykeep"},
    )
    edit_calls: list[tuple[str, dict]] = []
    delete_calls: list[str] = []

    monkeypatch.setattr(
        skykeep.SkyKeepClient,
        "set_completed",
        lambda self, rid, done: {"id": rid, "completed": done, "source": "skykeep"},
    )
    monkeypatch.setattr(
        skykeep.SkyKeepClient,
        "edit_reminder",
        lambda self, rid, **kw: edit_calls.append((rid, kw)) or {"id": rid, **kw, "source": "skykeep"},
    )
    monkeypatch.setattr(
        skykeep.SkyKeepClient,
        "delete_reminder",
        lambda self, rid: delete_calls.append(rid) or {"id": rid, "deleted": True, "source": "skykeep"},
    )
    monkeypatch.setattr(
        skykeep.SkyKeepClient,
        "get_calendars",
        lambda self: [{"id": "ic1", "account": "icloud", "name": "Home", "color": "#4f8df5", "readOnly": True}],
    )
    monkeypatch.setattr(
        skykeep.SkyKeepClient,
        "get_events",
        lambda self, days=35, calendars=None: {
            "calendars": [{"id": "ic1", "account": "icloud", "name": "Home", "color": "#4f8df5", "readOnly": True}],
            "events": [
                {
                    "id": "e_ic1",
                    "account": "icloud",
                    "calendarId": "ic1",
                    "calendarName": "Home",
                    "summary": "Dinner",
                    "start": "2026-12-26T19:00:00+00:00",
                    "end": "2026-12-26T20:00:00+00:00",
                    "allDay": False,
                    "source": "skykeep",
                    "readOnly": True,
                }
            ],
            "fetchedDays": days,
        },
    )

    r_rems_on = client.get("/api/v1/reminders")
    assert r_rems_on.status_code == 200
    assert r_rems_on.json()["source"] == "skykeep"
    assert r_rems_on.json()["items"][0]["id"] == "r1"

    r_create = client.post("/api/v1/reminders", json={"title": "Call mom"})
    assert r_create.status_code == 201
    assert r_create.json()["id"] == "r2"

    assert client.patch("/api/v1/reminders/r1", json={"completed": True}).status_code == 200
    assert client.patch("/api/v1/reminders/r1", json={}).status_code == 400

    r_edit = client.patch(
        "/api/v1/reminders/r1",
        json={"title": "Rename", "notes": "Updated", "due": "2026-12-28", "allDay": True, "flagged": True, "priority": 1, "listId": "l1"},
    )
    assert r_edit.status_code == 200
    assert edit_calls[-1][0] == "r1"
    assert edit_calls[-1][1] == {
        "title": "Rename",
        "notes": "Updated",
        "due_iso": "2026-12-28",
        "all_day": True,
        "flagged": True,
        "priority": 1,
        "list_id": "l1",
    }

    r_combo = client.patch("/api/v1/reminders/r1", json={"title": "Finish", "completed": True})
    assert r_combo.status_code == 200
    assert r_combo.json()["completed"] is True
    assert r_combo.json()["title"] == "Finish"

    r_del = client.delete("/api/v1/reminders/r1")
    assert r_del.status_code == 200
    assert r_del.json()["ok"] is True
    assert r_del.json()["deleted"] is True
    assert delete_calls == ["r1"]

    # iCloud omitted unless icloud=1 is explicitly requested
    r_cals_no_ic = client.get("/api/v1/calendar/calendars")
    assert r_cals_no_ic.status_code == 200
    assert [c["account"] for c in r_cals_no_ic.json()["calendars"]] == ["work"]

    r_cals_ic = client.get("/api/v1/calendar/calendars?icloud=1")
    assert r_cals_ic.status_code == 200
    assert sorted(c["account"] for c in r_cals_ic.json()["calendars"]) == ["icloud", "work"]

    r_evs_ic = client.get("/api/v1/calendar/events?icloud=1&start=2026-12-25T00:00:00Z&end=2026-12-30T00:00:00Z")
    assert r_evs_ic.status_code == 200
    assert [e["id"] for e in r_evs_ic.json()["events"]] == ["e_ic1"]
    assert r_evs_ic.json()["sources"]["icloud"] == "skykeep"

    r_evs_no_ic = client.get("/api/v1/calendar/events?start=2026-12-25T00:00:00Z&end=2026-12-30T00:00:00Z")
    assert r_evs_no_ic.status_code == 200
    assert r_evs_no_ic.json()["events"] == []


def test_skykeep_edit_and_delete_cli_args(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    import subprocess
    from server.integrations.skykeep import SkyKeepClient, SkyKeepError

    fake_bin = tmp_path / "skykeep"
    fake_bin.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    fake_bin.chmod(0o755)
    sk = SkyKeepClient(str(fake_bin), "UTC")

    seen: list[list[str]] = []

    def _fake_run(self, args: list[str]) -> subprocess.CompletedProcess[str]:
        seen.append(list(args))
        return subprocess.CompletedProcess(args=[str(fake_bin), *args], returncode=0, stdout="", stderr="")

    monkeypatch.setattr(SkyKeepClient, "_run", _fake_run)

    # Full edit with all supported flags
    res = sk.edit_reminder(
        "R1",
        title="Call bank",
        notes="Bring ID",
        due_iso="2026-12-28",
        all_day=True,
        flagged=True,
        priority=1,
        list_id="L2",
    )
    assert res["id"] == "R1"
    assert res["priority"] == 1
    assert seen[-1] == [
        "--edit-reminder=R1",
        "--title=Call bank",
        "--notes=Bring ID",
        "--due=1798416000",
        "--all-day",
        "--flagged",
        "--priority=1",
        "--list=L2",
    ]

    # Clear notes & due, unflag, no-all-day, and title starting with '--'
    res_clear = sk.edit_reminder(
        "R2",
        title="--dash",
        notes="",
        due_iso=None,
        all_day=False,
        flagged=False,
    )
    assert res_clear["due"] is None
    assert res_clear["notes"] == ""
    assert seen[-1] == [
        "--edit-reminder=R2",
        "--title=--dash",
        "--clear-notes",
        "--clear-due",
        "--no-all-day",
        "--unflagged",
    ]

    # Delete reminder
    res_del = sk.delete_reminder("R4")
    assert res_del == {"id": "R4", "deleted": True, "source": "skykeep"}
    assert seen[-1] == ["--delete-reminder=R4"]

    # Validation errors match Skykeep CLI constraints
    for bad_call in [
        lambda: sk.edit_reminder("R1"),
        lambda: sk.edit_reminder("R1", title="   "),
        lambda: sk.edit_reminder("R1", due_iso=None, all_day=True),
        lambda: sk.edit_reminder("R1", priority=3),
        lambda: sk.edit_reminder("  ", title="Hi"),
        lambda: sk.delete_reminder("   "),
    ]:
        with pytest.raises(SkyKeepError) as exc:
            bad_call()
        assert exc.value.status_code == 400

    # Auth & CLI failure exit codes
    monkeypatch.setattr(
        SkyKeepClient,
        "_run",
        lambda self, args: subprocess.CompletedProcess(args=args, returncode=2, stdout="", stderr="no library"),
    )
    with pytest.raises(SkyKeepError) as exc_auth:
        sk.delete_reminder("R4")
    assert exc_auth.value.status_code == 409
    assert exc_auth.value.code == "needs_auth"

    monkeypatch.setattr(
        SkyKeepClient,
        "_run",
        lambda self, args: subprocess.CompletedProcess(args=args, returncode=1, stdout="", stderr="unknown flag"),
    )
    with pytest.raises(SkyKeepError) as exc_cli:
        sk.edit_reminder("R4", title="New")
    assert exc_cli.value.status_code == 502
    assert exc_cli.value.code == "cli_error"


def test_skykeep_wait_for_reminder_sync_and_live_cache_priming(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    from server.integrations import skykeep

    client = _setup_temp_env(tmp_path, monkeypatch)
    fake_bin = tmp_path / "skykeep"
    fake_bin.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    fake_bin.chmod(0o755)
    monkeypatch.setenv("LUMETTO_SKYKEEP_BIN", str(fake_bin))
    monkeypatch.setattr(main_mod, "_SKYKEEP_SETTLE_DELAYS", (0.0, 0.0, 0.0))
    skykeep.invalidate_health_cache()
    main_mod.sync_hub.cache.delete_prefix("reminders:")

    state: dict[str, Any] = {
        "items": [
            {
                "id": "r1",
                "listId": "l1",
                "listTitle": "Personal",
                "title": "Old title",
                "notes": "",
                "due": None,
                "allDay": False,
                "flagged": False,
                "priority": 0,
                "completed": False,
                "bucket": "anytime",
                "source": "skykeep",
                "readOnly": False,
            }
        ],
        "pending_edit": None,
        "pending_edit_delay": 0,
        "pending_complete": None,
        "pending_complete_delay": 0,
        "pending_delete": None,
        "pending_delete_delay": 0,
        "reads": 0,
    }

    def _fake_get_reminders(self) -> dict[str, Any]:
        state["reads"] += 1
        if state["pending_edit"] is not None:
            if state["pending_edit_delay"] > 0:
                state["pending_edit_delay"] -= 1
            else:
                patch = state["pending_edit"]
                state["pending_edit"] = None
                for it in state["items"]:
                    if it["id"] == "r1":
                        it.update(patch)
        if state["pending_complete"] is not None:
            if state["pending_complete_delay"] > 0:
                state["pending_complete_delay"] -= 1
            else:
                rid = state["pending_complete"]
                state["pending_complete"] = None
                state["items"] = [it for it in state["items"] if it["id"] != rid]
        if state["pending_delete"] is not None:
            if state["pending_delete_delay"] > 0:
                state["pending_delete_delay"] -= 1
            else:
                rid = state["pending_delete"]
                state["pending_delete"] = None
                state["items"] = [it for it in state["items"] if it["id"] != rid]
        return {
            "lists": [{"id": "l1", "title": "Personal"}, {"id": "l2", "title": "Work"}],
            "items": [dict(it) for it in state["items"]],
            "source": "skykeep",
            "configured": True,
        }

    def _fake_edit(self, rid: str, **kw: Any) -> dict[str, Any]:
        patch: dict[str, Any] = {}
        if "title" in kw:
            patch["title"] = kw["title"]
        if "notes" in kw:
            patch["notes"] = kw["notes"]
        if "due_iso" in kw:
            patch["due"] = kw["due_iso"]
        if "all_day" in kw:
            patch["allDay"] = kw["all_day"]
        if "flagged" in kw:
            patch["flagged"] = kw["flagged"]
        if "priority" in kw:
            patch["priority"] = kw["priority"]
        if "list_id" in kw:
            patch["listId"] = kw["list_id"]
        state["pending_edit"] = patch
        state["pending_edit_delay"] = 1
        return {"id": rid, **patch, "source": "skykeep"}

    def _fake_complete(self, rid: str, completed: bool) -> dict[str, Any]:
        if completed:
            state["pending_complete"] = rid
            state["pending_complete_delay"] = 1
        return {"id": rid, "completed": completed, "source": "skykeep"}

    def _fake_delete(self, rid: str) -> dict[str, Any]:
        state["pending_delete"] = rid
        state["pending_delete_delay"] = 1
        return {"id": rid, "deleted": True, "source": "skykeep"}

    monkeypatch.setattr(skykeep.SkyKeepClient, "get_reminders", _fake_get_reminders)
    monkeypatch.setattr(skykeep.SkyKeepClient, "edit_reminder", _fake_edit)
    monkeypatch.setattr(skykeep.SkyKeepClient, "set_completed", _fake_complete)
    monkeypatch.setattr(skykeep.SkyKeepClient, "delete_reminder", _fake_delete)

    # 1. Edit retries until reflected and primes reminders:all cache
    r_edit = client.patch(
        "/api/v1/reminders/r1",
        json={
            "title": "New title",
            "notes": "Bring laptop",
            "due": "2026-12-28",
            "allDay": True,
            "flagged": True,
            "priority": 1,
            "listId": "l2",
        },
    )
    assert r_edit.status_code == 200
    assert state["reads"] == 2
    reads_after_edit = state["reads"]
    r_cached = client.get("/api/v1/reminders")
    assert r_cached.status_code == 200
    assert state["reads"] == reads_after_edit
    item = r_cached.json()["items"][0]
    assert item["title"] == "New title"
    assert item["notes"] == "Bring laptop"
    assert item["due"] == "2026-12-28"
    assert item["allDay"] is True
    assert item["flagged"] is True
    assert item["priority"] == 1
    assert item["listId"] == "l2"

    # 2. Completion settles and primes cache
    r_comp = client.patch("/api/v1/reminders/r1", json={"completed": True})
    assert r_comp.status_code == 200
    reads_after_comp = state["reads"]
    assert reads_after_comp == reads_after_edit + 2
    assert client.get("/api/v1/reminders").json()["items"] == []
    assert state["reads"] == reads_after_comp

    # 3. Re-seed item, verify delete settles and primes cache
    state["items"] = [{"id": "r2", "listId": "l1", "title": "To delete", "source": "skykeep"}]
    r_del = client.delete("/api/v1/reminders/r2")
    assert r_del.status_code == 200
    reads_after_del = state["reads"]
    assert reads_after_del == reads_after_comp + 2
    assert client.get("/api/v1/reminders").json()["items"] == []
    assert state["reads"] == reads_after_del

    # 4. needs_auth during settle propagates as HTTP 409
    def _auth_fail(self) -> dict[str, Any]:
        raise skykeep.SkyKeepError("No SkyKeep library signed in yet.", status_code=409, code="needs_auth")

    monkeypatch.setattr(skykeep.SkyKeepClient, "get_reminders", _auth_fail)
    r_patch_409 = client.patch("/api/v1/reminders/r1", json={"title": "Blocked"})
    assert r_patch_409.status_code == 409
    r_del_409 = client.delete("/api/v1/reminders/r1")
    assert r_del_409.status_code == 409


def test_skykeep_connections_and_overview_report_live_health(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    import subprocess
    from server.integrations import skykeep

    client = _setup_temp_env(tmp_path, monkeypatch)
    fake_bin = tmp_path / "skykeep"
    fake_bin.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    fake_bin.chmod(0o755)
    monkeypatch.setenv("LUMETTO_SKYKEEP_BIN", str(fake_bin))
    skykeep.invalidate_health_cache()
    main_mod.sync_hub.cache.delete_prefix("reminders:")

    calls: list[list[str]] = []

    def _fake_run(self, args: list[str]) -> subprocess.CompletedProcess[str]:
        calls.append(list(args))
        if args == ["--reminder-lists"]:
            return subprocess.CompletedProcess(
                args=args,
                returncode=0,
                stdout=json.dumps([{"id": "l1", "title": "Personal"}]),
                stderr="",
            )
        if args == ["--reminders", "l1"]:
            return subprocess.CompletedProcess(
                args=args,
                returncode=0,
                stdout=json.dumps([]),
                stderr="",
            )
        return subprocess.CompletedProcess(args=args, returncode=0, stdout="[]", stderr="")

    monkeypatch.setattr(skykeep.SkyKeepClient, "_run", _fake_run)

    r_conn = client.get("/api/v1/settings/connections")
    assert r_conn.status_code == 200
    sk_status = r_conn.json()["skykeep"]
    assert sk_status["connected"] is True
    assert sk_status["status"] == "connected"
    assert sk_status["listCount"] == 1
    assert calls == [["--reminder-lists"]]

    # refresh=1 invalidates cache and re-runs health probe
    r_conn_refresh = client.get("/api/v1/settings/connections?refresh=1")
    assert r_conn_refresh.status_code == 200
    assert r_conn_refresh.json()["skykeep"]["connected"] is True
    assert len(calls) == 2

    # Even with an empty health cache, overview derives connected status from cached reminders payload
    skykeep.invalidate_health_cache()
    main_mod.sync_hub.cache.set(
        "reminders:all",
        {
            "lists": [{"id": "l1", "title": "Personal"}],
            "items": [],
            "source": "skykeep",
            "configured": True,
        },
    )
    r_overview = client.get("/api/v1/overview?days=3")
    assert r_overview.status_code == 200
    ov_sk = r_overview.json()["status"]["skykeep"]
    assert ov_sk["connected"] is True
    assert ov_sk["status"] == "connected"


def test_skykeep_sidecar_dockerfile_pins_v0_4_1_checksums():
    dockerfile = (Path(__file__).resolve().parent.parent / "skykeep-sidecar" / "Dockerfile").read_text(encoding="utf-8")
    assert "SKYKEEP_VERSION=0.4.1" in dockerfile
    assert "5568f40093d753bdd3ed7ec2b52d00e0039c682e76d4f0a546e46eaf46780d9c" in dockerfile
    assert "acdc80aeb975c2a34710d078576c8cd7df030b788ea1a2d7d8b0915c973820d5" in dockerfile
    assert "sha256sum -c -" in dockerfile
    assert "v0.2.1" not in dockerfile
