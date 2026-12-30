from __future__ import annotations

from pathlib import Path

from server import autoprep
from server.integrations import ai_agent
from server.integrations.obsidian import ObsidianClient


def test_autoprep_prompt_is_streamlined_and_includes_duration():
    ev = {
        "summary": "Kaltura Workflow",
        "start": "2026-12-30T14:00:00-06:00",
        "end": "2026-12-30T15:00:00-06:00",
        "attendees": [{"name": "Josh Leigh"}, {"name": "Melissa Falldin"}],
        "description": "Review interim spring setup.",
    }
    system, user = autoprep._build_autoprep_prompt(ev, "2026-12-30", "America/Chicago")

    assert "Goal:" in system
    assert "numbered agenda" in system
    assert "Good to know:" in system
    assert "150–250 words" in system
    assert "Do NOT include separate `## Context`, `## Key Questions`, or speculative pre-meeting `## Action Items`" in system
    # Ensure the prompt does not demand the old 4-heading template on its own lines.
    assert "\n## Context\n" not in system
    assert "\n## Key Questions\n" not in system
    assert "\n## Action Items\n" not in system

    assert "Time: 2:00 PM – 3:00 PM (60 min)" in user
    assert "Josh Leigh, Melissa Falldin" in user


def test_autoprep_format_window_skips_all_day():
    window, duration = autoprep._format_meeting_window("2026-12-30", "2026-12-31", "America/Chicago")
    assert window == ""
    assert duration is None


def test_ai_agent_prep_tool_and_system_prompt_describe_streamlined_format():
    tool = next(
        t["function"]
        for t in ai_agent.AGENT_TOOLS
        if t.get("function", {}).get("name") == "propose_create_prep_note"
    )
    body_desc = tool["parameters"]["properties"]["body"]["description"]
    assert "Goal:" in body_desc
    assert "Good to know:" in body_desc
    assert "numbered agenda" in body_desc

    sys_prompt = ai_agent._build_system_prompt({"timezone": "America/Chicago"})
    assert "propose_create_prep_note" in sys_prompt
    assert "Good to know:" in sys_prompt


def test_obsidian_blank_prep_note_template_is_streamlined(tmp_path: Path):
    obs = ObsidianClient(str(tmp_path), "Test Vault")
    res = obs.create_prep_note(title="Weekly Sync", date_str="2026-12-30", account="work", body=None)
    assert res["created"] is True
    content = res["note"]["content"]
    assert "# Weekly Sync" in content
    assert "Goal:" in content
    assert "\n1. " in content
    assert "Good to know:" in content
    assert "## Action Items" not in content
