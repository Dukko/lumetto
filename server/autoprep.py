from __future__ import annotations

import asyncio
import json
from datetime import date, datetime, timedelta, timezone
from typing import Any
from zoneinfo import ZoneInfo

from server import config
from server.http_client import get_http_client
from server.integrations import ai_agent
from server.integrations.obsidian import ObsidianClient, _safe_filename_title

MAX_MEETINGS_PER_RUN = 12
MAX_AUTOPREP_TOOL_ROUNDS = 8

_run_lock = asyncio.Lock()
_running = False

READ_TOOLS = [
    t for t in ai_agent.AGENT_TOOLS
    if t.get("function", {}).get("name") not in ai_agent.PROPOSE_TOOLS
]


def resolve_target_date(now: datetime, scheduled_hour: int) -> date:
    if scheduled_hour >= 12:
        return (now + timedelta(days=1)).date()
    return now.date()


def _event_local_date(ev: dict[str, Any], tz: ZoneInfo) -> date | None:
    dt = config.parse_iso(ev.get("start"), default_tz=tz)
    return dt.astimezone(tz).date() if dt else None


def _expected_rel_path(title: str, day_str: str) -> str:
    return f"Meeting Notes/{day_str} {_safe_filename_title(title)}.md"


def _classify_event(
    ev: dict[str, Any],
    *,
    linked_timeblock_keys: set[str],
    pinned_links: dict[str, list[str]],
    existing_note_paths: set[str],
    processed_keys: dict[str, Any],
    target_day_str: str,
) -> tuple[bool, str | None]:
    if ev.get("account") != "work":
        return False, "not_work"
    if ev.get("allDay"):
        return False, "all_day"
    if ev.get("eventType") in ("outOfOffice", "workingLocation", "focusTime"):
        return False, "non_meeting_type"
    if ev.get("isLumettoMirror"):
        return False, "mirror_block"
    if ev.get("transparency") == "transparent":
        return False, "transparent"
    if ev.get("myResponse") == "declined":
        return False, "declined"
    if ev.get("readOnly"):
        return False, "read_only"
    ev_id = str(ev.get("id") or "").strip()
    summary = str(ev.get("summary") or "").strip()
    if not ev_id or not summary or not ev.get("start") or not ev.get("end"):
        return False, "incomplete"
    item_key = f"event:work:{ev_id}"
    if item_key in linked_timeblock_keys:
        return False, "timeblock"
    proc_key = f"work:{ev_id}@{target_day_str}"
    if proc_key in processed_keys:
        return False, "already_prepped"
    if pinned_links.get(item_key):
        return False, "already_pinned"
    rel_path = _expected_rel_path(summary, target_day_str)
    if rel_path in existing_note_paths:
        return False, "note_exists"
    return True, None


async def _resolve_model(cfg: dict[str, Any], override_model: str | None = None) -> str:
    for cand in (override_model, cfg.get("autoprep_model"), cfg.get("ai_default_model")):
        val = str(cand or "").strip()
        if val:
            return val
    models, _reachable, err = await ai_agent.fetch_proxy_models(cfg)
    if not models:
        raise ValueError(err or "No AI model configured or available from your AI provider.")
    for m in models:
        if ai_agent._classify_model_provider(m["id"], m.get("ownedBy", "")) == "anthropic":
            return m["id"]
    return models[0]["id"]


def _format_meeting_window(start_raw: Any, end_raw: Any, tz_name: str) -> tuple[str, int | None]:
    start_s = str(start_raw or "").strip()
    end_s = str(end_raw or "").strip()
    # Skip all-day YYYY-MM-DD values (no clock time to display).
    if not start_s or not end_s or (len(start_s) == 10 and start_s[4] == "-"):
        return "", None
    try:
        tz = ZoneInfo(tz_name)
    except Exception:
        tz = ZoneInfo("UTC")
    start_dt = config.parse_iso(start_s, default_tz=tz)
    end_dt = config.parse_iso(end_s, default_tz=tz)
    if not start_dt or not end_dt:
        return "", None
    start_local = start_dt.astimezone(tz)
    end_local = end_dt.astimezone(tz)
    duration_min = int(round((end_local - start_local).total_seconds() / 60.0))
    if duration_min <= 0:
        return "", None

    def _fmt_time(dt: datetime) -> str:
        return dt.strftime("%I:%M %p").lstrip("0")

    return f"{_fmt_time(start_local)} – {_fmt_time(end_local)}", duration_min


