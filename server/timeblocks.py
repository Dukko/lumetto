from __future__ import annotations

import math
import re
from datetime import date, datetime, timedelta, timezone
from typing import Any
from zoneinfo import ZoneInfo

from server import config


def _parse_event_dt(raw: str | None, tz: ZoneInfo) -> datetime | None:
    dt = config.parse_iso(raw, default_tz=tz)
    return dt.astimezone(tz) if dt else None


def _ceil_15_min(dt: datetime) -> datetime:
    mins = dt.minute + (1 if dt.second > 0 or dt.microsecond > 0 else 0)
    rounded = math.ceil(mins / 15) * 15
    if rounded >= 60:
        return dt.replace(minute=0, second=0, microsecond=0) + timedelta(hours=1)
    return dt.replace(minute=rounded, second=0, microsecond=0)


def _merge_intervals(intervals: list[tuple[datetime, datetime]]) -> list[tuple[datetime, datetime]]:
    if not intervals:
        return []
    ordered = sorted(intervals, key=lambda pair: pair[0])
    merged = [ordered[0]]
    for s, e in ordered[1:]:
        ls, le = merged[-1]
        if s <= le:
            merged[-1] = (ls, max(le, e))
        else:
            merged.append((s, e))
    return merged


def _fmt_slot_label(start: datetime, end: datetime) -> str:
    def _t(dt: datetime) -> str:
        return dt.strftime("%-I:%M%p").replace(":00", "")
    return f"{start.strftime('%a %b %-d')} · {_t(start)}–{_t(end)}"


def _fmt_duration(minutes: int) -> str:
    hrs, mins = divmod(max(0, int(minutes)), 60)
    if hrs and mins:
        return f"{hrs}h {mins}m"
    if hrs:
        return f"{hrs}h"
    return f"{mins}m"


def _collect_busy_intervals(
    events: list[dict[str, Any]],
    tz: ZoneInfo,
    buffer_minutes: int,
) -> list[tuple[datetime, datetime]]:
    busy_raw: list[tuple[datetime, datetime]] = []
    buf_delta = timedelta(minutes=buffer_minutes)
    for ev in events:
        if ev.get("transparency") == "transparent":
            continue
        if ev.get("myResponse") == "declined":
            continue
        if ev.get("eventType") == "workingLocation":
            continue
        is_ooo = ev.get("eventType") == "outOfOffice"
        is_all_day = bool(ev.get("allDay"))
        if is_all_day and not is_ooo:
            # Skip informational all-day reminders/holidays unless Out of Office
            continue
        s = _parse_event_dt(ev.get("start"), tz)
        e = _parse_event_dt(ev.get("end"), tz)
        if not s:
            continue
        if not e or e <= s:
            e = s + (timedelta(days=1) if is_all_day else timedelta(hours=1))
        if is_all_day:
            busy_raw.append((s, e))
        else:
            busy_raw.append((s - buf_delta, e + buf_delta))
    return _merge_intervals(busy_raw)


