from __future__ import annotations

import hashlib
import hmac
import secrets
import time
import uuid
from datetime import datetime, timezone
from typing import Any

from server import config

_LAST_USED_TOUCH_SECONDS = 60.0
_last_touched_map: dict[str, float] = {}


def _hash_token(raw_token: str) -> str:
    return hashlib.sha256(raw_token.encode("utf-8")).hexdigest()


def _public_meta(record: dict[str, Any]) -> dict[str, Any]:
    return {
        "id": record.get("id", ""),
        "name": record.get("name", ""),
        "prefix": record.get("prefix", ""),
        "createdAt": record.get("createdAt"),
        "lastUsedAt": record.get("lastUsedAt"),
    }


def list_tokens() -> list[dict[str, Any]]:
    return [_public_meta(r) for r in config.load_api_tokens()]


def create_token(name: str) -> dict[str, Any]:
    label = (name or "").strip() or "Native client"
    raw_token = f"lm_{secrets.token_urlsafe(24)}"
    now_iso = datetime.now(timezone.utc).isoformat()
    record = {
        "id": f"tok_{uuid.uuid4().hex[:8]}",
        "name": label[:80],
        "prefix": raw_token[:10],
        "hash": _hash_token(raw_token),
        "createdAt": now_iso,
        "lastUsedAt": None,
    }
    with config._json_lock:
        tokens = config.load_api_tokens()
        tokens.append(record)
        config.save_api_tokens(tokens)
    return {**_public_meta(record), "token": raw_token}


def revoke_token(token_id: str) -> bool:
    with config._json_lock:
        tokens = config.load_api_tokens()
        kept = [t for t in tokens if t.get("id") != token_id]
        if len(kept) == len(tokens):
            return False
        config.save_api_tokens(kept)
        _last_touched_map.pop(token_id, None)
    return True


def verify_bearer_token(raw_token: str) -> dict[str, Any] | None:
    candidate = (raw_token or "").strip()
    if not candidate:
        return None
    cand_hash = _hash_token(candidate)
    tokens = config.load_api_tokens()
    matched: dict[str, Any] | None = None
    for record in tokens:
        stored = str(record.get("hash", ""))
        if stored and hmac.compare_digest(stored, cand_hash):
            matched = record
    if not matched:
        return None
    tid = str(matched.get("id", ""))
    now_mono = time.time()
    prev_touch = _last_touched_map.get(tid, 0.0)
    if now_mono - prev_touch >= _LAST_USED_TOUCH_SECONDS:
        with config._json_lock:
            fresh_tokens = config.load_api_tokens()
            fresh_match = next((r for r in fresh_tokens if str(r.get("id", "")) == tid), None)
            if fresh_match is None:
                _last_touched_map.pop(tid, None)
                return None
            fresh_match["lastUsedAt"] = datetime.now(timezone.utc).isoformat()
            _last_touched_map[tid] = now_mono
            config.save_api_tokens(fresh_tokens)
            return _public_meta(fresh_match)
    return _public_meta(matched)
