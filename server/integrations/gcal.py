from __future__ import annotations

import asyncio
import re
import secrets
import time
from datetime import date, datetime, timedelta, timezone
from typing import Any
from urllib.parse import quote, urlencode, urlparse
from zoneinfo import ZoneInfo

import httpx

from server.config import (
    ACCOUNT_META,
    _json_lock,
    delete_google_token,
    load_google_tokens,
    save_google_token,
)
from server.http_client import get_http_client

GOOGLE_AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth"
GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token"
GOOGLE_USERINFO_URL = "https://www.googleapis.com/oauth2/v2/userinfo"
GOOGLE_CAL_BASE = "https://www.googleapis.com/calendar/v3"
CALENDAR_SCOPE = "https://www.googleapis.com/auth/calendar"
PROFILE_SCOPE = "https://www.googleapis.com/auth/userinfo.profile"

_AVATAR_TTL = 86400.0
_AVATAR_MAX_BYTES = 512 * 1024
_avatar_cache: dict[str, tuple[float, bytes, str]] = {}
_ALLOWED_AVATAR_HOSTS = ("googleusercontent.com", "googleapis.com", "google.com")
_GOOGLE_RECURRENCE_SUFFIX_RE = re.compile(r"_\d{8}(?:T\d{6}Z)?$")


def invalidate_avatar_cache(account: str | None = None) -> None:
    if account:
        _avatar_cache.pop(account, None)
    else:
        _avatar_cache.clear()


def has_profile_scope(account: str) -> bool:
    tok = load_google_tokens().get(account) or {}
    has_token = bool(tok.get("refresh_token") or tok.get("access_token"))
    scope_str = str(tok.get("scope") or "").lower()
    return has_token and ("userinfo.profile" in scope_str or "profile" in scope_str.split())


def _is_allowed_avatar_url(raw_url: str) -> bool:
    try:
        parsed = urlparse(raw_url)
    except ValueError:
        return False
    if parsed.scheme != "https":
        return False
    host = (parsed.hostname or "").lower()
    return any(host == dom or host.endswith("." + dom) for dom in _ALLOWED_AVATAR_HOSTS)


async def fetch_profile_avatar(account: str, cfg: dict[str, Any]) -> tuple[bytes, str] | None:
    if account not in ACCOUNT_META:
        return None
    now = time.time()
    cached = _avatar_cache.get(account)
    if cached and (now - cached[0]) < _AVATAR_TTL:
        return cached[1], cached[2]
    try:
        access = await _get_access_token(
            account,
            str(cfg.get("google_client_id") or ""),
            str(cfg.get("google_client_secret") or ""),
        )
    except GoogleCalendarError:
        return None
    client = get_http_client()
    try:
        ui_resp = await client.get(
            GOOGLE_USERINFO_URL,
            headers={"Authorization": f"Bearer {access}"},
            timeout=10.0,
        )
        if ui_resp.status_code >= 400:
            return None
        picture_url = str((ui_resp.json() or {}).get("picture") or "").strip()
    except (httpx.HTTPError, ValueError):
        return None
    if not picture_url or not _is_allowed_avatar_url(picture_url):
        return None
    try:
        img_resp = await client.get(picture_url, timeout=10.0)
        if img_resp.status_code != 200:
            return None
        ctype = str(img_resp.headers.get("content-type") or "").split(";", 1)[0].strip().lower()
        if not ctype.startswith("image/"):
            return None
        body = img_resp.content
        if not body or len(body) > _AVATAR_MAX_BYTES:
            return None
    except httpx.HTTPError:
        return None
    _avatar_cache[account] = (now, body, ctype)
    return body, ctype

# In-memory CSRF state store: state -> {account, created_at, redirect_uri}
_pending_states: dict[str, dict[str, Any]] = {}

HEX_COLOR_RE = re.compile(r"^#[0-9a-f]{6}$")
_EVENT_COLORS_TTL = 86400.0
_event_colors_cache: tuple[float, dict[str, str]] | None = None


def invalidate_colors_cache() -> None:
    global _event_colors_cache
    _event_colors_cache = None


def _normalize_hex_color(raw: Any) -> str | None:
    if not isinstance(raw, str):
        return None
    s = raw.strip().lower()
    return s if HEX_COLOR_RE.match(s) else None


async def _get_event_colors(access: str) -> dict[str, str]:
    global _event_colors_cache
    now = time.time()
    if _event_colors_cache and (now - _event_colors_cache[0]) < _EVENT_COLORS_TTL:
        return _event_colors_cache[1]
    try:
        client = get_http_client()
        resp = await client.get(
            f"{GOOGLE_CAL_BASE}/colors",
            headers={"Authorization": f"Bearer {access}"},
        )
        if resp.status_code >= 400:
            return {}
        data = resp.json()
    except (httpx.HTTPError, ValueError):
        return {}
    raw_event = data.get("event") or {}
    parsed: dict[str, str] = {}
    if isinstance(raw_event, dict):
        for cid, entry in raw_event.items():
            if isinstance(entry, dict):
                hex_val = _normalize_hex_color(entry.get("background"))
                if hex_val:
                    parsed[str(cid)] = hex_val
    _event_colors_cache = (now, parsed)
    return parsed


class GoogleCalendarError(RuntimeError):
    def __init__(self, message: str, status_code: int = 502) -> None:
        super().__init__(message)
        self.status_code = status_code


def _prune_states() -> None:
    cutoff = time.time() - 900
    expired = [k for k, v in _pending_states.items() if v.get("created_at", 0) < cutoff]
    for k in expired:
        _pending_states.pop(k, None)


def build_auth_url(account: str, client_id: str, redirect_uri: str) -> str:
    if account not in ACCOUNT_META:
        raise GoogleCalendarError(f"Unknown account '{account}'. Use 'personal' or 'work'.", status_code=400)
    if not client_id:
        raise GoogleCalendarError("Google OAuth Client ID is not configured.", status_code=400)
    _prune_states()
    if len(_pending_states) >= 64:
        oldest = sorted(_pending_states.items(), key=lambda kv: kv[1].get("created_at", 0))
        for old_key, _ in oldest[: len(_pending_states) - 63]:
            _pending_states.pop(old_key, None)
    state = secrets.token_urlsafe(24)
    _pending_states[state] = {
        "account": account,
        "redirect_uri": redirect_uri,
        "created_at": time.time(),
    }
    params = {
        "client_id": client_id,
        "redirect_uri": redirect_uri,
        "response_type": "code",
        "scope": f"{CALENDAR_SCOPE} {PROFILE_SCOPE}",
        "access_type": "offline",
        "prompt": "consent",
        "state": state,
        "login_hint": ACCOUNT_META[account]["email"],
    }
    return f"{GOOGLE_AUTH_URL}?{urlencode(params)}"


