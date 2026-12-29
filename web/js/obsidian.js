import { api } from "./api.js";
import { esc, parseDate, safeHref } from "./calendar.js";

export function formatForGranola(content) {
  let text = String(content || "");
  if (text.startsWith("---\n") || text.startsWith("---\r\n")) {
    const lines = text.split(/\r?\n/);
    for (let i = 1; i < Math.min(lines.length, 80); i += 1) {
      if (lines[i].trim() === "---") {
        text = lines.slice(i + 1).join("\n");
        break;
      }
    }
  }
  const out = [];
  for (const rawLine of text.split(/\r?\n/)) {
    const stripped = rawLine.trim();
    if (stripped === "<!-- lumetto:granola-start -->" || stripped === "<!-- lumetto:granola-end -->") {
      continue;
    }
    if (/^#{3,6}\s+/.test(stripped)) {
      out.push(stripped.replace(/^#{3,6}\s+/, "## "));
      continue;
    }
    const callout = stripped.match(/^>\s*\[![a-zA-Z0-9_-]+\][-+]?\s*(.*)$/);
    if (callout) {
      if (callout[1].trim()) out.push(`## ${callout[1].trim()}`);
      continue;
    }
    if (stripped.startsWith(">")) {
      out.push(rawLine.replace(/^>\s?/, ""));
      continue;
    }
    if (/^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)+\|?\s*$/.test(stripped)) {
      continue;
    }
    if (stripped.startsWith("|") && stripped.endsWith("|") && (stripped.match(/\|/g) || []).length >= 2) {
      const cells = stripped.slice(1, -1).split("|").map((c) => c.trim()).filter(Boolean);
      if (cells.length) out.push(`- ${cells.join(" — ")}`);
      continue;
    }
    out.push(rawLine.trimEnd());
  }
  return out.join("\n").replace(/\n{3,}/g, "\n\n").trim();
}

const USAGE_LS_KEY = "lumetto.vaultUsage";
const USAGE_SNOOZE_MS = 30 * 24 * 3600 * 1000;
const SUGGEST_STOP_WORDS = new Set([
  "the", "and", "for", "with", "from", "that", "this", "your", "our", "meeting", "sync", "call",
  "chat", "check", "review", "team", "weekly", "monthly", "session", "zoom", "prep", "notes",
  "note", "update", "follow", "send", "about", "work", "time", "block", "plan", "ask", "email",
  "home", "office", "lunch", "break", "daily", "reset", "day", "week", "month", "today", "tomorrow",
  "new", "get", "set", "make", "take", "pick", "min", "coffee", "dinner",
]);

const VAULT_SUGGEST_CACHE_MS = 60 * 1000;
let _vaultSuggestCache = { key: "", at: 0, results: null };
let _noteReaderSeq = 0;

function loadUsageStore() {
  try {
    const raw = localStorage.getItem(USAGE_LS_KEY);
    if (raw) {
      const parsed = JSON.parse(raw);
      if (parsed && typeof parsed === "object") {
        return {
          epoch: typeof parsed.epoch === "string" ? parsed.epoch : "",
          cursor: typeof parsed.cursor === "string" ? parsed.cursor : "",
          opens: parsed.opens && typeof parsed.opens === "object" ? parsed.opens : {},
          dismissed: parsed.dismissed && typeof parsed.dismissed === "object" ? parsed.dismissed : {},
        };
      }
    }
  } catch { /* ignore storage errors */ }
  return { epoch: "", cursor: "", opens: {}, dismissed: {} };
}

function saveUsageStore(store) {
  try {
    localStorage.setItem(USAGE_LS_KEY, JSON.stringify(store));
  } catch { /* ignore quota errors */ }
}

function localIsoWithOffset(date = new Date()) {
  const pad = (n) => String(n).padStart(2, "0");
  const off = -date.getTimezoneOffset();
  const sign = off >= 0 ? "+" : "-";
  const abs = Math.abs(off);
  const hh = pad(Math.floor(abs / 60));
  const mm = pad(abs % 60);
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}${sign}${hh}:${mm}`;
}

function newClientId() {
  if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
    return crypto.randomUUID();
  }
  return `${Date.now()}-${Math.random().toString(16).slice(2)}`;
}

function mergeOpenTimestamp(store, relPath, iso) {
  const dtMs = Date.parse(iso);
  if (Number.isNaN(dtMs)) return;
  const list = Array.isArray(store.opens[relPath]) ? store.opens[relPath] : [];
  if (list.some((prev) => Math.abs(Date.parse(prev) - dtMs) < 1000)) return;
  const next = [...list, iso].sort((a, b) => Date.parse(a) - Date.parse(b)).slice(-30);
  store.opens[relPath] = next;
  const keys = Object.keys(store.opens);
  if (keys.length > 300) {
    keys.sort((a, b) => {
      const la = store.opens[a];
      const lb = store.opens[b];
      return Date.parse(la[la.length - 1] || 0) - Date.parse(lb[lb.length - 1] || 0);
    });
    delete store.opens[keys[0]];
  }
}

let usageSyncInFlight = null;
export async function syncVaultUsage({ enabled = true } = {}) {
  if (!enabled) return;
  if (usageSyncInFlight) return usageSyncInFlight;
  usageSyncInFlight = (async () => {
    try {
      const store = loadUsageStore();
      let more = true;
      for (let page = 0; more && page < 10; page += 1) {
        const reply = await api.obsidianGetUsage({ since: store.cursor || null, limit: 500 });
        if (store.epoch && reply.epoch && store.epoch !== reply.epoch) {
          store.epoch = reply.epoch;
          store.cursor = "";
          store.opens = {};
          store.dismissed = {};
          saveUsageStore(store);
          continue;
        }
        if (reply.epoch) store.epoch = reply.epoch;
        for (const ev of reply.events || []) {
          if (!ev?.relPath || !ev?.at) continue;
          if (ev.type === "open") {
            mergeOpenTimestamp(store, ev.relPath, ev.at);
          } else if (ev.type === "dismiss") {
            const prev = store.dismissed[ev.relPath];
            if (!prev || Date.parse(ev.at) >= Date.parse(prev)) store.dismissed[ev.relPath] = ev.at;
          } else if (ev.type === "undismiss") {
            const prev = store.dismissed[ev.relPath];
            if (prev && Date.parse(prev) <= Date.parse(ev.at) + 1000) delete store.dismissed[ev.relPath];
          }
        }
        if (reply.cursor) store.cursor = reply.cursor;
        more = Boolean(reply.hasMore);
      }
      saveUsageStore(store);
    } catch { /* keep cached usage offline */ } finally {
      usageSyncInFlight = null;
    }
  })();
  return usageSyncInFlight;
}

export function recordVaultOpen(relPath, { syncEnabled = true } = {}) {
  if (!relPath) return;
  const at = localIsoWithOffset();
  const store = loadUsageStore();
  mergeOpenTimestamp(store, relPath, at);
  saveUsageStore(store);
  if (syncEnabled) {
    api.obsidianPostUsage([{ id: newClientId(), type: "open", relPath, at, device: "web" }]).catch(() => {});
  }
}

export function recordVaultDismiss(relPath, { syncEnabled = true } = {}) {
  if (!relPath) return;
  const at = localIsoWithOffset();
  const store = loadUsageStore();
  store.dismissed[relPath] = at;
  saveUsageStore(store);
  if (syncEnabled) {
    api.obsidianPostUsage([{ id: newClientId(), type: "dismiss", relPath, at, device: "web" }]).catch(() => {});
  }
}

function suggestKeywords(title) {
  return String(title || "")
    .toLowerCase()
    .split(/[^a-z0-9]+/)
    .filter((w) => w.length >= 3 && !SUGGEST_STOP_WORDS.has(w) && !/^\d+$/.test(w));
}

function shortTitle(text) {
  const s = String(text || "").trim();
  return s.length > 38 ? `${s.slice(0, 37).trim()}…` : s;
}

function noteStubFromPath(relPath) {
  const parts = String(relPath || "").split("/");
  const file = parts[parts.length - 1] || relPath;
  const folder = parts.length > 1 ? parts[0] : "Vault";
  const title = file.replace(/\.md$/i, "");
  return {
    relPath,
    folder,
    title,
    date: "",
    snippet: "",
    obsidianUri: `obsidian://open?file=${encodeURIComponent(relPath.replace(/\.md$/i, ""))}`,
  };
}

