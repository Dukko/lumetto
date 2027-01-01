from __future__ import annotations

import copy
import json
import os
import tempfile
import threading
from datetime import datetime, timezone
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

from dotenv import load_dotenv

BASE_DIR = Path(__file__).resolve().parent.parent
DATA_DIR = Path(os.environ.get("LUMETTO_DATA_DIR", str(BASE_DIR / ".data")))
CONFIG_PATH = DATA_DIR / "config.json"
TOKENS_PATH = DATA_DIR / "google_tokens.json"
OBSIDIAN_LINKS_PATH = DATA_DIR / "obsidian_links.json"
OBSIDIAN_USAGE_PATH = DATA_DIR / "obsidian_usage.json"
PREFERENCES_PATH = DATA_DIR / "preferences.json"
CACHE_DB_PATH = DATA_DIR / "cache.db"
API_TOKENS_PATH = DATA_DIR / "api_tokens.json"
TIMEBLOCKS_PATH = DATA_DIR / "timeblocks.json"
MIRROR_STATE_PATH = DATA_DIR / "mirror_state.json"
AUTOPREP_STATE_PATH = DATA_DIR / "autoprep_state.json"
GRANOLA_TOKENS_PATH = DATA_DIR / "granola_tokens.json"
GRANOLA_STATE_PATH = DATA_DIR / "granola_state.json"
ENV_PATH = BASE_DIR / ".env"

if ENV_PATH.exists():
    load_dotenv(ENV_PATH)

DEFAULT_TIMEZONE = os.environ.get("LUMETTO_TIMEZONE", "UTC")
DEFAULT_AI_BASE_URL = "https://api.openai.com/v1"

ACCOUNT_META: dict[str, dict[str, str]] = {
    "work": {"label": os.environ.get("LUMETTO_WORK_LABEL", "Work"), "email": os.environ.get("LUMETTO_WORK_EMAIL", "")},
    "personal": {"label": os.environ.get("LUMETTO_PERSONAL_LABEL", "Personal"), "email": os.environ.get("LUMETTO_PERSONAL_EMAIL", "")},
}

_json_lock = threading.RLock()
_json_cache: dict[str, tuple[int, int, dict[str, Any]]] = {}
_config_file_cache: tuple[str, float, int, dict[str, Any]] | None = None


def _ensure_data_dir() -> None:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(DATA_DIR, 0o700)
    except OSError:
        pass


def _read_json(path: Path) -> dict[str, Any]:
    if not path.exists():
        return {}
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return {}


def _read_json_cached(path: Path) -> dict[str, Any]:
    path_str = str(path)
    with _json_lock:
        try:
            st = path.stat()
            sig = (st.st_mtime_ns, st.st_size)
        except OSError:
            _json_cache.pop(path_str, None)
            return {}
        hit = _json_cache.get(path_str)
        if hit and hit[0] == sig[0] and hit[1] == sig[1]:
            return copy.deepcopy(hit[2])
        data = _read_json(path)
        _json_cache[path_str] = (sig[0], sig[1], copy.deepcopy(data))
        return data


def _write_secure_json(path: Path, data: dict[str, Any]) -> None:
    _ensure_data_dir()
    fd, tmp_name = tempfile.mkstemp(dir=str(DATA_DIR), prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, indent=2, sort_keys=True)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp_name, 0o600)
        os.replace(tmp_name, path)
        with _json_lock:
            _json_cache.pop(str(path), None)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _env_bool(name: str, default: bool) -> bool:
    raw = os.environ.get(name)
    if raw is None:
        return default
    return raw.strip().lower() in ("1", "true", "yes", "on")


def _load_config_file_cached() -> dict[str, Any]:
    global _config_file_cache
    with _json_lock:
        path_str = str(CONFIG_PATH)
        try:
            st = CONFIG_PATH.stat()
            mtime, size = st.st_mtime, st.st_size
        except OSError:
            _config_file_cache = None
            return {}
        if _config_file_cache and _config_file_cache[:3] == (path_str, mtime, size):
            return dict(_config_file_cache[3])
        data = _read_json(CONFIG_PATH)
        _config_file_cache = (path_str, mtime, size, dict(data))
        return data