async def exchange_code(
    *,
    code: str,
    state: str,
    client_id: str,
    client_secret: str,
) -> str:
    _prune_states()
    entry = _pending_states.pop(state, None)
    if not entry:
        raise GoogleCalendarError("OAuth state is invalid or expired. Please try connecting again.", status_code=400)
    account = entry["account"]
    redirect_uri = entry["redirect_uri"]
    if not client_id or not client_secret:
        raise GoogleCalendarError("Google OAuth Client ID and Secret are required.", status_code=400)
    try:
        client = get_http_client()
        resp = await client.post(
            GOOGLE_TOKEN_URL,
            data={
                "code": code,
                "client_id": client_id,
                "client_secret": client_secret,
                "redirect_uri": redirect_uri,
                "grant_type": "authorization_code",
            },
        )
    except httpx.HTTPError as exc:
        raise GoogleCalendarError(f"Could not contact Google token endpoint: {exc}") from exc

    if resp.status_code >= 400:
        raise GoogleCalendarError(f"Google OAuth exchange failed: {resp.text[:240]}", status_code=400)
    data = resp.json()
    expires_at = time.time() + int(data.get("expires_in", 3600)) - 60
    existing = load_google_tokens().get(account, {})
    save_google_token(
        account,
        {
            "access_token": data["access_token"],
            "refresh_token": data.get("refresh_token") or existing.get("refresh_token", ""),
            "expires_at": expires_at,
            "scope": data.get("scope", CALENDAR_SCOPE),
            "email": ACCOUNT_META[account]["email"],
            "connected_at": datetime.now(timezone.utc).isoformat(),
        },
    )
    return account


def disconnect_account(account: str) -> None:
    if account not in ACCOUNT_META:
        raise GoogleCalendarError(f"Unknown account '{account}'.", status_code=400)
    delete_google_token(account)


def account_status(client_id: str, client_secret: str) -> dict[str, dict[str, Any]]:
    tokens = load_google_tokens()
    configured = bool(client_id and client_secret)
    out: dict[str, dict[str, Any]] = {}
    for acct, meta in ACCOUNT_META.items():
        tok = tokens.get(acct) or {}
        has_token = bool(tok.get("refresh_token") or tok.get("access_token"))
        out[acct] = {
            "account": acct,
            "label": meta["label"],
            "email": meta["email"],
            "oauthConfigured": configured,
            "connected": has_token,
            "mode": "oauth" if has_token else "disconnected",
            "connectedAt": tok.get("connected_at"),
        }
    return out


_token_locks: dict[str, asyncio.Lock] = {}


async def _get_access_token(account: str, client_id: str, client_secret: str) -> str:
    tok = load_google_tokens().get(account)
    if not tok:
        raise GoogleCalendarError(f"Google account '{account}' is not connected.", status_code=401)
    if tok.get("access_token") and float(tok.get("expires_at", 0)) > time.time():
        return str(tok["access_token"])
    lock = _token_locks.setdefault(account, asyncio.Lock())
    async with lock:
        tok = load_google_tokens().get(account)
        if not tok:
            raise GoogleCalendarError(f"Google account '{account}' is not connected.", status_code=401)
        if tok.get("access_token") and float(tok.get("expires_at", 0)) > time.time():
            return str(tok["access_token"])
        refresh = tok.get("refresh_token")
        if not refresh:
            raise GoogleCalendarError(f"Google account '{account}' token expired without a refresh token. Reconnect OAuth.", status_code=401)
        try:
            client = get_http_client()
            resp = await client.post(
                GOOGLE_TOKEN_URL,
                data={
                    "client_id": client_id,
                    "client_secret": client_secret,
                    "refresh_token": refresh,
                    "grant_type": "refresh_token",
                },
            )
        except httpx.HTTPError as exc:
            raise GoogleCalendarError(f"Could not refresh Google token for {account} ({type(exc).__name__}).", status_code=502) from exc
        if resp.status_code >= 400:
            raise GoogleCalendarError(f"Failed to refresh Google token for {account}: {resp.text[:200]}", status_code=401)
        data = resp.json()
        new_access = data["access_token"]
        new_expires = time.time() + int(data.get("expires_in", 3600)) - 60
        with _json_lock:
            current = load_google_tokens()
            if account not in current:
                raise GoogleCalendarError(f"Google account '{account}' was disconnected.", status_code=401)
            stored = dict(current[account])
            stored["access_token"] = new_access
            stored["expires_at"] = new_expires
            save_google_token(account, stored)
        return str(new_access)


def _extract_conference_url(ev: dict[str, Any]) -> str:
    conf = ev.get("conferenceData")
    if isinstance(conf, dict):
        for entry in conf.get("entryPoints") or []:
            if not isinstance(entry, dict):
                continue
            if entry.get("entryPointType") != "video":
                continue
            uri = str(entry.get("uri") or "").strip()
            if uri.startswith(("https://", "http://")):
                return uri
    hangout = str(ev.get("hangoutLink") or "").strip()
    if hangout.startswith(("https://", "http://")):
        return hangout
    return ""


