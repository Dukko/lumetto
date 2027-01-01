from __future__ import annotations

import asyncio
import hashlib
import json
import math
import os
import sqlite3
import threading
import time
from collections.abc import Callable, Coroutine
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

from server import config
from server.integrations import gcal
from server.integrations.skykeep import SkyKeepClient, SkyKeepError
from server.integrations.trello import TrelloClient, TrelloError

DEFAULT_TTL_SECONDS = 180.0
DEFAULT_CAL_PAST_DAYS = 7
DEFAULT_CAL_FUTURE_DAYS = 30


def _hash_payload(payload: Any) -> str:
    raw = json.dumps(payload, sort_keys=True, separators=(",", ":"), default=str).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()[:16]


def _range_cache_part(raw_iso: str, parsed: datetime | None) -> str:
    return str(int(parsed.timestamp())) if parsed is not None else raw_iso


def _event_overlaps(ev: dict[str, Any], req_start: datetime, req_end: datetime, tz: ZoneInfo) -> bool:
    s = config.parse_iso(ev.get("start"), default_tz=tz)
    e = config.parse_iso(ev.get("end"), default_tz=tz)
    if not s:
        return True
    if not e:
        e = s + timedelta(days=1) if ev.get("allDay") else s
    if ev.get("allDay") and e <= s:
        e = s + timedelta(days=1)
    if e == s:
        return req_start <= s < req_end
    return s < req_end and e > req_start


