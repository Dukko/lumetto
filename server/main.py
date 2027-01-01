from __future__ import annotations

import asyncio
import json
import os
from contextlib import asynccontextmanager
from datetime import datetime, timedelta, timezone
from typing import Any
from urllib.parse import quote
from zoneinfo import ZoneInfo

from fastapi import FastAPI, HTTPException, Query, Request
from fastapi.responses import FileResponse, JSONResponse, RedirectResponse, Response, StreamingResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field
from starlette.middleware.gzip import GZipMiddleware

from server import auth, autoprep, entitlements, granola_sync, mirror, obsidian_usage, preferences, timeblocks
from server.capture import parse_capture
from server.config import (
    BASE_DIR,
    clear_config_key,
    get_account_meta,
    load_config,
    mask_preview,
    save_config_updates,
)
from server.integrations import ai_agent, gcal, granola
from server.http_client import close_http_client
from server.integrations.obsidian import ObsidianClient, ObsidianError
from server.integrations.skykeep import (
    SkyKeepClient,
    SkyKeepError,
    invalidate_health_cache as invalidate_skykeep_health,
)
from server.integrations.trello import TrelloClient, TrelloError
from server.sync import sync_hub
from server.version import APP_BUILD, APP_VERSION, DISPLAY_VERSION, load_changelog_payload

WEB_DIR = BASE_DIR / "web"
SERVE_WEB = os.environ.get("LUMETTO_SERVE_WEB", "1").strip().lower() not in ("0", "false", "no")

OPENAPI_TAGS = [
    {"name": "health", "description": "Service liveness, cache summary, and version metadata."},
    {"name": "overview", "description": "Combined single-request dashboard bootstrap payload."},
    {"name": "sync", "description": "SQLite sync cache telemetry and live Server-Sent Events stream."},
    {"name": "capture", "description": "Natural-language quick capture parser and executor."},
    {"name": "calendar", "description": "Google Calendar (Work + Personal) OAuth and CRUD incl. Workspace OOO."},
    {"name": "timeblocks", "description": "Cross-calendar free-slot finder and Trello-linked time-blocks."},
    {"name": "mirror", "description": "Work <-> Personal opaque Busy mirroring privacy shield."},
    {"name": "trello", "description": "Trello REST API boards, cards, and checklists."},
    {"name": "reminders", "description": "Optional self-hosted Apple Reminders via SkyKeep CLI (native Apple apps use EventKit)."},
    {"name": "obsidian", "description": "Nondestructive local Obsidian vault search, matching, prep notes, and pins."},
    {"name": "ai", "description": "Embedded BYOK AI agent sidebar (OpenAI, Anthropic, Ollama, custom)."},
    {"name": "settings", "description": "Masked integration credentials and native-app Bearer API tokens."},
]


@asynccontextmanager
async def lifespan(_: FastAPI):
    sync_hub.start_poller()
    try:
        yield
    finally:
        await sync_hub.stop_poller()
        await close_http_client()


app = FastAPI(
    title="Lumetto API",
    version=APP_VERSION,
    description="Unified personal productivity backend for Google Calendar (Work + Personal), Trello, and Markdown/Obsidian vaults — Free self-hosted edition.",
    openapi_tags=OPENAPI_TAGS,
    lifespan=lifespan,
)


class _SelectiveGZipMiddleware:
    """Apply GZip compression to JSON/static assets while leaving SSE streams unbuffered."""

    _SSE_PATHS = frozenset({"/api/v1/stream", "/api/v1/ai/chat"})

    def __init__(self, asgi_app: Any, minimum_size: int = 500) -> None:
        self._app = asgi_app
        self._gzip = GZipMiddleware(asgi_app, minimum_size=minimum_size)

    async def __call__(self, scope: dict[str, Any], receive: Any, send: Any) -> None:
        if scope.get("type") == "http" and scope.get("path") in self._SSE_PATHS:
            await self._app(scope, receive, send)
            return
        await self._gzip(scope, receive, send)


app.add_middleware(_SelectiveGZipMiddleware, minimum_size=500)


@app.middleware("http")
async def auth_and_cache_headers(request: Request, call_next):
    path = request.url.path
    if path.startswith("/api/v1/"):
        auth_header = request.headers.get("authorization", "")
        if auth_header.lower().startswith("bearer "):
            raw_tok = auth_header[7:].strip()
            meta = await asyncio.to_thread(auth.verify_bearer_token, raw_tok)
            if not meta:
                return JSONResponse({"detail": "Invalid or revoked API token."}, status_code=401)
            request.state.api_token = meta
        else:
            cfg = await asyncio.to_thread(load_config)
            exempt = path in (
                "/api/v1/health",
                "/api/v1/changelog",
                "/api/v1/auth/google/callback",
                "/api/v1/auth/granola/callback",
            )
            has_cf_access = bool(
                cfg.get("trust_cf_access")
                and request.headers.get("cf-access-jwt-assertion")
                and (
                    request.headers.get("cf-access-authenticated-user-email")
                    or request.headers.get("cf-access-client-id")
                )
            )
            if cfg.get("require_api_token") and not exempt and not has_cf_access:
                return JSONResponse({"detail": "API Bearer token required."}, status_code=401)

    response = await call_next(request)
    if path == "/api/v1/stream":
        response.headers["Cache-Control"] = "no-cache"
        response.headers["X-Accel-Buffering"] = "no"
    elif path == "/" or path.startswith(("/js/", "/styles.css")):
        response.headers["Cache-Control"] = "no-cache"
    elif path.startswith("/api/") and "cache-control" not in response.headers:
        response.headers["Cache-Control"] = "no-store, no-cache, must-revalidate"
    return response


def _default_range(tz_name: str, days: int = 7) -> tuple[str, str]:
    tz = ZoneInfo(tz_name)
    start = datetime.now(tz).replace(hour=0, minute=0, second=0, microsecond=0)
    end = start + timedelta(days=days)
    return start.isoformat(), end.isoformat()


def _resolve_redirect_uri(request: Request, cfg: dict[str, Any]) -> str:
    if cfg.get("google_redirect_uri"):
        return str(cfg["google_redirect_uri"])
    return str(request.url_for("google_oauth_callback"))


def _resolve_granola_redirect_uri(request: Request, cfg: dict[str, Any]) -> str:
    if cfg.get("granola_redirect_uri"):
        return str(cfg["granola_redirect_uri"])
    return str(request.url_for("granola_oauth_callback"))


async def _build_status(
    cfg: dict[str, Any],
    request: Request,
    *,
    quick_eventkit: bool = False,
    eventkit_override: dict[str, Any] | None = None,
    obsidian_override: dict[str, Any] | None = None,
) -> dict[str, Any]:
    trello_configured = bool(cfg["trello_api_key"] and cfg["trello_token"])
    acct_meta = get_account_meta(cfg)
    raw_accounts = gcal.account_status(cfg["google_client_id"], cfg["google_client_secret"])
    for k, m in acct_meta.items():
        if k in raw_accounts:
            raw_accounts[k]["label"] = m["label"]
            raw_accounts[k]["email"] = m["email"]
    obsidian_health = obsidian_override if obsidian_override is not None else (
        await asyncio.to_thread(_obsidian(cfg).health) if cfg.get("obsidian_vault_path") else {"configured": False, "vaultFound": False}
    )
    ai_key = str(cfg.get("ai_api_key") or "")
    ai_provider = str(cfg.get("ai_provider") or "openai")
    skykeep_override = eventkit_override if eventkit_override is not None else (
        _skykeep(cfg).quick_health() if quick_eventkit else await asyncio.to_thread(_skykeep(cfg).health)
    )
    return {
        "appVersion": DISPLAY_VERSION,
        "appBuild": APP_BUILD,
        "edition": entitlements.get_entitlements(cfg),
        "accounts": acct_meta,
        "trello": {
            "configured": trello_configured,
            "connected": trello_configured,
            "keyPreview": mask_preview(cfg["trello_api_key"]),
            "hasToken": bool(cfg["trello_token"]),
        },
        "skykeep": {
            "configured": bool(str(cfg.get("skykeep_bin") or "").strip()),
            **skykeep_override,
        },
        "google": {
            "oauthConfigured": bool(cfg["google_client_id"] and cfg["google_client_secret"]),
            "clientIdPreview": mask_preview(cfg["google_client_id"], visible=6),
            "hasClientSecret": bool(cfg["google_client_secret"]),
            "redirectUri": _resolve_redirect_uri(request, cfg),
            "customRedirectUri": cfg.get("google_redirect_uri", ""),
            "accounts": raw_accounts,
        },
        "obsidian": obsidian_health,
        "granola": {
            **granola.connection_status(),
            "syncEnabled": bool(cfg.get("granola_sync_enabled", False)),
            "syncMode": str(cfg.get("granola_sync_mode") or "condense"),
            "redirectUri": _resolve_granola_redirect_uri(request, cfg),
            "customRedirectUri": cfg.get("granola_redirect_uri", ""),
        },
        "ai": {
            "configured": bool(ai_key or ai_provider == "ollama"),
            "hasApiKey": bool(ai_key),
            "keyPreview": mask_preview(ai_key),
            "provider": ai_provider,
            "baseUrl": str(cfg.get("ai_api_base_url") or ""),
            "defaultModel": str(cfg.get("ai_default_model") or ""),
        },
        "timezone": cfg["timezone"],
        "requireApiToken": bool(cfg.get("require_api_token", False)),
        "pollIntervalSeconds": int(cfg.get("poll_interval_seconds", 90)),
    }


def _match_reminder_list_id(lists: list[dict[str, Any]], hint: str | None) -> str | None:
    if not hint:
        return None
    low = hint.lower()
    for item in lists:
        title = str(item.get("title", "")).lower()
        if title == low or low in title:
            return item.get("id")
    return None


def _trello(cfg: dict[str, Any]) -> TrelloClient:
    return TrelloClient(cfg["trello_api_key"], cfg["trello_token"])


def _obsidian(cfg: dict[str, Any]) -> ObsidianClient:
    return ObsidianClient(cfg["obsidian_vault_path"], cfg["obsidian_vault_name"])


def _skykeep(cfg: dict[str, Any]) -> SkyKeepClient:
    emails = {
        str(m.get("email") or "").strip().lower()
        for m in get_account_meta(cfg).values()
        if m.get("email")
    }
    return SkyKeepClient(str(cfg.get("skykeep_bin") or ""), cfg["timezone"], google_emails=emails)


_SKYKEEP_SETTLE_DELAYS: tuple[float, ...] = (0.05, 0.1, 0.2, 0.35)


async def _settle_skykeep_reminders(
    client: SkyKeepClient,
    *,
    action: str,
    reminder_id: str | None = None,
    expect_deleted: bool = False,
    expect_completed: bool | None = None,
    expect_fields: dict[str, Any] | None = None,
    expect_title: str | None = None,
) -> None:
    settled = await asyncio.to_thread(
        client.wait_for_reminder_sync,
        reminder_id,
        expect_deleted=expect_deleted,
        expect_completed=expect_completed,
        expect_fields=expect_fields,
        expect_title=expect_title,
        delays=_SKYKEEP_SETTLE_DELAYS,
    )
    if settled is not None:
        etag, _ = sync_hub.cache.set("reminders:all", settled)
        sync_hub.broadcast("reminders", action=action, etag=etag)
    else:
        sync_hub.invalidate("reminders", action=action)


def _cached_trello_boards() -> list[dict[str, Any]] | None:
    entry = sync_hub.cache.get("trello:all")
    if entry and isinstance(entry.get("payload"), dict):
        boards = entry["payload"].get("boards")
        if isinstance(boards, list) and boards:
            return boards
    return None


def _match_trello_list_id(boards: list[dict[str, Any]], hint: str | None) -> str | None:
    if hint:
        low = hint.lower()
        for b in boards:
            if low in str(b.get("name", "")).lower() and b.get("lists"):
                return b["lists"][0]["id"]
            for lst in b.get("lists") or []:
                if low in str(lst.get("name", "")).lower():
                    return lst["id"]
    for b in boards:
        if b.get("lists"):
            return b["lists"][0]["id"]
    return None


# ---------- Pydantic Models ----------


class GoogleCalendarCreatePayload(BaseModel):
    account: str = Field(..., pattern="^(personal|work)$")
    name: str = Field(..., min_length=1, max_length=120)
    description: str | None = None
    color: str | None = None