def _build_autoprep_prompt(
    ev: dict[str, Any],
    target_day_str: str,
    tz_name: str,
    dossier: dict[str, Any] | None = None,
) -> tuple[str, str]:
    system = (
        f"You are preparing a brief, scannable meeting prep note for a Work meeting on {target_day_str} ({tz_name}).\n"
        "Use the read-only tools to gather relevant context from the user's Markdown vault, calendar, and tasks.\n"
        "Batch independent tool calls in parallel and avoid repeating searches.\n"
        "When ready, output ONLY the streamlined Markdown prep note body (no YAML frontmatter, no H1 `# ` title heading, no preamble, no closing remarks):\n"
        "1. First line: one compact header line: `<Topic>: <day>, <start–end>, with <first names>`.\n"
        "2. Next line: `Goal: <single sentence on what to walk out of the meeting with.>`\n"
        "3. Blank line, then a short numbered agenda (`1.` through `6.` max, typically 3–6 items):\n"
        "   - Keep each item to 1–2 plain, conversational sentences.\n"
        "   - Add a brief `(X min)` time budget matching the meeting's actual duration when known.\n"
        "   - Fold the key question(s) directly into the agenda item they belong to — do NOT dump questions into a separate section.\n"
        "4. Optional `Good to know:` at the bottom (omit if nothing truly essential):\n"
        "   - 2–4 ultra-short single-line bullets (hard dates, ticket IDs, prior decision, or parallel constraint).\n"
        "   - Do NOT repeat points already in the agenda or write multi-sentence paragraphs.\n"
        "Style & length rules:\n"
        "- Do NOT include separate `## Context`, `## Key Questions`, or speculative pre-meeting `## Action Items` sections.\n"
        "- Write in plain, direct, conversational prose; target ~150–250 words total (hard cap ~300 words).\n"
        "- Stay strictly factual to the provided calendar/vault/task context; never invent names, tickets, dates, or decisions.\n"
        "- If no prior notes or emails are found, keep the agenda practical and concise based on the meeting title and description."
    )
    window, duration_min = _format_meeting_window(ev.get("start"), ev.get("end"), tz_name)
    lines = [
        f"Meeting: {ev.get('summary')}",
        f"Date: {target_day_str}",
    ]
    if window and duration_min is not None:
        lines.append(f"Time: {window} ({duration_min} min)")
    lines.extend([
        f"Start: {ev.get('start')}",
        f"End: {ev.get('end')}",
    ])
    if ev.get("location"):
        lines.append(f"Location: {ev['location']}")
    if isinstance(ev.get("attendees"), list) and ev["attendees"]:
        names = [
            str(a.get("name") or a.get("email") or "").strip()
            for a in ev["attendees"][:12]
            if isinstance(a, dict)
        ]
        names = [n for n in names if n]
        if names:
            lines.append(f"Attendees: {', '.join(names)}")
    if ev.get("description"):
        desc = " ".join(str(ev["description"]).split())[:600]
        if desc:
            lines.append(f"Description: {desc}")
    if dossier and dossier.get("matched"):
        lines.append("")
        lines.append("Candidate Dossier:")
        lines.append(
            f"- Person: {dossier.get('person')} | Cohort: {dossier.get('cohort')} | "
            f"District: {dossier.get('district') or 'unknown'} | JW/CT: {dossier.get('jwCt') or 'unknown'}"
        )
        if dossier.get("statusAndNextStep"):
            lines.append(f"- Roster status: {dossier['statusAndNextStep']}")
        triad = dossier.get("triadChecklist")
        if isinstance(triad, dict) and triad.get("sections"):
            lines.append(f"- Triad checklist ({triad.get('cohort')} {triad.get('month')}):")
            for sec in triad["sections"][:8]:
                lines.append(f"  * {sec}")
        if dossier.get("recentContext"):
            lines.append(f"- Recent context excerpt:\n{str(dossier['recentContext'])[:1000]}")
    return system, "\n".join(lines)


