from __future__ import annotations

import asyncio
from pathlib import Path
from typing import Any

from fastapi.testclient import TestClient

from server import config, granola_sync, main
from server.integrations import granola
from server.integrations.obsidian import (
    GRANOLA_BLOCK_END,
    GRANOLA_BLOCK_START,
    ObsidianClient,
    extract_original_prep_body,
    format_for_granola_markdown,
)


class _DummySyncHub:
    def __init__(self) -> None:
        self.events: list[tuple[str, str]] = []

    def broadcast(self, channel: str, action: str = "", **_kwargs: Any) -> None:
        self.events.append((channel, action))


def _isolate_env(tmp_path: Path, monkeypatch) -> Path:
    data_dir = tmp_path / ".data"
    data_dir.mkdir(parents=True, exist_ok=True)
    vault_dir = tmp_path / "vault"
    (vault_dir / "Meeting Notes").mkdir(parents=True, exist_ok=True)

    monkeypatch.setattr(config, "DATA_DIR", data_dir)
    monkeypatch.setattr(config, "CONFIG_PATH", data_dir / "config.json")
    monkeypatch.setattr(config, "TOKENS_PATH", data_dir / "google_tokens.json")
    monkeypatch.setattr(config, "OBSIDIAN_LINKS_PATH", data_dir / "obsidian_links.json")
    monkeypatch.setattr(config, "AUTOPREP_STATE_PATH", data_dir / "autoprep_state.json")
    monkeypatch.setattr(config, "GRANOLA_TOKENS_PATH", data_dir / "granola_tokens.json")
    monkeypatch.setattr(config, "GRANOLA_STATE_PATH", data_dir / "granola_state.json")
    monkeypatch.setattr(config, "_config_file_cache", None)
    config.save_config_updates(
        {
            "obsidian_vault_path": str(vault_dir),
            "obsidian_vault_name": "TestVault",
            "timezone": "America/Chicago",
        }
    )
    return vault_dir


def test_parse_search_and_get_meetings_handles_upcoming_and_unescaped_xml():
    search_xml = """<pagination has_more="false" completion_status="exhausted" />

Prose preamble before data.

<upcoming_meetings count="1">
<upcoming_meeting id="evt_abc" title="Future Meeting" meeting_at="2026-12-30T14:00:00-06:00" url="https://notes.granola.ai/d/not_future?utm_source=mcp" />
</upcoming_meetings>

<meetings_data count="1">
<meeting id="not_123" title="Residency &amp; Funding Check-in" meeting_at="2026-12-29T10:00:00-06:00" ends_at="2026-12-29T10:30:00-06:00" updated_at="2026-12-29T10:45:00Z" url="https://notes.granola.ai/d/not_123?utm_source=mcp" organizer="alex@example.org" calendar_event_id="cal_evt_1_20261229T160000Z">
<known_participants>
Alex (alex@example.org), Pat (pat@example.org)
</known_participants>
<note_headers>
Funding Outlook
Next Steps
</note_headers>
</meeting>
</meetings_data>"""

    parsed = granola.parse_search_meetings_response(search_xml)
    assert parsed["pagination"]["hasMore"] is False
    assert len(parsed["meetings"]) == 1
    m = parsed["meetings"][0]
    assert m["id"] == "not_123"
    assert m["title"] == "Residency & Funding Check-in"
    assert m["url"] == "https://notes.granola.ai/d/not_123"
    assert m["calendar_event_id"] == "cal_evt_1_20261229T160000Z"
    assert m["note_headers"] == ["Funding Outlook", "Next Steps"]

    detail_xml = """<meetings_data count="2">
<meeting id="not_123" title="Residency &amp; Funding Check-in" meeting_at="2026-12-29T10:00:00-06:00" updated_at="2026-12-29T10:45:00Z" url="https://notes.granola.ai/d/not_123?utm_source=mcp" calendar_event_id="cal_evt_1">
<private_notes status="empty" />
<summary>
### Decisions
- Budget < $50k & approved for Spring
- Follow up with Alex
</summary>
<known_participants>Alex, Pat</known_participants>
</meeting>
<meeting id="not_456" title="1:1 Prep" meeting_at="2026-12-29T12:00:00-06:00" updated_at="2026-12-29T12:30:00Z">
<private_notes status="ok">Asked about Q1 timeline</private_notes>
<summary>Reviewed Q1 goals.</summary>
</meeting>
</meetings_data>"""

    details = granola.parse_get_meetings_response(detail_xml)
    assert len(details) == 2
    assert details[0]["private_notes"] == ""
    assert "Budget < $50k & approved" in details[0]["summary"]
    assert details[0]["url"] == "https://notes.granola.ai/d/not_123"
    assert details[1]["private_notes"] == "Asked about Q1 timeline"
    assert details[1]["url"] == "https://notes.granola.ai/d/not_456"


