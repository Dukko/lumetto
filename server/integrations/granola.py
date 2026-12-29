from __future__ import annotations

import asyncio
import base64
import hashlib
import html
import json
import re
import secrets
import time
from typing import Any
from urllib.parse import parse_qsl, urlencode, urlparse, urlunparse

import httpx

from server.config import (
    _json_lock,
    delete_granola_auth,
    load_granola_auth,
    save_granola_auth,
)
from server.http_client import get_http_client
from server.version import DISPLAY_VERSION

GRANOLA_MCP_URL = "https://mcp.granola.ai/mcp"
GRANOLA_PRM_URL = "https://mcp.granola.ai/.well-known/oauth-protected-resource"
GRANOLA_FALLBACK_AUTH_META_URL = "https://mcp-auth.granola.ai/.well-known/oauth-authorization-server"
MCP_PROTOCOL_VERSION = "2025-03-26"

_META_TTL_SECONDS = 3600.0
_STATE_TTL_SECONDS = 900.0
_GET_MEETINGS_BATCH_SIZE = 5

_meta_cache: tuple[float, dict[str, Any]] | None = None
_pending_states: dict[str, dict[str, Any]] = {}
_token_refresh_lock = asyncio.Lock()

_ATTR_RE = re.compile(r'([a-zA-Z_][a-zA-Z0-9_:-]*)="([^"]*)"')
_PAGINATION_RE = re.compile(r"<pagination\s+([^>]*?)\s*/?>", re.IGNORECASE)
_MEETINGS_DATA_RE = re.compile(r"<meetings_data\b[^>]*>(.*?)</meetings_data>", re.DOTALL | re.IGNORECASE)
_MEETING_BLOCK_RE = re.compile(r"<meeting\s+([^>]*?)>(.*?)</meeting>", re.DOTALL | re.IGNORECASE)
_TAG_BODY_RE_CACHE: dict[str, re.Pattern[str]] = {}


class GranolaError(RuntimeError):
    def __init__(self, message: str, status_code: int = 400) -> None:
        super().__init__(message)
        self.status_code = status_code


def _clean_granola_url(raw_url: str | None, meeting_id: str = "") -> str:
    candidate = html.unescape(str(raw_url or "")).strip()
    if not candidate:
        return f"https://notes.granola.ai/d/{meeting_id}" if meeting_id else ""
    try:
        parsed = urlparse(candidate)
        if parsed.scheme not in ("https", "http"):
            return f"https://notes.granola.ai/d/{meeting_id}" if meeting_id else ""
        filtered_q = [
            (k, v) for k, v in parse_qsl(parsed.query, keep_blank_values=True) if k.lower() != "utm_source"
        ]
        return urlunparse(parsed._replace(query=urlencode(filtered_q)))
    except ValueError:
        return candidate


def _parse_attrs(attr_str: str) -> dict[str, str]:
    out: dict[str, str] = {}
    for match in _ATTR_RE.finditer(attr_str or ""):
        out[match.group(1)] = html.unescape(match.group(2))
    return out


def _extract_tag(block: str, tag: str) -> tuple[dict[str, str], str, bool]:
    """Return (attrs, inner_text, found) for an XML-like tag without strict XML parsing."""
    pat = _TAG_BODY_RE_CACHE.get(tag)
    if pat is None:
        pat = re.compile(
            rf"<{tag}\b([^>]*?)(?:/>|>(.*?)</{tag}>)",
            re.DOTALL | re.IGNORECASE,
        )
        _TAG_BODY_RE_CACHE[tag] = pat
    m = pat.search(block or "")
    if not m:
        return {}, "", False
    attrs = _parse_attrs(m.group(1) or "")
    body = m.group(2)
    return attrs, html.unescape(body).strip() if body is not None else "", True


def _split_lines_or_csv(text: str) -> list[str]:
    cleaned = (text or "").strip()
    if not cleaned:
        return []
    lines = [ln.strip() for ln in cleaned.splitlines() if ln.strip()]
    if len(lines) > 1:
        return lines
    return [part.strip() for part in cleaned.split(",") if part.strip()]


