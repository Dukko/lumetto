from __future__ import annotations

import json
import math
import os
import re
import shutil
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

_health_cache: dict[str, tuple[float, dict[str, Any]]] = {}
_HEALTH_TTL_SECONDS = 30.0
_UNSET: Any = object()
_VALID_PRIORITIES = frozenset({0, 1, 5, 9})
_HEX_COLOR_RE = re.compile(r"^#[0-9a-f]{6}$")
_NON_ICLOUD_MARKERS = (
    "google",
    "gmail",
    "exchange",
    "outlook",
    "subscribed",
    "subscription",
    "webcal",
    "birthday",
    "holiday",
)


def _normalize_hex_color(raw: Any) -> str | None:
    if not isinstance(raw, str):
        return None
    s = raw.strip().lower()
    return s if _HEX_COLOR_RE.match(s) else None


def _is_icloud_calendar(item: dict[str, Any], google_emails: set[str] | None = None) -> bool:
    for field in ("source", "accountType", "account", "provider", "type"):
        val = item.get(field)
        if isinstance(val, str) and val.strip():
            low = val.strip().lower()
            if any(marker in low for marker in _NON_ICLOUD_MARKERS):
                return False
    excluded_emails = {e.strip().lower() for e in (google_emails or set()) if e and e.strip()}
    for field in ("id", "title", "name"):
        val = item.get(field)
        if isinstance(val, str) and val.strip():
            low = val.strip().lower()
            if low in excluded_emails or low.endswith("@group.calendar.google.com") or low.endswith("@gmail.com"):
                return False
    return True


def _format_skykeep_all_day(start_ts: float, end_ts: float, tz: ZoneInfo) -> tuple[str, str]:
    start_dt = datetime.fromtimestamp(start_ts, tz=timezone.utc).astimezone(tz)
    end_dt = datetime.fromtimestamp(end_ts, tz=timezone.utc).astimezone(tz)
    start_date = start_dt.date()
    if end_dt.hour == 0 and end_dt.minute == 0 and end_dt.second == 0:
        end_date = end_dt.date()
    else:
        end_date = end_dt.date() + timedelta(days=1)
    if end_date <= start_date:
        end_date = start_date + timedelta(days=1)
    return start_date.isoformat(), end_date.isoformat()


def invalidate_health_cache() -> None:
    _health_cache.clear()


class SkyKeepError(RuntimeError):
    def __init__(self, message: str, status_code: int = 502, code: str = "error") -> None:
        super().__init__(message)
        self.status_code = status_code
        self.code = code