def _normalize_google_event(
    ev: dict[str, Any],
    account: str,
    calendar_id: str = "primary",
    *,
    calendar_name: str | None = None,
    read_only: bool = False,
    event_color: str | None = None,
) -> dict[str, Any]:
    start_obj = ev.get("start") or {}
    end_obj = ev.get("end") or {}
    event_type = ev.get("eventType") or "default"
    ooo_props = ev.get("outOfOfficeProperties") or None
    all_day = "date" in start_obj and "dateTime" not in start_obj
    start_val = start_obj.get("dateTime") or start_obj.get("date") or ""
    end_val = end_obj.get("dateTime") or end_obj.get("date") or start_val
    if event_type == "outOfOffice" and not all_day and start_val and end_val:
        try:
            sdt = _parse_iso(start_val)
            edt = _parse_iso(end_val)
            if (edt - sdt) >= timedelta(hours=23) and sdt.hour == 0 and sdt.minute == 0 and edt.hour == 0 and edt.minute == 0:
                all_day = True
        except ValueError:
            pass
    ext_priv = (ev.get("extendedProperties") or {}).get("private") or {}
    raw_organizer = ev.get("organizer")
    organizer: dict[str, str] | None = None
    if isinstance(raw_organizer, dict):
        org_name = str(raw_organizer.get("displayName") or "")
        org_email = str(raw_organizer.get("email") or "")
        if org_name or org_email:
            organizer = {"name": org_name, "email": org_email}
    attendees: list[dict[str, Any]] = []
    my_response: str | None = None
    for att in ev.get("attendees") or []:
        if not isinstance(att, dict):
            continue
        is_self = bool(att.get("self", False))
        status = str(att.get("responseStatus") or "needsAction")
        if is_self and my_response is None:
            my_response = status
        attendees.append(
            {
                "name": str(att.get("displayName") or ""),
                "email": str(att.get("email") or ""),
                "responseStatus": status,
                "self": is_self,
            }
        )
    out: dict[str, Any] = {
        "id": ev.get("id", ""),
        "account": account,
        "calendarId": calendar_id,
        "calendarName": calendar_name or ACCOUNT_META[account]["label"],
        "summary": ev.get("summary") or ("Out of Office" if event_type == "outOfOffice" else "(no title)"),
        "location": ev.get("location") or "",
        "description": ev.get("description") or "",
        "start": start_val,
        "end": end_val,
        "allDay": all_day,
        "eventType": event_type,
        "outOfOfficeProperties": ooo_props,
        "transparency": ev.get("transparency") or "opaque",
        "visibility": ev.get("visibility") or "default",
        "isLumettoMirror": ext_priv.get("lumettoMirror") == "1",
        "htmlLink": ev.get("htmlLink") or "",
        "myResponse": my_response,
        "organizer": organizer,
        "attendees": attendees,
        "recurringEventId": ev.get("recurringEventId") or None,
        "source": "google-oauth",
        "readOnly": bool(read_only),
    }
    norm_color = _normalize_hex_color(event_color)
    if norm_color:
        out["color"] = norm_color
    conf_url = _extract_conference_url(ev)
    if conf_url:
        out["conferenceUrl"] = conf_url
    return out


async def _fetch_account_calendars(account: str, access: str) -> list[dict[str, Any]]:
    client = get_http_client()
    calendars: list[dict[str, Any]] = []
    page_token: str | None = None
    for _ in range(10):
        params: dict[str, Any] = {"maxResults": 250}
        if page_token:
            params["pageToken"] = page_token
        try:
            resp = await client.get(
                f"{GOOGLE_CAL_BASE}/users/me/calendarList",
                headers={"Authorization": f"Bearer {access}"},
                params=params,
            )
        except httpx.HTTPError as exc:
            raise GoogleCalendarError(f"Could not reach Google Calendar ({type(exc).__name__}).", status_code=502) from exc
        if resp.status_code >= 400:
            raise GoogleCalendarError(f"Google CalendarList API {resp.status_code}: {resp.text[:160]}")
        data = resp.json()
        for item in data.get("items") or []:
            if item.get("deleted"):
                continue
            raw_id = str(item.get("id") or "").strip()
            if not raw_id:
                continue
            is_primary = bool(item.get("primary"))
            cal_id = "primary" if is_primary else raw_id
            name = str(
                item.get("summaryOverride")
                or item.get("summary")
                or (ACCOUNT_META[account]["label"] if is_primary else raw_id)
            ).strip()
            access_role = str(item.get("accessRole") or ("owner" if is_primary else ""))
            read_only = access_role not in ("owner", "writer")
            calendars.append(
                {
                    "id": cal_id,
                    "account": account,
                    "name": name,
                    "color": _normalize_hex_color(item.get("backgroundColor")),
                    "readOnly": read_only,
                    "primary": is_primary,
                    "accessRole": access_role,
                }
            )
        page_token = data.get("nextPageToken")
        if not page_token:
            break
    calendars.sort(key=lambda c: (0 if c["primary"] else 1, c["name"].lower(), c["id"]))
    return calendars


async def list_calendars(
    *,
    accounts: list[str],
    client_id: str,
    client_secret: str,
    include_meta: bool = False,
) -> dict[str, Any]:
    tokens = load_google_tokens()
    valid_accounts = [acct for acct in accounts if acct in ACCOUNT_META]

    async def _load_one(acct: str) -> tuple[str, list[dict[str, Any]], str | None]:
        if acct not in tokens or not client_id or not client_secret:
            return acct, [], f"Google account '{acct}' is not connected."
        try:
            access = await _get_access_token(acct, client_id, client_secret)
            cals = await _fetch_account_calendars(acct, access)
            return acct, cals, None
        except GoogleCalendarError as exc:
            return acct, [], str(exc)

    results = await asyncio.gather(*(_load_one(a) for a in valid_accounts))
    calendars: list[dict[str, Any]] = []
    errors: dict[str, str] = {}
    for acct, cals, err in results:
        if err:
            errors[acct] = err
        for cal in cals:
            if include_meta:
                calendars.append(cal)
            else:
                calendars.append(
                    {
                        "id": cal["id"],
                        "account": cal["account"],
                        "name": cal["name"],
                        "color": cal.get("color"),
                    }
                )
    return {"calendars": calendars, "errors": errors}


def _foreground_for_hex(hex_color: str) -> str:
    h = hex_color.lstrip("#")
    r = int(h[0:2], 16)
    g = int(h[2:4], 16)
    b = int(h[4:6], 16)
    luminance = 0.299 * r + 0.587 * g + 0.114 * b
    return "#000000" if luminance > 155 else "#ffffff"


def _normalize_calendar_list_entry(item: dict[str, Any], account: str) -> dict[str, Any]:
    raw_id = str(item.get("id") or "").strip()
    is_primary = bool(item.get("primary"))
    cal_id = "primary" if is_primary else raw_id
    name = str(
        item.get("summaryOverride")
        or item.get("summary")
        or (ACCOUNT_META[account]["label"] if is_primary else raw_id)
    ).strip()
    access_role = str(item.get("accessRole") or ("owner" if is_primary else ""))
    return {
        "id": cal_id,
        "account": account,
        "name": name,
        "color": _normalize_hex_color(item.get("backgroundColor")),
        "readOnly": access_role not in ("owner", "writer"),
        "primary": is_primary,
        "accessRole": access_role,
    }


