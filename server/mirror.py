from __future__ import annotations

import asyncio
from datetime import datetime, timedelta, timezone
from typing import Any
from zoneinfo import ZoneInfo

from server import config
from server.integrations import gcal
from server.timeblocks import _merge_intervals

VALID_DIRECTIONS = {"personal_to_work", "work_to_personal", "both"}
WORK_START_HOUR = 9
WORK_END_HOUR = 16
_mirror_lock = asyncio.Lock()


def _clip_to_work_hours(
    ev_s: datetime,
    ev_e: datetime,
    tz: ZoneInfo,
    start_hour: int = WORK_START_HOUR,
    end_hour: int = WORK_END_HOUR,
) -> list[tuple[datetime, datetime]]:
    s = ev_s.astimezone(tz)
    e = ev_e.astimezone(tz)
    if e <= s:
        return []
    segments: list[tuple[datetime, datetime]] = []
    cur = s.date()
    last = (e - timedelta(microseconds=1)).date()
    while cur <= last:
        if cur.weekday() < 5:
            win_s = datetime(cur.year, cur.month, cur.day, start_hour, 0, tzinfo=tz)
            win_e = datetime(cur.year, cur.month, cur.day, end_hour, 0, tzinfo=tz)
            seg_s = max(s, win_s)
            seg_e = min(e, win_e)
            if seg_s < seg_e:
                segments.append((seg_s, seg_e))
        cur += timedelta(days=1)
    return segments


def _direction_pairs(direction: str) -> list[tuple[str, str]]:
    if direction == "work_to_personal":
        return [("work", "personal")]
    if direction == "both":
        return [("personal", "work"), ("work", "personal")]
    return [("personal", "work")]


def _should_mirror(ev: dict[str, Any]) -> bool:
    if ev.get("isLumettoMirror"):
        return False
    if ev.get("readOnly"):
        return False
    if ev.get("transparency") == "transparent":
        return False
    if ev.get("myResponse") == "declined":
        return False
    if ev.get("allDay") and ev.get("eventType") != "outOfOffice":
        return False
    if not ev.get("id") or not ev.get("start") or not ev.get("end"):
        return False
    return True


def _mirror_target_range(ev: dict[str, Any], tz_name: str) -> tuple[str, str]:
    if ev.get("allDay"):
        tz = ZoneInfo(tz_name)
        s = config.parse_iso(ev["start"], default_tz=tz)
        e = config.parse_iso(ev["end"], default_tz=tz)
        if s is not None:
            s = s.astimezone(tz)
            if e is None or e <= s:
                e = s + timedelta(days=1)
            else:
                e = e.astimezone(tz)
            return s.isoformat(), e.isoformat()
    return str(ev["start"]), str(ev["end"])


def _ooo_intervals_for(
    events: list[dict[str, Any]],
    account: str,
    tz: ZoneInfo,
) -> list[tuple[datetime, datetime]]:
    raw: list[tuple[datetime, datetime]] = []
    for ev in events:
        if ev.get("account") != account or ev.get("eventType") != "outOfOffice":
            continue
        s = config.parse_iso(ev.get("start"), default_tz=tz)
        e = config.parse_iso(ev.get("end"), default_tz=tz)
        if s is None:
            continue
        s = s.astimezone(tz)
        if e is None or e <= s:
            if ev.get("allDay"):
                e = s + timedelta(days=1)
            else:
                continue
        else:
            e = e.astimezone(tz)
        raw.append((s, e))
    return _merge_intervals(raw)


def _covered_by_intervals(
    ev_start: datetime | None,
    ev_end: datetime | None,
    intervals: list[tuple[datetime, datetime]],
) -> bool:
    if ev_start is None or ev_end is None:
        return False
    return any(s <= ev_start and e >= ev_end for s, e in intervals)


def get_mirror_config() -> dict[str, Any]:
    cfg = config.load_config()
    state = config.load_mirror_state()
    return {
        "enabled": bool(cfg.get("mirror_enabled", False)),
        "direction": str(cfg.get("mirror_direction") or "personal_to_work"),
        "label": str(cfg.get("mirror_label") or "Busy"),
        "daysAhead": int(cfg.get("mirror_days", 14)),
        "trackedCount": len(state.get("mappings") or {}),
        "lastRunAt": state.get("lastRunAt"),
    }


async def reconcile_mirrors(
    cfg: dict[str, Any],
    *,
    dry_run: bool = True,
    direction: str | None = None,
    days: int | None = None,
    prefetched_calendar: dict[str, Any] | None = None,
) -> dict[str, Any]:
    async with _mirror_lock:
        return await _reconcile_mirrors_locked(
            cfg,
            dry_run=dry_run,
            direction=direction,
            days=days,
            prefetched_calendar=prefetched_calendar,
        )


