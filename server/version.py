from __future__ import annotations

import json
from pathlib import Path
import re
from typing import Any

FALLBACK_VERSION = "1.0.0+20"
_VERSION_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)\+(\d+)$")
_CHANGELOG_HEADING_RE = re.compile(r"^## \[([^\]]+)\]\s*-\s*(\S+)\s*\(`([^`]+)`\)\s*$")
_BUILD_IN_DISPLAY_RE = re.compile(r"\((\d+)\)\s*$")
_CONVENTIONAL_PREFIX_RE = re.compile(
    r"^(?:feat|fix|chore|refactor|perf|docs|style|test|build|ci)(?:\([^)]+\))?!?\s*:\s*",
    re.IGNORECASE,
)


def _load_raw() -> str:
    path = Path(__file__).resolve().parent.parent / "VERSION"
    try:
        text = path.read_text(encoding="utf-8").strip()
        if _VERSION_RE.match(text):
            return text
    except OSError:
        pass
    return FALLBACK_VERSION


def parse_version(raw: str) -> tuple[int, int, int, int]:
    m = _VERSION_RE.match(raw.strip())
    if not m:
        raise ValueError(f"Invalid VERSION format: {raw!r} (expected MAJOR.MINOR.PATCH+BUILD)")
    return int(m.group(1)), int(m.group(2)), int(m.group(3)), int(m.group(4))


def _clean_entry(line: str) -> str:
    text = line.strip()
    if text.startswith("- "):
        text = text[2:].strip()
    cleaned = _CONVENTIONAL_PREFIX_RE.sub("", text).strip()
    if cleaned and cleaned[0].islower():
        cleaned = cleaned[0].upper() + cleaned[1:]
    return cleaned


def load_changelog_payload(root: Path | None = None) -> dict[str, Any]:
    repo_root = root or Path(__file__).resolve().parent.parent
    highlights_map: dict[str, Any] = {}
    hl_path = repo_root / "RELEASE_HIGHLIGHTS.json"
    if hl_path.exists():
        try:
            loaded = json.loads(hl_path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                highlights_map = loaded
        except (OSError, json.JSONDecodeError):
            highlights_map = {}

    releases: list[dict[str, Any]] = []
    cl_path = repo_root / "CHANGELOG.md"
    if cl_path.exists():
        current: dict[str, Any] | None = None
        section: str | None = None
        for raw_line in cl_path.read_text(encoding="utf-8").splitlines():
            line = raw_line.strip()
            hm = _CHANGELOG_HEADING_RE.match(line)
            if hm:
                display = hm.group(1).strip()
                rel_date = hm.group(2).strip()
                tag = hm.group(3).strip()
                bm = _BUILD_IN_DISPLAY_RE.search(display)
                build_num = int(bm.group(1)) if bm else 0
                hl = highlights_map.get(str(build_num), {}) if build_num else {}
                current = {
                    "displayVersion": display,
                    "build": build_num,
                    "date": rel_date,
                    "tag": tag,
                    "headline": hl.get("headline"),
                    "subtitle": hl.get("subtitle"),
                    "highlights": hl.get("highlights") if isinstance(hl.get("highlights"), list) else [],
                    "added": [],
                    "fixed": [],
                    "changed": [],
                }
                releases.append(current)
                section = None
                continue
            if current is None:
                continue
            if line == "### Added":
                section = "added"
            elif line == "### Fixed":
                section = "fixed"
            elif line == "### Changed":
                section = "changed"
            elif line.startswith("- ") and section in ("added", "fixed", "changed"):
                cleaned = _clean_entry(line)
                if cleaned:
                    current[section].append(cleaned)

    latest_hl = next((r for r in releases if r.get("highlights")), None)
    return {
        "currentVersion": APP_VERSION,
        "currentBuild": APP_BUILD,
        "displayVersion": DISPLAY_VERSION,
        "latestHighlightRelease": latest_hl,
        "releases": releases,
    }


_major, _minor, _patch, APP_BUILD = parse_version(_load_raw())
APP_VERSION = f"{_major}.{_minor}.{_patch}"
SHORT_VERSION = f"{_major}.{_minor}" if _patch == 0 else APP_VERSION
DISPLAY_VERSION = f"{SHORT_VERSION} ({APP_BUILD})"
