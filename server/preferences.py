from __future__ import annotations

import json
import math
import re
from datetime import datetime, timezone
from typing import Any

from server.config import _json_lock, load_preferences, save_preferences

VALID_GROUPS = ("calendars", "calendarColors", "taskLists", "appearance", "layout", "newItems", "icons", "hiddenEvents")
VALID_GROUP_SET = set(VALID_GROUPS)
VALID_DEVICES = {"mac", "iphone", "web"}
HEX_COLOR_RE = re.compile(r"^#[0-9a-fA-F]{6}$")
SF_SYMBOL_RE = re.compile(r"^[a-z0-9.]{1,64}$")
MAX_ITEMS_PER_REQUEST = 500
MAX_VALUE_BYTES = 1024


def normalize_icon_key(raw: str) -> str:
    tokens: list[str] = []
    cur: list[str] = []
    for ch in raw.lower():
        if ch.isalnum():
            cur.append(ch)
        elif cur:
            tok = "".join(cur)
            if tok == "1" or any(c.isalpha() for c in tok):
                tokens.append(tok)
            cur = []
    if cur:
        tok = "".join(cur)
        if tok == "1" or any(c.isalpha() for c in tok):
            tokens.append(tok)
    return " ".join(tokens)


def _entry_id(group: str, key: str) -> str:
    return f"{group}::{key}"


def _ensure_state_locked() -> dict[str, Any]:
    raw = load_preferences()
    version = raw.get("version")
    entries = raw.get("entries")
    if isinstance(version, int) and version >= 0 and isinstance(entries, dict):
        return raw
    return {"version": 0, "entries": {}}


def _parse_updated_at(raw_ts: Any, now_utc: datetime) -> tuple[str | None, datetime | None, str | None]:
    if not isinstance(raw_ts, str) or not raw_ts or len(raw_ts) > 64 or raw_ts != raw_ts.strip():
        return None, None, "Invalid updatedAt timestamp."
    if "T" not in raw_ts and "t" not in raw_ts:
        return None, None, "updatedAt must be ISO 8601 with time and UTC offset."
    try:
        dt = datetime.fromisoformat(raw_ts)
    except ValueError:
        return None, None, "Invalid ISO 8601 updatedAt timestamp."
    if dt.tzinfo is None or dt.utcoffset() is None:
        return None, None, "updatedAt must include a UTC offset."
    dt_utc = dt.astimezone(timezone.utc)
    if dt_utc > now_utc:
        return now_utc.isoformat(), now_utc, None
    return raw_ts, dt_utc, None


def _parse_stored_ts(raw_ts: Any) -> float:
    if not isinstance(raw_ts, str):
        return 0.0
    try:
        dt = datetime.fromisoformat(raw_ts)
    except ValueError:
        return 0.0
    if dt.tzinfo is None or dt.utcoffset() is None:
        return 0.0
    return dt.timestamp()