async def create_calendar(
    *,
    account: str,
    summary: str,
    description: str | None = None,
    color: str | None = None,
    tz_name: str = "UTC",
    client_id: str,
    client_secret: str,
) -> dict[str, Any]:
    if account not in ACCOUNT_META:
        raise GoogleCalendarError(f"Unknown account '{account}'. Use 'personal' or 'work'.", status_code=400)
    clean_name = summary.strip()
    if not clean_name:
        raise GoogleCalendarError("Calendar name cannot be empty.", status_code=400)
    access = await _get_access_token(account, client_id, client_secret)
    client = get_http_client()
    body: dict[str, Any] = {"summary": clean_name, "timeZone": tz_name or "UTC"}
    if description and description.strip():
        body["description"] = description.strip()
    try:
        resp = await client.post(
            f"{GOOGLE_CAL_BASE}/calendars",
            headers={"Authorization": f"Bearer {access}"},
            json=body,
        )
    except httpx.HTTPError as exc:
        raise GoogleCalendarError(f"Could not reach Google Calendar ({type(exc).__name__}).", status_code=502) from exc
    if resp.status_code >= 400:
        raise GoogleCalendarError(f"Google Calendar create failed ({resp.status_code}): {resp.text[:200]}", status_code=resp.status_code if 400 <= resp.status_code < 500 else 502)
    created = resp.json()
    cal_id = str(created.get("id") or "").strip()
    norm_color = _normalize_hex_color(color)
    if cal_id and norm_color:
        try:
            color_resp = await client.patch(
                f"{GOOGLE_CAL_BASE}/users/me/calendarList/{quote(cal_id, safe='')}",
                headers={"Authorization": f"Bearer {access}"},
                params={"colorRgbFormat": "true"},
                json={"backgroundColor": norm_color, "foregroundColor": _foreground_for_hex(norm_color)},
            )
            if color_resp.status_code < 400:
                return _normalize_calendar_list_entry(color_resp.json(), account)
        except httpx.HTTPError:
            pass
    return {
        "id": cal_id,
        "account": account,
        "name": str(created.get("summary") or clean_name).strip(),
        "color": norm_color,
        "readOnly": False,
        "primary": False,
        "accessRole": "owner",
    }


async def subscribe_calendar(
    *,
    account: str,
    calendar_id: str,
    summary: str | None = None,
    color: str | None = None,
    client_id: str,
    client_secret: str,
) -> dict[str, Any]:
    if account not in ACCOUNT_META:
        raise GoogleCalendarError(f"Unknown account '{account}'. Use 'personal' or 'work'.", status_code=400)
    clean_id = calendar_id.strip()
    if not clean_id:
        raise GoogleCalendarError("Calendar ID or email is required.", status_code=400)
    access = await _get_access_token(account, client_id, client_secret)
    client = get_http_client()
    body: dict[str, Any] = {"id": clean_id}
    if summary and summary.strip():
        body["summaryOverride"] = summary.strip()
    norm_color = _normalize_hex_color(color)
    params: dict[str, str] = {}
    if norm_color:
        body["backgroundColor"] = norm_color
        body["foregroundColor"] = _foreground_for_hex(norm_color)
        params["colorRgbFormat"] = "true"
    try:
        resp = await client.post(
            f"{GOOGLE_CAL_BASE}/users/me/calendarList",
            headers={"Authorization": f"Bearer {access}"},
            params=params or None,
            json=body,
        )
    except httpx.HTTPError as exc:
        raise GoogleCalendarError(f"Could not reach Google Calendar ({type(exc).__name__}).", status_code=502) from exc
    if resp.status_code >= 400:
        raise GoogleCalendarError(
            f"Google Calendar subscribe failed ({resp.status_code}): {resp.text[:200]}",
            status_code=resp.status_code if 400 <= resp.status_code < 500 else 502,
        )
    return _normalize_calendar_list_entry(resp.json(), account)


async def update_calendar(
    *,
    account: str,
    calendar_id: str,
    summary: str | None = None,
    color: str | None = None,
    client_id: str,
    client_secret: str,
) -> dict[str, Any]:
    if account not in ACCOUNT_META:
        raise GoogleCalendarError(f"Unknown account '{account}'. Use 'personal' or 'work'.", status_code=400)
    clean_id = calendar_id.strip()
    if not clean_id:
        raise GoogleCalendarError("Calendar ID is required.", status_code=400)
    access = await _get_access_token(account, client_id, client_secret)
    client = get_http_client()
    encoded_id = quote(clean_id, safe="")
    try:
        get_resp = await client.get(
            f"{GOOGLE_CAL_BASE}/users/me/calendarList/{encoded_id}",
            headers={"Authorization": f"Bearer {access}"},
        )
    except httpx.HTTPError as exc:
        raise GoogleCalendarError(f"Could not reach Google Calendar ({type(exc).__name__}).", status_code=502) from exc
    if get_resp.status_code >= 400:
        raise GoogleCalendarError(
            f"Google Calendar lookup failed ({get_resp.status_code}): {get_resp.text[:200]}",
            status_code=get_resp.status_code if 400 <= get_resp.status_code < 500 else 502,
        )
    current = get_resp.json()
    access_role = str(current.get("accessRole") or "")
    is_primary = bool(current.get("primary"))

    list_patch: dict[str, Any] = {}
    if summary is not None:
        clean_name = summary.strip()
        if not clean_name:
            raise GoogleCalendarError("Calendar name cannot be empty.", status_code=400)
        if access_role == "owner" or is_primary:
            try:
                cal_resp = await client.patch(
                    f"{GOOGLE_CAL_BASE}/calendars/{encoded_id}",
                    headers={"Authorization": f"Bearer {access}"},
                    json={"summary": clean_name},
                )
            except httpx.HTTPError as exc:
                raise GoogleCalendarError(f"Could not reach Google Calendar ({type(exc).__name__}).", status_code=502) from exc
            if cal_resp.status_code >= 400:
                raise GoogleCalendarError(
                    f"Google Calendar rename failed ({cal_resp.status_code}): {cal_resp.text[:200]}",
                    status_code=cal_resp.status_code if 400 <= cal_resp.status_code < 500 else 502,
                )
            list_patch["summaryOverride"] = ""
        else:
            list_patch["summaryOverride"] = clean_name

    params: dict[str, str] = {}
    norm_color = _normalize_hex_color(color)
    if norm_color:
        list_patch["backgroundColor"] = norm_color
        list_patch["foregroundColor"] = _foreground_for_hex(norm_color)
        params["colorRgbFormat"] = "true"

    if list_patch:
        try:
            patch_resp = await client.patch(
                f"{GOOGLE_CAL_BASE}/users/me/calendarList/{encoded_id}",
                headers={"Authorization": f"Bearer {access}"},
                params=params or None,
                json=list_patch,
            )
        except httpx.HTTPError as exc:
            raise GoogleCalendarError(f"Could not reach Google Calendar ({type(exc).__name__}).", status_code=502) from exc
        if patch_resp.status_code >= 400:
            raise GoogleCalendarError(
                f"Google Calendar update failed ({patch_resp.status_code}): {patch_resp.text[:200]}",
                status_code=patch_resp.status_code if 400 <= patch_resp.status_code < 500 else 502,
            )
        return _normalize_calendar_list_entry(patch_resp.json(), account)
    return _normalize_calendar_list_entry(current, account)