class GoogleCalendarSubscribePayload(BaseModel):
    account: str = Field(..., pattern="^(personal|work)$")
    calendarId: str = Field(..., min_length=1, max_length=256)
    name: str | None = None
    color: str | None = None


class GoogleCalendarUpdatePayload(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=120)
    color: str | None = None


class ConnectionsUpdate(BaseModel):
    trello_api_key: str | None = None
    trello_token: str | None = None
    google_client_id: str | None = None
    google_client_secret: str | None = None
    google_redirect_uri: str | None = None
    require_api_token: bool | None = None
    poll_interval_seconds: int | None = None
    ai_provider: str | None = None
    ai_api_base_url: str | None = None
    ai_api_key: str | None = None
    ai_default_model: str | None = None
    obsidian_vault_path: str | None = None
    obsidian_vault_name: str | None = None
    granola_redirect_uri: str | None = None
    work_label: str | None = None
    work_email: str | None = None
    personal_label: str | None = None
    personal_email: str | None = None
    skykeep_bin: str | None = None
    clear: list[str] = Field(default_factory=list)


class LicenseUpdatePayload(BaseModel):
    licenseKey: str | None = None


class TokenCreatePayload(BaseModel):
    name: str = Field(..., min_length=1, max_length=80)


class CapturePayload(BaseModel):
    text: str = Field(..., min_length=1, max_length=500)
    defaultAccount: str = "personal"
    listId: str | None = None
    calendarId: str | None = None


class TimeblockCreatePayload(BaseModel):
    cardId: str
    cardName: str = ""
    account: str = "work"
    calendarId: str = "primary"
    start: str
    end: str
    summary: str | None = None


class TimeblockPlanPayload(BaseModel):
    totalMinutes: int = Field(default=120, ge=15, le=2400)
    minChunkMinutes: int = Field(default=30, ge=15, le=240)
    maxChunkMinutes: int = Field(default=120, ge=15, le=480)
    days: int = Field(default=14, ge=1, le=30)
    deadline: str | None = None
    workStart: int = Field(default=9, ge=0, le=22)
    workEnd: int = Field(default=16, ge=1, le=24)
    includeWeekends: bool = False
    buffer: int = Field(default=15, ge=0, le=60)
    refresh: bool = False
    account: str | None = None
    calendarId: str | None = None


class TimeblockChunkItem(BaseModel):
    start: str
    end: str


class TimeblockBatchCreatePayload(BaseModel):
    title: str = Field(..., min_length=1, max_length=200)
    account: str = "work"
    calendarId: str = "primary"
    cardId: str | None = None
    reminderId: str | None = None
    chunks: list[TimeblockChunkItem] = Field(..., min_length=1, max_length=40)


class OrganizeDayPayload(BaseModel):
    date: str | None = None
    windowStart: str | None = None
    windowEnd: str | None = None
    account: str = "work"
    calendarId: str = "primary"
    lookaheadDays: int = Field(default=14, ge=1, le=30)
    sources: str = Field(default="all", pattern="^(all|trello|reminders)$")
    includeUndated: bool = True
    defaultMinutes: int = Field(default=45, ge=15, le=180)
    minChunkMinutes: int = Field(default=30, ge=15, le=120)
    maxChunkMinutes: int = Field(default=90, ge=15, le=240)
    workStart: int = Field(default=9, ge=0, le=22)
    workEnd: int = Field(default=16, ge=1, le=24)
    buffer: int = Field(default=10, ge=0, le=60)
    excludeLists: list[str] = Field(default_factory=list)
    excludeTitles: list[str] = Field(default_factory=list)


class OrganizeBlockItem(BaseModel):
    title: str = Field(..., min_length=1, max_length=200)
    start: str
    end: str
    source: str = "trello"
    taskId: str | None = None


class FocusBlockApplyItem(BaseModel):
    start: str
    end: str
    title: str = Field(default="Focus Time", max_length=200)
    description: str = Field(default="", max_length=1000)


class OrganizeDayApplyPayload(BaseModel):
    account: str = "work"
    calendarId: str = "primary"
    blocks: list[OrganizeBlockItem] = Field(default_factory=list, max_length=30)
    focusBlocks: list[FocusBlockApplyItem] = Field(default_factory=list, max_length=10)
    focusAccount: str | None = None
    focusCalendarId: str | None = None


class MirrorConfigUpdate(BaseModel):
    enabled: bool | None = None
    direction: str | None = None
    label: str | None = None
    daysAhead: int | None = None


class MirrorSyncPayload(BaseModel):
    dryRun: bool = True
    direction: str | None = None
    days: int | None = None


class AIChatMessage(BaseModel):
    role: str = Field(..., pattern="^(user|assistant)$")
    content: str = Field(..., max_length=20000)


class AIChatPayload(BaseModel):
    model: str = Field(..., min_length=1, max_length=160)
    messages: list[AIChatMessage] = Field(..., min_length=1, max_length=40)
    context: dict[str, Any] | None = None


class AIActionExecutePayload(BaseModel):
    tool: str = Field(..., min_length=1, max_length=80)
    args: dict[str, Any] = Field(default_factory=dict)


class AutoPrepConfigUpdate(BaseModel):
    enabled: bool | None = None
    hour: int | None = Field(default=None, ge=0, le=23)
    model: str | None = None


class AutoPrepRunPayload(BaseModel):
    dryRun: bool = True
    targetDate: str | None = None
    model: str | None = None


class GranolaConfigUpdate(BaseModel):
    syncEnabled: bool | None = None
    syncMode: str | None = None
    createIfMissing: bool | None = None
    lookbackDays: int | None = None
    redirectUri: str | None = None


class GranolaSyncPayload(BaseModel):
    dryRun: bool = False
    lookbackDays: int | None = Field(default=None, ge=1, le=30)
    force: bool = False


class ObsidianPrepNoteCreate(BaseModel):
    title: str
    date: str
    account: str = "work"
    itemKey: str | None = None


class ObsidianLinkPayload(BaseModel):
    itemKey: str
    path: str


class ObsidianUsageBatchPayload(BaseModel):
    events: list[Any] = Field(..., max_length=obsidian_usage.MAX_BATCH_SIZE)


class PreferencesPatchPayload(BaseModel):
    device: str = Field(..., pattern="^(mac|iphone|web)$")
    items: list[Any] = Field(..., max_length=preferences.MAX_ITEMS_PER_REQUEST)


class TrelloCardCreate(BaseModel):
    name: str
    listId: str
    desc: str = ""
    due: str | None = None
    idLabels: list[str] = Field(default_factory=list)


class TrelloCardPatch(BaseModel):
    name: str | None = None
    desc: str | None = None
    listId: str | None = None
    due: str | None = None
    dueComplete: bool | None = None
    closed: bool | None = None


class CheckItemPatch(BaseModel):
    complete: bool


class ReminderCreate(BaseModel):
    title: str
    listId: str | None = None
    due: str | None = None
    allDay: bool = False
    flagged: bool = False
    priority: int = 0
    notes: str = ""


class ReminderPatch(BaseModel):
    completed: bool | None = None
    title: str | None = None
    due: str | None = None
    allDay: bool | None = None
    listId: str | None = None
    notes: str | None = None
    flagged: bool | None = None
    priority: int | None = None


class CalendarEventCreate(BaseModel):
    account: str = "personal"
    summary: str
    start: str
    end: str
    allDay: bool = False
    location: str = ""
    description: str = ""
    calendarId: str = "primary"
    eventType: str = "default"
    outOfOfficeProperties: dict[str, Any] | None = None


class CalendarEventPatch(BaseModel):
    summary: str | None = None
    start: str | None = None
    end: str | None = None
    allDay: bool | None = None
    location: str | None = None
    description: str | None = None
    eventType: str | None = None
    outOfOfficeProperties: dict[str, Any] | None = None


class CalendarEventRsvp(BaseModel):
    response: str = Field(..., pattern="^(accepted|tentative|declined)$")
    scope: str = Field(default="this", pattern="^(this|all)$")


# ---------- Health & Sync ----------


@app.get("/api/v1/health", tags=["health"])
async def health() -> dict[str, Any]:
    return {
        "ok": True,
        "service": "lumetto",
        "version": APP_VERSION,
        "build": APP_BUILD,
        "displayVersion": DISPLAY_VERSION,
        "webUiEnabled": SERVE_WEB,
        "sync": sync_hub.status(include_entries=False),
        "timestamp": datetime.now(timezone.utc).isoformat(),
    }


@app.get("/api/v1/changelog", tags=["health"])
async def get_changelog() -> dict[str, Any]:
    return load_changelog_payload()


@app.get("/api/v1/sync/status", tags=["sync"])
async def get_sync_status() -> dict[str, Any]:
    return sync_hub.status()


@app.get("/api/v1/stream", tags=["sync"])
async def stream_events(request: Request) -> StreamingResponse:
    queue = sync_hub.subscribe()

    async def event_gen():
        shutdown_ev = sync_hub.get_shutdown_event()
        try:
            hello = {
                "source": "system",
                "action": "connected",
                "timestamp": datetime.now(timezone.utc).isoformat(),
            }
            yield f"event: connected\ndata: {json.dumps(hello)}\n\n"
            while not shutdown_ev.is_set():
                if await request.is_disconnected():
                    break
                get_task = asyncio.create_task(queue.get())
                stop_task = asyncio.create_task(shutdown_ev.wait())
                done, pending = await asyncio.wait(
                    {get_task, stop_task},
                    timeout=20.0,
                    return_when=asyncio.FIRST_COMPLETED,
                )
                for p in pending:
                    p.cancel()
                if stop_task in done and shutdown_ev.is_set():
                    break
                if get_task in done:
                    msg = get_task.result()
                    event_name = msg.get("_event") or "sync"
                    data = {k: v for k, v in msg.items() if k != "_event"}
                    yield f"event: {event_name}\ndata: {json.dumps(data)}\n\n"
                else:
                    yield ": keepalive\n\n"
        finally:
            sync_hub.unsubscribe(queue)

    return StreamingResponse(event_gen(), media_type="text/event-stream")


# ---------- Settings & API Tokens ----------


@app.get("/api/v1/entitlements", tags=["settings"])
async def get_entitlements_endpoint() -> dict[str, Any]:
    return entitlements.get_entitlements(load_config())


@app.post("/api/v1/entitlements/license", tags=["settings"])
async def update_pro_license(payload: LicenseUpdatePayload) -> dict[str, Any]:
    """Backwards-compatible no-op: self-hosted Lumetto unlocks all features for free."""
    del payload
    return entitlements.get_entitlements(load_config())


@app.get("/api/v1/settings/connections", tags=["settings"])
async def get_connections(request: Request, refresh: bool = Query(default=False)) -> dict[str, Any]:
    if refresh:
        invalidate_skykeep_health()
    return await _build_status(load_config(), request)


@app.post("/api/v1/settings/connections", tags=["settings"])
async def update_connections(payload: ConnectionsUpdate, request: Request) -> dict[str, Any]:
    for key in payload.clear:
        if key in {
            "trello_api_key",
            "trello_token",
            "google_client_id",
            "google_client_secret",
            "google_redirect_uri",
            "ai_provider",
            "ai_api_base_url",
            "ai_api_key",
            "ai_default_model",
            "obsidian_vault_path",
            "granola_redirect_uri",
            "skykeep_bin",
        }:
            clear_config_key(key)
    cfg = save_config_updates(payload.model_dump(exclude={"clear"}))
    ai_agent.invalidate_models_cache()
    invalidate_skykeep_health()
    sync_hub.invalidate("all", action="config_updated")
    return await _build_status(cfg, request)


@app.get("/api/v1/settings/tokens", tags=["settings"])
async def list_api_tokens() -> dict[str, Any]:
    cfg = load_config()
    return {
        "tokens": auth.list_tokens(),
        "requireApiToken": bool(cfg.get("require_api_token", False)),
    }


@app.post("/api/v1/settings/tokens", status_code=201, tags=["settings"])
async def create_api_token(payload: TokenCreatePayload) -> dict[str, Any]:
    return auth.create_token(payload.name)


@app.delete("/api/v1/settings/tokens/{token_id}", tags=["settings"])
async def delete_api_token(token_id: str) -> dict[str, Any]:
    if not auth.revoke_token(token_id):
        raise HTTPException(status_code=404, detail="API token not found.")
    return {"ok": True, "id": token_id}


