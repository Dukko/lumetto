const API_BASE = "/api/v1";
let lastWriteAt = 0;

export function getLastWriteAt() {
  return lastWriteAt;
}

async function request(path, { method = "GET", body = null } = {}) {
  const isWrite = String(method).toUpperCase() !== "GET";
  if (isWrite) lastWriteAt = Date.now();
  const url = `${API_BASE}${path}`;
  const headers = { Accept: "application/json" };
  const opts = { method, headers, credentials: "same-origin", redirect: "manual" };
  if (body !== null) {
    headers["Content-Type"] = "application/json";
    opts.body = JSON.stringify(body);
  }
  const resp = await fetch(url, opts);
  if (isWrite) lastWriteAt = Date.now();
  if (resp.type === "opaqueredirect" || resp.status === 0) {
    const err = new Error("Access session expired — reload the page to sign in again.");
    err.status = 401;
    throw err;
  }
  const data = await resp.json().catch(() => ({}));
  if (!resp.ok) {
    const detailMsg = typeof data.detail === "object" && data.detail
      ? (data.detail.message || data.detail.error)
      : data.detail;
    const msg = detailMsg || data.error || `Request failed (${resp.status})`;
    const err = new Error(msg);
    err.status = resp.status;
    err.payload = data.detail || data;
    throw err;
  }
  return data;
}

