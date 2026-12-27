from __future__ import annotations

import re
from datetime import date, datetime, timedelta
from typing import Any
from zoneinfo import ZoneInfo

_WEEKDAYS = {
    "mon": 0, "monday": 0,
    "tue": 1, "tues": 1, "tuesday": 1,
    "wed": 2, "wednesday": 2,
    "thu": 3, "thur": 3, "thurs": 3, "thursday": 3,
    "fri": 4, "friday": 4,
    "sat": 5, "saturday": 5,
    "sun": 6, "sunday": 6,
}

_MONTHS = {
    "jan": 1, "january": 1,
    "feb": 2, "february": 2,
    "mar": 3, "march": 3,
    "apr": 4, "april": 4,
    "may": 5,
    "jun": 6, "june": 6,
    "jul": 7, "july": 7,
    "aug": 8, "august": 8,
    "sep": 9, "sept": 9, "september": 9,
    "oct": 10, "october": 10,
    "nov": 11, "november": 11,
    "dec": 12, "december": 12,
}

_RESERVED_TAGS = {
    "rem", "reminder", "reminders",
    "trello", "card",
    "ooo",
    "event", "cal",
    "flagged", "flag",
}


def _resolve_month_day(month: int, day: int, today: date) -> date | None:
    try:
        candidate = date(today.year, month, day)
    except ValueError:
        return None
    if candidate < today - timedelta(days=3):
        try:
            candidate = date(today.year + 1, month, day)
        except ValueError:
            return None
    return candidate


def _strip_span(text: str, start: int, end: int) -> str:
    return (text[:start] + " " + text[end:]).strip()


def _clean_title(text: str) -> str:
    t = re.sub(r"\s+", " ", text).strip()
    t = re.sub(r"^[\s\-–,:;]+|[\s\-–,:;]+$", "", t).strip()
    # Clean dangling preposition left after stripping date/time tokens
    t = re.sub(r"\s+\b(?:on|at|for|from|to)\s*$", "", t, flags=re.I).strip()
    return t


