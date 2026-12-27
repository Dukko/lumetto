from __future__ import annotations

import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

from server.config import _json_lock, load_obsidian_usage, save_obsidian_usage
from server.integrations.obsidian import _is_excluded_rel

MAX_BATCH_SIZE = 500
OPEN_RETENTION_DAYS = 180
VALID_TYPES = {"open", "dismiss", "undismiss"}
VALID_DEVICES = {"mac", "iphone", "web"}


def _new_epoch(avoid: str = "") -> str:
    while True:
        candidate = uuid.uuid4().hex[:16]
        if candidate != avoid:
            return candidate


def _empty_state(epoch: str) -> dict[str, Any]:
    return {
        "epoch": epoch,
        "nextSeq": 1,
        "events": [],
        "seenIds": {},
    }


def _ensure_state_locked() -> dict[str, Any]:
    raw = load_obsidian_usage()
    epoch = raw.get("epoch")
    events = raw.get("events")
    seen_ids = raw.get("seenIds")
    next_seq = raw.get("nextSeq")
    if (
        isinstance(epoch, str)
        and epoch
        and isinstance(events, list)
        and isinstance(seen_ids, dict)
        and isinstance(next_seq, int)
        and next_seq >= 1
    ):
        return raw
    state = _empty_state(_new_epoch())
    save_obsidian_usage(state)
    return state


def _parse_at_with_offset(raw_at: Any) -> tuple[str | None, datetime | None, str | None]:
    if not isinstance(raw_at, str) or not raw_at or len(raw_at) > 64 or raw_at != raw_at.strip():
        return None, None, "Invalid timestamp."
    if "T" not in raw_at and "t" not in raw_at:
        return None, None, "Timestamp must be ISO 8601 with time and UTC offset."
    try:
        dt = datetime.fromisoformat(raw_at)
    except ValueError:
        return None, None, "Invalid ISO 8601 timestamp."
    if dt.tzinfo is None or dt.utcoffset() is None:
        return None, None, "Timestamp must include a UTC offset."
    return raw_at, dt, None


def _validate_rel_path(raw_path: Any, vault_path: str | Path) -> tuple[str | None, str | None]:
    if not isinstance(raw_path, str) or not raw_path or len(raw_path) > 1024:
        return None, "Invalid note path."
    if (
        raw_path != raw_path.strip()
        or "\x00" in raw_path
        or "\\" in raw_path
        or raw_path.startswith("/")
        or raw_path.endswith("/")
        or "//" in raw_path
    ):
        return None, "Invalid note path."
    parts = Path(raw_path).parts
    if not parts or any(p in (".", "..") for p in parts):
        return None, "Invalid note path."
    if not raw_path.lower().endswith(".md"):
        return None, "Only Markdown (.md) note paths are allowed."
    if _is_excluded_rel(parts):
        return None, "Path is in a private or excluded folder."
    vault = Path(vault_path)
    if vault.is_dir():
        try:
            root = vault.resolve()
            target = (root / raw_path).resolve()
            rel = target.relative_to(root)
        except (OSError, ValueError):
            return None, "Invalid note path."
        if _is_excluded_rel(rel.parts):
            return None, "Path is in a private or excluded folder."
        if target.suffix.lower() != ".md":
            return None, "Only Markdown (.md) note paths are allowed."
    return raw_path, None


def _parse_event_ts(ev: dict[str, Any]) -> float | None:
    raw_at = ev.get("at")
    if not isinstance(raw_at, str):
        return None
    try:
        dt = datetime.fromisoformat(raw_at)
    except ValueError:
        return None
    if dt.tzinfo is None or dt.utcoffset() is None:
        return None
    return dt.timestamp()


def _prune_state(state: dict[str, Any], now_utc: datetime) -> bool:
    cutoff_ts = (now_utc - timedelta(days=OPEN_RETENTION_DAYS)).timestamp()
    events = state["events"]
    kept_events: list[dict[str, Any]] = []
    live_ids: set[str] = set()
    changed = False

    for ev in events:
        if not isinstance(ev, dict):
            changed = True
            continue
        ev_type = ev.get("type")
        if ev_type == "open":
            ts = _parse_event_ts(ev)
            if ts is None or ts < cutoff_ts:
                changed = True
                continue
        ev_id = ev.get("id")
        if isinstance(ev_id, str):
            live_ids.add(ev_id)
        kept_events.append(ev)

    if changed:
        state["events"] = kept_events

    seen_ids = state["seenIds"]
    stale_ids = [
        eid
        for eid, ts in seen_ids.items()
        if eid not in live_ids and (not isinstance(ts, (int, float)) or ts < cutoff_ts)
    ]
    if stale_ids:
        for eid in stale_ids:
            seen_ids.pop(eid, None)
        changed = True
    return changed


def _public_event(ev: dict[str, Any]) -> dict[str, Any]:
    return {
        "id": ev["id"],
        "type": ev["type"],
        "relPath": ev["relPath"],
        "at": ev["at"],
        "device": ev["device"],
    }