@app.get("/api/v1/preferences", tags=["settings"])
async def get_preferences_endpoint(
    groups: str | None = Query(default=None),
    since: str | None = Query(default=None),
) -> dict[str, Any]:
    group_list: list[str] | None = None
    if groups is not None and groups.strip():
        group_list = [g.strip() for g in groups.split(",") if g.strip()]
    try:
        return await asyncio.to_thread(preferences.get_preferences, groups=group_list, since=since)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@app.patch("/api/v1/preferences", tags=["settings"])
async def patch_preferences_endpoint(payload: PreferencesPatchPayload) -> dict[str, Any]:
    try:
        res, changed_groups = await asyncio.to_thread(
            preferences.patch_preferences,
            device=payload.device,
            raw_items=payload.items,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    if changed_groups:
        sync_hub.broadcast_event(
            "preferences",
            {"version": res["version"], "groups": changed_groups, "device": payload.device},
        )
    return res


# ---------- Natural-Language Quick Capture ----------


@app.post("/api/v1/capture/parse", tags=["capture"])
async def capture_parse(payload: CapturePayload) -> dict[str, Any]:
    cfg = load_config()
    return parse_capture(
        payload.text,
        tz_name=cfg["timezone"],
        default_account=payload.defaultAccount,
    )


@app.post("/api/v1/capture", status_code=201, tags=["capture"])
async def capture_create(payload: CapturePayload) -> dict[str, Any]:
    cfg = load_config()
    parsed = parse_capture(
        payload.text,
        tz_name=cfg["timezone"],
        default_account=payload.defaultAccount,
    )
    kind = parsed["kind"]

    if kind in ("event", "ooo"):
        try:
            created = await gcal.create_event(
                account=parsed["account"],
                summary=parsed["title"],
                start=parsed["start"],
                end=parsed["end"],
                all_day=bool(parsed["allDay"]),
                tz_name=cfg["timezone"],
                client_id=cfg["google_client_id"],
                client_secret=cfg["google_client_secret"],
                calendar_id=payload.calendarId or "primary",
                event_type="outOfOffice" if kind == "ooo" else "default",
                out_of_office_properties=(
                    {
                        "autoDeclineMode": "declineAllConflictingInvitations",
                        "declineMessage": "Declined because I am out of office.",
                    }
                    if kind == "ooo"
                    else None
                ),
            )
        except gcal.GoogleCalendarError as exc:
            raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
        sync_hub.invalidate("calendar", action="created")
        return {"parsed": parsed, "created": created}

    if kind == "reminder":
        if not str(cfg.get("skykeep_bin") or "").strip():
            raise HTTPException(
                status_code=501,
                detail="Reminders are managed natively via EventKit on Apple devices. Configure optional SkyKeep for self-hosted Web UI support.",
            )
        target_list_id = payload.listId
        if not target_list_id and parsed.get("listHint"):
            try:
                rem_data = await sync_hub.get_reminders(cfg)
                target_list_id = _match_reminder_list_id(rem_data.get("lists") or [], parsed["listHint"])
            except SkyKeepError:
                target_list_id = None
        client = _skykeep(cfg)
        try:
            created = await asyncio.to_thread(
                client.create_reminder,
                title=parsed["title"],
                list_id=target_list_id,
                due_iso=parsed["due"],
                all_day=bool(parsed["allDay"]),
                flagged=bool(parsed["flagged"]),
            )
            await _settle_skykeep_reminders(
                client,
                action="created",
                reminder_id=created.get("id"),
                expect_title=created.get("title"),
            )
        except SkyKeepError as exc:
            raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
        return {"parsed": parsed, "created": created}

    # trello card
    trello_client = _trello(cfg)
    target_list_id = payload.listId
    if not target_list_id:
        try:
            trello_data = await sync_hub.get_trello(cfg)
            target_list_id = _match_trello_list_id(trello_data.get("boards") or [], parsed.get("listHint"))
        except TrelloError as exc:
            raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    if not target_list_id:
        raise HTTPException(status_code=400, detail="No Trello list available to create card.")
    try:
        created = await trello_client.create_card(
            name=parsed["title"],
            id_list=target_list_id,
            due=parsed["due"],
            boards=_cached_trello_boards(),
        )
    except TrelloError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    sync_hub.invalidate("trello", action="created")
    return {"parsed": parsed, "created": created}


# ---------- Overview ----------


def _etag_matches(if_none_match: str | None, etag_val: str) -> bool:
    if not if_none_match:
        return False
    target = etag_val.strip()
    if target.startswith("W/"):
        target = target[2:].strip()
    for part in if_none_match.split(","):
        cand = part.strip()
        if cand == "*":
            return True
        if cand.startswith("W/"):
            cand = cand[2:].strip()
        if cand == target:
            return True
    return False


@app.get("/api/v1/overview", tags=["overview"])
async def get_overview(
    request: Request,
    start: str | None = Query(default=None),
    end: str | None = Query(default=None),
    days: int = Query(default=7, ge=1, le=31),
    refresh: bool = Query(default=False),
    allCalendars: bool = Query(default=False),
    icloud: bool = Query(default=False),
) -> dict[str, Any]:
    cfg = load_config()
    default_start, default_end = _default_range(cfg["timezone"], days=days)
    start_iso = start or default_start
    end_iso = end or default_end

    errors: dict[str, str] = {}

    async def _load_cal() -> dict[str, Any]:
        return await sync_hub.get_calendar(
            cfg,
            start_iso=start_iso,
            end_iso=end_iso,
            accounts=["work", "personal"],
            force_refresh=refresh,
            all_calendars=allCalendars,
            include_icloud=icloud,
        )

    async def _load_rem() -> tuple[dict[str, Any], dict[str, Any], str | None]:
        sk = _skykeep(cfg)
        if not sk.configured:
            return (
                {"lists": [], "items": [], "source": "eventkit", "configured": False},
                sk.quick_health(),
                None,
            )
        try:
            data = await sync_hub.get_reminders(cfg, force_refresh=refresh)
            health = sk.quick_health()
            if not health.get("connected") and data.get("source") == "skykeep" and not data.get("error"):
                count = len(data.get("lists") or [])
                health = {
                    "connected": True,
                    "configured": True,
                    "status": "connected",
                    "binary": health.get("binary") or sk.binary_path,
                    "listCount": count,
                    "detail": f"Connected ({count} reminder lists)",
                }
            return data, health, None
        except SkyKeepError as exc:
            return (
                {
                    "lists": [],
                    "items": [],
                    "source": "skykeep",
                    "configured": True,
                    "fetchedAt": datetime.now(timezone.utc).isoformat(),
                    "error": str(exc),
                    "code": exc.code,
                },
                {
                    "connected": False,
                    "configured": True,
                    "status": exc.code,
                    "binary": sk.binary_path,
                    "detail": str(exc),
                },
                str(exc),
            )

    async def _load_trello() -> tuple[dict[str, Any], str | None]:
        trello_client = _trello(cfg)
        if not trello_client.configured:
            return (
                {
                    "boards": [],
                    "cards": [],
                    "fetchedAt": datetime.now(timezone.utc).isoformat(),
                    "error": "Trello API key and token are not configured yet.",
                    "code": "unconfigured",
                },
                None,
            )
        try:
            return await sync_hub.get_trello(cfg, force_refresh=refresh), None
        except TrelloError as exc:
            return (
                {
                    "boards": [],
                    "cards": [],
                    "fetchedAt": datetime.now(timezone.utc).isoformat(),
                    "error": str(exc),
                },
                str(exc),
            )

    async def _load_obs_health() -> dict[str, Any]:
        if not cfg.get("obsidian_vault_path"):
            return {"configured": False, "vaultFound": False}
        return await asyncio.to_thread(_obsidian(cfg).health)

    calendar_data, (reminders_data, eventkit_health, rem_err), (trello_data, tr_err), obsidian_health = await asyncio.gather(
        _load_cal(), _load_rem(), _load_trello(), _load_obs_health()
    )
    if calendar_data.get("errors"):
        errors["calendar"] = "; ".join(f"{k}: {v}" for k, v in calendar_data["errors"].items())
    if rem_err:
        errors["reminders"] = rem_err
    if tr_err:
        errors["trello"] = tr_err

    status = await _build_status(cfg, request, eventkit_override=eventkit_health, obsidian_override=obsidian_health)

    payload_out = {
        "status": status,
        "calendar": calendar_data,
        "reminders": reminders_data,
        "trello": trello_data,
        "timeblocks": timeblocks.list_links(),
        "errors": errors,
        "sync": sync_hub.status(include_entries=False),
        "fetchedAt": datetime.now(timezone.utc).isoformat(),
    }
    import hashlib as _hashlib

    stable_for_etag = {
        "calendar": {k: v for k, v in calendar_data.items() if k not in ("fetchedAt", "cached", "windowStart", "windowEnd")},
        "reminders": {k: v for k, v in reminders_data.items() if k not in ("fetchedAt", "cached")},
        "trello": {k: v for k, v in trello_data.items() if k not in ("fetchedAt", "cached")},
        "timeblocks": payload_out["timeblocks"],
        "errors": errors,
        "status": status,
    }
    encoded = json.dumps(payload_out, separators=(",", ":"), default=str)
    etag_val = '"' + _hashlib.sha256(
        json.dumps(stable_for_etag, sort_keys=True, separators=(",", ":"), default=str).encode("utf-8")
    ).hexdigest()[:16] + '"'
    if not refresh and _etag_matches(request.headers.get("if-none-match"), etag_val):
        return Response(status_code=304, headers={"ETag": etag_val})
    return Response(content=encoded, media_type="application/json", headers={"ETag": etag_val})


# ---------- Linked Time-Blocks & Free-Slot Finder ----------


@app.get("/api/v1/calendar/free-slots", tags=["timeblocks"])
async def get_free_slots(
    days: int = Query(default=5, ge=1, le=21),
    duration: int = Query(default=60, ge=15, le=480),
    workStart: int = Query(default=9, ge=0, le=22),
    workEnd: int = Query(default=16, ge=1, le=24),
    includeWeekends: bool = Query(default=False),
    buffer: int = Query(default=15, ge=0, le=60),
    refresh: bool = Query(default=False),
    account: str | None = Query(default=None),
    calendarId: str | None = Query(default=None),
) -> dict[str, Any]:
    cfg = load_config()
    tz = ZoneInfo(cfg["timezone"])
    today = datetime.now(tz).replace(hour=0, minute=0, second=0, microsecond=0)
    end_dt = today + timedelta(days=max(days * 2, 10))
    cal_data = await sync_hub.get_calendar(
        cfg,
        start_iso=today.isoformat(),
        end_iso=end_dt.isoformat(),
        accounts=["work", "personal"],
        force_refresh=refresh,
        all_calendars=True,
    )
    busy_events = timeblocks.filter_busy_calendar_events(
        cal_data.get("events") or [],
        _calendar_visibility_prefs(),
        target_account=account,
        target_calendar_id=calendarId,
    )
    return timeblocks.find_free_slots(
        busy_events,
        tz_name=cfg["timezone"],
        start_date=today.date(),
        days=days,
        duration_minutes=duration,
        work_start_hour=workStart,
        work_end_hour=workEnd,
        include_weekends=includeWeekends,
        buffer_minutes=buffer,
    )


@app.get("/api/v1/timeblocks", tags=["timeblocks"])
async def list_timeblocks(
    cardId: str | None = Query(default=None),
    reminderId: str | None = Query(default=None),
    eventKey: str | None = Query(default=None),
) -> dict[str, Any]:
    return {"links": timeblocks.list_links(card_id=cardId, reminder_id=reminderId, event_key=eventKey)}


def _calendar_visibility_prefs() -> dict[str, bool]:
    items = preferences.get_preferences(groups=["calendars"]).get("items") or []
    return {
        item["key"]: item["value"]
        for item in items
        if isinstance(item.get("key"), str) and isinstance(item.get("value"), bool)
    }


@app.post("/api/v1/timeblocks/plan", tags=["timeblocks"])
async def plan_timeblocks_endpoint(payload: TimeblockPlanPayload) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "smart_scheduling")
    tz = ZoneInfo(cfg["timezone"])
    today = datetime.now(tz).replace(hour=0, minute=0, second=0, microsecond=0)
    deadline_date = None
    if payload.deadline and payload.deadline.strip():
        from server.config import parse_iso
        parsed_dl = parse_iso(payload.deadline.strip(), default_tz=tz)
        if parsed_dl is None:
            raise HTTPException(status_code=400, detail="Invalid deadline date.")
        deadline_date = parsed_dl.astimezone(tz).date()
    fetch_end = today + timedelta(days=max(payload.days * 2, 14))
    if deadline_date is not None:
        dl_end = datetime(deadline_date.year, deadline_date.month, deadline_date.day, 0, 0, tzinfo=tz) + timedelta(days=1)
        if dl_end > fetch_end:
            fetch_end = dl_end
    max_end = today + timedelta(days=45)
    if fetch_end > max_end:
        fetch_end = max_end
    cal_data = await sync_hub.get_calendar(
        cfg,
        start_iso=today.isoformat(),
        end_iso=fetch_end.isoformat(),
        accounts=["work", "personal"],
        force_refresh=bool(payload.refresh),
        all_calendars=True,
    )
    busy_events = timeblocks.filter_busy_calendar_events(
        cal_data.get("events") or [],
        _calendar_visibility_prefs(),
        target_account=payload.account,
        target_calendar_id=payload.calendarId,
    )
    return timeblocks.plan_chunked_timeblocks(
        busy_events,
        total_minutes=payload.totalMinutes,
        min_chunk_minutes=payload.minChunkMinutes,
        max_chunk_minutes=payload.maxChunkMinutes,
        tz_name=cfg["timezone"],
        start_date=today.date(),
        deadline=deadline_date,
        days=payload.days,
        work_start_hour=payload.workStart,
        work_end_hour=payload.workEnd,
        include_weekends=bool(payload.includeWeekends),
        buffer_minutes=payload.buffer,
    )