def parse_search_meetings_response(raw_text: str) -> dict[str, Any]:
    text = raw_text or ""
    pagination: dict[str, Any] = {
        "hasMore": False,
        "nextCursor": "",
        "completionStatus": "",
    }
    pm = _PAGINATION_RE.search(text)
    if pm:
        p_attrs = _parse_attrs(pm.group(1))
        pagination = {
            "hasMore": p_attrs.get("has_more", "").lower() == "true",
            "nextCursor": p_attrs.get("next_cursor", ""),
            "completionStatus": p_attrs.get("completion_status", ""),
        }

    # Only inspect <meetings_data> so <upcoming_meetings> are never treated as past recordings.
    dm = _MEETINGS_DATA_RE.search(text)
    if not dm:
        return {"pagination": pagination, "meetings": []}
    data_body = dm.group(1)

    meetings: list[dict[str, Any]] = []
    for mm in _MEETING_BLOCK_RE.finditer(data_body):
        attrs = _parse_attrs(mm.group(1))
        inner = mm.group(2) or ""
        mid = attrs.get("id", "").strip()
        if not mid:
            continue
        _, part_text, _ = _extract_tag(inner, "known_participants")
        _, headers_text, _ = _extract_tag(inner, "note_headers")
        meetings.append(
            {
                "id": mid,
                "title": attrs.get("title", "").strip() or "Untitled meeting",
                "meeting_at": attrs.get("meeting_at", "").strip(),
                "ends_at": attrs.get("ends_at", "").strip(),
                "created_at": attrs.get("created_at", "").strip(),
                "updated_at": attrs.get("updated_at", "").strip(),
                "url": _clean_granola_url(attrs.get("url"), mid),
                "organizer": attrs.get("organizer", "").strip(),
                "calendar_event_id": attrs.get("calendar_event_id", "").strip(),
                "recurring_event_id": attrs.get("recurring_event_id", "").strip(),
                "participants": _split_lines_or_csv(part_text),
                "note_headers": [ln.strip() for ln in headers_text.splitlines() if ln.strip()],
            }
        )
    return {"pagination": pagination, "meetings": meetings}


def parse_get_meetings_response(raw_text: str) -> list[dict[str, Any]]:
    text = raw_text or ""
    dm = _MEETINGS_DATA_RE.search(text)
    scope = dm.group(1) if dm else text
    meetings: list[dict[str, Any]] = []
    for mm in _MEETING_BLOCK_RE.finditer(scope):
        attrs = _parse_attrs(mm.group(1))
        inner = mm.group(2) or ""
        mid = attrs.get("id", "").strip()
        if not mid:
            continue
        pn_attrs, pn_text, pn_found = _extract_tag(inner, "private_notes")
        pn_status = pn_attrs.get("status", "").lower() if pn_found else "empty"
        private_notes = "" if pn_status in ("empty", "not_included") else pn_text
        _, summary_text, _ = _extract_tag(inner, "summary")
        _, part_text, _ = _extract_tag(inner, "known_participants")
        meetings.append(
            {
                "id": mid,
                "title": attrs.get("title", "").strip() or "Untitled meeting",
                "meeting_at": attrs.get("meeting_at", "").strip(),
                "ends_at": attrs.get("ends_at", "").strip(),
                "created_at": attrs.get("created_at", "").strip(),
                "updated_at": attrs.get("updated_at", "").strip(),
                "url": _clean_granola_url(attrs.get("url"), mid),
                "organizer": attrs.get("organizer", "").strip(),
                "calendar_event_id": attrs.get("calendar_event_id", "").strip(),
                "recurring_event_id": attrs.get("recurring_event_id", "").strip(),
                "participants": _split_lines_or_csv(part_text),
                "private_notes": private_notes,
                "summary": summary_text,
            }
        )
    return meetings


def _prune_pending_states() -> None:
    cutoff = time.time() - _STATE_TTL_SECONDS
    stale = [k for k, v in _pending_states.items() if float(v.get("created_at") or 0) < cutoff]
    for k in stale:
        _pending_states.pop(k, None)


def _pkce_challenge(verifier: str) -> str:
    digest = hashlib.sha256(verifier.encode("ascii")).digest()
    return base64.urlsafe_b64encode(digest).rstrip(b"=").decode("ascii")