def _validate_value(group: str, key: str, value: Any) -> str | None:
    if group in ("calendars", "calendarColors"):
        label = "Calendar color key" if group == "calendarColors" else "Calendar key"
        if "/" not in key:
            return f"{label} must be '<account>/<calendarId>' (or 'icloud/<calendar name>')."
        acct, cal_id = key.split("/", 1)
        if acct not in ("work", "personal", "icloud") or not cal_id:
            return f"{label} must use account 'work', 'personal', or 'icloud'."
    elif group == "taskLists":
        if "/" not in key:
            return "Task list key must be 'trello/<listId>' or 'reminders/<list name>'."
        prefix, rest = key.split("/", 1)
        if prefix not in ("trello", "reminders") or not rest:
            return "Task list key must be 'trello/<listId>' or 'reminders/<list name>'."
    elif group == "hiddenEvents":
        parts = key.split("/", 2)
        if len(parts) != 3 or parts[0] not in ("work", "personal", "icloud") or not parts[1] or not parts[2]:
            return "Hidden event key must be '<account>/<calendarIdOrName>/<eventId>'."

    if value is None:
        return None
    if group == "calendars":
        if not isinstance(value, bool):
            return "Calendar preference value must be a boolean or null."
    elif group == "calendarColors":
        if not isinstance(value, str) or not HEX_COLOR_RE.match(value):
            return "Calendar color must be a 6-digit hex color (#rrggbb) or null."
    elif group == "taskLists":
        if not isinstance(value, bool):
            return "Task list preference value must be a boolean or null."
    elif group == "hiddenEvents":
        if not isinstance(value, (bool, str)):
            return "Hidden event value must be a boolean, label string, or null."
    elif group == "icons":
        if not isinstance(value, str) or (value != "" and not SF_SYMBOL_RE.match(value)):
            return "Icon value must be an SF Symbol name (^[a-z0-9.]{1,64}$), empty string, or null."
    else:
        if isinstance(value, bool) or isinstance(value, str):
            pass
        elif isinstance(value, int):
            pass
        elif isinstance(value, float):
            if not math.isfinite(value):
                return "Numeric preference value must be finite."
        else:
            return "Preference value must be a string, number, boolean, or null."

    try:
        encoded = json.dumps(value, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    except (TypeError, ValueError):
        return "Preference value must be JSON-serializable."
    if len(encoded) > MAX_VALUE_BYTES:
        return "Value exceeds 1 KB limit."
    return None


def _validate_item(raw: Any, now_utc: datetime) -> tuple[dict[str, Any] | None, dict[str, str] | None]:
    if not isinstance(raw, dict):
        return None, {"group": "", "key": "", "reason": "Preference item must be an object."}
    group = raw.get("group")
    key = raw.get("key")
    g_str = str(group) if isinstance(group, str) else ""
    k_str = str(key) if isinstance(key, str) else ""

    if not isinstance(group, str) or group not in VALID_GROUP_SET:
        return None, {"group": g_str, "key": k_str, "reason": "Unknown preference group."}
    if not isinstance(key, str) or not key or len(key) > 512 or "\x00" in key or key != key.strip():
        return None, {"group": group, "key": k_str, "reason": "Invalid preference key."}
    if group == "icons":
        key = normalize_icon_key(key)
        if not key or len(key) > 512:
            return None, {"group": group, "key": k_str, "reason": "Invalid icon key."}
    if "value" not in raw:
        return None, {"group": group, "key": key, "reason": "Missing value field."}

    value = raw.get("value")
    val_err = _validate_value(group, key, value)
    if val_err:
        return None, {"group": group, "key": key, "reason": val_err}
    if group == "calendarColors" and isinstance(value, str):
        value = value.lower()

    ts_iso, ts_dt, ts_err = _parse_updated_at(raw.get("updatedAt"), now_utc)
    if ts_err or ts_iso is None or ts_dt is None:
        return None, {"group": group, "key": key, "reason": ts_err or "Invalid updatedAt timestamp."}

    return {
        "group": group,
        "key": key,
        "value": value,
        "updatedAt": ts_iso,
        "ts": ts_dt.timestamp(),
    }, None


def _public_entry(entry: dict[str, Any]) -> dict[str, Any]:
    return {
        "group": entry["group"],
        "key": entry["key"],
        "value": entry["value"],
        "updatedAt": entry["updatedAt"],
        "device": entry["device"],
    }


def _values_equal(a: Any, b: Any) -> bool:
    if a is None and b is None:
        return True
    if type(a) is not type(b):
        return False
    return a == b


def get_preferences(
    *,
    groups: list[str] | None = None,
    since: str | None = None,
) -> dict[str, Any]:
    group_filter: set[str] | None = None
    if groups is not None:
        group_filter = set()
        for g in groups:
            if g not in VALID_GROUP_SET:
                raise ValueError(f"Unknown preference group: {g}")
            group_filter.add(g)

    since_ver: int | None = None
    if since is not None and since != "":
        s = str(since).strip()
        if not s.isascii() or not s.isdigit():
            raise ValueError("Invalid since version.")
        since_ver = int(s)

    with _json_lock:
        state = _ensure_state_locked()
        entries: dict[str, dict[str, Any]] = state["entries"]
        matched: list[dict[str, Any]] = []
        for entry in entries.values():
            if not isinstance(entry, dict):
                continue
            grp = entry.get("group")
            if group_filter is not None and grp not in group_filter:
                continue
            if since_ver is None:
                if entry.get("value") is None:
                    continue
            else:
                if int(entry.get("version", 0)) <= since_ver:
                    continue
            matched.append(entry)

        matched.sort(key=lambda e: (int(e.get("version", 0)), str(e.get("group", "")), str(e.get("key", ""))))
        return {
            "items": [_public_entry(e) for e in matched],
            "version": int(state["version"]),
        }


def patch_preferences(
    *,
    device: str,
    raw_items: list[Any],
    now: datetime | None = None,
) -> tuple[dict[str, Any], list[str]]:
    if device not in VALID_DEVICES:
        raise ValueError("Invalid device.")
    now_utc = (now or datetime.now(timezone.utc)).astimezone(timezone.utc)

    with _json_lock:
        state = _ensure_state_locked()
        entries: dict[str, dict[str, Any]] = state["entries"]
        applied = 0
        ignored = 0
        rejected: list[dict[str, str]] = []
        changed_groups: set[str] = set()
        next_version = int(state["version"]) + 1
        valid_refs: list[tuple[str, dict[str, Any]]] = []

        for raw in raw_items:
            parsed, err = _validate_item(raw, now_utc)
            if err or parsed is None:
                rejected.append(err or {"group": "", "key": "", "reason": "Invalid item."})
                continue
            eid = _entry_id(parsed["group"], parsed["key"])
            valid_refs.append((eid, parsed))

            existing = entries.get(eid)
            if existing is not None:
                existing_ts = _parse_stored_ts(existing.get("updatedAt"))
                if parsed["ts"] < existing_ts:
                    ignored += 1
                    continue
                if _values_equal(existing.get("value"), parsed["value"]):
                    ignored += 1
                    continue
            else:
                if parsed["value"] is None:
                    ignored += 1
                    continue

            entries[eid] = {
                "group": parsed["group"],
                "key": parsed["key"],
                "value": parsed["value"],
                "updatedAt": parsed["updatedAt"],
                "device": device,
                "version": next_version,
            }
            applied += 1
            changed_groups.add(parsed["group"])

        if applied > 0:
            state["version"] = next_version
            save_preferences(state)

        out_items: list[dict[str, Any]] = []
        for eid, parsed in valid_refs:
            cur = entries.get(eid)
            if cur is not None:
                out_items.append(_public_entry(cur))
            else:
                out_items.append(
                    {
                        "group": parsed["group"],
                        "key": parsed["key"],
                        "value": None,
                        "updatedAt": parsed["updatedAt"],
                        "device": device,
                    }
                )

        return (
            {
                "applied": applied,
                "ignored": ignored,
                "rejected": rejected,
                "items": out_items,
                "version": int(state["version"]),
            },
            sorted(changed_groups),
        )