async def delete_calendar(
    *,
    account: str,
    calendar_id: str,
    permanent: bool = False,
    client_id: str,
    client_secret: str,
) -> dict[str, Any]:
    if account not in ACCOUNT_META:
        raise GoogleCalendarError(f"Unknown account '{account}'. Use 'personal' or 'work'.", status_code=400)
    clean_id = calendar_id.strip()
    if not clean_id or clean_id == "primary":
        raise GoogleCalendarError("The primary Google calendar cannot be deleted.", status_code=400)
    access = await _get_access_token(account, client_id, client_secret)
    client = get_http_client()
    encoded_id = quote(clean_id, safe="")
    try:
        get_resp = await client.get(
            f"{GOOGLE_CAL_BASE}/users/me/calendarList/{encoded_id}",
            headers={"Authorization": f"Bearer {access}"},
        )
    except httpx.HTTPError as exc:
        raise GoogleCalendarError(f"Could not reach Google Calendar ({type(exc).__name__}).", status_code=502) from exc
    if get_resp.status_code >= 400:
        raise GoogleCalendarError(
            f"Google Calendar lookup failed ({get_resp.status_code}): {get_resp.text[:200]}",
            status_code=get_resp.status_code if 400 <= get_resp.status_code < 500 else 502,
        )
    current = get_resp.json()
    if current.get("primary"):
        raise GoogleCalendarError("The primary Google calendar cannot be deleted.", status_code=400)
    access_role = str(current.get("accessRole") or "")
    if permanent and access_role != "owner":
        raise GoogleCalendarError("Only the owner can permanently delete this Google calendar. Unsubscribe instead.", status_code=403)

    target = f"{GOOGLE_CAL_BASE}/calendars/{encoded_id}" if permanent else f"{GOOGLE_CAL_BASE}/users/me/calendarList/{encoded_id}"
    try:
        del_resp = await client.delete(target, headers={"Authorization": f"Bearer {access}"})
    except httpx.HTTPError as exc:
        raise GoogleCalendarError(f"Could not reach Google Calendar ({type(exc).__name__}).", status_code=502) from exc
    if del_resp.status_code >= 400:
        raise GoogleCalendarError(
            f"Google Calendar delete failed ({del_resp.status_code}): {del_resp.text[:200]}",
            status_code=del_resp.status_code if 400 <= del_resp.status_code < 500 else 502,
        )
    return {"deleted": True, "permanent": bool(permanent), "id": clean_id, "account": account}


async def _fetch_calendar_events(
    account: str,
    access: str,
    calendar_id: str,
    start_dt: datetime,
    end_dt: datetime,
    *,
    calendar_name: str | None = None,
    read_only: bool = False,
    query: str | None = None,
    max_pages: int = 10,
) -> list[dict[str, Any]]:
    raw_items: list[dict[str, Any]] = []
    page_token: str | None = None
    client = get_http_client()
    encoded_cal = quote(calendar_id, safe="")
    clean_query = (query or "").strip()
    for _ in range(max(1, int(max_pages))):
        params: dict[str, Any] = {
            "timeMin": start_dt.isoformat(),
            "timeMax": end_dt.isoformat(),
            "singleEvents": "true",
            "orderBy": "startTime",
            "maxResults": 50 if clean_query else 250,
        }
        if clean_query:
            params["q"] = clean_query
        if page_token:
            params["pageToken"] = page_token
        try:
            resp = await client.get(
                f"{GOOGLE_CAL_BASE}/calendars/{encoded_cal}/events",
                headers={"Authorization": f"Bearer {access}"},
                params=params,
            )
        except httpx.HTTPError as exc:
            raise GoogleCalendarError(f"Could not reach Google Calendar ({type(exc).__name__}).", status_code=502) from exc
        if resp.status_code >= 400:
            raise GoogleCalendarError(f"Google Calendar API {resp.status_code}: {resp.text[:160]}")
        data = resp.json()
        for item in data.get("items") or []:
            if item.get("status") == "cancelled":
                continue
            raw_items.append(item)
        page_token = data.get("nextPageToken")
        if not page_token:
            break
    event_colors: dict[str, str] = {}
    if any(item.get("colorId") for item in raw_items):
        event_colors = await _get_event_colors(access)
    acct_events: list[dict[str, Any]] = []
    for item in raw_items:
        cid = item.get("colorId")
        ev_color = event_colors.get(str(cid)) if cid else None
        acct_events.append(
            _normalize_google_event(
                item,
                account,
                calendar_id,
                calendar_name=calendar_name,
                read_only=read_only,
                event_color=ev_color,
            )
        )
    return acct_events