class SkyKeepClient:
    """Optional self-hosted adapter around the SkyKeep CLI.

    Read flags:
      --reminder-lists, --reminders-today, --reminders <list id>, --calendars, --events
    Write flags:
      --create-reminder, --edit-reminder, --delete-reminder, --complete-reminder, --uncomplete-reminder

    Apple macOS/iOS apps read iCloud Calendar & Reminders natively via EventKit.
    """

    def __init__(
        self,
        binary_path: str,
        tz_name: str = "UTC",
        timeout: float = 12.0,
        google_emails: set[str] | None = None,
    ) -> None:
        self.binary_path = (binary_path or "").strip()
        self.tz_name = tz_name or "UTC"
        self.timeout = timeout
        self.google_emails = set(google_emails or ())

    @property
    def configured(self) -> bool:
        return bool(self.binary_path)

    def resolve_binary(self) -> str | None:
        if not self.binary_path:
            return None
        path = Path(self.binary_path)
        if path.exists() and os.access(path, os.X_OK):
            return str(path)
        return shutil.which(self.binary_path)

    def _disabled_health(self) -> dict[str, Any]:
        return {
            "connected": False,
            "configured": False,
            "status": "disabled",
            "binary": "",
            "detail": "Optional self-hosted SkyKeep is not configured. Apple devices use native EventKit.",
        }

    def _run(self, args: list[str]) -> subprocess.CompletedProcess[str]:
        if not self.configured:
            raise SkyKeepError(
                "Optional self-hosted SkyKeep is not configured. Set LUMETTO_SKYKEEP_BIN or configure it in Settings → Connections.",
                status_code=501,
                code="disabled",
            )
        binary = self.resolve_binary()
        if not binary:
            raise SkyKeepError(
                f"SkyKeep binary not found at '{self.binary_path}'. Install SkyKeep or update the path in Connections.",
                status_code=503,
                code="binary_missing",
            )
        cmd = [binary, *args]
        try:
            return subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                timeout=self.timeout,
                env=os.environ.copy(),
                check=False,
            )
        except subprocess.TimeoutExpired as exc:
            raise SkyKeepError(
                f"SkyKeep CLI timed out after {int(self.timeout)}s.",
                status_code=504,
                code="timeout",
            ) from exc
        except OSError as exc:
            raise SkyKeepError(
                f"Could not launch SkyKeep ({exc}). Check permissions or container setup.",
                status_code=503,
                code="launch_failed",
            ) from exc

    def _parse_json(self, args: list[str]) -> Any:
        proc = self._run(args)
        if proc.returncode == 2:
            stderr = (proc.stderr or "").strip()
            raise SkyKeepError(
                stderr or "No SkyKeep library signed in yet. Start the SkyKeep sidecar with ENABLE_NOVNC=1 to sign in with Apple 2FA.",
                status_code=409,
                code="needs_auth",
            )
        if proc.returncode != 0:
            stderr = (proc.stderr or proc.stdout or "").strip()
            raise SkyKeepError(
                stderr or f"SkyKeep exited with code {proc.returncode}.",
                status_code=502,
                code="cli_error",
            )
        raw = (proc.stdout or "").strip()
        if not raw:
            return []
        try:
            return json.loads(raw)
        except ValueError as exc:
            raise SkyKeepError(
                f"SkyKeep returned non-JSON output: {raw[:200]}",
                status_code=502,
                code="bad_json",
            ) from exc

    def quick_health(self) -> dict[str, Any]:
        """Non-blocking health lookup without spawning the SkyKeep CLI."""
        if not self.configured:
            return self._disabled_health()
        binary = self.resolve_binary()
        if not binary:
            return {
                "connected": False,
                "configured": True,
                "status": "binary_missing",
                "binary": self.binary_path,
                "detail": "SkyKeep binary not found.",
            }
        cached = _health_cache.get(binary)
        if cached and (time.time() - cached[0]) < _HEALTH_TTL_SECONDS:
            return cached[1]
        return {
            "connected": False,
            "configured": True,
            "status": "unchecked",
            "binary": binary,
            "detail": "Binary installed. Sign in or refresh live view to verify SkyKeep library.",
        }

    def health(self, *, force: bool = False) -> dict[str, Any]:
        if not self.configured:
            return self._disabled_health()
        binary = self.resolve_binary()
        if not binary:
            return {
                "connected": False,
                "configured": True,
                "status": "binary_missing",
                "binary": self.binary_path,
                "detail": "SkyKeep binary not found.",
            }
        now = time.time()
        cached = _health_cache.get(binary)
        if not force and cached and (now - cached[0]) < _HEALTH_TTL_SECONDS:
            return cached[1]
        try:
            lists = self._parse_json(["--reminder-lists"])
            count = len(lists) if isinstance(lists, list) else 0
            result = {
                "connected": True,
                "configured": True,
                "status": "connected",
                "binary": binary,
                "listCount": count,
                "detail": f"Connected ({count} reminder lists)",
            }
        except SkyKeepError as exc:
            result = {
                "connected": False,
                "configured": True,
                "status": exc.code,
                "binary": binary,
                "detail": str(exc),
            }
        _health_cache[binary] = (now, result)
        return result

    def _record_connected(self, list_count: int) -> None:
        binary = self.resolve_binary()
        if not binary:
            return
        _health_cache[binary] = (
            time.time(),
            {
                "connected": True,
                "configured": True,
                "status": "connected",
                "binary": binary,
                "listCount": list_count,
                "detail": f"Connected ({list_count} reminder lists)",
            },
        )

    def get_reminders(self) -> dict[str, Any]:
        lists_raw = self._parse_json(["--reminder-lists"])
        lists = [
            {"id": str(item["id"]), "title": str(item.get("title") or "Reminders")}
            for item in (lists_raw if isinstance(lists_raw, list) else [])
        ]
        list_titles = {item["id"]: item["title"] for item in lists}

        by_id: dict[str, dict[str, Any]] = {}
        tz = ZoneInfo(self.tz_name)
        now_local = datetime.now(tz)
        today_start = now_local.replace(hour=0, minute=0, second=0, microsecond=0)
        today_end = today_start.replace(hour=23, minute=59, second=59, microsecond=999999)

        def ingest(items: Any) -> None:
            if not isinstance(items, list):
                return
            for item in items:
                rid = str(item.get("id") or "")
                if not rid:
                    continue
                due_ts = item.get("due")
                is_all_day = bool(item.get("allDay", False))
                due_iso = None
                bucket = "upcoming"
                if due_ts is not None:
                    try:
                        if is_all_day:
                            utc_d = datetime.fromtimestamp(float(due_ts), tz=timezone.utc).date()
                            due_dt = datetime(utc_d.year, utc_d.month, utc_d.day, tzinfo=tz)
                        else:
                            due_dt = datetime.fromtimestamp(float(due_ts), tz=timezone.utc).astimezone(tz)
                        due_iso = due_dt.isoformat()
                        if due_dt < today_start:
                            bucket = "overdue"
                        elif due_dt <= today_end:
                            bucket = "today"
                        else:
                            bucket = "upcoming"
                    except (TypeError, ValueError, OSError):
                        due_iso = None
                else:
                    bucket = "anytime"
                lid = str(item.get("list") or "")
                by_id[rid] = {
                    "id": rid,
                    "listId": lid,
                    "listTitle": list_titles.get(lid, "Reminders"),
                    "title": str(item.get("title") or "(untitled)"),
                    "notes": item.get("notes") or "",
                    "due": due_iso,
                    "allDay": is_all_day,
                    "flagged": bool(item.get("flagged", False)),
                    "priority": int(item.get("priority") or 0),
                    "parent": item.get("parent"),
                    "completed": False,
                    "bucket": bucket,
                    "source": "skykeep",
                    "readOnly": False,
                }

        if not lists:
            ingest(self._parse_json(["--reminders-today"]))
        else:
            def _fetch_list(lid: str) -> Any:
                return self._parse_json(["--reminders", lid])

            with ThreadPoolExecutor(max_workers=min(4, len(lists))) as pool:
                for list_items in pool.map(_fetch_list, [lst["id"] for lst in lists]):
                    ingest(list_items)

        bucket_order = {"overdue": 0, "today": 1, "upcoming": 2, "anytime": 3}
        reminders = sorted(
            by_id.values(),
            key=lambda r: (
                bucket_order.get(r["bucket"], 9),
                r["due"] or "9999-12-31T00:00:00Z",
                -1 if r["flagged"] else 0,
                r["priority"] if r["priority"] else 99,
            ),
        )
        self._record_connected(len(lists))
        return {
            "lists": lists,
            "items": reminders,
            "fetchedAt": datetime.now(timezone.utc).isoformat(),
            "source": "skykeep",
            "configured": True,
        }

    def _matches_expected_fields(
        self,
        item: dict[str, Any],
        expect_fields: dict[str, Any],
    ) -> bool:
        for key, val in expect_fields.items():
            if key == "title":
                if str(item.get("title") or "") != str(val).strip():
                    return False
            elif key == "notes":
                if str(item.get("notes") or "").strip() != str(val or "").strip():
                    return False
            elif key == "flagged":
                if bool(item.get("flagged", False)) != bool(val):
                    return False
            elif key == "priority":
                if int(item.get("priority") or 0) != int(val):
                    return False
            elif key == "listId":
                if str(item.get("listId") or "") != str(val).strip():
                    return False
            elif key == "allDay":
                if bool(item.get("allDay", False)) != bool(val):
                    return False
            elif key == "due":
                if val is None or str(val).strip() == "":
                    if item.get("due") is not None:
                        return False
                else:
                    raw_item_due = item.get("due")
                    if not raw_item_due:
                        return False
                    item_all_day = bool(item.get("allDay", False))
                    exp_all_day = (
                        bool(expect_fields["allDay"])
                        if "allDay" in expect_fields and expect_fields["allDay"] is not None
                        else item_all_day
                    )
                    try:
                        exp_ts = _iso_to_unix(str(val), self.tz_name, all_day=exp_all_day)
                        got_ts = _iso_to_unix(str(raw_item_due), self.tz_name, all_day=item_all_day)
                    except SkyKeepError:
                        return False
                    if got_ts != exp_ts:
                        return False
        return True

    def wait_for_reminder_sync(
        self,
        reminder_id: str | None = None,
        *,
        expect_deleted: bool = False,
        expect_completed: bool | None = None,
        expect_fields: dict[str, Any] | None = None,
        expect_title: str | None = None,
        delays: tuple[float, ...] = (0.05, 0.1, 0.2, 0.35),
    ) -> dict[str, Any] | None:
        """Poll SkyKeep's read-only library until an async single-instance write lands."""
        rid = str(reminder_id or "").strip()
        target_title = (expect_title or "").strip()
        for delay in delays:
            if delay > 0:
                time.sleep(delay)
            try:
                data = self.get_reminders()
            except SkyKeepError as exc:
                if exc.code == "needs_auth":
                    raise
                return None
            items = data.get("items") if isinstance(data, dict) else None
            if not isinstance(items, list):
                continue
            by_id = {
                str(it.get("id") or ""): it
                for it in items
                if isinstance(it, dict) and it.get("id")
            }
            if expect_deleted and rid:
                if rid not in by_id:
                    return data
                continue
            if expect_completed is True and rid:
                if rid not in by_id:
                    return data
                continue
            if expect_completed is False and rid:
                if rid in by_id:
                    return data
                continue
            if expect_fields and rid:
                item = by_id.get(rid)
                if item and self._matches_expected_fields(item, expect_fields):
                    return data
                continue
            if rid:
                if rid in by_id:
                    return data
                continue
            if target_title:
                if any(
                    str(it.get("title") or "").strip() == target_title
                    for it in items
                    if isinstance(it, dict)
                ):
                    return data
                continue
            return data
        return None

    def create_reminder(
        self,
        *,
        title: str,
        list_id: str | None = None,
        due_iso: str | None = None,
        all_day: bool = False,
        flagged: bool = False,
    ) -> dict[str, Any]:
        cleaned = title.strip()
        if not cleaned:
            raise SkyKeepError("Reminder title cannot be empty.", status_code=400, code="invalid_input")
        args = [f"--create-reminder={cleaned}"]
        if list_id:
            args.append(f"--list={list_id}")
        if due_iso:
            ts = _iso_to_unix(due_iso, self.tz_name, all_day=all_day)
            args.append(f"--due={ts}")
            if all_day:
                args.append("--all-day")
        if flagged:
            args.append("--flagged")
        proc = self._run(args)
        if proc.returncode == 2:
            raise SkyKeepError(
                (proc.stderr or "").strip() or "SkyKeep is not signed in yet.",
                status_code=409,
                code="needs_auth",
            )
        if proc.returncode != 0:
            raise SkyKeepError(
                (proc.stderr or proc.stdout or "").strip() or f"SkyKeep failed ({proc.returncode}).",
                status_code=502,
                code="cli_error",
            )
        created_id = (proc.stdout or "").strip()
        return {
            "id": created_id or None,
            "title": cleaned,
            "listId": list_id or "",
            "due": due_iso,
            "allDay": all_day,
            "flagged": flagged,
            "completed": False,
            "source": "skykeep",
        }

    def get_calendars(self) -> list[dict[str, Any]]:
        raw = self._parse_json(["--calendars"])
        if not isinstance(raw, list):
            return []
        cals: list[dict[str, Any]] = []
        for item in raw:
            if not isinstance(item, dict):
                continue
            cid = str(item.get("id") or "").strip()
            if not cid or not _is_icloud_calendar(item, google_emails=self.google_emails):
                continue
            cals.append(
                {
                    "id": cid,
                    "account": "icloud",
                    "name": str(item.get("title") or item.get("name") or "iCloud"),
                    "color": _normalize_hex_color(item.get("color")),
                    "readOnly": not bool(item.get("writable", False)),
                }
            )
        return cals

    def get_events(
        self,
        *,
        days: int = 35,
        calendars: list[dict[str, Any]] | None = None,
    ) -> dict[str, Any]:
        days_clamped = max(1, min(366, int(days)))
        if calendars is None:
            calendars = self.get_calendars()
        cal_map = {c["id"]: c for c in calendars}
        raw_events = self._parse_json(["--events", f"--days={days_clamped}"])
        tz = ZoneInfo(self.tz_name)
        events_out: list[dict[str, Any]] = []
        if isinstance(raw_events, list):
            for item in raw_events:
                if not isinstance(item, dict):
                    continue
                eid = str(item.get("id") or "").strip()
                cid = str(item.get("calendar") or "").strip()
                if not eid or cid not in cal_map:
                    continue
                try:
                    start_ts = float(item["start"])
                    raw_end = item.get("end")
                    end_ts = float(raw_end) if raw_end is not None else start_ts
                except (KeyError, TypeError, ValueError):
                    continue
                if not (math.isfinite(start_ts) and math.isfinite(end_ts)):
                    continue
                all_day = bool(item.get("allDay", False))
                if all_day:
                    start_val, end_val = _format_skykeep_all_day(start_ts, end_ts, tz)
                else:
                    ev_tz = tz
                    raw_tz = item.get("timezone")
                    if isinstance(raw_tz, str) and raw_tz.strip():
                        try:
                            ev_tz = ZoneInfo(raw_tz.strip())
                        except Exception:
                            ev_tz = tz
                    start_val = datetime.fromtimestamp(start_ts, tz=timezone.utc).astimezone(ev_tz).isoformat()
                    end_val = datetime.fromtimestamp(end_ts, tz=timezone.utc).astimezone(ev_tz).isoformat()
                events_out.append(
                    {
                        "id": eid,
                        "account": "icloud",
                        "calendarId": cid,
                        "calendarName": cal_map[cid]["name"],
                        "summary": str(item.get("title") or "(no title)"),
                        "location": str(item.get("location") or ""),
                        "description": "",
                        "start": start_val,
                        "end": end_val,
                        "allDay": all_day,
                        "eventType": "default",
                        "outOfOfficeProperties": None,
                        "transparency": "opaque",
                        "visibility": "default",
                        "isLumettoMirror": False,
                        "htmlLink": "",
                        "source": "skykeep",
                        "readOnly": True,
                    }
                )
        events_out.sort(key=lambda e: (e["start"], e["summary"], e["id"]))
        return {
            "calendars": calendars,
            "events": events_out,
            "fetchedDays": days_clamped,
            "fetchedAt": datetime.now(timezone.utc).isoformat(),
        }

    def set_completed(self, reminder_id: str, completed: bool) -> dict[str, Any]:
        flag = "--complete-reminder" if completed else "--uncomplete-reminder"
        proc = self._run([f"{flag}={reminder_id}"])
        if proc.returncode == 2:
            raise SkyKeepError(
                (proc.stderr or "").strip() or "SkyKeep is not signed in yet.",
                status_code=409,
                code="needs_auth",
            )
        if proc.returncode != 0:
            raise SkyKeepError(
                (proc.stderr or proc.stdout or "").strip() or f"SkyKeep failed ({proc.returncode}).",
                status_code=502,
                code="cli_error",
            )
        return {"id": reminder_id, "completed": completed, "source": "skykeep"}

    def edit_reminder(
        self,
        reminder_id: str,
        *,
        title: str | None = _UNSET,
        notes: str | None = _UNSET,
        due_iso: str | None = _UNSET,
        all_day: bool | None = _UNSET,
        flagged: bool | None = _UNSET,
        priority: int | None = _UNSET,
        list_id: str | None = _UNSET,
    ) -> dict[str, Any]:
        rid = (reminder_id or "").strip()
        if not rid:
            raise SkyKeepError("Reminder id cannot be empty.", status_code=400, code="invalid_input")

        args = [f"--edit-reminder={rid}"]
        changed: dict[str, Any] = {}

        if title is not _UNSET and title is not None:
            cleaned = title.strip()
            if not cleaned:
                raise SkyKeepError("Reminder title cannot be empty.", status_code=400, code="invalid_input")
            args.append(f"--title={cleaned}")
            changed["title"] = cleaned

        if notes is not _UNSET:
            if notes is None or notes == "":
                args.append("--clear-notes")
                changed["notes"] = ""
            else:
                args.append(f"--notes={notes}")
                changed["notes"] = notes

        clearing_due = due_iso is not _UNSET and (due_iso is None or str(due_iso).strip() == "")
        setting_due = due_iso is not _UNSET and not clearing_due

        if clearing_due and all_day is True:
            raise SkyKeepError(
                "Cannot set allDay when clearing a reminder's due date.",
                status_code=400,
                code="invalid_input",
            )

        if clearing_due:
            args.append("--clear-due")
            changed["due"] = None
            if all_day is False:
                args.append("--no-all-day")
                changed["allDay"] = False
        elif setting_due:
            is_all_day = bool(all_day) if (all_day is not _UNSET and all_day is not None) else False
            ts = _iso_to_unix(str(due_iso), self.tz_name, all_day=is_all_day)
            args.append(f"--due={ts}")
            changed["due"] = str(due_iso)
            if all_day is not _UNSET and all_day is not None:
                args.append("--all-day" if all_day else "--no-all-day")
                changed["allDay"] = bool(all_day)
        elif all_day is not _UNSET and all_day is not None:
            args.append("--all-day" if all_day else "--no-all-day")
            changed["allDay"] = bool(all_day)

        if flagged is not _UNSET and flagged is not None:
            args.append("--flagged" if flagged else "--unflagged")
            changed["flagged"] = bool(flagged)

        if priority is not _UNSET and priority is not None:
            try:
                prio = int(priority)
            except (TypeError, ValueError) as exc:
                raise SkyKeepError(
                    f"Invalid reminder priority: {priority!r}. Expected 0, 1, 5, or 9.",
                    status_code=400,
                    code="invalid_input",
                ) from exc
            if prio not in _VALID_PRIORITIES:
                raise SkyKeepError(
                    f"Invalid reminder priority {prio}. Expected 0 (none), 1 (high), 5 (medium), or 9 (low).",
                    status_code=400,
                    code="invalid_input",
                )
            args.append(f"--priority={prio}")
            changed["priority"] = prio

        if list_id is not _UNSET and list_id is not None:
            lid = str(list_id).strip()
            if not lid:
                raise SkyKeepError("Reminder listId cannot be empty.", status_code=400, code="invalid_input")
            args.append(f"--list={lid}")
            changed["listId"] = lid

        if len(args) == 1:
            raise SkyKeepError(
                "Provide at least one field to edit on the reminder.",
                status_code=400,
                code="invalid_input",
            )

        proc = self._run(args)
        if proc.returncode == 2:
            raise SkyKeepError(
                (proc.stderr or "").strip() or "SkyKeep is not signed in yet.",
                status_code=409,
                code="needs_auth",
            )
        if proc.returncode != 0:
            raise SkyKeepError(
                (proc.stderr or proc.stdout or "").strip() or f"SkyKeep failed ({proc.returncode}).",
                status_code=502,
                code="cli_error",
            )
        return {"id": rid, **changed, "source": "skykeep"}

    def delete_reminder(self, reminder_id: str) -> dict[str, Any]:
        rid = (reminder_id or "").strip()
        if not rid:
            raise SkyKeepError("Reminder id cannot be empty.", status_code=400, code="invalid_input")
        proc = self._run([f"--delete-reminder={rid}"])
        if proc.returncode == 2:
            raise SkyKeepError(
                (proc.stderr or "").strip() or "SkyKeep is not signed in yet.",
                status_code=409,
                code="needs_auth",
            )
        if proc.returncode != 0:
            raise SkyKeepError(
                (proc.stderr or proc.stdout or "").strip() or f"SkyKeep failed ({proc.returncode}).",
                status_code=502,
                code="cli_error",
            )
        return {"id": rid, "deleted": True, "source": "skykeep"}


def _iso_to_unix(iso_str: str, tz_name: str, *, all_day: bool = False) -> int:
    text = iso_str.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        if all_day:
            if len(text) == 10:
                d = datetime.fromisoformat(text).date()
            else:
                dt = datetime.fromisoformat(text)
                if dt.tzinfo is None:
                    dt = dt.replace(tzinfo=ZoneInfo(tz_name))
                d = dt.astimezone(ZoneInfo(tz_name)).date()
            return int(datetime(d.year, d.month, d.day, tzinfo=timezone.utc).timestamp())
        if len(text) == 10:
            dt = datetime.fromisoformat(text).replace(tzinfo=ZoneInfo(tz_name), hour=9, minute=0)
        else:
            dt = datetime.fromisoformat(text)
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=ZoneInfo(tz_name))
    except ValueError as exc:
        raise SkyKeepError(
            f"Invalid reminder due date: {iso_str!r}",
            status_code=400,
            code="invalid_input",
        ) from exc
    return int(dt.timestamp())