@app.post("/api/v1/timeblocks/batch", status_code=201, tags=["timeblocks"])
async def create_timeblocks_batch(payload: TimeblockBatchCreatePayload) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "smart_scheduling")
    if payload.cardId:
        if not payload.chunks:
            return {"created": [], "updatedCards": [], "links": [], "errors": ["No time slots provided."]}
        first_start = min(payload.chunks, key=lambda ch: ch.start).start
        prev_due: str | None = None
        try:
            tr_data = await sync_hub.get_trello(cfg)
            for c in (tr_data.get("cards") or []):
                if c.get("id") == payload.cardId:
                    prev_due = c.get("due")
                    break
        except Exception:
            pass
        try:
            await _trello(cfg).update_card(payload.cardId, due=first_start)
        except TrelloError as exc:
            return {"created": [], "updatedCards": [], "links": [], "errors": [str(exc)]}
        sync_hub.invalidate("trello", action="card_scheduled")
        return {
            "created": [],
            "updatedCards": [{"cardId": payload.cardId, "due": first_start, "previousDue": prev_due}],
            "links": [],
            "errors": [],
        }

    account = payload.account if payload.account in ("work", "personal") else "work"
    base_title = payload.title.strip()
    total = len(payload.chunks)
    desc_parts = ["Lumetto auto-scheduled time-block"]
    if payload.reminderId:
        desc_parts.append(f"linked to reminder {payload.reminderId}")
    desc = " · ".join(desc_parts)

    sem = asyncio.Semaphore(4)

    async def _create_chunk(idx: int, ch: Any) -> tuple[dict[str, Any] | None, tuple[str, dict[str, Any]] | None, str | None]:
        summary = f"{base_title} ({idx + 1}/{total})" if total > 1 else base_title
        async with sem:
            try:
                ev = await gcal.create_event(
                    account=account,
                    summary=summary,
                    start=ch.start,
                    end=ch.end,
                    all_day=False,
                    location="",
                    description=desc,
                    tz_name=cfg["timezone"],
                    client_id=cfg["google_client_id"],
                    client_secret=cfg["google_client_secret"],
                    calendar_id=payload.calendarId,
                )
            except gcal.GoogleCalendarError as exc:
                return None, None, f"chunk {idx + 1}: {exc}"
        pending_link: tuple[str, dict[str, Any]] | None = None
        if payload.reminderId:
            ev_key = f"event:{account}:{ev['id']}"
            pending_link = (
                ev_key,
                {
                    "source": "reminder",
                    "cardId": "",
                    "cardName": "",
                    "reminderId": payload.reminderId,
                    "reminderTitle": base_title,
                    "eventId": ev["id"],
                    "account": account,
                    "calendarId": payload.calendarId,
                    "summary": summary,
                    "start": ev.get("start") or ch.start,
                    "end": ev.get("end") or ch.end,
                    "completed": False,
                },
            )
        return ev, pending_link, None

    chunk_results = await asyncio.gather(*(_create_chunk(i, ch) for i, ch in enumerate(payload.chunks)))
    created: list[dict[str, Any]] = []
    pending_links: list[tuple[str, dict[str, Any]]] = []
    errors: list[str] = []
    for ev, pending_link, err in chunk_results:
        if ev is not None:
            created.append(ev)
        if pending_link is not None:
            pending_links.append(pending_link)
        if err is not None:
            errors.append(err)
    links = (
        [timeblocks.save_link(*pending_links[0])]
        if len(pending_links) == 1
        else timeblocks.save_links_batch(pending_links)
        if pending_links
        else []
    )

    if created:
        sync_hub.invalidate("calendar", action="timeblocks_batch_created")
    return {"created": created, "updatedCards": [], "links": links, "errors": errors}


def _unplannable_task_titles() -> set[str]:
    prefix = "unplannable:"
    try:
        items = preferences.get_preferences(groups=["newItems"]).get("items") or []
    except Exception:
        return set()
    out: set[str] = set()
    for item in items:
        key = str(item.get("key") or "")
        val = item.get("value")
        if key.startswith(prefix) and isinstance(val, str) and val.strip():
            norm = timeblocks.normalize_task_title(key[len(prefix):])
            if norm:
                out.add(norm)
    return out


@app.post("/api/v1/timeblocks/organize-day", tags=["timeblocks"])
async def organize_day_endpoint(payload: OrganizeDayPayload) -> dict[str, Any]:
    from server.config import parse_iso

    cfg = load_config()
    entitlements.require_pro_feature(cfg, "smart_scheduling")
    tz = ZoneInfo(cfg["timezone"])
    now = datetime.now(tz)
    win_s: datetime | None = None
    win_e: datetime | None = None
    if payload.windowStart or payload.windowEnd:
        if not (payload.windowStart and payload.windowEnd):
            raise HTTPException(status_code=400, detail="Provide both windowStart and windowEnd.")
        win_s = parse_iso(payload.windowStart.strip(), default_tz=tz)
        win_e = parse_iso(payload.windowEnd.strip(), default_tz=tz)
        if win_s is None or win_e is None or win_e <= win_s:
            raise HTTPException(status_code=400, detail="Invalid windowStart/windowEnd range.")
        if (win_e - win_s) > timedelta(hours=24):
            raise HTTPException(status_code=400, detail="Window cannot exceed 24 hours.")
        win_s = win_s.astimezone(tz)
        win_e = win_e.astimezone(tz)
        target_day = win_s.date()
        start_dt = datetime(win_s.year, win_s.month, win_s.day, 0, 0, tzinfo=tz)
        end_dt = datetime(win_e.year, win_e.month, win_e.day, 0, 0, tzinfo=tz) + timedelta(days=1)
    elif payload.date and payload.date.strip():
        parsed = parse_iso(payload.date.strip(), default_tz=tz)
        if parsed is None:
            raise HTTPException(status_code=400, detail="Invalid date.")
        target_day = parsed.astimezone(tz).date()
        start_dt = datetime(target_day.year, target_day.month, target_day.day, 0, 0, tzinfo=tz)
        end_dt = start_dt + timedelta(days=1)
    else:
        target_day = now.date()
        if now.hour >= payload.workEnd - 1 or (payload.account == "work" and target_day.weekday() >= 5):
            target_day = target_day + timedelta(days=1)
            if payload.account == "work":
                while target_day.weekday() >= 5:
                    target_day += timedelta(days=1)
        start_dt = datetime(target_day.year, target_day.month, target_day.day, 0, 0, tzinfo=tz)
        end_dt = start_dt + timedelta(days=1)

    async def _fetch_cal():
        return await sync_hub.get_calendar(
            cfg,
            start_iso=start_dt.isoformat(),
            end_iso=end_dt.isoformat(),
            accounts=["work", "personal"],
            all_calendars=True,
        )

    async def _fetch_trello():
        if payload.sources not in ("all", "trello"):
            return {}
        try:
            return await sync_hub.get_trello(cfg)
        except Exception:
            return {}

    async def _fetch_rem():
        if payload.sources not in ("all", "reminders"):
            return {}
        try:
            return await sync_hub.get_reminders(cfg)
        except Exception:
            return {}

    cal_data, tr_data, rem_data = await asyncio.gather(_fetch_cal(), _fetch_trello(), _fetch_rem())

    excluded = set(payload.excludeLists or [])
    tasks: list[dict[str, Any]] = []
    for c in (tr_data.get("cards") or []):
        if c.get("dueComplete") or c.get("closed"):
            continue
        list_id = str(c.get("listId") or c.get("idList") or "")
        if list_id and f"trello/{list_id}" in excluded:
            continue
        tasks.append(
            {
                "id": c.get("id"),
                "source": "trello",
                "title": c.get("name") or "",
                "due": c.get("due"),
                "flagged": bool(c.get("flagged")),
                "listName": c.get("listName") or c.get("boardName") or "",
            }
        )
    for r in (rem_data.get("items") or []):
        if r.get("completed"):
            continue
        list_title = str(r.get("listTitle") or r.get("listName") or "")
        if list_title and f"reminders/{list_title}" in excluded:
            continue
        tasks.append(
            {
                "id": r.get("id"),
                "source": "reminder",
                "title": r.get("title") or "",
                "due": r.get("due"),
                "flagged": bool(r.get("flagged")),
                "listName": list_title,
            }
        )

    linked_cards_on_day: set[str] = set()
    linked_rem_ids_on_day: set[str] = set()
    linked_rem_titles_on_day: set[str] = set()
    target_str = target_day.isoformat()
    for link in timeblocks.list_links():
        s = str(link.get("start") or "")
        parsed_start = parse_iso(s, default_tz=tz) if s else None
        is_target_day = (
            parsed_start.astimezone(tz).date() == target_day
            if parsed_start is not None
            else s.startswith(target_str)
        )
        if not is_target_day:
            continue
        if link.get("cardId"):
            linked_cards_on_day.add(str(link["cardId"]))
        if link.get("source") == "reminder" or link.get("reminderId"):
            rem_id = str(link.get("reminderId") or "").strip()
            if rem_id:
                linked_rem_ids_on_day.add(rem_id)
            norm_title = timeblocks.normalize_task_title(
                link.get("reminderTitle") or link.get("summary") or ""
            )
            if norm_title:
                linked_rem_titles_on_day.add(norm_title)

    busy_events = timeblocks.filter_busy_calendar_events(
        cal_data.get("events") or [],
        _calendar_visibility_prefs(),
        target_account=payload.account,
        target_calendar_id=payload.calendarId,
    )

    excluded_titles = _unplannable_task_titles()
    for raw_title in (payload.excludeTitles or []):
        norm = timeblocks.normalize_task_title(raw_title)
        if norm:
            excluded_titles.add(norm)

    return timeblocks.plan_organize_day(
        busy_events,
        tasks,
        target_date=target_day,
        tz_name=cfg["timezone"],
        lookahead_days=payload.lookaheadDays,
        include_undated=bool(payload.includeUndated),
        default_task_minutes=payload.defaultMinutes,
        min_chunk_minutes=payload.minChunkMinutes,
        max_chunk_minutes=payload.maxChunkMinutes,
        work_start_hour=payload.workStart,
        work_end_hour=payload.workEnd,
        buffer_minutes=payload.buffer,
        linked_card_ids_on_day=linked_cards_on_day,
        linked_reminder_ids_on_day=linked_rem_ids_on_day,
        linked_reminder_titles_on_day=linked_rem_titles_on_day,
        excluded_task_titles=excluded_titles,
        window_start=win_s,
        window_end=win_e,
        now=now,
    )