async def list_events(
    *,
    start_iso: str,
    end_iso: str,
    accounts: list[str],
    client_id: str,
    client_secret: str,
    ical_bridge_url: str = "",
    all_calendars: bool = False,
    calendars_by_account: dict[str, list[dict[str, Any]]] | None = None,
) -> dict[str, Any]:
    start_dt = _parse_iso(start_iso)
    end_dt = _parse_iso(end_iso)
    tokens = load_google_tokens()
    events: list[dict[str, Any]] = []
    errors: dict[str, str] = {}
    sources: dict[str, str] = {}

    valid_accounts = [acct for acct in accounts if acct in ACCOUNT_META]

    async def _load_one(acct: str) -> tuple[str, list[dict[str, Any]], str, str | None]:
        if acct not in tokens or not client_id or not client_secret:
            return acct, [], "disconnected", None
        try:
            access = await _get_access_token(acct, client_id, client_secret)
            if not all_calendars:
                acct_events = await _fetch_calendar_events(
                    acct, access, "primary", start_dt, end_dt
                )
                return acct, acct_events, "google-oauth", None

            cals = list((calendars_by_account or {}).get(acct) or [])
            if not cals:
                cals = await _fetch_account_calendars(acct, access)
            if not cals:
                cals = [
                    {
                        "id": "primary",
                        "account": acct,
                        "name": ACCOUNT_META[acct]["label"],
                        "readOnly": False,
                        "primary": True,
                    }
                ]
            cals.sort(
                key=lambda c: (
                    0 if c.get("primary") or c.get("id") == "primary" else 1,
                    str(c.get("name") or "").lower(),
                    str(c.get("id") or ""),
                )
            )
            cal_results = await asyncio.gather(
                *(
                    _fetch_calendar_events(
                        acct,
                        access,
                        str(cal["id"]),
                        start_dt,
                        end_dt,
                        calendar_name=str(cal.get("name") or ACCOUNT_META[acct]["label"]),
                        read_only=bool(cal.get("readOnly", False)),
                    )
                    for cal in cals
                ),
                return_exceptions=True,
            )
            acct_events = []
            seen_ids: set[str] = set()
            for cal, res in zip(cals, cal_results):
                is_primary = bool(cal.get("primary") or cal.get("id") == "primary")
                if isinstance(res, Exception):
                    if is_primary:
                        if isinstance(res, GoogleCalendarError):
                            raise res
                        raise GoogleCalendarError(str(res)) from res
                    continue
                for ev in res:
                    ev_id = str(ev.get("id") or "")
                    if ev_id:
                        if ev_id in seen_ids:
                            continue
                        seen_ids.add(ev_id)
                    acct_events.append(ev)
            return acct, acct_events, "google-oauth", None
        except GoogleCalendarError as exc:
            return acct, [], "error", str(exc)

    results = await asyncio.gather(*(_load_one(a) for a in valid_accounts))
    for acct, acct_events, src, err in results:
        events.extend(acct_events)
        sources[acct] = src
        if err:
            errors[acct] = err

    events.sort(key=lambda e: e["start"])
    return {
        "events": events,
        "sources": sources,
        "errors": errors,
        "fetchedAt": datetime.now(timezone.utc).isoformat(),
    }


async def search_events(
    *,
    query: str,
    accounts: list[str],
    client_id: str,
    client_secret: str,
    calendars_by_account: dict[str, list[dict[str, Any]]] | None = None,
    days_back: int = 180,
    days_ahead: int = 365,
    limit: int = 40,
) -> list[dict[str, Any]]:
    clean_q = (query or "").strip()
    if not clean_q or not client_id or not client_secret:
        return []
    tokens = load_google_tokens()
    now_utc = datetime.now(timezone.utc)
    start_dt = now_utc - timedelta(days=max(1, int(days_back)))
    end_dt = now_utc + timedelta(days=max(1, int(days_ahead)))
    valid_accounts = [acct for acct in accounts if acct in ACCOUNT_META and acct in tokens]
    if not valid_accounts:
        return []

    async def _search_account(acct: str) -> list[dict[str, Any]]:
        try:
            access = await _get_access_token(acct, client_id, client_secret)
            cals = list((calendars_by_account or {}).get(acct) or [])
            if not cals:
                cals = await _fetch_account_calendars(acct, access)
            if not cals:
                cals = [
                    {
                        "id": "primary",
                        "account": acct,
                        "name": ACCOUNT_META[acct]["label"],
                        "readOnly": False,
                        "primary": True,
                    }
                ]
            cal_results = await asyncio.gather(
                *(
                    _fetch_calendar_events(
                        acct,
                        access,
                        str(cal["id"]),
                        start_dt,
                        end_dt,
                        calendar_name=str(cal.get("name") or ACCOUNT_META[acct]["label"]),
                        read_only=bool(cal.get("readOnly", False)),
                        query=clean_q,
                        max_pages=1,
                    )
                    for cal in cals
                ),
                return_exceptions=True,
            )
            out: list[dict[str, Any]] = []
            for res in cal_results:
                if isinstance(res, Exception):
                    continue
                out.extend(res)
            return out
        except Exception:
            return []

    account_lists = await asyncio.gather(*(_search_account(acct) for acct in valid_accounts))
    seen: set[tuple[str, str, str]] = set()
    merged: list[dict[str, Any]] = []
    for ev_list in account_lists:
        for ev in ev_list:
            key = (str(ev.get("account") or ""), str(ev.get("calendarId") or ""), str(ev.get("id") or ""))
            if key in seen:
                continue
            seen.add(key)
            merged.append(ev)

    now_iso = now_utc.isoformat()

    def _sort_key(ev: dict[str, Any]) -> tuple[int, float]:
        s_raw = str(ev.get("start") or "")
        dt = _parse_iso(s_raw) if s_raw else None
        if dt is None:
            return (2, 0.0)
        ts = dt.timestamp()
        if s_raw >= now_iso or dt >= now_utc:
            return (0, ts)
        return (1, -ts)

    merged.sort(key=_sort_key)
    return merged[: max(1, int(limit))]


async def create_event(
    *,
    account: str,
    summary: str,
    start: str,
    end: str,
    all_day: bool,
    location: str,
    description: str,
    tz_name: str,
    client_id: str,
    client_secret: str,
    calendar_id: str = "primary",
    event_type: str = "default",
    out_of_office_properties: dict[str, Any] | None = None,
    transparency: str | None = None,
    visibility: str | None = None,
    extended_properties: dict[str, Any] | None = None,
) -> dict[str, Any]:
    access = await _get_access_token(account, client_id, client_secret)
    try:
        body = _build_event_body(
            summary,
            start,
            end,
            all_day,
            location,
            description,
            tz_name,
            event_type=event_type,
            out_of_office_properties=out_of_office_properties,
            transparency=transparency,
            visibility=visibility,
            extended_properties=extended_properties,
        )
    except ValueError as exc:
        raise GoogleCalendarError(f"Invalid event date/time: {exc}", status_code=400) from exc
    client = get_http_client()
    try:
        resp = await client.post(
            f"{GOOGLE_CAL_BASE}/calendars/{quote(calendar_id, safe='')}/events",
            headers={"Authorization": f"Bearer {access}"},
            json=body,
        )
    except httpx.HTTPError as exc:
        raise GoogleCalendarError(f"Could not reach Google Calendar ({type(exc).__name__}).", status_code=502) from exc
    if resp.status_code >= 400:
        raise GoogleCalendarError(f"Failed to create event: {resp.text[:260]}", status_code=502)
    created = resp.json()
    ev_color = None
    if created.get("colorId"):
        ev_color = (await _get_event_colors(access)).get(str(created["colorId"]))
    return _normalize_google_event(created, account, calendar_id, event_color=ev_color)