async def _reconcile_mirrors_locked(
    cfg: dict[str, Any],
    *,
    dry_run: bool = True,
    direction: str | None = None,
    days: int | None = None,
    prefetched_calendar: dict[str, Any] | None = None,
) -> dict[str, Any]:
    dir_key = direction if direction in VALID_DIRECTIONS else str(cfg.get("mirror_direction") or "personal_to_work")
    if dir_key not in VALID_DIRECTIONS:
        dir_key = "personal_to_work"
    days_ahead = max(1, min(60, int(days or cfg.get("mirror_days", 14))))
    label = str(cfg.get("mirror_label") or "Busy").strip() or "Busy"
    tz_name = str(cfg.get("timezone") or "America/Chicago")

    tz = ZoneInfo(tz_name)
    start_dt = datetime.now(tz).replace(hour=0, minute=0, second=0, microsecond=0)
    end_dt = start_dt + timedelta(days=days_ahead)

    if prefetched_calendar is not None:
        raw_events = prefetched_calendar.get("events") or []
        events = []
        for ev in raw_events:
            es = config.parse_iso(ev.get("start"), default_tz=tz)
            ee = config.parse_iso(ev.get("end"), default_tz=tz)
            if es is None:
                continue
            if ee is None or ee <= es:
                ee = es + (timedelta(days=1) if ev.get("allDay") else timedelta(seconds=1))
            if es < end_dt and ee > start_dt:
                events.append(ev)
        cal_data = {
            "events": events,
            "errors": prefetched_calendar.get("errors") or {},
            "sources": prefetched_calendar.get("sources") or {},
        }
    else:
        cal_data = await gcal.list_events(
            start_iso=start_dt.isoformat(),
            end_iso=end_dt.isoformat(),
            accounts=["work", "personal"],
            client_id=cfg["google_client_id"],
            client_secret=cfg["google_client_secret"],
        )
    events = cal_data.get("events") or []
    cal_errors = cal_data.get("errors") or {}
    cal_sources = cal_data.get("sources") or {}
    state = config.load_mirror_state()
    mappings: dict[str, dict[str, Any]] = dict(state.get("mappings") or {})

    pairs = _direction_pairs(dir_key)
    healthy_pairs: list[tuple[str, str]] = []
    active_src_keys: set[str] = set()
    to_create: list[dict[str, Any]] = []
    to_update: list[dict[str, Any]] = []
    to_delete: list[dict[str, Any]] = []
    unchanged = 0
    errors: list[str] = []

    pending_creates: list[tuple[str, str, str, str, str, str, str]] = []
    pending_updates: list[tuple[str, str, dict[str, Any], str, str, str]] = []
    pending_deletes: list[tuple[str, dict[str, Any]]] = []
    for src_acct, dst_acct in pairs:
        if (
            src_acct in cal_errors
            or dst_acct in cal_errors
            or cal_sources.get(src_acct) != "google-oauth"
            or cal_sources.get(dst_acct) != "google-oauth"
        ):
            errors.append(f"skipped {src_acct}=>{dst_acct}: incomplete calendar fetch")
            continue
        healthy_pairs.append((src_acct, dst_acct))
        dst_ooo = _ooo_intervals_for(events, dst_acct, tz)
        for ev in events:
            if ev.get("account") != src_acct:
                continue
            if not _should_mirror(ev):
                continue
            s_iso, e_iso = _mirror_target_range(ev, tz_name)
            ev_s = config.parse_iso(s_iso, default_tz=tz)
            ev_e = config.parse_iso(e_iso, default_tz=tz)
            if ev_s is None or ev_e is None or ev_e <= ev_s:
                continue
            if dst_acct == "work":
                clipped = _clip_to_work_hours(ev_s, ev_e, tz)
                if not clipped:
                    continue
                segments = [(cs, ce, cs.isoformat(), ce.isoformat()) for cs, ce in clipped]
            else:
                segments = [(ev_s, ev_e, s_iso, e_iso)]

            multi = len(segments) > 1
            for seg_s, seg_e, seg_s_iso, seg_e_iso in segments:
                if _covered_by_intervals(seg_s, seg_e, dst_ooo):
                    continue
                seg_key = (
                    f"{src_acct}:{ev['id']}@{seg_s.date().isoformat()}=>{dst_acct}"
                    if multi
                    else f"{src_acct}:{ev['id']}=>{dst_acct}"
                )
                active_src_keys.add(seg_key)
                existing = mappings.get(seg_key)
                if not existing:
                    item = {
                        "srcKey": seg_key,
                        "srcAccount": src_acct,
                        "srcEventId": ev["id"],
                        "dstAccount": dst_acct,
                        "start": seg_s_iso,
                        "end": seg_e_iso,
                        "label": label,
                    }
                    to_create.append(item)
                    if not dry_run:
                        pending_creates.append((seg_key, src_acct, ev["id"], dst_acct, seg_s_iso, seg_e_iso, label))
                elif existing.get("start") != seg_s_iso or existing.get("end") != seg_e_iso:
                    item = {
                        "srcKey": seg_key,
                        "dstAccount": dst_acct,
                        "dstEventId": existing["dstEventId"],
                        "start": seg_s_iso,
                        "end": seg_e_iso,
                        "label": label,
                    }
                    to_update.append(item)
                    if not dry_run:
                        pending_updates.append((seg_key, dst_acct, existing, seg_s_iso, seg_e_iso, label))
                else:
                    unchanged += 1

    # Remove mirrors for sources that were deleted or no longer qualify in active directions
    active_pair_suffixes = {f"=>{dst}" for _, dst in healthy_pairs}
    for src_key, existing in list(mappings.items()):
        if not any(src_key.endswith(sfx) for sfx in active_pair_suffixes):
            continue
        if src_key not in active_src_keys:
            m_start = config.parse_iso(existing.get("start"), default_tz=tz)
            m_end = config.parse_iso(existing.get("end"), default_tz=tz)
            if m_end is not None and m_end <= start_dt:
                # Past mirror outside today's window: prune tracking state without erasing calendar history
                if not dry_run:
                    mappings.pop(src_key, None)
                continue
            if m_start is not None and m_start >= end_dt:
                # Future mirror beyond the synced window: leave intact
                continue
            to_delete.append({"srcKey": src_key, "dstAccount": existing.get("dstAccount"), "dstEventId": existing.get("dstEventId")})
            if not dry_run:
                pending_deletes.append((src_key, existing))

    if not dry_run and (pending_creates or pending_updates or pending_deletes):
        sem = asyncio.Semaphore(4)

        async def _do_create(seg_key: str, src_acct: str, src_event_id: str, dst_acct: str, seg_s_iso: str, seg_e_iso: str, lbl: str) -> None:
            async with sem:
                try:
                    created = await gcal.create_event(
                        account=dst_acct,
                        summary=lbl,
                        start=seg_s_iso,
                        end=seg_e_iso,
                        all_day=False,
                        location="",
                        description="",
                        tz_name=tz_name,
                        client_id=cfg["google_client_id"],
                        client_secret=cfg["google_client_secret"],
                        calendar_id="primary",
                        transparency="opaque",
                        visibility="private",
                        extended_properties={
                            "private": {
                                "lumettoMirror": "1",
                                "lumettoSourceAccount": src_acct,
                                "lumettoSourceEventId": src_event_id,
                            }
                        },
                    )
                    mappings[seg_key] = {
                        "dstAccount": dst_acct,
                        "dstEventId": created["id"],
                        "start": seg_s_iso,
                        "end": seg_e_iso,
                    }
                except Exception as exc:
                    errors.append(f"create {seg_key}: {exc}")

        async def _do_update(seg_key: str, dst_acct: str, existing: dict[str, Any], seg_s_iso: str, seg_e_iso: str, lbl: str) -> None:
            async with sem:
                try:
                    await gcal.update_event(
                        account=dst_acct,
                        calendar_id="primary",
                        event_id=existing["dstEventId"],
                        updates={"summary": lbl, "start": seg_s_iso, "end": seg_e_iso, "allDay": False},
                        tz_name=tz_name,
                        client_id=cfg["google_client_id"],
                        client_secret=cfg["google_client_secret"],
                    )
                    mappings[seg_key] = {
                        **existing,
                        "start": seg_s_iso,
                        "end": seg_e_iso,
                    }
                except Exception as exc:
                    errors.append(f"update {seg_key}: {exc}")

        async def _do_delete(src_key: str, existing: dict[str, Any]) -> None:
            async with sem:
                try:
                    await gcal.delete_event(
                        account=existing["dstAccount"],
                        calendar_id="primary",
                        event_id=existing["dstEventId"],
                        client_id=cfg["google_client_id"],
                        client_secret=cfg["google_client_secret"],
                    )
                    mappings.pop(src_key, None)
                except gcal.GoogleCalendarError as exc:
                    if exc.status_code in (404, 410):
                        mappings.pop(src_key, None)
                    else:
                        errors.append(f"delete {src_key}: {exc}")
                except Exception as exc:
                    errors.append(f"delete {src_key}: {exc}")

        await asyncio.gather(
            *(_do_create(*args) for args in pending_creates),
            *(_do_update(*args) for args in pending_updates),
            *(_do_delete(*args) for args in pending_deletes),
        )

    if not dry_run:
        state["mappings"] = mappings
        state["lastRunAt"] = datetime.now(timezone.utc).isoformat()
        config.save_mirror_state(state)

    return {
        "dryRun": dry_run,
        "direction": dir_key,
        "label": label,
        "daysAhead": days_ahead,
        "toCreate": to_create,
        "toUpdate": to_update,
        "toDelete": to_delete,
        "unchanged": unchanged,
        "errors": errors,
    }