@app.post("/api/v1/timeblocks/organize-day/apply", status_code=201, tags=["timeblocks"])
async def apply_organize_day_endpoint(payload: OrganizeDayApplyPayload) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "smart_scheduling")
    if not payload.blocks and not payload.focusBlocks:
        raise HTTPException(status_code=400, detail="Provide at least one task block or focus block.")
    account = payload.account if payload.account in ("work", "personal") else "work"
    created: list[dict[str, Any]] = []
    focus_created: list[dict[str, Any]] = []
    updated_cards: list[dict[str, Any]] = []
    links: list[dict[str, Any]] = []
    errors: list[str] = []

    previous_dues: dict[str, str | None] = {}
    trello_targets: dict[str, str] = {}
    reminder_blocks: list[tuple[int, Any]] = []
    for idx, blk in enumerate(payload.blocks):
        if blk.source == "trello" and blk.taskId:
            existing = trello_targets.get(blk.taskId)
            if existing is None or blk.start < existing:
                trello_targets[blk.taskId] = blk.start
        else:
            reminder_blocks.append((idx, blk))

    if trello_targets:
        try:
            tr_data = await sync_hub.get_trello(cfg)
            for c in (tr_data.get("cards") or []):
                cid = c.get("id")
                if cid:
                    previous_dues[str(cid)] = c.get("due")
        except Exception:
            pass
        sem_trello = asyncio.Semaphore(4)

        async def _update_trello_target(card_id: str, earliest_start: str) -> tuple[dict[str, Any] | None, str | None]:
            async with sem_trello:
                try:
                    await _trello(cfg).update_card(card_id, due=earliest_start)
                    return {
                        "cardId": card_id,
                        "due": earliest_start,
                        "previousDue": previous_dues.get(card_id),
                    }, None
                except TrelloError as exc:
                    return None, f"trello card {card_id}: {exc}"

        tr_results = await asyncio.gather(
            *(_update_trello_target(cid, estart) for cid, estart in trello_targets.items())
        )
        for upd, err in tr_results:
            if upd is not None:
                updated_cards.append(upd)
            if err is not None:
                errors.append(err)

    sem_cal = asyncio.Semaphore(4)

    async def _create_rem_block(idx: int, blk: Any) -> tuple[dict[str, Any] | None, tuple[str, dict[str, Any]] | None, str | None]:
        title = blk.title.strip()
        desc = "Lumetto organized day block"
        if blk.source == "reminder" and blk.taskId:
            desc += f" · linked to reminder {blk.taskId}"
        async with sem_cal:
            try:
                ev = await gcal.create_event(
                    account=account,
                    summary=title,
                    start=blk.start,
                    end=blk.end,
                    all_day=False,
                    location="",
                    description=desc,
                    tz_name=cfg["timezone"],
                    client_id=cfg["google_client_id"],
                    client_secret=cfg["google_client_secret"],
                    calendar_id=payload.calendarId,
                )
            except gcal.GoogleCalendarError as exc:
                return None, None, f"block {idx + 1}: {exc}"
        pending_link: tuple[str, dict[str, Any]] | None = None
        if blk.source == "reminder" and (blk.taskId or title):
            ev_key = f"event:{account}:{ev['id']}"
            pending_link = (
                ev_key,
                {
                    "source": "reminder",
                    "cardId": "",
                    "cardName": "",
                    "reminderId": str(blk.taskId or ""),
                    "reminderTitle": title,
                    "eventId": ev["id"],
                    "account": account,
                    "calendarId": payload.calendarId,
                    "summary": title,
                    "start": ev.get("start") or blk.start,
                    "end": ev.get("end") or blk.end,
                    "completed": False,
                },
            )
        return ev, pending_link, None

    focus_acct = payload.focusAccount if payload.focusAccount in ("work", "personal") else "work"
    focus_cal_id = (payload.focusCalendarId or "primary").strip() or "primary"

    async def _create_focus_block(fidx: int, fb: Any) -> tuple[dict[str, Any] | None, str | None]:
        ftitle = (fb.title or "Focus Time").strip() or "Focus Time"
        fdesc = (fb.description or "Protected focus block scheduled by Lumetto").strip()
        async with sem_cal:
            try:
                fev = await gcal.create_event(
                    account=focus_acct,
                    summary=ftitle,
                    start=fb.start,
                    end=fb.end,
                    all_day=False,
                    location="",
                    description=fdesc,
                    tz_name=cfg["timezone"],
                    client_id=cfg["google_client_id"],
                    client_secret=cfg["google_client_secret"],
                    calendar_id=focus_cal_id,
                )
                return fev, None
            except gcal.GoogleCalendarError as exc:
                return None, f"focus block {fidx + 1}: {exc}"

    rem_results, focus_results = await asyncio.gather(
        asyncio.gather(*(_create_rem_block(idx, blk) for idx, blk in reminder_blocks)),
        asyncio.gather(*(_create_focus_block(fidx, fb) for fidx, fb in enumerate(payload.focusBlocks))),
    )
    pending_links: list[tuple[str, dict[str, Any]]] = []
    for ev, pending_link, err in rem_results:
        if ev is not None:
            created.append(ev)
        if pending_link is not None:
            pending_links.append(pending_link)
        if err is not None:
            errors.append(err)
    if len(pending_links) == 1:
        links.append(timeblocks.save_link(*pending_links[0]))
    elif pending_links:
        links.extend(timeblocks.save_links_batch(pending_links))
    for fev, err in focus_results:
        if fev is not None:
            focus_created.append(fev)
        if err is not None:
            errors.append(err)

    if updated_cards:
        sync_hub.invalidate("trello", action="organize_day_applied")
    if created or focus_created:
        sync_hub.invalidate("calendar", action="organize_day_applied")
    return {
        "created": created,
        "focusCreated": focus_created,
        "updatedCards": updated_cards,
        "links": links,
        "errors": errors,
    }


@app.post("/api/v1/timeblocks", status_code=201, tags=["timeblocks"])
async def create_timeblock(payload: TimeblockCreatePayload) -> dict[str, Any]:
    cfg = load_config()
    account = payload.account if payload.account in ("work", "personal") else "work"
    summary = (payload.summary or payload.cardName or "Focus block").strip()
    desc = f"Lumetto time-block linked to Trello card {payload.cardId}"
    try:
        ev = await gcal.create_event(
            account=account,
            summary=summary,
            start=payload.start,
            end=payload.end,
            all_day=False,
            location="",
            description=desc,
            tz_name=cfg["timezone"],
            client_id=cfg["google_client_id"],
            client_secret=cfg["google_client_secret"],
            calendar_id=payload.calendarId,
        )
    except gcal.GoogleCalendarError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    ev_key = f"event:{account}:{ev['id']}"
    link = timeblocks.save_link(
        ev_key,
        {
            "cardId": payload.cardId,
            "cardName": payload.cardName or summary,
            "eventId": ev["id"],
            "account": account,
            "calendarId": payload.calendarId,
            "summary": summary,
            "start": ev.get("start") or payload.start,
            "end": ev.get("end") or payload.end,
            "completed": False,
        },
    )
    sync_hub.invalidate("calendar", action="timeblock_created")
    return {"link": link, "event": ev}


@app.delete("/api/v1/timeblocks/{event_key:path}", tags=["timeblocks"])
async def remove_timeblock(event_key: str, deleteEvent: bool = Query(default=False)) -> dict[str, Any]:
    link = timeblocks.get_link(event_key)
    if not link:
        raise HTTPException(status_code=404, detail="Time-block link not found.")
    deleted_event = False
    if deleteEvent and link.get("eventId"):
        cfg = load_config()
        try:
            await gcal.delete_event(
                account=link.get("account") or "work",
                calendar_id=link.get("calendarId") or "primary",
                event_id=link["eventId"],
                client_id=cfg["google_client_id"],
                client_secret=cfg["google_client_secret"],
            )
            deleted_event = True
        except gcal.GoogleCalendarError as exc:
            if exc.status_code not in (404, 410):
                raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    removed = timeblocks.delete_link(event_key) or link
    if deleted_event:
        sync_hub.invalidate("calendar", action="timeblock_deleted")
    else:
        sync_hub.broadcast("calendar", action="timeblock_deleted")
    return {"ok": True, "removed": removed}


@app.post("/api/v1/timeblocks/{event_key:path}/complete", tags=["timeblocks"])
async def complete_timeblock(event_key: str) -> dict[str, Any]:
    link = timeblocks.get_link(event_key)
    if not link:
        raise HTTPException(status_code=404, detail="Time-block link not found.")
    cfg = load_config()
    if link.get("cardId"):
        try:
            card = await _trello(cfg).update_card(
                link["cardId"],
                {"dueComplete": True},
                boards=_cached_trello_boards(),
            )
        except TrelloError as exc:
            raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
        updated = timeblocks.save_link(event_key, {**link, "completed": True})
        sync_hub.invalidate("trello", action="timeblock_completed")
        return {"ok": True, "link": updated, "card": card}
    if link.get("source") == "reminder" and link.get("reminderId"):
        rem = None
        if str(cfg.get("skykeep_bin") or "").strip():
            sk = _skykeep(cfg)
            try:
                rem = await asyncio.to_thread(sk.set_completed, str(link["reminderId"]), True)
                await _settle_skykeep_reminders(
                    sk,
                    action="timeblock_completed",
                    reminder_id=str(link["reminderId"]),
                    expect_completed=True,
                )
            except SkyKeepError as exc:
                raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
            updated = timeblocks.save_link(event_key, {**link, "completed": True})
            return {"ok": True, "link": updated, **({"reminder": rem} if rem is not None else {})}
        updated = timeblocks.save_link(event_key, {**link, "completed": True})
        sync_hub.invalidate("reminders", action="timeblock_completed")
        return {"ok": True, "link": updated}
    raise HTTPException(status_code=400, detail="Only Trello- or reminder-linked time-blocks can be completed here.")


# ---------- Work <-> Personal Busy Mirroring ----------


@app.get("/api/v1/mirror/config", tags=["mirror"])
async def get_mirror_settings() -> dict[str, Any]:
    return mirror.get_mirror_config()


@app.post("/api/v1/mirror/config", tags=["mirror"])
async def update_mirror_settings(payload: MirrorConfigUpdate) -> dict[str, Any]:
    updates: dict[str, Any] = {}
    if payload.enabled is not None:
        updates["mirror_enabled"] = bool(payload.enabled)
    if payload.direction in mirror.VALID_DIRECTIONS:
        updates["mirror_direction"] = payload.direction
    if payload.label is not None and payload.label.strip():
        updates["mirror_label"] = payload.label.strip()[:60]
    if payload.daysAhead is not None:
        updates["mirror_days"] = max(1, min(60, int(payload.daysAhead)))
    save_config_updates(updates)
    return mirror.get_mirror_config()


@app.post("/api/v1/mirror/sync", tags=["mirror"])
async def run_mirror_sync(payload: MirrorSyncPayload) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "busy_mirroring")
    result = await mirror.reconcile_mirrors(
        cfg,
        dry_run=bool(payload.dryRun),
        direction=payload.direction,
        days=payload.days,
    )
    if not payload.dryRun and (result["toCreate"] or result["toUpdate"] or result["toDelete"]):
        sync_hub.invalidate("calendar", action="mirror_synced")
    return result


# ---------- Google OAuth & Calendar ----------


@app.get("/api/v1/auth/google/start", tags=["calendar"])
async def google_oauth_start(
    request: Request,
    account: str = Query(..., pattern="^(personal|work)$"),
) -> RedirectResponse:
    cfg = load_config()
    redirect_uri = _resolve_redirect_uri(request, cfg)
    try:
        url = gcal.build_auth_url(account, cfg["google_client_id"], redirect_uri)
    except gcal.GoogleCalendarError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    return RedirectResponse(url=url, status_code=302)


@app.get("/api/v1/auth/google/callback", name="google_oauth_callback", tags=["calendar"])
async def google_oauth_callback(
    code: str | None = Query(default=None),
    state: str | None = Query(default=None),
    error: str | None = Query(default=None),
) -> RedirectResponse:
    if error:
        return RedirectResponse(url=f"/?auth_error={quote(error[:120], safe='')}", status_code=302)
    if not code or not state:
        raise HTTPException(status_code=400, detail="Missing OAuth code or state.")
    cfg = load_config()
    try:
        account = await gcal.exchange_code(
            code=code,
            state=state,
            client_id=cfg["google_client_id"],
            client_secret=cfg["google_client_secret"],
        )
    except gcal.GoogleCalendarError as exc:
        return RedirectResponse(url=f"/?auth_error={quote(str(exc)[:120], safe='')}", status_code=302)
    gcal.invalidate_avatar_cache(account)
    sync_hub.invalidate("calendar", action="auth_updated")
    return RedirectResponse(url=f"/?connected={account}", status_code=302)