async def update_event(
    *,
    account: str,
    calendar_id: str,
    event_id: str,
    updates: dict[str, Any],
    tz_name: str,
    client_id: str,
    client_secret: str,
) -> dict[str, Any]:
    access = await _get_access_token(account, client_id, client_secret)
    body: dict[str, Any] = {}
    event_type = updates.get("eventType") or "default"
    is_ooo = event_type == "outOfOffice"
    if "summary" in updates and updates["summary"] is not None:
        body["summary"] = str(updates["summary"]).strip()
    if not is_ooo and "location" in updates and updates["location"] is not None:
        body["location"] = str(updates["location"])
    if "description" in updates and updates["description"] is not None:
        body["description"] = str(updates["description"])
    if "start" in updates and "end" in updates and updates["start"] and updates["end"]:
        all_day = bool(updates.get("allDay", False))
        try:
            if is_ooo:
                s_iso, e_iso = _ooo_datetimes(updates["start"], updates["end"], all_day, tz_name)
                body["start"] = {"date": None, "dateTime": s_iso, "timeZone": tz_name}
                body["end"] = {"date": None, "dateTime": e_iso, "timeZone": tz_name}
            elif all_day:
                s_day, e_day = _exclusive_all_day_dates(updates["start"], updates["end"])
                body["start"] = {"date": s_day, "dateTime": None}
                body["end"] = {"date": e_day, "dateTime": None}
            else:
                _parse_iso(updates["start"])
                _parse_iso(updates["end"])
                body["start"] = {"date": None, "dateTime": updates["start"], "timeZone": tz_name}
                body["end"] = {"date": None, "dateTime": updates["end"], "timeZone": tz_name}
        except ValueError as exc:
            raise GoogleCalendarError(f"Invalid event date/time: {exc}", status_code=400) from exc
    if is_ooo:
        body["eventType"] = "outOfOffice"
        body["transparency"] = "opaque"
        body["outOfOfficeProperties"] = _normalize_ooo_props(updates.get("outOfOfficeProperties"))
    elif "outOfOfficeProperties" in updates and updates["outOfOfficeProperties"] is not None:
        body["outOfOfficeProperties"] = _normalize_ooo_props(updates["outOfOfficeProperties"])
    client = get_http_client()
    try:
        resp = await client.patch(
            f"{GOOGLE_CAL_BASE}/calendars/{quote(calendar_id, safe='')}/events/{quote(event_id, safe='')}",
            headers={"Authorization": f"Bearer {access}"},
            json=body,
        )
    except httpx.HTTPError as exc:
        raise GoogleCalendarError(f"Could not reach Google Calendar ({type(exc).__name__}).", status_code=502) from exc
    if resp.status_code >= 400:
        raise GoogleCalendarError(f"Failed to update event: {resp.text[:260]}", status_code=502)
    updated = resp.json()
    ev_color = None
    if updated.get("colorId"):
        ev_color = (await _get_event_colors(access)).get(str(updated["colorId"]))
    return _normalize_google_event(updated, account, calendar_id, event_color=ev_color)


async def rsvp_event(
    *,
    account: str,
    calendar_id: str,
    event_id: str,
    response: str,
    scope: str = "this",
    client_id: str,
    client_secret: str,
) -> dict[str, Any]:
    if response not in ("accepted", "tentative", "declined"):
        raise GoogleCalendarError(f"Invalid RSVP response '{response}'.", status_code=400)
    if scope not in ("this", "all"):
        raise GoogleCalendarError(f"Invalid RSVP scope '{scope}'.", status_code=400)

    access = await _get_access_token(account, client_id, client_secret)
    client = get_http_client()
    headers = {"Authorization": f"Bearer {access}"}
    encoded_cal = quote(calendar_id, safe="")

    try:
        get_resp = await client.get(
            f"{GOOGLE_CAL_BASE}/calendars/{encoded_cal}/events/{quote(event_id, safe='')}",
            headers=headers,
        )
    except httpx.HTTPError as exc:
        raise GoogleCalendarError(f"Could not reach Google Calendar ({type(exc).__name__}).", status_code=502) from exc
    if get_resp.status_code == 404:
        raise GoogleCalendarError("Event not found.", status_code=404)
    if get_resp.status_code >= 400:
        raise GoogleCalendarError(f"Failed to load event: {get_resp.text[:260]}", status_code=502)
    ev = get_resp.json()

    target_id = event_id
    recurring_id = ev.get("recurringEventId")
    if scope == "all" and recurring_id and str(recurring_id) != event_id:
        target_id = str(recurring_id)
        try:
            master_resp = await client.get(
                f"{GOOGLE_CAL_BASE}/calendars/{encoded_cal}/events/{quote(target_id, safe='')}",
                headers=headers,
            )
        except httpx.HTTPError as exc:
            raise GoogleCalendarError(f"Could not reach Google Calendar ({type(exc).__name__}).", status_code=502) from exc
        if master_resp.status_code == 404:
            raise GoogleCalendarError("Event not found.", status_code=404)
        if master_resp.status_code >= 400:
            raise GoogleCalendarError(f"Failed to load recurring event: {master_resp.text[:260]}", status_code=502)
        ev = master_resp.json()

    raw_attendees = ev.get("attendees") or []
    has_self = any(isinstance(a, dict) and bool(a.get("self")) for a in raw_attendees)
    if not has_self:
        raise GoogleCalendarError("You are not an attendee on this event.", status_code=400)

    if ev.get("attendeesOmitted"):
        self_entries = [
            {**a, "responseStatus": response}
            for a in raw_attendees
            if isinstance(a, dict) and a.get("self")
        ]
        body: dict[str, Any] = {"attendees": self_entries, "attendeesOmitted": True}
    else:
        patched_attendees = [
            {**a, "responseStatus": response} if a.get("self") else dict(a)
            for a in raw_attendees
            if isinstance(a, dict)
        ]
        body = {"attendees": patched_attendees}

    try:
        patch_resp = await client.patch(
            f"{GOOGLE_CAL_BASE}/calendars/{encoded_cal}/events/{quote(target_id, safe='')}",
            headers=headers,
            params={"sendUpdates": "all"},
            json=body,
        )
    except httpx.HTTPError as exc:
        raise GoogleCalendarError(f"Could not reach Google Calendar ({type(exc).__name__}).", status_code=502) from exc
    if patch_resp.status_code >= 400:
        raise GoogleCalendarError(f"Failed to update RSVP: {patch_resp.text[:260]}", status_code=502)
    updated = patch_resp.json()
    ev_color = None
    if updated.get("colorId"):
        ev_color = (await _get_event_colors(access)).get(str(updated["colorId"]))
    return _normalize_google_event(updated, account, calendar_id, event_color=ev_color)