def find_free_slots(
    events: list[dict[str, Any]],
    *,
    tz_name: str = "America/Chicago",
    start_date: date | None = None,
    days: int = 5,
    duration_minutes: int = 60,
    work_start_hour: int = 9,
    work_end_hour: int = 16,
    include_weekends: bool = False,
    buffer_minutes: int = 15,
    now: datetime | None = None,
) -> dict[str, Any]:
    tz = ZoneInfo(tz_name)
    ref = now.astimezone(tz) if now and now.tzinfo else (now.replace(tzinfo=tz) if now else datetime.now(tz))
    base_day = start_date or ref.date()
    dur = max(15, min(480, int(duration_minutes)))
    buf = max(0, min(60, int(buffer_minutes)))
    ws = max(0, min(22, int(work_start_hour)))
    we = max(ws + 1, min(24, int(work_end_hour)))

    busy = _collect_busy_intervals(events, tz, buf)
    slots: list[dict[str, Any]] = []
    total_free_mins = 0
    checked_days = 0
    cursor_day = base_day
    max_scan = max(days * 3, 21)

    while checked_days < days and (cursor_day - base_day).days < max_scan:
        if not include_weekends and cursor_day.weekday() >= 5:
            cursor_day += timedelta(days=1)
            continue
        checked_days += 1
        win_start = datetime(cursor_day.year, cursor_day.month, cursor_day.day, ws, 0, 0, tzinfo=tz)
        if we == 24:
            win_end = datetime(cursor_day.year, cursor_day.month, cursor_day.day, 0, 0, 0, tzinfo=tz) + timedelta(days=1)
        else:
            win_end = datetime(cursor_day.year, cursor_day.month, cursor_day.day, we, 0, 0, tzinfo=tz)

        if cursor_day == ref.date():
            win_start = max(win_start, _ceil_15_min(ref))

        if win_start < win_end:
            free_cursor = win_start
            for bs, be in busy:
                if be <= free_cursor:
                    continue
                if bs >= win_end:
                    break
                if bs > free_cursor:
                    gap_mins = int((bs - free_cursor).total_seconds() // 60)
                    if gap_mins >= dur:
                        total_free_mins += gap_mins
                        slot_end = free_cursor + timedelta(minutes=dur)
                        slots.append({
                            "start": free_cursor.isoformat(),
                            "end": slot_end.isoformat(),
                            "durationMinutes": dur,
                            "availableMinutes": gap_mins,
                            "dayKey": cursor_day.isoformat(),
                            "label": _fmt_slot_label(free_cursor, slot_end),
                        })
                free_cursor = max(free_cursor, be)
            if free_cursor < win_end:
                gap_mins = int((win_end - free_cursor).total_seconds() // 60)
                if gap_mins >= dur:
                    total_free_mins += gap_mins
                    slot_end = free_cursor + timedelta(minutes=dur)
                    slots.append({
                        "start": free_cursor.isoformat(),
                        "end": slot_end.isoformat(),
                        "durationMinutes": dur,
                        "availableMinutes": gap_mins,
                        "dayKey": cursor_day.isoformat(),
                        "label": _fmt_slot_label(free_cursor, slot_end),
                    })
        cursor_day += timedelta(days=1)

    return {
        "slots": slots,
        "totalFreeMinutes": total_free_mins,
        "params": {
            "days": days,
            "durationMinutes": dur,
            "workStartHour": ws,
            "workEndHour": we,
            "includeWeekends": include_weekends,
            "bufferMinutes": buf,
            "timezone": tz_name,
        },
    }


def plan_chunked_timeblocks(
    events: list[dict[str, Any]],
    *,
    total_minutes: int = 120,
    min_chunk_minutes: int = 30,
    max_chunk_minutes: int = 120,
    tz_name: str = "America/Chicago",
    start_date: date | None = None,
    deadline: date | None = None,
    days: int = 14,
    work_start_hour: int = 9,
    work_end_hour: int = 16,
    include_weekends: bool = False,
    buffer_minutes: int = 15,
    now: datetime | None = None,
) -> dict[str, Any]:
    tz = ZoneInfo(tz_name)
    ref = now.astimezone(tz) if now and now.tzinfo else (now.replace(tzinfo=tz) if now else datetime.now(tz))
    base_day = start_date or ref.date()
    total = max(15, min(2400, int(total_minutes)))
    min_chunk = max(15, min(240, int(min_chunk_minutes)))
    max_chunk = max(min_chunk, min(480, int(max_chunk_minutes)))
    buf = max(0, min(60, int(buffer_minutes)))
    ws = max(0, min(22, int(work_start_hour)))
    we = max(ws + 1, min(24, int(work_end_hour)))
    max_workdays = max(1, min(30, int(days)))

    busy = _collect_busy_intervals(events, tz, buf)
    chunks: list[dict[str, Any]] = []
    remaining = total
    checked_days = 0
    cursor_day = base_day
    max_scan = max(max_workdays * 3, 45)
    if deadline is not None:
        max_scan = max(max_scan, (deadline - base_day).days + 1)

    while remaining > 0 and checked_days < max_workdays and (cursor_day - base_day).days < max_scan:
        if deadline is not None and cursor_day > deadline:
            break
        if not include_weekends and cursor_day.weekday() >= 5:
            cursor_day += timedelta(days=1)
            continue
        checked_days += 1
        win_start = datetime(cursor_day.year, cursor_day.month, cursor_day.day, ws, 0, 0, tzinfo=tz)
        if we == 24:
            win_end = datetime(cursor_day.year, cursor_day.month, cursor_day.day, 0, 0, 0, tzinfo=tz) + timedelta(days=1)
        else:
            win_end = datetime(cursor_day.year, cursor_day.month, cursor_day.day, we, 0, 0, tzinfo=tz)

        if cursor_day == ref.date():
            win_start = max(win_start, _ceil_15_min(ref))

        if win_start < win_end:
            gaps: list[tuple[datetime, datetime]] = []
            free_cursor = win_start
            for bs, be in busy:
                if be <= free_cursor:
                    continue
                if bs >= win_end:
                    break
                if bs > free_cursor:
                    gaps.append((free_cursor, bs))
                free_cursor = max(free_cursor, be)
            if free_cursor < win_end:
                gaps.append((free_cursor, win_end))

            for gap_s, gap_e in gaps:
                cur = gap_s
                while remaining > 0:
                    avail_mins = int((gap_e - cur).total_seconds() // 60)
                    usable = (avail_mins // 15) * 15
                    if remaining < min_chunk:
                        need = max(15, ((remaining + 14) // 15) * 15)
                        if usable < need:
                            break
                        chunk = need
                    else:
                        if usable < min_chunk:
                            break
                        chunk = min(remaining, max_chunk, usable)
                        chunk = max(min_chunk, (chunk // 15) * 15)
                        if 0 < remaining - chunk < min_chunk:
                            alt = ((remaining - min_chunk) // 15) * 15
                            if alt >= min_chunk:
                                chunk = alt
                            elif usable >= remaining and remaining <= max_chunk:
                                chunk = ((remaining + 14) // 15) * 15
                    chunk_end = cur + timedelta(minutes=chunk)
                    chunks.append(
                        {
                            "start": cur.isoformat(),
                            "end": chunk_end.isoformat(),
                            "durationMinutes": chunk,
                            "dayKey": cursor_day.isoformat(),
                            "label": f"{_fmt_slot_label(cur, chunk_end)} ({_fmt_duration(chunk)})",
                        }
                    )
                    remaining = max(0, remaining - chunk)
                    cur = chunk_end + timedelta(minutes=buf)

        cursor_day += timedelta(days=1)

    total_chunks = len(chunks)
    for i, ch in enumerate(chunks):
        ch["index"] = i + 1
        ch["totalChunks"] = total_chunks

    return {
        "chunks": chunks,
        "scheduledMinutes": total - remaining,
        "requestedMinutes": total,
        "remainingMinutes": remaining,
        "complete": remaining == 0,
        "params": {
            "totalMinutes": total,
            "minChunkMinutes": min_chunk,
            "maxChunkMinutes": max_chunk,
            "days": max_workdays,
            "deadline": deadline.isoformat() if deadline else None,
            "workStartHour": ws,
            "workEndHour": we,
            "includeWeekends": include_weekends,
            "bufferMinutes": buf,
            "timezone": tz_name,
        },
    }


def filter_busy_calendar_events(
    events: list[dict[str, Any]],
    calendar_prefs: dict[str, bool],
    *,
    target_account: str | None = None,
    target_calendar_id: str | None = None,
) -> list[dict[str, Any]]:
    t_acct = target_account if target_account in ("work", "personal") else None
    raw_t_cid = (target_calendar_id or "").strip()
    t_cid = raw_t_cid or "primary"
    out: list[dict[str, Any]] = []
    for ev in events:
        acct = str(ev.get("account") or "")
        raw_cid = str(ev.get("calendarId") or "primary").strip() or "primary"
        cid = raw_cid
        if t_acct is not None and acct == t_acct and cid == t_cid:
            out.append(ev)
            continue
        if t_acct is None and raw_t_cid and t_cid != "primary" and cid == t_cid:
            out.append(ev)
            continue
        pref_val = calendar_prefs.get(f"{acct}/{cid}")
        if pref_val is True:
            out.append(ev)
        elif pref_val is False:
            continue
        elif cid == "primary":
            out.append(ev)
    return out


_CHUNK_SUFFIX_RE = re.compile(r"\s*\(\d+/\d+\)\s*$")


def normalize_task_title(title: str | None) -> str:
    return " ".join(_CHUNK_SUFFIX_RE.sub("", str(title or "")).split()).lower()


_DUR_HOURS_RE = re.compile(r"\b(\d+(?:\.\d+)?)\s*(?:h|hr|hrs|hour|hours)\b", re.IGNORECASE)
_DUR_MINS_RE = re.compile(r"\b(\d+)\s*(?:m|min|mins|minute|minutes)\b", re.IGNORECASE)


def _estimate_task_minutes(title: str, default_minutes: int = 45) -> int:
    text = str(title or "")
    mins: float | None = None
    hm = _DUR_HOURS_RE.search(text)
    mm = _DUR_MINS_RE.search(text)
    if hm:
        mins = float(hm.group(1)) * 60.0
        if mm and mm.start() > hm.start():
            mins += float(mm.group(1))
    elif mm:
        mins = float(mm.group(1))
    raw = int(round(mins)) if mins is not None else int(default_minutes)
    clamped = max(15, min(240, raw))
    snapped = ((clamped + 14) // 15) * 15
    return max(15, min(240, snapped))


def plan_organize_day(
    events: list[dict[str, Any]],
    tasks: list[dict[str, Any]],
    *,
    target_date: date,
    tz_name: str = "America/Chicago",
    lookahead_days: int = 14,
    include_undated: bool = True,
    default_task_minutes: int = 45,
    min_chunk_minutes: int = 30,
    max_chunk_minutes: int = 90,
    work_start_hour: int = 9,
    work_end_hour: int = 16,
    buffer_minutes: int = 10,
    linked_card_ids_on_day: set[str] | None = None,
    linked_reminder_ids_on_day: set[str] | None = None,
    linked_reminder_titles_on_day: set[str] | None = None,
    excluded_task_titles: set[str] | None = None,
    window_start: datetime | None = None,
    window_end: datetime | None = None,
    now: datetime | None = None,
) -> dict[str, Any]:
    tz = ZoneInfo(tz_name)
    ref = now.astimezone(tz) if (now and now.tzinfo) else (now.replace(tzinfo=tz) if now else datetime.now(tz))
    ws = max(0, min(22, int(work_start_hour)))
    we = max(ws + 1, min(24, int(work_end_hour)))
    buf = max(0, min(60, int(buffer_minutes)))
    min_c = max(15, min(120, int(min_chunk_minutes)))
    max_c = max(min_c, min(240, int(max_chunk_minutes)))
    lookahead = max(1, min(30, int(lookahead_days)))
    linked_skip = linked_card_ids_on_day or set()
    linked_rem_ids = linked_reminder_ids_on_day or set()
    linked_rem_titles = linked_reminder_titles_on_day or set()
    excluded_titles = {normalize_task_title(t) for t in (excluded_task_titles or set()) if normalize_task_title(t)}

    busy = _collect_busy_intervals(events, tz, buf)
    if window_start is not None and window_end is not None:
        win_start = window_start.astimezone(tz) if window_start.tzinfo else window_start.replace(tzinfo=tz)
        win_end = window_end.astimezone(tz) if window_end.tzinfo else window_end.replace(tzinfo=tz)
    else:
        win_start = datetime(target_date.year, target_date.month, target_date.day, ws, 0, 0, tzinfo=tz)
        win_end = (
            datetime(target_date.year, target_date.month, target_date.day, 0, 0, 0, tzinfo=tz) + timedelta(days=1)
            if we == 24
            else datetime(target_date.year, target_date.month, target_date.day, we, 0, 0, tzinfo=tz)
        )
        if target_date == ref.date():
            win_start = max(win_start, _ceil_15_min(ref))

    gaps: list[list[datetime]] = []
    total_free_mins = 0
    if win_start < win_end:
        free_cursor = win_start
        for bs, be in busy:
            if be <= free_cursor:
                continue
            if bs >= win_end:
                break
            if bs > free_cursor:
                gap_mins = int((bs - free_cursor).total_seconds() // 60)
                if gap_mins >= 15:
                    gaps.append([free_cursor, bs])
                    total_free_mins += gap_mins
            free_cursor = max(free_cursor, be)
        if free_cursor < win_end:
            gap_mins = int((win_end - free_cursor).total_seconds() // 60)
            if gap_mins >= 15:
                gaps.append([free_cursor, win_end])
                total_free_mins += gap_mins

    today_day = ref.date()
    max_due_date = target_date + timedelta(days=lookahead)
    candidates: list[tuple[int, int, date, str, dict[str, Any]]] = []
    for t in tasks:
        if t.get("completed") or t.get("dueComplete"):
            continue
        source = str(t.get("source") or "trello")
        task_id = str(t.get("id") or "").strip()
        title = str(t.get("title") or "").strip()
        if not task_id or not title:
            continue
        norm_title = normalize_task_title(title)
        if norm_title in excluded_titles:
            continue
        if source == "trello" and task_id in linked_skip:
            continue
        if source == "reminder" and (
            task_id in linked_rem_ids or norm_title in linked_rem_titles
        ):
            continue
        due_dt = _parse_event_dt(t.get("due"), tz) if t.get("due") else None
        due_day = due_dt.date() if due_dt else None
        if due_day is not None:
            if due_day < today_day:
                prio = 0
                bucket = "overdue"
                reason = f"Overdue ({due_day.strftime('%b %-d')})"
            elif due_day < target_date:
                continue
            elif due_day == target_date:
                prio = 1
                bucket = "today"
                reason = "Due today" if target_date == today_day else f"Due {target_date.strftime('%b %-d')}"
            elif due_day <= max_due_date:
                prio = 2
                bucket = "pulled_forward"
                reason = f"Pulled from {due_day.strftime('%a %b %-d')}"
            else:
                continue
        else:
            if not include_undated:
                continue
            prio = 3
            bucket = "undated"
            reason = "Undated"

        est = _estimate_task_minutes(title, default_task_minutes)
        list_label = str(t.get("listName") or t.get("boardName") or "").strip()
        candidates.append(
            (
                prio,
                0 if t.get("flagged") else 1,
                due_day or date.max,
                title.lower(),
                {
                    "taskId": task_id,
                    "source": source,
                    "title": title,
                    "listLabel": list_label,
                    "estimatedMinutes": est,
                    "bucket": bucket,
                    "reason": reason,
                },
            )
        )

    candidates.sort(key=lambda row: (row[0], row[1], row[2], row[3]))

    blocks: list[dict[str, Any]] = []
    unscheduled: list[dict[str, Any]] = []
    booked_mins = 0
    pulled_forward_count = 0

    for _, _, _, _, cand in candidates:
        if len(blocks) >= 20:
            unscheduled.append(
                {
                    "taskId": cand["taskId"],
                    "source": cand["source"],
                    "title": cand["title"],
                    "bucket": cand["bucket"],
                    "reason": cand["reason"],
                    "estimatedMinutes": cand["estimatedMinutes"],
                }
            )
            continue

        est = cand["estimatedMinutes"]
        placed_idx: int | None = None
        placed_dur = 0

        # Prefer earliest gap that fits the full task
        for gi, (gs, ge) in enumerate(gaps):
            usable = (int((ge - gs).total_seconds() // 60) // 15) * 15
            if usable >= est and est <= max_c:
                placed_idx = gi
                placed_dur = est
                break

        # Otherwise place a chunk in the earliest gap meeting minimum chunk size
        if placed_idx is None:
            min_needed = est if est < min_c else min_c
            for gi, (gs, ge) in enumerate(gaps):
                usable = (int((ge - gs).total_seconds() // 60) // 15) * 15
                if usable >= min_needed:
                    placed_idx = gi
                    placed_dur = min(est, max_c, usable)
                    placed_dur = max(15, (placed_dur // 15) * 15)
                    break

        if placed_idx is None:
            unscheduled.append(
                {
                    "taskId": cand["taskId"],
                    "source": cand["source"],
                    "title": cand["title"],
                    "bucket": cand["bucket"],
                    "reason": cand["reason"],
                    "estimatedMinutes": est,
                }
            )
            continue

        gs, ge = gaps[placed_idx]
        block_end = gs + timedelta(minutes=placed_dur)
        blocks.append(
            {
                "taskId": cand["taskId"],
                "source": cand["source"],
                "title": cand["title"],
                "listLabel": cand["listLabel"],
                "start": gs.isoformat(),
                "end": block_end.isoformat(),
                "durationMinutes": placed_dur,
                "estimatedMinutes": est,
                "isPartial": placed_dur < est,
                "bucket": cand["bucket"],
                "reason": cand["reason"],
                "label": f"{_fmt_slot_label(gs, block_end)} ({_fmt_duration(placed_dur)})",
            }
        )
        booked_mins += placed_dur
        if cand["bucket"] == "pulled_forward":
            pulled_forward_count += 1
        next_start = block_end + timedelta(minutes=buf)
        if next_start >= ge:
            gaps.pop(placed_idx)
        else:
            gaps[placed_idx][0] = next_start

    focus_blocks = plan_focus_blocks(
        blocks,
        target_date=target_date,
        existing_events=events,
        tz_name=tz_name,
    )

    return {
        "date": target_date.isoformat(),
        "blocks": blocks,
        "focusBlocks": focus_blocks,
        "unscheduled": unscheduled,
        "summary": {
            "totalFreeMinutes": total_free_mins,
            "bookedMinutes": booked_mins,
            "remainingFreeMinutes": max(0, total_free_mins - booked_mins),
            "pulledForwardCount": pulled_forward_count,
            "blockCount": len(blocks),
            "focusBlockCount": len(focus_blocks),
        },
        "params": {
            "lookaheadDays": lookahead,
            "includeUndated": include_undated,
            "defaultMinutes": default_task_minutes,
            "minChunkMinutes": min_c,
            "maxChunkMinutes": max_c,
            "workStartHour": ws,
            "workEndHour": we,
            "bufferMinutes": buf,
            "timezone": tz_name,
        },
    }


def plan_focus_blocks(
    blocks: list[dict[str, Any]],
    *,
    target_date: date,
    existing_events: list[dict[str, Any]] | None = None,
    tz_name: str = "America/Chicago",
    max_gap_minutes: int = 30,
) -> list[dict[str, Any]]:
    """Return protected 'Focus Time' blocks when a work day has several time-consuming tasks."""
    if target_date.weekday() >= 5:
        return []
    tz = ZoneInfo(tz_name)
    day_start = datetime(target_date.year, target_date.month, target_date.day, 0, 0, 0, tzinfo=tz)
    day_end = day_start + timedelta(days=1)
    events = existing_events or []
    for ev in events:
        if ev.get("eventType") != "outOfOffice" or not ev.get("allDay"):
            continue
        if ev.get("myResponse") == "declined":
            continue
        es = _parse_event_dt(ev.get("start"), tz)
        ee = _parse_event_dt(ev.get("end"), tz)
        if not es:
            continue
        if not ee or ee <= es:
            ee = es + timedelta(days=1)
        if es < day_end and ee > day_start:
            return []

    parsed: list[tuple[datetime, datetime, str, str, int]] = []
    for b in blocks:
        s = _parse_event_dt(b.get("start"), tz)
        e = _parse_event_dt(b.get("end"), tz)
        if not s or not e or e <= s:
            continue
        mins = max(0, int(round((e - s).total_seconds() / 60.0)))
        parsed.append((s, e, str(b.get("start") or s.isoformat()), str(b.get("end") or e.isoformat()), mins))
    parsed.sort(key=lambda row: row[0])
    day_total_tasks = len(parsed)
    if day_total_tasks < 2:
        return []
    day_total_mins = sum(row[4] for row in parsed)

    max_gap = timedelta(minutes=max(0, int(max_gap_minutes)))
    clusters: list[dict[str, Any]] = []
    for s, e, s_raw, e_raw, mins in parsed:
        if clusters and (s - clusters[-1]["end"]) <= max_gap:
            cur = clusters[-1]
            if e > cur["end"]:
                cur["end"] = e
                cur["endRaw"] = e_raw
            cur["taskCount"] += 1
            cur["taskMinutes"] += mins
        else:
            clusters.append(
                {
                    "start": s,
                    "end": e,
                    "startRaw": s_raw,
                    "endRaw": e_raw,
                    "taskCount": 1,
                    "taskMinutes": mins,
                }
            )

    existing_focus: list[tuple[datetime, datetime]] = []
    for ev in events:
        if ev.get("myResponse") == "declined" or ev.get("allDay"):
            continue
        if "focus time" not in str(ev.get("summary") or "").lower():
            continue
        es = _parse_event_dt(ev.get("start"), tz)
        ee = _parse_event_dt(ev.get("end"), tz)
        if es and ee and ee > es:
            existing_focus.append((es, ee))

    out: list[dict[str, Any]] = []
    for idx, cl in enumerate(clusters):
        qualifies = (cl["taskCount"] >= 2 and cl["taskMinutes"] >= 60) or (
            day_total_tasks >= 2 and day_total_mins >= 90 and cl["taskMinutes"] >= 45
        )
        if not qualifies:
            continue
        if any(es < cl["end"] and ee > cl["start"] for es, ee in existing_focus):
            continue
        dur = max(15, int(round((cl["end"] - cl["start"]).total_seconds() / 60.0)))
        out.append(
            {
                "id": f"focus-{idx}-{int(cl['start'].timestamp())}",
                "title": "Focus Time",
                "start": cl["startRaw"],
                "end": cl["endRaw"],
                "durationMinutes": dur,
                "taskCount": cl["taskCount"],
                "taskMinutes": cl["taskMinutes"],
                "description": f"Protected focus block scheduled by Lumetto ({cl['taskCount']} tasks · {_fmt_duration(dur)})",
                "label": f"{_fmt_slot_label(cl['start'], cl['end'])} ({_fmt_duration(dur)})",
            }
        )
    return out


def list_links(
    *,
    card_id: str | None = None,
    reminder_id: str | None = None,
    event_key: str | None = None,
) -> list[dict[str, Any]]:
    store = config.load_timeblocks()
    out: list[dict[str, Any]] = []
    for k, rec in store.items():
        if event_key and k != event_key:
            continue
        if card_id and rec.get("cardId") != card_id:
            continue
        if reminder_id and rec.get("reminderId") != reminder_id:
            continue
        out.append({"eventKey": k, **rec})
    out.sort(key=lambda r: str(r.get("start") or ""), reverse=False)
    return out


def get_link(event_key: str) -> dict[str, Any] | None:
    rec = config.load_timeblocks().get(event_key)
    return {"eventKey": event_key, **rec} if rec else None


def _build_link_record(data: dict[str, Any]) -> dict[str, Any]:
    card_id = str(data.get("cardId") or "")
    reminder_id = str(data.get("reminderId") or "")
    raw_src = str(data.get("source") or "").strip().lower()
    if raw_src in ("trello", "reminder"):
        source = raw_src
    else:
        source = "reminder" if (reminder_id and not card_id) else "trello"
    reminder_title = str(
        data.get("reminderTitle")
        or (data.get("cardName") if source == "reminder" else "")
        or ""
    )
    return {
        "source": source,
        "cardId": card_id,
        "cardName": str(data.get("cardName") or ""),
        "reminderId": reminder_id,
        "reminderTitle": reminder_title,
        "eventId": str(data.get("eventId") or ""),
        "account": str(data.get("account") or "work"),
        "calendarId": str(data.get("calendarId") or "primary"),
        "summary": str(data.get("summary") or ""),
        "start": str(data.get("start") or ""),
        "end": str(data.get("end") or ""),
        "completed": bool(data.get("completed", False)),
        "createdAt": str(data.get("createdAt") or datetime.now(timezone.utc).isoformat()),
    }


def save_link(event_key: str, data: dict[str, Any]) -> dict[str, Any]:
    with config._json_lock:
        store = config.load_timeblocks()
        record = _build_link_record(data)
        store[event_key] = record
        config.save_timeblocks(store)
        return {"eventKey": event_key, **record}


def save_links_batch(entries: list[tuple[str, dict[str, Any]]]) -> list[dict[str, Any]]:
    if not entries:
        return []
    with config._json_lock:
        store = config.load_timeblocks()
        saved: list[dict[str, Any]] = []
        for event_key, data in entries:
            record = _build_link_record(data)
            store[event_key] = record
            saved.append({"eventKey": event_key, **record})
        config.save_timeblocks(store)
        return saved


def delete_link(event_key: str) -> dict[str, Any] | None:
    with config._json_lock:
        store = config.load_timeblocks()
        removed = store.pop(event_key, None)
        if removed is None:
            return None
        config.save_timeblocks(store)
        return {"eventKey": event_key, **removed}