async def _generate_prep_body(
    cfg: dict[str, Any],
    ev: dict[str, Any],
    *,
    target_day_str: str,
    model: str,
    sync_hub: Any,
) -> str:
    api_key = (cfg.get("ai_api_key") or "").strip()
    provider = str(cfg.get("ai_provider") or "openai").strip().lower()
    if provider != "ollama" and not api_key:
        raise ValueError("AI API key is not configured.")
    base = ai_agent._normalize_proxy_base(cfg.get("ai_api_base_url"))
    tz_name = str(cfg.get("timezone") or "UTC")
    system, user_msg = _build_autoprep_prompt(ev, target_day_str, tz_name)
    conv: list[dict[str, Any]] = [
        {"role": "system", "content": system},
        {"role": "user", "content": user_msg},
    ]
    headers = {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json",
        "Accept": "application/json",
    }
    client = get_http_client()

    for round_idx in range(MAX_AUTOPREP_TOOL_ROUNDS + 1):
        is_final = round_idx == MAX_AUTOPREP_TOOL_ROUNDS
        if is_final:
            conv.append(
                {
                    "role": "user",
                    "content": "Tool limit reached. Output the final Markdown prep note body now.",
                }
            )
        choices_to_try = ["none", "auto"] if is_final else ["auto"]
        message: dict[str, Any] = {}
        for attempt_idx, tc_mode in enumerate(choices_to_try):
            body = {
                "model": model,
                "messages": conv,
                "tools": READ_TOOLS,
                "tool_choice": tc_mode,
                "stream": False,
            }
            resp = await client.post(
                f"{base}/chat/completions",
                headers=headers,
                json=body,
                timeout=90.0,
            )
            if resp.status_code == 400 and is_final and attempt_idx == 0 and len(choices_to_try) > 1:
                continue
            if resp.status_code >= 400:
                raise RuntimeError(f"Model request failed ({resp.status_code})")
            payload = resp.json()
            choices = payload.get("choices") or []
            message = (choices[0].get("message") or {}) if choices else {}
            break

        tool_calls = message.get("tool_calls") or []
        content = str(message.get("content") or "").strip()
        if is_final or not tool_calls:
            if content:
                return content[:20000]
            return "Goal: \n\n1. \n\nGood to know:\n- No prior context found.\n"

        conv.append(
            {
                "role": "assistant",
                "content": content or None,
                "tool_calls": tool_calls,
            }
        )
        prepared_tcs: list[tuple[str, str, dict[str, Any]]] = []
        read_indices: list[int] = []
        for i, tc in enumerate(tool_calls):
            fn = tc.get("function") or {}
            fn_name = str(fn.get("name") or "")
            call_id = str(tc.get("id") or "")
            try:
                parsed_args = json.loads(fn.get("arguments") or "{}")
                if not isinstance(parsed_args, dict):
                    parsed_args = {}
            except ValueError:
                parsed_args = {}
            prepared_tcs.append((call_id, fn_name, parsed_args))
            if fn_name not in ai_agent.PROPOSE_TOOLS:
                read_indices.append(i)

        read_results: dict[int, Any] = {}
        if read_indices:
            async def _exec_ap(idx: int) -> tuple[int, Any]:
                _, fn_n, p_args = prepared_tcs[idx]
                try:
                    _lbl, res_obj = await ai_agent._run_read_tool(fn_n, p_args, cfg, sync_hub)
                    return idx, res_obj
                except Exception as exc:
                    return idx, {"error": str(exc)}
            for idx, res_obj in await asyncio.gather(*[_exec_ap(i) for i in read_indices]):
                read_results[idx] = res_obj

        for i, (call_id, fn_name, _parsed) in enumerate(prepared_tcs):
            if fn_name in ai_agent.PROPOSE_TOOLS:
                result_obj: Any = {"error": "Write tools are disabled in background auto-prep."}
            else:
                result_obj = read_results[i]
            conv.append(
                {
                    "role": "tool",
                    "tool_call_id": call_id,
                    "content": ai_agent._truncate_json(result_obj),
                }
            )

    return "Goal: \n\n1. \n\nGood to know:\n- Prep note timed out before synthesis.\n"