function dayLabel(dt, now) {
  const d0 = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
  const d1 = new Date(dt.getFullYear(), dt.getMonth(), dt.getDate()).getTime();
  const diff = Math.round((d1 - d0) / 86400000);
  if (diff === 0) return "today";
  if (diff === 1) return "tomorrow";
  if (diff === -1) return "yesterday";
  return dt.toLocaleDateString([], { weekday: "long" });
}

async function computeVaultSuggestions({ pinnedPaths, events = [], now = new Date() }) {
  const store = loadUsageStore();
  const nowMs = now.getTime();
  const monthMs = 30 * 24 * 3600 * 1000;
  const dismissedSet = new Set(
    Object.entries(store.dismissed || {})
      .filter(([, iso]) => nowMs - Date.parse(iso) < USAGE_SNOOZE_MS)
      .map(([path]) => path)
  );
  const candidates = [];

  // 1. Habit candidates from usage history
  const curHour = now.getHours();
  const curDay = now.getDay();
  for (const [relPath, opens] of Object.entries(store.opens || {})) {
    if (!Array.isArray(opens)) continue;
    const recent = opens
      .map((iso) => new Date(iso))
      .filter((dt) => !Number.isNaN(dt.getTime()) && nowMs - dt.getTime() < monthMs);
    if (recent.length < 2) continue;
    const earlier = recent.filter((dt) => dt.toDateString() !== now.toDateString());
    const thisHour = earlier.filter((dt) => {
      const gap = Math.abs(dt.getHours() - curHour);
      return Math.min(gap, 24 - gap) <= 2;
    }).length;
    const thisWeekday = earlier.filter((dt) => dt.getDay() === curDay).length;
    const reason = thisHour >= 2
      ? "Often opened around this time"
      : thisWeekday >= 2
        ? `Often opened on ${now.toLocaleDateString([], { weekday: "long" })}s`
        : `Opened ${recent.length} times this month`;
    candidates.push({
      note: noteStubFromPath(relPath),
      reason,
      score: recent.length + 2 * thisHour + thisWeekday,
    });
  }

  // 2. Upcoming events (next 7 days, up to 4 unique non-OOO non-declined events)
  const soonMs = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 7).getTime();
  const seenTitles = new Set();
  const upcoming = (events || [])
    .filter((ev) => {
      if (!ev || ev.eventType === "outOfOffice" || ev.eventType === "workingLocation" || ev.myResponse === "declined") return false;
      const s = parseDate(ev.start);
      const e = parseDate(ev.end) || s;
      if (!s || !e || e.getTime() <= nowMs || s.getTime() >= soonMs) return false;
      if (!suggestKeywords(ev.summary).length) return false;
      const key = String(ev.summary || "").trim().toLowerCase();
      if (!key || seenTitles.has(key)) return false;
      seenTitles.add(key);
      return true;
    })
    .sort((a, b) => (parseDate(a.start)?.getTime() || 0) - (parseDate(b.start)?.getTime() || 0))
    .slice(0, 4);

  const cacheKey = upcoming
    .map((ev) => {
      const s = parseDate(ev.start);
      const dateStr = s ? `${s.getFullYear()}-${String(s.getMonth() + 1).padStart(2, "0")}-${String(s.getDate()).padStart(2, "0")}` : "";
      return `${String(ev.summary || "").trim().toLowerCase()}@${dateStr}`;
    })
    .join("|");

  let matchResults;
  if (_vaultSuggestCache.results && _vaultSuggestCache.key === cacheKey && nowMs - _vaultSuggestCache.at < VAULT_SUGGEST_CACHE_MS) {
    matchResults = _vaultSuggestCache.results;
  } else {
    matchResults = await Promise.all(
      upcoming.map((ev) => {
        const s = parseDate(ev.start);
        const dateStr = s ? `${s.getFullYear()}-${String(s.getMonth() + 1).padStart(2, "0")}-${String(s.getDate()).padStart(2, "0")}` : "";
        return api.obsidianMatch(ev.summary || "", dateStr).then((res) => ({ ev, s, res })).catch(() => null);
      })
    );
    _vaultSuggestCache = { key: cacheKey, at: nowMs, results: matchResults };
  }

  for (const item of matchResults) {
    if (!item?.res) continue;
    const { ev, s, res } = item;
    const near = Math.max(0, 3 - (s.getTime() - nowMs) / 86400000);
    const reason = `For “${shortTitle(ev.summary)}”, ${dayLabel(s, now)}`;
    const matched = [...(res.exactMatches || []), ...(res.previousMatches || [])].slice(0, 2);
    for (const note of matched) {
      candidates.push({ note, reason, score: 8 + near });
    }
  }

  const best = new Map();
  for (const c of candidates) {
    const path = c.note?.relPath;
    if (!path || pinnedPaths.has(path) || dismissedSet.has(path)) continue;
    const prev = best.get(path);
    if (!prev) {
      best.set(path, { ...c });
    } else {
      const boosted = Math.max(prev.score + 2, c.score);
      const winner = c.score > prev.score ? c : prev;
      best.set(path, { ...winner, score: boosted });
    }
  }
  return Array.from(best.values())
    .sort((a, b) => b.score - a.score || a.note.relPath.localeCompare(b.note.relPath))
    .slice(0, 4);
}

