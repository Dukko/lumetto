from __future__ import annotations

import os
import re
import tempfile
import threading
import time
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any
from urllib.parse import quote

from server.config import _json_lock, load_obsidian_links, save_obsidian_links

MEETING_FOLDERS = {"meetings", "meeting notes", "daily", "journal"}
MEETING_TAGS = {"meeting", "meeting-prep"}
EXCLUDED_SEGMENTS = {"node_modules", "templates", "private", "backups"}
GRANOLA_BLOCK_START = "<!-- lumetto:granola-start -->"
GRANOLA_BLOCK_END = "<!-- lumetto:granola-end -->"
PREP_CALLOUT_HEADER = "> [!note]- Pre-meeting prep"
_CALLOUT_HEADER_RE = re.compile(r"^>\s*\[![a-zA-Z0-9_-]+\][-+]?\s*(.*)$")
_TABLE_SEP_RE = re.compile(r"^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)+\|?\s*$")


def _strip_frontmatter_raw(text: str) -> str:
    _, body = _parse_frontmatter(text or "")
    return body


def format_for_granola_markdown(content: str) -> str:
    """Format note Markdown into the subset Granola preserves when pasted into a note."""
    text = _strip_frontmatter_raw(content or "")
    out: list[str] = []
    for raw_line in text.splitlines():
        stripped = raw_line.strip()
        if stripped in (GRANOLA_BLOCK_START, GRANOLA_BLOCK_END):
            continue
        if re.match(r"^#{3,6}\s+", stripped):
            out.append(re.sub(r"^#{3,6}\s+", "## ", stripped))
            continue
        cm = _CALLOUT_HEADER_RE.match(stripped)
        if cm:
            label = cm.group(1).strip()
            if label:
                out.append(f"## {label}")
            continue
        if stripped.startswith(">"):
            unquoted = re.sub(r"^>\s?", "", raw_line)
            out.append(unquoted)
            continue
        if _TABLE_SEP_RE.match(stripped):
            continue
        if stripped.startswith("|") and stripped.endswith("|") and stripped.count("|") >= 2:
            cells = [c.strip() for c in stripped.strip("|").split("|") if c.strip()]
            if cells:
                out.append("- " + " — ".join(cells))
            continue
        out.append(raw_line.rstrip())
    collapsed = re.sub(r"\n{3,}", "\n\n", "\n".join(out)).strip()
    return collapsed


def _extract_prep_callout(body: str) -> str | None:
    lines = (body or "").splitlines()
    for idx, line in enumerate(lines):
        if line.strip() == PREP_CALLOUT_HEADER:
            collected: list[str] = []
            for next_line in lines[idx + 1 :]:
                if next_line.startswith(">"):
                    collected.append(re.sub(r"^>\s?", "", next_line))
                else:
                    break
            return "\n".join(collected).strip()
    return None


def extract_original_prep_body(raw_note_content: str) -> str:
    """Recover original pre-meeting prep from a raw Obsidian note (even after prior Granola sync)."""
    _, body = _parse_frontmatter(raw_note_content or "")
    callout = _extract_prep_callout(body)
    if callout is not None:
        return callout
    if GRANOLA_BLOCK_START in body and GRANOLA_BLOCK_END in body:
        s_idx = body.index(GRANOLA_BLOCK_START)
        e_idx = body.index(GRANOLA_BLOCK_END) + len(GRANOLA_BLOCK_END)
        remainder = (body[:s_idx] + "\n" + body[e_idx:]).strip()
        return re.sub(r"\n{3,}", "\n\n", remainder)
    return body.strip()


def _format_yaml_value(value: Any) -> str:
    if isinstance(value, bool):
        return "true" if value else "false"
    text = str(value)
    if any(ch in text for ch in (":", "#", '"', "'", "\n", "\r", "[", "]")) or text.startswith((" ", "\t")):
        escaped = text.replace("\\", "\\\\").replace('"', '\\"').replace("\r", " ").replace("\n", " ")
        return f'"{escaped}"'
    return text


def _serialize_frontmatter(meta: dict[str, Any]) -> str:
    lines = ["---"]
    for key, val in meta.items():
        if isinstance(val, list):
            lines.append(f"{key}:")
            for item in val:
                lines.append(f"  - {_format_yaml_value(item)}")
        else:
            lines.append(f"{key}: {_format_yaml_value(val)}")
    lines.append("---")
    return "\n".join(lines) + "\n\n"