async def discover_oauth_metadata(*, force_refresh: bool = False) -> dict[str, Any]:
    global _meta_cache
    now = time.time()
    if not force_refresh and _meta_cache and (now - _meta_cache[0]) < _META_TTL_SECONDS:
        return dict(_meta_cache[1])

    client = get_http_client()
    resource = GRANOLA_MCP_URL
    auth_meta_url = GRANOLA_FALLBACK_AUTH_META_URL
    try:
        prm_resp = await client.get(GRANOLA_PRM_URL, timeout=12.0)
        if prm_resp.status_code == 200:
            prm = prm_resp.json() or {}
            if isinstance(prm.get("resource"), str) and prm["resource"].strip():
                resource = prm["resource"].strip()
            servers = prm.get("authorization_servers")
            if isinstance(servers, list) and servers and isinstance(servers[0], str):
                auth_base = servers[0].strip().rstrip("/")
                auth_meta_url = f"{auth_base}/.well-known/oauth-authorization-server"
    except (httpx.HTTPError, ValueError):
        pass

    try:
        as_resp = await client.get(auth_meta_url, timeout=12.0)
        if as_resp.status_code >= 400:
            raise GranolaError(
                f"Failed to discover Granola OAuth metadata ({as_resp.status_code}).",
                status_code=502,
            )
        meta = as_resp.json() or {}
    except (httpx.HTTPError, ValueError) as exc:
        raise GranolaError(f"Could not reach Granola OAuth server: {type(exc).__name__}", status_code=502) from exc

    if not meta.get("authorization_endpoint") or not meta.get("token_endpoint"):
        raise GranolaError("Granola OAuth metadata is missing required endpoints.", status_code=502)
    meta["resource"] = resource
    _meta_cache = (now, dict(meta))
    return meta


async def _ensure_client_registration(meta: dict[str, Any], redirect_uri: str) -> dict[str, Any]:
    auth = load_granola_auth()
    clients = dict(auth.get("clients") or {})
    existing = clients.get(redirect_uri)
    if isinstance(existing, dict) and existing.get("client_id"):
        return existing

    reg_endpoint = str(meta.get("registration_endpoint") or "").strip()
    if not reg_endpoint:
        raise GranolaError("Granola OAuth server does not advertise dynamic client registration.", status_code=502)

    payload = {
        "client_name": "Lumetto",
        "redirect_uris": [redirect_uri],
        "grant_types": ["authorization_code", "refresh_token"],
        "response_types": ["code"],
        "token_endpoint_auth_method": "none",
    }
    client = get_http_client()
    try:
        resp = await client.post(reg_endpoint, json=payload, timeout=15.0)
        if resp.status_code >= 400:
            raise GranolaError(
                f"Granola OAuth client registration failed ({resp.status_code}).",
                status_code=502,
            )
        reg = resp.json() or {}
    except (httpx.HTTPError, ValueError) as exc:
        raise GranolaError(f"Granola registration request failed: {type(exc).__name__}", status_code=502) from exc

    client_id = str(reg.get("client_id") or "").strip()
    if not client_id:
        raise GranolaError("Granola OAuth registration did not return a client_id.", status_code=502)

    entry: dict[str, Any] = {"client_id": client_id, "registered_at": time.time()}
    if reg.get("client_secret"):
        entry["client_secret"] = str(reg["client_secret"])
    with _json_lock:
        fresh = load_granola_auth()
        fresh_clients = dict(fresh.get("clients") or {})
        fresh_clients[redirect_uri] = entry
        fresh["clients"] = fresh_clients
        save_granola_auth(fresh)
    return entry


async def build_auth_url(redirect_uri: str) -> str:
    _prune_pending_states()
    meta = await discover_oauth_metadata()
    reg = await _ensure_client_registration(meta, redirect_uri)
    verifier = secrets.token_urlsafe(64)
    challenge = _pkce_challenge(verifier)
    state = secrets.token_urlsafe(24)
    resource = str(meta.get("resource") or GRANOLA_MCP_URL)

    _pending_states[state] = {
        "code_verifier": verifier,
        "redirect_uri": redirect_uri,
        "client_id": reg["client_id"],
        "client_secret": reg.get("client_secret") or "",
        "token_endpoint": str(meta["token_endpoint"]),
        "resource": resource,
        "created_at": time.time(),
    }

    params: dict[str, str] = {
        "response_type": "code",
        "client_id": reg["client_id"],
        "redirect_uri": redirect_uri,
        "state": state,
        "code_challenge": challenge,
        "code_challenge_method": "S256",
    }
    if resource:
        params["resource"] = resource
    scopes_supported = meta.get("scopes_supported")
    if isinstance(scopes_supported, list) and scopes_supported:
        scope_str = " ".join(str(s).strip() for s in scopes_supported if str(s).strip())
        if scope_str:
            params["scope"] = scope_str
    return f"{meta['authorization_endpoint']}?{urlencode(params)}"