export const api = {
  getOverview: async (days = 7, refresh = false, start = null, end = null, etag = null, allCalendars = true, icloud = true) => {
    const qs = new URLSearchParams({ days: String(days) });
    if (refresh) qs.set("refresh", "1");
    if (allCalendars) qs.set("allCalendars", "1");
    if (icloud) qs.set("icloud", "1");
    if (start) qs.set("start", start);
    if (end) qs.set("end", end);
    const headers = { Accept: "application/json" };
    if (etag && !refresh) headers["If-None-Match"] = etag;
    const resp = await fetch(`${API_BASE}/overview?${qs.toString()}`, {
      method: "GET",
      headers,
      credentials: "same-origin",
      redirect: "manual",
    });
    if (resp.type === "opaqueredirect" || resp.status === 0) {
      const err = new Error("Access session expired — reload the page to sign in again.");
      err.status = 401;
      throw err;
    }
    if (resp.status === 304) {
      return { notModified: true, etag: resp.headers.get("etag") || etag };
    }
    const data = await resp.json().catch(() => ({}));
    if (!resp.ok) {
      const msg = data.detail || data.error || `Request failed (${resp.status})`;
      const err = new Error(msg);
      err.status = resp.status;
      throw err;
    }
    return { notModified: false, etag: resp.headers.get("etag"), data };
  },
  getCalendarEvents: (start, end, allCalendars = true, icloud = true) => {
    const qs = new URLSearchParams();
    if (allCalendars) qs.set("allCalendars", "1");
    if (icloud) qs.set("icloud", "1");
    if (start) qs.set("start", start);
    if (end) qs.set("end", end);
    return request(`/calendar/events?${qs.toString()}`);
  },
  getCalendars: (refresh = false, icloud = true, includeMeta = true) => {
    const qs = new URLSearchParams();
    if (refresh) qs.set("refresh", "1");
    if (icloud) qs.set("icloud", "1");
    if (includeMeta) qs.set("includeMeta", "1");
    const q = qs.toString();
    return request(`/calendar/calendars${q ? `?${q}` : ""}`);
  },
  createCalendar: (payload) => request("/calendar/calendars", { method: "POST", body: payload }),
  subscribeCalendar: (payload) => request("/calendar/calendars/subscribe", { method: "POST", body: payload }),
  updateCalendar: (account, calendarId, payload) =>
    request(`/calendar/calendars/${encodeURIComponent(account)}/${encodeURIComponent(calendarId)}`, {
      method: "PATCH",
      body: payload,
    }),
  deleteCalendar: (account, calendarId, permanent = false) =>
    request(`/calendar/calendars/${encodeURIComponent(account)}/${encodeURIComponent(calendarId)}?permanent=${permanent ? "1" : "0"}`, {
      method: "DELETE",
    }),
  getPreferences: ({ groups = null, since = null } = {}) => {
    const qs = new URLSearchParams();
    if (Array.isArray(groups) && groups.length) qs.set("groups", groups.join(","));
    if (since !== null && since !== undefined && since !== "") qs.set("since", String(since));
    const q = qs.toString();
    return request(`/preferences${q ? `?${q}` : ""}`);
  },
  patchPreferences: (items, device = "web") =>
    request("/preferences", { method: "PATCH", body: { device, items } }),
  getEntitlements: () => request("/entitlements"),
  getChangelog: () => request("/changelog"),
  getConnections: () => request("/settings/connections"),
  saveConnections: (payload) => request("/settings/connections", { method: "POST", body: payload }),
  disconnectGoogle: (account) => request(`/auth/google/disconnect?account=${encodeURIComponent(account)}`, { method: "POST" }),

  createEvent: (payload) => request("/calendar/events", { method: "POST", body: payload }),
  updateEvent: (account, calendarId, eventId, payload) =>
    request(`/calendar/events/${encodeURIComponent(account)}/${encodeURIComponent(calendarId)}/${encodeURIComponent(eventId)}`, {
      method: "PATCH",
      body: payload,
    }),
  deleteEvent: (account, calendarId, eventId, scope = "this") => {
    const qs = scope === "all" ? "?scope=all" : "";
    return request(`/calendar/events/${encodeURIComponent(account)}/${encodeURIComponent(calendarId)}/${encodeURIComponent(eventId)}${qs}`, {
      method: "DELETE",
    });
  },
  rsvpEvent: (account, calendarId, eventId, response, scope = "this") =>
    request(`/calendar/events/${encodeURIComponent(account)}/${encodeURIComponent(calendarId)}/${encodeURIComponent(eventId)}/rsvp`, {
      method: "POST",
      body: { response, scope },
    }),

  createReminder: (payload) => request("/reminders", { method: "POST", body: payload }),
  patchReminder: (id, payload) =>
    request(`/reminders/${encodeURIComponent(id)}`, { method: "PATCH", body: payload }),
  deleteReminder: (id) =>
    request(`/reminders/${encodeURIComponent(id)}`, { method: "DELETE" }),

  createCard: (payload) => request("/trello/cards", { method: "POST", body: payload }),
  updateCard: (id, payload) =>
    request(`/trello/cards/${encodeURIComponent(id)}`, { method: "PATCH", body: payload }),
  setCheckItem: (cardId, checkItemId, complete) =>
    request(`/trello/cards/${encodeURIComponent(cardId)}/checkItem/${encodeURIComponent(checkItemId)}`, {
      method: "PATCH",
      body: { complete },
    }),

  search: ({ q, scope = "all", limit = 30 }) => {
    const qs = new URLSearchParams({ q: q || "", scope, limit: String(limit) });
    return request(`/search?${qs.toString()}`);
  },
  obsidianSearch: (q, scope = "all", limit = 25) => {
    const qs = new URLSearchParams({ q: q || "", scope, limit: String(limit) });
    return request(`/obsidian/search?${qs.toString()}`);
  },
  obsidianBrowse: (path = "") => {
    const qs = new URLSearchParams();
    if (path) qs.set("path", path);
    return request(`/obsidian/browse${qs.toString() ? `?${qs.toString()}` : ""}`);
  },
  obsidianNote: (path) =>
    request(`/obsidian/note?path=${encodeURIComponent(path)}`),
  obsidianLinks: (itemKey) =>
    request(`/obsidian/links?itemKey=${encodeURIComponent(itemKey)}`),
  obsidianMatch: (title, date, itemKey = "") => {
    const qs = new URLSearchParams({ title: title || "", date: date || "" });
    if (itemKey) qs.set("itemKey", itemKey);
    return request(`/obsidian/match?${qs.toString()}`);
  },
  obsidianCreatePrepNote: (payload) =>
    request("/obsidian/prep-note", { method: "POST", body: payload }),
  obsidianPinLink: (itemKey, path) =>
    request("/obsidian/links", { method: "POST", body: { itemKey, path } }),
  obsidianUnpinLink: (itemKey, path) =>
    request("/obsidian/links", { method: "DELETE", body: { itemKey, path } }),
  obsidianGetUsage: ({ since = null, limit = 500 } = {}) => {
    const qs = new URLSearchParams({ limit: String(limit) });
    if (since !== null && since !== undefined && since !== "") qs.set("since", String(since));
    return request(`/obsidian/usage?${qs.toString()}`);
  },
  obsidianPostUsage: (events) =>
    request("/obsidian/usage", { method: "POST", body: { events } }),

  listTokens: () => request("/settings/tokens"),
  createToken: (name) => request("/settings/tokens", { method: "POST", body: { name } }),
  revokeToken: (id) => request(`/settings/tokens/${encodeURIComponent(id)}`, { method: "DELETE" }),

  parseCapture: (text, defaultAccount = "personal") =>
    request("/capture/parse", { method: "POST", body: { text, defaultAccount } }),
  runCapture: (text, defaultAccount = "personal", listId = null, calendarId = null) =>
    request("/capture", { method: "POST", body: { text, defaultAccount, listId, calendarId } }),

  getFreeSlots: ({ days = 5, duration = 60, workStart = 9, workEnd = 16, buffer = 15 } = {}) => {
    const qs = new URLSearchParams({
      days: String(days),
      duration: String(duration),
      workStart: String(workStart),
      workEnd: String(workEnd),
      buffer: String(buffer),
    });
    return request(`/calendar/free-slots?${qs.toString()}`);
  },
  createTimeblock: (payload) => request("/timeblocks", { method: "POST", body: payload }),
  planTimeblocks: (payload) => request("/timeblocks/plan", { method: "POST", body: payload }),
  createTimeblocksBatch: (payload) => request("/timeblocks/batch", { method: "POST", body: payload }),
  organizeDay: (payload) => request("/timeblocks/organize-day", { method: "POST", body: payload }),
  applyOrganizeDay: (payload) => request("/timeblocks/organize-day/apply", { method: "POST", body: payload }),
  completeTimeblock: (eventKey) => request(`/timeblocks/${encodeURIComponent(eventKey)}/complete`, { method: "POST" }),

  getMirrorConfig: () => request("/mirror/config"),
  saveMirrorConfig: (payload) => request("/mirror/config", { method: "POST", body: payload }),
  syncMirrors: (payload = { dryRun: true }) => request("/mirror/sync", { method: "POST", body: payload }),

  getAiStatus: (refresh = false) =>
    request(`/ai/status${refresh ? "?refresh=1" : ""}`),
  executeAiAction: (tool, args) =>
    request("/ai/actions/execute", { method: "POST", body: { tool, args } }),
  getAutoPrepConfig: () => request("/ai/autoprep/config"),
  saveAutoPrepConfig: (payload) => request("/ai/autoprep/config", { method: "POST", body: payload }),
  runAutoPrep: (payload = { dryRun: true }) => request("/ai/autoprep/run", { method: "POST", body: payload }),
  disconnectGranola: () => request("/auth/granola/disconnect", { method: "POST" }),
  getGranolaConfig: () => request("/granola/config"),
  saveGranolaConfig: (payload) => request("/granola/config", { method: "POST", body: payload }),
  syncGranola: (payload = { dryRun: false }) => request("/granola/sync", { method: "POST", body: payload }),
  streamAiChat: async ({ model, messages, context = null, signal = null, onEvent }) => {
    const resp = await fetch(`${API_BASE}/ai/chat`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Accept: "text/event-stream" },
      credentials: "same-origin",
      redirect: "manual",
      signal,
      body: JSON.stringify({ model, messages, context }),
    });
    if (resp.type === "opaqueredirect" || resp.status === 0) {
      throw new Error("Access session expired — reload the page to sign in again.");
    }
    if (!resp.ok) {
      const data = await resp.json().catch(() => ({}));
      const detailMsg = typeof data.detail === "object" && data.detail ? (data.detail.message || data.detail.error) : data.detail;
    const err = new Error(detailMsg || data.error || `Request failed (${resp.status})`);
    err.status = resp.status;
    err.payload = data.detail || data;
    throw err;
    }
    if (!resp.body) {
      throw new Error("Streaming response unavailable.");
    }
    const reader = resp.body.getReader();
    const decoder = new TextDecoder();
    let buffer = "";
    const flushBlock = (block) => {
      if (!block.trim()) return;
      let eventName = "message";
      const dataLines = [];
      for (const rawLine of block.split(/\r?\n/)) {
        if (rawLine.startsWith("event:")) eventName = rawLine.slice(6).trim();
        else if (rawLine.startsWith("data:")) dataLines.push(rawLine.slice(5).trim());
      }
      if (!dataLines.length) return;
      let payload = {};
      try {
        payload = JSON.parse(dataLines.join("\n"));
      } catch {
        payload = { text: dataLines.join("\n") };
      }
      onEvent?.(eventName, payload);
    };
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });
      const parts = buffer.split(/\r?\n\r?\n/);
      buffer = parts.pop() || "";
      for (const part of parts) flushBlock(part);
    }
    if (buffer.trim()) flushBlock(buffer);
  },
};