function inlineFormat(escapedLine) {
  let out = escapedLine;
  out = out.replace(/`([^`]+)`/g, "<code>$1</code>");
  out = out.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
  out = out.replace(/\*([^*]+)\*/g, "<em>$1</em>");
  out = out.replace(
    /\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/g,
    '<a href="$2" target="_blank" rel="noreferrer">$1</a>'
  );
  return out;
}

export function renderMarkdownSafe(markdown) {
  const lines = String(markdown || "").split(/\r?\n/);
  const out = [];
  let inList = false;
  let inCode = false;

  const closeList = () => {
    if (inList) {
      out.push("</ul>");
      inList = false;
    }
  };

  for (const rawLine of lines) {
    if (rawLine.trim().startsWith("```")) {
      closeList();
      if (!inCode) {
        out.push("<pre><code>");
        inCode = true;
      } else {
        out.push("</code></pre>");
        inCode = false;
      }
      continue;
    }
    if (inCode) {
      out.push(`${esc(rawLine)}\n`);
      continue;
    }
    const trimmed = rawLine.trim();
    if (!trimmed) {
      closeList();
      continue;
    }
    if (/^---+$/.test(trimmed)) {
      closeList();
      out.push("<hr>");
      continue;
    }
    const hMatch = rawLine.match(/^(#{1,4})\s+(.+)$/);
    if (hMatch) {
      closeList();
      const lvl = Math.min(4, hMatch[1].length);
      out.push(`<h${lvl}>${inlineFormat(esc(hMatch[2]))}</h${lvl}>`);
      continue;
    }
    if (rawLine.startsWith("> ")) {
      closeList();
      out.push(`<blockquote>${inlineFormat(esc(rawLine.slice(2)))}</blockquote>`);
      continue;
    }
    const chkMatch = rawLine.match(/^\s*[-*]\s+\[([ xX])\]\s+(.+)$/);
    if (chkMatch) {
      if (!inList) {
        out.push('<ul class="obs-list">');
        inList = true;
      }
      const checked = chkMatch[1].toLowerCase() === "x";
      out.push(
        `<li class="obs-task ${checked ? "done" : ""}"><span class="obs-box ${checked ? "checked" : ""}" aria-hidden="true"></span><span>${inlineFormat(esc(chkMatch[2]))}</span></li>`
      );
      continue;
    }
    const bulMatch = rawLine.match(/^\s*[-*+]\s+(.+)$/);
    if (bulMatch) {
      if (!inList) {
        out.push('<ul class="obs-list">');
        inList = true;
      }
      out.push(`<li>${inlineFormat(esc(bulMatch[1]))}</li>`);
      continue;
    }
    closeList();
    out.push(`<p>${inlineFormat(esc(rawLine))}</p>`);
  }
  closeList();
  if (inCode) out.push("</code></pre>");
  return out.join("\n");
}