async def exchange_code(code: str, state: str) -> dict[str, Any]:
    _prune_pending_states()
    pending = _pending_states.pop(state, None)
    if not pending:
        raise GranolaError("Invalid or expired Granola OAuth state. Please try connecting again.", status_code=400)

    form: dict[str, str] = {
        "grant_type": "authorization_code",
        "code": code,
        "redirect_uri": pending["redirect_uri"],
        "client_id": pending["client_id"],
        "code_verifier": pending["code_verifier"],
    }
    if pending.get("client_secret"):
        form["client_secret"] = pending["client_secret"]
    if pending.get("resource"):
        form["resource"] = pending["resource"]

    client = get_http_client()
    try:
        resp = await client.post(
            pending["token_endpoint"],
            data=form,
            headers={"Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"},
            timeout=20.0,
        )
        if resp.status_code >= 400:
            raise GranolaError(f"Granola token exchange failed ({resp.status_code}).", status_code=400)
        tok = resp.json() or {}
    except (httpx.HTTPError, ValueError) as exc:
        raise GranolaError(f"Granola token exchange request failed: {type(exc).__name__}", status_code=502) from exc

    access_token = str(tok.get("access_token") or "").strip()
    if not access_token:
        raise GranolaError("Granola OAuth response did not include an access_token.", status_code=400)

    expires_in = int(tok.get("expires_in") or 3600)
    with _json_lock:
        saved = load_granola_auth()
        saved.update(
            {
                "access_token": access_token,
                "refresh_token": str(tok.get("refresh_token") or "").strip(),
                "expires_at": time.time() + max(60, expires_in),
                "token_endpoint": pending["token_endpoint"],
                "client_id": pending["client_id"],
                "client_secret": pending.get("client_secret") or "",
                "resource": pending.get("resource") or GRANOLA_MCP_URL,
                "connected_at": time.time(),
            }
        )
        save_granola_auth(saved)

    # Best-effort account info lookup to populate connected email/workspace/plan in Settings
    try:
        mcp = GranolaMCPClient()
        info = await mcp.get_account_info()
        if isinstance(info, dict):
            ws = info.get("active_workspace") if isinstance(info.get("active_workspace"), dict) else {}
            with _json_lock:
                saved = load_granola_auth()
                if info.get("email"):
                    saved["email"] = str(info["email"])
                if ws.get("display_name"):
                    saved["workspace"] = str(ws["display_name"])
                if info.get("mcp_plan"):
                    saved["plan"] = str(info["mcp_plan"])
                save_granola_auth(saved)
    except Exception:
        pass

    return connection_status()