@app.post("/api/v1/auth/google/disconnect", tags=["calendar"])
async def google_oauth_disconnect(account: str = Query(..., pattern="^(personal|work)$")) -> dict[str, Any]:
    gcal.disconnect_account(account)
    gcal.invalidate_avatar_cache(account)
    sync_hub.invalidate("calendar", action="auth_updated")
    return {"ok": True, "account": account}


@app.get("/api/v1/profile/avatar", tags=["settings"])
async def get_profile_avatar(account: str = Query(default="auto")) -> Response:
    if account == "auto":
        order = ["personal", "work"]
    elif account in ("personal", "work"):
        order = [account]
    else:
        raise HTTPException(status_code=400, detail="account must be auto, personal, or work.")
    cfg = load_config()
    for acct in order:
        res = await gcal.fetch_profile_avatar(acct, cfg)
        if res:
            data, ctype = res
            return Response(
                content=data,
                media_type=ctype,
                headers={"Cache-Control": "private, max-age=86400"},
            )
    raise HTTPException(status_code=404, detail="No Google profile avatar available.")


@app.get("/api/v1/calendar/calendars", tags=["calendar"])
async def get_calendars(
    refresh: bool = Query(default=False),
    icloud: bool = Query(default=False),
    includeMeta: bool = Query(default=False),
) -> dict[str, Any]:
    cfg = load_config()
    return await sync_hub.get_calendars(
        cfg,
        force_refresh=refresh,
        include_meta=includeMeta,
        include_icloud=icloud,
    )


@app.post("/api/v1/calendar/calendars", status_code=201, tags=["calendar"])
async def create_google_calendar(payload: GoogleCalendarCreatePayload) -> dict[str, Any]:
    cfg = load_config()
    try:
        res = await gcal.create_calendar(
            account=payload.account,
            summary=payload.name,
            description=payload.description,
            color=payload.color,
            tz_name=cfg["timezone"],
            client_id=cfg["google_client_id"],
            client_secret=cfg["google_client_secret"],
        )
    except gcal.GoogleCalendarError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    sync_hub.invalidate("calendar", action="calendar_created")
    return res


@app.post("/api/v1/calendar/calendars/subscribe", status_code=201, tags=["calendar"])
async def subscribe_google_calendar(payload: GoogleCalendarSubscribePayload) -> dict[str, Any]:
    cfg = load_config()
    try:
        res = await gcal.subscribe_calendar(
            account=payload.account,
            calendar_id=payload.calendarId,
            summary=payload.name,
            color=payload.color,
            client_id=cfg["google_client_id"],
            client_secret=cfg["google_client_secret"],
        )
    except gcal.GoogleCalendarError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    sync_hub.invalidate("calendar", action="calendar_subscribed")
    return res


@app.patch("/api/v1/calendar/calendars/{account}/{calendar_id:path}", tags=["calendar"])
async def update_google_calendar(
    account: str,
    calendar_id: str,
    payload: GoogleCalendarUpdatePayload,
) -> dict[str, Any]:
    if account not in ("work", "personal"):
        raise HTTPException(status_code=400, detail=f"Unknown account '{account}'.")
    cfg = load_config()
    try:
        res = await gcal.update_calendar(
            account=account,
            calendar_id=calendar_id,
            summary=payload.name,
            color=payload.color,
            client_id=cfg["google_client_id"],
            client_secret=cfg["google_client_secret"],
        )
    except gcal.GoogleCalendarError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    sync_hub.invalidate("calendar", action="calendar_updated")
    return res


@app.delete("/api/v1/calendar/calendars/{account}/{calendar_id:path}", tags=["calendar"])
async def delete_google_calendar(
    account: str,
    calendar_id: str,
    permanent: bool = Query(default=False),
) -> dict[str, Any]:
    if account not in ("work", "personal"):
        raise HTTPException(status_code=400, detail=f"Unknown account '{account}'.")
    cfg = load_config()
    try:
        res = await gcal.delete_calendar(
            account=account,
            calendar_id=calendar_id,
            permanent=permanent,
            client_id=cfg["google_client_id"],
            client_secret=cfg["google_client_secret"],
        )
    except gcal.GoogleCalendarError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    sync_hub.invalidate("calendar", action="calendar_deleted")
    return res


@app.get("/api/v1/calendar/events", tags=["calendar"])
async def get_calendar_events(
    start: str | None = Query(default=None),
    end: str | None = Query(default=None),
    accounts: str = Query(default="personal,work"),
    refresh: bool = Query(default=False),
    allCalendars: bool = Query(default=False),
    icloud: bool = Query(default=False),
) -> dict[str, Any]:
    cfg = load_config()
    acct_list = [a.strip() for a in accounts.split(",") if a.strip() in ("personal", "work")]
    default_start, default_end = _default_range(cfg["timezone"], days=7)
    return await sync_hub.get_calendar(
        cfg,
        start_iso=start or default_start,
        end_iso=end or default_end,
        accounts=acct_list or ["personal", "work"],
        force_refresh=refresh,
        all_calendars=allCalendars,
        include_icloud=icloud,
    )


@app.post("/api/v1/calendar/events", status_code=201, tags=["calendar"])
async def create_calendar_event(payload: CalendarEventCreate) -> dict[str, Any]:
    if payload.account == "icloud":
        raise HTTPException(
            status_code=501,
            detail="iCloud calendar events are managed natively via EventKit on Apple devices.",
        )
    if payload.account not in ("work", "personal"):
        raise HTTPException(status_code=400, detail=f"Unknown account '{payload.account}'.")
    cfg = load_config()
    try:
        res = await gcal.create_event(
            account=payload.account,
            summary=payload.summary,
            start=payload.start,
            end=payload.end,
            all_day=payload.allDay,
            location=payload.location,
            description=payload.description,
            tz_name=cfg["timezone"],
            client_id=cfg["google_client_id"],
            client_secret=cfg["google_client_secret"],
            calendar_id=payload.calendarId,
            event_type=payload.eventType,
            out_of_office_properties=payload.outOfOfficeProperties,
        )
    except gcal.GoogleCalendarError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    sync_hub.invalidate("calendar", action="created")
    return res


@app.patch("/api/v1/calendar/events/{account}/{calendar_id}/{event_id}", tags=["calendar"])
async def patch_calendar_event(
    account: str,
    calendar_id: str,
    event_id: str,
    payload: CalendarEventPatch,
) -> dict[str, Any]:
    if account == "icloud":
        raise HTTPException(
            status_code=501,
            detail="iCloud calendar events are managed natively via EventKit on Apple devices.",
        )
    cfg = load_config()
    try:
        res = await gcal.update_event(
            account=account,
            calendar_id=calendar_id,
            event_id=event_id,
            updates=payload.model_dump(exclude_unset=True),
            tz_name=cfg["timezone"],
            client_id=cfg["google_client_id"],
            client_secret=cfg["google_client_secret"],
        )
    except gcal.GoogleCalendarError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    ev_key = f"event:{account}:{event_id}"
    existing_link = timeblocks.get_link(ev_key)
    if existing_link:
        timeblocks.save_link(
            ev_key,
            {
                **existing_link,
                "start": res.get("start") or existing_link.get("start"),
                "end": res.get("end") or existing_link.get("end"),
                "summary": res.get("summary") or existing_link.get("summary"),
            },
        )
    sync_hub.invalidate("calendar", action="updated")
    return res


@app.post("/api/v1/calendar/events/{account}/{calendar_id}/{event_id}/rsvp", tags=["calendar"])
async def rsvp_calendar_event(
    account: str,
    calendar_id: str,
    event_id: str,
    payload: CalendarEventRsvp,
) -> dict[str, Any]:
    if account == "icloud":
        raise HTTPException(
            status_code=501,
            detail="RSVP for iCloud calendar events is handled natively via EventKit on Apple devices.",
        )
    if account not in ("work", "personal"):
        raise HTTPException(status_code=400, detail=f"Unknown account '{account}'.")
    cfg = load_config()
    try:
        res = await gcal.rsvp_event(
            account=account,
            calendar_id=calendar_id,
            event_id=event_id,
            response=payload.response,
            scope=payload.scope,
            client_id=cfg["google_client_id"],
            client_secret=cfg["google_client_secret"],
        )
    except gcal.GoogleCalendarError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    sync_hub.invalidate("calendar", action="rsvp")
    return res


@app.delete("/api/v1/calendar/events/{account}/{calendar_id}/{event_id}", tags=["calendar"])
async def remove_calendar_event(
    account: str,
    calendar_id: str,
    event_id: str,
    scope: str = Query(default="this", pattern="^(this|all)$"),
) -> dict[str, Any]:
    if account == "icloud":
        raise HTTPException(
            status_code=501,
            detail="iCloud calendar events are managed natively via EventKit on Apple devices.",
        )
    cfg = load_config()
    try:
        deleted_id = await gcal.delete_event(
            account=account,
            calendar_id=calendar_id,
            event_id=event_id,
            client_id=cfg["google_client_id"],
            client_secret=cfg["google_client_secret"],
            scope=scope,
        )
    except gcal.GoogleCalendarError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    timeblocks.delete_link(f"event:{account}:{event_id}")
    if deleted_id != event_id:
        timeblocks.delete_link(f"event:{account}:{deleted_id}")
    sync_hub.invalidate("calendar", action="deleted")
    return {"ok": True, "scope": scope, "deletedId": deleted_id}


# ---------- Optional Self-Hosted Reminders (SkyKeep) ----------


@app.get("/api/v1/reminders/health", tags=["reminders"])
async def get_reminders_health(refresh: bool = Query(default=False)) -> dict[str, Any]:
    cfg = load_config()
    return await asyncio.to_thread(_skykeep(cfg).health, force=refresh)


@app.get("/api/v1/reminders", tags=["reminders"])
async def get_reminders(refresh: bool = Query(default=False)) -> dict[str, Any]:
    cfg = load_config()
    try:
        return await sync_hub.get_reminders(cfg, force_refresh=refresh)
    except SkyKeepError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc


@app.post("/api/v1/reminders", status_code=201, tags=["reminders"])
async def create_reminder(payload: ReminderCreate) -> dict[str, Any]:
    cfg = load_config()
    if not str(cfg.get("skykeep_bin") or "").strip():
        raise HTTPException(
            status_code=501,
            detail="Reminders are managed natively via EventKit on Apple devices. Configure optional SkyKeep for self-hosted Web UI support.",
        )
    client = _skykeep(cfg)
    try:
        res = await asyncio.to_thread(
            client.create_reminder,
            title=payload.title,
            list_id=payload.listId,
            due_iso=payload.due,
            all_day=payload.allDay,
            flagged=payload.flagged,
        )
        await _settle_skykeep_reminders(
            client,
            action="created",
            reminder_id=res.get("id"),
            expect_title=res.get("title"),
        )
    except SkyKeepError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    return res