async def delete_event(
    *,
    account: str,
    calendar_id: str,
    event_id: str,
    client_id: str,
    client_secret: str,
    scope: str = "this",
) -> str:
    if scope not in ("this", "all"):
        scope = "this"
    access = await _get_access_token(account, client_id, client_secret)
    client = get_http_client()
    headers = {"Authorization": f"Bearer {access}"}
    encoded_cal = quote(calendar_id, safe="")

    target_id = event_id
    if scope == "all":
        resolved = False
        try:
            get_resp = await client.get(
                f"{GOOGLE_CAL_BASE}/calendars/{encoded_cal}/events/{quote(event_id, safe='')}",
                headers=headers,
            )
            if get_resp.status_code == 200:
                recurring_id = str((get_resp.json() or {}).get("recurringEventId") or "").strip()
                if recurring_id:
                    target_id = recurring_id
                    resolved = True
        except httpx.HTTPError:
            pass
        if not resolved and _GOOGLE_RECURRENCE_SUFFIX_RE.search(event_id):
            stripped = _GOOGLE_RECURRENCE_SUFFIX_RE.sub("", event_id)
            if stripped:
                target_id = stripped

    try:
        resp = await client.delete(
            f"{GOOGLE_CAL_BASE}/calendars/{encoded_cal}/events/{quote(target_id, safe='')}",
            headers=headers,
        )
    except httpx.HTTPError as exc:
        raise GoogleCalendarError(f"Could not reach Google Calendar ({type(exc).__name__}).", status_code=502) from exc
    if resp.status_code not in (200, 204, 410):
        raise GoogleCalendarError(f"Failed to delete event: {resp.text[:220]}", status_code=502)
    return target_id


def _normalize_ooo_props(props: dict[str, Any] | None) -> dict[str, str]:
    raw = props or {}
    mode = str(raw.get("autoDeclineMode") or "declineAllConflictingInvitations")
    allowed = {"declineNone", "declineAllConflictingInvitations", "declineOnlyNewConflictingInvitations"}
    if mode not in allowed:
        mode = "declineAllConflictingInvitations"
    message = str(raw.get("declineMessage") or "Declined because I am out of office.").strip()
    return {"autoDeclineMode": mode, "declineMessage": message}


def _ooo_datetimes(start: str, end: str, all_day: bool, tz_name: str) -> tuple[str, str]:
    tz = ZoneInfo(tz_name)
    s_raw = start.strip()
    e_raw = end.strip()
    is_date_only = all_day or (len(s_raw) == 10 and len(e_raw) == 10)
    if is_date_only:
        s_date = datetime.fromisoformat(s_raw[:10]).replace(tzinfo=tz, hour=0, minute=0, second=0, microsecond=0)
        e_date = datetime.fromisoformat(e_raw[:10]).replace(tzinfo=tz, hour=0, minute=0, second=0, microsecond=0)
        if e_date <= s_date:
            e_date = s_date + timedelta(days=1)
        elif len(e_raw) == 10:
            # Treat inclusive end date pickers (e.g. Dec 24 -> Dec 25) as covering full end day.
            e_date = e_date + timedelta(days=1)
        return s_date.isoformat(), e_date.isoformat()
    s_dt = _parse_iso(s_raw).astimezone(tz)
    e_dt = _parse_iso(e_raw).astimezone(tz)
    if e_dt <= s_dt:
        e_dt = s_dt + timedelta(hours=1)
    return s_dt.isoformat(), e_dt.isoformat()


def _exclusive_all_day_dates(start: str, end: str) -> tuple[str, str]:
    s_date = date.fromisoformat(start[:10])
    e_date = date.fromisoformat(end[:10])
    if e_date <= s_date:
        e_date = s_date + timedelta(days=1)
    return s_date.isoformat(), e_date.isoformat()


def _build_event_body(
    summary: str,
    start: str,
    end: str,
    all_day: bool,
    location: str,
    description: str,
    tz_name: str,
    *,
    event_type: str = "default",
    out_of_office_properties: dict[str, Any] | None = None,
    transparency: str | None = None,
    visibility: str | None = None,
    extended_properties: dict[str, Any] | None = None,
) -> dict[str, Any]:
    if event_type == "outOfOffice":
        s_iso, e_iso = _ooo_datetimes(start, end, all_day, tz_name)
        body: dict[str, Any] = {
            "summary": summary.strip() or "Out of Office",
            "eventType": "outOfOffice",
            "transparency": "opaque",
            "start": {"dateTime": s_iso, "timeZone": tz_name},
            "end": {"dateTime": e_iso, "timeZone": tz_name},
            "outOfOfficeProperties": _normalize_ooo_props(out_of_office_properties),
        }
        if description:
            body["description"] = description
        return body

    body = {
        "summary": summary.strip(),
        "location": location,
        "description": description,
    }
    if all_day:
        s_day, e_day = _exclusive_all_day_dates(start, end)
        body["start"] = {"date": s_day}
        body["end"] = {"date": e_day}
    else:
        _parse_iso(start)
        _parse_iso(end)
        body["start"] = {"dateTime": start, "timeZone": tz_name}
        body["end"] = {"dateTime": end, "timeZone": tz_name}
    if transparency:
        body["transparency"] = transparency
    if visibility:
        body["visibility"] = visibility
    if extended_properties:
        body["extendedProperties"] = extended_properties
    return body


def _parse_iso(value: str) -> datetime:
    from server.config import parse_iso
    dt = parse_iso(value)
    if dt is None:
        raise ValueError(f"Invalid ISO datetime: {value!r}")
    return dt