def load_config() -> dict[str, Any]:
    file_cfg = _load_config_file_cached()
    poll_raw = os.environ.get("LUMETTO_POLL_SECONDS") or file_cfg.get("poll_interval_seconds", 90)
    try:
        poll_seconds = max(30, min(900, int(poll_raw)))
    except (TypeError, ValueError):
        poll_seconds = 90
    mirror_days_raw = file_cfg.get("mirror_days") or file_cfg.get("mirror_days_ahead", 14)
    try:
        mirror_days = max(1, min(60, int(mirror_days_raw)))
    except (TypeError, ValueError):
        mirror_days = 14
    raw_mirror_dir = str(file_cfg.get("mirror_direction") or "personal_to_work").strip()
    mirror_direction = raw_mirror_dir if raw_mirror_dir in ("personal_to_work", "work_to_personal", "both") else "personal_to_work"
    autoprep_hour_raw = file_cfg.get("autoprep_hour", 22)
    try:
        autoprep_hour = max(0, min(23, int(autoprep_hour_raw)))
    except (TypeError, ValueError):
        autoprep_hour = 22
    granola_lookback_raw = file_cfg.get("granola_lookback_days", 7)
    try:
        granola_lookback_days = max(1, min(30, int(granola_lookback_raw)))
    except (TypeError, ValueError):
        granola_lookback_days = 7
    raw_granola_mode = str(file_cfg.get("granola_sync_mode") or "condense").strip().lower()
    granola_sync_mode = raw_granola_mode if raw_granola_mode in ("condense", "merge") else "condense"
    req_tok_default = bool(file_cfg.get("require_api_token", False))
    require_api_token = _env_bool("LUMETTO_REQUIRE_TOKEN", req_tok_default)
    trust_cf_access = _env_bool("LUMETTO_TRUST_CF_ACCESS", bool(file_cfg.get("trust_cf_access", False)))

    work_label = os.environ.get("LUMETTO_WORK_LABEL") or str(file_cfg.get("work_label") or "Work").strip() or "Work"
    work_email = os.environ.get("LUMETTO_WORK_EMAIL") or str(file_cfg.get("work_email") or "").strip()
    personal_label = os.environ.get("LUMETTO_PERSONAL_LABEL") or str(file_cfg.get("personal_label") or "Personal").strip() or "Personal"
    personal_email = os.environ.get("LUMETTO_PERSONAL_EMAIL") or str(file_cfg.get("personal_email") or "").strip()

    ai_provider = str(file_cfg.get("ai_provider") or os.environ.get("LUMETTO_AI_PROVIDER") or "openai").strip().lower()
    if ai_provider not in ("openai", "anthropic", "ollama", "custom"):
        ai_provider = "openai"

    default_base = (
        "https://api.anthropic.com/v1"
        if ai_provider == "anthropic"
        else "http://127.0.0.1:11434/v1"
        if ai_provider == "ollama"
        else DEFAULT_AI_BASE_URL
    )
    return {
        "trello_api_key": os.environ.get("TRELLO_API_KEY") or file_cfg.get("trello_api_key", ""),
        "trello_token": os.environ.get("TRELLO_TOKEN") or file_cfg.get("trello_token", ""),
        "google_client_id": os.environ.get("GOOGLE_CLIENT_ID") or file_cfg.get("google_client_id", ""),
        "google_client_secret": os.environ.get("GOOGLE_CLIENT_SECRET") or file_cfg.get("google_client_secret", ""),
        "google_redirect_uri": os.environ.get("GOOGLE_REDIRECT_URI") or file_cfg.get("google_redirect_uri", ""),
        "obsidian_vault_path": os.environ.get("LUMETTO_VAULT_PATH") or file_cfg.get("obsidian_vault_path", ""),
        "obsidian_vault_name": os.environ.get("LUMETTO_VAULT_NAME") or file_cfg.get("obsidian_vault_name", "Vault"),
        "obsidian_roots": file_cfg.get("obsidian_roots") if isinstance(file_cfg.get("obsidian_roots"), list) else [],
        "timezone": os.environ.get("LUMETTO_TIMEZONE") or file_cfg.get("timezone", DEFAULT_TIMEZONE),
        "work_label": work_label,
        "work_email": work_email,
        "personal_label": personal_label,
        "personal_email": personal_email,
        "require_api_token": require_api_token,
        "trust_cf_access": trust_cf_access,
        "poll_interval_seconds": poll_seconds,
        "mirror_enabled": bool(file_cfg.get("mirror_enabled", False)),
        "mirror_direction": mirror_direction,
        "mirror_work_to_personal": bool(file_cfg.get("mirror_work_to_personal", True)),
        "mirror_personal_to_work": bool(file_cfg.get("mirror_personal_to_work", True)),
        "mirror_days": mirror_days,
        "mirror_days_ahead": mirror_days,
        "mirror_label": str(file_cfg.get("mirror_label") or "Busy").strip()[:60] or "Busy",
        "ai_provider": ai_provider,
        "ai_api_base_url": os.environ.get("LUMETTO_AI_BASE_URL") or file_cfg.get("ai_api_base_url") or default_base,
        "ai_api_key": os.environ.get("LUMETTO_AI_API_KEY") or file_cfg.get("ai_api_key", ""),
        "ai_default_model": os.environ.get("LUMETTO_AI_MODEL") or file_cfg.get("ai_default_model", ""),
        "autoprep_enabled": bool(file_cfg.get("autoprep_enabled", False)),
        "autoprep_hour": autoprep_hour,
        "autoprep_model": str(file_cfg.get("autoprep_model") or "").strip(),
        "granola_sync_enabled": bool(file_cfg.get("granola_sync_enabled", False)),
        "granola_sync_mode": granola_sync_mode,
        "granola_create_if_missing": bool(file_cfg.get("granola_create_if_missing", False)),
        "granola_lookback_days": granola_lookback_days,
        "granola_redirect_uri": os.environ.get("GRANOLA_REDIRECT_URI") or file_cfg.get("granola_redirect_uri", ""),
        "skykeep_bin": str(os.environ.get("LUMETTO_SKYKEEP_BIN") or file_cfg.get("skykeep_bin") or "").strip(),
    }


