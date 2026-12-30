from __future__ import annotations

import asyncio
import json
import time
import uuid
from datetime import datetime, timedelta, timezone
from typing import Any, AsyncIterator
from zoneinfo import ZoneInfo

import httpx

from server import config, preferences, timeblocks
from server.http_client import get_http_client
from server.integrations import gcal
from server.integrations.obsidian import ObsidianClient, ObsidianError, extract_relevant_excerpt
from server.integrations.trello import TrelloClient, TrelloError

MAX_TOOL_ROUNDS = 8
MAX_TOOL_RESULT_CHARS = 8000
MODELS_CACHE_TTL_SECONDS = 60.0

_models_cache: tuple[float, str, list[dict[str, Any]]] | None = None

PROPOSE_TOOLS = {
    "propose_create_event",
    "propose_delete_event",
    "propose_create_trello_card",
    "propose_create_prep_note",
}

AGENT_TOOLS: list[dict[str, Any]] = [
    {
        "type": "function",
        "function": {
            "name": "get_calendar_events",
            "description": "List calendar events between start and end ISO timestamps.",
            "parameters": {
                "type": "object",
                "properties": {
                    "start": {"type": "string"},
                    "end": {"type": "string"},
                },
                "required": ["start", "end"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "find_free_slots",
            "description": "Find open calendar slots across enabled calendars.",
            "parameters": {
                "type": "object",
                "properties": {
                    "days": {"type": "integer"},
                    "duration_minutes": {"type": "integer"},
                    "work_start": {"type": "integer"},
                    "work_end": {"type": "integer"},
                },
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "list_trello_cards",
            "description": "List open Trello cards across configured boards.",
            "parameters": {"type": "object", "properties": {}},
        },
    },
    {
        "type": "function",
        "function": {
            "name": "search_obsidian",
            "description": "Search the configured Obsidian / Markdown vault.",
            "parameters": {
                "type": "object",
                "properties": {
                    "query": {"type": "string"},
                    "scope": {"type": "string", "enum": ["all", "meetings", "notes"]},
                    "limit": {"type": "integer"},
                },
                "required": ["query"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "read_obsidian_note",
            "description": "Read a note from the configured Markdown vault by relative path.",
            "parameters": {
                "type": "object",
                "properties": {
                    "path": {"type": "string"},
                    "query": {"type": "string"},
                },
                "required": ["path"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "propose_create_event",
            "description": "Propose creating a Google Calendar event (requires explicit user approval).",
            "parameters": {
                "type": "object",
                "properties": {
                    "account": {"type": "string", "enum": ["work", "personal"]},
                    "summary": {"type": "string"},
                    "start": {"type": "string"},
                    "end": {"type": "string"},
                    "location": {"type": "string"},
                    "description": {"type": "string"},
                },
                "required": ["account", "summary", "start", "end"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "propose_delete_event",
            "description": "Propose deleting a Google Calendar event (requires explicit user approval).",
            "parameters": {
                "type": "object",
                "properties": {
                    "account": {"type": "string", "enum": ["work", "personal"]},
                    "calendar_id": {"type": "string"},
                    "event_id": {"type": "string"},
                    "summary": {"type": "string"},
                },
                "required": ["account", "event_id"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "propose_create_trello_card",
            "description": "Propose creating a Trello card (requires explicit user approval).",
            "parameters": {
                "type": "object",
                "properties": {
                    "list_id": {"type": "string"},
                    "name": {"type": "string"},
                    "desc": {"type": "string"},
                    "due": {"type": "string"},
                },
                "required": ["list_id", "name"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "propose_create_prep_note",
            "description": "Propose creating a meeting prep Markdown note (requires explicit user approval).",
            "parameters": {
                "type": "object",
                "properties": {
                    "title": {"type": "string"},
                    "date": {"type": "string"},
                    "account": {"type": "string", "enum": ["work", "personal"]},
                    "item_key": {"type": "string"},
                    "body": {
                        "type": "string",
                        "description": (
                            "Streamlined Markdown prep body (no frontmatter, no H1 title): "
                            "one-line header (`<Topic>: <day>, <start–end>, with <first names>`), "
                            "`Goal: <one sentence>`, 3–6 numbered agenda items (1–2 sentences each, "
                            "optional `(X min)` budgets, key questions folded inline), and optional "
                            "`Good to know:` with 2–4 ultra-short bullets at the bottom. "
                            "Target ~150–250 words; do not add separate `## Context`, `## Key Questions`, "
                            "or speculative pre-meeting `## Action Items` sections."
                        ),
                    },
                },
                "required": ["title", "date", "body"],
            },
        },
    },
]


def invalidate_models_cache() -> None:
    global _models_cache
    _models_cache = None


def _normalize_proxy_base(raw: str | None) -> str:
    base = (raw or "https://api.openai.com/v1").strip().rstrip("/")
    if not base.endswith("/v1") and "openai" not in base.lower() and not base.endswith("/models"):
        return f"{base}/v1"
    return base


def _classify_model_provider(model_id: str, owned_by: str = "") -> str:
    low = f"{model_id} {owned_by}".lower()
    if "claude" in low or "anthropic" in low:
        return "anthropic"
    if "gpt" in low or "o1" in low or "o3" in low or "o4" in low or "openai" in low:
        return "openai"
    return "custom"


def _truncate_json(obj: Any) -> str:
    text = json.dumps(obj, ensure_ascii=False, default=str)
    if len(text) <= MAX_TOOL_RESULT_CHARS:
        return text
    return text[:MAX_TOOL_RESULT_CHARS] + "...(truncated)"


def _sse(event: str, data: dict[str, Any]) -> str:
    return f"event: {event}\ndata: {json.dumps(data, ensure_ascii=False)}\n\n"


def _build_system_prompt(cfg: dict[str, Any], context: dict[str, Any] | None = None) -> str:
    acct_meta = config.get_account_meta(cfg)
    tz_name = str(cfg.get("timezone") or "UTC")
    work_desc = acct_meta["work"]["label"]
    if acct_meta["work"]["email"]:
        work_desc += f" ({acct_meta['work']['email']})"
    pers_desc = acct_meta["personal"]["label"]
    if acct_meta["personal"]["email"]:
        pers_desc += f" ({acct_meta['personal']['email']})"
    now_local = datetime.now(ZoneInfo(tz_name)).isoformat(timespec="minutes")
    lines = [
        "You are Lumetto AI, a concise personal scheduling and planning assistant.",
        f"Current local time ({tz_name}): {now_local}",
        f"Calendar accounts: {work_desc} [key: 'work'] and {pers_desc} [key: 'personal'].",
        "Use read-only tools freely in parallel. For any write action, use the propose_* tools so the user approves it explicitly.",
        "When drafting a meeting prep note with propose_create_prep_note, keep it brief and scannable (~150–250 words, no frontmatter or H1): one-line header + `Goal:`, 3–6 numbered agenda items with time budgets and questions folded inline, and optional short `Good to know:` bullets at the bottom — no verbose `## Context`, `## Key Questions`, or pre-meeting `## Action Items` sections.",
    ]
    if isinstance(context, dict) and context:
        lines.append(f"Current UI context: {json.dumps(context, ensure_ascii=False)[:1000]}")
    return "\n".join(lines)


async def fetch_proxy_models(
    cfg: dict[str, Any],
    *,
    force_refresh: bool = False,
) -> tuple[list[dict[str, Any]], bool, str | None]:
    global _models_cache
    provider = str(cfg.get("ai_provider") or "openai").strip().lower()
    api_key = str(cfg.get("ai_api_key") or "").strip()
    base = _normalize_proxy_base(cfg.get("ai_api_base_url"))
    if provider != "ollama" and not api_key:
        return [], False, "Configure an AI API key (or choose Ollama) in Settings."
    if not force_refresh and _models_cache:
        ts, cached_base, items = _models_cache
        if cached_base == base and (time.time() - ts) < MODELS_CACHE_TTL_SECONDS:
            return items, True, None

    if provider == "anthropic":
        items = [
            {"id": "claude-sonnet-4-5", "ownedBy": "anthropic", "provider": "anthropic"},
            {"id": "claude-opus-4-1", "ownedBy": "anthropic", "provider": "anthropic"},
            {"id": "claude-3-5-haiku-latest", "ownedBy": "anthropic", "provider": "anthropic"},
        ]
        _models_cache = (time.time(), base, items)
        return items, True, None

    headers: dict[str, str] = {"Accept": "application/json"}
    if api_key:
        headers["Authorization"] = f"Bearer {api_key}"
    try:
        client = get_http_client()
        resp = await client.get(f"{base}/models", headers=headers, timeout=10.0)
        if resp.status_code >= 400:
            return [], False, f"AI endpoint returned {resp.status_code}"
        raw = resp.json()
    except (httpx.HTTPError, ValueError) as exc:
        return [], False, f"Could not reach AI endpoint: {type(exc).__name__}"

    items = []
    for m in raw.get("data") or []:
        if not isinstance(m, dict) or not m.get("id"):
            continue
        mid = str(m["id"])
        owned = str(m.get("owned_by") or "")
        items.append({"id": mid, "ownedBy": owned, "provider": _classify_model_provider(mid, owned)})
    items.sort(key=lambda x: x["id"])
    _models_cache = (time.time(), base, items)
    return items, True, None


async def get_ai_status(cfg: dict[str, Any], *, force_refresh: bool = False) -> dict[str, Any]:
    provider = str(cfg.get("ai_provider") or "openai").strip().lower()
    api_key = str(cfg.get("ai_api_key") or "").strip()
    configured = bool(api_key or provider == "ollama")
    models, reachable, err = await fetch_proxy_models(cfg, force_refresh=force_refresh) if configured else ([], False, None)
    return {
        "configured": configured,
        "provider": provider,
        "baseUrl": _normalize_proxy_base(cfg.get("ai_api_base_url")),
        "reachable": reachable,
        "defaultModel": str(cfg.get("ai_default_model") or "").strip(),
        "models": models,
        "error": err,
    }


async def _run_read_tool(
    name: str,
    args: dict[str, Any],
    cfg: dict[str, Any],
    sync_hub: Any,
) -> tuple[str, dict[str, Any]]:
    if name == "get_calendar_events":
        start_iso = str(args.get("start") or "")
        end_iso = str(args.get("end") or "")
        data = await sync_hub.get_calendar(cfg, start_iso=start_iso, end_iso=end_iso, all_calendars=True)
        evs = [
            {
                "id": e.get("id"),
                "account": e.get("account"),
                "calendarId": e.get("calendarId"),
                "summary": e.get("summary"),
                "start": e.get("start"),
                "end": e.get("end"),
                "allDay": bool(e.get("allDay")),
                "location": e.get("location") or "",
            }
            for e in (data.get("events") or [])[:80]
        ]
        return f"Read {len(evs)} events", {"events": evs, "errors": data.get("errors") or {}}

    if name == "find_free_slots":
        tz = ZoneInfo(str(cfg.get("timezone") or "UTC"))
        now = datetime.now(tz)
        days = max(1, min(14, int(args.get("days") or 5)))
        dur = max(15, min(240, int(args.get("duration_minutes") or 60)))
        ws = max(0, min(23, int(args.get("work_start") or 9)))
        we = max(ws + 1, min(24, int(args.get("work_end") or 16)))
        end = now + timedelta(days=days)
        cal = await sync_hub.get_calendar(cfg, start_iso=now.isoformat(), end_iso=end.isoformat(), all_calendars=True)
        prefs_state = preferences.get_preferences(groups=["calendars"])
        busy = timeblocks.filter_busy_calendar_events(cal.get("events") or [], prefs_state.get("items") or [])
        slots = timeblocks.find_free_slots(
            busy,
            now=now,
            days=days,
            duration_minutes=dur,
            work_start_hour=ws,
            work_end_hour=we,
            buffer_minutes=15,
            timezone_name=str(cfg.get("timezone") or "UTC"),
        )
        return f"Found {len(slots)} slots", {"slots": slots[:15]}

    if name == "list_trello_cards":
        data = await sync_hub.get_trello(cfg)
        cards = [
            {
                "id": c.get("id"),
                "name": c.get("name"),
                "listId": c.get("listId"),
                "listName": c.get("listName"),
                "boardName": c.get("boardName"),
                "due": c.get("due"),
            }
            for c in (data.get("cards") or [])[:60]
        ]
        return f"Listed {len(cards)} cards", {"cards": cards}

    if name == "search_obsidian":
        vault = str(cfg.get("obsidian_vault_path") or "").strip()
        if not vault:
            return "Vault not configured", {"error": "No vault path configured."}
        client = ObsidianClient(vault, cfg.get("obsidian_vault_name") or "Vault")
        limit = max(1, min(20, int(args.get("limit") or 8)))
        scope = str(args.get("scope") or "all")
        results = await asyncio.to_thread(client.search, str(args.get("query") or ""), scope, limit)
        slim = [
            {"relPath": r.get("relPath") or r.get("path"), "title": r.get("title"), "snippet": (r.get("snippet") or "")[:240]}
            for r in results
        ]
        return f"Searched vault ({len(slim)} hits)", {"results": slim}

    if name == "read_obsidian_note":
        vault = str(cfg.get("obsidian_vault_path") or "").strip()
        if not vault:
            return "Vault not configured", {"error": "No vault path configured."}
        client = ObsidianClient(vault, cfg.get("obsidian_vault_name") or "Vault")
        rel_path = str(args.get("path") or "").strip()
        query = str(args.get("query") or "").strip()
        try:
            note = await asyncio.to_thread(client.read_note, rel_path)
            full_content = str(note.get("content") or note.get("markdown") or "")
            content = extract_relevant_excerpt(full_content, query=query or None, max_chars=6000)
            return "Read vault note", {"path": rel_path, "title": note.get("title"), "content": content, "truncated": len(full_content) > len(content)}
        except ObsidianError as exc:
            return "Vault note unavailable", {"error": str(exc)}

    return f"Unknown tool: {name}", {"error": f"Unknown read tool '{name}'."}


async def stream_agent_chat(
    cfg: dict[str, Any],
    *,
    model: str,
    messages: list[dict[str, Any]],
    context: dict[str, Any] | None = None,
    sync_hub: Any = None,
) -> AsyncIterator[str]:
    provider = str(cfg.get("ai_provider") or "openai").strip().lower()
    api_key = str(cfg.get("ai_api_key") or "").strip()
    if provider != "ollama" and not api_key:
        yield _sse("error", {"message": "AI API key is not configured. Open Settings -> AI Provider."})
        return
    if provider == "anthropic":
        headers = {
            "x-api-key": api_key,
            "anthropic-version": "2023-06-01",
            "Content-Type": "application/json",
        }
        system = _build_system_prompt(cfg, context)
        anth_tools = [
            {
                "name": t["function"]["name"],
                "description": t["function"]["description"],
                "input_schema": t["function"]["parameters"],
            }
            for t in AGENT_TOOLS
        ]
        anth_msgs: list[dict[str, Any]] = [
            {"role": m["role"], "content": str(m.get("content") or "")}
            for m in messages
            if m.get("role") in ("user", "assistant")
        ]
        base = _normalize_proxy_base(cfg.get("ai_api_base_url"))
        client = get_http_client()
        for _round in range(MAX_TOOL_ROUNDS):
            try:
                resp = await client.post(
                    f"{base}/messages",
                    headers=headers,
                    json={
                        "model": model,
                        "max_tokens": 2048,
                        "system": system,
                        "messages": anth_msgs,
                        "tools": anth_tools,
                    },
                    timeout=90.0,
                )
                if resp.status_code >= 400:
                    yield _sse("error", {"message": f"Anthropic API error ({resp.status_code})."})
                    return
                blocks = (resp.json() or {}).get("content") or []
            except (httpx.HTTPError, ValueError) as exc:
                yield _sse("error", {"message": f"Anthropic request failed: {type(exc).__name__}"})
                return

            text_parts = [
                str(b.get("text") or "")
                for b in blocks
                if isinstance(b, dict) and b.get("type") == "text"
            ]
            tool_uses = [
                b for b in blocks if isinstance(b, dict) and b.get("type") == "tool_use"
            ]
            text = "".join(text_parts)
            if text:
                yield _sse("delta", {"text": text})
            if not tool_uses:
                yield _sse("done", {"ok": True})
                return

            anth_msgs.append({"role": "assistant", "content": blocks})
            prepared_a: list[tuple[str, str, dict[str, Any]]] = []
            read_indices_a: list[int] = []
            for idx, tu in enumerate(tool_uses):
                cid = str(tu.get("id") or uuid.uuid4().hex[:8])
                fn_name = str(tu.get("name") or "")
                parsed = tu.get("input") if isinstance(tu.get("input"), dict) else {}
                prepared_a.append((cid, fn_name, parsed))
                if fn_name not in PROPOSE_TOOLS:
                    read_indices_a.append(idx)

            read_results_a: dict[int, tuple[str, dict[str, Any]]] = {}
            if read_indices_a:
                async def _exec_a(i: int) -> tuple[int, tuple[str, dict[str, Any]]]:
                    _, n, a = prepared_a[i]
                    return i, await _run_read_tool(n, a, cfg, sync_hub)
                for i, out in await asyncio.gather(*[_exec_a(i) for i in read_indices_a]):
                    read_results_a[i] = out

            tool_results_content: list[dict[str, Any]] = []
            for idx, (cid, fn_name, parsed) in enumerate(prepared_a):
                if fn_name in PROPOSE_TOOLS:
                    yield _sse("action", {"id": uuid.uuid4().hex[:8], "tool": fn_name, "args": parsed})
                    tool_results_content.append(
                        {
                            "type": "tool_result",
                            "tool_use_id": cid,
                            "content": json.dumps({"queued": True, "awaitingApproval": True}),
                        }
                    )
                else:
                    label, res_obj = read_results_a[idx]
                    yield _sse("tool", {"name": fn_name, "label": label})
                    tool_results_content.append(
                        {
                            "type": "tool_result",
                            "tool_use_id": cid,
                            "content": _truncate_json(res_obj),
                        }
                    )
            anth_msgs.append({"role": "user", "content": tool_results_content})

        yield _sse("done", {"ok": True})
        return

    base = _normalize_proxy_base(cfg.get("ai_api_base_url"))
    headers = {"Content-Type": "application/json", "Accept": "application/json"}
    if api_key:
        headers["Authorization"] = f"Bearer {api_key}"
    conv: list[dict[str, Any]] = [{"role": "system", "content": _build_system_prompt(cfg, context)}]
    for m in messages:
        if m.get("role") in ("user", "assistant"):
            conv.append({"role": m["role"], "content": str(m.get("content") or "")})

    client = get_http_client()
    for _round in range(MAX_TOOL_ROUNDS):
        try:
            resp = await client.post(
                f"{base}/chat/completions",
                headers=headers,
                json={"model": model, "messages": conv, "tools": AGENT_TOOLS, "tool_choice": "auto", "stream": False},
                timeout=90.0,
            )
            if resp.status_code >= 400:
                yield _sse("error", {"message": f"Model request failed ({resp.status_code})."})
                return
            msg = ((resp.json() or {}).get("choices") or [{}])[0].get("message") or {}
        except (httpx.HTTPError, ValueError) as exc:
            yield _sse("error", {"message": f"AI request failed: {type(exc).__name__}"})
            return

        text = str(msg.get("content") or "")
        tool_calls = msg.get("tool_calls") or []
        if not tool_calls:
            if text:
                yield _sse("delta", {"text": text})
            yield _sse("done", {"ok": True})
            return

        if text:
            yield _sse("delta", {"text": text})
        conv.append({"role": "assistant", "content": text or None, "tool_calls": tool_calls})
        prepared: list[tuple[str, str, dict[str, Any]]] = []
        read_indices: list[int] = []
        for idx, tc in enumerate(tool_calls):
            fn = tc.get("function") or {}
            fn_name = str(fn.get("name") or "")
            cid = str(tc.get("id") or uuid.uuid4().hex[:8])
            try:
                parsed = json.loads(fn.get("arguments") or "{}")
                if not isinstance(parsed, dict):
                    parsed = {}
            except ValueError:
                parsed = {}
            prepared.append((cid, fn_name, parsed))
            if fn_name not in PROPOSE_TOOLS:
                read_indices.append(idx)

        read_results: dict[int, tuple[str, dict[str, Any]]] = {}
        if read_indices:
            async def _exec(i: int) -> tuple[int, tuple[str, dict[str, Any]]]:
                _, n, a = prepared[i]
                return i, await _run_read_tool(n, a, cfg, sync_hub)
            for i, out in await asyncio.gather(*[_exec(i) for i in read_indices]):
                read_results[i] = out

        for idx, (cid, fn_name, parsed) in enumerate(prepared):
            if fn_name in PROPOSE_TOOLS:
                yield _sse("action", {"id": uuid.uuid4().hex[:8], "tool": fn_name, "args": parsed})
                conv.append({"role": "tool", "tool_call_id": cid, "content": json.dumps({"queued": True, "awaitingApproval": True})})
            else:
                label, res_obj = read_results[idx]
                yield _sse("tool", {"name": fn_name, "label": label})
                conv.append({"role": "tool", "tool_call_id": cid, "content": _truncate_json(res_obj)})

    yield _sse("done", {"ok": True})


async def execute_proposed_action(
    cfg: dict[str, Any],
    tool: str,
    args: dict[str, Any],
    *,
    sync_hub: Any,
    trello_fn: Any = None,
) -> dict[str, Any]:
    if tool == "propose_create_event":
        acct = str(args.get("account") or "work")
        ev = await gcal.create_event(
            account=acct,
            summary=str(args.get("summary") or "Untitled"),
            start=str(args.get("start") or ""),
            end=str(args.get("end") or ""),
            location=str(args.get("location") or ""),
            description=str(args.get("description") or ""),
            client_id=cfg["google_client_id"],
            client_secret=cfg["google_client_secret"],
        )
        sync_hub.invalidate("calendar", action="event_created")
        return {"ok": True, "event": ev}

    if tool == "propose_delete_event":
        acct = str(args.get("account") or "work")
        cal_id = str(args.get("calendar_id") or "primary")
        ev_id = str(args.get("event_id") or "")
        await gcal.delete_event(
            account=acct,
            calendar_id=cal_id,
            event_id=ev_id,
            client_id=cfg["google_client_id"],
            client_secret=cfg["google_client_secret"],
        )
        timeblocks.delete_link(f"{acct}:{ev_id}")
        sync_hub.invalidate("calendar", action="event_deleted")
        return {"ok": True, "deleted": ev_id}

    if tool == "propose_create_trello_card":
        client = trello_fn(cfg) if trello_fn else TrelloClient(cfg["trello_api_key"], cfg["trello_token"])
        card = await client.create_card(
            name=str(args.get("name") or "Untitled"),
            list_id=str(args.get("list_id") or ""),
            desc=str(args.get("desc") or ""),
            due=args.get("due"),
        )
        sync_hub.invalidate("trello", action="card_created")
        return {"ok": True, "card": card}

    if tool == "propose_create_prep_note":
        vault = str(cfg.get("obsidian_vault_path") or "").strip()
        if not vault:
            raise ObsidianError("No Markdown vault path configured.", status_code=400)
        obs = ObsidianClient(vault, cfg.get("obsidian_vault_name") or "Vault")
        res = await asyncio.to_thread(
            obs.create_prep_note,
            title=str(args.get("title") or "Meeting Prep"),
            date_str=str(args.get("date") or ""),
            account=str(args.get("account") or "work"),
            item_key=args.get("item_key"),
            body=str(args.get("body") or ""),
        )
        sync_hub.broadcast("obsidian", action="prep_note_created")
        return {"ok": True, **res}

    raise ValueError(f"Unsupported action tool: {tool}")