const VAULT_PIN_KEY = "vault:pinned";

const CLOSE_ICON_SVG = `<svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><line x1="18" y1="6" x2="6" y2="18"/><line x1="6" y1="6" x2="18" y2="18"/></svg>`;
const BACK_ICON_SVG = `<svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="15 18 9 12 15 6"/></svg>`;

function formatBackBtnHtml(raw) {
  const clean = String(raw || "Back").replace(/^←\s*/, "");
  return `${BACK_ICON_SVG}<span>${esc(clean)}</span>`;
}

function renderNoteCard(n, { showUnpin = false, vaultPin = null, reason = null, dismissPath = null } = {}) {
  const folderCls = String(n.folder || "vault").toLowerCase().replace(/\s+/g, "-");
  const vaultPinBtn = vaultPin === "pin" || vaultPin === "pinned"
    ? `<button type="button" class="pane-action ${vaultPin === "pinned" ? "is-pinned" : ""}" data-vault-pin="${esc(n.relPath)}" title="${vaultPin === "pinned" ? "Unpin from Vault" : "Pin to Vault"}">${vaultPin === "pinned" ? "Pinned" : "Pin"}</button>`
    : "";
  const dismissBtn = dismissPath
    ? `<button type="button" class="pane-action obs-sugg-dismiss" data-vault-dismiss="${esc(dismissPath)}" title="Dismiss suggestion" aria-label="Dismiss suggestion">${CLOSE_ICON_SVG}</button>`
    : "";
  return `
    <div class="obs-note-item ${reason ? "obs-sugg-item" : ""}">
      <button type="button" class="obs-note-main" data-obs-open="${esc(n.relPath)}">
        <div class="obs-note-top">
          <span class="obs-folder-pill ${esc(folderCls)}">${esc(n.folder || "Vault")}</span>
          ${n.date ? `<span class="obs-date tnum">${esc(n.date)}</span>` : ""}
        </div>
        <div class="obs-note-title">${esc(n.title || n.relPath)}</div>
        ${reason ? `<div class="obs-sugg-reason">${esc(reason)}</div>` : ""}
        ${!reason && n.snippet ? `<div class="obs-note-snip">${esc(n.snippet)}</div>` : ""}
      </button>
      <div class="obs-note-actions">
        ${(() => { const href = safeHref(n.obsidianUri, ["obsidian:"]); return href ? `<a class="pane-action" href="${esc(href)}" title="Open in Obsidian app">Open</a>` : ""; })()}
        ${vaultPinBtn}
        ${dismissBtn}
        ${showUnpin ? `<button type="button" class="pane-action" data-obs-unpin="${esc(n.relPath)}" title="Unpin note">Unpin</button>` : ""}
      </div>
    </div>
  `;
}