class CacheStore:
    """Lightweight WAL-mode SQLite snapshot store for instant reads across native clients."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._conn: sqlite3.Connection | None = None
        self._conn_path: str | None = None
        self._mem: dict[tuple[str, str], tuple[Any, str, float]] = {}

    def _db_path(self) -> Path:
        return Path(config.CACHE_DB_PATH)

    def close(self) -> None:
        with self._lock:
            self._mem.clear()
            if self._conn is not None:
                try:
                    self._conn.close()
                except sqlite3.Error:
                    pass
                self._conn = None
                self._conn_path = None

    def _conn_locked(self) -> sqlite3.Connection:
        path = self._db_path()
        key = str(path)
        if self._conn is not None and self._conn_path == key and path.exists():
            return self._conn
        if self._conn is not None:
            try:
                self._conn.close()
            except sqlite3.Error:
                pass
            self._conn = None
            self._conn_path = None
        path.parent.mkdir(parents=True, exist_ok=True)
        try:
            os.chmod(path.parent, 0o700)
        except OSError:
            pass
        conn = sqlite3.connect(key, timeout=5.0, check_same_thread=False)
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute("PRAGMA synchronous=NORMAL")
        conn.execute(
            """
            CREATE TABLE IF NOT EXISTS snapshots (
                key TEXT PRIMARY KEY,
                payload TEXT NOT NULL,
                etag TEXT NOT NULL,
                fetched_at REAL NOT NULL
            )
            """
        )
        conn.commit()
        try:
            os.chmod(path, 0o600)
        except OSError:
            pass
        self._conn = conn
        self._conn_path = key
        return conn

    def get(self, key: str) -> dict[str, Any] | None:
        db_key = str(self._db_path())
        mem_key = (db_key, key)
        with self._lock:
            hit = self._mem.get(mem_key)
            if hit is not None:
                payload, etag, fetched_at = hit
                return {
                    "payload": dict(payload) if isinstance(payload, dict) else payload,
                    "etag": etag,
                    "fetched_at": fetched_at,
                    "age_seconds": max(0.0, time.time() - fetched_at),
                }
        try:
            with self._lock:
                conn = self._conn_locked()
                row = conn.execute(
                    "SELECT payload, etag, fetched_at FROM snapshots WHERE key = ?",
                    (key,),
                ).fetchone()
        except sqlite3.Error:
            return None
        if not row:
            return None
        try:
            payload = json.loads(row[0])
        except ValueError:
            return None
        fetched_at = float(row[2])
        etag = row[1]
        with self._lock:
            self._mem[mem_key] = (payload, etag, fetched_at)
        return {
            "payload": dict(payload) if isinstance(payload, dict) else payload,
            "etag": etag,
            "fetched_at": fetched_at,
            "age_seconds": max(0.0, time.time() - fetched_at),
        }

    def set(self, key: str, payload: Any) -> tuple[str, bool]:
        encoded = json.dumps(payload, sort_keys=True, separators=(",", ":"), default=str)
        etag = hashlib.sha256(encoded.encode("utf-8")).hexdigest()[:16]
        now = time.time()
        db_key = str(self._db_path())
        changed = True
        try:
            with self._lock:
                conn = self._conn_locked()
                prev = conn.execute("SELECT etag FROM snapshots WHERE key = ?", (key,)).fetchone()
                if prev and prev[0] == etag:
                    changed = False
                conn.execute(
                    """
                    INSERT INTO snapshots (key, payload, etag, fetched_at)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(key) DO UPDATE SET
                        payload = excluded.payload,
                        etag = excluded.etag,
                        fetched_at = excluded.fetched_at
                    """,
                    (key, encoded, etag, now),
                )
                conn.commit()
                self._mem[(db_key, key)] = (payload, etag, now)
        except sqlite3.Error:
            pass
        return etag, changed

    def delete(self, key: str) -> None:
        db_key = str(self._db_path())
        try:
            with self._lock:
                self._mem.pop((db_key, key), None)
                conn = self._conn_locked()
                conn.execute("DELETE FROM snapshots WHERE key = ?", (key,))
                conn.commit()
        except sqlite3.Error:
            pass

    def delete_prefix(self, prefix: str) -> None:
        db_key = str(self._db_path())
        try:
            with self._lock:
                for mk in [k for k in self._mem if k[0] == db_key and k[1].startswith(prefix)]:
                    self._mem.pop(mk, None)
                conn = self._conn_locked()
                conn.execute("DELETE FROM snapshots WHERE key LIKE ?", (f"{prefix}%",))
                conn.commit()
        except sqlite3.Error:
            pass

    def prune_prefix(self, prefix: str, max_age_seconds: float) -> int:
        cutoff = time.time() - max_age_seconds
        db_key = str(self._db_path())
        try:
            with self._lock:
                for mk in [
                    k
                    for k, (_, _, fetched_at) in self._mem.items()
                    if k[0] == db_key and k[1].startswith(prefix) and fetched_at < cutoff
                ]:
                    self._mem.pop(mk, None)
                conn = self._conn_locked()
                cur = conn.execute(
                    "DELETE FROM snapshots WHERE key LIKE ? AND fetched_at < ?",
                    (f"{prefix}%", cutoff),
                )
                conn.commit()
                return int(cur.rowcount or 0)
        except sqlite3.Error:
            return 0

    def stats(self, *, include_entries: bool = True) -> dict[str, Any]:
        entries: dict[str, Any] = {}
        try:
            with self._lock:
                conn = self._conn_locked()
                if include_entries:
                    rows = conn.execute("SELECT key, etag, fetched_at FROM snapshots ORDER BY key").fetchall()
                else:
                    count_row = conn.execute("SELECT COUNT(*) FROM snapshots").fetchone()
                    return {"dbPath": str(self._db_path()), "keys": int(count_row[0] if count_row else 0)}
        except sqlite3.Error:
            if not include_entries:
                return {"dbPath": str(self._db_path()), "keys": 0}
            rows = []
        now = time.time()
        for key, etag, fetched_at in rows:
            entries[key] = {
                "etag": etag,
                "fetchedAt": datetime.fromtimestamp(float(fetched_at), tz=timezone.utc).isoformat(),
                "ageSeconds": round(max(0.0, now - float(fetched_at)), 1),
            }
        return {
            "dbPath": str(self._db_path()),
            "keys": len(entries),
            "entries": entries,
        }


class SyncHub:
    """Coordinates SQLite caching, periodic background polling, and SSE change broadcasts."""

    def __init__(self, ttl_seconds: float = DEFAULT_TTL_SECONDS) -> None:
        self.cache = CacheStore()
        self.ttl_seconds = ttl_seconds
        self._subscribers: set[asyncio.Queue[dict[str, Any]]] = set()
        self._poller_task: asyncio.Task[None] | None = None
        self._autoprep_task: asyncio.Task[None] | None = None
        self._granola_task: asyncio.Task[None] | None = None
        self._last_poll_at: float | None = None
        self._poll_errors: dict[str, str] = {}
        self._inflight: dict[str, asyncio.Task[Any]] = {}
        self._shutdown_event: asyncio.Event | None = None

    def reset(self) -> None:
        self._subscribers.clear()
        self._last_poll_at = None
        self._poll_errors.clear()
        self._inflight.clear()
        self._shutdown_event = None
        self.cache.close()

    def get_shutdown_event(self) -> asyncio.Event:
        if self._shutdown_event is None:
            self._shutdown_event = asyncio.Event()
        return self._shutdown_event

    def signal_shutdown(self) -> None:
        if self._shutdown_event is not None:
            self._shutdown_event.set()

    async def _coalesce(self, key: str, factory: Callable[[], Coroutine[Any, Any, Any]]) -> Any:
        existing = self._inflight.get(key)
        if existing is not None and not existing.done():
            return await asyncio.shield(existing)
        task = asyncio.create_task(factory())
        self._inflight[key] = task
        try:
            return await asyncio.shield(task)
        finally:
            if self._inflight.get(key) is task:
                self._inflight.pop(key, None)

    def subscribe(self) -> asyncio.Queue[dict[str, Any]]:
        q: asyncio.Queue[dict[str, Any]] = asyncio.Queue(maxsize=32)
        self._subscribers.add(q)
        return q

    def unsubscribe(self, q: asyncio.Queue[dict[str, Any]]) -> None:
        self._subscribers.discard(q)

    def _publish(self, event: dict[str, Any]) -> None:
        stale: list[asyncio.Queue[dict[str, Any]]] = []
        for q in list(self._subscribers):
            try:
                if q.full():
                    try:
                        q.get_nowait()
                    except asyncio.QueueEmpty:
                        pass
                q.put_nowait(event)
            except Exception:
                stale.append(q)
        for q in stale:
            self._subscribers.discard(q)

    def broadcast(self, source: str, action: str = "sync", etag: str = "") -> None:
        event = {
            "source": source,
            "action": action,
            "etag": etag,
            "timestamp": datetime.now(timezone.utc).isoformat(),
        }
        self._publish(event)

    def broadcast_event(self, event_name: str, payload: dict[str, Any]) -> None:
        event = {
            "_event": event_name,
            **payload,
            "timestamp": datetime.now(timezone.utc).isoformat(),
        }
        self._publish(event)

    def invalidate(self, source: str, *, action: str = "mutated") -> None:
        if source in ("calendar", "trello"):
            self.cache.delete_prefix(f"{source}:")
        elif source == "all":
            for prefix in ("calendar:", "trello:"):
                self.cache.delete_prefix(prefix)
        self.broadcast(source, action=action)

    def _default_calendar_window(self, tz_name: str) -> tuple[str, str]:
        tz = ZoneInfo(tz_name)
        today = datetime.now(tz).replace(hour=0, minute=0, second=0, microsecond=0)
        start = today - timedelta(days=DEFAULT_CAL_PAST_DAYS)
        end = today + timedelta(days=DEFAULT_CAL_FUTURE_DAYS)
        return start.isoformat(), end.isoformat()

    @staticmethod
    def _skykeep_client(cfg: dict[str, Any]) -> SkyKeepClient:
        emails = {
            str(m.get("email") or "").strip().lower()
            for m in config.get_account_meta(cfg).values()
            if m.get("email")
        }
        return SkyKeepClient(
            str(cfg.get("skykeep_bin") or ""),
            cfg["timezone"],
            google_emails=emails,
        )

    async def _get_icloud_calendars(
        self,
        cfg: dict[str, Any],
        *,
        force_refresh: bool = False,
    ) -> tuple[list[dict[str, Any]], str | None]:
        if not str(cfg.get("skykeep_bin") or "").strip():
            return [], None
        if not force_refresh:
            cached = self.cache.get("icloud:calendars")
            if cached and cached["age_seconds"] <= self.ttl_seconds:
                cals = list((cached["payload"] or {}).get("calendars") or [])
                return cals, None
        async def _fetch_cals() -> tuple[list[dict[str, Any]], str | None]:
            client = self._skykeep_client(cfg)
            if not client.resolve_binary():
                stale = self.cache.get("icloud:calendars")
                stale_cals = list((stale["payload"] or {}).get("calendars") or []) if stale else []
                return stale_cals, "SkyKeep unavailable"
            try:
                cals = await asyncio.to_thread(client.get_calendars)
            except SkyKeepError as exc:
                stale = self.cache.get("icloud:calendars")
                if stale:
                    stale_cals = list((stale["payload"] or {}).get("calendars") or [])
                    return stale_cals, f"SkyKeep failed ({exc.code}); showing last cached iCloud calendars"
                return [], str(exc)
            self.cache.set("icloud:calendars", {"calendars": cals})
            return cals, None

        return await self._coalesce("icloud:calendars", _fetch_cals)

    async def _get_icloud_events(
        self,
        cfg: dict[str, Any],
        *,
        start_iso: str,
        end_iso: str,
        force_refresh: bool = False,
    ) -> tuple[list[dict[str, Any]], str, str | None]:
        if not str(cfg.get("skykeep_bin") or "").strip():
            return [], "disabled", None
        tz = ZoneInfo(cfg["timezone"])
        req_s = config.parse_iso(start_iso, default_tz=tz)
        req_e = config.parse_iso(end_iso, default_tz=tz)
        now_local = datetime.now(tz)
        if req_e:
            delta_days = math.ceil((req_e - now_local).total_seconds() / 86400.0) + 1
            days_needed = max(35, min(366, delta_days))
        else:
            days_needed = 35

        def _filter(events_list: list[dict[str, Any]]) -> list[dict[str, Any]]:
            if not (req_s and req_e):
                return list(events_list)
            return [ev for ev in events_list if _event_overlaps(ev, req_s, req_e, tz)]

        if not force_refresh:
            cached = self.cache.get("icloud:events")
            if (
                cached
                and cached["age_seconds"] <= self.ttl_seconds
                and int((cached["payload"] or {}).get("fetchedDays", 0)) >= days_needed
            ):
                evs = list((cached["payload"] or {}).get("events") or [])
                return _filter(evs), "skykeep", None

        async def _fetch_ic_events() -> tuple[list[dict[str, Any]], str, str | None]:
            client = self._skykeep_client(cfg)
            if not client.resolve_binary():
                stale = self.cache.get("icloud:events")
                if stale:
                    evs = list((stale["payload"] or {}).get("events") or [])
                    return _filter(evs), "skykeep-cached", "iCloud sync failed; showing cached events (binary_missing)"
                return [], "skykeep-error", "SkyKeep binary not found."

            try:
                data = await asyncio.to_thread(client.get_events, days=days_needed)
            except SkyKeepError as exc:
                stale = self.cache.get("icloud:events")
                if stale:
                    evs = list((stale["payload"] or {}).get("events") or [])
                    return _filter(evs), "skykeep-cached", f"iCloud sync failed; showing cached events ({exc.code})"
                return [], "skykeep-error", str(exc)

            self.cache.set("icloud:events", data)
            self.cache.set("icloud:calendars", {"calendars": data.get("calendars") or []})
            return _filter(list(data.get("events") or [])), "skykeep", None

        return await self._coalesce(f"icloud:events:{days_needed}", _fetch_ic_events)

    async def get_calendars(
        self,
        cfg: dict[str, Any],
        *,
        force_refresh: bool = False,
        include_meta: bool = False,
        include_icloud: bool = False,
    ) -> dict[str, Any]:
        async def _get_google_calendars() -> dict[str, Any]:
            if not force_refresh:
                cached = self.cache.get("calendar:list")
                if cached and cached["age_seconds"] <= self.ttl_seconds:
                    payload = cached["payload"]
                    cals = payload.get("calendars") or []
                    if all("color" in c and "accessRole" in c for c in cals):
                        return {
                            "calendars": (
                                cals
                                if include_meta
                                else [
                                    {"id": c["id"], "account": c["account"], "name": c["name"], "color": c.get("color")}
                                    for c in cals
                                ]
                            ),
                            "errors": dict(payload.get("errors") or {}),
                        }
            async def _fetch_gcal_list() -> dict[str, Any]:
                data = await gcal.list_calendars(
                    accounts=["work", "personal"],
                    client_id=cfg["google_client_id"],
                    client_secret=cfg["google_client_secret"],
                    include_meta=True,
                )
                if not data.get("errors"):
                    self.cache.set("calendar:list", data)
                return data

            data = await self._coalesce("calendar:list", _fetch_gcal_list)
            cals = data.get("calendars") or []
            return {
                "calendars": (
                    cals
                    if include_meta
                    else [
                        {"id": c["id"], "account": c["account"], "name": c["name"], "color": c.get("color")}
                        for c in cals
                    ]
                ),
                "errors": dict(data.get("errors") or {}),
            }

        if not include_icloud or not str(cfg.get("skykeep_bin") or "").strip():
            return await _get_google_calendars()

        google_res, (icloud_cals, ic_err) = await asyncio.gather(
            _get_google_calendars(),
            self._get_icloud_calendars(cfg, force_refresh=force_refresh),
        )
        errors = dict(google_res.get("errors") or {})
        if ic_err:
            errors["icloud"] = ic_err
        return {
            "calendars": list(google_res.get("calendars") or []) + icloud_cals,
            "errors": errors,
        }

    async def get_calendar(
        self,
        cfg: dict[str, Any],
        *,
        start_iso: str,
        end_iso: str,
        accounts: list[str] | None = None,
        force_refresh: bool = False,
        all_calendars: bool = False,
        include_icloud: bool = False,
    ) -> dict[str, Any]:
        accts = accounts or ["work", "personal"]
        if not include_icloud or not str(cfg.get("skykeep_bin") or "").strip():
            return await self._get_google_calendar(
                cfg,
                start_iso=start_iso,
                end_iso=end_iso,
                accounts=accts,
                force_refresh=force_refresh,
                all_calendars=all_calendars,
            )
        google_data, (ic_events, ic_source, ic_err) = await asyncio.gather(
            self._get_google_calendar(
                cfg,
                start_iso=start_iso,
                end_iso=end_iso,
                accounts=accts,
                force_refresh=force_refresh,
                all_calendars=all_calendars,
            ),
            self._get_icloud_events(
                cfg,
                start_iso=start_iso,
                end_iso=end_iso,
                force_refresh=force_refresh,
            ),
        )
        merged_events = list(google_data.get("events") or []) + ic_events
        merged_events.sort(key=lambda e: (str(e.get("start") or ""), str(e.get("summary") or "")))
        sources = dict(google_data.get("sources") or {})
        sources["icloud"] = ic_source
        errors = dict(google_data.get("errors") or {})
        if ic_err:
            errors["icloud"] = ic_err
        out = dict(google_data)
        out["events"] = merged_events
        out["sources"] = sources
        out["errors"] = errors
        return out

    async def _get_google_calendar(
        self,
        cfg: dict[str, Any],
        *,
        start_iso: str,
        end_iso: str,
        accounts: list[str] | None = None,
        force_refresh: bool = False,
        all_calendars: bool = False,
    ) -> dict[str, Any]:
        accts = accounts or ["work", "personal"]
        tz = ZoneInfo(cfg["timezone"])
        req_s = config.parse_iso(start_iso, default_tz=tz)
        req_e = config.parse_iso(end_iso, default_tz=tz)

        if all_calendars:
            range_key = f"calendar:all:range:{','.join(sorted(accts))}:{_range_cache_part(start_iso, req_s)}:{_range_cache_part(end_iso, req_e)}"
            cals_by_acct: dict[str, list[dict[str, Any]]] = {}
            if not force_refresh:
                default_all = self.cache.get("calendar:all:default")
                if default_all and default_all["age_seconds"] <= self.ttl_seconds:
                    meta = default_all["payload"]
                    win_s = config.parse_iso(meta.get("windowStart"), default_tz=tz)
                    win_e = config.parse_iso(meta.get("windowEnd"), default_tz=tz)
                    if req_s and req_e and win_s and win_e and req_s >= win_s and req_e <= win_e:
                        acct_set = set(accts)
                        filtered = [
                            ev for ev in (meta.get("events") or [])
                            if ev.get("account") in acct_set and _event_overlaps(ev, req_s, req_e, tz)
                        ]
                        return {
                            "events": filtered,
                            "sources": {k: v for k, v in (meta.get("sources") or {}).items() if k in acct_set},
                            "errors": {k: v for k, v in (meta.get("errors") or {}).items() if k in acct_set},
                            "fetchedAt": meta.get("fetchedAt"),
                            "cached": True,
                        }
                range_entry = self.cache.get(range_key)
                if range_entry and range_entry["age_seconds"] <= self.ttl_seconds:
                    data = dict(range_entry["payload"])
                    data["cached"] = True
                    return data
                cal_list_entry = self.cache.get("calendar:list")
                if cal_list_entry and cal_list_entry["age_seconds"] <= self.ttl_seconds:
                    for cal in cal_list_entry["payload"].get("calendars") or []:
                        acct_name = cal.get("account")
                        if acct_name:
                            cals_by_acct.setdefault(acct_name, []).append(cal)

            async def _fetch_all() -> dict[str, Any]:
                kwargs: dict[str, Any] = {"all_calendars": True}
                if cals_by_acct:
                    kwargs["calendars_by_account"] = cals_by_acct
                data = await gcal.list_events(
                    start_iso=start_iso,
                    end_iso=end_iso,
                    accounts=accts,
                    client_id=cfg["google_client_id"],
                    client_secret=cfg["google_client_secret"],
                    **kwargs,
                )
                if not data.get("errors"):
                    data_to_store = {
                        **data,
                        "windowStart": start_iso,
                        "windowEnd": end_iso,
                        "fetchedAt": data.get("fetchedAt") or datetime.now(timezone.utc).isoformat(),
                    }
                    self.cache.set(range_key, data_to_store)
                return data

            return await self._coalesce(range_key, _fetch_all)

        if not force_refresh:
            default_entry = self.cache.get("calendar:default")
            if default_entry and default_entry["age_seconds"] <= self.ttl_seconds:
                meta = default_entry["payload"]
                win_s = config.parse_iso(meta.get("windowStart"), default_tz=tz)
                win_e = config.parse_iso(meta.get("windowEnd"), default_tz=tz)
                if req_s and req_e and win_s and win_e and req_s >= win_s and req_e <= win_e:
                    acct_set = set(accts)
                    filtered = [
                        ev for ev in (meta.get("events") or [])
                        if ev.get("account") in acct_set and _event_overlaps(ev, req_s, req_e, tz)
                    ]
                    return {
                        "events": filtered,
                        "sources": {k: v for k, v in (meta.get("sources") or {}).items() if k in acct_set},
                        "errors": {k: v for k, v in (meta.get("errors") or {}).items() if k in acct_set},
                        "fetchedAt": meta.get("fetchedAt"),
                        "cached": True,
                    }

            range_key = f"calendar:range:{','.join(sorted(accts))}:{_range_cache_part(start_iso, req_s)}:{_range_cache_part(end_iso, req_e)}"
            range_entry = self.cache.get(range_key)
            if range_entry and range_entry["age_seconds"] <= self.ttl_seconds:
                data = dict(range_entry["payload"])
                data["cached"] = True
                return data
        else:
            range_key = f"calendar:range:{','.join(sorted(accts))}:{_range_cache_part(start_iso, req_s)}:{_range_cache_part(end_iso, req_e)}"

        async def _fetch_primary() -> dict[str, Any]:
            data = await gcal.list_events(
                start_iso=start_iso,
                end_iso=end_iso,
                accounts=accts,
                client_id=cfg["google_client_id"],
                client_secret=cfg["google_client_secret"],
            )
            # Store fetched snapshot if no hard errors or nothing cached yet
            if not data.get("errors"):
                data_to_store = {
                    **data,
                    "windowStart": start_iso,
                    "windowEnd": end_iso,
                    "fetchedAt": data.get("fetchedAt") or datetime.now(timezone.utc).isoformat(),
                }
                if set(accts) == {"work", "personal"}:
                    def_s, def_e = self._default_calendar_window(cfg["timezone"])
                    ds, de = config.parse_iso(def_s, default_tz=tz), config.parse_iso(def_e, default_tz=tz)
                    if req_s and req_e and ds and de and req_s <= ds and req_e >= de:
                        etag, changed = self.cache.set("calendar:default", data_to_store)
                        if changed and force_refresh:
                            self.broadcast("calendar", action="sync", etag=etag)
                    else:
                        self.cache.set(range_key, data_to_store)
                else:
                    self.cache.set(range_key, data_to_store)
            return data

        return await self._coalesce(range_key, _fetch_primary)

    async def refresh_default_calendar(self, cfg: dict[str, Any]) -> bool:
        start_iso, end_iso = self._default_calendar_window(cfg["timezone"])
        cals_by_acct: dict[str, list[dict[str, Any]]] = {}
        try:
            cal_list = await self.get_calendars(cfg, include_meta=True)
            for cal in cal_list.get("calendars") or []:
                acct_name = cal.get("account")
                if acct_name:
                    cals_by_acct.setdefault(acct_name, []).append(cal)
        except Exception:
            pass
        kwargs: dict[str, Any] = {"all_calendars": True}
        if cals_by_acct:
            kwargs["calendars_by_account"] = cals_by_acct
        data = await gcal.list_events(
            start_iso=start_iso,
            end_iso=end_iso,
            accounts=["work", "personal"],
            client_id=cfg["google_client_id"],
            client_secret=cfg["google_client_secret"],
            **kwargs,
        )
        if data.get("errors"):
            self._poll_errors["calendar"] = "; ".join(f"{k}: {v}" for k, v in data["errors"].items())
            return False
        self._poll_errors.pop("calendar", None)
        fetched_at = data.get("fetchedAt") or datetime.now(timezone.utc).isoformat()
        all_payload = {
            **data,
            "windowStart": start_iso,
            "windowEnd": end_iso,
            "fetchedAt": fetched_at,
        }
        primary_payload = {
            **all_payload,
            "events": [ev for ev in (data.get("events") or []) if ev.get("calendarId") == "primary"],
        }
        etag_all, changed_all = self.cache.set("calendar:all:default", all_payload)
        etag_pri, changed_pri = self.cache.set("calendar:default", primary_payload)
        changed = changed_all or changed_pri
        if changed:
            self.cache.delete_prefix("calendar:all:range:")
            self.cache.delete_prefix("calendar:range:")
            self.broadcast("calendar", action="sync", etag=etag_all if changed_all else etag_pri)
        return changed

    async def get_reminders(self, cfg: dict[str, Any], *, force_refresh: bool = False) -> dict[str, Any]:
        if not str(cfg.get("skykeep_bin") or "").strip():
            return {"lists": [], "items": [], "source": "eventkit", "configured": False}
        if not force_refresh:
            cached = self.cache.get("reminders:all")
            if cached and cached["age_seconds"] <= self.ttl_seconds:
                out = dict(cached["payload"])
                out["cached"] = True
                return out

        async def _fetch() -> dict[str, Any]:
            client = self._skykeep_client(cfg)
            try:
                data = await asyncio.to_thread(client.get_reminders)
            except SkyKeepError:
                stale = self.cache.get("reminders:all")
                if stale and not force_refresh:
                    out = dict(stale["payload"])
                    out["cached"] = True
                    out["stale"] = True
                    return out
                raise
            etag, changed = self.cache.set("reminders:all", data)
            if changed and force_refresh:
                self.broadcast("reminders", action="sync", etag=etag)
            return data

        return await (_fetch() if force_refresh else self._coalesce("reminders:all", _fetch))

    async def get_trello(
        self,
        cfg: dict[str, Any],
        *,
        board_id: str | None = None,
        force_refresh: bool = False,
    ) -> dict[str, Any]:
        if not force_refresh:
            cached = self.cache.get("trello:all")
            if cached and cached["age_seconds"] <= self.ttl_seconds:
                return self._filter_trello(cached["payload"], board_id=board_id, cached=True)
        async def _fetch() -> dict[str, Any]:
            client = TrelloClient(cfg["trello_api_key"], cfg["trello_token"])
            try:
                data = await client.get_cards()
            except TrelloError:
                stale = self.cache.get("trello:all")
                if stale and not force_refresh:
                    return self._filter_trello(stale["payload"], board_id=board_id, cached=True, stale=True)
                raise
            etag, changed = self.cache.set("trello:all", data)
            if changed and force_refresh:
                self.broadcast("trello", action="sync", etag=etag)
            return data
        raw = await (_fetch() if force_refresh else self._coalesce("trello:all", _fetch))
        return self._filter_trello(raw, board_id=board_id, cached=False) if "cached" not in raw else raw

    @staticmethod
    def _filter_trello(
        data: dict[str, Any],
        *,
        board_id: str | None,
        cached: bool,
        stale: bool = False,
    ) -> dict[str, Any]:
        if not board_id:
            out = dict(data)
        else:
            out = {
                **data,
                "boards": [b for b in (data.get("boards") or []) if b.get("id") == board_id],
                "cards": [c for c in (data.get("cards") or []) if c.get("boardId") == board_id],
            }
        if cached:
            out["cached"] = True
        if stale:
            out["stale"] = True
        return out

    async def poll_once(self) -> None:
        cfg = config.load_config()

        async def _poll_cal() -> None:
            try:
                await self.refresh_default_calendar(cfg)
            except Exception as exc:
                self._poll_errors["calendar"] = str(exc)

        async def _poll_trello() -> None:
            tr = TrelloClient(cfg["trello_api_key"], cfg["trello_token"])
            if not tr.configured:
                return
            try:
                data = await tr.get_cards()
                self._poll_errors.pop("trello", None)
                etag, changed = self.cache.set("trello:all", data)
                if changed:
                    self.broadcast("trello", action="sync", etag=etag)
            except Exception as exc:
                self._poll_errors["trello"] = str(exc)

        await asyncio.gather(_poll_cal(), _poll_trello())

        if cfg.get("mirror_enabled"):
            try:
                from server.mirror import reconcile_mirrors
                prefetched = None
                days_ahead = max(1, min(60, int(cfg.get("mirror_days", 14))))
                if days_ahead <= DEFAULT_CAL_FUTURE_DAYS and "calendar" not in self._poll_errors:
                    cached_cal = self.cache.get("calendar:default")
                    if cached_cal and cached_cal["age_seconds"] <= 15.0:
                        raw_payload = cached_cal["payload"]
                        prefetched = {
                            **raw_payload,
                            "events": [ev for ev in (raw_payload.get("events") or []) if ev.get("calendarId") == "primary"],
                        }
                res = await reconcile_mirrors(cfg, dry_run=False, prefetched_calendar=prefetched)
                if res.get("toCreate") or res.get("toUpdate") or res.get("toDelete"):
                    self.invalidate("calendar", action="mirror_synced")
            except Exception as exc:
                self._poll_errors["mirror"] = str(exc)

        if cfg.get("autoprep_enabled"):
            try:
                from server import autoprep
                if autoprep.should_trigger_scheduled_autoprep(cfg) and (
                    not self._autoprep_task or self._autoprep_task.done()
                ):
                    async def _run_ap() -> None:
                        try:
                            await autoprep.maybe_run_scheduled_autoprep(cfg, sync_hub=self)
                            self._poll_errors.pop("autoprep", None)
                        except asyncio.CancelledError:
                            raise
                        except Exception as exc:
                            self._poll_errors["autoprep"] = str(exc)

                    self._autoprep_task = asyncio.create_task(_run_ap(), name="lumetto-autoprep")
            except Exception as exc:
                self._poll_errors["autoprep"] = str(exc)

        if cfg.get("granola_sync_enabled"):
            try:
                from server import granola_sync
                if granola_sync.should_trigger_scheduled_granola_sync(cfg) and (
                    not self._granola_task or self._granola_task.done()
                ):
                    async def _run_gr() -> None:
                        try:
                            await granola_sync.maybe_run_scheduled_granola_sync(cfg, sync_hub=self)
                            self._poll_errors.pop("granola", None)
                        except asyncio.CancelledError:
                            raise
                        except Exception as exc:
                            self._poll_errors["granola"] = str(exc)

                    self._granola_task = asyncio.create_task(_run_gr(), name="lumetto-granola-sync")
            except Exception as exc:
                self._poll_errors["granola"] = str(exc)

        self.cache.prune_prefix("calendar:range:", 3600.0)
        self.cache.prune_prefix("calendar:all:range:", 3600.0)
        self._last_poll_at = time.time()

    async def _poller_loop(self) -> None:
        await asyncio.sleep(3)
        while True:
            try:
                await self.poll_once()
            except asyncio.CancelledError:
                raise
            except Exception:
                pass
            cfg = config.load_config()
            interval = max(30, int(cfg.get("poll_interval_seconds", 90)))
            await asyncio.sleep(interval)

    def start_poller(self) -> None:
        if os.environ.get("LUMETTO_DISABLE_POLLER") == "1":
            return
        if self._poller_task and not self._poller_task.done():
            return
        self._poller_task = asyncio.create_task(self._poller_loop(), name="lumetto-sync-poller")

    async def stop_poller(self) -> None:
        self.signal_shutdown()
        if self._autoprep_task and not self._autoprep_task.done():
            self._autoprep_task.cancel()
            try:
                await self._autoprep_task
            except asyncio.CancelledError:
                pass
            self._autoprep_task = None
        if self._granola_task and not self._granola_task.done():
            self._granola_task.cancel()
            try:
                await self._granola_task
            except asyncio.CancelledError:
                pass
            self._granola_task = None
        if not self._poller_task:
            return
        self._poller_task.cancel()
        try:
            await self._poller_task
        except asyncio.CancelledError:
            pass
        self._poller_task = None

    def status(self, *, include_entries: bool = True) -> dict[str, Any]:
        cfg = config.load_config()
        return {
            "pollerRunning": bool(self._poller_task and not self._poller_task.done()),
            "pollIntervalSeconds": int(cfg.get("poll_interval_seconds", 90)),
            "lastPollAt": (
                datetime.fromtimestamp(self._last_poll_at, tz=timezone.utc).isoformat()
                if self._last_poll_at
                else None
            ),
            "sseClients": len(self._subscribers),
            "cache": self.cache.stats(include_entries=include_entries),
            "errors": dict(self._poll_errors),
        }


sync_hub = SyncHub()