@app.patch("/api/v1/reminders/{reminder_id:path}", tags=["reminders"])
async def patch_reminder(
    reminder_id: str,
    payload: ReminderPatch,
) -> dict[str, Any]:
    cfg = load_config()
    if not str(cfg.get("skykeep_bin") or "").strip():
        raise HTTPException(
            status_code=501,
            detail="Reminders are managed natively via EventKit on Apple devices. Configure optional SkyKeep for self-hosted Web UI support.",
        )
    updates = payload.model_dump(exclude_unset=True)
    edit_kwargs: dict[str, Any] = {}
    edit_fields: dict[str, Any] = {}
    if "title" in updates and updates["title"] is not None:
        edit_kwargs["title"] = updates["title"]
        edit_fields["title"] = updates["title"]
    if "notes" in updates:
        edit_kwargs["notes"] = updates["notes"]
        edit_fields["notes"] = updates["notes"]
    if "due" in updates:
        edit_kwargs["due_iso"] = updates["due"]
        edit_fields["due"] = updates["due"]
    if "allDay" in updates and updates["allDay"] is not None:
        edit_kwargs["all_day"] = updates["allDay"]
        edit_fields["allDay"] = updates["allDay"]
    if "flagged" in updates and updates["flagged"] is not None:
        edit_kwargs["flagged"] = updates["flagged"]
        edit_fields["flagged"] = updates["flagged"]
    if "priority" in updates and updates["priority"] is not None:
        edit_kwargs["priority"] = updates["priority"]
        edit_fields["priority"] = updates["priority"]
    if "listId" in updates and updates["listId"] is not None:
        edit_kwargs["list_id"] = updates["listId"]
        edit_fields["listId"] = updates["listId"]

    has_completed = "completed" in updates and updates["completed"] is not None
    if not edit_kwargs and not has_completed:
        raise HTTPException(
            status_code=400,
            detail="Provide at least one field to update (title, notes, due, allDay, flagged, priority, listId, or completed).",
        )

    client = _skykeep(cfg)
    result: dict[str, Any] = {"id": reminder_id, "source": "skykeep"}
    try:
        if edit_kwargs:
            edit_res = await asyncio.to_thread(client.edit_reminder, reminder_id, **edit_kwargs)
            result.update(edit_res)
            if has_completed:
                await asyncio.to_thread(
                    client.wait_for_reminder_sync,
                    reminder_id,
                    expect_fields=edit_fields,
                    delays=_SKYKEEP_SETTLE_DELAYS,
                )
        if has_completed:
            comp_res = await asyncio.to_thread(client.set_completed, reminder_id, bool(updates["completed"]))
            result.update(comp_res)
        await _settle_skykeep_reminders(
            client,
            action="updated",
            reminder_id=reminder_id,
            expect_completed=bool(updates["completed"]) if has_completed else None,
            expect_fields=None if has_completed else edit_fields,
        )
    except SkyKeepError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    return result


@app.delete("/api/v1/reminders/{reminder_id:path}", tags=["reminders"])
async def delete_reminder(reminder_id: str) -> dict[str, Any]:
    cfg = load_config()
    if not str(cfg.get("skykeep_bin") or "").strip():
        raise HTTPException(
            status_code=501,
            detail="Reminders are managed natively via EventKit on Apple devices. Configure optional SkyKeep for self-hosted Web UI support.",
        )
    client = _skykeep(cfg)
    try:
        res = await asyncio.to_thread(client.delete_reminder, reminder_id)
        await _settle_skykeep_reminders(
            client,
            action="deleted",
            reminder_id=reminder_id,
            expect_deleted=True,
        )
    except SkyKeepError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    for link in timeblocks.list_links(reminder_id=reminder_id):
        if link.get("eventKey"):
            timeblocks.delete_link(str(link["eventKey"]))
    return {"ok": True, **res}


# ---------- Trello ----------


@app.get("/api/v1/trello/boards", tags=["trello"])
async def get_trello_boards(refresh: bool = Query(default=False)) -> dict[str, Any]:
    cfg = load_config()
    try:
        data = await sync_hub.get_trello(cfg, force_refresh=refresh)
        return {"boards": data.get("boards") or []}
    except TrelloError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc


@app.get("/api/v1/trello/cards", tags=["trello"])
async def get_trello_cards(
    boardId: str | None = Query(default=None),
    refresh: bool = Query(default=False),
) -> dict[str, Any]:
    cfg = load_config()
    try:
        return await sync_hub.get_trello(cfg, board_id=boardId, force_refresh=refresh)
    except TrelloError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc


@app.post("/api/v1/trello/cards", status_code=201, tags=["trello"])
async def create_trello_card(payload: TrelloCardCreate) -> dict[str, Any]:
    cfg = load_config()
    try:
        kw_boards = _cached_trello_boards()
        res = await _trello(cfg).create_card(
            name=payload.name,
            id_list=payload.listId,
            desc=payload.desc,
            due=payload.due,
            id_labels=payload.idLabels,
            **({"boards": kw_boards} if kw_boards else {}),
        )
    except TrelloError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    sync_hub.invalidate("trello", action="created")
    return res


@app.patch("/api/v1/trello/cards/{card_id}", tags=["trello"])
async def patch_trello_card(
    card_id: str,
    payload: TrelloCardPatch,
) -> dict[str, Any]:
    updates = payload.model_dump(exclude_unset=True)
    cfg = load_config()
    try:
        kw_boards = _cached_trello_boards()
        res = await _trello(cfg).update_card(
            card_id, updates, **({"boards": kw_boards} if kw_boards else {})
        )
    except TrelloError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    sync_hub.invalidate("trello", action="updated")
    return res


@app.patch("/api/v1/trello/cards/{card_id}/checkItem/{check_item_id}", tags=["trello"])
async def patch_trello_check_item(
    card_id: str,
    check_item_id: str,
    payload: CheckItemPatch,
) -> dict[str, Any]:
    cfg = load_config()
    try:
        res = await _trello(cfg).set_check_item(
            card_id, check_item_id, payload.complete
        )
    except TrelloError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    sync_hub.invalidate("trello", action="updated")
    return res


# ---------- Unified Search ----------


def _search_tokens(raw: str) -> list[str]:
    return [tok for tok in raw.lower().split() if tok]


def _matches_tokens(tokens: list[str], fields: list[Any]) -> bool:
    if not tokens:
        return False
    hay = " ".join(str(f) for f in fields if f).lower()
    if not hay:
        return False
    return all(tok in hay for tok in tokens)


@app.get("/api/v1/search", tags=["search"])
async def unified_search(
    q: str = Query(default="", max_length=200),
    scope: str = Query(default="all", pattern="^(all|events|tasks|notes)$"),
    limit: int = Query(default=30, ge=1, le=100),
) -> dict[str, Any]:
    q_clean = q.strip()
    if not q_clean:
        return {"query": "", "scope": scope, "events": [], "reminders": [], "cards": [], "notes": []}

    cfg = load_config()
    tokens = _search_tokens(q_clean)

    async def _search_events() -> list[dict[str, Any]]:
        if scope not in ("all", "events"):
            return []
        try:
            cals_by_acct: dict[str, list[dict[str, Any]]] = {}
            try:
                cal_payload = await sync_hub.get_calendars(cfg)
                for c in (cal_payload.get("calendars") or []):
                    acct = str(c.get("account") or "")
                    if acct in ("work", "personal"):
                        cals_by_acct.setdefault(acct, []).append(c)
            except Exception:
                pass
            found = await gcal.search_events(
                query=q_clean,
                accounts=["work", "personal"],
                client_id=cfg.get("google_client_id", ""),
                client_secret=cfg.get("google_client_secret", ""),
                calendars_by_account=cals_by_acct or None,
                days_back=180,
                days_ahead=365,
                limit=limit,
            )
            return found[:limit]
        except Exception:
            return []

    async def _search_tasks() -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
        if scope not in ("all", "tasks"):
            return [], []

        async def _get_rem() -> list[dict[str, Any]]:
            try:
                data = await sync_hub.get_reminders(cfg)
                items = data.get("items") or []
                return [
                    r for r in items
                    if _matches_tokens(tokens, [r.get("title"), r.get("notes"), r.get("listTitle")])
                ][:limit]
            except Exception:
                return []

        async def _get_cards() -> list[dict[str, Any]]:
            try:
                data = await sync_hub.get_trello(cfg)
                cards = data.get("cards") or []
                out: list[dict[str, Any]] = []
                for c in cards:
                    fields: list[Any] = [c.get("name"), c.get("desc"), c.get("boardName"), c.get("listName")]
                    for cl in (c.get("checklists") or []):
                        fields.append(cl.get("name"))
                        for ci in (cl.get("items") or []):
                            fields.append(ci.get("name"))
                    if _matches_tokens(tokens, fields):
                        out.append(c)
                        if len(out) >= limit:
                            break
                return out
            except Exception:
                return []

        return await asyncio.gather(_get_rem(), _get_cards())

    async def _search_notes() -> list[dict[str, Any]]:
        if scope not in ("all", "notes"):
            return []
        if not str(cfg.get("obsidian_vault_path") or "").strip():
            return []
        try:
            return await asyncio.to_thread(_obsidian(cfg).search, q_clean, "all", limit)
        except Exception:
            return []

    events, (reminders, cards), notes = await asyncio.gather(
        _search_events(),
        _search_tasks(),
        _search_notes(),
    )
    return {
        "query": q_clean,
        "scope": scope,
        "events": events[:limit],
        "reminders": reminders[:limit],
        "cards": cards[:limit],
        "notes": notes[:limit],
    }


# ---------- Obsidian Vault ----------


@app.get("/api/v1/obsidian/health", tags=["obsidian"])
async def get_obsidian_health() -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "vault_integration")
    return await asyncio.to_thread(_obsidian(cfg).health)


@app.get("/api/v1/obsidian/search", tags=["obsidian"])
async def search_obsidian(
    q: str = Query(default=""),
    scope: str = Query(default="all"),
    limit: int = Query(default=25, ge=1, le=80),
) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "vault_integration")
    results = await asyncio.to_thread(
        _obsidian(cfg).search,
        q,
        scope,
        limit,
    )
    return {"results": results}


@app.get("/api/v1/obsidian/browse", tags=["obsidian"])
async def browse_obsidian(path: str = Query(default="")) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "vault_integration")
    try:
        return await asyncio.to_thread(_obsidian(cfg).browse, path)
    except ObsidianError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc


@app.get("/api/v1/obsidian/note", tags=["obsidian"])
async def get_obsidian_note(path: str = Query(...)) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "vault_integration")
    try:
        return await asyncio.to_thread(_obsidian(cfg).read_note, path)
    except ObsidianError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc


@app.get("/api/v1/obsidian/match", tags=["obsidian"])
async def match_obsidian_event(
    title: str = Query(default=""),
    date: str = Query(default=""),
    itemKey: str | None = Query(default=None),
) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "vault_integration")
    return await asyncio.to_thread(
        _obsidian(cfg).match_for_event,
        title,
        date,
        itemKey,
    )


@app.post("/api/v1/obsidian/prep-note", tags=["obsidian"])
async def create_obsidian_prep_note(payload: ObsidianPrepNoteCreate) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "vault_integration")
    try:
        res = await asyncio.to_thread(
            _obsidian(cfg).create_prep_note,
            title=payload.title,
            date_str=payload.date,
            account=payload.account,
            item_key=payload.itemKey,
        )
    except ObsidianError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    sync_hub.broadcast("obsidian", action="prep_note_created")
    return res