export async function openNoteReader({
  titleEl,
  bodyEl,
  relPath,
  pinTarget = null,
  backLabel = "Vault",
  vaultUsageSync = true,
  onBack,
  onPromoteReminder,
  onPromoteCard,
  onPinned,
}) {
  const reqId = ++_noteReaderSeq;
  titleEl.textContent = "Loading note…";
  bodyEl.innerHTML = `<div class="skeleton-stack"><div class="skel-row"></div><div class="skel-row tall"></div></div>`;

  let note;
  let isVaultPinned = false;
  try {
    const [loadedNote, linksRes] = await Promise.all([
      api.obsidianNote(relPath),
      !pinTarget ? api.obsidianLinks(VAULT_PIN_KEY).catch(() => ({ pinned: [] })) : Promise.resolve(null),
    ]);
    if (reqId !== _noteReaderSeq) return;
    note = loadedNote;
    if (linksRes && Array.isArray(linksRes.pinned)) {
      isVaultPinned = linksRes.pinned.some((p) => p.relPath === note.relPath);
    }
  } catch (err) {
    if (reqId !== _noteReaderSeq) return;
    titleEl.textContent = "Obsidian note";
    bodyEl.innerHTML = `
      <div class="notice-banner error"><strong>Could not load note</strong><span>${esc(err.message)}</span></div>
      ${onBack ? `<button type="button" class="btn-ghost" id="obsBackBtn">${esc(backLabel)}</button>` : ""}
    `;
    bodyEl.querySelector("#obsBackBtn")?.addEventListener("click", onBack);
    return;
  }

  titleEl.textContent = note.title;
  recordVaultOpen(note.relPath, { syncEnabled: vaultUsageSync });
  const actionsHtml = (note.actionItems || []).length
    ? `
      <div class="obs-action-strip">
        <div class="obs-strip-head">Action items (<span class="tnum">${note.actionItems.length}</span>)</div>
        ${note.actionItems
          .map(
            (text, idx) => `
            <div class="obs-action-row">
              <span class="obs-action-text">${esc(text)}</span>
              <div class="obs-action-btns">
                <button type="button" class="pane-action" data-prom-rem="${idx}">+ Rem</button>
                <button type="button" class="pane-action" data-prom-card="${idx}">+ Trello</button>
              </div>
            </div>
          `
          )
          .join("")}
      </div>
    `
    : "";

  bodyEl.innerHTML = `
    <div class="obs-reader-bar">
      ${onBack ? `<button type="button" class="pane-action obs-back-btn" id="obsBackBtn">${formatBackBtnHtml(backLabel)}</button>` : ""}
      <div class="obs-reader-links">
        ${pinTarget
          ? `<button type="button" class="pane-action" id="obsPinBtn">Pin to item</button>`
          : `<button type="button" class="pane-action ${isVaultPinned ? "is-pinned" : ""}" id="obsVaultPinBtn">${isVaultPinned ? "Pinned" : "Pin"}</button>`}
        ${(() => { const href = safeHref(note.granolaUrl); return href ? `<a class="pane-action" href="${esc(href)}" target="_blank" rel="noreferrer">Granola</a>` : ""; })()}
        <button type="button" class="pane-action" id="obsCopyGranolaBtn" title="Copy clean Markdown formatted for pasting into Granola">Copy for Granola</button>
        ${(() => { const href = safeHref(note.obsidianUri, ["obsidian:"]); return href ? `<a class="btn-primary obs-open-btn" href="${esc(href)}">Open in Obsidian</a>` : ""; })()}
      </div>
    </div>
    <div class="obs-reader-meta">
      <span class="obs-folder-pill ${esc(note.folder.toLowerCase().replace(/\s+/g, "-"))}">${esc(note.folder)}</span>
      ${note.date ? `<span class="tnum">${esc(note.date)}</span>` : ""}
      <span class="obs-path">${esc(note.relPath)}</span>
    </div>
    ${actionsHtml}
    <div class="obs-selection-bar" id="obsSelBar" hidden>
      <span id="obsSelPreview">Selection</span>
      <div class="obs-action-btns">
        <button type="button" class="pane-action" id="obsSelRem">+ Rem</button>
        <button type="button" class="pane-action" id="obsSelCard">+ Trello</button>
      </div>
    </div>
    <article class="obs-md-body" id="obsMdBody">${renderMarkdownSafe(note.content)}</article>
  `;

  bodyEl.querySelector("#obsBackBtn")?.addEventListener("click", onBack);
  bodyEl.querySelector("#obsCopyGranolaBtn")?.addEventListener("click", async (e) => {
    const btn = e.currentTarget;
    const formatted = formatForGranola(note.content);
    try {
      await navigator.clipboard.writeText(formatted);
      btn.textContent = "Copied!";
    } catch {
      btn.textContent = "Copy failed";
    }
    clearTimeout(btn._copyTimer);
    btn._copyTimer = setTimeout(() => {
      if (btn.isConnected) btn.textContent = "Copy for Granola";
    }, 1600);
  });
  bodyEl.querySelector("#obsPinBtn")?.addEventListener("click", async () => {
    try {
      await api.obsidianPinLink(pinTarget.itemKey, note.relPath);
      if (onPinned) onPinned(note);
    } catch (err) {
      const btn = bodyEl.querySelector("#obsPinBtn");
      if (btn) btn.textContent = err.message.slice(0, 24);
    }
  });
  bodyEl.querySelector("#obsVaultPinBtn")?.addEventListener("click", async (e) => {
    const btn = e.currentTarget;
    btn.disabled = true;
    try {
      if (isVaultPinned) {
        await api.obsidianUnpinLink(VAULT_PIN_KEY, note.relPath);
        isVaultPinned = false;
      } else {
        await api.obsidianPinLink(VAULT_PIN_KEY, note.relPath);
        isVaultPinned = true;
      }
      btn.textContent = isVaultPinned ? "Pinned" : "Pin";
      btn.classList.toggle("is-pinned", isVaultPinned);
    } catch (err) {
      btn.textContent = err.message.slice(0, 24);
    } finally {
      btn.disabled = false;
    }
  });

  bodyEl.querySelectorAll("[data-prom-rem]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const text = note.actionItems[Number(btn.getAttribute("data-prom-rem"))];
      if (text && onPromoteReminder) onPromoteReminder(text, note);
    });
  });
  bodyEl.querySelectorAll("[data-prom-card]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const text = note.actionItems[Number(btn.getAttribute("data-prom-card"))];
      if (text && onPromoteCard) onPromoteCard(text, note);
    });
  });

  // Highlight text -> promote to Reminder or Trello card
  const mdBody = bodyEl.querySelector("#obsMdBody");
  const selBar = bodyEl.querySelector("#obsSelBar");
  const selPreview = bodyEl.querySelector("#obsSelPreview");
  let activeSelection = "";

  const updateSelection = () => {
    const sel = window.getSelection();
    const txt = sel ? sel.toString().trim().replace(/\s+/g, " ") : "";
    if (txt.length >= 4 && sel.anchorNode && mdBody.contains(sel.anchorNode)) {
      activeSelection = txt.slice(0, 200);
      selPreview.textContent = `"${activeSelection.slice(0, 38)}${activeSelection.length > 38 ? "…" : ""}"`;
      selBar.hidden = false;
    } else {
      activeSelection = "";
      selBar.hidden = true;
    }
  };
  mdBody.addEventListener("mouseup", updateSelection);
  mdBody.addEventListener("keyup", updateSelection);
  bodyEl.querySelector("#obsSelRem")?.addEventListener("click", () => {
    if (activeSelection && onPromoteReminder) onPromoteReminder(activeSelection, note);
  });
  bodyEl.querySelector("#obsSelCard")?.addEventListener("click", () => {
    if (activeSelection && onPromoteCard) onPromoteCard(activeSelection, note);
  });
}