SCHEDULING_BOILERPLATE_RE = re.compile(
    r"\b(schedule\s+a\s+meeting\s+with\s+me|meeting\s+with|check[- ]?in\s+with|1:1\s+with)\b",
    re.IGNORECASE,
)
MD_HEADING_RE = re.compile(r"^(#{1,4})\s+(.+?)\s*$", re.MULTILINE)


def extract_relevant_excerpt(body: str, query: str | None = None, max_chars: int = 6000) -> str:
    text = body or ""
    if len(text) <= max_chars or not query or not query.strip():
        return text[:max_chars]

    q_norm = " ".join(query.strip().lower().split())
    terms = [t for t in re.split(r"\s+", q_norm) if len(t) >= 2]
    if not terms:
        return text[:max_chars]

    headings = list(MD_HEADING_RE.finditer(text))
    if headings:
        sections: list[tuple[int, int, str, str]] = []
        if headings[0].start() > 0:
            preamble = text[: headings[0].start()].strip()
            if preamble:
                sections.append((0, headings[0].start(), "", preamble))
        for i, m in enumerate(headings):
            start = m.start()
            end = headings[i + 1].start() if i + 1 < len(headings) else len(text)
            head_txt = m.group(2).strip()
            sec_txt = text[start:end].strip()
            if sec_txt:
                sections.append((start, end, head_txt, sec_txt))

        scored: list[tuple[int, int, str]] = []
        for idx, (_, _, head_txt, sec_txt) in enumerate(sections):
            head_low = head_txt.lower()
            sec_low = sec_txt.lower()
            score = 0
            if q_norm in head_low:
                score += 100
            elif q_norm in sec_low:
                score += 40
            for t in terms:
                if t in head_low:
                    score += 20
                if t in sec_low:
                    score += 5
            if score > 0:
                scored.append((score, -idx, sec_txt))

        if scored:
            scored.sort(reverse=True)
            picked: list[str] = []
            used = 0
            sep = "\n\n---\n\n"
            for _, _, sec_txt in scored:
                cost = len(sec_txt) + (len(sep) if picked else 0)
                if not picked:
                    picked.append(sec_txt[:max_chars])
                    used = len(picked[0])
                    if used >= max_chars:
                        break
                elif used + cost <= max_chars:
                    picked.append(sec_txt)
                    used += cost
                else:
                    remaining = max_chars - used - len(sep)
                    if remaining >= 250:
                        picked.append(sec_txt[:remaining])
                    break
            return sep.join(picked)

    text_low = text.lower()
    pos = text_low.find(q_norm)
    if pos < 0:
        for t in terms:
            pos = text_low.find(t)
            if pos >= 0:
                break
    if pos < 0:
        return text[:max_chars]
    half = max_chars // 2
    start = max(0, pos - half // 2)
    end = min(len(text), start + max_chars)
    start = max(0, end - max_chars)
    return text[start:end]
STOP_WORDS = {
    "the", "and", "for", "with", "from", "that", "this", "your", "our", "meeting",
    "sync", "call", "chat", "check", "checkin", "review", "team", "weekly", "monthly",
    "optional", "session", "schedule", "zoom", "google", "meet", "calendar",
    "part", "update", "prep", "notes", "note", "pre", "post", "1", "2", "3",
}
ACTION_HEADING_RE = re.compile(
    r"^#{1,4}\s+.*(action\s+items?|next\s+steps?|follow[\s-]?ups?|to[\s-]?do)\b.*$",
    re.IGNORECASE,
)
FILENAME_DATE_RE = re.compile(r"^(\d{4}-\d{2}-\d{2})\b")
CHECKBOX_RE = re.compile(r"^\s*[-*]\s+\[\s\]\s+(.+)$")
BULLET_RE = re.compile(r"^\s*[-*+]\s+(?:\[[ xX]\]\s+)?(.+)$")

_INDEX_TTL_SECONDS = 60.0
_index_lock = threading.Lock()
_index_cache: dict[str, tuple[float, list[dict[str, Any]]]] = {}
_file_cache: dict[tuple[str, str], tuple[tuple[int, int], dict[str, Any]]] = {}


class ObsidianError(RuntimeError):
    def __init__(self, message: str, status_code: int = 400) -> None:
        super().__init__(message)
        self.status_code = status_code


def invalidate_obsidian_cache() -> None:
    with _index_lock:
        # Keep _file_cache warm; _load_index validates per-file (st_mtime_ns, st_size).
        _index_cache.clear()


def _extra_excluded_segments() -> set[str]:
    raw = os.environ.get("LUMETTO_VAULT_EXCLUDE", "")
    return {seg.strip().lower() for seg in raw.split(",") if seg.strip()}


def _is_excluded_rel(rel_parts: tuple[str, ...], excluded: set[str] | None = None) -> bool:
    if not rel_parts:
        return True
    blocked = excluded if excluded is not None else (EXCLUDED_SEGMENTS | _extra_excluded_segments())
    for part in rel_parts:
        low = part.lower()
        if part.startswith("."):
            return True
        if low in blocked:
            return True
        if "private" in low:
            return True
    return False


def _folder_label(rel_path: str) -> str:
    return rel_path.split("/", 1)[0] if "/" in rel_path else ""


def _is_meeting_entry(entry: dict[str, Any]) -> bool:
    folder_low = (entry.get("folder") or "").lower()
    if folder_low in MEETING_FOLDERS:
        return True
    tags = entry.get("tags") or []
    return any(str(t).strip().lower() in MEETING_TAGS for t in tags)


def _parse_frontmatter(text: str) -> tuple[dict[str, Any], str]:
    if not text.startswith("---\n") and not text.startswith("---\r\n"):
        return {}, text
    lines = text.splitlines()
    end_idx = None
    for idx in range(1, min(len(lines), 80)):
        if lines[idx].strip() == "---":
            end_idx = idx
            break
    if end_idx is None:
        return {}, text
    meta: dict[str, Any] = {}
    current_key: str | None = None
    for line in lines[1:end_idx]:
        stripped = line.strip()
        if not stripped:
            continue
        if stripped.startswith("- ") and current_key:
            val = stripped[2:].strip().strip("\"'")
            if isinstance(meta.get(current_key), list):
                meta[current_key].append(val)
            else:
                meta[current_key] = [val]
            continue
        if ":" in line and not line.startswith((" ", "\t")):
            k, _, v = line.partition(":")
            key = k.strip().lower()
            val = v.strip().strip("\"'")
            current_key = key
            if val.startswith("[") and val.endswith("]"):
                inner = [item.strip().strip("\"'") for item in val[1:-1].split(",") if item.strip()]
                meta[key] = inner
            elif val == "":
                meta[key] = []
            else:
                meta[key] = val
    body = "\n".join(lines[end_idx + 1 :]).lstrip("\r\n")
    return meta, body


def _extract_date(rel_path: str, meta: dict[str, Any]) -> str:
    name = Path(rel_path).name
    m = FILENAME_DATE_RE.match(name)
    if m:
        return m.group(1)
    raw = str(meta.get("date") or "").strip()
    m2 = FILENAME_DATE_RE.match(raw)
    return m2.group(1) if m2 else ""


def _tokenize(text: str) -> set[str]:
    words = re.findall(r"[a-z0-9]{3,}", (text or "").lower())
    return {w for w in words if w not in STOP_WORDS}


def _extract_action_items(body: str, limit: int = 30) -> list[str]:
    items: list[str] = []
    seen: set[str] = set()
    in_action_section = False
    for raw_line in body.splitlines():
        line = raw_line.rstrip()
        if line.startswith("#"):
            in_action_section = bool(ACTION_HEADING_RE.match(line))
            continue
        m_chk = CHECKBOX_RE.match(line)
        candidate = None
        if m_chk:
            candidate = m_chk.group(1).strip()
        elif in_action_section:
            m_bul = BULLET_RE.match(line)
            if m_bul:
                candidate = m_bul.group(1).strip()
        if not candidate:
            continue
        # Strip inline markdown emphasis wrappers and skip empty/placeholder bullets
        cleaned = re.sub(r"^\*\*([^*]+)\*\*:\s*", r"\1: ", candidate)
        cleaned = re.sub(r"\s+", " ", cleaned).strip(" -*")
        if len(cleaned) < 4 or cleaned in {"[ ]", "..."}:
            continue
        norm = cleaned.lower()
        if norm in seen:
            continue
        seen.add(norm)
        items.append(cleaned[:220])
        if len(items) >= limit:
            break
    return items


def _make_snippet(body: str, query: str = "", max_len: int = 190) -> str:
    compact = re.sub(r"^#{1,6}\s+", "", body, flags=re.MULTILINE)
    compact = re.sub(r"\s+", " ", compact).strip()
    if not compact:
        return ""
    if query:
        pos = compact.lower().find(query.lower())
        if pos > 40:
            start = max(0, pos - 40)
            chunk = compact[start : start + max_len]
            return f"…{chunk.strip()}…"
    return compact[:max_len] + ("…" if len(compact) > max_len else "")


def _safe_filename_title(title: str) -> str:
    cleaned = re.sub(r'[<>:"/\\|?*\x00-\x1f]', " ", title or "Meeting Prep")
    cleaned = re.sub(r"\s+", " ", cleaned).strip(" .")
    return cleaned[:90] or "Meeting Prep"


class ObsidianClient:
    def __init__(self, vault_path: str, vault_name: str = "Obsidian") -> None:
        self.vault_path = Path(vault_path)
        self.vault_name = vault_name or self.vault_path.name or "Obsidian"

    def _obsidian_uri(self, rel_path: str) -> str:
        no_ext = rel_path[:-3] if rel_path.endswith(".md") else rel_path
        return f"obsidian://open?vault={quote(self.vault_name)}&file={quote(no_ext)}"

    def _resolve_safe(self, rel_path: str) -> tuple[Path, str]:
        cleaned = (rel_path or "").strip().replace("\\", "/").lstrip("/")
        if not cleaned or ".." in Path(cleaned).parts:
            raise ObsidianError("Invalid vault note path.", status_code=403)
        parts = Path(cleaned).parts
        if _is_excluded_rel(parts):
            raise ObsidianError("Access to private or excluded vault paths is blocked.", status_code=403)
        try:
            root = self.vault_path.resolve()
            target = (root / cleaned).resolve()
            rel = target.relative_to(root)
        except (OSError, ValueError) as exc:
            raise ObsidianError("Path escapes vault root.", status_code=403) from exc
        rel_posix = rel.as_posix()
        if _is_excluded_rel(rel.parts):
            raise ObsidianError("Access to private or excluded vault paths is blocked.", status_code=403)
        if target.suffix.lower() != ".md":
            raise ObsidianError("Only Markdown (.md) notes are accessible.", status_code=403)
        return target, rel_posix

    def _load_index(self, *, force: bool = False) -> list[dict[str, Any]]:
        if not self.vault_path.is_dir():
            return []
        key = str(self.vault_path)
        with _index_lock:
            now = time.time()
            cached = _index_cache.get(key)
            if not force and cached and (now - cached[0]) < _INDEX_TTL_SECONDS:
                return cached[1]

            root = self.vault_path.resolve()
            entries: list[dict[str, Any]] = []
            seen_keys: set[tuple[str, str]] = set()
            excluded = EXCLUDED_SEGMENTS | _extra_excluded_segments()
            for dirpath, dirnames, filenames in os.walk(root):
                # Prune excluded/hidden directories in place for fast walking
                dirnames[:] = [
                    d
                    for d in dirnames
                    if not d.startswith(".")
                    and d.lower() not in excluded
                    and "private" not in d.lower()
                ]
                for fname in filenames:
                    if not fname.lower().endswith(".md"):
                        continue
                    if "private" in fname.lower():
                        continue
                    full = Path(dirpath) / fname
                    try:
                        rel_parts = full.relative_to(root).parts
                    except ValueError:
                        continue
                    if _is_excluded_rel(rel_parts, excluded):
                        continue
                    # Only resolve symlinks to prevent escapes outside vault root (os.walk has followlinks=False).
                    if full.is_symlink():
                        try:
                            resolved = full.resolve()
                            resolved_rel = resolved.relative_to(root)
                        except (OSError, ValueError):
                            continue
                        if _is_excluded_rel(resolved_rel.parts, excluded):
                            continue
                    rel_posix = "/".join(rel_parts)
                    try:
                        st = full.stat()
                    except OSError:
                        continue
                    file_sig = (st.st_mtime_ns, st.st_size)
                    mtime = st.st_mtime
                    cache_key = (key, rel_posix)
                    seen_keys.add(cache_key)
                    cached_file = _file_cache.get(cache_key)
                    if cached_file and cached_file[0] == file_sig:
                        entries.append(cached_file[1])
                        continue
                    try:
                        text = full.read_text(encoding="utf-8", errors="ignore")
                    except OSError:
                        continue
                    meta, body = _parse_frontmatter(text)
                    stem = full.stem
                    title = str(meta.get("title") or stem).strip()
                    date_str = _extract_date(rel_posix, meta)
                    tags = meta.get("tags") if isinstance(meta.get("tags"), list) else []
                    granola_url = str(meta.get("granola_url") or "")
                    entry = {
                        "relPath": rel_posix,
                        "folder": _folder_label(rel_posix),
                        "title": title,
                        "stem": stem,
                        "date": date_str,
                        "tags": tags,
                        "granolaUrl": granola_url,
                        "obsidianUri": self._obsidian_uri(rel_posix),
                        "snippet": _make_snippet(body, max_len=160),
                        "searchTitle": f"{title} {stem} {' '.join(tags)}".lower(),
                        "searchBody": body.lower(),
                        "titleTokens": _tokenize(re.sub(FILENAME_DATE_RE, "", title)),
                        "mtime": mtime,
                    }
                    _file_cache[cache_key] = (file_sig, entry)
                    entries.append(entry)
            for old_key in [k for k in _file_cache if k[0] == key and k not in seen_keys]:
                _file_cache.pop(old_key, None)
            entries.sort(key=lambda e: (e["date"] or "0000-00-00", e["mtime"]), reverse=True)
            _index_cache[key] = (now, entries)
            return entries

    def health(self) -> dict[str, Any]:
        if not self.vault_path.is_dir():
            return {
                "connected": False,
                "vaultPath": str(self.vault_path),
                "vaultName": self.vault_name,
                "noteCount": 0,
                "meetingNoteCount": 0,
                "detail": f"Vault path not found: {self.vault_path}",
            }
        entries = self._load_index()
        meeting_count = sum(1 for e in entries if _is_meeting_entry(e))
        return {
            "connected": True,
            "vaultPath": str(self.vault_path),
            "vaultName": self.vault_name,
            "noteCount": len(entries),
            "meetingNoteCount": meeting_count,
            "detail": f"Connected ({len(entries)} indexed notes)",
        }

    def search(self, query: str = "", scope: str = "all", limit: int = 25) -> list[dict[str, Any]]:
        entries = self._load_index()
        scope_norm = (scope or "all").strip().lower()
        q = (query or "").strip().lower()
        terms = [t for t in re.split(r"\s+", q) if t]

        scored: list[tuple[int, dict[str, Any]]] = []
        for entry in entries:
            folder_low = entry["folder"].lower()
            is_meeting = _is_meeting_entry(entry)
            if scope_norm == "meetings":
                if not is_meeting:
                    continue
            elif scope_norm == "notes":
                if is_meeting:
                    continue
            elif scope_norm != "all":
                if folder_low != scope_norm:
                    continue
            if not terms:
                scored.append((1, entry))
                continue
            score = 0
            all_match = True
            for term in terms:
                in_title = term in entry["searchTitle"]
                in_body = term in entry["searchBody"]
                if not in_title and not in_body:
                    all_match = False
                    break
                score += 12 if in_title else 3
                if entry["title"].lower().startswith(term):
                    score += 5
            if not all_match:
                continue
            if is_meeting:
                score += 1
            scored.append((score, entry))

        scored.sort(key=lambda pair: (pair[0], pair[1]["date"] or "0000-00-00", pair[1]["mtime"]), reverse=True)
        out: list[dict[str, Any]] = []
        for _, entry in scored[: max(1, min(limit, 80))]:
            snippet = entry["snippet"]
            if q and q not in snippet.lower() and q in entry["searchBody"]:
                snippet = _make_snippet(entry["searchBody"], q)
            out.append(
                {
                    "relPath": entry["relPath"],
                    "folder": entry["folder"],
                    "title": entry["title"],
                    "date": entry["date"],
                    "tags": entry["tags"],
                    "granolaUrl": entry["granolaUrl"],
                    "obsidianUri": entry["obsidianUri"],
                    "snippet": snippet,
                }
            )
        return out

    def browse(self, path: str = "") -> dict[str, Any]:
        prefix = (path or "").strip().replace("\\", "/").strip("/")
        entries = self._load_index()

        def _pack_entry(entry: dict[str, Any]) -> dict[str, Any]:
            return {
                "relPath": entry["relPath"],
                "folder": entry["folder"],
                "title": entry["title"],
                "date": entry["date"],
                "tags": entry["tags"],
                "granolaUrl": entry["granolaUrl"],
                "obsidianUri": entry["obsidianUri"],
                "snippet": entry["snippet"],
            }

        if not prefix:
            folder_counts: dict[str, int] = {}
            folder_subs: dict[str, set[str]] = {}
            root_notes: list[dict[str, Any]] = []
            for entry in entries:
                rel_path = entry["relPath"]
                if "/" in rel_path:
                    top, tail = rel_path.split("/", 1)
                    folder_counts[top] = folder_counts.get(top, 0) + 1
                    if "/" in tail:
                        folder_subs.setdefault(top, set()).add(tail.split("/", 1)[0])
                else:
                    root_notes.append(_pack_entry(entry))
            folders = [
                {
                    "name": name,
                    "path": name,
                    "noteCount": folder_counts[name],
                    "subfolderCount": len(folder_subs.get(name, ())),
                }
                for name in sorted(folder_counts.keys(), key=lambda n: n.lower())
            ]
            return {
                "path": "",
                "breadcrumbs": [{"name": "Vault", "path": ""}],
                "folders": folders,
                "notes": root_notes,
            }

        parts = Path(prefix).parts
        if ".." in parts or _is_excluded_rel(parts):
            raise ObsidianError("Access to private or excluded vault paths is blocked.", status_code=403)

        breadcrumbs = [{"name": "Vault", "path": ""}]
        running = ""
        for seg in prefix.split("/"):
            if not seg:
                continue
            running = f"{running}/{seg}" if running else seg
            breadcrumbs.append({"name": seg, "path": running})

        dir_prefix = prefix + "/"
        folder_counts: dict[str, int] = {}
        folder_subs: dict[str, set[str]] = {}
        direct_notes: list[dict[str, Any]] = []

        for entry in entries:
            if not entry["relPath"].startswith(dir_prefix):
                continue
            rest = entry["relPath"][len(dir_prefix) :]
            if "/" in rest:
                child_name, tail = rest.split("/", 1)
                folder_counts[child_name] = folder_counts.get(child_name, 0) + 1
                if "/" in tail:
                    folder_subs.setdefault(child_name, set()).add(tail.split("/", 1)[0])
            else:
                direct_notes.append(_pack_entry(entry))

        all_date_like = bool(folder_counts) and all(
            re.match(r"^\d{4}-\d{2}", name) for name in folder_counts
        )
        ordered_names = sorted(
            folder_counts.keys(),
            key=(lambda n: n) if all_date_like else (lambda n: n.lower()),
            reverse=all_date_like,
        )
        folders = [
            {
                "name": name,
                "path": f"{prefix}/{name}",
                "noteCount": folder_counts[name],
                "subfolderCount": len(folder_subs.get(name, ())),
            }
            for name in ordered_names
        ]
        return {
            "path": prefix,
            "breadcrumbs": breadcrumbs,
            "folders": folders,
            "notes": direct_notes,
        }

    def read_note(self, rel_path: str) -> dict[str, Any]:
        target, rel_posix = self._resolve_safe(rel_path)
        if not target.is_file():
            raise ObsidianError(f"Note not found: {rel_posix}", status_code=404)
        raw = target.read_text(encoding="utf-8", errors="ignore")
        meta, body = _parse_frontmatter(raw)
        title = str(meta.get("title") or target.stem).strip()
        tags = meta.get("tags") if isinstance(meta.get("tags"), list) else []
        return {
            "relPath": rel_posix,
            "folder": _folder_label(rel_posix),
            "title": title,
            "date": _extract_date(rel_posix, meta),
            "tags": tags,
            "granolaId": str(meta.get("granola_id") or ""),
            "granolaUrl": str(meta.get("granola_url") or ""),
            "obsidianUri": self._obsidian_uri(rel_posix),
            "snippet": _make_snippet(body),
            "content": body,
            "actionItems": _extract_action_items(body),
        }

    def match_for_event(self, title: str, date_str: str, item_key: str | None = None) -> dict[str, Any]:
        entries = self._load_index()
        cleaned_title = SCHEDULING_BOILERPLATE_RE.sub(" ", title or "")
        ev_tokens = _tokenize(cleaned_title) or _tokenize(title)
        target_date = None
        if date_str:
            m = FILENAME_DATE_RE.match(date_str.strip())
            if m:
                try:
                    target_date = datetime.fromisoformat(m.group(1)).date()
                except ValueError:
                    target_date = None

        pinned: list[dict[str, Any]] = []
        pinned_paths: set[str] = set()
        if item_key:
            links = load_obsidian_links().get(item_key, [])
            for p in links:
                try:
                    note = self.read_note(p)
                    pinned.append(
                        {
                            "relPath": note["relPath"],
                            "folder": note["folder"],
                            "title": note["title"],
                            "date": note["date"],
                            "snippet": note["snippet"],
                            "obsidianUri": note["obsidianUri"],
                            "granolaUrl": note["granolaUrl"],
                            "pinned": True,
                        }
                    )
                    pinned_paths.add(note["relPath"])
                except ObsidianError:
                    continue

        exact_scored: list[tuple[int, dict[str, Any]]] = []
        prev_scored: list[tuple[float, str, dict[str, Any]]] = []

        for entry in entries:
            if entry["relPath"] in pinned_paths:
                continue
            is_meeting = _is_meeting_entry(entry)
            note_date = None
            if entry["date"]:
                try:
                    note_date = datetime.fromisoformat(entry["date"]).date()
                except ValueError:
                    note_date = None
            overlap = ev_tokens & entry["titleTokens"]
            union = ev_tokens | entry["titleTokens"]
            jaccard = (len(overlap) / len(union)) if union else 0.0
            strong_title = len(overlap) >= 2 or (len(overlap) >= 1 and jaccard >= 0.45)

            if not is_meeting and not (note_date and strong_title):
                continue

            if target_date and note_date and abs((note_date - target_date).days) <= 1:
                # Same-day meeting notes score highest when title shares words
                score = (len(overlap) * 10) + (5 if note_date == target_date else 1)
                if overlap or (is_meeting and note_date == target_date and len(ev_tokens) == 0):
                    exact_scored.append((score, entry))
                continue

            if target_date and note_date and note_date < target_date - timedelta(days=1):
                if strong_title:
                    prev_scored.append((jaccard + len(overlap) * 0.25, entry["date"], entry))
            elif not target_date and strong_title:
                prev_scored.append((jaccard + len(overlap) * 0.25, entry["date"], entry))

        exact_scored.sort(key=lambda x: (x[0], x[1]["date"]), reverse=True)
        prev_scored.sort(key=lambda x: (x[1], x[0]), reverse=True)

        def pack(entry: dict[str, Any]) -> dict[str, Any]:
            return {
                "relPath": entry["relPath"],
                "folder": entry["folder"],
                "title": entry["title"],
                "date": entry["date"],
                "snippet": entry["snippet"],
                "obsidianUri": entry["obsidianUri"],
                "granolaUrl": entry["granolaUrl"],
                "pinned": False,
            }

        return {
            "pinned": pinned,
            "exactMatches": [pack(e) for _, e in exact_scored[:5]],
            "previousMatches": [pack(e) for _, _, e in prev_scored[:3]],
        }

    def create_prep_note(
        self,
        *,
        title: str,
        date_str: str,
        account: str = "work",
        item_key: str | None = None,
        body: str | None = None,
    ) -> dict[str, Any]:
        m = FILENAME_DATE_RE.match((date_str or "").strip())
        day = m.group(1) if m else datetime.now().strftime("%Y-%m-%d")
        safe_title = _safe_filename_title(title)
        rel_path = f"Meeting Notes/{day} {safe_title}.md"
        target, rel_posix = self._resolve_safe(rel_path)

        created = False
        target.parent.mkdir(parents=True, exist_ok=True)
        heading = re.sub(r"[\r\n]+", " ", title.strip()) or "Meeting Prep"
        frontmatter = (
            "---\n"
            f'title: "{heading.replace(chr(34), chr(39))}"\n'
            f"date: {day}\n"
            f"calendar: {account}\n"
            "tags:\n"
            "  - meeting-prep\n"
            "---\n\n"
        )
        custom_body = (body or "").strip()[:20000]
        if custom_body:
            if not custom_body.startswith("# "):
                content = f"{frontmatter}# {heading}\n\n{custom_body}\n"
            else:
                content = f"{frontmatter}{custom_body}\n"
        else:
            content = (
                f"{frontmatter}"
                f"# {heading}\n\n"
                "Goal: \n\n"
                "1. \n\n"
                "Good to know:\n"
                "- \n"
            )
        try:
            fd = os.open(str(target), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(content)
            created = True
            invalidate_obsidian_cache()
        except FileExistsError:
            created = False

        if item_key:
            self.pin_link(item_key, rel_posix)
        return {"created": created, "note": self.read_note(rel_posix)}

    def merge_granola_note(
        self,
        rel_path: str,
        *,
        granola_id: str,
        granola_url: str,
        synced_at: str,
        merged_markdown: str,
        mode: str = "merge",
        item_key: str | None = None,
    ) -> dict[str, Any]:
        target, rel_posix = self._resolve_safe(rel_path)
        if not target.is_file():
            raise ObsidianError(f"Note not found: {rel_posix}", status_code=404)
        raw = target.read_text(encoding="utf-8", errors="ignore")
        meta, body = _parse_frontmatter(raw)

        # Preserve existing keys & tags while recording Granola sync metadata.
        updated_meta: dict[str, Any] = dict(meta)
        if "title" not in updated_meta:
            updated_meta["title"] = target.stem
        if "granola_id" in updated_meta or granola_id:
            updated_meta["granola_id"] = str(granola_id)
        if granola_url:
            updated_meta["granola_url"] = str(granola_url)
        updated_meta["granola_synced_at"] = str(synced_at)
        updated_meta["granola_sync_mode"] = str(mode)
        raw_tags = updated_meta.get("tags")
        tags = list(raw_tags) if isinstance(raw_tags, list) else ([str(raw_tags)] if raw_tags else [])
        if "granola-synced" not in [str(t).strip().lower() for t in tags]:
            tags.append("granola-synced")
        updated_meta["tags"] = tags

        clean_merged = (merged_markdown or "").strip()
        fenced_block = f"{GRANOLA_BLOCK_START}\n{clean_merged}\n{GRANOLA_BLOCK_END}"

        if GRANOLA_BLOCK_START in body and GRANOLA_BLOCK_END in body:
            s_idx = body.index(GRANOLA_BLOCK_START)
            e_idx = body.index(GRANOLA_BLOCK_END) + len(GRANOLA_BLOCK_END)
            if s_idx < e_idx:
                new_body = body[:s_idx] + fenced_block + body[e_idx:]
            else:
                new_body = f"{fenced_block}\n\n{body.strip()}"
        else:
            trimmed = body.strip()
            heading_line = ""
            prep_rest = trimmed
            if trimmed.startswith("# "):
                first_nl = trimmed.find("\n")
                if first_nl >= 0:
                    heading_line = trimmed[:first_nl].strip()
                    prep_rest = trimmed[first_nl + 1 :].strip()
                else:
                    heading_line = trimmed
                    prep_rest = ""

            parts: list[str] = []
            if heading_line:
                parts.append(heading_line)
            parts.append(fenced_block)
            if prep_rest:
                quoted = "\n".join(f"> {ln}" if ln else ">" for ln in prep_rest.splitlines())
                parts.append(f"{PREP_CALLOUT_HEADER}\n{quoted}")
            new_body = "\n\n".join(parts)

        full_text = _serialize_frontmatter(updated_meta) + new_body.rstrip() + "\n"
        fd, tmp_name = tempfile.mkstemp(dir=str(target.parent), prefix=f".{target.name}.", suffix=".tmp")
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(full_text)
                fh.flush()
                os.fsync(fh.fileno())
            os.replace(tmp_name, target)
        except Exception:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise

        invalidate_obsidian_cache()
        if item_key:
            self.pin_link(item_key, rel_posix)
        return {"relPath": rel_posix, "note": self.read_note(rel_posix)}

    def get_links(self, item_key: str | None = None) -> dict[str, Any]:
        links = load_obsidian_links()
        if not item_key:
            return {"links": links}
        paths = links.get(item_key, [])
        items = []
        for p in paths:
            try:
                note = self.read_note(p)
                items.append(
                    {
                        "relPath": note["relPath"],
                        "folder": note["folder"],
                        "title": note["title"],
                        "date": note["date"],
                        "snippet": note["snippet"],
                        "obsidianUri": note["obsidianUri"],
                        "granolaUrl": note["granolaUrl"],
                        "pinned": True,
                    }
                )
            except ObsidianError:
                continue
        return {"pinned": items}

    def pin_link(self, item_key: str, rel_path: str) -> dict[str, Any]:
        if not item_key:
            raise ObsidianError("itemKey is required.", status_code=400)
        target, rel_posix = self._resolve_safe(rel_path)
        if not target.is_file():
            raise ObsidianError(f"Note not found: {rel_posix}", status_code=404)
        with _json_lock:
            links = load_obsidian_links()
            cur = links.get(item_key, [])
            if rel_posix not in cur:
                cur.append(rel_posix)
                links[item_key] = cur
                save_obsidian_links(links)
        return self.get_links(item_key)

    def unpin_link(self, item_key: str, rel_path: str) -> dict[str, Any]:
        if not item_key:
            raise ObsidianError("itemKey is required.", status_code=400)
        with _json_lock:
            links = load_obsidian_links()
            if item_key in links:
                norm = (rel_path or "").strip().replace("\\", "/").lstrip("/")
                links[item_key] = [p for p in links[item_key] if p != norm]
                if not links[item_key]:
                    links.pop(item_key, None)
                save_obsidian_links(links)
        return self.get_links(item_key)