def test_format_for_granola_and_merge_idempotency(tmp_path: Path, monkeypatch):
    vault_dir = _isolate_env(tmp_path, monkeypatch)
    obs = ObsidianClient(str(vault_dir), "TestVault")
    res = obs.create_prep_note(
        title="Weekly Sync",
        date_str="2026-12-29",
        account="work",
        item_key="event:work:ev1",
        body="## Context\n- Discuss Q1 staffing\n\n## Key Questions\n- Is budget finalized?\n",
    )
    rel = res["note"]["relPath"]

    formatted = format_for_granola_markdown(
        "---\ntitle: Weekly Sync\ntags:\n  - meeting-prep\n---\n\n### Subheading\n| Col A | Col B |\n| --- | --- |\n| 1 | 2 |\n"
        f"{GRANOLA_BLOCK_START}\nBody\n{GRANOLA_BLOCK_END}\n> [!note]- Pre-meeting prep\n> - Old bullet"
    )
    assert "meeting-prep" not in formatted
    assert GRANOLA_BLOCK_START not in formatted
    assert "## Subheading" in formatted
    assert "- Col A — Col B" in formatted
    assert "- 1 — 2" in formatted
    assert "## Pre-meeting prep" in formatted
    assert "- Old bullet" in formatted

    # First merge wraps original prep in collapsed callout and updates frontmatter
    obs.merge_granola_note(
        rel,
        granola_id="not_sync1",
        granola_url="https://notes.granola.ai/d/not_sync1",
        synced_at="2026-12-29T17:00:00Z",
        merged_markdown="## Summary\n\nAligned on Q1 staffing.",
        mode="condense",
        item_key="event:work:ev1",
    )
    note_after_first = obs.read_note(rel)
    assert note_after_first["granolaId"] == "not_sync1"
    assert note_after_first["granolaUrl"] == "https://notes.granola.ai/d/not_sync1"
    assert "granola-synced" in note_after_first["tags"]
    assert "meeting-prep" in note_after_first["tags"]
    assert "> [!note]- Pre-meeting prep" in note_after_first["content"]
    assert "> - Is budget finalized?" in note_after_first["content"]

    raw_first = (vault_dir / rel).read_text(encoding="utf-8")
    assert "Is budget finalized?" in extract_original_prep_body(raw_first)
    assert "Aligned on Q1 staffing." not in extract_original_prep_body(raw_first)

    # Simulate user adding manual notes outside the Lumetto marker block
    (vault_dir / rel).write_text(raw_first + "\n## Personal Follow-up\n- Send thank-you note\n", encoding="utf-8")

    # Second merge must replace ONLY the marker block and keep manual edits + prep callout intact
    obs.merge_granola_note(
        rel,
        granola_id="not_sync1",
        granola_url="https://notes.granola.ai/d/not_sync1",
        synced_at="2026-12-29T18:00:00Z",
        merged_markdown="## Summary\n\nUpdated summary v2.",
        mode="merge",
    )
    note_after_second = obs.read_note(rel)
    assert "Updated summary v2." in note_after_second["content"]
    assert "Aligned on Q1 staffing." not in note_after_second["content"]
    assert "## Personal Follow-up" in note_after_second["content"]
    assert "Send thank-you note" in note_after_second["content"]
    assert "> [!note]- Pre-meeting prep" in note_after_second["content"]