export function openVaultDrawer({
  titleEl,
  bodyEl,
  initialQuery = "",
  initialPath = "",
  pinTarget = null,
  events = [],
  vaultUsageSync = true,
  onBack = null,
  onPromoteReminder,
  onPromoteCard,
  onPinned,
}) {
  let scope = "all";
  let query = initialQuery;
  let currentPath = initialPath;
  let pinnedNotes = [];
  let pinnedPaths = new Set();
  let suggestedItems = [];
  let timer = null;
  let viewSeq = 0;

  titleEl.textContent = pinTarget ? `Pin note — ${pinTarget.label}` : "Markdown Vault";
  bodyEl.innerHTML = `
    ${onBack ? `<button type="button" class="pane-action obs-back-btn" id="vaultBackBtn">${formatBackBtnHtml("Back")}</button>` : ""}
    <div class="field" style="gap:8px">
      <input type="search" id="vaultSearchInput" aria-label="Search Markdown Vault notes" placeholder="Search vault notes…" value="${esc(query)}" autofocus>
      <div class="seg" id="vaultScopeTabs" role="group" aria-label="Search scope" ${query.trim() ? "" : "hidden"}>
        <button type="button" class="seg-btn active" data-vscope="all" aria-pressed="true">All</button>
        <button type="button" class="seg-btn" data-vscope="meetings" aria-pressed="false">Meetings</button>
        <button type="button" class="seg-btn" data-vscope="notes" aria-pressed="false">Notes</button>
      </div>
    </div>
    <div class="obs-results" id="vaultResults">
      <div class="skeleton-stack"><div class="skel-row"></div><div class="skel-row"></div></div>
    </div>
  `;

  bodyEl.querySelector("#vaultBackBtn")?.addEventListener("click", onBack);
  const inputEl = bodyEl.querySelector("#vaultSearchInput");
  const scopeTabsEl = bodyEl.querySelector("#vaultScopeTabs");
  const resultsEl = bodyEl.querySelector("#vaultResults");

  const loadVaultPins = async () => {
    if (pinTarget) return;
    try {
      const res = await api.obsidianLinks(VAULT_PIN_KEY);
      pinnedNotes = res.pinned || [];
      pinnedPaths = new Set(pinnedNotes.map((n) => n.relPath));
    } catch {
      pinnedNotes = [];
      pinnedPaths = new Set();
    }
  };

  const wireNoteHandlers = () => {
    resultsEl.querySelectorAll("[data-obs-open]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const path = btn.getAttribute("data-obs-open");
        openNoteReader({
          titleEl,
          bodyEl,
          relPath: path,
          pinTarget,
          vaultUsageSync,
          backLabel: query.trim() ? "Results" : "Folders",
          onBack: () => openVaultDrawer({
            titleEl,
            bodyEl,
            initialQuery: query,
            initialPath: currentPath,
            pinTarget,
            events,
            vaultUsageSync,
            onBack,
            onPromoteReminder,
            onPromoteCard,
            onPinned,
          }),
          onPromoteReminder,
          onPromoteCard,
          onPinned,
        });
      });
    });

    resultsEl.querySelectorAll("[data-vault-pin]").forEach((btn) => {
      btn.addEventListener("click", async (e) => {
        e.stopPropagation();
        const path = btn.getAttribute("data-vault-pin");
        btn.disabled = true;
        try {
          if (pinnedPaths.has(path)) {
            await api.obsidianUnpinLink(VAULT_PIN_KEY, path);
          } else {
            await api.obsidianPinLink(VAULT_PIN_KEY, path);
          }
          await loadVaultPins();
          await renderView();
        } catch (err) {
          btn.disabled = false;
          let errBanner = resultsEl.querySelector("#vaultPinError");
          if (!errBanner) {
            errBanner = document.createElement("div");
            errBanner.id = "vaultPinError";
            errBanner.setAttribute("role", "alert");
            errBanner.className = "notice-banner error";
            resultsEl.prepend(errBanner);
          }
          errBanner.textContent = `Could not update pin: ${err?.message || "request failed"}`;
        }
      });
    });

    resultsEl.querySelectorAll("[data-vault-dismiss]").forEach((btn) => {
      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        const path = btn.getAttribute("data-vault-dismiss");
        recordVaultDismiss(path, { syncEnabled: vaultUsageSync });
        suggestedItems = suggestedItems.filter((s) => s.note.relPath !== path);
        renderView();
      });
    });

    resultsEl.querySelectorAll("[data-obs-folder]").forEach((btn) => {
      btn.addEventListener("click", () => {
        currentPath = btn.getAttribute("data-obs-folder") || "";
        renderView();
      });
    });
  };

  const folderSvg = `<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M22 19a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h5l2 3h9a2 2 0 0 1 2 2z"/></svg>`;

  const renderView = async () => {
    const seq = ++viewSeq;
    const trimmed = query.trim();
    scopeTabsEl.hidden = !trimmed;

    if (trimmed) {
      try {
        const res = await api.obsidianSearch(trimmed, scope, 30);
        if (seq !== viewSeq) return;
        const list = res.results || [];
        if (!list.length) {
          resultsEl.innerHTML = `<div class="empty-state"><strong>No matching notes</strong><span>Try another keyword or folder scope. Private files and Health logs are excluded automatically.</span></div>`;
          return;
        }
        resultsEl.innerHTML = list
          .map((n) => renderNoteCard(n, {
            vaultPin: !pinTarget ? (pinnedPaths.has(n.relPath) ? "pinned" : "pin") : null,
          }))
          .join("");
        wireNoteHandlers();
      } catch (err) {
        if (seq !== viewSeq) return;
        resultsEl.innerHTML = `<div class="notice-banner error"><strong>Vault search error</strong><span>${esc(err.message)}</span></div>`;
      }
      return;
    }

    try {
      const res = await api.obsidianBrowse(currentPath);
      if (seq !== viewSeq) return;
      let html = "";

      if (!pinTarget && !currentPath && suggestedItems.length) {
        html += `<div class="obs-subhead">Suggested</div>`;
        html += suggestedItems
          .map((s) => renderNoteCard(s.note, {
            vaultPin: "pin",
            reason: s.reason,
            dismissPath: s.note.relPath,
          }))
          .join("");
      }

      if (!pinTarget && !currentPath && pinnedNotes.length) {
        html += `<div class="obs-subhead">Pinned</div>`;
        html += pinnedNotes.map((n) => renderNoteCard(n, { vaultPin: "pinned" })).join("");
      }

      if (currentPath && (res.breadcrumbs || []).length > 1) {
        html += `<nav class="obs-breadcrumbs" aria-label="Vault folder path">` +
          res.breadcrumbs
            .map((c, idx) => {
              const sep = idx > 0 ? `<span class="obs-crumb-sep">/</span>` : "";
              return `${sep}<button type="button" class="obs-crumb ${idx === res.breadcrumbs.length - 1 ? "current" : ""}" data-obs-folder="${esc(c.path)}">${esc(c.name)}</button>`;
            })
            .join("") +
          `</nav>`;
      }

      const folders = res.folders || [];
      const notes = res.notes || [];
      if (folders.length) {
        if (!pinTarget && !currentPath && pinnedNotes.length) {
          html += `<div class="obs-subhead">Folders</div>`;
        }
        html += folders
          .map((f) => {
            const meta = f.noteCount === 1 ? "1 note" : `${f.noteCount} notes`;
            return `
              <button type="button" class="obs-folder-row" data-obs-folder="${esc(f.path)}">
                <span class="obs-folder-icon">${folderSvg}</span>
                <span class="obs-folder-name">${esc(f.name)}</span>
                <span class="obs-folder-count tnum">${esc(meta)}</span>
              </button>
            `;
          })
          .join("");
      }

      if (notes.length) {
        if (folders.length || currentPath) {
          html += `<div class="obs-subhead">Notes (<span class="tnum">${notes.length}</span>)</div>`;
        }
        html += notes
          .map((n) => renderNoteCard(n, {
            vaultPin: !pinTarget ? (pinnedPaths.has(n.relPath) ? "pinned" : "pin") : null,
          }))
          .join("");
      }

      if (!folders.length && !notes.length && (pinTarget || currentPath || !pinnedNotes.length)) {
        html += `<div class="empty-state"><strong>Empty folder</strong><span>No indexed notes here. Private files and Health logs are excluded automatically.</span></div>`;
      }

      resultsEl.innerHTML = html;
      wireNoteHandlers();
    } catch (err) {
      if (seq !== viewSeq) return;
      resultsEl.innerHTML = `<div class="notice-banner error"><strong>Vault error</strong><span>${esc(err.message)}</span></div>`;
    }
  };

  bodyEl.querySelectorAll("[data-vscope]").forEach((btn) => {
    btn.addEventListener("click", () => {
      scope = btn.getAttribute("data-vscope");
      bodyEl.querySelectorAll("[data-vscope]").forEach((b) => {
        const on = b === btn;
        b.classList.toggle("active", on);
        b.setAttribute("aria-pressed", String(on));
      });
      renderView();
    });
  });

  inputEl.addEventListener("input", () => {
    query = inputEl.value;
    clearTimeout(timer);
    timer = setTimeout(renderView, 180);
  });

  const myInitSeq = (bodyEl._vaultInitSeq = (bodyEl._vaultInitSeq || 0) + 1);
  (async () => {
    await Promise.all([
      loadVaultPins(),
      !pinTarget && vaultUsageSync ? syncVaultUsage({ enabled: true }) : Promise.resolve(),
    ]);
    if (myInitSeq !== bodyEl._vaultInitSeq) return;
    if (!pinTarget) {
      suggestedItems = await computeVaultSuggestions({ pinnedPaths, events }).catch(() => []);
      if (myInitSeq !== bodyEl._vaultInitSeq) return;
    }
    await renderView();
  })();
  setTimeout(() => inputEl.focus(), 20);
}