async def _get_access_token(*, force_refresh: bool = False) -> str:
    async with _token_refresh_lock:
        saved = load_granola_auth()
        access_token = str(saved.get("access_token") or "").strip()
        refresh_token = str(saved.get("refresh_token") or "").strip()
        expires_at = float(saved.get("expires_at") or 0)
        if access_token and not force_refresh and (expires_at - 120.0) > time.time():
            return access_token
        if not refresh_token:
            if access_token and not force_refresh:
                return access_token
            raise GranolaError("Granola is not connected. Connect Granola in Settings.", status_code=401)

        token_endpoint = str(saved.get("token_endpoint") or "").strip()
        if not token_endpoint:
            meta = await discover_oauth_metadata()
            token_endpoint = str(meta["token_endpoint"])

        form: dict[str, str] = {
            "grant_type": "refresh_token",
            "refresh_token": refresh_token,
            "client_id": str(saved.get("client_id") or ""),
        }
        if saved.get("client_secret"):
            form["client_secret"] = str(saved["client_secret"])
        if saved.get("resource"):
            form["resource"] = str(saved["resource"])

        client = get_http_client()
        try:
            resp = await client.post(
                token_endpoint,
                data=form,
                headers={"Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"},
                timeout=20.0,
            )
            if resp.status_code >= 400:
                raise GranolaError(
                    f"Granola session expired ({resp.status_code}). Reconnect in Settings.",
                    status_code=401,
                )
            tok = resp.json() or {}
        except (httpx.HTTPError, ValueError) as exc:
            raise GranolaError(f"Failed to refresh Granola token: {type(exc).__name__}", status_code=502) from exc

        new_access = str(tok.get("access_token") or "").strip()
        if not new_access:
            raise GranolaError("Granola refresh response lacked access_token.", status_code=401)
        new_refresh = str(tok.get("refresh_token") or refresh_token).strip()
        expires_in = int(tok.get("expires_in") or 3600)
        saved["access_token"] = new_access
        saved["refresh_token"] = new_refresh
        saved["expires_at"] = time.time() + max(60, expires_in)
        saved["token_endpoint"] = token_endpoint
        save_granola_auth(saved)
        return new_access


def connection_status() -> dict[str, Any]:
    saved = load_granola_auth()
    connected = bool(saved.get("access_token") or saved.get("refresh_token"))
    return {
        "connected": connected,
        "email": str(saved.get("email") or ""),
        "workspace": str(saved.get("workspace") or ""),
        "plan": str(saved.get("plan") or ""),
    }


def disconnect() -> None:
    delete_granola_auth()


def _parse_mcp_response_body(content_type: str, text: str, req_id: int | None) -> dict[str, Any] | None:
    raw = (text or "").strip()
    if not raw:
        return None
    ctype = (content_type or "").lower()
    if "text/event-stream" in ctype or raw.startswith("event:") or raw.startswith("data:"):
        candidates: list[dict[str, Any]] = []
        for line in raw.splitlines():
            if not line.startswith("data:"):
                continue
            chunk = line[5:].strip()
            if not chunk:
                continue
            try:
                obj = json.loads(chunk)
                if isinstance(obj, dict):
                    if req_id is not None and obj.get("id") == req_id:
                        return obj
                    candidates.append(obj)
            except json.JSONDecodeError:
                continue
        return candidates[-1] if candidates else None
    try:
        obj = json.loads(raw)
        return obj if isinstance(obj, dict) else None
    except json.JSONDecodeError as exc:
        raise GranolaError(f"Invalid Granola MCP JSON response: {exc}", status_code=502) from exc