def _prune_processed(processed: dict[str, Any], ref_date: date) -> dict[str, Any]:
    cutoff = (ref_date - timedelta(days=30)).isoformat()
    out: dict[str, Any] = {}
    for k, v in processed.items():
        if "@" in k:
            day_part = k.rsplit("@", 1)[-1]
            if len(day_part) == 10 and day_part < cutoff:
                continue
        out[k] = v
    return out


def get_autoprep_config() -> dict[str, Any]:
    cfg = config.load_config()
    state = config.load_autoprep_state()
    tz = ZoneInfo(str(cfg.get("timezone") or "America/Chicago"))
    sched_hour = int(cfg.get("autoprep_hour", 22))
    next_target = resolve_target_date(datetime.now(tz), sched_hour).isoformat()
    return {
        "enabled": bool(cfg.get("autoprep_enabled", False)),
        "hour": sched_hour,
        "model": str(cfg.get("autoprep_model") or "").strip(),
        "nextTargetDate": next_target,
        "running": _running,
        "lastRunAt": state.get("lastRunAt"),
        "lastTargetDate": state.get("lastTargetDate"),
        "lastSummary": state.get("lastSummary") or "",
        "recentNotes": (state.get("recentNotes") or [])[-10:],
    }


def should_trigger_scheduled_autoprep(cfg: dict[str, Any], *, now: datetime | None = None) -> bool:
    if not cfg.get("autoprep_enabled"):
        return False
    provider = str(cfg.get("ai_provider") or "openai").strip().lower()
    if provider != "ollama" and not (cfg.get("ai_api_key") or "").strip():
        return False
    if _running or _run_lock.locked():
        return False
    tz = ZoneInfo(str(cfg.get("timezone") or "UTC"))
    ref = now.astimezone(tz) if (now and now.tzinfo) else (now.replace(tzinfo=tz) if now else datetime.now(tz))
    sched_hour = int(cfg.get("autoprep_hour", 22))
    if ref.hour != sched_hour:
        return False
    target_day = resolve_target_date(ref, sched_hour).isoformat()
    state = config.load_autoprep_state()
    if state.get("lastScheduledTargetDate") == target_day:
        return False
    failed = state.get("failedAttempts") or {}
    if failed.get("date") == target_day:
        if int(failed.get("count") or 0) >= 2:
            return False
        last_at_raw = failed.get("lastAt")
        if isinstance(last_at_raw, str) and last_at_raw:
            try:
                last_dt = datetime.fromisoformat(last_at_raw)
                if last_dt.tzinfo is None:
                    last_dt = last_dt.replace(tzinfo=timezone.utc)
                if (ref.astimezone(timezone.utc) - last_dt.astimezone(timezone.utc)) < timedelta(minutes=15):
                    return False
            except ValueError:
                pass
    return True


