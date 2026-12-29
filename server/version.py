from __future__ import annotations

import re
from pathlib import Path

FALLBACK_VERSION = "1.0.0+14"
_VERSION_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)\+(\d+)$")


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


_major, _minor, _patch, APP_BUILD = parse_version(_load_raw())
APP_VERSION = f"{_major}.{_minor}.{_patch}"
SHORT_VERSION = f"{_major}.{_minor}" if _patch == 0 else APP_VERSION
DISPLAY_VERSION = f"{SHORT_VERSION} ({APP_BUILD})"