export async function mountObsidianSection(container, {
  itemKey,
  title,
  dateStr = "",
  account = "work",
  attendees = [],
  isEvent = false,
  onOpenNote,
  onFindPin,
  onCreatedPrep,
  onAiPrepNote,
  onScheduleSlot,
  onUnpinError,
}) {
  if (!container) return;
  container.innerHTML = `
    <div class="obs-section">
      <div class="obs-section-head">
        <h3>Obsidian</h3>
        <div class="obs-section-btns">
          ${isEvent ? (onAiPrepNote
            ? `<button type="button" class="pane-action" data-obs-ai-prep>Prep AI notes</button>`
            : `<button type="button" class="pane-action" data-obs-prep>+ Prep note</button>`) : ""}
          <button type="button" class="pane-action" data-obs-find>+ Pin note</button>
        </div>
      </div>
      <div class="obs-section-body"><span class="hint">Checking vault…</span></div>
    </div>
  `;
  const body = container.querySelector(".obs-section-body");
  container.querySelector("[data-obs-find]")?.addEventListener("click", onFindPin);
  container.querySelector("[data-obs-ai-prep]")?.addEventListener("click", () => onAiPrepNote?.());
  container.querySelector("[data-obs-prep]")?.addEventListener("click", async () => {
    try {
      const res = await api.obsidianCreatePrepNote({ title, date: dateStr, account, itemKey });
      if (onCreatedPrep) onCreatedPrep(res);
      else onOpenNote(res.note.relPath);
    } catch (err) {
      body.innerHTML = `<div class="notice-banner error"><span>${esc(err.message)}</span></div>`;
    }
  });

  const refresh = async () => {
    try {
      const data = isEvent ? await api.obsidianMatch(title, dateStr, itemKey) : await api.obsidianMatch("", "", itemKey);
      const pinned = data.pinned || [];
      const exact = data.exactMatches || [];
      const prev = data.previousMatches || [];
      let html = "";
      if (pinned.length) {
        html += `<div class="obs-subhead">Pinned</div>` + pinned.map((n) => renderNoteCard(n, { showUnpin: true })).join("");
      }
      if (exact.length) {
        html += `<div class="obs-subhead">Matched for this date</div>` + exact.map((n) => renderNoteCard(n)).join("");
      }
      if (prev.length) {
        html += `<div class="obs-subhead">Previous meetings</div>` + prev.map((n) => renderNoteCard(n)).join("");
      }
      if (!html) {
        html = `<span class="hint">${isEvent ? "No matching Meeting Notes yet. Click Prep AI notes or pin a vault note." : "No notes pinned yet. Pin any vault note for quick reference."}</span>`;
      }
      body.innerHTML = html;

      body.querySelectorAll("[data-obs-open]").forEach((btn) => {
        btn.addEventListener("click", () => onOpenNote(btn.getAttribute("data-obs-open")));
      });
      body.querySelectorAll("[data-obs-unpin]").forEach((btn) => {
        btn.addEventListener("click", async () => {
          try {
            await api.obsidianUnpinLink(itemKey, btn.getAttribute("data-obs-unpin"));
            await refresh();
          } catch (err) {
            if (onUnpinError) onUnpinError(err.message);
          }
        });
      });
    } catch (err) {
      body.innerHTML = `<span class="hint">Vault unavailable: ${esc(err.message)}</span>`;
    }
  };
  await refresh();
}