async def run_autoprep(
    cfg: dict[str, Any],
    *,
    sync_hub: Any,
    dry_run: bool = True,
    target_date: str | None = None,
    model: str | None = None,
    scheduled: bool = False,
) -> dict[str, Any]:
    global _running
    if scheduled and _run_lock.locked():
        return {
            "dryRun": dry_run,
            "targetDate": target_date or "",
            "model": "",
            "eligible": [],
            "created": [],
            "skipped": [],
            "errors": ["already_running"],
        }

    async with _run_lock:
        _running = not dry_run
        try:
            tz_name = str(cfg.get("timezone") or "America/Chicago")
            tz = ZoneInfo(tz_name)
            now = datetime.now(tz)
            sched_hour = int(cfg.get("autoprep_hour", 22))
            if target_date:
                target_day = date.fromisoformat(target_date.strip())
            elif scheduled:
                target_day = resolve_target_date(now, sched_hour)
            else:
                target_day = (now + timedelta(days=1)).date()
            target_day_str = target_day.isoformat()

            start_dt = datetime(target_day.year, target_day.month, target_day.day, 0, 0, tzinfo=tz)
            end_dt = start_dt + timedelta(days=1)

            cal_data = await sync_hub.get_calendar(
                cfg,
                start_iso=start_dt.isoformat(),
                end_iso=end_dt.isoformat(),
                accounts=["work"],
                force_refresh=not dry_run,
            )
            cal_errs = cal_data.get("errors") or {}
            if cal_errs.get("work"):
                err_msg = f"Work calendar error: {cal_errs['work']}"
                if scheduled and not dry_run:
                    state = config.load_autoprep_state()
                    failed = state.get("failedAttempts") or {}
                    prev_count = int(failed.get("count") or 0) if failed.get("date") == target_day_str else 0
                    state["failedAttempts"] = {
                        "date": target_day_str,
                        "count": prev_count + 1,
                        "lastAt": datetime.now(timezone.utc).isoformat(),
                    }
                    state["lastRunAt"] = datetime.now(timezone.utc).isoformat()
                    state["lastTargetDate"] = target_day_str
                    state["lastSummary"] = err_msg
                    config.save_autoprep_state(state)
                return {
                    "dryRun": dry_run,
                    "targetDate": target_day_str,
                    "model": None,
                    "eligible": [],
                    "created": [],
                    "skipped": [],
                    "errors": [err_msg],
                }
            events = cal_data.get("events") or []

            state = config.load_autoprep_state()
            processed = dict(state.get("processed") or {})
            linked_timeblock_keys = set(config.load_timeblocks().keys())
            pinned_links = config.load_obsidian_links()

            obs = ObsidianClient(cfg["obsidian_vault_path"], cfg["obsidian_vault_name"])
            existing_note_paths: set[str] = set()
            for ev in events:
                if ev.get("summary"):
                    rel = _expected_rel_path(str(ev["summary"]), target_day_str)
                    try:
                        target_p, rel_posix = obs._resolve_safe(rel)
                        if target_p.is_file():
                            existing_note_paths.add(rel_posix)
                    except Exception:
                        continue

            eligible: list[dict[str, Any]] = []
            skipped: list[dict[str, Any]] = []
            for ev in events:
                ev_day = _event_local_date(ev, tz)
                if ev_day is not None and ev_day != target_day:
                    continue
                ok, reason = _classify_event(
                    ev,
                    linked_timeblock_keys=linked_timeblock_keys,
                    pinned_links=pinned_links,
                    existing_note_paths=existing_note_paths,
                    processed_keys=processed,
                    target_day_str=target_day_str,
                )
                if ok:
                    eligible.append(ev)
                else:
                    skipped.append(
                        {
                            "id": ev.get("id") or "",
                            "summary": ev.get("summary") or "",
                            "reason": reason or "skipped",
                        }
                    )

            selected_model = str(model or cfg.get("autoprep_model") or cfg.get("ai_default_model") or "").strip()
            if dry_run:
                return {
                    "dryRun": True,
                    "targetDate": target_day_str,
                    "model": selected_model,
                    "eligible": [
                        {
                            "id": ev["id"],
                            "summary": ev.get("summary") or "",
                            "start": ev.get("start") or "",
                            "end": ev.get("end") or "",
                            "relPath": _expected_rel_path(str(ev.get("summary") or ""), target_day_str),
                        }
                        for ev in eligible[:MAX_MEETINGS_PER_RUN]
                    ],
                    "skipped": skipped,
                    "created": [],
                    "errors": [],
                }

            created: list[dict[str, Any]] = []
            errors: list[str] = []
            if eligible:
                try:
                    selected_model = await _resolve_model(cfg, override_model=model)
                except ValueError as exc:
                    errors.append(str(exc))
                    eligible = []

            recent = list(state.get("recentNotes") or [])
            now_utc = datetime.now(timezone.utc).isoformat()
            for ev in eligible[:MAX_MEETINGS_PER_RUN]:
                ev_id = str(ev["id"])
                title = str(ev.get("summary") or "").strip()
                item_key = f"event:work:{ev_id}"
                proc_key = f"work:{ev_id}@{target_day_str}"
                try:
                    body = await _generate_prep_body(
                        cfg,
                        ev,
                        target_day_str=target_day_str,
                        model=selected_model,
                        sync_hub=sync_hub,
                    )
                    res = await asyncio.to_thread(
                        obs.create_prep_note,
                        title=title,
                        date_str=target_day_str,
                        account="work",
                        item_key=item_key,
                        body=body,
                    )
                    note = res.get("note") or {}
                    rel_path = str(note.get("relPath") or _expected_rel_path(title, target_day_str))
                    processed[proc_key] = {"relPath": rel_path, "createdAt": now_utc}
                    record = {
                        "eventId": ev_id,
                        "title": title,
                        "date": target_day_str,
                        "relPath": rel_path,
                        "created": bool(res.get("created")),
                        "at": now_utc,
                    }
                    created.append(record)
                    recent.append(record)
                except Exception as exc:
                    errors.append(f"{title}: {type(exc).__name__}")

            if created:
                sync_hub.broadcast("obsidian", action="prep_note_created")

            state["processed"] = _prune_processed(processed, target_day)
            state["recentNotes"] = recent[-30:]
            state["lastRunAt"] = now_utc
            state["lastTargetDate"] = target_day_str
            state["lastSummary"] = (
                f"{len(created)} prepped, {len(skipped)} skipped"
                + (f", {len(errors)} failed" if errors else "")
            )
            if scheduled and not errors:
                state["lastScheduledTargetDate"] = target_day_str
                state.pop("failedAttempts", None)
            elif scheduled and (created or not eligible):
                state["lastScheduledTargetDate"] = target_day_str
                state.pop("failedAttempts", None)
            elif scheduled and errors and not created and eligible:
                failed = state.get("failedAttempts") or {}
                prev_count = int(failed.get("count") or 0) if failed.get("date") == target_day_str else 0
                state["failedAttempts"] = {
                    "date": target_day_str,
                    "count": prev_count + 1,
                    "lastAt": now_utc,
                }
            config.save_autoprep_state(state)

            return {
                "dryRun": False,
                "targetDate": target_day_str,
                "model": selected_model,
                "created": created,
                "skipped": skipped,
                "errors": errors,
            }
        finally:
            _running = False


async def maybe_run_scheduled_autoprep(
    cfg: dict[str, Any],
    *,
    sync_hub: Any,
    now: datetime | None = None,
) -> bool:
    if not should_trigger_scheduled_autoprep(cfg, now=now):
        return False
    tz = ZoneInfo(str(cfg.get("timezone") or "America/Chicago"))
    ref = now.astimezone(tz) if (now and now.tzinfo) else (now.replace(tzinfo=tz) if now else datetime.now(tz))
    target_day = resolve_target_date(ref, int(cfg.get("autoprep_hour", 22))).isoformat()
    await run_autoprep(cfg, sync_hub=sync_hub, dry_run=False, target_date=target_day, scheduled=True)
    return True
