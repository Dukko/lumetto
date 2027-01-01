import { renderIconHtml } from "./icons.js";

function bindDayScroll(mountEl, onEdgeShift) {
  mountEl._onEdgeShift = onEdgeShift;
  if (mountEl._dayScrollBound) return;
  mountEl._dayScrollBound = true;

  let axis = null;
  let accumX = 0;
  let idleTimer = null;
  let cooldownUntil = 0;

  mountEl.addEventListener("wheel", (e) => {
    if (e.ctrlKey || e.metaKey) return;
    if (idleTimer) clearTimeout(idleTimer);
    idleTimer = setTimeout(() => {
      axis = null;
      accumX = 0;
    }, 180);

    let dx = e.deltaX;
    let dy = e.deltaY;
    if (e.shiftKey && Math.abs(dy) > Math.abs(dx)) {
      dx = dy;
      dy = 0;
    }
    if (dx === 0 && dy === 0) return;

    if (axis === null) {
      axis = (e.shiftKey || Math.abs(dx) > Math.abs(dy) * 1.15) ? "x" : "y";
    }
    if (axis !== "x" || dx === 0) return;

    const bodyScroll = mountEl.querySelector(".cal-body-scroll");
    if (bodyScroll) {
      const maxScrollX = bodyScroll.scrollWidth - bodyScroll.clientWidth;
      if (maxScrollX > 4) {
        const atLeft = bodyScroll.scrollLeft <= 1;
        const atRight = bodyScroll.scrollLeft >= maxScrollX - 1;
        if ((dx < 0 && !atLeft) || (dx > 0 && !atRight)) {
          return;
        }
      }
    }

    e.preventDefault();
    const isLineNotch = e.deltaMode === 1;
    const now = Date.now();
    if (!isLineNotch && now < cooldownUntil) {
      accumX = 0;
      return;
    }

    const firstCol = mountEl.querySelector(".cal-day-col");
    const colWidth = firstCol ? firstCol.getBoundingClientRect().width : 160;
    const stepPx = Math.max(60, Math.min(120, colWidth * 0.45));

    if (isLineNotch) {
      const dir = dx > 0 ? 1 : -1;
      accumX = 0;
      cooldownUntil = now + 100;
      mountEl._onEdgeShift?.(dir);
      return;
    }

    accumX += dx;
    if (Math.abs(accumX) >= stepPx) {
      const dir = accumX > 0 ? 1 : -1;
      accumX = 0;
      cooldownUntil = now + 130;
      mountEl._onEdgeShift?.(dir);
    }
  }, { passive: false });

  let touchStartX = null;
  let touchStartY = null;
  let touchAtLeft = true;
  let touchAtRight = true;

  mountEl.addEventListener("touchstart", (e) => {
    if (e.touches.length !== 1) {
      touchStartX = null;
      return;
    }
    const t = e.touches[0];
    touchStartX = t.clientX;
    touchStartY = t.clientY;
    const bodyScroll = mountEl.querySelector(".cal-body-scroll");
    if (bodyScroll) {
      const maxScrollX = bodyScroll.scrollWidth - bodyScroll.clientWidth;
      touchAtLeft = maxScrollX <= 4 || bodyScroll.scrollLeft <= 1;
      touchAtRight = maxScrollX <= 4 || bodyScroll.scrollLeft >= maxScrollX - 1;
    } else {
      touchAtLeft = true;
      touchAtRight = true;
    }
  }, { passive: true });

  mountEl.addEventListener("touchend", (e) => {
    if (touchStartX === null || !e.changedTouches.length) return;
    const t = e.changedTouches[0];
    const dx = t.clientX - touchStartX;
    const dy = t.clientY - touchStartY;
    touchStartX = null;
    touchStartY = null;
    if (Math.abs(dx) < 55 || Math.abs(dx) <= Math.abs(dy) * 1.5) return;
    if (dx < 0 && touchAtRight) {
      mountEl._onEdgeShift?.(1);
    } else if (dx > 0 && touchAtLeft) {
      mountEl._onEdgeShift?.(-1);
    }
  }, { passive: true });
}