class GranolaMCPClient:
    def __init__(self, endpoint_url: str = GRANOLA_MCP_URL) -> None:
        self.endpoint_url = endpoint_url
        self._session_id: str | None = None
        self._next_id = 1

    def _alloc_id(self) -> int:
        val = self._next_id
        self._next_id += 1
        return val

    async def _post_rpc(
        self,
        token: str,
        payload: dict[str, Any],
        session_id: str | None,
    ) -> tuple[dict[str, Any] | None, str | None, int]:
        headers = {
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
        }
        if session_id:
            headers["Mcp-Session-Id"] = session_id
        client = get_http_client()
        try:
            resp = await client.post(
                self.endpoint_url,
                headers=headers,
                json=payload,
                timeout=30.0,
            )
        except httpx.HTTPError as exc:
            raise GranolaError(f"Granola MCP request failed: {type(exc).__name__}", status_code=502) from exc
        resp_session = resp.headers.get("mcp-session-id") or session_id
        if resp.status_code in (401, 404):
            return None, resp_session, resp.status_code
        if resp.status_code >= 400:
            raise GranolaError(f"Granola MCP HTTP {resp.status_code}: {resp.text[:240]}", status_code=502)
        if resp.status_code == 202 or not resp.text.strip():
            return None, resp_session, resp.status_code
        body = _parse_mcp_response_body(
            resp.headers.get("content-type", ""),
            resp.text,
            payload.get("id"),
        )
        return body, resp_session, resp.status_code

    async def _initialize(self, token: str) -> str | None:
        init_payload = {
            "jsonrpc": "2.0",
            "id": self._alloc_id(),
            "method": "initialize",
            "params": {
                "protocolVersion": MCP_PROTOCOL_VERSION,
                "capabilities": {},
                "clientInfo": {"name": "Lumetto", "version": DISPLAY_VERSION},
            },
        }
        body, session_id, status = await self._post_rpc(token, init_payload, None)
        if status == 401:
            raise GranolaError("Granola authorization rejected.", status_code=401)
        if status == 404:
            raise GranolaError("Granola MCP endpoint not found.", status_code=502)
        if body and body.get("error"):
            err = body["error"]
            msg = err.get("message") if isinstance(err, dict) else str(err)
            raise GranolaError(f"Granola MCP init failed: {msg}", status_code=502)
        self._session_id = session_id
        notif = {"jsonrpc": "2.0", "method": "notifications/initialized"}
        try:
            await self._post_rpc(token, notif, self._session_id)
        except GranolaError:
            pass
        return self._session_id

    async def call_tool(self, name: str, arguments: dict[str, Any]) -> str:
        token = await _get_access_token()
        for attempt in range(2):
            if self._session_id is None:
                try:
                    await self._initialize(token)
                except GranolaError as exc:
                    if exc.status_code == 401 and attempt == 0:
                        token = await _get_access_token(force_refresh=True)
                        continue
                    raise
            payload = {
                "jsonrpc": "2.0",
                "id": self._alloc_id(),
                "method": "tools/call",
                "params": {"name": name, "arguments": arguments},
            }
            body, session_id, status = await self._post_rpc(token, payload, self._session_id)
            if status == 401 and attempt == 0:
                self._session_id = None
                token = await _get_access_token(force_refresh=True)
                continue
            if status == 404 and attempt == 0:
                self._session_id = None
                continue
            if status in (401, 404):
                raise GranolaError(
                    "Granola MCP authentication failed. Reconnect in Settings." if status == 401 else "Granola MCP session expired.",
                    status_code=status,
                )
            if session_id:
                self._session_id = session_id
            if not body:
                raise GranolaError(f"Empty Granola MCP response for {name}.", status_code=502)
            if body.get("error"):
                err = body["error"]
                msg = err.get("message") if isinstance(err, dict) else str(err)
                raise GranolaError(f"Granola tool {name} failed: {msg}", status_code=502)
            result = body.get("result") or {}
            content = result.get("content") or []
            parts = [
                str(item.get("text") or "")
                for item in content
                if isinstance(item, dict) and item.get("type") == "text"
            ]
            joined = "\n".join(p for p in parts if p)
            if result.get("isError"):
                raise GranolaError(f"Granola tool {name} returned error: {joined[:240]}", status_code=502)
            return joined
        raise GranolaError(f"Granola tool {name} failed after retry.", status_code=502)

    async def get_account_info(self) -> dict[str, Any]:
        raw = await self.call_tool("get_account_info", {})
        try:
            data = json.loads(raw)
            return data if isinstance(data, dict) else {}
        except ValueError:
            return {}

    async def search_meetings(
        self,
        *,
        from_date: str | None = None,
        to_date: str | None = None,
        updated_after: str | None = None,
        limit: int = 30,
        cursor: str | None = None,
    ) -> dict[str, Any]:
        args: dict[str, Any] = {"limit": max(1, min(100, int(limit)))}
        if from_date:
            args["from_date"] = from_date
        if to_date:
            args["to_date"] = to_date
        if updated_after:
            args["updated_after"] = updated_after
        if cursor:
            args["cursor"] = cursor
        raw = await self.call_tool("search_meetings", args)
        return parse_search_meetings_response(raw)

    async def get_meetings(self, meeting_ids: list[str]) -> list[dict[str, Any]]:
        ids = [str(mid).strip() for mid in meeting_ids if str(mid).strip()]
        if not ids:
            return []
        collected: list[dict[str, Any]] = []
        for idx in range(0, len(ids), _GET_MEETINGS_BATCH_SIZE):
            batch = ids[idx : idx + _GET_MEETINGS_BATCH_SIZE]
            raw = await self.call_tool(
                "get_meetings",
                {"meeting_ids": batch, "attachments": "none"},
            )
            collected.extend(parse_get_meetings_response(raw))
        return collected