@app.get("/api/v1/eink/brief", tags=["overview"])
async def get_eink_brief() -> dict[str, Any]:
    cfg = load_config()
    tz = ZoneInfo(str(cfg.get("timezone") or "America/Chicago"))
    now = datetime.now(tz)
    start_dt = now
    end_dt = now.replace(hour=23, minute=59, second=59, microsecond=0)

    prefs_state = await asyncio.to_thread(preferences.get_preferences, groups=["hiddenEvents"])
    hidden_keys: set[str] = set()
    for it in prefs_state.get("items") or []:
        if it.get("group") == "hiddenEvents" and it.get("value"):
            hidden_keys.add(str(it.get("key") or ""))

    def _is_hidden_ev(ev: dict[str, Any]) -> bool:
        acct = str(ev.get("account") or "")
        cal_id = str(ev.get("calendarId") or "primary")
        ev_id = str(ev.get("id") or "")
        rec_id = str(ev.get("recurringEventId") or "")
        candidates = (
            f"{acct}/{cal_id}/{ev_id}",
            f"{acct}/{ev_id}",
            f"{acct}/{cal_id}/series:{rec_id}" if rec_id else "",
            f"{acct}/series:{rec_id}" if rec_id else "",
        )
        return any(c and c in hidden_keys for c in candidates)

    cal_res, rem_res, trello_res = await asyncio.gather(
        sync_hub.get_calendar(cfg, start_iso=start_dt.isoformat(), end_iso=end_dt.isoformat(), all_calendars=False),
        sync_hub.get_reminders(cfg),
        sync_hub.get_trello(cfg),
        return_exceptions=True,
    )

    next_events: list[dict[str, Any]] = []
    if isinstance(cal_res, dict):
        raw_evs = sorted(
            cal_res.get("events") or [],
            key=lambda e: str(e.get("start") or ""),
        )
        for ev in raw_evs:
            if len(next_events) >= 3:
                break
            if ev.get("allDay"):
                continue
            if ev.get("eventType") in ("outOfOffice", "workingLocation"):
                continue
            if ev.get("myResponse") == "declined":
                continue
            if ev.get("visibility") == "private":
                continue
            if _is_hidden_ev(ev):
                continue
            s_raw = ev.get("start")
            e_raw = ev.get("end")
            try:
                e_dt = datetime.fromisoformat(str(e_raw).replace("Z", "+00:00")) if e_raw else None
                if e_dt and e_dt.astimezone(tz) <= now:
                    continue
                s_dt = datetime.fromisoformat(str(s_raw).replace("Z", "+00:00")).astimezone(tz) if s_raw else None
                t_str = s_dt.strftime("%H:%M") if s_dt else ""
            except ValueError:
                t_str = ""
            title = " ".join(str(ev.get("summary") or "Untitled").split())[:42]
            next_events.append({
                "time": t_str,
                "title": title,
                "acct": str(ev.get("account") or ""),
            })

    today_str = now.date().isoformat()
    task_pool: list[tuple[bool, str, dict[str, Any]]] = []
    if isinstance(rem_res, dict):
        for r in rem_res.get("items") or []:
            if r.get("completed"):
                continue
            due = str(r.get("due") or "")[:10]
            if not due or due > today_str:
                continue
            overdue = due < today_str
            task_pool.append((
                not overdue,
                due,
                {"title": " ".join(str(r.get("title") or "").split())[:42], "src": "rem", "overdue": overdue},
            ))
    if isinstance(trello_res, dict):
        for c in trello_res.get("cards") or []:
            if c.get("dueComplete") or c.get("closed"):
                continue
            due = str(c.get("due") or "")[:10]
            if not due or due > today_str:
                continue
            overdue = due < today_str
            task_pool.append((
                not overdue,
                due,
                {"title": " ".join(str(c.get("name") or "").split())[:42], "src": "trello", "overdue": overdue},
            ))
    task_pool.sort(key=lambda x: (x[0], x[1]))
    top_tasks = [item for _, _, item in task_pool[:3]]

    return {
        "date": today_str,
        "nextEvents": next_events,
        "topTasks": top_tasks,
        "updatedAt": now.replace(microsecond=0).isoformat(),
    }


@app.get("/api/v1/obsidian/links", tags=["obsidian"])
async def get_obsidian_links(itemKey: str | None = Query(default=None)) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "vault_integration")
    return await asyncio.to_thread(_obsidian(cfg).get_links, itemKey)


@app.post("/api/v1/obsidian/links", tags=["obsidian"])
async def pin_obsidian_link(payload: ObsidianLinkPayload) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "vault_integration")
    try:
        res = await asyncio.to_thread(
            _obsidian(cfg).pin_link,
            payload.itemKey,
            payload.path,
        )
    except ObsidianError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    sync_hub.broadcast("obsidian", action="link_pinned")
    return res


@app.delete("/api/v1/obsidian/links", tags=["obsidian"])
async def unpin_obsidian_link(payload: ObsidianLinkPayload) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "vault_integration")
    try:
        res = await asyncio.to_thread(
            _obsidian(cfg).unpin_link,
            payload.itemKey,
            payload.path,
        )
    except ObsidianError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    sync_hub.broadcast("obsidian", action="link_unpinned")
    return res


@app.post("/api/v1/obsidian/usage", tags=["obsidian"])
async def post_obsidian_usage(payload: ObsidianUsageBatchPayload) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "vault_integration")
    res, stored_any = await asyncio.to_thread(
        obsidian_usage.ingest_usage_events,
        payload.events,
        vault_path=cfg["obsidian_vault_path"],
    )
    if stored_any:
        sync_hub.broadcast_event(
            "obsidian-usage",
            {"cursor": res["cursor"], "epoch": res["epoch"]},
        )
    return res


@app.get("/api/v1/obsidian/usage", tags=["obsidian"])
async def get_obsidian_usage(
    since: str | None = Query(default=None),
    limit: int = Query(default=obsidian_usage.MAX_BATCH_SIZE, ge=1, le=obsidian_usage.MAX_BATCH_SIZE),
) -> dict[str, Any]:
    entitlements.require_pro_feature(load_config(), "vault_integration")
    try:
        return await asyncio.to_thread(
            obsidian_usage.list_usage_events,
            since=since,
            limit=limit,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@app.delete("/api/v1/obsidian/usage", tags=["obsidian"])
async def delete_obsidian_usage() -> dict[str, Any]:
    entitlements.require_pro_feature(load_config(), "vault_integration")
    res = await asyncio.to_thread(obsidian_usage.clear_usage_history)
    sync_hub.broadcast_event(
        "obsidian-usage",
        {"cursor": res["cursor"], "epoch": res["epoch"], "cleared": True},
    )
    return res


# ---------- AI Agent Sidebar (BYOK AI) ----------


@app.get("/api/v1/ai/status", tags=["ai"])
async def get_ai_status(refresh: bool = Query(default=False)) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "ai_assistant")
    return await ai_agent.get_ai_status(cfg, force_refresh=refresh)


@app.post("/api/v1/ai/chat", tags=["ai"])
async def ai_chat_stream(payload: AIChatPayload) -> StreamingResponse:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "ai_assistant")
    gen = ai_agent.stream_agent_chat(
        cfg,
        model=payload.model,
        messages=[m.model_dump() for m in payload.messages],
        context=payload.context,
        sync_hub=sync_hub,
    )
    return StreamingResponse(
        gen,
        media_type="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )


@app.post("/api/v1/ai/actions/execute", tags=["ai"])
async def ai_execute_action(payload: AIActionExecutePayload) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "ai_assistant")
    try:
        result = await ai_agent.execute_proposed_action(
            cfg,
            payload.tool,
            payload.args,
            sync_hub=sync_hub,
            trello_fn=_trello,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    except (gcal.GoogleCalendarError, TrelloError, ObsidianError) as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    return {"ok": True, "tool": payload.tool, "result": result}


@app.get("/api/v1/ai/autoprep/config", tags=["ai"])
async def get_autoprep_settings() -> dict[str, Any]:
    return autoprep.get_autoprep_config()


@app.post("/api/v1/ai/autoprep/config", tags=["ai"])
async def update_autoprep_settings(payload: AutoPrepConfigUpdate) -> dict[str, Any]:
    updates: dict[str, Any] = {}
    if payload.enabled is not None:
        updates["autoprep_enabled"] = bool(payload.enabled)
    if payload.hour is not None:
        updates["autoprep_hour"] = max(0, min(23, int(payload.hour)))
    if payload.model is not None:
        cleaned = payload.model.strip()
        if cleaned:
            updates["autoprep_model"] = cleaned[:160]
        else:
            clear_config_key("autoprep_model")
    if updates:
        save_config_updates(updates)
    return autoprep.get_autoprep_config()


@app.post("/api/v1/ai/autoprep/run", tags=["ai"])
async def run_autoprep_endpoint(payload: AutoPrepRunPayload) -> dict[str, Any]:
    cfg = load_config()
    entitlements.require_pro_feature(cfg, "ai_assistant")
    entitlements.require_pro_feature(cfg, "ai_assistant")
    try:
        return await autoprep.run_autoprep(
            cfg,
            sync_hub=sync_hub,
            dry_run=bool(payload.dryRun),
            target_date=payload.targetDate,
            model=payload.model,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


# ---------- Granola Meetings (Optional Read-Only MCP Sync) ----------


@app.get("/api/v1/auth/granola/start", tags=["granola"])
async def granola_oauth_start(request: Request) -> RedirectResponse:
    cfg = load_config()
    redirect_uri = _resolve_granola_redirect_uri(request, cfg)
    try:
        url = await granola.build_auth_url(redirect_uri)
    except granola.GranolaError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc
    return RedirectResponse(url=url, status_code=302)


@app.get("/api/v1/auth/granola/callback", name="granola_oauth_callback", tags=["granola"])
async def granola_oauth_callback(
    code: str | None = Query(default=None),
    state: str | None = Query(default=None),
    error: str | None = Query(default=None),
) -> RedirectResponse:
    if error:
        return RedirectResponse(url=f"/?auth_error={quote(error[:120], safe='')}", status_code=302)
    if not code or not state:
        raise HTTPException(status_code=400, detail="Missing OAuth code or state.")
    try:
        await granola.exchange_code(code=code, state=state)
    except granola.GranolaError as exc:
        return RedirectResponse(url=f"/?auth_error={quote(str(exc)[:120], safe='')}", status_code=302)
    sync_hub.broadcast("obsidian", action="granola_auth_updated")
    return RedirectResponse(url="/?connected=granola", status_code=302)


@app.post("/api/v1/auth/granola/disconnect", tags=["granola"])
async def granola_oauth_disconnect() -> dict[str, Any]:
    granola.disconnect()
    sync_hub.broadcast("obsidian", action="granola_auth_updated")
    return {"ok": True}


@app.get("/api/v1/granola/config", tags=["granola"])
async def get_granola_settings(request: Request) -> dict[str, Any]:
    cfg = load_config()
    redirect_uri = _resolve_granola_redirect_uri(request, cfg)
    return granola_sync.get_granola_config(redirect_uri)


@app.post("/api/v1/granola/config", tags=["granola"])
async def update_granola_settings(payload: GranolaConfigUpdate, request: Request) -> dict[str, Any]:
    updates: dict[str, Any] = {}
    if payload.syncEnabled is not None:
        updates["granola_sync_enabled"] = bool(payload.syncEnabled)
    if payload.syncMode is not None:
        mode = payload.syncMode.strip().lower()
        if mode not in ("condense", "merge"):
            raise HTTPException(status_code=400, detail="syncMode must be 'condense' or 'merge'.")
        updates["granola_sync_mode"] = mode
    if payload.createIfMissing is not None:
        updates["granola_create_if_missing"] = bool(payload.createIfMissing)
    if payload.lookbackDays is not None:
        updates["granola_lookback_days"] = max(1, min(30, int(payload.lookbackDays)))
    if payload.redirectUri is not None:
        cleaned_uri = payload.redirectUri.strip()
        if cleaned_uri:
            updates["granola_redirect_uri"] = cleaned_uri
        else:
            clear_config_key("granola_redirect_uri")
    cfg = save_config_updates(updates) if updates else load_config()
    redirect_uri = _resolve_granola_redirect_uri(request, cfg)
    return granola_sync.get_granola_config(redirect_uri)


@app.post("/api/v1/granola/sync", tags=["granola"])
async def run_granola_sync_endpoint(payload: GranolaSyncPayload) -> dict[str, Any]:
    cfg = load_config()
    try:
        return await granola_sync.run_granola_sync(
            cfg,
            sync_hub=sync_hub,
            dry_run=bool(payload.dryRun),
            lookback_days=payload.lookbackDays,
            force=bool(payload.force),
        )
    except granola.GranolaError as exc:
        raise HTTPException(status_code=exc.status_code, detail=str(exc)) from exc


# ---------- Frontend Static Bundle (disable with LUMETTO_SERVE_WEB=0) ----------

if SERVE_WEB:
    if (WEB_DIR / "js").exists():
        app.mount("/js", StaticFiles(directory=str(WEB_DIR / "js")), name="js")

    @app.get("/", include_in_schema=False)
    async def index() -> FileResponse:
        return FileResponse(WEB_DIR / "index.html", headers={"Cache-Control": "no-cache"})

    @app.get("/styles.css", include_in_schema=False)
    async def styles() -> FileResponse:
        return FileResponse(WEB_DIR / "styles.css", media_type="text/css", headers={"Cache-Control": "no-cache"})

    @app.get("/{filename:path}", include_in_schema=False)
    async def static_fallback(filename: str):
        if filename == "api" or filename.startswith("api/"):
            return JSONResponse({"detail": "Not found."}, status_code=404)
        if filename.startswith((".", "bin/", "server/", "tests/", "scripts/")):
            return JSONResponse({"error": "forbidden"}, status_code=403)
        target = (WEB_DIR / filename).resolve()
        try:
            target.relative_to(WEB_DIR.resolve())
        except ValueError:
            return JSONResponse({"error": "forbidden"}, status_code=403)
        if target.is_file():
            return FileResponse(target)
        return FileResponse(WEB_DIR / "index.html", headers={"Cache-Control": "no-cache"})