def get_account_meta(cfg: dict[str, Any] | None = None) -> dict[str, dict[str, str]]:
    c = cfg or load_config()
    return {
        "work": {"label": str(c.get("work_label") or "Work"), "email": str(c.get("work_email") or "")},
        "personal": {"label": str(c.get("personal_label") or "Personal"), "email": str(c.get("personal_email") or "")},
    }


def save_config_updates(updates: dict[str, Any]) -> dict[str, Any]:
    global _config_file_cache
    allowed = {
        "trello_api_key",
        "trello_token",
        "google_client_id",
        "google_client_secret",
        "google_redirect_uri",
        "obsidian_vault_path",
        "obsidian_vault_name",
        "obsidian_roots",
        "timezone",
        "work_label",
        "work_email",
        "personal_label",
        "personal_email",
        "require_api_token",
        "poll_interval_seconds",
        "mirror_enabled",
        "mirror_direction",
        "mirror_work_to_personal",
        "mirror_personal_to_work",
        "mirror_days",
        "mirror_days_ahead",
        "mirror_label",
        "ai_provider",
        "ai_api_base_url",
        "ai_api_key",
        "ai_default_model",
        "autoprep_enabled",
        "autoprep_hour",
        "autoprep_model",
        "granola_sync_enabled",
        "granola_sync_mode",
        "granola_create_if_missing",
        "granola_lookback_days",
        "granola_redirect_uri",
    }
    bool_keys = {
        "require_api_token",
        "mirror_enabled",
        "mirror_work_to_personal",
        "mirror_personal_to_work",
        "autoprep_enabled",
        "granola_sync_enabled",
        "granola_create_if_missing",
    }
    int_keys = {"poll_interval_seconds", "mirror_days", "mirror_days_ahead", "autoprep_hour", "granola_lookback_days"}
    with _json_lock:
        current = _read_json(CONFIG_PATH)
        for key, value in updates.items():
            if key not in allowed or value is None:
                continue
            if key in bool_keys:
                current[key] = bool(value)
            elif key in int_keys:
                try:
                    num = int(value)
                except (TypeError, ValueError):
                    continue
                if key == "poll_interval_seconds":
                    num = max(30, min(900, num))
                elif key in ("mirror_days", "mirror_days_ahead"):
                    num = max(1, min(60, num))
                elif key == "autoprep_hour":
                    num = max(0, min(23, num))
                elif key == "granola_lookback_days":
                    num = max(1, min(30, num))
                current[key] = num
            elif key == "granola_sync_mode":
                cleaned_mode = str(value).strip().lower()
                if cleaned_mode in ("condense", "merge"):
                    current[key] = cleaned_mode
            elif key == "obsidian_roots" and isinstance(value, list):
                current[key] = [str(r).strip() for r in value if str(r).strip()]
            else:
                cleaned = str(value).strip()
                if cleaned:
                    current[key] = cleaned
        _write_secure_json(CONFIG_PATH, current)
        _config_file_cache = None
    return load_config()


def clear_config_key(key: str) -> None:
    global _config_file_cache
    with _json_lock:
        current = _read_json(CONFIG_PATH)
        current.pop(key, None)
        _write_secure_json(CONFIG_PATH, current)
        _config_file_cache = None


def load_google_tokens() -> dict[str, Any]:
    return _read_json_cached(TOKENS_PATH)


def save_google_token(account: str, token_data: dict[str, Any]) -> None:
    with _json_lock:
        tokens = _read_json(TOKENS_PATH)
        tokens[account] = token_data
        _write_secure_json(TOKENS_PATH, tokens)


def delete_google_token(account: str) -> None:
    with _json_lock:
        tokens = _read_json(TOKENS_PATH)
        if account in tokens:
            del tokens[account]
            _write_secure_json(TOKENS_PATH, tokens)