export function esc(str) {
  return String(str ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

export function safeHref(raw, allowedSchemes = ["https:", "http:"]) {
  if (!raw || typeof raw !== "string") return null;
  const trimmed = raw.trim();
  if (!trimmed) return null;
  try {
    const u = new URL(trimmed);
    return allowedSchemes.includes(u.protocol) ? trimmed : null;
  } catch {
    return null;
  }
}

const LAMP_LEAD_MIN = 15;
const LAMP_DURATION_MIN = 180;

function computeLampBeamGeometry(now = new Date()) {
  const nowMins = now.getHours() * 60 + now.getMinutes();
  const startMin = Math.max(HOUR_START * 60, nowMins - LAMP_LEAD_MIN);
  const endMin = Math.min(HOUR_END * 60, nowMins + LAMP_DURATION_MIN);
  const totalPx = gridHeight();
  const topPx = Math.max(0, ((startMin - HOUR_START * 60) / 60) * HOUR_PX);
  const bottomPx = Math.min(totalPx, ((endMin - HOUR_START * 60) / 60) * HOUR_PX);
  return {
    show: startMin < endMin,
    topPx,
    bottomPx,
    heightPx: Math.max(0, bottomPx - topPx),
    tailPx: Math.max(0, totalPx - bottomPx),
  };
}

export function updateCalendarNowLine(mountEl) {
  if (!mountEl) return { dayChanged: false };
  const now = new Date();
  const todayKey = localDayKey(now);
  const todayHead = mountEl.querySelector(".cal-day-head.is-today");
  if (todayHead && todayHead.getAttribute("data-day-head") !== todayKey) {
    return { dayChanged: true };
  }
  const nowMins = now.getHours() * 60 + now.getMinutes();
  const showNow = nowMins >= HOUR_START * 60 && nowMins <= HOUR_END * 60;
  const nowTop = ((nowMins - HOUR_START * 60) / 60) * HOUR_PX;
  const pill = mountEl.querySelector(".cal-now-pill");
  if (pill) {
    pill.style.top = `${nowTop}px`;
    pill.textContent = fmtCompactNow(now);
    pill.hidden = !showNow;
  }
  mountEl.querySelectorAll(".cal-now-line").forEach((line) => {
    line.style.top = `${nowTop}px`;
    line.hidden = !showNow;
  });
  const beam = mountEl.querySelector(".cal-lamp-beam");
  if (beam) {
    const geom = computeLampBeamGeometry(now);
    const topVeil = mountEl.querySelector(".cal-lamp-veil-top");
    const botVeil = mountEl.querySelector(".cal-lamp-veil-bottom");
    beam.hidden = !geom.show;
    beam.style.top = `${geom.topPx}px`;
    beam.style.height = `${geom.heightPx}px`;
    if (topVeil) {
      topVeil.hidden = geom.topPx <= 0;
      topVeil.style.height = `${geom.topPx}px`;
    }
    if (botVeil) {
      botVeil.hidden = geom.tailPx <= 0;
      botVeil.style.height = `${geom.tailPx}px`;
    }
  }
  return { dayChanged: false };
}

let HOUR_START = 6;
let HOUR_END = 23;
let HOUR_PX = 60;
let DEFAULT_CREATE_MINS = 60;

function gridHeight() {
  return (HOUR_END - HOUR_START) * HOUR_PX;
}

let hasInitialScrolled = false;
let activeEventDrag = null;
let activeExternalDrag = null;

export function setExternalDrag(payload) {
  activeExternalDrag = payload || null;
  stopEdgeAutoPan();
  edgeScrollState.h5EnteredInterior = false;
}

export function getExternalDrag() {
  return activeExternalDrag;
}

export function clearExternalDrag() {
  activeExternalDrag = null;
  stopEdgeAutoPan();
}

export function hasExternalDrag(e) {
  if (activeExternalDrag) return true;
  const types = e?.dataTransfer?.types;
  return Boolean(types && Array.from(types).includes("application/x-lumetto"));
}

export function readExternalDrag(e) {
  const raw = e?.dataTransfer?.getData("application/x-lumetto");
  if (raw) {
    try {
      return JSON.parse(raw);
    } catch { /* fall through to activeExternalDrag */ }
  }
  return activeExternalDrag;
}

let edgeScrollState = {
  rafId: null,
  dwellTimer: null,
  repeatTimer: null,
  panDir: 0,
  h5EnteredInterior: false,
  lastClientX: 0,
  lastClientY: 0,
  lastEventAt: 0,
  active: false,
  isHtml5: false,
  onEdgeShift: null,
  mountEl: null,
};

const EDGE_X_BAND = 42;
const EDGE_Y_BAND = 44;
const GUTTER_PX = 62;
const DWELL_INITIAL_MS = 420;
const DWELL_REPEAT_MS = 520;

function setEdgeCue(dir) {
  const leftCue = document.getElementById("calEdgeLeft");
  const rightCue = document.getElementById("calEdgeRight");
  if (leftCue) leftCue.setAttribute("data-active", dir < 0 ? "true" : "false");
  if (rightCue) rightCue.setAttribute("data-active", dir > 0 ? "true" : "false");
}

function clearEdgeTimers() {
  if (edgeScrollState.dwellTimer) {
    clearTimeout(edgeScrollState.dwellTimer);
    edgeScrollState.dwellTimer = null;
  }
  if (edgeScrollState.repeatTimer) {
    clearInterval(edgeScrollState.repeatTimer);
    edgeScrollState.repeatTimer = null;
  }
  edgeScrollState.panDir = 0;
  setEdgeCue(0);
}

function stopEdgeAutoPan() {
  edgeScrollState.active = false;
  if (edgeScrollState.rafId) {
    cancelAnimationFrame(edgeScrollState.rafId);
    edgeScrollState.rafId = null;
  }
  clearEdgeTimers();
  edgeScrollState.h5EnteredInterior = false;
  edgeScrollState.mountEl?.querySelectorAll(".drop-over").forEach((el) => el.classList.remove("drop-over"));
}

// Global safety listeners so HTML5 drag auto-pan can never get stuck when leaving the calendar
if (typeof window !== "undefined") {
  window.addEventListener("dragover", (e) => {
    if (!edgeScrollState.active || !edgeScrollState.isHtml5) return;
    if (edgeScrollState.mountEl && !edgeScrollState.mountEl.contains(e.target)) {
      stopEdgeAutoPan();
    }
  });
  window.addEventListener("dragend", () => clearExternalDrag());
  window.addEventListener("drop", () => {
    stopEdgeAutoPan();
    setTimeout(() => {
      if (activeExternalDrag) clearExternalDrag();
    }, 0);
  });
  window.addEventListener("blur", () => clearExternalDrag());
  window.addEventListener("keydown", (e) => {
    if (e.key === "Escape" && (activeExternalDrag || edgeScrollState.active)) clearExternalDrag();
  });
  window.addEventListener("pointermove", (e) => {
    if (edgeScrollState.active && edgeScrollState.isHtml5 && e.buttons === 0) clearExternalDrag();
  });
}

function startEdgePanTimers(dir) {
  if (edgeScrollState.panDir === dir) return;
  clearEdgeTimers();
  edgeScrollState.panDir = dir;
  setEdgeCue(dir);
  edgeScrollState.dwellTimer = setTimeout(() => {
    edgeScrollState.dwellTimer = null;
    if (!edgeScrollState.active || edgeScrollState.panDir !== dir) return;
    if (edgeScrollState.onEdgeShift) edgeScrollState.onEdgeShift(dir);
    edgeScrollState.repeatTimer = setInterval(() => {
      if (!edgeScrollState.active || edgeScrollState.panDir !== dir) {
        clearEdgeTimers();
        return;
      }
      if (edgeScrollState.onEdgeShift) edgeScrollState.onEdgeShift(dir);
    }, DWELL_REPEAT_MS);
  }, DWELL_INITIAL_MS);
}

function tickEdgeAutoPan() {
  if (!edgeScrollState.active) {
    edgeScrollState.rafId = null;
    return;
  }
  // Staleness watchdog: browsers fire dragover every ~50-100ms while hovering a drop target
  if (edgeScrollState.isHtml5 && (!activeExternalDrag || Date.now() - edgeScrollState.lastEventAt > 250)) {
    stopEdgeAutoPan();
    return;
  }
  const mountEl = edgeScrollState.mountEl;
  const bodyScroll = mountEl?.querySelector(".cal-body-scroll");
  if (bodyScroll) {
    const r = bodyScroll.getBoundingClientRect();
    const x = edgeScrollState.lastClientX;
    const y = edgeScrollState.lastClientY;

    // Vertical auto-scroll when near top or bottom of the visible time grid
    const insideXForV = x >= r.left - 24 && x <= r.right + 24;
    if (insideXForV) {
      if (y >= r.top - 16 && y < r.top + EDGE_Y_BAND && bodyScroll.scrollTop > 0) {
        bodyScroll.scrollTop = Math.max(0, bodyScroll.scrollTop - 10);
        if (activeEventDrag) repositionActiveDragGhost();
      } else if (y > r.bottom - EDGE_Y_BAND && y <= r.bottom + 24 && bodyScroll.scrollTop + bodyScroll.clientHeight < bodyScroll.scrollHeight) {
        bodyScroll.scrollTop += 10;
        if (activeEventDrag) repositionActiveDragGhost();
      }
    }

    // Track whether an HTML5 drag coming from the right tasks rail has entered the calendar interior
    const innerLeft = r.left + GUTTER_PX + EDGE_X_BAND;
    const innerRight = r.right - EDGE_X_BAND;
    if (x >= r.left && x < innerRight - 24) {
      edgeScrollState.h5EnteredInterior = true;
    }

    // Determine horizontal edge direction
    let dir = 0;
    const leftLimit = edgeScrollState.isHtml5 ? r.left : r.left - 20;
    const rightLimit = edgeScrollState.isHtml5 ? r.right : r.right + 16;
    const withinCalY = y >= r.top - 96 && y <= r.bottom + 24;
    if (withinCalY) {
      if (x >= leftLimit && x <= innerLeft) {
        dir = -1;
      } else if (x >= innerRight && x <= rightLimit) {
        if (!edgeScrollState.isHtml5 || edgeScrollState.h5EnteredInterior) {
          dir = 1;
        }
      }
    }

    if (dir < 0) {
      if (bodyScroll.scrollLeft > 0) {
        clearEdgeTimers();
        bodyScroll.scrollLeft = Math.max(0, bodyScroll.scrollLeft - 12);
        if (activeEventDrag) repositionActiveDragGhost();
      } else {
        startEdgePanTimers(-1);
      }
    } else if (dir > 0) {
      const maxScrollLeft = Math.max(0, bodyScroll.scrollWidth - bodyScroll.clientWidth);
      if (bodyScroll.scrollLeft < maxScrollLeft - 1) {
        clearEdgeTimers();
        bodyScroll.scrollLeft = Math.min(maxScrollLeft, bodyScroll.scrollLeft + 12);
        if (activeEventDrag) repositionActiveDragGhost();
      } else {
        startEdgePanTimers(1);
      }
    } else {
      clearEdgeTimers();
    }
  }
  edgeScrollState.rafId = requestAnimationFrame(tickEdgeAutoPan);
}

function updateEdgeAutoPan(mountEl, clientX, clientY, { isHtml5 = false, onEdgeShift = null } = {}) {
  edgeScrollState.mountEl = mountEl;
  edgeScrollState.lastClientX = clientX;
  edgeScrollState.lastClientY = clientY;
  edgeScrollState.lastEventAt = Date.now();
  edgeScrollState.isHtml5 = isHtml5;
  if (onEdgeShift) edgeScrollState.onEdgeShift = onEdgeShift;
  if (!edgeScrollState.active) {
    edgeScrollState.active = true;
    edgeScrollState.rafId = requestAnimationFrame(tickEdgeAutoPan);
  }
}

function repositionActiveDragGhost() {
  const drag = activeEventDrag;
  if (!drag || !drag.mountEl || !drag.moved) return;
  const cols = Array.from(drag.mountEl.querySelectorAll("[data-day-col]"));
  if (!cols.length) return;
  let hitCol = null;
  let hitRect = null;
  for (const c of cols) {
    const r = c.getBoundingClientRect();
    if (drag.lastClientX >= r.left && drag.lastClientX <= r.right) {
      hitCol = c;
      hitRect = r;
      break;
    }
  }
  if (!hitCol) {
    // Clamp to nearest outer visible column when hovering inside edge-pan band
    const firstR = cols[0].getBoundingClientRect();
    const lastR = cols[cols.length - 1].getBoundingClientRect();
    if (drag.lastClientX < firstR.left) {
      hitCol = cols[0];
      hitRect = firstR;
    } else {
      hitCol = cols[cols.length - 1];
      hitRect = lastR;
    }
  }
  drag.targetDayKey = hitCol.getAttribute("data-day-col");
  let startMins = snapMinutes(drag.lastClientY - hitRect.top - drag.startOffsetY);
  startMins = Math.min(HOUR_END * 60 - drag.durMins, Math.max(HOUR_START * 60, startMins));
  drag.targetStartMins = startMins;
  drag.targetEndMins = startMins + drag.durMins;
  if (!drag.ghost) {
    drag.ghost = document.createElement("div");
  }
  const ev = drag.ev || {};
  const isOoo = ev.eventType === "outOfOffice";
  const semCls = isOoo ? "ooo" : ev.account === "work" ? "work" : ev.account === "icloud" ? "icloud" : "personal";
  const colorCls = !isOoo && drag.evColor ? " has-custom-color" : "";
  const flipCls = startMins <= HOUR_START * 60 + 15 ? " flip-pill" : "";
  drag.ghost.className = `drop-preview ${semCls}${colorCls}${flipCls}`;
  if (!isOoo && drag.evColor) {
    drag.ghost.style.setProperty("--ev-color", drag.evColor);
  } else {
    drag.ghost.style.removeProperty("--ev-color");
  }
  if (drag.ghost.parentElement !== hitCol) hitCol.appendChild(drag.ghost);
  drag.ghost.style.top = `${((startMins - HOUR_START * 60) / 60) * HOUR_PX}px`;
  drag.ghost.style.height = `${Math.max(26, (drag.durMins / 60) * HOUR_PX - 2)}px`;
  const dObj = parseDate(drag.targetDayKey);
  const rangeText = dObj ? fmtRange(minsToDate(dObj, startMins), minsToDate(dObj, startMins + drag.durMins)) : "";
  const titleText = ev.summary || "Event";
  drag.ghost.innerHTML = `<span class="drop-preview-pill tnum">${esc(rangeText)}</span><span class="drop-preview-title"><span class="drop-preview-dot" aria-hidden="true"></span>${esc(titleText)}</span>`;
}

export function localDayKey(dt) {
  const pad = (n) => String(n).padStart(2, "0");
  return `${dt.getFullYear()}-${pad(dt.getMonth() + 1)}-${pad(dt.getDate())}`;
}

export function parseDate(value) {
  if (!value) return null;
  if (/^\d{4}-\d{2}-\d{2}$/.test(value)) {
    const [y, m, d] = value.split("-").map(Number);
    return new Date(y, m - 1, d, 0, 0, 0);
  }
  const dt = new Date(value);
  return Number.isNaN(dt.getTime()) ? null : dt;
}

export function addDays(base, delta) {
  return new Date(base.getFullYear(), base.getMonth(), base.getDate() + delta, 0, 0, 0);
}

function fmtShortTime(dt) {
  return dt.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
}

function fmtHourGutter(hour) {
  const d = new Date(2026, 0, 1, hour, 0, 0);
  return d.toLocaleTimeString([], { hour: "numeric" });
}

const MEETING_LINK_RE = /https?:\/\/(?:meet\.google\.com|(?:[\w-]+\.)*zoom\.(?:us|com)|(?:[\w-]+\.)*zoomgov\.com|teams\.(?:microsoft|live)\.com|(?:[\w-]+\.)*webex\.com|meet\.jit\.si|(?:[\w-]+\.)*whereby\.com|(?:app\.)?gather\.town|around\.co|facetime\.apple\.com|(?:[\w-]+\.)*bluejeans\.com|(?:global\.)?gotomeeting\.com|meet\.goto\.com|chime\.aws|(?:[\w-]+\.)*ringcentral\.com|app\.slack\.com\/huddle|cal\.com\/video)\/[^\s<>"')\]]+/i;

function getMeetingProvider(urlStr) {
  try {
    const u = new URL(urlStr);
    const host = u.hostname.toLowerCase();
    const path = u.pathname.toLowerCase();
    const matches = (d) => host === d || host.endsWith(`.${d}`);
    if (matches("zoom.us") || matches("zoom.com") || matches("zoomgov.com")) return "Zoom";
    if (host === "meet.google.com") return "Meet";
    if (host === "teams.microsoft.com" || host === "teams.live.com") return "Teams";
    if (matches("webex.com")) return "Webex";
    if (host === "facetime.apple.com") return "FaceTime";
    if (host === "meet.jit.si") return "Jitsi";
    if (matches("whereby.com")) return "Whereby";
    if (matches("gotomeeting.com") || host === "meet.goto.com") return "GoTo";
    if (matches("ringcentral.com")) return "RingCentral";
    if (host === "chime.aws") return "Chime";
    if (matches("bluejeans.com")) return "BlueJeans";
    if (host === "app.slack.com" && path.startsWith("/huddle")) return "Slack";
    if (matches("gather.town")) return "Gather";
    if (host === "around.co") return "Around";
    if (host === "cal.com" && path.startsWith("/video")) return "Cal";
    if (host === "discord.gg" || host === "discord.com") return "Discord";
  } catch { /* ignore invalid URL */ }
  return null;
}

export function extractMeetingUrl(ev) {
  if (!ev) return null;
  const candidates = [ev, ...(Array.isArray(ev._groupEvents) ? ev._groupEvents : [])];
  for (const cand of candidates) {
    if (!cand) continue;
    const conf = String(cand.conferenceUrl || "").trim();
    if (/^https?:\/\//i.test(conf)) return conf;
    const hay = `${cand.location || ""} ${cand.description || ""}`.replaceAll("&amp;", "&");
    const m = hay.match(MEETING_LINK_RE);
    if (m) {
      return m[0].replace(/[.,;:!?)\]]+$/, "");
    }
  }
  return null;
}

export function getMeetingInfo(ev) {
  const url = extractMeetingUrl(ev);
  if (!url) return null;
  const provider = getMeetingProvider(url);
  let host = "";
  try { host = new URL(url).hostname; } catch { /* ignore */ }
  return {
    url,
    provider,
    label: provider ? `Join ${provider}` : "Join Meeting",
    shortLabel: provider ? `Join ${provider}` : "Join",
    host,
  };
}

function localGmtLabel() {
  const offMin = -new Date().getTimezoneOffset();
  const sign = offMin >= 0 ? "+" : "-";
  const h = Math.floor(Math.abs(offMin) / 60);
  return `GMT${sign}${h}`;
}

function fmtCompactNow(dt) {
  return dt.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" }).replace(/\s?(AM|PM)$/i, (m) => m.trim().toLowerCase());
}

function fmtRange(start, end) {
  return `${fmtShortTime(start)} – ${fmtShortTime(end)}`;
}

export function formatRangeHeading(anchorDate, dayCount) {
  const last = addDays(anchorDate, dayCount - 1);
  if (dayCount === 1) {
    return anchorDate.toLocaleDateString([], { weekday: "short", month: "long", day: "numeric" });
  }
  const sameMonth = anchorDate.getMonth() === last.getMonth();
  const s = anchorDate.toLocaleDateString([], { month: "short", day: "numeric" });
  const e = last.toLocaleDateString([], sameMonth ? { day: "numeric" } : { month: "short", day: "numeric" });
  return `${s} – ${e}`;
}

export function computeRangeCapacity(events, anchorDate, dayCount) {
  const startMs = anchorDate.getTime();
  const endMs = addDays(anchorDate, dayCount).getTime();
  let bookedMins = 0;
  let count = 0;
  for (const ev of events) {
    const s = parseDate(ev.start);
    const e = parseDate(ev.end);
    if (!s || !e || ev.allDay || ev.myResponse === "declined") continue;
    if (s.getTime() >= startMs && s.getTime() < endMs && e > s) {
      bookedMins += Math.round((e - s) / 60000);
      count += 1;
    }
  }
  const h = Math.floor(bookedMins / 60);
  const m = bookedMins % 60;
  const booked = h && m ? `${h}h ${m}m` : h ? `${h}h` : `${m}m`;
  return { bookedLabel: booked, count };
}

function calendarDayDiff(a, b) {
  const utcA = Date.UTC(a.getFullYear(), a.getMonth(), a.getDate());
  const utcB = Date.UTC(b.getFullYear(), b.getMonth(), b.getDate());
  return Math.round((utcA - utcB) / 86400000);
}

function rsvpClasses(ev) {
  if (ev?.myResponse === "needsAction") return "rsvp-unanswered";
  if (ev?.myResponse === "declined") return "rsvp-declined";
  if (ev?.myResponse === "tentative") return "rsvp-tentative";
  return "";
}

const ACCOUNT_PRIORITY = { work: 0, personal: 1, icloud: 2 };
const HIDDEN_EYE_ICON = `<span class="ev-hidden-icon" title="Hidden event"><svg width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M17.94 17.94A10.07 10.07 0 0 1 12 20c-7 0-11-8-11-8a18.45 18.45 0 0 1 5.06-5.94"/><path d="M9.9 4.24A9.12 9.12 0 0 1 12 4c7 0 11 8 11 8a18.5 18.5 0 0 1-2.16 3.19"/><line x1="1" y1="1" x2="23" y2="23"/></svg></span>`;

function compareDuplicateMembers(a, b) {
  const roDiff = (a.readOnly ? 1 : 0) - (b.readOnly ? 1 : 0);
  if (roDiff) return roDiff;
  const decDiff = (a.myResponse === "declined" ? 1 : 0) - (b.myResponse === "declined" ? 1 : 0);
  if (decDiff) return decDiff;
  const naDiff = (a.myResponse === "needsAction" ? 0 : 1) - (b.myResponse === "needsAction" ? 0 : 1);
  if (naDiff) return naDiff;
  const acctDiff = (ACCOUNT_PRIORITY[a.account] ?? 9) - (ACCOUNT_PRIORITY[b.account] ?? 9);
  if (acctDiff) return acctDiff;
  const priDiff = ((a.calendarId || "primary") === "primary" ? 0 : 1) - ((b.calendarId || "primary") === "primary" ? 0 : 1);
  if (priDiff) return priDiff;
  const nameDiff = String(a.calendarName || "").localeCompare(String(b.calendarName || ""));
  if (nameDiff) return nameDiff;
  return String(a.id || "").localeCompare(String(b.id || ""));
}

export function collapseDuplicateEvents(events) {
  const byGroupKey = new Map();
  const buckets = [];

  for (const ev of events || []) {
    if (!ev) continue;
    const normTitle = String(ev.summary || "").trim().toLowerCase().replace(/\s+/g, " ");
    const s = parseDate(ev.start);
    if (ev.isLumettoMirror || !normTitle || !s) {
      buckets.push({ members: [ev] });
      continue;
    }
    const evType = ev.eventType || "default";
    const visFlag = ev._isHiddenPreview ? "H" : "V";
    let timeKey;
    if (ev.allDay) {
      const rawE = parseDate(ev.end);
      const e = rawE && rawE > s ? rawE : addDays(s, 1);
      timeKey = `A|${localDayKey(s)}|${localDayKey(e)}`;
    } else {
      const e = parseDate(ev.end) || new Date(s.getTime() + 3600000);
      timeKey = `T|${Math.round(s.getTime() / 60000)}|${Math.round(e.getTime() / 60000)}`;
    }
    const groupKey = `${visFlag}|${evType}|${timeKey}|${normTitle}`;
    const calKey = `${ev.account}/${ev.calendarId || "primary"}`;

    let list = byGroupKey.get(groupKey);
    if (!list) {
      list = [];
      byGroupKey.set(groupKey, list);
    }
    let placed = false;
    for (const bucket of list) {
      if (!bucket.seenCals.has(calKey)) {
        bucket.seenCals.add(calKey);
        bucket.members.push(ev);
        placed = true;
        break;
      }
    }
    if (!placed) {
      const bucket = { seenCals: new Set([calKey]), members: [ev] };
      list.push(bucket);
      buckets.push(bucket);
    }
  }

  return buckets.map(({ members }) => {
    if (members.length === 1) {
      return { ...members[0] };
    }
    const sorted = [...members].sort(compareDuplicateMembers);
    const primary = sorted[0];
    return {
      ...primary,
      readOnly: sorted.every((m) => m.readOnly),
      _groupEvents: sorted,
    };
  });
}

function resolveMemberColor(ev, getEventColor) {
  const custom = getEventColor?.(ev);
  if (custom) return custom;
  return ev.account === "work" ? "var(--work)" : ev.account === "icloud" ? "var(--icloud)" : "var(--personal)";
}

function renderColorTabsHtml(members, getEventColor) {
  const shown = members.slice(0, 4);
  const tabs = shown
    .map((m) => `<span class="ev-color-tab" style="background:${esc(resolveMemberColor(m, getEventColor))}"></span>`)
    .join("");
  const more = members.length > 4 ? `<span class="ev-color-more">+${members.length - 4}</span>` : "";
  return `<span class="ev-color-tabs" aria-hidden="true">${tabs}${more}</span>`;
}

function layoutOverlaps(items) {
  const sorted = [...items].sort((a, b) => a.startMin - b.startMin || b.endMin - a.endMin);
  const clusters = [];
  let current = [];
  let clusterEnd = -1;
  for (const it of sorted) {
    if (!current.length || it.startMin < clusterEnd) {
      current.push(it);
      clusterEnd = Math.max(clusterEnd, it.endMin);
    } else {
      clusters.push(current);
      current = [it];
      clusterEnd = it.endMin;
    }
  }
  if (current.length) clusters.push(current);

  const out = [];
  for (const cluster of clusters) {
    const colEnds = [];
    for (const it of cluster) {
      let col = colEnds.findIndex((end) => end <= it.startMin);
      if (col === -1) {
        col = colEnds.length;
        colEnds.push(it.endMin);
      } else {
        colEnds[col] = it.endMin;
      }
      it._col = col;
    }
    const total = Math.max(1, colEnds.length);
    for (const it of cluster) {
      out.push({ ...it, _colCount: total });
    }
  }
  return out;
}

function snapMinutes(yPx) {
  const rawMins = HOUR_START * 60 + (yPx / HOUR_PX) * 60;
  const snapped = Math.round(rawMins / 15) * 15;
  return Math.max(HOUR_START * 60, Math.min(HOUR_END * 60 - 15, snapped));
}

function minsToDate(dayStart, mins) {
  return new Date(dayStart.getFullYear(), dayStart.getMonth(), dayStart.getDate(), Math.floor(mins / 60), mins % 60, 0);
}

function isEventDimmedForMode(ev, mode) {
  if (!mode || mode === "all" || ev?.eventType === "outOfOffice") return false;
  const text = `${ev?.summary || ""} ${ev?.calendarName || ""} ${ev?.description || ""}`.toLowerCase();
  if (mode === "home") return ev?.account === "work";
  if (mode === "work") return ev?.account !== "work";
  if (mode === "focus") {
    return !/\b(focus|deep work|writing|study|research|design|build|draft|plan|review|sprint)\b/.test(text);
  }
  return false;
}

function normalizeTaskTitle(raw) {
  const trimmed = String(raw || "").trim();
  if (!trimmed) return "";
  return trimmed
    .replace(/\s*\(\d+\/\d+\)$/, "")
    .replace(/\s+/g, " ")
    .toLowerCase();
}

function isCardRepresentedByEvent(card, dueDate, visibleEvents, timeblocks, linkedEventKeysByCard = null) {
  if (!card || !dueDate || !Array.isArray(visibleEvents)) return false;
  const dueDayKey = localDayKey(dueDate);
  const linkedEventKeys = linkedEventKeysByCard
    ? (linkedEventKeysByCard.get(card.id) || new Set())
    : new Set(
        (timeblocks || [])
          .filter((tb) => tb && tb.cardId && tb.cardId === card.id)
          .map((tb) => tb.eventKey)
      );
  const cardTitle = normalizeTaskTitle(card.name);
  const marker = `trello card ${String(card.id || "").toLowerCase()}`;
  const dayStart = new Date(dueDate.getFullYear(), dueDate.getMonth(), dueDate.getDate());
  const dayEnd = addDays(dayStart, 1);

  for (const ev of visibleEvents) {
    if (!ev || ev.myResponse === "declined" || ev._isHiddenPreview) continue;
    const s = parseDate(ev.start);
    const e = parseDate(ev.end) || (s ? new Date(s.getTime() + (ev.allDay ? 86400000 : 3600000)) : null);
    if (!s || !e) continue;
    const overlapsDay = (s < dayEnd && e > dayStart) || localDayKey(s) === dueDayKey;
    if (!overlapsDay) continue;
    const candidates = Array.isArray(ev._groupEvents) && ev._groupEvents.length ? ev._groupEvents : [ev];
    for (const c of candidates) {
      const evKey = `event:${c.account || "personal"}:${c.id}`;
      if (linkedEventKeys.has(evKey)) return true;
      if (String(c.description || "").toLowerCase().includes(marker)) return true;
    }
    if (cardTitle && normalizeTaskTitle(ev.summary) === cardTitle) return true;
  }
  return false;
}

function buildAllDayTrayHtml({
  days,
  dayCount,
  todayKey,
  events,
  reminders,
  trelloCards,
  visibleSources,
  showDone,
  getEventColor,
  iconPrefs = {},
  contextMode = "all",
  lampFocus = false,
}) {
  // Compute spanning lanes for all-day events so multi-day events stay on one row
  const rangeStart = days[0];
  const rangeEnd = addDays(rangeStart, dayCount);
  const allDaySegments = [];
  for (const ev of events) {
    if (!ev.allDay) continue;
    const s = parseDate(ev.start);
    if (!s) continue;
    const rawE = parseDate(ev.end);
    const e = rawE && rawE > s ? rawE : addDays(s, 1);
    if (s >= rangeEnd || e <= rangeStart) continue;
    const rawStartCol = calendarDayDiff(s, rangeStart);
    const rawEndCol = calendarDayDiff(e, rangeStart) - 1;
    const startCol = Math.max(0, rawStartCol);
    const endCol = Math.min(dayCount - 1, Math.max(rawStartCol, rawEndCol));
    if (endCol < 0 || startCol >= dayCount) continue;
    allDaySegments.push({
      ev,
      startCol,
      endCol,
      span: endCol - startCol + 1,
      continuesLeft: rawStartCol < 0,
      continuesRight: rawEndCol >= dayCount,
      lane: 0,
    });
  }
  allDaySegments.sort((a, b) =>
    a.startCol - b.startCol ||
    b.span - a.span ||
    String(a.ev.start || "").localeCompare(String(b.ev.start || "")) ||
    String(a.ev.summary || "").localeCompare(String(b.ev.summary || "")) ||
    String(a.ev.id || "").localeCompare(String(b.ev.id || ""))
  );
  const laneEnds = [];
  for (const seg of allDaySegments) {
    let lane = laneEnds.findIndex((lastEnd) => lastEnd < seg.startCol);
    if (lane === -1) {
      lane = laneEnds.length;
      laneEnds.push(seg.endCol);
    } else {
      laneEnds[lane] = seg.endCol;
    }
    seg.lane = lane;
  }

  // Per-day all-day reminders (dated Trello cards render on the hourly timeline)
  const taskChipsByDay = days.map((d) => {
    const key = localDayKey(d);
    const chips = [];
    if (visibleSources.reminders) {
      for (const rem of reminders) {
        if (!rem.due || !rem.allDay) continue;
        if (rem.completed && !showDone) continue;
        const rd = parseDate(rem.due);
        if (!rd || localDayKey(rd) !== key) continue;
        const isLampDim = lampFocus && (rem.completed || key !== todayKey);
        chips.push(`
          <div class="allday-chip reminder ${rem.completed ? "done" : ""} ${isLampDim ? "lamp-dimmed" : ""}" draggable="true" data-drag-kind="reminder" data-drag-id="${esc(rem.id)}" data-drag-title="${esc(rem.title)}">
            <button type="button" class="chip-check ${rem.completed ? "checked" : ""}" draggable="false" data-rem-toggle="${esc(rem.id)}" aria-pressed="${Boolean(rem.completed)}" aria-label="Toggle reminder ${esc(rem.title)}"></button>
            ${renderIconHtml(rem.title, iconPrefs)}
            <button type="button" class="chip-text chip-text-btn" data-rem-id="${esc(rem.id)}" title="${esc(rem.title)}">${esc(rem.title)}</button>
          </div>
        `);
      }
    }
    return chips;
  });

  const laneCount = laneEnds.length;
  const hasTasksRow = taskChipsByDay.some((arr) => arr.length > 0);
  const totalRows = Math.max(1, laneCount + (hasTasksRow ? 1 : 0));

  let alldayHtml = `<div class="cal-allday-gutter" style="grid-column:1;grid-row:1 / span ${totalRows}">All day</div>`;
  for (let i = 0; i < days.length; i += 1) {
    const key = localDayKey(days[i]);
    const isToday = key === todayKey;
    alldayHtml += `<div class="cal-allday-bg ${isToday ? "is-today" : ""}" data-drop-day="${key}" style="grid-column:${i + 2};grid-row:1 / span ${totalRows}"></div>`;
  }
  for (const seg of allDaySegments) {
    const ev = seg.ev;
    const isOoo = ev.eventType === "outOfOffice";
    const members = Array.isArray(ev._groupEvents) && ev._groupEvents.length > 1 ? ev._groupEvents : null;
    const cls = isOoo ? "ooo" : ev.account === "work" ? "work" : ev.account === "icloud" ? "icloud" : "personal";
    const evHex = !isOoo && !members ? getEventColor(ev) : null;
    const colorCls = evHex ? "has-custom-color" : "";
    const colorStyle = evHex ? `--ev-color:${esc(evHex)};` : "";
    const spanClasses = [
      "allday-chip",
      "allday-span-bar",
      cls,
      members ? "is-collapsed" : "",
      ev._isHiddenPreview ? "is-hidden-preview" : "",
      colorCls,
      rsvpClasses(ev),
      ev.readOnly ? "read-only" : "",
      isEventDimmedForMode(ev, contextMode) ? "context-dimmed" : "",
      lampFocus ? "lamp-dimmed" : "",
      seg.span > 1 ? "is-multi" : "",
      seg.continuesLeft ? "continues-left" : "",
      seg.continuesRight ? "continues-right" : "",
    ].filter(Boolean).join(" ");
    const rsvpBadge = !isOoo && ev.myResponse === "needsAction"
      ? `<span class="rsvp-badge" title="Awaiting your RSVP">?</span>`
      : "";
    const tabHtml = members ? renderColorTabsHtml(members, getEventColor) : "";
    const hiddenHtml = ev._isHiddenPreview ? HIDDEN_EYE_ICON : "";
    const titleAttr = members
      ? `${ev.summary} (${members.map((m) => m.calendarName || m.account).join(" · ")})${ev.readOnly ? " (read-only)" : ""}`
      : `${ev.summary}${ev.readOnly ? " (read-only)" : ""}`;
    alldayHtml += `
      <button type="button" class="${spanClasses}" style="grid-column:${seg.startCol + 2} / ${seg.endCol + 3};grid-row:${seg.lane + 1};${colorStyle}" data-ev-id="${esc(ev.id)}" data-ev-account="${esc(ev.account)}" data-ev-cal="${esc(ev.calendarId || "")}" title="${esc(titleAttr)}">
        ${isOoo ? `<span class="ooo-tag">OOO</span>` : ""}
        ${rsvpBadge}
        ${tabHtml}
        ${hiddenHtml}
        ${!isOoo ? renderIconHtml(ev.summary, iconPrefs) : ""}
        <span class="chip-text">${esc(ev.summary)}</span>
      </button>
    `;
  }
  if (hasTasksRow) {
    for (let i = 0; i < days.length; i += 1) {
      if (!taskChipsByDay[i].length) continue;
      const key = localDayKey(days[i]);
      alldayHtml += `<div class="cal-allday-tasks-cell" data-drop-day-tasks="${key}" style="grid-column:${i + 2};grid-row:${laneCount + 1}">${taskChipsByDay[i].join("")}</div>`;
    }
  }
  return alldayHtml;
}

function buildTimedColumnsHtml({
  days,
  todayKey,
  now,
  showNow,
  nowTop,
  events,
  reminders,
  trelloCards = [],
  timeblocks = [],
  visibleSources,
  showDone,
  getEventColor,
  iconPrefs = {},
  contextMode = "all",
  lampFocus = false,
}) {
  let colsHtml = "";
  const lampStartMs = now.getTime();
  const lampEndMs = now.getTime() + LAMP_DURATION_MIN * 60000;
  const lampGeom = lampFocus ? computeLampBeamGeometry(now) : null;
  const linkedEventKeysByCard = new Map();
  for (const tb of timeblocks || []) {
    if (!tb || !tb.cardId) continue;
    let set = linkedEventKeysByCard.get(tb.cardId);
    if (!set) { set = new Set(); linkedEventKeysByCard.set(tb.cardId, set); }
    set.add(tb.eventKey);
  }

  for (const d of days) {
    const key = localDayKey(d);
    const isToday = key === todayKey;
    const dayStart = d;
    const dayEnd = addDays(d, 1);
    const timed = [];
    const dayEvents = [];

    for (const ev of events) {
      const s = parseDate(ev.start);
      const e = parseDate(ev.end) || (s ? new Date(s.getTime() + (ev.allDay ? 86400000 : 3600000)) : null);
      if (!s || !e || s >= dayEnd || e <= dayStart) continue;
      dayEvents.push(ev);
      if (ev.allDay) continue;
      const visS = s < dayStart ? dayStart : s;
      const visE = e > dayEnd ? dayEnd : e;
      const rawStartMin = Math.round((visS - dayStart) / 60000);
      const rawEndMin = Math.round((visE - dayStart) / 60000);
      if (rawEndMin <= HOUR_START * 60 || rawStartMin >= HOUR_END * 60) continue;
      const startMin = Math.max(HOUR_START * 60, rawStartMin);
      const endMin = Math.min(HOUR_END * 60, Math.max(startMin + 22, rawEndMin));
      timed.push({ kind: "event", item: ev, startMin, endMin, realStart: s, realEnd: e });
    }

    if (visibleSources.reminders) {
      for (const rem of reminders) {
        if (!rem.due || rem.allDay) continue;
        if (rem.completed && !showDone) continue;
        const rd = parseDate(rem.due);
        if (!rd || localDayKey(rd) !== key) continue;
        const startMin = Math.max(HOUR_START * 60, Math.min(HOUR_END * 60 - 25, rd.getHours() * 60 + rd.getMinutes()));
        timed.push({ kind: "reminder", item: rem, startMin, endMin: startMin + 28, realStart: rd, realEnd: new Date(rd.getTime() + 1800000) });
      }
    }

    if (visibleSources.trello) {
      for (const card of trelloCards) {
        if (!card.due) continue;
        const isDone = Boolean(card.dueComplete) || /\bdone\b/i.test(card.listName || "");
        if (isDone && !showDone) continue;
        const cd = parseDate(card.due);
        if (!cd || localDayKey(cd) !== key) continue;
        if (isCardRepresentedByEvent(card, cd, dayEvents, timeblocks, linkedEventKeysByCard)) continue;
        const startMin = Math.max(HOUR_START * 60, Math.min(HOUR_END * 60 - 25, cd.getHours() * 60 + cd.getMinutes()));
        timed.push({ kind: "trello", item: card, startMin, endMin: startMin + 28, realStart: cd, realEnd: new Date(cd.getTime() + 1800000) });
      }
    }

    const laid = layoutOverlaps(timed);
    const timedWarns = computeTimedWarnings(timed);
    let itemsHtml = "";
    for (const entry of laid) {
      const top = ((entry.startMin - HOUR_START * 60) / 60) * HOUR_PX;
      const height = Math.max(24, ((entry.endMin - entry.startMin) / 60) * HOUR_PX - 2);
      const widthPct = 100 / entry._colCount;
      const leftPct = entry._col * widthPct;
      const posStyle = `top:${top}px;height:${height}px;left:calc(${leftPct}% + 2px);width:calc(${widthPct}% - 4px);`;

      if (entry.kind === "event") {
        const ev = entry.item;
        const isOoo = ev.eventType === "outOfOffice";
        const members = Array.isArray(ev._groupEvents) && ev._groupEvents.length > 1 ? ev._groupEvents : null;
        const cls = isOoo ? "ooo" : ev.account === "work" ? "work" : ev.account === "icloud" ? "icloud" : "personal";
        const evHex = !isOoo && !members ? getEventColor(ev) : null;
        const colorCls = evHex ? "has-custom-color" : "";
        const colorStyle = evHex ? `--ev-color:${esc(evHex)};` : "";
        const isPast = entry.realEnd < now;
        const roCls = ev.readOnly ? "read-only" : "";
        const meetInfo = !isOoo ? getMeetingInfo(ev) : null;
        const videoSvg = `<svg width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polygon points="23 7 16 12 23 17 23 7"/><rect x="1" y="5" width="15" height="14" rx="2"/></svg>`;
        const meetIcon = meetInfo
          ? (!isPast && ev.myResponse !== "declined"
              ? `<a class="gi-join-btn${height < 36 ? " is-compact" : ""}" href="${esc(meetInfo.url)}" target="_blank" rel="noopener noreferrer" data-join-link="1" title="${esc(meetInfo.label)}" aria-label="${esc(meetInfo.label)}">${videoSvg}${height >= 36 ? `<span>Join</span>` : ""}</a>`
              : `<span class="gi-meet-icon" title="${esc(meetInfo.label)}">${videoSvg}</span>`)
          : "";
        const rsvpCls = rsvpClasses(ev);
        const rsvpBadge = !isOoo && ev.myResponse === "needsAction"
          ? `<span class="rsvp-badge" title="Awaiting your RSVP">?</span>`
          : "";
        const leadHtml = isOoo
          ? `<span class="ooo-tag">OOO</span>`
          : rsvpBadge || (members ? renderColorTabsHtml(members, getEventColor) : `<span class="gi-dot ${cls}" aria-hidden="true"></span>`);
        const hiddenHtml = ev._isHiddenPreview ? HIDDEN_EYE_ICON : "";
        const acctWord = isOoo ? "Work Out of Office" : ev.account === "work" ? "Work" : ev.account === "icloud" ? "iCloud" : "Personal";
        const titleAttr = members
          ? `${ev.summary} (${members.map((m) => m.calendarName || m.account).join(" · ")})`
          : `${ev.summary} (${acctWord})`;
        const rsvpWord = ev.myResponse === "tentative" ? "Maybe" : ev.myResponse === "declined" ? "Declined" : ev.myResponse === "needsAction" ? "Awaiting reply" : "";
        const ariaParts = [
          ev.summary || "Untitled event",
          fmtRange(entry.realStart, entry.realEnd),
          members ? members.map((m) => m.calendarName || m.account).join(", ") : (ev.calendarName || acctWord),
          rsvpWord,
          ev.location || "",
          ev.readOnly ? "read-only" : "",
        ].filter(Boolean);
        const ariaLabel = ariaParts.join(", ");
        const evWarnKey = `${ev.account}:${ev.calendarId || ""}:${ev.id}`;
        const warnLabels = timedWarns.get(evWarnKey) || [];
        const warnHtml = warnLabels.length && height >= 44
          ? `<span class="gi-warn-pill" title="${esc(warnLabels.join(" · "))}">${esc(warnLabels[0])}</span>`
          : "";
        const dimCls = isEventDimmedForMode(ev, contextMode) ? "context-dimmed" : "";
        const lampDimCls = lampFocus && !(entry.realStart.getTime() < lampEndMs && entry.realEnd.getTime() > lampStartMs) ? "lamp-dimmed" : "";
        itemsHtml += `
          <div class="grid-item ${cls} ${members ? "is-collapsed" : ""} ${ev._isHiddenPreview ? "is-hidden-preview" : ""} ${dimCls} ${lampDimCls} ${colorCls} ${rsvpCls} ${roCls} ${isPast ? "past" : ""}" style="${posStyle}${colorStyle}" tabindex="0" role="button" aria-label="${esc(ariaLabel)}" data-ev-id="${esc(ev.id)}" data-ev-account="${esc(ev.account)}" data-ev-cal="${esc(ev.calendarId || "")}" data-day-key="${key}" title="${esc(titleAttr)}">
            <div class="gi-top">
              ${leadHtml}
              ${hiddenHtml}
              ${!isOoo ? renderIconHtml(ev.summary, iconPrefs) : ""}
              <span class="gi-title">${esc(ev.summary)}</span>
              ${meetIcon}
            </div>
            ${height >= 36 ? `<div class="gi-time">${esc(fmtRange(entry.realStart, entry.realEnd))}${ev.location && !meetInfo ? ` · ${esc(ev.location)}` : ""}${warnHtml}</div>` : ""}
            ${!ev.readOnly ? `<div class="gi-resize" data-resize-ev="${esc(ev.id)}" aria-hidden="true"></div>` : ""}
          </div>
        `;
      } else if (entry.kind === "trello") {
        const card = entry.item;
        const isDone = Boolean(card.dueComplete) || /\bdone\b/i.test(card.listName || "");
        const ratio = card.checkTotal ? ` ${card.checkDone}/${card.checkTotal}` : "";
        const lampDimCls = lampFocus && (isDone || entry.realStart.getTime() > lampEndMs) ? "lamp-dimmed" : "";
        itemsHtml += `
          <div class="grid-item trello ${isDone ? "done" : ""} ${lampDimCls}" style="${posStyle}" draggable="true" data-drag-kind="trello" data-drag-id="${esc(card.id)}" data-drag-title="${esc(card.name)}" title="${esc((card.boardName ? card.boardName + " · " : "") + card.name)}">
            <div class="gi-top">
              <button type="button" class="chip-check sq ${card.dueComplete ? "checked" : ""}" draggable="false" data-card-toggle="${esc(card.id)}" aria-pressed="${Boolean(card.dueComplete)}" aria-label="Toggle card ${esc(card.name)}"></button>
              ${renderIconHtml(card.name, iconPrefs)}
              <button type="button" class="gi-title chip-text-btn" data-card-id="${esc(card.id)}">${esc(card.name)}${ratio ? ` <span class="tnum">(${esc(ratio.trim())})</span>` : ""}</button>
            </div>
          </div>
        `;
      } else {
        const rem = entry.item;
        const lampDimCls = lampFocus && (rem.completed || entry.realStart.getTime() > lampEndMs) ? "lamp-dimmed" : "";
        itemsHtml += `
          <div class="grid-item reminder ${rem.completed ? "done" : ""} ${lampDimCls}" style="${posStyle}" draggable="true" data-drag-kind="reminder" data-drag-id="${esc(rem.id)}" data-drag-title="${esc(rem.title)}" title="${esc(rem.title)}">
            <div class="gi-top">
              <button type="button" class="chip-check ${rem.completed ? "checked" : ""}" draggable="false" data-rem-toggle="${esc(rem.id)}" aria-pressed="${Boolean(rem.completed)}" aria-label="Toggle reminder ${esc(rem.title)}"></button>
              ${renderIconHtml(rem.title, iconPrefs)}
              <button type="button" class="gi-title chip-text-btn" data-rem-id="${esc(rem.id)}">${esc(rem.title)}</button>
            </div>
          </div>
        `;
      }
    }

    const nowHtml = isToday && showNow ? `<div class="cal-now-line" style="top:${nowTop}px"></div>` : "";
    let lampHtml = "";
    if (lampFocus && isToday && lampGeom) {
      lampHtml = `
        <div class="cal-lamp-veil-top" style="height:${lampGeom.topPx}px"${lampGeom.topPx <= 0 ? " hidden" : ""} aria-hidden="true"></div>
        <div class="cal-lamp-beam" style="top:${lampGeom.topPx}px;height:${lampGeom.heightPx}px"${!lampGeom.show ? " hidden" : ""} aria-hidden="true"><span class="cal-lamp-beam-label tnum">+3h</span></div>
        <div class="cal-lamp-veil-bottom" style="height:${lampGeom.tailPx}px"${lampGeom.tailPx <= 0 ? " hidden" : ""} aria-hidden="true"></div>
      `;
    }
    const veilColCls = lampFocus && !isToday ? "lamp-veil-col" : "";
    colsHtml += `<div class="cal-day-col ${isToday ? "is-today" : ""} ${veilColCls}" data-day-col="${key}" style="height:${gridHeight()}px">${itemsHtml}${lampHtml}${nowHtml}</div>`;
  }
  return colsHtml;
}

function bindExternalDropTargets(mountEl, { onDropExternalItem, onEdgeShift }) {
  // HTML5 Drag start for reminders/Trello inside calendar tray/grid
  mountEl.querySelectorAll("[draggable='true'][data-drag-kind]").forEach((el) => {
    el.addEventListener("dragstart", (e) => {
      if (e.target.closest("button")) {
        e.preventDefault();
        return;
      }
      const payload = {
        kind: el.getAttribute("data-drag-kind"),
        id: el.getAttribute("data-drag-id"),
        title: el.getAttribute("data-drag-title") || "",
      };
      setExternalDrag(payload);
      el.classList.add("dragging-source");
      e.dataTransfer.setData("application/x-lumetto", JSON.stringify(payload));
      e.dataTransfer.setData("text/plain", payload.title);
      e.dataTransfer.effectAllowed = "move";
      // Drags started inside the calendar already start in the interior.
      edgeScrollState.h5EnteredInterior = true;
    });
    el.addEventListener("dragend", () => {
      el.classList.remove("dragging-source");
      clearExternalDrag();
    });
  });

  // Global dragover edge-panning listener (bound cleanly once per render via ondragover property)
  mountEl.ondragover = (e) => {
    if (!hasExternalDrag(e)) return;
    updateEdgeAutoPan(mountEl, e.clientX, e.clientY, { isHtml5: true, onEdgeShift });
  };
  mountEl.ondragleave = (e) => {
    if (!mountEl.contains(e.relatedTarget)) stopEdgeAutoPan();
  };

  const setDayHighlight = (key, on) => {
    mountEl.querySelector(`[data-day-head="${key}"]`)?.classList.toggle("drop-over", on);
    mountEl.querySelector(`[data-drop-day="${key}"]`)?.classList.toggle("drop-over", on);
  };

  // HTML5 Drop targets: Day headers & all-day columns/task rows
  mountEl.querySelectorAll("[data-day-head], [data-drop-day], [data-drop-day-tasks]").forEach((cell) => {
    const key =
      cell.getAttribute("data-day-head") ||
      cell.getAttribute("data-drop-day") ||
      cell.getAttribute("data-drop-day-tasks");
    cell.addEventListener("dragover", (e) => {
      if (!hasExternalDrag(e)) return;
      e.preventDefault();
      e.dataTransfer.dropEffect = "move";
      setDayHighlight(key, true);
      updateEdgeAutoPan(mountEl, e.clientX, e.clientY, { isHtml5: true, onEdgeShift });
    });
    cell.addEventListener("dragleave", (e) => {
      if (!cell.contains(e.relatedTarget)) {
        setDayHighlight(key, false);
      }
    });
    cell.addEventListener("drop", (e) => {
      e.preventDefault();
      setDayHighlight(key, false);
      const payload = readExternalDrag(e);
      clearExternalDrag();
      if (payload) onDropExternalItem(payload, key, null);
    });
  });

  // HTML5 Drop targets: Timed day columns
  mountEl.querySelectorAll("[data-day-col]").forEach((col) => {
    const key = col.getAttribute("data-day-col");
    let previewEl = null;
    col.addEventListener("dragover", (e) => {
      if (!hasExternalDrag(e)) return;
      e.preventDefault();
      e.dataTransfer.dropEffect = "move";
      col.classList.add("drop-over");
      mountEl.querySelector(`[data-day-head="${key}"]`)?.classList.add("drop-over");
      updateEdgeAutoPan(mountEl, e.clientX, e.clientY, { isHtml5: true, onEdgeShift });
      const rect = col.getBoundingClientRect();
      const mins = snapMinutes(e.clientY - rect.top);
      const top = ((mins - HOUR_START * 60) / 60) * HOUR_PX;
      if (!previewEl) {
        previewEl = document.createElement("div");
        col.appendChild(previewEl);
      }
      const kind = activeExternalDrag?.kind === "reminder" ? "reminder" : "trello";
      const flipCls = mins <= HOUR_START * 60 + 15 ? " flip-pill" : "";
      previewEl.className = `drop-preview ${kind}${flipCls}`;
      previewEl.style.top = `${top}px`;
      previewEl.style.height = "28px";
      const dObj = parseDate(key);
      const timeLabel = dObj ? fmtShortTime(minsToDate(dObj, mins)) : "";
      const dragTitle = activeExternalDrag?.title || (kind === "trello" ? "Trello task" : "Reminder");
      previewEl.innerHTML = `<span class="drop-preview-pill tnum">${esc(timeLabel)}</span><span class="drop-preview-title"><span class="drop-preview-mark${kind === "trello" ? " sq" : ""}" aria-hidden="true"></span>${esc(dragTitle)}</span>`;
    });
    col.addEventListener("dragleave", (e) => {
      if (!col.contains(e.relatedTarget)) {
        col.classList.remove("drop-over");
        mountEl.querySelector(`[data-day-head="${key}"]`)?.classList.remove("drop-over");
        previewEl?.remove();
        previewEl = null;
      }
    });
    col.addEventListener("drop", (e) => {
      e.preventDefault();
      col.classList.remove("drop-over");
      mountEl.querySelector(`[data-day-head="${key}"]`)?.classList.remove("drop-over");
      previewEl?.remove();
      previewEl = null;
      const rect = col.getBoundingClientRect();
      const mins = snapMinutes(e.clientY - rect.top);
      const payload = readExternalDrag(e);
      clearExternalDrag();
      if (payload) onDropExternalItem(payload, key, mins);
    });
  });
}

function bindPointerInteractions(mountEl, {
  events,
  getEventColor = null,
  onSelectEvent,
  onMoveResizeEvent,
  onDragCreate,
  onEdgeShift,
}) {
  const dayCols = Array.from(mountEl.querySelectorAll("[data-day-col]"));

  // Re-attach ghost preview seamlessly if calendar re-rendered mid-drag (edge pan or background refill)
  if (activeEventDrag && !activeEventDrag.isResize) {
    activeEventDrag.mountEl = mountEl;
    activeEventDrag.onEdgeShift = onEdgeShift;
    activeEventDrag.onMoveResizeEvent = onMoveResizeEvent;
    repositionActiveDragGhost();
  }

  // Move / Resize existing events
  mountEl.querySelectorAll(".grid-item[data-ev-id]").forEach((node) => {
    node.addEventListener("keydown", (ke) => {
      if (ke.target.closest("[data-join-link]")) return;
      if (ke.key !== "Enter" && ke.key !== " ") return;
      ke.preventDefault();
      const evId = node.getAttribute("data-ev-id");
      const evAcct = node.getAttribute("data-ev-account");
      const evCal = node.getAttribute("data-ev-cal") || "";
      const ev = events.find((x) => x.id === evId && (!evAcct || x.account === evAcct) && (x.calendarId || "") === evCal);
      if (ev) onSelectEvent(ev);
    });
    node.addEventListener("pointerdown", (e) => {
      if (e.target.closest("[data-join-link]")) return;
      if (e.button !== 0) return;
      const evId = node.getAttribute("data-ev-id");
      const evAcct = node.getAttribute("data-ev-account");
      const evCal = node.getAttribute("data-ev-cal") || "";
      const ev = events.find((x) => x.id === evId && (!evAcct || x.account === evAcct) && (x.calendarId || "") === evCal);
      if (!ev) return;
      const isResize = Boolean(e.target.closest("[data-resize-ev]"));
      const realStart = parseDate(ev.start);
      const realEnd = parseDate(ev.end) || new Date(realStart.getTime() + 3600000);
      const durMins = Math.max(15, Math.round((realEnd - realStart) / 60000));
      const origCol = node.closest("[data-day-col]");
      const startOffsetY = e.clientY - node.getBoundingClientRect().top;
      const startX = e.clientX;
      const startY = e.clientY;

      if (ev.readOnly) {
        const cleanRo = () => {
          window.removeEventListener("pointerup", onUpRo);
          window.removeEventListener("pointercancel", cleanRo);
        };
        const onUpRo = (ue) => {
          cleanRo();
          if (Math.hypot(ue.clientX - startX, ue.clientY - startY) < 6) onSelectEvent(ev);
        };
        window.addEventListener("pointerup", onUpRo);
        window.addEventListener("pointercancel", cleanRo);
        return;
      }

      e.stopPropagation();
      const drag = {
        ev,
        evColor: getEventColor?.(ev) || null,
        isResize,
        durMins,
        startOffsetY,
        realStart,
        realEnd,
        targetDayKey: origCol.getAttribute("data-day-col"),
        targetStartMins: realStart.getHours() * 60 + realStart.getMinutes(),
        targetEndMins: realEnd.getHours() * 60 + realEnd.getMinutes(),
        lastClientX: startX,
        lastClientY: startY,
        moved: false,
        ghost: null,
        mountEl,
        onEdgeShift,
        onMoveResizeEvent,
        onSelectEvent,
      };
      activeEventDrag = drag;

      const onMove = (me) => {
        drag.lastClientX = me.clientX;
        drag.lastClientY = me.clientY;
        if (!drag.moved && Math.hypot(me.clientX - startX, me.clientY - startY) < 5) return;
        drag.moved = true;
        node.classList.add("dragging");

        if (isResize) {
          const liveRect = origCol.getBoundingClientRect();
          const rawEnd = snapMinutes(me.clientY - liveRect.top);
          drag.targetEndMins = Math.max(drag.targetStartMins + 15, Math.min(HOUR_END * 60, rawEnd));
          node.style.height = `${Math.max(20, ((drag.targetEndMins - drag.targetStartMins) / 60) * HOUR_PX - 2)}px`;
          const timeLabel = node.querySelector(".gi-time");
          if (timeLabel) {
            const dObj = parseDate(drag.targetDayKey);
            timeLabel.textContent = fmtRange(minsToDate(dObj, drag.targetStartMins), minsToDate(dObj, drag.targetEndMins));
          }
        } else {
          repositionActiveDragGhost();
          updateEdgeAutoPan(drag.mountEl, me.clientX, me.clientY, {
            isHtml5: false,
            onEdgeShift: drag.onEdgeShift,
          });
        }
      };

      const finishDrag = () => {
        window.removeEventListener("pointermove", onMove);
        window.removeEventListener("pointerup", finishDrag);
        window.removeEventListener("pointercancel", finishDrag);
        stopEdgeAutoPan();
        node.classList.remove("dragging");
        drag.ghost?.remove();
        const done = activeEventDrag;
        activeEventDrag = null;
        if (!done) return;
        if (!done.moved) {
          done.onSelectEvent(done.ev);
          return;
        }
        const dObj = parseDate(done.targetDayKey);
        const newStart = minsToDate(dObj, done.targetStartMins);
        const newEnd = done.isResize
          ? minsToDate(dObj, Math.max(done.targetStartMins + 15, done.targetEndMins))
          : new Date(newStart.getTime() + done.durMins * 60000);
        if (newStart.getTime() !== done.realStart.getTime() || newEnd.getTime() !== done.realEnd.getTime()) {
          done.onMoveResizeEvent(done.ev, newStart, newEnd);
        }
      };
      window.addEventListener("pointermove", onMove);
      window.addEventListener("pointerup", finishDrag);
      window.addEventListener("pointercancel", finishDrag);
    });
  });

  // Drag-to-create on empty grid cells
  dayCols.forEach((col) => {
    col.addEventListener("pointerdown", (e) => {
      if (e.button !== 0 || e.target !== col) return;
      const rect = col.getBoundingClientRect();
      const dayKey = col.getAttribute("data-day-col");
      const anchorMins = snapMinutes(e.clientY - rect.top);
      let endMins = anchorMins + 60;
      let moved = false;
      const box = document.createElement("div");
      box.className = "drag-create-box";
      box.style.top = `${((anchorMins - HOUR_START * 60) / 60) * HOUR_PX}px`;
      box.style.height = `${HOUR_PX}px`;
      const dObj = parseDate(dayKey);
      box.textContent = fmtRange(minsToDate(dObj, anchorMins), minsToDate(dObj, endMins));
      col.appendChild(box);

      const onMove = (me) => {
        moved = true;
        const liveRect = col.getBoundingClientRect();
        const cur = snapMinutes(me.clientY - liveRect.top);
        const lo = Math.min(anchorMins, cur);
        const hi = Math.max(anchorMins + 15, cur);
        endMins = hi;
        box.style.top = `${((lo - HOUR_START * 60) / 60) * HOUR_PX}px`;
        box.style.height = `${Math.max(20, ((hi - lo) / 60) * HOUR_PX)}px`;
        box.textContent = fmtRange(minsToDate(dObj, lo), minsToDate(dObj, hi));
      };

      const cleanupCreate = () => {
        window.removeEventListener("pointermove", onMove);
        window.removeEventListener("pointerup", onUp);
        window.removeEventListener("pointercancel", cleanupCreate);
        box.remove();
      };

      const onUp = (ue) => {
        const liveRect = col.getBoundingClientRect();
        cleanupCreate();
        const cur = moved ? snapMinutes(ue.clientY - liveRect.top) : anchorMins + DEFAULT_CREATE_MINS;
        const lo = Math.min(anchorMins, cur);
        const hi = Math.max(lo + 30, moved ? Math.max(anchorMins + 15, cur) : anchorMins + DEFAULT_CREATE_MINS);
        onDragCreate(minsToDate(dObj, lo), minsToDate(dObj, hi));
      };
      window.addEventListener("pointermove", onMove);
      window.addEventListener("pointerup", onUp);
      window.addEventListener("pointercancel", cleanupCreate);
    });
  });
}

const VIRTUAL_LOC_RE = /(zoom|meet\.google|teams\.microsoft|webex|https?:\/\/|virtual|online|phone)/i;

function isPhysicalLocation(loc) {
  const s = String(loc || "").trim();
  return Boolean(s) && !VIRTUAL_LOC_RE.test(s);
}

function computeTimedWarnings(timedEntries) {
  const warns = new Map();
  const evEntries = timedEntries.filter((e) => e.kind === "event" && e.item?.eventType !== "outOfOffice" && e.item?.myResponse !== "declined");
  const addWarn = (ev, label) => {
    const key = `${ev.account}:${ev.calendarId || ""}:${ev.id}`;
    const list = warns.get(key) || [];
    if (!list.includes(label)) list.push(label);
    warns.set(key, list);
  };
  for (let i = 0; i < evEntries.length; i++) {
    const a = evEntries[i];
    for (let j = 0; j < evEntries.length; j++) {
      if (i === j) continue;
      const b = evEntries[j];
      if (b.realStart < a.realEnd) continue;
      const gapMin = (b.realStart.getTime() - a.realEnd.getTime()) / 60000;
      // Evening Work -> Personal/iCloud transition within 45 min after 16:00
      if (
        a.item.account === "work" &&
        (b.item.account === "personal" || b.item.account === "icloud") &&
        a.endMin >= 16 * 60 &&
        gapMin >= 0 &&
        gapMin <= 45
      ) {
        addWarn(a.item, "Tight transition");
      }
      // Physical location travel buffer < 30 min before/after another event
      if (gapMin >= 0 && gapMin < 30) {
        if (isPhysicalLocation(a.item.location)) addWarn(a.item, "Travel buffer");
        if (isPhysicalLocation(b.item.location)) addWarn(b.item, "Travel buffer");
      }
    }
  }
  return warns;
}

export function renderCalendarGrid(mountEl, opts) {
  const {
    anchorDate,
    dayCount,
    events,
    reminders,
    trelloCards,
    timeblocks = [],
    visibleSources,
    showDone,
    firstHour = 6,
    lastHour = 23,
    openHour = 7,
    hourHeight = 60,
    defaultMinutes = 60,
    iconPrefs = {},
    contextMode = "all",
    lampFocus = false,
    getEventColor = () => null,
    onSelectEvent,
    onMoveResizeEvent,
    onDragCreate,
    onSelectReminder,
    onToggleReminder,
    onSelectCard,
    onToggleCardDone,
    onDropExternalItem,
    onEdgeShift,
    onContextMenuEvent = null,
    onContextMenuEmpty = null,
    onContextMenuReminder = null,
    onContextMenuCard = null,
  } = opts;
  HOUR_START = Math.max(0, Math.min(23, Math.round(firstHour)));
  HOUR_END = Math.max(HOUR_START + 1, Math.min(24, Math.round(lastHour)));
  const requestedHourPx = Math.max(30, Math.min(120, Math.round(hourHeight)));
  const visibleHours = Math.max(1, HOUR_END - HOUR_START);
  const exactBodyH = Number(opts._exactBodyH) || 0;
  const prevBodyH = mountEl.querySelector(".cal-body-scroll")?.clientHeight || 0;
  const prevTopH = mountEl.querySelector(".cal-top-sticky")?.offsetHeight || 0;
  const availH = exactBodyH || prevBodyH || (mountEl.clientHeight > 0 ? Math.max(0, mountEl.clientHeight - (prevTopH || 132)) : 0);
  const fillHourPx = availH > 0 ? Math.ceil(availH / visibleHours) : requestedHourPx;
  HOUR_PX = Math.max(requestedHourPx, Math.min(160, fillHourPx));
  DEFAULT_CREATE_MINS = Math.max(15, Math.min(240, Math.round(defaultMinutes)));

  const prevScroll = mountEl.querySelector(".cal-body-scroll")?.scrollTop ?? null;
  const prevScrollLeft = mountEl.querySelector(".cal-body-scroll")?.scrollLeft ?? 0;

  const now = new Date();
  const todayKey = localDayKey(now);
  const days = Array.from({ length: dayCount }, (_, i) => addDays(anchorDate, i));
  const colMin = dayCount >= 10 ? 105 : dayCount >= 7 ? 116 : dayCount >= 5 ? 140 : 180;

  let headHtml = `<div class="cal-gutter-head">${esc(localGmtLabel())}</div>`;
  for (const d of days) {
    const key = localDayKey(d);
    const isToday = key === todayKey;
    const dow = d.toLocaleDateString([], { weekday: "short" });
    headHtml += `
      <div class="cal-day-head ${isToday ? "is-today" : ""}${lampFocus && !isToday ? " lamp-dimmed" : ""}" data-day-head="${key}">
        <span class="dow">${esc(dow)}</span>
        <span class="dom">${d.getDate()}</span>
      </div>
    `;
  }

  const alldayHtml = buildAllDayTrayHtml({
    days,
    dayCount,
    todayKey,
    events,
    reminders,
    trelloCards,
    visibleSources,
    showDone,
    getEventColor,
    iconPrefs,
    contextMode,
    lampFocus,
  });

  let gutterHtml = "";
  for (let h = HOUR_START; h < HOUR_END; h += 1) {
    gutterHtml += `<div class="cal-hour-label">${esc(fmtHourGutter(h))}</div>`;
  }
  const nowMins = now.getHours() * 60 + now.getMinutes();
  const showNow = nowMins >= HOUR_START * 60 && nowMins <= HOUR_END * 60;
  const nowTop = ((nowMins - HOUR_START * 60) / 60) * HOUR_PX;
  if (showNow) {
    gutterHtml += `<div class="cal-now-pill" style="top:${nowTop}px">${esc(fmtCompactNow(now))}</div>`;
  }

  const colsHtml = buildTimedColumnsHtml({
    days,
    todayKey,
    now,
    showNow,
    nowTop,
    events,
    reminders,
    trelloCards,
    timeblocks,
    visibleSources,
    showDone,
    getEventColor,
    iconPrefs,
    contextMode,
    lampFocus,
  });

  const gridVars = `--day-count:${dayCount};--col-min:${colMin}px;--hour-height:${HOUR_PX}px;`;
  mountEl.innerHTML = `
    <div class="cal-top-sticky" style="${gridVars}">
      <div class="cal-header-grid">${headHtml}</div>
      <div class="cal-allday-grid">${alldayHtml}</div>
    </div>
    <div class="cal-body-scroll" style="${gridVars}">
      <div class="cal-time-grid">
        <div class="cal-time-gutter">${gutterHtml}</div>
        ${colsHtml}
      </div>
    </div>
  `;

  const topSticky = mountEl.querySelector(".cal-top-sticky");
  const bodyScroll = mountEl.querySelector(".cal-body-scroll");
  if (!exactBodyH && bodyScroll && bodyScroll.clientHeight > 0) {
    const targetPx = Math.max(requestedHourPx, Math.min(160, Math.ceil(bodyScroll.clientHeight / visibleHours)));
    if (Math.abs(targetPx - HOUR_PX) >= 1) {
      renderCalendarGrid(mountEl, { ...opts, _exactBodyH: bodyScroll.clientHeight });
      return;
    }
  }
  bodyScroll.addEventListener("scroll", () => { topSticky.scrollLeft = bodyScroll.scrollLeft; });
  topSticky.addEventListener("scroll", () => { bodyScroll.scrollLeft = topSticky.scrollLeft; });
  bindDayScroll(mountEl, onEdgeShift);

  if (!hasInitialScrolled && prevScroll === null) {
    const targetOpenHour = openHour < 0 ? Math.max(HOUR_START, new Date().getHours() - 1) : openHour;
    bodyScroll.scrollTop = Math.max(0, (targetOpenHour - HOUR_START) * HOUR_PX);
    hasInitialScrolled = true;
  } else if (prevScroll !== null) {
    bodyScroll.scrollTop = prevScroll;
    bodyScroll.scrollLeft = prevScrollLeft;
  }

  mountEl.querySelectorAll("[data-ev-id]").forEach((node) => {
    const findEv = () => {
      const evId = node.getAttribute("data-ev-id");
      const evAcct = node.getAttribute("data-ev-account");
      const evCal = node.getAttribute("data-ev-cal");
      return events.find((e) => e.id === evId && (!evAcct || e.account === evAcct) && (!evCal || (e.calendarId || "") === evCal));
    };
    if (!node.classList.contains("grid-item")) {
      node.addEventListener("click", () => {
        const ev = findEv();
        if (ev) onSelectEvent(ev);
      });
    }
    if (onContextMenuEvent) {
      node.addEventListener("contextmenu", (e) => {
        const ev = findEv();
        if (!ev) return;
        e.preventDefault();
        e.stopPropagation();
        onContextMenuEvent(e, ev);
      });
    }
  });
  if (onContextMenuReminder) {
    mountEl.querySelectorAll("[data-drag-kind='reminder']").forEach((node) => {
      node.addEventListener("contextmenu", (e) => {
        const rem = reminders.find((r) => r.id === node.getAttribute("data-drag-id"));
        if (!rem) return;
        e.preventDefault();
        e.stopPropagation();
        onContextMenuReminder(e, rem);
      });
    });
  }
  if (onContextMenuCard) {
    mountEl.querySelectorAll("[data-drag-kind='trello']").forEach((node) => {
      node.addEventListener("contextmenu", (e) => {
        const card = trelloCards.find((c) => c.id === node.getAttribute("data-drag-id"));
        if (!card) return;
        e.preventDefault();
        e.stopPropagation();
        onContextMenuCard(e, card);
      });
    });
  }
  if (onContextMenuEmpty) {
    mountEl.querySelectorAll("[data-day-col]").forEach((col) => {
      col.addEventListener("contextmenu", (e) => {
        if (e.target !== col) return;
        const rect = col.getBoundingClientRect();
        const dayKey = col.getAttribute("data-day-col");
        const dObj = parseDate(dayKey);
        if (!dObj) return;
        const mins = snapMinutes(e.clientY - rect.top);
        e.preventDefault();
        onContextMenuEmpty(e, { dayKey, startDt: minsToDate(dObj, mins), allDay: false });
      });
    });
    mountEl.querySelectorAll("[data-drop-day]").forEach((cell) => {
      cell.addEventListener("contextmenu", (e) => {
        if (e.target.closest("[data-ev-id], [data-drag-kind]")) return;
        const dayKey = cell.getAttribute("data-drop-day");
        const dObj = parseDate(dayKey);
        if (!dObj) return;
        e.preventDefault();
        onContextMenuEmpty(e, { dayKey, startDt: dObj, allDay: true });
      });
    });
  }
  mountEl.querySelectorAll("[data-rem-toggle]").forEach((btn) => {
    btn.addEventListener("click", (e) => {
      e.stopPropagation();
      const rem = reminders.find((r) => r.id === btn.getAttribute("data-rem-toggle"));
      if (rem) onToggleReminder(rem, btn);
    });
  });
  mountEl.querySelectorAll("[data-rem-id]").forEach((span) => {
    span.addEventListener("click", (e) => {
      e.stopPropagation();
      const rem = reminders.find((r) => r.id === span.getAttribute("data-rem-id"));
      if (rem) onSelectReminder(rem);
    });
  });
  mountEl.querySelectorAll("[data-card-toggle]").forEach((btn) => {
    btn.addEventListener("click", (e) => {
      e.stopPropagation();
      const card = trelloCards.find((c) => c.id === btn.getAttribute("data-card-toggle"));
      if (card) onToggleCardDone(card, btn);
    });
  });
  mountEl.querySelectorAll("[data-card-id]").forEach((span) => {
    span.addEventListener("click", (e) => {
      e.stopPropagation();
      const card = trelloCards.find((c) => c.id === span.getAttribute("data-card-id"));
      if (card) onSelectCard(card);
    });
  });

  bindExternalDropTargets(mountEl, { onDropExternalItem, onEdgeShift });
  bindPointerInteractions(mountEl, { events, getEventColor, onSelectEvent, onMoveResizeEvent, onDragCreate, onEdgeShift });
}