def parse_capture(
    text: str,
    tz_name: str = "America/Chicago",
    default_account: str = "personal",
    now: datetime | None = None,
) -> dict[str, Any]:
    raw = (text or "").strip()
    tz = ZoneInfo(tz_name)
    ref = now.astimezone(tz) if now and now.tzinfo else (now.replace(tzinfo=tz) if now else datetime.now(tz))
    today = ref.date()

    work = raw
    kind: str | None = None
    account = default_account if default_account in ("work", "personal") else "personal"
    flagged = False
    list_hint: str | None = None

    # Leading OOO phrase
    m_lead_ooo = re.match(r"^(?:out\s+of\s+office|ooo)\b\s*", work, flags=re.I)
    if m_lead_ooo:
        kind = "ooo"
        account = "work"
        work = work[m_lead_ooo.end():]

    # Account markers: @work, @personal, @home
    m_acct = re.search(r"(?:^|\s)@(work|personal|home)\b", work, flags=re.I)
    if m_acct:
        tok = m_acct.group(1).lower()
        account = "work" if tok == "work" else "personal"
        work = _strip_span(work, m_acct.start(), m_acct.end())

    # Explicit list:<name> hint
    m_list = re.search(r"(?:^|\s)list:([\w\-]+)", work, flags=re.I)
    if m_list:
        list_hint = m_list.group(1)
        work = _strip_span(work, m_list.start(), m_list.end())

    # Hash / bang tags
    for m_tag in list(re.finditer(r"(?:^|\s)([#!])([a-zA-Z][\w\-]*)", work)):
        sigil, tag_raw = m_tag.group(1), m_tag.group(2)
        tag = tag_raw.lower()
        if tag in ("rem", "reminder", "reminders"):
            kind = "reminder"
            work = work.replace(m_tag.group(0), " ", 1)
        elif tag in ("trello", "card"):
            kind = "trello"
            work = work.replace(m_tag.group(0), " ", 1)
        elif tag == "ooo":
            kind = "ooo"
            account = "work"
            work = work.replace(m_tag.group(0), " ", 1)
        elif tag in ("event", "cal"):
            kind = "event"
            work = work.replace(m_tag.group(0), " ", 1)
        elif tag in ("flagged", "flag"):
            flagged = True
            work = work.replace(m_tag.group(0), " ", 1)
        elif sigil == "#" and tag not in _RESERVED_TAGS and not list_hint:
            list_hint = tag_raw
            work = work.replace(m_tag.group(0), " ", 1)

    if re.search(r"!\s*$", work):
        flagged = True
        work = re.sub(r"!\s*$", "", work).strip()

    # Date & date-range extraction
    start_date: date | None = None
    end_date: date | None = None

    # ISO range: 2026-12-28 to 2026-12-30
    m_iso_range = re.search(r"\b(\d{4}-\d{2}-\d{2})\s*(?:to|–|-)\s*(\d{4}-\d{2}-\d{2})\b", work, flags=re.I)
    if m_iso_range:
        try:
            start_date = date.fromisoformat(m_iso_range.group(1))
            end_date = date.fromisoformat(m_iso_range.group(2))
            work = _strip_span(work, m_iso_range.start(), m_iso_range.end())
        except ValueError:
            pass

    # Month day range: Dec 28-30 or Dec 28 to Jan 2
    if start_date is None:
        mon_re = "|".join(_MONTHS.keys())
        m_md_range = re.search(
            rf"\b({mon_re})\.?\s+(\d{{1,2}})\s*(?:to|–|-)\s*(?:({mon_re})\.?\s+)?(\d{{1,2}})\b",
            work,
            flags=re.I,
        )
        if m_md_range:
            m1 = _MONTHS[m_md_range.group(1).lower()]
            d1 = int(m_md_range.group(2))
            m2 = _MONTHS[m_md_range.group(3).lower()] if m_md_range.group(3) else m1
            d2 = int(m_md_range.group(4))
            sd = _resolve_month_day(m1, d1, today)
            ed = _resolve_month_day(m2, d2, sd or today) if sd else None
            if sd and ed:
                if ed < sd:
                    try:
                        ed = ed.replace(year=sd.year + 1)
                    except ValueError:
                        ed = None
                if ed is not None:
                    start_date, end_date = sd, ed
                    work = _strip_span(work, m_md_range.start(), m_md_range.end())

    # Single ISO date
    if start_date is None:
        m_iso = re.search(r"\b(\d{4}-\d{2}-\d{2})\b", work)
        if m_iso:
            try:
                start_date = date.fromisoformat(m_iso.group(1))
                work = _strip_span(work, m_iso.start(), m_iso.end())
            except ValueError:
                pass

    # Single Month Day: Dec 28
    if start_date is None:
        mon_re = "|".join(_MONTHS.keys())
        m_md = re.search(rf"\b({mon_re})\.?\s+(\d{{1,2}})\b", work, flags=re.I)
        if m_md:
            sd = _resolve_month_day(_MONTHS[m_md.group(1).lower()], int(m_md.group(2)), today)
            if sd:
                start_date = sd
                work = _strip_span(work, m_md.start(), m_md.end())

    # Relative keywords: today, tomorrow
    if start_date is None:
        m_rel = re.search(r"\b(today|tod|tomorrow|tom|tmrw)\b", work, flags=re.I)
        if m_rel:
            tok = m_rel.group(1).lower()
            start_date = today if tok in ("today", "tod") else today + timedelta(days=1)
            work = _strip_span(work, m_rel.start(), m_rel.end())

    # Weekday: (next )?thu/thursday
    if start_date is None:
        wk_re = "|".join(sorted(_WEEKDAYS.keys(), key=len, reverse=True))
        m_wk = re.search(rf"\b(next\s+)?({wk_re})\b", work, flags=re.I)
        if m_wk:
            is_next = bool(m_wk.group(1))
            target_wd = _WEEKDAYS[m_wk.group(2).lower()]
            delta = (target_wd - today.weekday()) % 7
            if delta == 0:
                delta = 7
            elif is_next and delta < 7:
                delta += 7
            start_date = today + timedelta(days=delta)
            work = _strip_span(work, m_wk.start(), m_wk.end())

    # Duration: 30m, 45min, 1h, 1.5h, 2hr, 2hrs
    duration_minutes: int | None = None
    m_dur = re.search(r"\b(\d+(?:\.\d+)?)\s*(hrs?|hours?|h|mins?|minutes?|m)\b", work, flags=re.I)
    if m_dur:
        val = float(m_dur.group(1))
        unit = m_dur.group(2).lower()
        duration_minutes = max(15, int(round(val * 60))) if unit.startswith("h") else max(5, int(round(val)))
        work = _strip_span(work, m_dur.start(), m_dur.end())

    # Time: noon, midnight, 9am, 2:30pm, 14:30
    hour: int | None = None
    minute: int = 0
    m_word_t = re.search(r"\b(noon|midnight)\b", work, flags=re.I)
    if m_word_t:
        hour = 12 if m_word_t.group(1).lower() == "noon" else 0
        minute = 0
        work = _strip_span(work, m_word_t.start(), m_word_t.end())
    else:
        m_ampm = re.search(r"\b(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b", work, flags=re.I)
        if m_ampm:
            h = int(m_ampm.group(1))
            mn = int(m_ampm.group(2) or 0)
            ap = m_ampm.group(3).lower()
            if 1 <= h <= 12 and 0 <= mn < 60:
                if ap == "pm" and h != 12:
                    h += 12
                elif ap == "am" and h == 12:
                    h = 0
                hour, minute = h, mn
                work = _strip_span(work, m_ampm.start(), m_ampm.end())
        else:
            m_24 = re.search(r"\b(?:at\s+)?([01]?\d|2[0-3]):([0-5]\d)\b", work, flags=re.I)
            if m_24:
                hour = int(m_24.group(1))
                minute = int(m_24.group(2))
                work = _strip_span(work, m_24.start(), m_24.end())

    # Infer kind if not explicitly tagged
    if kind is None:
        if hour is not None or duration_minutes is not None:
            kind = "event"
        else:
            kind = "reminder"

    if kind == "ooo":
        account = "work"

    title = _clean_title(work)
    if not title:
        title = "Out of Office" if kind == "ooo" else "Untitled"

    start_iso: str | None = None
    end_iso: str | None = None
    due_iso: str | None = None
    all_day = False

    if kind == "ooo":
        sd = start_date or today
        ed = end_date or sd
        all_day = True
        start_iso = sd.isoformat()
        end_iso = ed.isoformat()
    elif kind == "event":
        sd = start_date or today
        if hour is None:
            # Default timed events to next rounded hour if no time given
            all_day = start_date is not None and duration_minutes is None
            if all_day:
                inclusive_end = end_date or sd
                start_iso = sd.isoformat()
                end_iso = (inclusive_end + timedelta(days=1)).isoformat()
            else:
                base_dt = datetime(sd.year, sd.month, sd.day, max(8, min(20, ref.hour + 1)), 0, 0, tzinfo=tz)
                dur = duration_minutes or 60
                start_iso = base_dt.isoformat()
                end_iso = (base_dt + timedelta(minutes=dur)).isoformat()
                duration_minutes = dur
        else:
            base_dt = datetime(sd.year, sd.month, sd.day, hour, minute, 0, tzinfo=tz)
            dur = duration_minutes or 60
            start_iso = base_dt.isoformat()
            end_iso = (base_dt + timedelta(minutes=dur)).isoformat()
            duration_minutes = dur
    else:
        # reminder or trello card
        if start_date is not None or hour is not None:
            sd = start_date or today
            if hour is not None:
                dt = datetime(sd.year, sd.month, sd.day, hour, minute, 0, tzinfo=tz)
                due_iso = dt.isoformat()
                all_day = False
            else:
                if kind == "trello":
                    dt = datetime(sd.year, sd.month, sd.day, 17, 0, 0, tzinfo=tz)
                    due_iso = dt.isoformat()
                    all_day = False
                else:
                    dt = datetime(sd.year, sd.month, sd.day, 9, 0, 0, tzinfo=tz)
                    due_iso = dt.isoformat()
                    all_day = True

    parts = [kind.upper() if kind == "ooo" else kind.capitalize()]
    if kind in ("event", "ooo"):
        parts.append(f"@{account}")
    if start_iso and all_day:
        disp_end = end_iso
        if kind != "ooo" and end_iso:
            disp_end = (date.fromisoformat(end_iso) - timedelta(days=1)).isoformat()
        parts.append(start_iso if not disp_end or disp_end == start_iso else f"{start_iso} → {disp_end}")
    elif start_iso:
        sdt = datetime.fromisoformat(start_iso)
        parts.append(sdt.strftime("%a %b %-d %-I:%M%p").replace(":00", ""))
        if duration_minutes:
            parts.append(f"{duration_minutes}m")
    elif due_iso:
        ddt = datetime.fromisoformat(due_iso)
        parts.append(ddt.strftime("%a %b %-d") if all_day else ddt.strftime("%a %b %-d %-I:%M%p").replace(":00", ""))
    if list_hint:
        parts.append(f"#{list_hint}")
    if flagged:
        parts.append("flagged")

    return {
        "kind": kind,
        "title": title,
        "account": account,
        "start": start_iso,
        "end": end_iso,
        "due": due_iso,
        "allDay": all_day,
        "durationMinutes": duration_minutes,
        "listHint": list_hint,
        "flagged": flagged,
        "raw": raw,
        "summary": " · ".join(parts),
    }