def load_obsidian_links() -> dict[str, list[str]]:
    raw = _read_json_cached(OBSIDIAN_LINKS_PATH)
    cleaned: dict[str, list[str]] = {}
    for k, v in raw.items():
        if isinstance(v, list):
            cleaned[str(k)] = [str(p) for p in v if isinstance(p, str)]
    return cleaned


def save_obsidian_links(links: dict[str, list[str]]) -> None:
    with _json_lock:
        _write_secure_json(OBSIDIAN_LINKS_PATH, links)


def load_obsidian_usage() -> dict[str, Any]:
    return _read_json(OBSIDIAN_USAGE_PATH)


def save_obsidian_usage(data: dict[str, Any]) -> None:
    with _json_lock:
        _write_secure_json(OBSIDIAN_USAGE_PATH, data)


def load_preferences() -> dict[str, Any]:
    return _read_json_cached(PREFERENCES_PATH)


def save_preferences(data: dict[str, Any]) -> None:
    with _json_lock:
        _write_secure_json(PREFERENCES_PATH, data)


def load_api_tokens() -> list[dict[str, Any]]:
    raw = _read_json_cached(API_TOKENS_PATH)
    items = raw.get("tokens")
    return items if isinstance(items, list) else []


def save_api_tokens(tokens: list[dict[str, Any]]) -> None:
    with _json_lock:
        _write_secure_json(API_TOKENS_PATH, {"tokens": tokens})


def load_timeblocks() -> dict[str, dict[str, Any]]:
    raw = _read_json_cached(TIMEBLOCKS_PATH)
    cleaned: dict[str, dict[str, Any]] = {}
    for k, v in raw.items():
        if isinstance(v, dict):
            cleaned[str(k)] = v
    return cleaned


def save_timeblocks(links: dict[str, dict[str, Any]]) -> None:
    with _json_lock:
        _write_secure_json(TIMEBLOCKS_PATH, links)


def load_mirror_state() -> dict[str, Any]:
    raw = _read_json(MIRROR_STATE_PATH)
    if not isinstance(raw.get("mappings"), dict):
        raw["mappings"] = {}
    return raw


def save_mirror_state(state: dict[str, Any]) -> None:
    with _json_lock:
        _write_secure_json(MIRROR_STATE_PATH, state)


def load_autoprep_state() -> dict[str, Any]:
    raw = _read_json(AUTOPREP_STATE_PATH)
    if not isinstance(raw.get("processed"), dict):
        raw["processed"] = {}
    if not isinstance(raw.get("recentNotes"), list):
        raw["recentNotes"] = []
    return raw


def save_autoprep_state(state: dict[str, Any]) -> None:
    with _json_lock:
        _write_secure_json(AUTOPREP_STATE_PATH, state)


def load_granola_auth() -> dict[str, Any]:
    raw = _read_json_cached(GRANOLA_TOKENS_PATH)
    if not isinstance(raw.get("clients"), dict):
        raw["clients"] = {}
    return raw


def save_granola_auth(data: dict[str, Any]) -> None:
    with _json_lock:
        _write_secure_json(GRANOLA_TOKENS_PATH, data)


def delete_granola_auth() -> None:
    with _json_lock:
        current = _read_json(GRANOLA_TOKENS_PATH)
        # Preserve DCR client registrations so reconnects don't register duplicates
        clients = current.get("clients") if isinstance(current.get("clients"), dict) else {}
        _write_secure_json(GRANOLA_TOKENS_PATH, {"clients": clients})


def load_granola_state() -> dict[str, Any]:
    raw = _read_json(GRANOLA_STATE_PATH)
    if not isinstance(raw.get("synced"), dict):
        raw["synced"] = {}
    if not isinstance(raw.get("recentSynced"), list):
        raw["recentSynced"] = []
    return raw


def save_granola_state(state: dict[str, Any]) -> None:
    with _json_lock:
        _write_secure_json(GRANOLA_STATE_PATH, state)


def mask_preview(secret: str, visible: int = 4) -> str:
    if not secret:
        return ""
    if len(secret) <= visible * 2:
        return "*" * len(secret)
    return f"{secret[:visible]}…{secret[-visible:]}"


def parse_iso(value: str | None, *, default_tz: ZoneInfo | timezone = timezone.utc) -> datetime | None:
    if not value:
        return None
    raw = str(value).strip()
    if not raw:
        return None
    if len(raw) == 10 and raw[4] == "-" and raw[7] == "-":
        try:
            y, m, d = (int(p) for p in raw.split("-"))
            return datetime(y, m, d, tzinfo=default_tz)
        except ValueError:
            return None
    try:
        dt = datetime.fromisoformat(raw.replace("Z", "+00:00"))
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=default_tz)
    return dt