def ingest_usage_events(
    raw_events: list[Any],
    *,
    vault_path: str | Path,
    now: datetime | None = None,
) -> tuple[dict[str, Any], bool]:
    now_utc = (now or datetime.now(timezone.utc)).astimezone(timezone.utc)
    now_ts = now_utc.timestamp()
    cutoff_ts = (now_utc - timedelta(days=OPEN_RETENTION_DAYS)).timestamp()

    with _json_lock:
        state = _ensure_state_locked()
        dirty = _prune_state(state, now_utc)

        events: list[dict[str, Any]] = state["events"]
        seen_ids: dict[str, float] = state["seenIds"]

        dismiss_by_path: dict[str, tuple[int, float]] = {}
        for ev in events:
            if ev.get("type") in ("dismiss", "undismiss"):
                rp = ev.get("relPath")
                seq = ev.get("seq")
                ts = _parse_event_ts(ev)
                if isinstance(rp, str) and isinstance(seq, int) and ts is not None:
                    prev = dismiss_by_path.get(rp)
                    if prev is None or ts >= prev[1]:
                        dismiss_by_path[rp] = (seq, ts)

        removed_seqs: set[int] = set()
        accepted = 0
        duplicates = 0
        rejected: list[dict[str, str]] = []
        stored_any = False

        for item in raw_events:
            if not isinstance(item, dict):
                rejected.append({"id": "", "reason": "Event must be an object."})
                continue
            ev_id = item.get("id")
            if not isinstance(ev_id, str) or not ev_id.strip() or len(ev_id) > 128 or ev_id != ev_id.strip():
                rejected.append({"id": "", "reason": "Missing or invalid event id."})
                continue
            if ev_id in seen_ids:
                duplicates += 1
                continue

            ev_type = item.get("type")
            if ev_type not in VALID_TYPES:
                rejected.append({"id": ev_id, "reason": "Invalid event type."})
                continue

            device = item.get("device")
            if device not in VALID_DEVICES:
                rejected.append({"id": ev_id, "reason": "Invalid device."})
                continue

            at_raw, at_dt, at_err = _parse_at_with_offset(item.get("at"))
            if at_err or at_raw is None or at_dt is None:
                rejected.append({"id": ev_id, "reason": at_err or "Invalid timestamp."})
                continue

            rel_path, path_err = _validate_rel_path(item.get("relPath"), vault_path)
            if path_err or rel_path is None:
                rejected.append({"id": ev_id, "reason": path_err or "Invalid note path."})
                continue

            at_ts = at_dt.timestamp()
            if ev_type == "open":
                if at_ts < cutoff_ts:
                    accepted += 1
                    continue
                seq = int(state["nextSeq"])
                state["nextSeq"] = seq + 1
                events.append(
                    {
                        "seq": seq,
                        "id": ev_id,
                        "type": "open",
                        "relPath": rel_path,
                        "at": at_raw,
                        "device": device,
                    }
                )
                seen_ids[ev_id] = at_ts
                accepted += 1
                stored_any = True
                dirty = True
            else:
                prev = dismiss_by_path.get(rel_path)
                if prev is not None and prev[1] > at_ts:
                    seen_ids[ev_id] = max(at_ts, now_ts)
                    accepted += 1
                    dirty = True
                    continue
                if prev is not None:
                    removed_seqs.add(prev[0])
                seq = int(state["nextSeq"])
                state["nextSeq"] = seq + 1
                events.append(
                    {
                        "seq": seq,
                        "id": ev_id,
                        "type": ev_type,
                        "relPath": rel_path,
                        "at": at_raw,
                        "device": device,
                    }
                )
                dismiss_by_path[rel_path] = (seq, at_ts)
                seen_ids[ev_id] = max(at_ts, now_ts)
                accepted += 1
                stored_any = True
                dirty = True

        if removed_seqs:
            state["events"] = [ev for ev in events if ev.get("seq") not in removed_seqs]

        if dirty:
            save_obsidian_usage(state)

        cursor = str(max(0, int(state["nextSeq"]) - 1))
        return (
            {
                "accepted": accepted,
                "duplicates": duplicates,
                "rejected": rejected,
                "cursor": cursor,
                "epoch": state["epoch"],
            },
            stored_any,
        )


def list_usage_events(
    *,
    since: str | None = None,
    limit: int = MAX_BATCH_SIZE,
    now: datetime | None = None,
) -> dict[str, Any]:
    if since is None or since == "":
        since_seq = 0
    else:
        s = since.strip()
        if not s.isascii() or not s.isdigit():
            raise ValueError("Invalid cursor.")
        since_seq = int(s)

    clamped_limit = max(1, min(int(limit), MAX_BATCH_SIZE))
    now_utc = (now or datetime.now(timezone.utc)).astimezone(timezone.utc)

    with _json_lock:
        state = _ensure_state_locked()
        if _prune_state(state, now_utc):
            save_obsidian_usage(state)
        matched = [ev for ev in state["events"] if int(ev.get("seq", 0)) > since_seq]
        page = matched[:clamped_limit]
        has_more = len(matched) > clamped_limit
        cursor = str(page[-1]["seq"]) if page else str(max(0, int(state["nextSeq"]) - 1))
        return {
            "events": [_public_event(ev) for ev in page],
            "cursor": cursor,
            "hasMore": has_more,
            "epoch": state["epoch"],
        }


def clear_usage_history() -> dict[str, Any]:
    with _json_lock:
        old = load_obsidian_usage()
        old_epoch = str(old.get("epoch") or "")
        new_epoch = _new_epoch(avoid=old_epoch)
        save_obsidian_usage(_empty_state(new_epoch))
        return {"ok": True, "epoch": new_epoch, "cursor": "0"}