def test_run_granola_sync_matching_dry_run_and_fallback(tmp_path: Path, monkeypatch):
    vault_dir = _isolate_env(tmp_path, monkeypatch)
    obs = ObsidianClient(str(vault_dir), "TestVault")
    prep = obs.create_prep_note(
        title="Program Review",
        date_str="2026-12-29",
        account="work",
        item_key="event:work:cal_exact",
        body="## Key Questions\n- Confirm spring start date\n",
    )
    exact_rel = prep["note"]["relPath"]

    title_prep = obs.create_prep_note(
        title="Advisor Check In",
        date_str="2026-12-29",
        account="work",
        body="## Agenda\n- Thesis timeline\n",
    )
    title_rel = title_prep["note"]["relPath"]

    class _FakeMCP:
        async def search_meetings(self, **_kwargs: Any) -> dict[str, Any]:
            return {
                "pagination": {"hasMore": False, "nextCursor": ""},
                "meetings": [
                    {"id": "not_exact", "title": "Renamed Meeting", "updated_at": "2026-12-29T16:00:00Z"},
                    {"id": "not_title", "title": "Advisor Check In", "updated_at": "2026-12-29T16:05:00Z"},
                    {"id": "not_empty", "title": "In Progress Call", "updated_at": "2026-12-29T16:10:00Z"},
                    {"id": "not_unprepped", "title": "Ad Hoc Chat", "updated_at": "2026-12-29T16:15:00Z"},
                ],
            }

        async def get_meetings(self, meeting_ids: list[str]) -> list[dict[str, Any]]:
            catalog = {
                "not_exact": {
                    "id": "not_exact",
                    "title": "Renamed Meeting",
                    "meeting_at": "2026-12-29T10:00:00-06:00",
                    "updated_at": "2026-12-29T16:00:00Z",
                    "url": "https://notes.granola.ai/d/not_exact",
                    "calendar_event_id": "cal_exact_20261229T160000Z",
                    "summary": "### Key Point\nSpring start date is Jan 19.",
                    "private_notes": "Confirmed with Danaya",
                    "participants": ["Danaya"],
                },
                "not_title": {
                    "id": "not_title",
                    "title": "Advisor Check In",
                    "meeting_at": "2026-12-29T11:00:00-06:00",
                    "updated_at": "2026-12-29T16:05:00Z",
                    "url": "https://notes.granola.ai/d/not_title",
                    "calendar_event_id": "",
                    "summary": "Draft chapter 2 by Feb 1.",
                    "private_notes": "",
                    "participants": ["Advisor"],
                },
                "not_empty": {
                    "id": "not_empty",
                    "title": "In Progress Call",
                    "meeting_at": "2026-12-29T13:00:00-06:00",
                    "updated_at": "2026-12-29T16:10:00Z",
                    "summary": "",
                    "private_notes": "",
                },
                "not_unprepped": {
                    "id": "not_unprepped",
                    "title": "Ad Hoc Chat",
                    "meeting_at": "2026-12-29T14:00:00-06:00",
                    "updated_at": "2026-12-29T16:15:00Z",
                    "calendar_event_id": "cal_adhoc",
                    "summary": "Quick sync on lab equipment.",
                    "private_notes": "",
                },
            }
            return [catalog[mid] for mid in meeting_ids if mid in catalog]

    hub = _DummySyncHub()
    cfg = config.load_config()
    cfg["granola_sync_mode"] = "condense"
    cfg["granola_create_if_missing"] = False

    # Dry run leaves files untouched
    dry = asyncio.run(granola_sync.run_granola_sync(cfg, sync_hub=hub, dry_run=True, mcp_client=_FakeMCP()))
    assert len(dry["matched"]) == 2
    assert {m["relPath"] for m in dry["matched"]} == {exact_rel, title_rel}
    reasons = {s["id"]: s["reason"] for s in dry["skipped"]}
    assert reasons["not_empty"] == "no_summary"
    assert reasons["not_unprepped"] == "no_prep_note"
    assert obs.read_note(exact_rel)["granolaId"] == ""

    # Condense mode falls back to direct merge cleanly if AI errors
    cfg["ai_api_key"] = "test-key"

    async def _fail_condense(*_args, **_kwargs):
        raise RuntimeError("boom")

    monkeypatch.setattr(granola_sync, "_condense_with_ai", _fail_condense)
    res = asyncio.run(granola_sync.run_granola_sync(cfg, sync_hub=hub, dry_run=False, mcp_client=_FakeMCP()))
    assert len(res["synced"]) == 2
    assert all(s["fallbackMerge"] is True and s["mode"] == "merge" for s in res["synced"])
    assert ("obsidian", "granola_synced") in hub.events
    assert "Spring start date is Jan 19." in obs.read_note(exact_rel)["content"]
    assert "Confirmed with Danaya" in obs.read_note(exact_rel)["content"]
    assert "Draft chapter 2 by Feb 1." in obs.read_note(title_rel)["content"]

    # Condense mode with working AI writes condensed Markdown
    async def _ok_condense(*_args, **_kwargs):
        return "## Summary\n- Condensed spring start decision.\n\n## Action Items\n- [ ] Share Jan 19 schedule"

    monkeypatch.setattr(granola_sync, "_condense_with_ai", _ok_condense)
    cfg["granola_create_if_missing"] = True
    res2 = asyncio.run(granola_sync.run_granola_sync(cfg, sync_hub=hub, dry_run=False, force=True, mcp_client=_FakeMCP()))
    assert len(res2["synced"]) == 3
    assert "Condensed spring start decision." in obs.read_note(exact_rel)["content"]
    created_adhoc = [s for s in res2["synced"] if s["id"] == "not_unprepped"][0]
    assert created_adhoc["createdNew"] is True
    assert Path(vault_dir / created_adhoc["relPath"]).is_file()


def test_granola_routes_and_callback_exempt(tmp_path: Path, monkeypatch):
    _isolate_env(tmp_path, monkeypatch)
    config.save_config_updates({"require_api_token": True})

    with TestClient(main.app) as client:
        # Callback must bypass Bearer token requirement and redirect safely on error
        cb = client.get("/api/v1/auth/granola/callback?error=access_denied", follow_redirects=False)
        assert cb.status_code == 302
        assert cb.headers["location"] == "/?auth_error=access_denied"

        # Protected endpoints still enforce Bearer token when enabled
        denied = client.get("/api/v1/granola/config")
        assert denied.status_code == 401

        config.save_config_updates({"require_api_token": False})
        cfg_resp = client.get("/api/v1/granola/config")
        assert cfg_resp.status_code == 200
        assert cfg_resp.json()["connected"] is False
        assert cfg_resp.json()["syncMode"] == "condense"

        upd = client.post(
            "/api/v1/granola/config",
            json={
                "syncEnabled": True,
                "syncMode": "merge",
                "createIfMissing": True,
                "lookbackDays": 30,
                "redirectUri": "https://lumetto.example/api/v1/auth/granola/callback",
            },
        )
        assert upd.status_code == 200
        body = upd.json()
        assert body["syncEnabled"] is True
        assert body["syncMode"] == "merge"
        assert body["createIfMissing"] is True
        assert body["lookbackDays"] == 30
        assert body["customRedirectUri"] == "https://lumetto.example/api/v1/auth/granola/callback"

        bad = client.post("/api/v1/granola/config", json={"syncMode": "invalid"})
        assert bad.status_code == 400

        disc = client.post("/api/v1/auth/granola/disconnect")
        assert disc.status_code == 200
        assert disc.json() == {"ok": True}
