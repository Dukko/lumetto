import { createAgentSidebar } from "./agent.js";
import { api, getLastWriteAt } from "./api.js";
import {
  addDays,
  collapseDuplicateEvents,
  computeRangeCapacity,
  esc,
  extractMeetingUrl,
  formatRangeHeading,
  getExternalDrag,
  getMeetingInfo,
  localDayKey,
  parseDate,
  renderCalendarGrid,
  updateCalendarNowLine,
} from "./calendar.js";
import { closeContextMenu, showContextMenu } from "./context-menu.js";
import {
  confirmDeleteEvent,
  confirmDialog,
  openCalendarManagerDrawer,
  openCardDrawer,
  openChangelogDrawer,
  openConnectionsDrawer,
  openEventDrawer,
  openGotTimeDrawer,
  openOrganizeDayDrawer,
  openReminderDrawer,
  openSearchJumpDrawer,
  renderOmnibarFields,
  showWhatsNewModal,
} from "./drawer.js";
import { normalizeIconKey } from "./icons.js";
import { isoWeekNumber, renderMiniCalendar } from "./mini-cal.js";
import { openNoteReader, openVaultDrawer, syncVaultUsage } from "./obsidian.js";
import { renderTasksRail } from "./tasks-rail.js";

function startOfToday() {
  const n = new Date();
  return new Date(n.getFullYear(), n.getMonth(), n.getDate(), 0, 0, 0);
}

const PREF_GROUPS = ["calendars", "calendarColors", "hiddenEvents", "taskLists", "icons", "appearance", "layout", "newItems"];
const PREF_GROUP_LABELS = {
  calendars: "Calendars",
  calendarColors: "Calendar colors",
  hiddenEvents: "Hidden events",
  taskLists: "Task lists",
  icons: "Icons",
  appearance: "Appearance",
  layout: "Layout",
  newItems: "New items",
};

function humanizeError(raw) {
  const s = String(raw || "").trim();
  if (!s) return "Could not sync right now. Try refreshing.";
  if (/401|expired|unauth|invalid_grant/i.test(s)) return "Authentication expired. Reconnect in Settings.";
  if (/502|503|504|failed to fetch|network/i.test(s)) return "Could not reach the server. Check your connection and retry.";
  if (/disconnected/i.test(s)) return "Account disconnected. Sign in with Google in Settings.";
  return s;
}
const DEFAULT_PREF_SYNC = { calendars: true, calendarColors: true, hiddenEvents: true, taskLists: true, icons: true, appearance: false, layout: false, newItems: false };
const COLOR_PRESETS = ["#b85346", "#d97575", "#1e6f68", "#0b8043", "#4d7ba8", "#7c5cbf", "#c47d1a", "#6e6a62"];

function loadJsonLS(key, fallback) {
  try {
    const raw = localStorage.getItem(key);
    if (!raw) return fallback;
    const parsed = JSON.parse(raw);
    return parsed && typeof parsed === "object" ? parsed : fallback;
  } catch {
    return fallback;
  }
}

const savedDays = Number(localStorage.getItem("lumetto.dayCount")) || 5;
const legacyTheme = localStorage.getItem("lumetto.theme");
const savedThemePref = localStorage.getItem("lumetto.themePref") || (legacyTheme === "dark" ? "Brass" : "Paper");
const savedPrefSync = { ...DEFAULT_PREF_SYNC, ...loadJsonLS("lumetto.prefSync", {}) };
const savedLocalPrefsRaw = loadJsonLS("lumetto.localPrefs", {});
const savedLocalPrefs = Object.fromEntries(
  PREF_GROUPS.map((g) => [g, savedLocalPrefsRaw[g] && typeof savedLocalPrefsRaw[g] === "object" ? { ...savedLocalPrefsRaw[g] } : {}])
);

const clampInt = (raw, min, max, fallback) => {
  if (raw === null || raw === undefined || raw === "") return fallback;
  const n = Number(raw);
  return Number.isFinite(n) ? Math.max(min, Math.min(max, Math.round(n))) : fallback;
};
let savedFirstHour = clampInt(localStorage.getItem("lumetto.firstHour"), 0, 23, 6);
let savedLastHour = Math.max(savedFirstHour + 1, clampInt(localStorage.getItem("lumetto.lastHour"), 1, 24, 23));
let savedOpenHour = clampInt(localStorage.getItem("lumetto.openHour"), -1, 23, 7);
let savedHourHeight = clampInt(localStorage.getItem("lumetto.hourHeight"), 30, 120, 60);
if (savedFirstHour === 0 && savedLastHour === 1 && savedHourHeight === 30) {
  savedFirstHour = 6;
  savedLastHour = 23;
  savedOpenHour = 7;
  savedHourHeight = 60;
  try {
    localStorage.removeItem("lumetto.firstHour");
    localStorage.removeItem("lumetto.lastHour");
    localStorage.removeItem("lumetto.openHour");
    localStorage.removeItem("lumetto.hourHeight");
  } catch { /* ignore storage errors */ }
}
const savedDefaultMinutesRaw = Number(localStorage.getItem("lumetto.defaultMinutes"));
const savedDefaultMinutes = [15, 30, 45, 60, 90, 120].includes(savedDefaultMinutesRaw) ? savedDefaultMinutesRaw : 60;
const savedDefaultReminderList = localStorage.getItem("lumetto.defaultReminderList") || "";
const savedDefaultWorkCalendar = localStorage.getItem("lumetto.defaultWorkCalendar") || "";
const savedDefaultPersonalCalendar = localStorage.getItem("lumetto.defaultPersonalCalendar") || "";
const savedDefaultTrelloList = localStorage.getItem("lumetto.defaultTrelloList") || "";
const savedAutoFocusTime = localStorage.getItem("lumetto.autoFocusTime") !== "0";
const savedUnplannableTasks = loadJsonLS("lumetto.unplannableTasks", {});

function normalizeTaskTitle(raw) {
  return String(raw || "").trim().toLowerCase().replace(/\s+/g, " ");
}
const savedVaultUsageSync = localStorage.getItem("lumetto.vaultUsageSync") !== "0";
const savedContextMode = ["all", "work", "focus", "home"].includes(localStorage.getItem("lumetto.contextMode"))
  ? localStorage.getItem("lumetto.contextMode")
  : "all";
const savedAlertsEnabled = localStorage.getItem("lumetto.alertsEnabled") === "1";
const savedAlertsLeadRaw = Number(localStorage.getItem("lumetto.alertsLead"));
const savedAlertsLead = [0, 5, 10, 15, 30, 60].includes(savedAlertsLeadRaw) ? savedAlertsLeadRaw : 10;
const savedMutedCalendars = loadJsonLS("lumetto.mutedCalendars", {});

const state = {
  theme: savedThemePref === "Midnight" ? "midnight" : savedThemePref === "Brass" ? "dark" : "light",
  themePref: ["Paper", "Brass", "Midnight", "Match System"].includes(savedThemePref) ? savedThemePref : "Paper",
  lastDarkThemePref: savedThemePref === "Midnight" ? "Midnight" : "Brass",
  firstHour: savedFirstHour,
  lastHour: savedLastHour,
  openHour: savedOpenHour,
  hourHeight: savedHourHeight,
  defaultMinutes: savedDefaultMinutes,
  defaultReminderList: savedDefaultReminderList,
  defaultWorkCalendar: savedDefaultWorkCalendar,
  defaultPersonalCalendar: savedDefaultPersonalCalendar,
  defaultTrelloList: savedDefaultTrelloList,
  autoFocusTime: savedAutoFocusTime,
  unplannableTasks: savedUnplannableTasks && typeof savedUnplannableTasks === "object" ? { ...savedUnplannableTasks } : {},
  vaultUsageSync: savedVaultUsageSync,
  contextMode: savedContextMode,
  anchorDate: startOfToday(),
  miniCalMonth: new Date(new Date().getFullYear(), new Date().getMonth(), 1),
  dayCount: Math.max(1, Math.min(14, savedDays)),
  leftOpen: localStorage.getItem("lumetto.leftOpen") !== "0",
  rightOpen: localStorage.getItem("lumetto.rightOpen") !== "0",
  agentOpen: localStorage.getItem("lumetto.agentOpen") === "1",
  visibleSources: { work: true, personal: true, icloud: true, reminders: true, trello: true },
  calendars: [],
  pickerExpanded: { work: false, personal: false, icloud: false, reminders: false, trello: false },
  openColorPicker: null,
  showHiddenEvents: false,
  hiddenEventsExpanded: false,
  lastIcloudEvents: [],
  icloudCalendarError: null,
  prefSync: savedPrefSync,
  localPrefs: savedLocalPrefs,
  prefVersion: Number(localStorage.getItem("lumetto.prefVersion")) || 0,
  defaultAccount: "personal",
  railSource: "all",
  railSearch: "",
  railScope: "all",
  showDone: false,
  undatedOnly: false,
  undatedOpen: true,
  undatedLimit: 40,
  captureType: "event",
  data: null,
  overviewEtag: null,
  loadedWindows: [],
  calendarFetchSeq: 0,
  calendarBusy: false,
  lastCapacityLabel: "",
  lastSyncedAt: null,
  alertsEnabled: savedAlertsEnabled,
  alertsLead: savedAlertsLead,
  mutedCalendars: savedMutedCalendars,
  lampFocus: false,
};

const el = {
  shell: document.getElementById("appShell"),
  workspace: document.getElementById("workspace"),
  leftSidebar: document.getElementById("leftSidebar"),
  tasksRail: document.getElementById("tasksRail"),
  agentSidebar: document.getElementById("agentSidebar"),
  openAgentBtn: document.getElementById("openAgentBtn"),
  rangeHeading: document.getElementById("rangeHeading"),
  weekPill: document.getElementById("weekPill"),
  capacityPill: document.getElementById("capacityPill"),
  miniCalMount: document.getElementById("miniCalMount"),
  sidebarSyncRows: document.getElementById("sidebarSyncRows"),
  sidebarSyncSummary: document.getElementById("sidebarSyncSummary"),
  sidebarSyncDot: document.getElementById("sidebarSyncDot"),
  railConnDot: document.getElementById("railConnDot"),
  sbRemCount: document.getElementById("sbRemCount"),
  sbTrelloCount: document.getElementById("sbTrelloCount"),
  calPickerWork: document.getElementById("calPickerWork"),
  calPickerPersonal: document.getElementById("calPickerPersonal"),
  calPickerIcloud: document.getElementById("calPickerIcloud"),
  sbIcloudSub: document.getElementById("sbIcloudSub"),
  taskListPickerRem: document.getElementById("taskListPickerRem"),
  taskListPickerTrello: document.getElementById("taskListPickerTrello"),
  hiddenEventsSection: document.getElementById("hiddenEventsSection"),
  refreshBtn: document.getElementById("refreshBtn"),
  calLoadingBar: document.getElementById("calLoadingBar"),
  meetingJoinBar: document.getElementById("meetingJoinBar"),
  calendarNoticeBar: document.getElementById("calendarNoticeBar"),
  calendarMount: document.getElementById("calendarMount"),
  railSummary: document.getElementById("railSummary"),
  railFilterToggleBtn: document.getElementById("railFilterToggleBtn"),
  railFiltersWrap: document.getElementById("railFiltersWrap"),
  railSearchInput: document.getElementById("railSearchInput"),
  railScopeSelect: document.getElementById("railScopeSelect"),
  undatedOnlyToggle: document.getElementById("undatedOnlyToggle"),
  showDoneToggle: document.getElementById("showDoneToggle"),
  railQuickAddForm: document.getElementById("railQuickAddForm"),
  railAddKind: document.getElementById("railAddKind"),
  railQuickAddInput: document.getElementById("railQuickAddInput"),
  railBody: document.getElementById("railBody"),
  scrim: document.getElementById("scrim"),
  drawer: document.getElementById("drawer"),
  drawerTitle: document.getElementById("drawerTitle"),
  drawerBody: document.getElementById("drawerBody"),
  omnibar: document.getElementById("omnibar"),
  omnibarForm: document.getElementById("omnibarForm"),
  omnibarFields: document.getElementById("omnibarFields"),
  toastStack: document.getElementById("toastStack"),
};

function toast(message, { type = "info", undoLabel = null, onUndo = null } = {}) {
  const node = document.createElement("div");
  node.className = `toast ${type}`;
  node.innerHTML = `<span>${esc(message)}</span>${undoLabel ? `<button type="button" class="toast-undo">${esc(undoLabel)}</button>` : ""}`;
  el.toastStack.appendChild(node);
  const timer = setTimeout(() => node.remove(), undoLabel ? 5800 : 3400);
  if (undoLabel && onUndo) {
    node.querySelector(".toast-undo").addEventListener("click", () => {
      clearTimeout(timer);
      node.remove();
      onUndo();
    });
  }
}

function closeMobileDrawers({ keepScrim = false } = {}) {
  el.leftSidebar?.classList.remove("mobile-drawer-open");
  el.tasksRail?.classList.remove("mobile-drawer-open");
  if (!keepScrim && el.drawer.hidden) {
    el.scrim.hidden = true;
  }
}

let lastDrawerTrigger = null;
let drawerTrapHandler = null;

function getFocusableIn(root) {
  return Array.from(root.querySelectorAll('a[href], button:not(:disabled), input:not(:disabled), select:not(:disabled), textarea:not(:disabled), [tabindex]:not([tabindex="-1"])'))
    .filter((node) => !node.hidden && node.offsetParent !== null);
}

function showDrawer() {
  if (el.drawer.hidden) {
    lastDrawerTrigger = document.activeElement instanceof HTMLElement ? document.activeElement : null;
  }
  closeMobileDrawers({ keepScrim: true });
  el.drawerBody._lumettoDirtyCheck = null;
  el.scrim.hidden = false;
  el.drawer.hidden = false;
  el.shell.classList.add("drawer-open");
  el.shell.inert = true;
  if (!drawerTrapHandler) {
    drawerTrapHandler = (e) => {
      if (e.key !== "Tab" || el.drawer.hidden || el.omnibar?.open || document.getElementById("confirmDialog")?.open) return;
      const items = getFocusableIn(el.drawer);
      if (!items.length) return;
      const first = items[0];
      const last = items[items.length - 1];
      if (e.shiftKey && document.activeElement === first) {
        e.preventDefault();
        last.focus();
      } else if (!e.shiftKey && document.activeElement === last) {
        e.preventDefault();
        first.focus();
      }
    };
    window.addEventListener("keydown", drawerTrapHandler, true);
  }
  setTimeout(() => {
    const items = getFocusableIn(el.drawerBody);
    (items[0] || document.getElementById("drawerCloseBtn"))?.focus();
  }, 15);
}

function closeDrawer() {
  el.drawerBody._lumettoDirtyCheck = null;
  closeMobileDrawers({ keepScrim: true });
  el.scrim.hidden = true;
  el.drawer.hidden = true;
  el.shell.classList.remove("drawer-open");
  el.shell.inert = false;
  if (drawerTrapHandler) {
    window.removeEventListener("keydown", drawerTrapHandler, true);
    drawerTrapHandler = null;
  }
  if (lastDrawerTrigger && lastDrawerTrigger.isConnected) {
    lastDrawerTrigger.focus();
  }
  lastDrawerTrigger = null;
}

async function requestCloseDrawer(opts) {
  if (opts && opts.force) {
    closeDrawer();
    return true;
  }
  if (!el.drawer.hidden && typeof el.drawerBody._lumettoDirtyCheck === "function" && el.drawerBody._lumettoDirtyCheck()) {
    const discard = await confirmDialog({
      title: "Discard unsaved changes?",
      message: "You have unsaved edits in this panel. Discard them and close?",
      confirmLabel: "Discard",
      cancelLabel: "Keep editing",
      danger: true,
    });
    if (!discard) return false;
  }
  closeDrawer();
  return true;
}

function setOmnibarError(msg) {
  const errEl = document.getElementById("omnibarErr");
  if (!errEl) return;
  if (!msg) {
    errEl.hidden = true;
    errEl.textContent = "";
  } else {
    errEl.textContent = msg;
    errEl.hidden = false;
  }
}

function saveLocalPrefsState() {
  try {
    localStorage.setItem("lumetto.localPrefs", JSON.stringify(state.localPrefs));
    localStorage.setItem("lumetto.prefSync", JSON.stringify(state.prefSync));
    localStorage.setItem("lumetto.prefVersion", String(state.prefVersion));
  } catch { /* ignore storage quota errors */ }
}

function normalizeEventAccount(account) {
  if (account === "work") return "work";
  if (account === "icloud") return "icloud";
  return "personal";
}

function calPrefKey(account, calendarId, calendarName = "") {
  if (account === "icloud") return `icloud/${calendarName}`;
  return `${account}/${calendarId || "primary"}`;
}

function getCalendarOriginalColor(account, calendarId) {
  const cid = calendarId || "primary";
  const match = (state.calendars || []).find((c) => c.account === account && c.id === cid);
  return match?.color || null;
}

function getEventColor(ev) {
  const acct = normalizeEventAccount(ev.account);
  const cid = ev.calendarId || "primary";
  const key = calPrefKey(acct, cid, ev.calendarName || "");
  const custom = state.localPrefs.calendarColors?.[key];
  if (typeof custom === "string" && /^#[0-9a-f]{6}$/i.test(custom)) return custom.toLowerCase();
  if (typeof ev.color === "string" && /^#[0-9a-f]{6}$/i.test(ev.color)) return ev.color.toLowerCase();
  return getCalendarOriginalColor(acct, cid);
}

function isCalendarVisible(account, calendarId, calendarName = "") {
  const cid = calendarId || "primary";
  const key = calPrefKey(account, cid, calendarName);
  if (typeof state.localPrefs.calendars[key] === "boolean") {
    return state.localPrefs.calendars[key];
  }
  return account === "icloud" ? false : cid === "primary";
}

function isCalendarShown(account, calendarId, calendarName = "") {
  const acct = normalizeEventAccount(account);
  return Boolean(state.visibleSources[acct]) && isCalendarVisible(acct, calendarId || "primary", calendarName || "");
}

function isTaskListVisible(kind, idOrName) {
  if (!idOrName) return true;
  const key = `${kind}/${idOrName}`;
  if (typeof state.localPrefs.taskLists[key] === "boolean") {
    return state.localPrefs.taskLists[key];
  }
  return true;
}

function hiddenEventKey(ev, { series = false } = {}) {
  const acct = normalizeEventAccount(ev.account);
  const calPart = acct === "icloud" ? (ev.calendarName || ev.calendarId || "iCloud") : (ev.calendarId || "primary");
  const idPart = series && ev.recurringEventId ? `series:${ev.recurringEventId}` : ev.id;
  return `${acct}/${calPart}/${idPart}`;
}

function isPrefHiddenValue(val) {
  return val === true || (typeof val === "string" && val.length > 0);
}

function isEventHidden(ev) {
  if (!ev) return false;
  const map = state.localPrefs.hiddenEvents || {};
  if (isPrefHiddenValue(map[hiddenEventKey(ev)])) return true;
  if (ev.recurringEventId && isPrefHiddenValue(map[hiddenEventKey(ev, { series: true })])) return true;
  return false;
}

function formatHiddenEventLabel(ev, { series = false } = {}) {
  const title = String(ev?.summary || "Event").trim() || "Event";
  if (series) return `${title} (series)`.slice(0, 140);
  const dt = parseDate(ev?.start);
  if (!dt) return title.slice(0, 140);
  const datePart = dt.toLocaleDateString([], { month: "short", day: "numeric" });
  return `${title} · ${datePart}`.slice(0, 140);
}

function visibleEvents() {
  const out = [];
  for (const ev of state.data?.calendar?.events || []) {
    if (ev.eventType === "workingLocation") continue;
    const acct = normalizeEventAccount(ev.account);
    if (!state.visibleSources[acct]) continue;
    if (!isCalendarVisible(acct, ev.calendarId || "primary", ev.calendarName || "")) continue;
    if (isEventHidden(ev)) {
      if (state.showHiddenEvents) out.push({ ...ev, _isHiddenPreview: true });
      continue;
    }
    out.push(ev);
  }
  return out;
}

function resolveThemeAttr(themePref) {
  if (themePref === "Midnight") return "midnight";
  if (themePref === "Brass") return "dark";
  if (themePref === "Match System") {
    return window.matchMedia?.("(prefers-color-scheme: dark)").matches ? "dark" : "light";
  }
  return "light";
}

function applyTheme(themeOrPref, { persistPref = false } = {}) {
  let nextPref = "Paper";
  if (themeOrPref === "dark" || themeOrPref === "Brass") nextPref = "Brass";
  else if (themeOrPref === "midnight" || themeOrPref === "Midnight") nextPref = "Midnight";
  else if (themeOrPref === "Match System" || themeOrPref === "system") nextPref = "Match System";
  else nextPref = "Paper";

  state.themePref = nextPref;
  if (nextPref === "Brass" || nextPref === "Midnight") state.lastDarkThemePref = nextPref;
  const resolved = resolveThemeAttr(nextPref);
  state.theme = resolved;
  document.documentElement.dataset.theme = resolved;
  try {
    localStorage.setItem("lumetto.themePref", nextPref);
    localStorage.setItem("lumetto.theme", resolved === "light" ? "light" : "dark");
  } catch { /* ignore storage errors */ }
  const label = resolved === "light" ? "Switch to dark mode" : "Switch to light mode";
  for (const id of ["themeToggleBtn", "mobileThemeBtn"]) {
    const btn = document.getElementById(id);
    if (btn) {
      btn.setAttribute("aria-label", label);
      btn.setAttribute("title", label);
    }
  }
  if (persistPref) {
    setLocalPref("appearance", "theme", nextPref);
  }
}

function resolveDefaultReminderListId() {
  if (!state.defaultReminderList) return null;
  const hit = (state.data?.reminders?.lists || []).find((l) => l.title === state.defaultReminderList);
  return hit?.id || null;
}

function saveLayoutAndDefaultsLS() {
  try {
    localStorage.setItem("lumetto.firstHour", String(state.firstHour));
    localStorage.setItem("lumetto.lastHour", String(state.lastHour));
    localStorage.setItem("lumetto.openHour", String(state.openHour));
    localStorage.setItem("lumetto.hourHeight", String(state.hourHeight));
    localStorage.setItem("lumetto.defaultMinutes", String(state.defaultMinutes));
    localStorage.setItem("lumetto.defaultReminderList", state.defaultReminderList || "");
    localStorage.setItem("lumetto.defaultWorkCalendar", state.defaultWorkCalendar || "");
    localStorage.setItem("lumetto.defaultPersonalCalendar", state.defaultPersonalCalendar || "");
    localStorage.setItem("lumetto.defaultTrelloList", state.defaultTrelloList || "");
    localStorage.setItem("lumetto.autoFocusTime", state.autoFocusTime ? "1" : "0");
    localStorage.setItem("lumetto.unplannableTasks", JSON.stringify(state.unplannableTasks || {}));
    localStorage.setItem("lumetto.vaultUsageSync", state.vaultUsageSync ? "1" : "0");
  } catch { /* ignore storage errors */ }
}

function applySyncedKnownPrefs(changedGroups = PREF_GROUPS) {
  if (changedGroups.includes("appearance") && state.prefSync.appearance) {
    const raw = state.localPrefs.appearance?.theme;
    if (typeof raw === "string") {
      const low = raw.toLowerCase();
      if (low === "paper" || low === "light") applyTheme("Paper");
      else if (low === "brass" || low === "dark") applyTheme("Brass");
      else if (low === "midnight") applyTheme("Midnight");
      else if (low === "match system" || low === "system") applyTheme("Match System");
    }
  }
  if (changedGroups.includes("layout") && state.prefSync.layout) {
    const lay = state.localPrefs.layout || {};
    const d = lay.dayCount ?? lay.daysShown;
    if (typeof d === "number" && Number.isFinite(d)) {
      state.dayCount = Math.max(1, Math.min(14, Math.round(d)));
      localStorage.setItem("lumetto.dayCount", String(state.dayCount));
    }
    const sd = lay.showDone ?? lay.showCompleted;
    if (typeof sd === "boolean") {
      state.showDone = sd;
      if (el.showDoneToggle) el.showDoneToggle.checked = sd;
      updateFilterToggleState();
    }
    if (typeof lay.firstHour === "number" && Number.isFinite(lay.firstHour)) {
      state.firstHour = clampInt(lay.firstHour, 0, 23, state.firstHour);
    }
    if (typeof lay.lastHour === "number" && Number.isFinite(lay.lastHour)) {
      state.lastHour = clampInt(lay.lastHour, 1, 24, state.lastHour);
    }
    if (state.firstHour >= state.lastHour) {
      if (state.firstHour < 23) state.lastHour = state.firstHour + 1;
      else state.firstHour = state.lastHour - 1;
    }
    if (typeof lay.openHour === "number" && Number.isFinite(lay.openHour)) {
      state.openHour = clampInt(lay.openHour, -1, 23, state.openHour);
    }
    if (typeof lay.hourHeight === "number" && Number.isFinite(lay.hourHeight)) {
      state.hourHeight = clampInt(lay.hourHeight, 30, 120, state.hourHeight);
    }
    saveLayoutAndDefaultsLS();
  }
  if (changedGroups.includes("newItems") && state.prefSync.newItems) {
    const ni = state.localPrefs.newItems || {};
    if (ni.defaultAccount === "work" || ni.defaultAccount === "personal") state.defaultAccount = ni.defaultAccount;
    if (typeof ni.defaultMinutes === "number" && [15, 30, 45, 60, 90, 120].includes(ni.defaultMinutes)) {
      state.defaultMinutes = ni.defaultMinutes;
    }
    if (typeof ni.defaultReminderList === "string") {
      state.defaultReminderList = ni.defaultReminderList;
    }
    if (typeof ni.defaultWorkCalendar === "string") {
      state.defaultWorkCalendar = ni.defaultWorkCalendar;
    }
    if (typeof ni.defaultPersonalCalendar === "string") {
      state.defaultPersonalCalendar = ni.defaultPersonalCalendar;
    }
    if (typeof ni.defaultTrelloList === "string") {
      state.defaultTrelloList = ni.defaultTrelloList;
    }
    if (typeof ni.autoFocusTime === "boolean") {
      state.autoFocusTime = ni.autoFocusTime;
    }
    const nextUnplannable = {};
    for (const [k, v] of Object.entries(ni)) {
      if (k.startsWith("unplannable:") && typeof v === "string" && v.trim()) {
        const norm = normalizeTaskTitle(k.slice("unplannable:".length));
        if (norm) nextUnplannable[norm] = v.trim();
      }
    }
    if (Object.keys(nextUnplannable).length || Object.keys(ni).some((k) => k.startsWith("unplannable:"))) {
      state.unplannableTasks = nextUnplannable;
    }
    if (["all", "work", "focus", "home"].includes(ni.contextMode)) {
      state.contextMode = ni.contextMode;
      try { localStorage.setItem("lumetto.contextMode", ni.contextMode); } catch { /* ignore */ }
      syncContextModeButtons();
    }
    saveLayoutAndDefaultsLS();
  }
}

async function setLocalPref(group, key, value) {
  return setLocalPrefsBatch([{ group, key, value }]);
}

async function setLocalPrefsBatch(entries) {
  if (!entries?.length) return;
  const nowIso = new Date().toISOString();
  const toSync = [];
  for (const { group, key, value } of entries) {
    if (!state.localPrefs[group]) state.localPrefs[group] = {};
    if (value === null) delete state.localPrefs[group][key];
    else state.localPrefs[group][key] = value;
    if (state.prefSync[group]) {
      toSync.push({ group, key, value, updatedAt: nowIso });
    }
  }
  saveLocalPrefsState();
  if (!toSync.length) return;
  try {
    const res = await api.patchPreferences(toSync, "web");
    if (typeof res.version === "number" && res.version > state.prefVersion) {
      state.prefVersion = res.version;
      saveLocalPrefsState();
    }
  } catch { /* keep local choice even when offline */ }
}

function applyIncomingPrefItems(items, allowedGroupsSet) {
  let touched = false;
  const touchedGroups = new Set();
  for (const item of items || []) {
    if (!item || !allowedGroupsSet.has(item.group)) continue;
    if (!state.localPrefs[item.group]) state.localPrefs[item.group] = {};
    if (item.value === null) {
      if (item.key in state.localPrefs[item.group]) {
        delete state.localPrefs[item.group][item.key];
        touched = true;
        touchedGroups.add(item.group);
      }
    } else if (state.localPrefs[item.group][item.key] !== item.value) {
      state.localPrefs[item.group][item.key] = item.value;
      touched = true;
      touchedGroups.add(item.group);
    }
  }
  if (touched) {
    applySyncedKnownPrefs(Array.from(touchedGroups));
    saveLocalPrefsState();
  }
  return touched;
}

async function loadCalendarsList(refresh = false) {
  try {
    const res = await api.getCalendars(refresh);
    const incoming = res.calendars || [];
    const icloudErr = res.errors?.icloud || null;
    state.icloudCalendarError = icloudErr;
    const incomingIcloud = incoming.filter((c) => c.account === "icloud");
    if (icloudErr && !incomingIcloud.length) {
      const prevIcloud = (state.calendars || []).filter((c) => c.account === "icloud");
      state.calendars = [...incoming.filter((c) => c.account !== "icloud"), ...prevIcloud];
    } else {
      state.calendars = incoming;
    }
    renderVisibilityPickers();
  } catch { /* non-fatal */ }
}

async function syncInitialPreferences() {
  const enabled = PREF_GROUPS.filter((g) => state.prefSync[g]);
  if (!enabled.length) return;
  try {
    const res = await api.getPreferences({ groups: enabled });
    applyIncomingPrefItems(res.items, new Set(enabled));
    if (typeof res.version === "number" && res.version > state.prefVersion) {
      state.prefVersion = res.version;
    }
    saveLocalPrefsState();
    renderAll();
  } catch { /* keep local choices offline */ }
}

async function togglePrefSyncGroup(group, enabled) {
  state.prefSync[group] = Boolean(enabled);
  saveLocalPrefsState();
  if (!enabled) return;
  try {
    const res = await api.getPreferences({ groups: [group] });
    const serverKeys = new Set();
    for (const item of res.items || []) {
      if (item.group === group) serverKeys.add(item.key);
    }
    applyIncomingPrefItems(res.items, new Set([group]));
    if (typeof res.version === "number" && res.version > state.prefVersion) {
      state.prefVersion = res.version;
    }
    const localObj = state.localPrefs[group] || {};
    const nowIso = new Date().toISOString();
    const toUpload = Object.entries(localObj)
      .filter(([k, v]) => !serverKeys.has(k) && v !== undefined && v !== null)
      .map(([k, v]) => ({ group, key: k, value: v, updatedAt: nowIso }));
    if (toUpload.length) {
      const patched = await api.patchPreferences(toUpload, "web");
      if (typeof patched.version === "number" && patched.version > state.prefVersion) {
        state.prefVersion = patched.version;
      }
    }
    saveLocalPrefsState();
    renderAll();
    toast(`Sync enabled for ${PREF_GROUP_LABELS[group] || group}`);
  } catch (err) {
    toast(err.message, { type: "error" });
  }
}

function renderVisibilityPickers() {
  const renderAccountCals = (container, acct) => {
    if (!container) return;
    const list = (state.calendars || []).filter((c) => c.account === acct);
    if (!list.length) {
      container.innerHTML = "";
      return;
    }
    const expanded = Boolean(state.pickerExpanded[acct]);
    const visibleList = list.filter((c) => isCalendarVisible(acct, c.id, c.name));
    const shown = expanded ? list : visibleList;
    const hiddenCount = list.length - visibleList.length;
    const fallbackSwatch = acct === "work" ? "var(--work)" : acct === "icloud" ? "var(--icloud)" : "var(--personal)";
    const fallbackHex = acct === "work" ? "#b85346" : acct === "icloud" ? "#5d6ba8" : "#4e7a5b";
    const expandLabel = expanded
      ? "Show fewer"
      : shown.length === 0 && acct === "icloud"
        ? `Show calendars (${list.length})`
        : `Show all (${list.length})`;
    container.innerHTML =
      shown.map((c) => {
        const checked = isCalendarVisible(acct, c.id, c.name);
        const key = calPrefKey(acct, c.id, c.name);
        const customHex = state.localPrefs.calendarColors?.[key] || null;
        const origHex = c.color || null;
        const displayColor = customHex || origHex || fallbackSwatch;
        const inputHex = customHex || origHex || fallbackHex;
        const isOpen = state.openColorPicker === key;
        const cbId = `cal-vis-${acct}-${key.replace(/[^a-zA-Z0-9_-]/g, "_")}`;
        return `
          <div class="sub-cal-item">
            <div class="sub-cal-row" title="${esc(c.name)}">
              <input id="${esc(cbId)}" type="checkbox" data-cal-vis="${esc(acct)}" data-cal-key="${esc(key)}" ${checked ? "checked" : ""}>
              <button type="button" class="cal-color-swatch" data-cal-swatch="${esc(key)}" style="background:${esc(displayColor)}" title="Change color for ${esc(c.name)}" aria-label="Change color for ${esc(c.name)}"></button>
              <label for="${esc(cbId)}" class="sub-cal-label" data-cal-label="${esc(key)}">${esc(c.name)}</label>
            </div>
            ${isOpen ? `
            <div class="cal-color-editor">
              <div class="cal-color-editor-top">
                <input type="color" class="cal-color-input" data-cal-color-input="${esc(key)}" value="${esc(inputHex)}" aria-label="Pick custom color for ${esc(c.name)}">
                <button type="button" class="cal-color-reset" data-cal-color-reset="${esc(key)}" ${customHex ? "" : "disabled"}>Use original color</button>
              </div>
              <div class="cal-color-presets">
                ${COLOR_PRESETS.map((hex) => `<button type="button" class="cal-preset-dot" data-cal-preset="${esc(key)}" data-hex="${hex}" style="background:${hex}" title="${hex}" aria-label="Set color ${hex}"></button>`).join("")}
              </div>
            </div>` : ""}
          </div>`;
      }).join("") +
      (hiddenCount > 0 || expanded
        ? `<button type="button" class="sub-expand-btn" data-expand-group="${acct}">${expandLabel}</button>`
        : "");
    container.querySelectorAll("[data-cal-vis]").forEach((cb) => {
      cb.addEventListener("change", () => {
        const key = cb.getAttribute("data-cal-key");
        setLocalPref("calendars", key, cb.checked);
        renderAll();
      });
    });
    container.querySelectorAll("[data-cal-swatch]").forEach((btn) => {
      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        const k = btn.getAttribute("data-cal-swatch");
        state.openColorPicker = state.openColorPicker === k ? null : k;
        renderVisibilityPickers();
      });
    });
    container.querySelectorAll("[data-cal-color-input]").forEach((inp) => {
      inp.addEventListener("change", () => {
        const key = inp.getAttribute("data-cal-color-input");
        setLocalPref("calendarColors", key, inp.value.toLowerCase());
        renderAll();
      });
    });
    container.querySelectorAll("[data-cal-preset]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const key = btn.getAttribute("data-cal-preset");
        const hex = btn.getAttribute("data-hex");
        setLocalPref("calendarColors", key, hex);
        renderAll();
      });
    });
    container.querySelectorAll("[data-cal-color-reset]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const key = btn.getAttribute("data-cal-color-reset");
        setLocalPref("calendarColors", key, null);
        renderAll();
      });
    });
    container.querySelector("[data-expand-group]")?.addEventListener("click", () => {
      state.pickerExpanded[acct] = !state.pickerExpanded[acct];
      renderVisibilityPickers();
    });
  };

  renderAccountCals(el.calPickerWork, "work");
  renderAccountCals(el.calPickerPersonal, "personal");
  renderAccountCals(el.calPickerIcloud, "icloud");

  if (el.sbIcloudSub) {
    const icCals = (state.calendars || []).filter((c) => c.account === "icloud");
    const icErr = state.data?.calendar?.errors?.icloud || state.icloudCalendarError;
    if (icErr) {
      el.sbIcloudSub.textContent = state.lastIcloudEvents.length ? "Cached · EventKit error" : "Offline";
    } else if (icCals.length) {
      const shownCount = icCals.filter((c) => isCalendarVisible("icloud", c.id, c.name)).length;
      el.sbIcloudSub.textContent = `${shownCount}/${icCals.length} shown`;
    } else {
      el.sbIcloudSub.textContent = "EventKit";
    }
  }

  const renderTaskPicker = (container, groupKey, items) => {
    if (!container) return;
    if (!items.length) {
      container.innerHTML = "";
      return;
    }
    const expanded = Boolean(state.pickerExpanded[groupKey]);
    const hiddenItems = items.filter((it) => !isTaskListVisible(groupKey, it.id));
    const shownCount = items.length - hiddenItems.length;
    const expandLabel = expanded
      ? "Hide lists"
      : `${shownCount}/${items.length} lists shown${hiddenItems.length ? ` · ${hiddenItems.length} hidden` : ""}`;
    container.innerHTML =
      (expanded
        ? items.map((it) => {
            const checked = isTaskListVisible(groupKey, it.id);
            return `
              <label class="sub-cal-row" title="${esc(it.label)}">
                <input type="checkbox" data-tl-kind="${esc(groupKey)}" data-tl-id="${esc(it.id)}" ${checked ? "checked" : ""}>
                <span>${esc(it.label)}</span>
              </label>`;
          }).join("")
        : "") +
      `<button type="button" class="sub-expand-btn" data-expand-tl="${groupKey}">${expandLabel}</button>`;
    container.querySelectorAll("[data-tl-kind]").forEach((cb) => {
      cb.addEventListener("change", () => {
        const k = cb.getAttribute("data-tl-kind");
        const tid = cb.getAttribute("data-tl-id");
        setLocalPref("taskLists", `${k}/${tid}`, cb.checked);
        renderAll();
      });
    });
    container.querySelector("[data-expand-tl]")?.addEventListener("click", () => {
      state.pickerExpanded[groupKey] = !state.pickerExpanded[groupKey];
      renderVisibilityPickers();
    });
  };

  const renderTrelloBoardPicker = (container, boards) => {
    if (!container) return;
    const activeBoards = (boards || []).filter((b) => Array.isArray(b.lists) && b.lists.length);
    const allLists = activeBoards.flatMap((b) => b.lists.map((l) => ({ ...l, boardName: b.name })));
    if (!allLists.length) {
      container.innerHTML = "";
      return;
    }
    const expanded = Boolean(state.pickerExpanded.trello);
    const hiddenCount = allLists.filter((l) => !isTaskListVisible("trello", l.id)).length;
    const shownCount = allLists.length - hiddenCount;
    const expandLabel = expanded
      ? "Hide boards & lists"
      : `${shownCount}/${allLists.length} lists shown${hiddenCount ? ` · ${hiddenCount} hidden` : ""}`;
    const groupsHtml = expanded
      ? activeBoards.map((b, bIdx) => {
          const allShown = b.lists.every((l) => isTaskListVisible("trello", l.id));
          return `
            <div class="sub-board-group">
              <div class="sub-board-head">
                <span class="sub-board-name" title="${esc(b.name)}">${esc(b.name)}</span>
                <button type="button" class="sub-board-toggle" data-board-toggle="${bIdx}">${allShown ? "None" : "All"}</button>
              </div>
              ${b.lists.map((l) => {
                const checked = isTaskListVisible("trello", l.id);
                return `
                  <label class="sub-cal-row" title="${esc(`${b.name} / ${l.name}`)}">
                    <input type="checkbox" data-tl-kind="trello" data-tl-id="${esc(l.id)}" ${checked ? "checked" : ""}>
                    <span>${esc(l.name)}</span>
                  </label>`;
              }).join("")}
            </div>`;
        }).join("")
      : "";
    container.innerHTML =
      groupsHtml +
      `<button type="button" class="sub-expand-btn" data-expand-tl="trello">${expandLabel}</button>`;
    container.querySelectorAll("[data-tl-kind]").forEach((cb) => {
      cb.addEventListener("change", () => {
        setLocalPref("taskLists", `trello/${cb.getAttribute("data-tl-id")}`, cb.checked);
        renderAll();
      });
    });
    container.querySelectorAll("[data-board-toggle]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const b = activeBoards[Number(btn.getAttribute("data-board-toggle"))];
        if (!b) return;
        const nextVal = !b.lists.every((l) => isTaskListVisible("trello", l.id));
        setLocalPrefsBatch(b.lists.map((l) => ({ group: "taskLists", key: `trello/${l.id}`, value: nextVal })));
        renderAll();
      });
    });
    container.querySelector("[data-expand-tl]")?.addEventListener("click", () => {
      state.pickerExpanded.trello = !state.pickerExpanded.trello;
      renderVisibilityPickers();
    });
  };

  const remLists = (state.data?.reminders?.lists || [])
    .filter((l) => l.title)
    .map((l) => ({ id: l.title, label: l.title }));
  renderTaskPicker(el.taskListPickerRem, "reminders", remLists);
  renderTrelloBoardPicker(el.taskListPickerTrello, state.data?.trello?.boards || []);
}

function updateFilterToggleState() {
  const active = Boolean((state.railSearch || "").trim() || state.railScope !== "all" || state.showDone || state.undatedOnly);
  el.railFilterToggleBtn?.classList.toggle("has-filters", active);
}

function renderSidebarSync(status) {
  const g = status?.google?.accounts || {};
  const work = g.work || {};
  const per = g.personal || {};
  const sk = status?.skykeep || status?.eventkit || {};
  const tr = status?.trello || {};
  const ob = status?.obsidian || {};
  const items = [
    ["Work", Boolean(work.connected)],
    ["Per", Boolean(per.connected)],
    ["Rem", Boolean(sk.connected)],
    ["Trello", Boolean(tr.configured)],
    ["Vault", Boolean(ob.connected)],
  ];
  const liveCount = items.filter(([, ok]) => ok).length;
  const allLive = liveCount === items.length;
  if (el.sidebarSyncSummary) {
    const timePart = state.lastSyncedAt
      ? ` · Synced ${state.lastSyncedAt.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" })}`
      : "";
    el.sidebarSyncSummary.textContent = `${liveCount} / ${items.length} live${timePart}`;
  }
  for (const dot of [el.sidebarSyncDot, el.railConnDot]) {
    if (!dot) continue;
    dot.classList.toggle("live", allLive);
    dot.classList.toggle("warn", !allLive);
  }
  el.sidebarSyncRows.innerHTML = items
    .map(([label, ok]) => `<span class="sync-mini-chip ${ok ? "live" : "warn"}" title="${esc(label)}: ${ok ? "connected" : "needs attention"}">${esc(label)}</span>`)
    .join("");
}

function renderTopControls() {
  el.workspace.classList.toggle("no-left", !state.leftOpen);
  el.workspace.classList.toggle("no-right", !state.rightOpen);
  el.workspace.classList.toggle("agent-open", state.agentOpen);
  const mobileAgentActive = window.matchMedia("(max-width: 780px)").matches && el.agentSidebar?.classList.contains("active-mobile");
  if (el.agentSidebar) el.agentSidebar.hidden = !(state.agentOpen || mobileAgentActive);
  el.openAgentBtn?.classList.toggle("active", state.agentOpen);
  el.openAgentBtn?.setAttribute("aria-expanded", String(state.agentOpen));
  document.getElementById("railCalBtn")?.setAttribute("aria-expanded", String(state.leftOpen));
  document.getElementById("toggleLeftBtn")?.setAttribute("aria-expanded", String(state.leftOpen));
  document.getElementById("toggleRightBtn")?.setAttribute("aria-expanded", String(state.rightOpen));
  el.rangeHeading.textContent = formatRangeHeading(state.anchorDate, state.dayCount);
  el.weekPill.textContent = `W${isoWeekNumber(state.anchorDate)}`;

  document.querySelectorAll("[data-day-count]").forEach((btn) => {
    const on = Number(btn.getAttribute("data-day-count")) === state.dayCount;
    btn.classList.toggle("active", on);
    btn.setAttribute("aria-pressed", String(on));
  });

  document.querySelectorAll("[data-source-toggle]").forEach((btn) => {
    const key = btn.getAttribute("data-source-toggle");
    const on = Boolean(state.visibleSources[key]);
    btn.classList.toggle("active", on);
    btn.setAttribute("aria-pressed", String(on));
  });
  syncLampFocusButton();
}

function isRangeLoaded(startMs, endMs) {
  if (!state.loadedWindows.length) return false;
  const sorted = [...state.loadedWindows].sort((a, b) => a.startMs - b.startMs);
  const merged = [{ startMs: sorted[0].startMs, endMs: sorted[0].endMs }];
  for (let i = 1; i < sorted.length; i += 1) {
    const cur = sorted[i];
    const last = merged[merged.length - 1];
    if (cur.startMs <= last.endMs) {
      last.endMs = Math.max(last.endMs, cur.endMs);
    } else {
      merged.push({ startMs: cur.startMs, endMs: cur.endMs });
    }
  }
  return merged.some((w) => w.startMs <= startMs && w.endMs >= endMs);
}

function setCalendarLoading(busy) {
  state.calendarBusy = busy;
  if (el.calLoadingBar) el.calLoadingBar.hidden = !busy;
  el.refreshBtn.classList.toggle("spinning", busy);
  if (state.lastCapacityLabel) {
    el.capacityPill.textContent = busy ? `${state.lastCapacityLabel} · Syncing…` : state.lastCapacityLabel;
  }
}

function jumpToDate(dt) {
  closeMobileDrawers();
  navigateCalendar(dt);
}

function renderMeetingJoinBar() {
  if (!el.meetingJoinBar) return;
  if (!state.data) {
    el.meetingJoinBar.hidden = true;
    return;
  }
  const now = new Date();
  const nowMs = now.getTime();
  const leadMs = 15 * 60 * 1000;
  const todayKey = localDayKey(now);
  const candidates = collapseDuplicateEvents(visibleEvents())
    .filter((ev) => {
      if (!ev || ev.allDay || ev._isHiddenPreview || ev.eventType === "outOfOffice" || ev.myResponse === "declined") return false;
      const s = parseDate(ev.start);
      const e = parseDate(ev.end) || (s ? new Date(s.getTime() + 3600000) : null);
      if (!s || !e) return false;
      if (localDayKey(s) !== todayKey || e.getTime() <= nowMs) return false;
      if (s.getTime() - nowMs > leadMs) return false;
      return Boolean(getMeetingInfo(ev));
    })
    .sort((a, b) => (parseDate(a.start)?.getTime() || 0) - (parseDate(b.start)?.getTime() || 0));

  const next = candidates[0];
  if (!next) {
    el.meetingJoinBar.hidden = true;
    el.meetingJoinBar.innerHTML = "";
    return;
  }
  const info = getMeetingInfo(next);
  const s = parseDate(next.start);
  const e = parseDate(next.end) || new Date(s.getTime() + 3600000);
  const isLive = s.getTime() <= nowMs;
  const mins = Math.max(1, Math.ceil((s.getTime() - nowMs) / 60000));
  const endFmt = e.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
  const statusText = isLive ? `Now · until ${endFmt}` : `Starts in ${mins} min`;
  const videoSvg = `<svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polygon points="23 7 16 12 23 17 23 7"/><rect x="1" y="5" width="15" height="14" rx="2"/></svg>`;

  el.meetingJoinBar.hidden = false;
  el.meetingJoinBar.innerHTML = `
    <div class="meeting-join-meta">
      <span class="meeting-join-dot${isLive ? " is-live" : ""}" aria-hidden="true"></span>
      <button type="button" class="meeting-join-title-btn" id="mjOpenEventBtn" title="Open event details">${esc(next.summary || "Untitled meeting")}</button>
      <span class="meeting-join-status tnum">${esc(statusText)}</span>
    </div>
    <div class="meeting-join-actions">
      <button type="button" class="pane-action" id="mjCopyLinkBtn" title="Copy meeting link">Copy link</button>
      <a class="btn-primary meeting-join-cta" href="${esc(info.url)}" target="_blank" rel="noopener noreferrer">${videoSvg}<span>${esc(info.shortLabel)}</span></a>
    </div>
  `;
  el.meetingJoinBar.querySelector("#mjOpenEventBtn")?.addEventListener("click", () => openEventEditor(next));
  el.meetingJoinBar.querySelector("#mjCopyLinkBtn")?.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(info.url);
      toast("Meeting link copied");
    } catch {
      toast("Could not copy meeting link", { type: "error" });
    }
  });
}

function renderAll({ skipTasksRail = false } = {}) {
  renderTopControls();
  if (!state.data) {
    renderMeetingJoinBar();
    return;
  }

  renderSidebarSync(state.data.status);
  renderVisibilityPickers();
  renderHiddenEventsSection();
  const rems = (state.data.reminders?.items || []).filter((r) => isTaskListVisible("reminders", r.listTitle || ""));
  const cards = (state.data.trello?.cards || []).filter((c) => isTaskListVisible("trello", c.listId || ""));
  const openRems = rems.filter((r) => !r.completed).length;
  const datedCards = cards.filter((c) => c.due && !c.dueComplete).length;
  el.sbRemCount.textContent = state.data.reminders?.error ? "Offline" : `${openRems} open`;
  el.sbTrelloCount.textContent = state.data.trello?.error ? "Offline" : `${datedCards} dated`;

  const evs = collapseDuplicateEvents(visibleEvents());
  const activeEvs = evs.filter((ev) => !ev._isHiddenPreview);
  const cap = computeRangeCapacity(activeEvs, state.anchorDate, state.dayCount);
  state.lastCapacityLabel = `${cap.bookedLabel} booked · ${cap.count} event${cap.count === 1 ? "" : "s"}`;
  el.capacityPill.textContent = state.calendarBusy ? `${state.lastCapacityLabel} · Syncing…` : state.lastCapacityLabel;

  renderMiniCalendarOnly(activeEvs, rems, cards);

  // Optional fallback / error bar above calendar
  const sources = Object.values(state.data.calendar?.sources || {});
  const calErrors = state.data.calendar?.errors || {};
  const nonIcloudErrors = Object.entries(calErrors).filter(([k]) => k !== "icloud");
  const icloudErr = calErrors.icloud || state.icloudCalendarError || null;
  if (nonIcloudErrors.length) {
    const msg = nonIcloudErrors.map(([k, v]) => `${k === "work" ? "Work" : k === "personal" ? "Personal" : k}: ${humanizeError(v)}`).join(" · ");
    el.calendarNoticeBar.hidden = false;
    el.calendarNoticeBar.innerHTML = `<span>Calendar sync issue: ${esc(msg)}${icloudErr ? ` · iCloud: ${esc(humanizeError(icloudErr))}` : ""}</span><div class="notice-actions"><button type="button" class="pane-action" id="calNoticeRetry">Retry</button><button type="button" class="pane-action" id="calNoticeConn">Settings</button></div>`;
    el.calendarNoticeBar.querySelector("#calNoticeRetry")?.addEventListener("click", () => forceRefresh({ showFeedback: true }));
    el.calendarNoticeBar.querySelector("#calNoticeConn")?.addEventListener("click", () => handleOpenConnections());
  } else if (state.data.errors?.calendar && !icloudErr) {
    el.calendarNoticeBar.hidden = false;
    el.calendarNoticeBar.innerHTML = `<span>Calendar sync issue: ${esc(humanizeError(state.data.errors.calendar))}</span><div class="notice-actions"><button type="button" class="pane-action" id="calNoticeRetry">Retry</button><button type="button" class="pane-action" id="calNoticeConn">Settings</button></div>`;
    el.calendarNoticeBar.querySelector("#calNoticeRetry")?.addEventListener("click", () => forceRefresh({ showFeedback: true }));
    el.calendarNoticeBar.querySelector("#calNoticeConn")?.addEventListener("click", () => handleOpenConnections());
  } else if (icloudErr) {
    el.calendarNoticeBar.hidden = false;
    el.calendarNoticeBar.innerHTML = `<span>iCloud calendars: ${esc(humanizeError(icloudErr))}</span><div class="notice-actions"><button type="button" class="pane-action" id="calNoticeRetry">Retry</button><button type="button" class="pane-action" id="calNoticeConn">Settings</button></div>`;
    el.calendarNoticeBar.querySelector("#calNoticeRetry")?.addEventListener("click", () => forceRefresh({ showFeedback: true }));
    el.calendarNoticeBar.querySelector("#calNoticeConn")?.addEventListener("click", () => handleOpenConnections());
  } else if (sources.includes("disconnected")) {
    el.calendarNoticeBar.hidden = false;
    el.calendarNoticeBar.innerHTML = `<span>Showing read-only events. Connect Google Calendar in Settings to edit or drag events.</span><button type="button" class="pane-action" id="calNoticeConn">Settings</button>`;
    el.calendarNoticeBar.querySelector("#calNoticeConn")?.addEventListener("click", () => handleOpenConnections());
  } else if (state.lampFocus) {
    const now = new Date();
    const end = new Date(now.getTime() + 180 * 60000);
    const fmt = (d) => d.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
    el.calendarNoticeBar.hidden = false;
    el.calendarNoticeBar.innerHTML = `<span><strong>Lamp Focus</strong> · Next 3 hours (<span class="tnum">${esc(fmt(now))} – ${esc(fmt(end))}</span>)</span><button type="button" class="pane-action" id="calNoticeClearLamp">Turn off (L)</button>`;
    el.calendarNoticeBar.querySelector("#calNoticeClearLamp")?.addEventListener("click", () => toggleLampFocus(false));
  } else if (state.contextMode !== "all") {
    const modeNames = { work: "Work", focus: "Focus", home: "Personal" };
    el.calendarNoticeBar.hidden = false;
    el.calendarNoticeBar.innerHTML = `<span>Highlighting <strong>${esc(modeNames[state.contextMode] || state.contextMode)}</strong> mode events and filtering tasks.</span><button type="button" class="pane-action" id="calNoticeClearMode">Show all</button>`;
    el.calendarNoticeBar.querySelector("#calNoticeClearMode")?.addEventListener("click", () => setContextMode("all"));
  } else {
    el.calendarNoticeBar.hidden = true;
  }

  renderMeetingJoinBar();

  renderCalendarGrid(el.calendarMount, {
    anchorDate: state.anchorDate,
    dayCount: state.dayCount,
    events: evs,
    reminders: rems,
    trelloCards: cards,
    timeblocks: state.data?.timeblocks || [],
    visibleSources: state.visibleSources,
    showDone: state.showDone,
    firstHour: state.firstHour,
    lastHour: state.lastHour,
    openHour: state.openHour,
    hourHeight: state.hourHeight,
    defaultMinutes: state.defaultMinutes,
    iconPrefs: state.localPrefs.icons || {},
    contextMode: state.contextMode,
    lampFocus: state.lampFocus,
    getEventColor,
    onSelectEvent: (ev) => openEventEditor(ev),
    onMoveResizeEvent: handleMoveResizeEvent,
    onDragCreate: (startDt, endDt) => openEventEditor(null, { initialStart: startDt.toISOString(), initialEnd: endDt.toISOString() }),
    onSelectReminder: (rem) => openReminderEditor(rem),
    onToggleReminder: handleToggleReminder,
    onSelectCard: (card) => openCardEditor(card),
    onToggleCardDone: handleToggleCardDone,
    onDropExternalItem: handleDropExternalItem,
    onEdgeShift: handleEdgeShift,
    onContextMenuEvent: handleContextMenuEvent,
    onContextMenuEmpty: handleContextMenuEmpty,
    onContextMenuReminder: handleContextMenuReminder,
    onContextMenuCard: handleContextMenuCard,
  });

  if (!skipTasksRail && !getExternalDrag()) {
    renderTasksRailOnly();
  }
}

function renderMiniCalendarOnly(activeEvs = null, rems = null, cards = null) {
  if (!state.data) return;
  const r = rems || (state.data.reminders?.items || []).filter((x) => isTaskListVisible("reminders", x.listTitle || ""));
  const c = cards || (state.data.trello?.cards || []).filter((x) => isTaskListVisible("trello", x.listId || ""));
  const e = activeEvs || collapseDuplicateEvents(visibleEvents()).filter((ev) => !ev._isHiddenPreview);
  renderMiniCalendar(el.miniCalMount, {
    viewMonth: state.miniCalMonth,
    anchorDate: state.anchorDate,
    dayCount: state.dayCount,
    events: e,
    reminders: r,
    trelloCards: c,
    onPrevMonth: () => {
      state.miniCalMonth = new Date(state.miniCalMonth.getFullYear(), state.miniCalMonth.getMonth() - 1, 1);
      renderMiniCalendarOnly();
    },
    onNextMonth: () => {
      state.miniCalMonth = new Date(state.miniCalMonth.getFullYear(), state.miniCalMonth.getMonth() + 1, 1);
      renderMiniCalendarOnly();
    },
    onSelectDate: jumpToDate,
    onDropExternalItem: handleDropExternalItem,
  });
}

function renderTasksRailOnly() {
  if (!state.data || getExternalDrag()) return;
  renderTasksRail(el.railBody, el.railSummary, el.railScopeSelect, {
    remindersData: state.data.reminders || {},
    trelloData: state.data.trello || {},
    sourceFilter: state.railSource,
    searchQuery: state.railSearch,
    scopeValue: state.railScope,
    showDone: state.showDone,
    undatedOnly: state.undatedOnly,
    undatedOpen: state.undatedOpen,
    undatedLimit: state.undatedLimit,
    anchorDate: state.anchorDate,
    dayCount: state.dayCount,
    isTaskListVisible,
    iconPrefs: state.localPrefs.icons || {},
    contextMode: state.contextMode,
    lampFocus: state.lampFocus,
    onJumpToDate: jumpToDate,
    onToggleUndated: () => {
      state.undatedOpen = !state.undatedOpen;
      renderTasksRailOnly();
    },
    onShowMoreUndated: () => {
      state.undatedLimit += 60;
      renderTasksRailOnly();
    },
    onToggleReminder: handleToggleReminder,
    onSelectReminder: openReminderEditor,
    onToggleCardDone: handleToggleCardDone,
    onSelectCard: openCardEditor,
    onOpenConnections: () => handleOpenConnections(),
    onClearContextMode: () => setContextMode("all"),
    onContextMenuReminder: handleContextMenuReminder,
    onContextMenuCard: handleContextMenuCard,
  });
}

async function promoteTextToReminder(text, note) {
  try {
    await api.createReminder({ title: text, listId: resolveDefaultReminderListId(), due: null });
    toast(`Reminder added from "${note?.title || "note"}"`);
    await loadData();
  } catch (err) {
    toast(err.message, { type: "error" });
  }
}

async function promoteTextToCard(text, note) {
  const boards = state.data?.trello?.boards || [];
  const listId = boards[0]?.lists?.[0]?.id;
  if (!listId) {
    toast("No Trello list available — configure Trello first.", { type: "error" });
    return;
  }
  try {
    await api.createCard({ name: text, listId, desc: note ? `From Obsidian: ${note.relPath}` : "" });
    toast(`Trello card added from "${note?.title || "note"}"`);
    await loadData();
  } catch (err) {
    toast(err.message, { type: "error" });
  }
}

function handleOpenVault({ initialQuery = "", pinTarget = null, onBack = null } = {}) {
  showDrawer();
  openVaultDrawer({
    titleEl: el.drawerTitle,
    bodyEl: el.drawerBody,
    initialQuery,
    pinTarget,
    events: state.data?.calendar?.events || [],
    vaultUsageSync: state.vaultUsageSync,
    onBack,
    onPromoteReminder: promoteTextToReminder,
    onPromoteCard: promoteTextToCard,
    onPinned: (note) => {
      toast(`Pinned "${note.title}"`);
      if (onBack) onBack();
    },
  });
}

function handleOpenObsidianNote(relPath, pinTarget = null, onBack = null) {
  showDrawer();
  openNoteReader({
    titleEl: el.drawerTitle,
    bodyEl: el.drawerBody,
    relPath,
    pinTarget,
    vaultUsageSync: state.vaultUsageSync,
    backLabel: onBack ? "Back" : "Vault",
    onBack: onBack || (() => handleOpenVault()),
    onPromoteReminder: promoteTextToReminder,
    onPromoteCard: promoteTextToCard,
    onPinned: (note) => toast(`Pinned "${note.title}"`),
  });
}

function renderHiddenEventsSection() {
  const container = el.hiddenEventsSection;
  if (!container) return;
  const map = state.localPrefs.hiddenEvents || {};
  const entries = Object.entries(map).filter(([, val]) => isPrefHiddenValue(val));
  if (!entries.length) {
    container.hidden = true;
    container.innerHTML = "";
    state.showHiddenEvents = false;
    state.hiddenEventsExpanded = false;
    return;
  }
  container.hidden = false;
  entries.sort((a, b) => String(a[1] === true ? a[0] : a[1]).localeCompare(String(b[1] === true ? b[0] : b[1])));
  const listHtml = state.hiddenEventsExpanded
    ? `<div class="hidden-events-list">
        ${entries.map(([key, val]) => {
          const fallback = key.split("/", 3)[2] || key;
          const label = typeof val === "string" && val.trim() ? val : fallback;
          return `<div class="hidden-ev-row">
            <span class="hidden-ev-label" title="${esc(label)}">${esc(label)}</span>
            <button type="button" class="hidden-ev-unhide" data-unhide-key="${esc(key)}">Unhide</button>
          </div>`;
        }).join("")}
        ${entries.length > 1 ? `<button type="button" class="sub-expand-btn" id="unhideAllEventsBtn">Unhide all (${entries.length})</button>` : ""}
      </div>`
    : "";
  container.innerHTML = `
    <div class="hidden-events-head">
      <button type="button" class="hidden-events-toggle" id="hiddenEventsToggleBtn" aria-expanded="${state.hiddenEventsExpanded}">
        <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M17.94 17.94A10.07 10.07 0 0 1 12 20c-7 0-11-8-11-8a18.45 18.45 0 0 1 5.06-5.94"/><path d="M9.9 4.24A9.12 9.12 0 0 1 12 4c7 0 11 8 11 8a18.5 18.5 0 0 1-2.16 3.19"/><line x1="1" y1="1" x2="23" y2="23"/></svg>
        <span>Hidden (<span class="tnum">${entries.length}</span>)</span>
      </button>
      <button type="button" class="hidden-preview-btn ${state.showHiddenEvents ? "active" : ""}" id="hiddenPreviewToggleBtn" aria-pressed="${state.showHiddenEvents}">${state.showHiddenEvents ? "Showing" : "Show"}</button>
    </div>
    ${listHtml}
  `;
  container.querySelector("#hiddenEventsToggleBtn")?.addEventListener("click", () => {
    state.hiddenEventsExpanded = !state.hiddenEventsExpanded;
    renderHiddenEventsSection();
  });
  container.querySelector("#hiddenPreviewToggleBtn")?.addEventListener("click", () => {
    state.showHiddenEvents = !state.showHiddenEvents;
    renderAll();
  });
  container.querySelectorAll("[data-unhide-key]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const k = btn.getAttribute("data-unhide-key");
      setLocalPref("hiddenEvents", k, null);
      renderAll();
      toast("Event restored");
    });
  });
  container.querySelector("#unhideAllEventsBtn")?.addEventListener("click", () => {
    setLocalPrefsBatch(entries.map(([key]) => ({ group: "hiddenEvents", key, value: null })));
    renderAll();
    toast(`Restored ${entries.length} event${entries.length === 1 ? "" : "s"}`);
  });
}

function getWritableGoogleCalendars() {
  const cals = (state.calendars || []).filter(
    (c) => (c.account === "work" || c.account === "personal") && !c.readOnly
  );
  if (cals.length) return cals;
  return [
    { id: "primary", account: "work", name: "Work", color: null },
    { id: "primary", account: "personal", name: "Personal", color: null },
  ];
}

function fmtLocalDay(dt) {
  const pad = (n) => String(n).padStart(2, "0");
  return `${dt.getFullYear()}-${pad(dt.getMonth() + 1)}-${pad(dt.getDate())}`;
}

function shiftLocalDateStr(dateStr, deltaDays) {
  const dt = parseDate(String(dateStr || "").slice(0, 10));
  if (!dt) return String(dateStr || "").slice(0, 10);
  return fmtLocalDay(new Date(dt.getFullYear(), dt.getMonth(), dt.getDate() + deltaDays, 0, 0, 0));
}

function shiftIsoDateTime(isoStr, deltaDays) {
  const dt = parseDate(isoStr);
  if (!dt) return isoStr;
  return new Date(
    dt.getFullYear(),
    dt.getMonth(),
    dt.getDate() + deltaDays,
    dt.getHours(),
    dt.getMinutes(),
    dt.getSeconds(),
    dt.getMilliseconds()
  ).toISOString();
}

function buildCopyEventPayload(ev, { targetAccount, targetCalendarId, shiftDays = 0 }) {
  const calId = targetCalendarId || "primary";
  const allDay = Boolean(ev.allDay);
  const canKeepOoo = ev.eventType === "outOfOffice" && targetAccount === "work" && calId === "primary";
  const payload = {
    account: targetAccount,
    calendarId: calId,
    summary: ev.summary || "Untitled",
    location: ev.location || "",
    description: ev.description || "",
    allDay,
    eventType: canKeepOoo ? "outOfOffice" : "default",
  };
  if (allDay) {
    let sStr = shiftLocalDateStr(ev.start, shiftDays);
    let eStr = ev.end ? shiftLocalDateStr(ev.end, shiftDays) : shiftLocalDateStr(sStr, 1);
    if (!eStr || eStr <= sStr) eStr = shiftLocalDateStr(sStr, 1);
    payload.start = sStr;
    payload.end = eStr;
  } else {
    const sRaw = ev.start;
    const sDt = parseDate(sRaw);
    const eRaw = ev.end || (sDt ? new Date(sDt.getTime() + state.defaultMinutes * 60000).toISOString() : sRaw);
    payload.start = shiftDays ? shiftIsoDateTime(sRaw, shiftDays) : sRaw;
    payload.end = shiftDays ? shiftIsoDateTime(eRaw, shiftDays) : eRaw;
  }
  if (canKeepOoo && ev.outOfOfficeProperties) {
    payload.outOfOfficeProperties = ev.outOfOfficeProperties;
  }
  return payload;
}

async function duplicateOrCopyEvent(ev, { targetCal = null, shiftDays = 0 } = {}) {
  const isSourceWritableGoogle = (ev.account === "work" || ev.account === "personal") && !ev.readOnly;
  const targetAccount = targetCal
    ? targetCal.account
    : isSourceWritableGoogle
      ? ev.account
      : state.defaultAccount;
  const targetCalendarId = targetCal
    ? (targetCal.id || "primary")
    : isSourceWritableGoogle
      ? (ev.calendarId || "primary")
      : "primary";
  const targetName = targetCal?.name || (targetAccount === "work" ? "Work" : "Personal");
  const payload = buildCopyEventPayload(ev, { targetAccount, targetCalendarId, shiftDays });
  try {
    const created = await api.createEvent(payload);
    await loadData();
    const hiddenNote = !isCalendarVisible(targetAccount, targetCalendarId, targetName) ? " (calendar hidden)" : "";
    const msg = targetCal
      ? `Copied "${ev.summary || "Event"}" to ${targetName}${hiddenNote}`
      : shiftDays === 1
        ? `Duplicated "${ev.summary || "Event"}" to next day`
        : `Duplicated "${ev.summary || "Event"}"`;
    toast(msg, {
      undoLabel: "Undo",
      onUndo: async () => {
        try {
          await api.deleteEvent(created.account, created.calendarId || "primary", created.id);
          await loadData();
        } catch (err) {
          toast(err.message, { type: "error" });
        }
      },
    });
    return created;
  } catch (err) {
    toast(err.message, { type: "error" });
    return null;
  }
}

function handleHideEvents(targets, { series = false } = {}) {
  const list = (targets || []).filter(Boolean);
  if (!list.length) return;
  const entries = list.map((t) => ({
    group: "hiddenEvents",
    key: hiddenEventKey(t, { series }),
    value: formatHiddenEventLabel(t, { series }),
  }));
  setLocalPrefsBatch(entries);
  closeDrawer();
  renderAll();
  const firstTitle = list[0].summary || "Event";
  const msg = series
    ? `Hid series "${firstTitle}"`
    : list.length > 1
      ? `Hid "${firstTitle}" (${list.length} calendars)`
      : `Hid "${firstTitle}"`;
  toast(msg, {
    undoLabel: "Undo",
    onUndo: () => {
      setLocalPrefsBatch(entries.map((e) => ({ ...e, value: null })));
      renderAll();
    },
  });
}

function handleUnhideEvents(targets) {
  const list = (targets || []).filter(Boolean);
  if (!list.length) return;
  const keySet = new Set();
  for (const t of list) {
    keySet.add(hiddenEventKey(t));
    if (t.recurringEventId) keySet.add(hiddenEventKey(t, { series: true }));
  }
  const entries = Array.from(keySet).map((key) => ({ group: "hiddenEvents", key, value: null }));
  setLocalPrefsBatch(entries);
  closeDrawer();
  renderAll();
  toast(`Restored "${list[0].summary || "Event"}"`);
}

async function handleRsvpEvent(target, response, scope = "this") {
  try {
    const updated = await api.rsvpEvent(
      target.account,
      target.calendarId || "primary",
      target.id,
      response,
      scope
    );
    const applyUpdate = (obj) => {
      obj.myResponse = updated.myResponse ?? response;
      if (Array.isArray(updated.attendees)) obj.attendees = updated.attendees;
    };
    applyUpdate(target);
    for (const item of state.data?.calendar?.events || []) {
      if (item.account === target.account && (item.calendarId || "primary") === (target.calendarId || "primary")) {
        if (item.id === target.id || (scope === "all" && target.recurringEventId && item.recurringEventId === target.recurringEventId)) {
          applyUpdate(item);
        }
      }
    }
    renderAll();
    const label = response === "accepted" ? "Yes" : response === "tentative" ? "Maybe" : "No";
    toast(`RSVP: ${label}${scope === "all" ? " (all events)" : ""}`);
    loadData(scope === "all");
    return updated;
  } catch (err) {
    toast(err.message, { type: "error" });
    return null;
  }
}

async function handleDeleteEvent(orig, scope = "this") {
  try {
    await api.deleteEvent(orig.account, orig.calendarId || "primary", orig.id, scope);
    toast(scope === "all" ? "Series deleted" : "Event deleted");
    closeDrawer();
    await loadData(scope === "all");
  } catch (err) {
    toast(err.message, { type: "error" });
  }
}

async function handleArchiveCard(card) {
  try {
    await api.updateCard(card.id, { closed: true });
    closeDrawer();
    await loadData();
    toast(`Archived "${card.name}"`, {
      undoLabel: "Undo",
      onUndo: async () => {
        try {
          await api.updateCard(card.id, { closed: false });
          await loadData();
        } catch (err) {
          toast(err.message, { type: "error" });
        }
      },
    });
  } catch (err) {
    toast(err.message, { type: "error" });
  }
}

async function handleSetCardDueDays(card, daysFromToday) {
  const prevDue = card.due || null;
  let nextDue = null;
  if (daysFromToday !== null) {
    const base = startOfToday();
    const prevDt = parseDate(card.due);
    const hh = prevDt ? prevDt.getHours() : 17;
    const mm = prevDt ? prevDt.getMinutes() : 0;
    nextDue = new Date(base.getFullYear(), base.getMonth(), base.getDate() + daysFromToday, hh, mm, 0).toISOString();
  }
  try {
    await api.updateCard(card.id, { due: nextDue });
    await loadData();
    const label = daysFromToday === null
      ? "Cleared due date"
      : daysFromToday === 0
        ? "Due today"
        : daysFromToday === 1
          ? "Due tomorrow"
          : "Due next week";
    toast(`${label}: "${card.name}"`, {
      undoLabel: "Undo",
      onUndo: async () => {
        try {
          await api.updateCard(card.id, { due: prevDue });
          await loadData();
        } catch (err) {
          toast(err.message, { type: "error" });
        }
      },
    });
  } catch (err) {
    toast(err.message, { type: "error" });
  }
}

function handleContextMenuEvent(e, ev) {
  const members = Array.isArray(ev._groupEvents) && ev._groupEvents.length > 1 ? ev._groupEvents : [ev];
  const primary = members[0];
  const meetInfo = getMeetingInfo(ev);
  const canRsvp = Boolean(primary.myResponse) && !primary.readOnly && primary.account !== "icloud" && primary.source !== "disconnected";
  const existingKeys = new Set(members.map((m) => `${m.account}/${m.calendarId || "primary"}`));
  const copyTargets = getWritableGoogleCalendars().filter((c) => !existingKeys.has(`${c.account}/${c.id || "primary"}`));

  const items = [];
  if (meetInfo) {
    items.push({ label: meetInfo.label, onClick: () => window.open(meetInfo.url, "_blank", "noopener,noreferrer") });
    items.push({
      label: "Copy meeting link",
      onClick: async () => {
        try {
          await navigator.clipboard.writeText(meetInfo.url);
          toast("Meeting link copied");
        } catch {
          toast("Could not copy meeting link", { type: "error" });
        }
      },
    });
  }
  items.push({ label: "Open details", onClick: () => openEventEditor(ev) });
  if (primary.eventType !== "outOfOffice") {
    items.push({ label: "Prep AI notes", onClick: () => handleAiPrepEvent(primary) });
  }
  if (canRsvp) {
    items.push({
      label: "RSVP",
      children: [
        { label: "Yes", checked: primary.myResponse === "accepted", onClick: () => handleRsvpEvent(primary, "accepted", "this") },
        { label: "Maybe", checked: primary.myResponse === "tentative", onClick: () => handleRsvpEvent(primary, "tentative", "this") },
        { label: "No", checked: primary.myResponse === "declined", onClick: () => handleRsvpEvent(primary, "declined", "this") },
      ],
    });
  }

  items.push({ divider: true });
  items.push({ label: "Duplicate", onClick: () => duplicateOrCopyEvent(primary, { shiftDays: 0 }) });
  items.push({ label: "Duplicate to next day", onClick: () => duplicateOrCopyEvent(primary, { shiftDays: 1 }) });
  items.push({
    label: "Copy to calendar",
    children: copyTargets.length
      ? copyTargets.map((cal) => ({
          label: cal.name,
          swatch: cal.color || (cal.account === "work" ? "var(--work)" : "var(--personal)"),
          hint: cal.account === "work" ? "Work" : "Personal",
          onClick: () => duplicateOrCopyEvent(primary, { targetCal: cal, shiftDays: 0 }),
        }))
      : [{ label: "No other writable calendars", disabled: true }],
  });
  if (!primary.readOnly && !primary.allDay) {
    items.push({
      label: "Move to next day",
      onClick: () => {
        const s = parseDate(primary.start);
        const en = parseDate(primary.end) || (s ? new Date(s.getTime() + state.defaultMinutes * 60000) : null);
        if (!s || !en) return;
        const nextS = new Date(s.getFullYear(), s.getMonth(), s.getDate() + 1, s.getHours(), s.getMinutes(), 0);
        const nextE = new Date(en.getFullYear(), en.getMonth(), en.getDate() + 1, en.getHours(), en.getMinutes(), 0);
        handleMoveResizeEvent(primary, nextS, nextE);
      },
    });
  }

  items.push({ divider: true });
  if (isEventHidden(primary)) {
    items.push({ label: "Unhide", onClick: () => handleUnhideEvents(members) });
  } else {
    items.push({
      label: members.length > 1 ? `Hide (${members.length})` : "Hide",
      onClick: () => handleHideEvents(members, { series: false }),
    });
    if (primary.recurringEventId) {
      items.push({ label: "Hide series", onClick: () => handleHideEvents([primary], { series: true }) });
    }
  }
  if (!primary.readOnly) {
    items.push({ divider: true });
    items.push({
      label: "Delete",
      danger: true,
      onClick: async () => {
        const scope = await confirmDeleteEvent(primary);
        if (scope) handleDeleteEvent(primary, scope);
      },
    });
  }

  showContextMenu(e.clientX, e.clientY, items);
}

function handleContextMenuEmpty(e, { dayKey, startDt, allDay }) {
  const items = [];
  if (!allDay && startDt) {
    const endDt = new Date(startDt.getTime() + state.defaultMinutes * 60000);
    const labelTime = startDt.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
    items.push({
      label: `New event at ${labelTime}`,
      onClick: () => openEventEditor(null, { initialStart: startDt.toISOString(), initialEnd: endDt.toISOString(), initialAllDay: false }),
    });
  }
  items.push({
    label: "New all-day event",
    onClick: () => openEventEditor(null, { initialStart: dayKey, initialEnd: dayKey, initialAllDay: true }),
  });
  items.push({
    label: "Schedule Work Out of Office",
    onClick: () => openEventEditor(null, { initialType: "outOfOffice", initialAccount: "work", initialStart: dayKey, initialEnd: dayKey, initialAllDay: true }),
  });
  showContextMenu(e.clientX, e.clientY, items);
}

function handleContextMenuReminder(e, rem) {
  const items = [
    { label: rem.completed ? "Reopen" : "Mark complete", onClick: () => handleToggleReminder(rem) },
    { label: "Edit details", onClick: () => openReminderEditor(rem) },
    { label: "Auto-schedule chunks…", onClick: () => openReminderEditor(rem, { focusScheduler: true }) },
    {
      label: "Time-block on calendar",
      onClick: () => {
        const s = parseDate(rem.due) || new Date();
        const startDt = new Date(s.getFullYear(), s.getMonth(), s.getDate(), s.getHours() || 9, s.getMinutes() || 0, 0);
        const endDt = new Date(startDt.getTime() + state.defaultMinutes * 60000);
        openEventEditor(null, {
          initialSummary: rem.title,
          initialStart: startDt.toISOString(),
          initialEnd: endDt.toISOString(),
          initialAllDay: false,
          initialNote: "Time-blocked from Apple Reminders.",
        });
      },
    },
    { divider: true },
    { label: "Due today", onClick: () => handleSetReminderDueDays(rem, 0) },
    { label: "Due tomorrow", onClick: () => handleSetReminderDueDays(rem, 1) },
    { label: "Due next week", onClick: () => handleSetReminderDueDays(rem, 7) },
  ];
  if (rem.due) {
    items.push({ label: "Clear due date", onClick: () => handleSetReminderDueDays(rem, null) });
  }
  items.push({
    label: rem.flagged ? "Remove flag" : "Flag reminder",
    onClick: () => handleToggleReminderFlag(rem),
  });
  items.push({ divider: true });
  items.push({
    label: "Delete reminder",
    danger: true,
    onClick: async () => {
      const ok = await confirmDialog({
        title: "Delete reminder?",
        message: `Permanently delete "${rem.title || "this reminder"}"?`,
        confirmLabel: "Delete reminder",
        danger: true,
      });
      if (ok) handleDeleteReminder(rem);
    },
  });
  showContextMenu(e.clientX, e.clientY, items);
}

function handleContextMenuCard(e, card) {
  const items = [
    { label: card.dueComplete ? "Reopen" : "Mark complete", onClick: () => handleToggleCardDone(card) },
    { label: "Open details", onClick: () => openCardEditor(card) },
    { label: "Auto-schedule chunks…", onClick: () => openCardEditor(card, { focusScheduler: true }) },
    { divider: true },
    { label: "Due today", onClick: () => handleSetCardDueDays(card, 0) },
    { label: "Due tomorrow", onClick: () => handleSetCardDueDays(card, 1) },
    { label: "Due next week", onClick: () => handleSetCardDueDays(card, 7) },
  ];
  if (card.due) {
    items.push({ label: "Clear due date", onClick: () => handleSetCardDueDays(card, null) });
  }
  items.push({ divider: true });
  items.push({ label: "Archive card", danger: true, onClick: () => handleArchiveCard(card) });
  showContextMenu(e.clientX, e.clientY, items);
}

function openEventEditor(ev = null, opts = {}) {
  const evKey = ev ? `event:${ev.account}:${ev.id}` : null;
  const linkedTimeblock = evKey
    ? (state.data?.timeblocks || []).find((tb) => tb.eventKey === evKey) || null
    : null;
  const linkedCard = linkedTimeblock?.cardId
    ? (state.data?.trello?.cards || []).find((c) => c.id === linkedTimeblock.cardId) || null
    : null;
  const groupEvents = ev?._groupEvents || (ev ? [ev] : []);
  showDrawer();
  openEventDrawer({
    titleEl: el.drawerTitle,
    bodyEl: el.drawerBody,
    event: ev,
    groupEvents,
    isEventHidden,
    getEventColor,
    iconPrefs: state.localPrefs.icons || {},
    defaultMinutes: state.defaultMinutes,
    writableCalendars: getWritableGoogleCalendars(),
    hiddenTaskLists: Object.entries(state.localPrefs.taskLists || {})
      .filter(([, v]) => v === false)
      .map(([k]) => k),
    onOrganizeWindow: (payload) => api.organizeDay(payload),
    onApplyOrganizeWindow: async (payload) => {
      const res = await applyOrganizedBlocks({
        account: payload.account,
        calendarId: payload.calendarId || "primary",
        blocks: payload.blocks,
      });
      const nCreated = (res.created || []).length;
      const nUpdated = (res.updatedCards || []).length;
      const errNote = res.errors?.length ? ` (${res.errors.length} failed)` : "";
      const parts = [];
      if (nUpdated) parts.push(`Scheduled ${nUpdated} Trello task${nUpdated === 1 ? "" : "s"}`);
      if (nCreated) parts.push(`${parts.length ? "booked" : "Booked"} ${nCreated} task block${nCreated === 1 ? "" : "s"}`);
      toast(`${parts.length ? parts.join(", ") : "Nothing scheduled"}${errNote}`);
      closeDrawer();
      await loadData(true);
    },
    onDuplicate: async (target, { shiftDays = 0 } = {}) => {
      closeDrawer();
      await duplicateOrCopyEvent(target, { shiftDays });
    },
    onCopyToCalendar: async (target, targetCal) => {
      closeDrawer();
      await duplicateOrCopyEvent(target, { targetCal, shiftDays: 0 });
    },
    onSetIcon: (title, symbol) => {
      const key = normalizeIconKey(title);
      if (!key) return;
      setLocalPref("icons", key, symbol);
      renderAll();
    },
    linkedTimeblock,
    linkedCard,
    initialAccount: opts.initialAccount ?? state.defaultAccount,
    ...opts,
    onHide: handleHideEvents,
    onUnhide: handleUnhideEvents,
    onOpenLinkedCard: (card) => {
      if (card) openCardEditor(card);
    },
    onCompleteTimeblock: async (key) => {
      try {
        await api.completeTimeblock(key);
        toast("Linked Trello card marked done");
        closeDrawer();
        await loadData();
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
    onOpenObsidianNote: (path, pinTarget) => handleOpenObsidianNote(path, pinTarget, () => openEventEditor(ev, opts)),
    onFindObsidianPin: (pinTarget, query) => handleOpenVault({ initialQuery: query, pinTarget, onBack: () => openEventEditor(ev, opts) }),
    onCreatedPrepNote: (res, pinTarget) => {
      toast(res.created ? "Prep note created in Meeting Notes/" : "Opened existing prep note");
      handleOpenObsidianNote(res.note.relPath, pinTarget, () => openEventEditor(ev, opts));
    },
    onAiPrepNote: handleAiPrepEvent,
    onScheduleSlot: (slot) => {
      openEventEditor(null, {
        initialAccount: slot.account || "work",
        initialSummary: slot.summary || "",
        initialStart: slot.start,
        initialEnd: slot.end,
        initialAllDay: false,
      });
    },
    onObsidianError: (msg) => toast(msg, { type: "error" }),
    onClose: requestCloseDrawer,
    onRsvp: handleRsvpEvent,
    onSave: async (payload, orig) => {
      try {
        if (orig) {
          await api.updateEvent(orig.account, orig.calendarId || "primary", orig.id, payload);
          toast(payload.eventType === "outOfOffice" ? "Out of Office updated" : "Event updated");
        } else {
          await api.createEvent(payload);
          toast(payload.eventType === "outOfOffice" ? "Work Out of Office set" : "Event created");
        }
        closeDrawer();
        await loadData();
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
    onDelete: handleDeleteEvent,
  });
}

function isTaskUnplannable(title) {
  const norm = normalizeTaskTitle(title);
  return Boolean(norm && state.unplannableTasks[norm]);
}

function setTaskUnplannable(title, excluded, { showToast = true } = {}) {
  const display = String(title || "").trim();
  const norm = normalizeTaskTitle(display);
  if (!norm) return;
  if (excluded) {
    state.unplannableTasks[norm] = display;
    setLocalPref("newItems", `unplannable:${norm}`, display);
  } else {
    delete state.unplannableTasks[norm];
    setLocalPref("newItems", `unplannable:${norm}`, null);
  }
  saveLayoutAndDefaultsLS();
  if (showToast) {
    toast(excluded ? `Won't auto-plan "${display}"` : `Allowed "${display}" in auto-planning`);
  }
}

function openReminderEditor(rem, { focusScheduler = false } = {}) {
  showDrawer();
  openReminderDrawer({
    titleEl: el.drawerTitle,
    bodyEl: el.drawerBody,
    reminder: rem,
    lists: state.data.reminders?.lists || [],
    writableCalendars: getWritableGoogleCalendars(),
    focusScheduler,
    isUnplannable: isTaskUnplannable(rem.title),
    onToggleUnplannable: (excluded) => setTaskUnplannable(rem.title, excluded),
    onSave: async (payload, orig) => {
      try {
        await api.patchReminder(orig.id, payload);
        toast("Reminder updated");
        closeDrawer();
        await loadData();
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
    onDelete: handleDeleteReminder,
    onToggle: handleToggleReminder,
    onPlanChunks: (payload) => api.planTimeblocks(payload),
    onBookBatch: handleBookBatchChunks,
    onClose: requestCloseDrawer,
  });
}

async function applyOrganizedBlocks({ account, calendarId, blocks, focusBlocks = [], focusAccount = "work", focusCalendarId = "primary" }) {
  const trelloTargets = new Map();
  const reminderBlocks = [];
  const errors = [];

  for (const b of blocks || []) {
    const src = String(b.source || "trello").toLowerCase();
    if (src === "trello") {
      const cid = String(b.taskId || "").trim();
      if (!cid) {
        errors.push(`Missing Trello card ID for "${b.title || "task"}"`);
        continue;
      }
      const existing = trelloTargets.get(cid);
      if (!existing || new Date(b.start) < new Date(existing)) {
        trelloTargets.set(cid, b.start);
      }
    } else {
      reminderBlocks.push(b);
    }
  }

  const updatedCards = [];
  for (const [cardId, earliestStart] of trelloTargets.entries()) {
    try {
      await api.updateCard(cardId, { due: earliestStart });
      updatedCards.push({ cardId, due: earliestStart });
    } catch (err) {
      errors.push(err.message || `Failed to schedule Trello card ${cardId}`);
    }
  }

  let created = [];
  let focusCreated = [];
  if (reminderBlocks.length > 0 || (focusBlocks && focusBlocks.length > 0)) {
    const res = await api.applyOrganizeDay({
      account,
      calendarId: calendarId || "primary",
      blocks: reminderBlocks,
      focusBlocks: focusBlocks || [],
      focusAccount: focusAccount || "work",
      focusCalendarId: focusCalendarId || "primary",
    });
    created = res.created || [];
    focusCreated = res.focusCreated || [];
    errors.push(...(res.errors || []));
  }
  return { created, focusCreated, updatedCards, errors };
}

async function handleBookBatchChunks(payload) {
  if (payload.cardId) {
    const chunks = payload.chunks || [];
    if (!chunks.length) {
      toast("No time slots selected.", { type: "error" });
      return;
    }
    const earliest = [...chunks].sort((a, b) => new Date(a.start) - new Date(b.start))[0];
    await api.updateCard(payload.cardId, { due: earliest.start });
    toast("Scheduled Trello task on timeline");
    closeDrawer();
    await loadData(true);
    return;
  }
  const res = await api.createTimeblocksBatch({
    title: payload.title,
    account: payload.account,
    calendarId: payload.calendarId || "primary",
    cardId: null,
    reminderId: payload.reminderId || null,
    chunks: payload.chunks,
  });
  const nCreated = (res.created || []).length;
  const nUpdated = (res.updatedCards || []).length;
  const errNote = res.errors?.length ? ` (${res.errors.length} failed)` : "";
  const msg = nUpdated && !nCreated
    ? `Scheduled ${nUpdated} Trello task${nUpdated === 1 ? "" : "s"} on timeline`
    : `Booked ${nCreated} block${nCreated === 1 ? "" : "s"}`;
  toast(`${msg}${errNote}`);
  closeDrawer();
  await loadData(true);
}

function handleOpenOrganizeDay() {
  const hiddenTaskLists = Object.entries(state.localPrefs.taskLists || {})
    .filter(([, v]) => v === false)
    .map(([k]) => k);
  showDrawer();
  openOrganizeDayDrawer({
    titleEl: el.drawerTitle,
    bodyEl: el.drawerBody,
    defaultAccount: state.defaultAccount === "personal" ? "personal" : "work",
    defaultWorkCalendar: state.defaultWorkCalendar,
    autoFocusTime: state.autoFocusTime,
    existingEvents: state.data?.calendar?.events || [],
    unplannableTitles: Object.keys(state.unplannableTasks),
    writableCalendars: getWritableGoogleCalendars(),
    hiddenTaskLists,
    onExcludeTask: (title) => setTaskUnplannable(title, true),
    onPlan: (payload) => api.organizeDay({
      ...payload,
      excludeTitles: Object.keys(state.unplannableTasks),
    }),
    onApply: async (payload) => {
      const res = await applyOrganizedBlocks({
        account: payload.account,
        calendarId: payload.calendarId || "primary",
        blocks: payload.blocks,
        focusBlocks: payload.focusBlocks || [],
        focusAccount: payload.focusAccount || "work",
        focusCalendarId: payload.focusCalendarId || "primary",
      });
      const nCreated = (res.created || []).length;
      const nFocus = (res.focusCreated || []).length;
      const nUpdated = (res.updatedCards || []).length;
      const errNote = res.errors?.length ? ` (${res.errors.length} failed)` : "";
      const parts = [];
      if (nUpdated) parts.push(`Scheduled ${nUpdated} Trello task${nUpdated === 1 ? "" : "s"}`);
      if (nCreated) parts.push(`${parts.length ? "booked" : "Booked"} ${nCreated} block${nCreated === 1 ? "" : "s"}`);
      if (nFocus) parts.push(`${parts.length ? "added" : "Added"} ${nFocus === 1 ? "Focus Time" : `${nFocus} Focus Time blocks`}`);
      toast(`${parts.length ? parts.join(" + ") : "Nothing scheduled"}${errNote}`);
      closeDrawer();
      await loadData(true);
    },
    onClose: closeDrawer,
  });
}

function openCardEditor(card = null, { focusScheduler = false } = {}) {
  const boards = state.data?.trello?.boards || [];
  if (!boards.length) {
    toast("Connect Trello to manage cards.", { type: "error" });
    return;
  }
  showDrawer();
  openCardDrawer({
    titleEl: el.drawerTitle,
    bodyEl: el.drawerBody,
    card,
    boards,
    writableCalendars: getWritableGoogleCalendars(),
    focusScheduler,
    isUnplannable: isTaskUnplannable(card?.name),
    onToggleUnplannable: (excluded) => setTaskUnplannable(card?.name, excluded),
    onOpenObsidianNote: (path, pinTarget) => handleOpenObsidianNote(path, pinTarget, () => openCardEditor(card)),
    onFindObsidianPin: (pinTarget, query) => handleOpenVault({ initialQuery: query, pinTarget, onBack: () => openCardEditor(card) }),
    onObsidianError: (msg) => toast(msg, { type: "error" }),
    onFindFreeSlots: () => api.getFreeSlots({ days: 5, duration: 60 }),
    onPlanChunks: (payload) => api.planTimeblocks(payload),
    onBookBatch: handleBookBatchChunks,
    onBookSlot: async (c, slot) => {
      const prevDue = c.due || null;
      try {
        await api.updateCard(c.id, { due: slot.start });
        toast(`Scheduled "${c.name}" · ${slot.label}`, {
          undoLabel: "Undo",
          onUndo: async () => {
            try {
              await api.updateCard(c.id, { due: prevDue });
              await loadData();
            } catch (err) {
              toast(err.message || "Could not undo schedule.", { type: "error" });
            }
          },
        });
        closeDrawer();
        await loadData();
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
    onClose: requestCloseDrawer,
    onToggleCheckItem: async (cardId, ciId, complete) => {
      try {
        await api.setCheckItem(cardId, ciId, complete);
        await loadData();
      } catch (err) {
        toast(err.message, { type: "error" });
        throw err;
      }
    },
    onSave: async (payload, orig) => {
      try {
        if (orig) {
          await api.updateCard(orig.id, payload);
          toast("Card updated");
        } else {
          await api.createCard(payload);
          toast("Card created");
        }
        closeDrawer();
        await loadData();
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
    onArchive: handleArchiveCard,
  });
}

async function handleMoveResizeEvent(ev, newStart, newEnd) {
  const rawEv =
    (state.data?.calendar?.events || []).find(
      (x) =>
        x.account === ev.account &&
        (x.calendarId || "primary") === (ev.calendarId || "primary") &&
        x.id === ev.id
    ) || ev;
  const prevStart = rawEv.start;
  const prevEnd = rawEv.end;
  rawEv.start = newStart.toISOString();
  rawEv.end = newEnd.toISOString();
  renderAll();
  const patch = {
    start: rawEv.start,
    end: rawEv.end,
    allDay: false,
    eventType: rawEv.eventType || "default",
  };
  if (rawEv.eventType === "outOfOffice") {
    patch.outOfOfficeProperties = rawEv.outOfOfficeProperties;
  }
  try {
    await api.updateEvent(rawEv.account, rawEv.calendarId || "primary", rawEv.id, patch);
    toast(`Rescheduled "${rawEv.summary}"`, {
      undoLabel: "Undo",
      onUndo: async () => {
        try {
          await api.updateEvent(
            rawEv.account,
            rawEv.calendarId || "primary",
            rawEv.id,
            { start: prevStart, end: prevEnd, allDay: false, eventType: rawEv.eventType || "default", outOfOfficeProperties: rawEv.outOfOfficeProperties }
          );
          await loadData();
        } catch (err) {
          toast(err.message || "Could not undo reschedule.", { type: "error" });
        }
      },
    });
    await loadData();
  } catch (err) {
    rawEv.start = prevStart;
    rawEv.end = prevEnd;
    renderAll();
    toast(err.message, { type: "error" });
  }
}

async function handleDropExternalItem(payload, dayKey, minsOrNull) {
  const dayStart = parseDate(dayKey);
  if (!dayStart) return;

  if (payload.kind === "trello") {
    const card = (state.data?.trello?.cards || []).find((c) => c.id === payload.id);
    if (!card) return;
    const prevDue = card.due;
    let targetDt;
    if (minsOrNull !== null) {
      targetDt = new Date(dayStart.getFullYear(), dayStart.getMonth(), dayStart.getDate(), Math.floor(minsOrNull / 60), minsOrNull % 60, 0);
    } else {
      const existing = parseDate(card.due);
      const hh = existing ? existing.getHours() : 17;
      const mm = existing ? existing.getMinutes() : 0;
      targetDt = new Date(dayStart.getFullYear(), dayStart.getMonth(), dayStart.getDate(), hh, mm, 0);
    }
    card.due = targetDt.toISOString();
    renderAll();
    try {
      await api.updateCard(card.id, { due: card.due });
      toast(`Scheduled "${card.name}"`, {
        undoLabel: "Undo",
        onUndo: async () => {
          try {
            await api.updateCard(card.id, { due: prevDue || null });
            await loadData();
          } catch (err) {
            toast(err.message || "Could not undo schedule.", { type: "error" });
          }
        },
      });
      await loadData();
    } catch (err) {
      card.due = prevDue;
      renderAll();
      toast(err.message, { type: "error" });
    }
    return;
  }

  if (payload.kind === "reminder") {
    const rem = (state.data?.reminders?.items || []).find((r) => r.id === payload.id);
    if (!rem) return;
    const prevDue = rem.due || null;
    const prevAllDay = Boolean(rem.allDay);
    const pad = (n) => String(n).padStart(2, "0");
    const dateStr = `${dayStart.getFullYear()}-${pad(dayStart.getMonth() + 1)}-${pad(dayStart.getDate())}`;
    let nextDue;
    let nextAllDay;
    if (minsOrNull !== null) {
      const targetDt = new Date(dayStart.getFullYear(), dayStart.getMonth(), dayStart.getDate(), Math.floor(minsOrNull / 60), minsOrNull % 60, 0);
      nextDue = targetDt.toISOString();
      nextAllDay = false;
    } else if (prevAllDay || !prevDue) {
      nextDue = dateStr;
      nextAllDay = true;
    } else {
      const existing = parseDate(prevDue);
      const hh = existing ? existing.getHours() : 9;
      const mm = existing ? existing.getMinutes() : 0;
      nextDue = new Date(dayStart.getFullYear(), dayStart.getMonth(), dayStart.getDate(), hh, mm, 0).toISOString();
      nextAllDay = false;
    }
    rem.due = nextDue;
    rem.allDay = nextAllDay;
    renderAll();
    try {
      await api.patchReminder(rem.id, { due: nextDue, allDay: nextAllDay });
      toast(`Scheduled "${rem.title}"`, {
        undoLabel: "Undo",
        onUndo: async () => {
          try {
            const undoPatch = prevDue ? { due: prevDue, allDay: prevAllDay } : { due: null };
            await api.patchReminder(rem.id, undoPatch);
            await loadData();
          } catch (err) {
            toast(err.message || "Could not undo schedule.", { type: "error" });
          }
        },
      });
      await loadData();
    } catch (err) {
      rem.due = prevDue;
      rem.allDay = prevAllDay;
      renderAll();
      toast(err.message, { type: "error" });
    }
  }
}

async function handleDeleteReminder(rem) {
  try {
    await api.deleteReminder(rem.id);
    toast(`Deleted "${rem.title}"`);
    closeDrawer();
    await loadData();
  } catch (err) {
    toast(err.message, { type: "error" });
  }
}

async function handleToggleReminderFlag(rem) {
  const nextFlagged = !rem.flagged;
  rem.flagged = nextFlagged;
  renderAll();
  try {
    await api.patchReminder(rem.id, { flagged: nextFlagged });
    toast(nextFlagged ? `Flagged "${rem.title}"` : `Unflagged "${rem.title}"`);
    await loadData();
  } catch (err) {
    rem.flagged = !nextFlagged;
    renderAll();
    toast(err.message, { type: "error" });
  }
}

async function handleSetReminderDueDays(rem, daysFromToday) {
  const prevDue = rem.due || null;
  const prevAllDay = Boolean(rem.allDay);
  const pad = (n) => String(n).padStart(2, "0");
  let patch;
  if (daysFromToday === null) {
    patch = { due: null };
    if (prevAllDay) patch.allDay = false;
  } else {
    const base = startOfToday();
    const target = new Date(base.getFullYear(), base.getMonth(), base.getDate() + daysFromToday, 0, 0, 0);
    if (prevAllDay || !prevDue) {
      patch = {
        due: `${target.getFullYear()}-${pad(target.getMonth() + 1)}-${pad(target.getDate())}`,
        allDay: true,
      };
    } else {
      const prevDt = parseDate(prevDue);
      const hh = prevDt ? prevDt.getHours() : 9;
      const mm = prevDt ? prevDt.getMinutes() : 0;
      patch = {
        due: new Date(target.getFullYear(), target.getMonth(), target.getDate(), hh, mm, 0).toISOString(),
        allDay: false,
      };
    }
  }
  try {
    await api.patchReminder(rem.id, patch);
    await loadData();
    const label = daysFromToday === null
      ? "Cleared due date"
      : daysFromToday === 0
        ? "Due today"
        : daysFromToday === 1
          ? "Due tomorrow"
          : "Due next week";
    toast(`${label}: "${rem.title}"`, {
      undoLabel: "Undo",
      onUndo: async () => {
        try {
          const undoPatch = prevDue ? { due: prevDue, allDay: prevAllDay } : { due: null };
          await api.patchReminder(rem.id, undoPatch);
          await loadData();
        } catch (err) {
          toast(err.message || "Could not undo due date.", { type: "error" });
        }
      },
    });
  } catch (err) {
    toast(err.message, { type: "error" });
  }
}

function spawnTaskSpark(anchorEl) {
  if (!anchorEl || typeof anchorEl.getBoundingClientRect !== "function") return;
  const rect = anchorEl.getBoundingClientRect();
  if (!rect.width && !rect.height) return;
  const cx = rect.left + rect.width / 2;
  const cy = rect.top + rect.height / 2;
  const burst = document.createElement("div");
  burst.className = "lumetto-spark-burst";
  burst.style.left = `${cx}px`;
  burst.style.top = `${cy}px`;
  const ring = document.createElement("div");
  ring.className = "lumetto-spark-ring";
  burst.appendChild(ring);
  for (let i = 0; i < 6; i += 1) {
    const ray = document.createElement("div");
    ray.className = "lumetto-spark-ray";
    ray.style.setProperty("--ray-angle", `${i * 60}deg`);
    burst.appendChild(ray);
  }
  document.body.appendChild(burst);
  window.setTimeout(() => burst.remove(), 460);

  const row = anchorEl.closest(".task-row, .grid-item, .allday-chip");
  if (row) {
    row.classList.remove("lumetto-row-flash");
    void row.offsetWidth;
    row.classList.add("lumetto-row-flash");
  }
}

function openDueTodayCount() {
  const now = new Date();
  const endOfToday = addDays(new Date(now.getFullYear(), now.getMonth(), now.getDate()), 1);
  let count = 0;
  if (state.visibleSources.reminders) {
    for (const r of state.data?.reminders?.items || []) {
      if (r.completed || !r.due || !isTaskListVisible("reminders", r.listTitle || "")) continue;
      const dt = parseDate(r.due);
      if (dt && dt < endOfToday) count += 1;
    }
  }
  if (state.visibleSources.trello) {
    for (const c of state.data?.trello?.cards || []) {
      if (c.dueComplete || !c.due || !isTaskListVisible("trello", c.listId || "")) continue;
      const dt = parseDate(c.due);
      if (dt && dt < endOfToday) count += 1;
    }
  }
  return count;
}

function syncLampFocusButton() {
  const btn = document.getElementById("lampFocusBtn");
  if (!btn) return;
  btn.classList.toggle("active", state.lampFocus);
  btn.setAttribute("aria-pressed", String(state.lampFocus));
  btn.title = state.lampFocus ? "Turn off Lamp Focus (L)" : "Lamp Focus — spotlight next 3 hours (L)";
}

function toggleLampFocus(forceState = null) {
  const next = typeof forceState === "boolean" ? forceState : !state.lampFocus;
  state.lampFocus = next;
  syncLampFocusButton();
  if (next) {
    const todayKey = localDayKey(startOfToday());
    const days = Array.from({ length: state.dayCount }, (_, i) => localDayKey(addDays(state.anchorDate, i)));
    if (!days.includes(todayKey)) {
      navigateCalendar(startOfToday(), { scrollToNow: true });
      return;
    }
  }
  renderAll();
  if (next) scrollCalendarToNow();
}

async function handleToggleReminder(item, anchorEl = null) {
  const targetState = !item.completed;
  const beforeOpen = targetState ? openDueTodayCount() : 0;
  if (targetState) spawnTaskSpark(anchorEl);
  item.completed = targetState;
  const clearedAll = targetState && beforeOpen > 0 && openDueTodayCount() === 0;
  renderAll();
  try {
    await api.patchReminder(item.id, { completed: targetState });
    toast(
      clearedAll
        ? "All clear for today — desk lamp resting."
        : (targetState ? `Completed "${item.title}"` : `Reopened "${item.title}"`),
      {
        undoLabel: "Undo",
        onUndo: async () => {
          try {
            await api.patchReminder(item.id, { completed: !targetState });
            await loadData();
          } catch (err) {
            toast(err.message || "Could not undo reminder update.", { type: "error" });
          }
        },
      }
    );
    await loadData();
  } catch (err) {
    item.completed = !targetState;
    renderAll();
    toast(err.message, { type: "error" });
  }
}

async function handleToggleCardDone(card, anchorEl = null) {
  const next = !card.dueComplete;
  const beforeOpen = next ? openDueTodayCount() : 0;
  if (next) spawnTaskSpark(anchorEl);
  card.dueComplete = next;
  const clearedAll = next && beforeOpen > 0 && openDueTodayCount() === 0;
  renderAll();
  try {
    await api.updateCard(card.id, { dueComplete: next });
    toast(
      clearedAll
        ? "All clear for today — desk lamp resting."
        : (next ? `Completed "${card.name}"` : `Reopened "${card.name}"`),
      {
        undoLabel: "Undo",
        onUndo: async () => {
          try {
            await api.updateCard(card.id, { dueComplete: !next });
            await loadData();
          } catch (err) {
            toast(err.message || "Could not undo card update.", { type: "error" });
          }
        },
      }
    );
    await loadData();
  } catch (err) {
    card.dueComplete = !next;
    renderAll();
    toast(err.message, { type: "error" });
  }
}

async function handleOpenConnections(newlyCreatedToken = null) {
  el.drawerTitle.textContent = "Settings & Connections";
  el.drawerBody.innerHTML = `<div class="skeleton-stack"><div class="skel-row"></div><div class="skel-row tall"></div></div>`;
  showDrawer();
  let status, tokenResp, mirrorConfig, autoPrepConfig, granolaConfig, aiStatus;
  try {
    [status, tokenResp, mirrorConfig, autoPrepConfig, granolaConfig, aiStatus] = await Promise.all([
      state.data?.status ? Promise.resolve(state.data.status) : api.getConnections(),
      api.listTokens().catch(() => ({ tokens: [] })),
      api.getMirrorConfig().catch(() => null),
      api.getAutoPrepConfig().catch(() => null),
      api.getGranolaConfig().catch(() => null),
      api.getAiStatus().catch(() => null),
    ]);
  } catch (err) {
    el.drawerBody.innerHTML = `<div class="notice-banner error"><strong>Could not load settings</strong><span>${esc(err.message)}</span></div>`;
    return;
  }
  openConnectionsDrawer({
    titleEl: el.drawerTitle,
    bodyEl: el.drawerBody,
    status,
    tokens: tokenResp.tokens || [],
    mirrorConfig,
    autoPrepConfig,
    granolaConfig,
    aiModels: aiStatus?.models || [],
    newlyCreatedToken,
    prefSync: state.prefSync,
    vaultUsageSync: state.vaultUsageSync,
    reminderLists: state.data?.reminders?.lists || [],
    trelloBoards: state.data?.trello?.boards || [],
    unplannableTasks: state.unplannableTasks,
    onAllowTask: (normKey) => {
      const display = state.unplannableTasks[normKey] || normKey;
      setTaskUnplannable(display, false);
    },
    displaySettings: {
      themePref: state.themePref,
      firstHour: state.firstHour,
      lastHour: state.lastHour,
      openHour: state.openHour,
      hourHeight: state.hourHeight,
      defaultAccount: state.defaultAccount,
      defaultMinutes: state.defaultMinutes,
      defaultReminderList: state.defaultReminderList,
      defaultWorkCalendar: state.defaultWorkCalendar,
      defaultPersonalCalendar: state.defaultPersonalCalendar,
      defaultTrelloList: state.defaultTrelloList,
      autoFocusTime: state.autoFocusTime,
    },
    alertSettings: {
      enabled: state.alertsEnabled,
      leadMinutes: state.alertsLead,
      mutedCalendars: state.mutedCalendars,
      isCalendarShown: (cal) => isCalendarShown(cal.account, cal.id || "primary", cal.name || ""),
    },
    calendars: state.calendars,
    onUpdateAlerts: async ({ enabled, leadMinutes }) => {
      if (typeof leadMinutes === "number" && [0, 5, 10, 15, 30, 60].includes(leadMinutes)) {
        state.alertsLead = leadMinutes;
        try { localStorage.setItem("lumetto.alertsLead", String(leadMinutes)); } catch { /* ignore */ }
      }
      if (typeof enabled === "boolean") {
        if (!("Notification" in window)) {
          state.alertsEnabled = false;
          return { enabled: false, badge: "Off", live: false, note: "Browser notifications are not supported in this browser." };
        }
        if (enabled && Notification.permission === "default") {
          const perm = await Notification.requestPermission().catch(() => "denied");
          if (perm !== "granted") {
            state.alertsEnabled = false;
            try { localStorage.setItem("lumetto.alertsEnabled", "0"); } catch { /* ignore */ }
            return { enabled: false, badge: "Blocked", live: false, note: "Notifications were blocked in your browser settings." };
          }
        }
        if (enabled && Notification.permission === "denied") {
          state.alertsEnabled = false;
          try { localStorage.setItem("lumetto.alertsEnabled", "0"); } catch { /* ignore */ }
          return { enabled: false, badge: "Blocked", live: false, note: "Notifications are blocked in your browser site settings." };
        }
        state.alertsEnabled = enabled;
        try { localStorage.setItem("lumetto.alertsEnabled", enabled ? "1" : "0"); } catch { /* ignore */ }
        return {
          enabled,
          badge: enabled ? "On" : "Off",
          live: enabled && Notification.permission === "granted",
          note: enabled ? "Permission granted." : "Meeting alerts turned off in this browser.",
        };
      }
      return null;
    },
    onToggleMuteCalendar: (calKey, muted) => {
      if (muted) state.mutedCalendars[calKey] = true;
      else delete state.mutedCalendars[calKey];
      try { localStorage.setItem("lumetto.mutedCalendars", JSON.stringify(state.mutedCalendars)); } catch { /* ignore */ }
    },
    onUpdateSetting: async (grp, key, value) => {
      const batch = [{ group: grp, key, value }];
      if (grp === "appearance" && key === "theme") {
        applyTheme(value, { persistPref: false });
      } else if (grp === "layout") {
        if (key === "firstHour") {
          state.firstHour = clampInt(value, 0, 23, state.firstHour);
          if (state.firstHour >= state.lastHour) {
            state.lastHour = Math.min(24, state.firstHour + 1);
            batch.push({ group: "layout", key: "lastHour", value: state.lastHour });
            const sib = el.drawerBody.querySelector("#dsLastHour");
            if (sib) sib.value = String(state.lastHour);
          }
        } else if (key === "lastHour") {
          state.lastHour = clampInt(value, 1, 24, state.lastHour);
          if (state.lastHour <= state.firstHour) {
            state.firstHour = Math.max(0, state.lastHour - 1);
            batch.push({ group: "layout", key: "firstHour", value: state.firstHour });
            const sib = el.drawerBody.querySelector("#dsFirstHour");
            if (sib) sib.value = String(state.firstHour);
          }
        } else if (key === "openHour") {
          state.openHour = clampInt(value, -1, 23, state.openHour);
        } else if (key === "hourHeight") {
          state.hourHeight = clampInt(value, 30, 120, state.hourHeight);
        }
        saveLayoutAndDefaultsLS();
      } else if (grp === "newItems") {
        if (key === "defaultAccount" && (value === "work" || value === "personal")) state.defaultAccount = value;
        else if (key === "defaultMinutes" && [15, 30, 45, 60, 90, 120].includes(Number(value))) state.defaultMinutes = Number(value);
        else if (key === "defaultReminderList") state.defaultReminderList = String(value || "");
        else if (key === "defaultWorkCalendar") state.defaultWorkCalendar = String(value || "");
        else if (key === "defaultPersonalCalendar") state.defaultPersonalCalendar = String(value || "");
        else if (key === "defaultTrelloList") state.defaultTrelloList = String(value || "");
        else if (key === "autoFocusTime") state.autoFocusTime = Boolean(value);
        saveLayoutAndDefaultsLS();
      }
      setLocalPrefsBatch(batch);
      renderAll();
      if (grp === "layout" && key === "openHour") {
        scrollCalendarToHour(state.openHour);
      }
      const badge = el.drawerBody.querySelector("#dsSavedBadge");
      if (badge) {
        badge.hidden = false;
        clearTimeout(badge._hideTimer);
        badge._hideTimer = setTimeout(() => { if (badge.isConnected) badge.hidden = true; }, 1800);
      }
    },
    onOpenShortcuts: () => openShortcutsDrawer(),
    onOpenCalendarManager: () => handleOpenCalendarManager(),
    onOpenChangelog: () => handleOpenChangelog(),
    onToggleVaultSync: (on) => {
      state.vaultUsageSync = Boolean(on);
      saveLayoutAndDefaultsLS();
      if (state.vaultUsageSync) syncVaultUsage({ enabled: true });
    },
    onTogglePrefSync: async (grp, on) => {
      await togglePrefSyncGroup(grp, on);
      const badge = el.drawerBody.querySelector("#prefSyncCountBadge");
      if (badge) {
        const count = Object.values(state.prefSync).filter(Boolean).length;
        const total = Object.keys(state.prefSync).length;
        badge.textContent = `${count} / ${total} on`;
        badge.classList.toggle("live", count > 0);
      }
    },
    onSaveMirror: async (payload) => {
      try {
        await api.saveMirrorConfig(payload);
        toast("Busy mirroring settings saved");
        await handleOpenConnections();
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
    onSyncMirror: async (payload) => {
      try {
        const res = await api.syncMirrors(payload);
        const tag = res.dryRun ? "Dry run" : "Synced";
        toast(`${tag}: +${res.toCreate.length} ~${res.toUpdate.length} -${res.toDelete.length} (${res.unchanged} ok)`);
        if (!res.dryRun) await loadData(true);
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
    onSaveAutoPrep: async (payload) => {
      try {
        await api.saveAutoPrepConfig(payload);
        toast(payload.enabled ? "Overnight auto-prep enabled" : "Overnight auto-prep settings saved");
        await handleOpenConnections();
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
    onRunAutoPrep: async (payload) => {
      try {
        toast(payload.dryRun ? "Checking tomorrow's Work meetings…" : "Auto-prepping tomorrow's Work meetings…");
        const res = await api.runAutoPrep(payload);
        if (res.dryRun) {
          toast(`Preview (${res.targetDate}): ${res.eligible.length} to prep, ${res.skipped.length} skipped`);
        } else {
          const errPart = res.errors?.length ? `, ${res.errors.length} failed` : "";
          toast(`Auto-prep (${res.targetDate}): ${res.created.length} prepped, ${res.skipped.length} skipped${errPart}`);
          await handleOpenConnections();
        }
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
    onDisconnectGranola: async () => {
      try {
        await api.disconnectGranola();
        toast("Disconnected Granola");
        await handleOpenConnections();
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
    onSaveGranola: async (payload) => {
      try {
        await api.saveGranolaConfig(payload);
        toast(payload.syncEnabled ? "Granola auto-sync enabled" : "Granola settings saved");
        await handleOpenConnections();
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
    onSyncGranola: async (payload) => {
      try {
        toast(payload.dryRun ? "Checking recent Granola meetings…" : "Syncing Granola meetings to Obsidian…");
        const res = await api.syncGranola(payload);
        if (res.dryRun) {
          toast(`Preview: ${res.matched.length} matched, ${res.skipped.length} skipped`);
        } else {
          const errPart = res.errors?.length ? `, ${res.errors.length} failed` : "";
          toast(`Granola sync: ${res.synced.length} synced, ${res.skipped.length} skipped${errPart}`);
          await handleOpenConnections();
        }
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
    onCopy: async (text) => {
      try {
        await navigator.clipboard.writeText(text);
        toast("Copied to clipboard");
      } catch {
        toast("Select and copy manually");
      }
    },
    onCreateToken: async (name) => {
      try {
        const created = await api.createToken(name);
        toast(`Created API token "${created.name}"`);
        await handleOpenConnections(created);
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
    onRevokeToken: async (id) => {
      try {
        await api.revokeToken(id);
        toast("API token revoked");
        await handleOpenConnections();
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
    onDisconnectGoogle: async (account) => {
      try {
        await api.disconnectGoogle(account);
        toast(`Disconnected ${account === "work" ? "Work" : "Personal"}`);
        await loadData();
        await handleOpenConnections();
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
    onSave: async (payload) => {
      try {
        await api.saveConnections(payload);
        toast("Connections saved securely");
        agentController?.refresh(true);
        await loadData(true);
        await handleOpenConnections();
      } catch (err) {
        toast(err.message, { type: "error" });
      }
    },
  });
}

let quickPreviewTimer = null;
let lastQuickCaptureTarget = { account: null, calendarId: null, listId: null };

function wireQuickCapturePreview() {
  const input = el.omnibarFields.querySelector("#obTitle");
  const preview = el.omnibarFields.querySelector("#obQuickPreview");
  lastQuickCaptureTarget = { account: null, calendarId: null, listId: null };
  if (!input || !preview || state.captureType !== "quick") return;
  input.addEventListener("input", () => {
    clearTimeout(quickPreviewTimer);
    const val = input.value.trim();
    if (!val) {
      lastQuickCaptureTarget = { account: null, calendarId: null, listId: null };
      preview.textContent = "Start typing to review the parsed item before saving.";
      return;
    }
    quickPreviewTimer = setTimeout(async () => {
      try {
        const p = await api.parseCapture(val, state.defaultAccount);
        const kindLabel = p.kind === "ooo" ? "Out of Office" : p.kind === "reminder" ? "Reminder" : p.kind === "card" ? "Trello" : "Event";
        const kindCls = p.kind === "reminder" ? "rem" : p.kind === "card" ? "trello" : p.account === "work" ? "work" : "personal";
        let targetRow = "";
        if (p.kind === "event" || p.kind === "ooo") {
          const cals = getWritableGoogleCalendars().filter((c) => (p.kind === "ooo" ? c.account === "work" : true));
          const targetAcct = p.account || state.defaultAccount;
          const defCalKey = targetAcct === "work" ? state.defaultWorkCalendar : state.defaultPersonalCalendar;
          const selKey = lastQuickCaptureTarget.calendarId
            ? `${lastQuickCaptureTarget.account || targetAcct}::${lastQuickCaptureTarget.calendarId}`
            : (defCalKey || `${targetAcct}::primary`);
          const opts = cals.length
            ? cals.map((c) => {
                const k = `${c.account}::${c.id || "primary"}`;
                return `<option value="${esc(k)}" ${k === selKey ? "selected" : ""}>${esc(c.name || c.id)} (${c.account === "work" ? "Work" : "Personal"})</option>`;
              }).join("")
            : `<option value="work::primary" ${p.account === "work" ? "selected" : ""}>Work</option><option value="personal::primary" ${p.account !== "work" ? "selected" : ""}>Personal</option>`;
          targetRow = `<div class="quick-review-target"><label for="obQuickTarget">Calendar</label><select id="obQuickTarget" class="compact-select">${opts}</select></div>`;
        } else if (p.kind === "reminder") {
          const lists = state.data?.reminders?.lists || [];
          if (lists.length) {
            const opts = lists.map((l) => `<option value="${esc(l.id)}">${esc(l.title)}</option>`).join("");
            targetRow = `<div class="quick-review-target"><label for="obQuickList">List</label><select id="obQuickList" class="compact-select">${opts}</select></div>`;
          }
        } else if (p.kind === "card") {
          const boards = state.data?.trello?.boards || [];
          const opts = boards.flatMap((b) => (b.lists || []).map((l) => `<option value="${esc(l.id)}" ${state.defaultTrelloList && l.id === state.defaultTrelloList ? "selected" : ""}>${esc(b.name)} — ${esc(l.name)}</option>`)).join("");
          if (opts) {
            targetRow = `<div class="quick-review-target"><label for="obQuickList">List</label><select id="obQuickList" class="compact-select">${opts}</select></div>`;
          }
        }
        preview.innerHTML = `
          <div class="quick-review-card">
            <div class="quick-review-top">
              <span class="kind-pill ${kindCls}">${esc(kindLabel)}</span>
              <strong>${esc(p.title || val)}</strong>
            </div>
            <div class="quick-review-meta">${esc(p.summary || "")}</div>
            ${targetRow}
          </div>`;
        const calSel = preview.querySelector("#obQuickTarget");
        if (calSel) {
          const syncCal = () => {
            const v = calSel.value;
            const sep = v.indexOf("::");
            lastQuickCaptureTarget.account = sep >= 0 ? v.slice(0, sep) : p.account;
            lastQuickCaptureTarget.calendarId = sep >= 0 ? v.slice(sep + 2) : "primary";
            lastQuickCaptureTarget.listId = null;
          };
          syncCal();
          calSel.addEventListener("change", syncCal);
        }
        const listSel = preview.querySelector("#obQuickList");
        if (listSel) {
          lastQuickCaptureTarget.listId = listSel.value || null;
          lastQuickCaptureTarget.calendarId = null;
          listSel.addEventListener("change", () => { lastQuickCaptureTarget.listId = listSel.value || null; });
        }
      } catch {
        preview.textContent = "Ready to capture";
      }
    }, 180);
  });
}

async function handleOpenChangelog() {
  el.drawerTitle.textContent = "Changelog";
  el.drawerBody.innerHTML = `<div class="skeleton-stack"><div class="skel-row"></div><div class="skel-row tall"></div></div>`;
  showDrawer();
  try {
    const data = await api.getChangelog();
    openChangelogDrawer({
      titleEl: el.drawerTitle,
      bodyEl: el.drawerBody,
      data,
      onShowWhatsNew: (release) => {
        showWhatsNewModal({
          release,
          onTryAction: (action) => {
            if (action === "lampFocus") toggleLampFocus(true);
          },
          onOpenChangelog: () => handleOpenChangelog(),
          onDismiss: () => {
            try { localStorage.setItem("lumetto.lastSeenWhatsNewBuild", String(release.build)); } catch { /* ignore */ }
          },
        });
      },
    });
  } catch (err) {
    el.drawerBody.innerHTML = `<div class="notice-banner error"><strong>Could not load changelog</strong><span>${esc(err.message)}</span></div>`;
  }
}

let whatsNewChecked = false;
async function maybeShowWhatsNew() {
  if (whatsNewChecked) return;
  whatsNewChecked = true;
  try {
    const data = await api.getChangelog();
    const rel = data?.latestHighlightRelease;
    const currentBuild = Number(data?.currentBuild) || 0;
    if (!rel || !currentBuild) return;
    const seenRaw = localStorage.getItem("lumetto.lastSeenWhatsNewBuild");
    if (seenRaw === null) {
      const hasPriorPrefs = localStorage.getItem("lumetto.localPrefs") !== null || localStorage.getItem("lumetto.theme") !== null;
      if (!hasPriorPrefs) {
        localStorage.setItem("lumetto.lastSeenWhatsNewBuild", String(currentBuild));
        return;
      }
    }
    const lastSeen = Number(seenRaw) || 0;
    if (Number(rel.build) > lastSeen && Number(rel.build) <= currentBuild) {
      showWhatsNewModal({
        release: rel,
        onTryAction: (action) => {
          if (action === "lampFocus") toggleLampFocus(true);
        },
        onOpenChangelog: () => handleOpenChangelog(),
        onDismiss: () => {
          try { localStorage.setItem("lumetto.lastSeenWhatsNewBuild", String(rel.build)); } catch { /* ignore */ }
        },
      });
    }
  } catch { /* non-blocking */ }
}

async function handleOpenCalendarManager() {
  if (!state.calendars.length) {
    try { await loadCalendarsList(true); } catch { /* ignore */ }
  }
  showDrawer();
  openCalendarManagerDrawer({
    titleEl: el.drawerTitle,
    bodyEl: el.drawerBody,
    calendars: state.calendars,
    mutedCalendars: state.mutedCalendars,
    isCalendarShown: (cal) => isCalendarShown(cal.account, cal.id || "primary", cal.name || ""),
    onToggleMute: (calKey, muted) => {
      if (muted) state.mutedCalendars[calKey] = true;
      else delete state.mutedCalendars[calKey];
      try { localStorage.setItem("lumetto.mutedCalendars", JSON.stringify(state.mutedCalendars)); } catch { /* ignore */ }
    },
    onCreateCalendar: async (payload) => {
      try {
        await api.createCalendar(payload);
        toast(`Created calendar "${payload.name}"`);
        await Promise.all([loadCalendarsList(true), loadData(true)]);
        handleOpenCalendarManager();
      } catch (err) {
        toast(humanizeError(err.message), { type: "error" });
      }
    },
    onSubscribeCalendar: async (payload) => {
      try {
        await api.subscribeCalendar(payload);
        toast("Subscribed to calendar");
        await Promise.all([loadCalendarsList(true), loadData(true)]);
        handleOpenCalendarManager();
      } catch (err) {
        toast(humanizeError(err.message), { type: "error" });
      }
    },
    onUpdateCalendar: async (account, calId, payload) => {
      try {
        await api.updateCalendar(account, calId, payload);
        toast("Calendar updated");
        await Promise.all([loadCalendarsList(true), loadData(true)]);
        handleOpenCalendarManager();
      } catch (err) {
        toast(humanizeError(err.message), { type: "error" });
      }
    },
    onDeleteCalendar: async (account, calId, permanent) => {
      try {
        await api.deleteCalendar(account, calId, permanent);
        toast(permanent ? "Calendar deleted" : "Unsubscribed from calendar");
        await Promise.all([loadCalendarsList(true), loadData(true)]);
        handleOpenCalendarManager();
      } catch (err) {
        toast(humanizeError(err.message), { type: "error" });
      }
    },
    onClose: requestCloseDrawer,
  });
}

function handleOpenSearchJump() {
  showDrawer();
  const anchorStr = `${state.anchorDate.getFullYear()}-${String(state.anchorDate.getMonth() + 1).padStart(2, "0")}-${String(state.anchorDate.getDate()).padStart(2, "0")}`;
  openSearchJumpDrawer({
    titleEl: el.drawerTitle,
    bodyEl: el.drawerBody,
    events: state.data?.calendar?.events || [],
    reminders: state.data?.reminders?.items || [],
    cards: state.data?.trello?.cards || [],
    anchorDateStr: anchorStr,
    onJumpDate: (val) => {
      if (val === "today") {
        navigateCalendar(startOfToday(), { scrollToNow: true });
      } else {
        const dt = parseDate(val);
        if (dt) navigateCalendar(dt);
      }
      closeDrawer();
    },
    onSelectEvent: (ev) => {
      const dt = parseDate(ev.start);
      if (dt) navigateCalendar(dt);
      openEventEditor(ev);
    },
    onSelectReminder: (rem) => openReminderEditor(rem),
    onSelectCard: (card) => openCardEditor(card),
    onSelectNote: (note) => handleOpenObsidianNote(note.relPath || note.path, null, () => handleOpenSearchJump()),
    onRemoteSearch: ({ q, scope }) => api.search({ q, scope, limit: 30 }),
  });
}

function handleOpenGotTime() {
  showDrawer();
  openGotTimeDrawer({
    titleEl: el.drawerTitle,
    bodyEl: el.drawerBody,
    onFindSlots: (params) => api.getFreeSlots(params),
    onCopy: async (text) => {
      try {
        await navigator.clipboard.writeText(text);
        toast("Copied availability to clipboard");
      } catch {
        toast("Select and copy manually");
      }
    },
    onBookSlot: (slot) => {
      openEventEditor(null, {
        initialAccount: state.defaultAccount === "personal" ? "personal" : "work",
        initialStart: slot.start,
        initialEnd: slot.end,
        initialAllDay: false,
      });
    },
    onClose: requestCloseDrawer,
  });
}

let activeDateJumpPopover = null;
function closeDateJumpPopover() {
  if (activeDateJumpPopover) {
    activeDateJumpPopover.remove();
    activeDateJumpPopover = null;
  }
}

function toggleDateJumpPopover(anchorBtn) {
  if (activeDateJumpPopover) {
    closeDateJumpPopover();
    return;
  }
  const r = anchorBtn.getBoundingClientRect();
  const pop = document.createElement("div");
  pop.className = "date-jump-popover";
  pop.style.left = `${Math.max(8, Math.min(r.left, window.innerWidth - 220))}px`;
  pop.style.top = `${r.bottom + 6}px`;
  const anchorStr = `${state.anchorDate.getFullYear()}-${String(state.anchorDate.getMonth() + 1).padStart(2, "0")}-${String(state.anchorDate.getDate()).padStart(2, "0")}`;
  pop.innerHTML = `
    <input type="date" id="dpJumpInput" value="${esc(anchorStr)}" aria-label="Jump to date">
    <div class="obs-action-btns">
      <button type="button" class="btn-ghost" id="dpJumpToday">Today</button>
      <button type="button" class="btn-primary" id="dpJumpGo">Jump</button>
    </div>
  `;
  document.body.appendChild(pop);
  activeDateJumpPopover = pop;
  const inp = pop.querySelector("#dpJumpInput");
  const go = () => {
    const dt = parseDate(inp?.value || "");
    if (dt) navigateCalendar(dt);
    closeDateJumpPopover();
  };
  pop.querySelector("#dpJumpGo")?.addEventListener("click", go);
  pop.querySelector("#dpJumpToday")?.addEventListener("click", () => {
    navigateCalendar(startOfToday(), { scrollToNow: true });
    closeDateJumpPopover();
  });
  inp?.addEventListener("change", go);
  const onOut = (e) => {
    if (!pop.contains(e.target) && e.target !== anchorBtn) {
      closeDateJumpPopover();
      window.removeEventListener("pointerdown", onOut, true);
    }
  };
  window.addEventListener("pointerdown", onOut, true);
  setTimeout(() => inp?.focus(), 0);
}

function initPaneResizers() {
  const specs = [
    { pane: el.leftSidebar, edge: "right-edge", cssVar: "--left-w", lsKey: "lumetto.leftW", def: 210, min: 170, max: 340, sign: 1 },
    { pane: el.tasksRail, edge: "left-edge", cssVar: "--right-w", lsKey: "lumetto.rightW", def: 326, min: 260, max: 520, sign: -1 },
    { pane: el.agentSidebar, edge: "left-edge", cssVar: "--agent-w", lsKey: "lumetto.agentW", def: 350, min: 280, max: 520, sign: -1 },
  ];
  for (const sp of specs) {
    if (!sp.pane) continue;
    const saved = Number(localStorage.getItem(sp.lsKey));
    if (Number.isFinite(saved) && saved >= sp.min && saved <= sp.max) {
      el.workspace.style.setProperty(sp.cssVar, `${saved}px`);
    }
    if (sp.pane.querySelector(`.pane-resizer.${sp.edge}`)) continue;
    const handle = document.createElement("div");
    handle.className = `pane-resizer ${sp.edge}`;
    handle.setAttribute("role", "separator");
    handle.setAttribute("aria-orientation", "vertical");
    handle.setAttribute("aria-label", "Resize column");
    handle.title = "Drag to resize · Double-click to reset";
    sp.pane.appendChild(handle);

    handle.addEventListener("dblclick", () => {
      el.workspace.style.setProperty(sp.cssVar, `${sp.def}px`);
      try { localStorage.removeItem(sp.lsKey); } catch { /* ignore */ }
    });
    handle.addEventListener("pointerdown", (e) => {
      if (e.button !== 0 || window.matchMedia("(max-width: 780px)").matches) return;
      e.preventDefault();
      handle.setPointerCapture(e.pointerId);
      handle.classList.add("is-resizing");
      const startX = e.clientX;
      const startW = sp.pane.getBoundingClientRect().width;
      const onMove = (ev) => {
        const next = Math.max(sp.min, Math.min(sp.max, Math.round(startW + (ev.clientX - startX) * sp.sign)));
        el.workspace.style.setProperty(sp.cssVar, `${next}px`);
      };
      const onUp = (ev) => {
        handle.classList.remove("is-resizing");
        handle.releasePointerCapture(ev.pointerId);
        handle.removeEventListener("pointermove", onMove);
        handle.removeEventListener("pointerup", onUp);
        const cur = Math.round(sp.pane.getBoundingClientRect().width);
        try { localStorage.setItem(sp.lsKey, String(cur)); } catch { /* ignore */ }
      };
      handle.addEventListener("pointermove", onMove);
      handle.addEventListener("pointerup", onUp);
    });
  }
}

function handleOpenShortcuts() {
  openShortcutsDrawer();
}

function openShortcutsDrawer() {
  const rows = [
    ["Cmd/Ctrl + K", "Quick capture"],
    ["N or C", "New event"],
    ["O", "New Work Out of Office"],
    ["F or ⌘K", "Search events/tasks/notes & jump to date"],
    ["L", "Toggle Lamp Focus (next 3 hours)"],
    ["G", "Got Time? availability finder"],
    ["S or /", "Search Markdown Vault"],
    ["A", "Toggle Assistant sidebar"],
    ["T", "Jump to Today"],
    ["1 / 3 / 5 / 7", "Switch day view (D=1, W=7)"],
    ["[ / ]", "Page backward / forward by range"],
    ["J / K or ← / →", "Shift by 1 day"],
    ["\\", "Toggle left sidebar"],
    [".", "Toggle tasks rail"],
    ["R", "Force refresh calendars & tasks"],
    ["?", "Show keyboard shortcuts"],
    ["Esc", "Close active drawer or panel"],
  ];
  el.drawerTitle.textContent = "Keyboard shortcuts";
  el.drawerBody.innerHTML = `
    <div class="shortcuts-list">
      ${rows.map(([key, label]) => `
        <div class="shortcut-row" style="display:flex;align-items:center;justify-content:space-between;gap:12px;padding:7px 2px;border-bottom:1px solid var(--border)">
          <span style="font-size:13px;color:var(--text-primary)">${esc(label)}</span>
          <kbd style="font-family:var(--font-mono);font-size:11px;padding:2px 7px;border-radius:5px;border:1px solid var(--border-strong);background:var(--bg-surface);color:var(--text-secondary);white-space:nowrap">${esc(key)}</kbd>
        </div>
      `).join("")}
    </div>
  `;
  showDrawer();
}

function openOmnibar(defaultType = "quick") {
  state.captureType = defaultType;
  setOmnibarError("");
  el.omnibar.querySelectorAll("[data-cap-type]").forEach((b) => {
    b.classList.toggle("active", b.getAttribute("data-cap-type") === defaultType);
  });
  renderOmnibarFields(el.omnibarFields, defaultType, {
    reminderLists: state.data?.reminders?.lists || [],
    boards: state.data?.trello?.boards || [],
    writableCalendars: getWritableGoogleCalendars(),
    defaultAccount: state.defaultAccount,
    defaultMinutes: state.defaultMinutes,
    defaultReminderList: state.defaultReminderList,
    defaultWorkCalendar: state.defaultWorkCalendar,
    defaultPersonalCalendar: state.defaultPersonalCalendar,
    defaultTrelloList: state.defaultTrelloList,
  });
  wireQuickCapturePreview();
  if (!el.omnibar.open) el.omnibar.showModal();
  setTimeout(() => el.omnibar.querySelector("#obTitle")?.focus(), 20);
}

function scrollCalendarToHour(openHour) {
  if (openHour < 0) {
    scrollCalendarToNow();
    return;
  }
  const bodyScroll = el.calendarMount?.querySelector(".cal-body-scroll");
  if (!bodyScroll) return;
  const clamped = Math.max(state.firstHour, Math.min(state.lastHour - 1, openHour));
  const targetTop = Math.max(0, (clamped - state.firstHour) * state.hourHeight);
  const reduced = window.matchMedia?.("(prefers-reduced-motion: reduce)")?.matches;
  bodyScroll.scrollTo({ top: targetTop, behavior: reduced ? "auto" : "smooth" });
}

function scrollCalendarToNow() {
  const bodyScroll = el.calendarMount?.querySelector(".cal-body-scroll");
  if (!bodyScroll) return;
  const now = new Date();
  const hour = now.getHours() + now.getMinutes() / 60;
  if (hour >= state.firstHour && hour <= state.lastHour) {
    const targetTop = Math.max(0, (hour - state.firstHour - 1.5) * state.hourHeight);
    const reduced = window.matchMedia?.("(prefers-reduced-motion: reduce)")?.matches;
    bodyScroll.scrollTo({ top: targetTop, behavior: reduced ? "auto" : "smooth" });
  }
}

function navigateCalendar(newAnchor, { newDayCount = null, scrollToNow = false } = {}) {
  state.anchorDate = new Date(newAnchor.getFullYear(), newAnchor.getMonth(), newAnchor.getDate(), 0, 0, 0);
  state.miniCalMonth = new Date(state.anchorDate.getFullYear(), state.anchorDate.getMonth(), 1);
  if (newDayCount !== null) {
    const n = Math.max(1, Math.min(14, Number(newDayCount) || 7));
    state.dayCount = n;
    localStorage.setItem("lumetto.dayCount", String(n));
  }
  if (!state.data) {
    loadData();
    return;
  }
  renderAll();
  if (scrollToNow) scrollCalendarToNow();
  const visStart = state.anchorDate.getTime();
  const visEnd = addDays(state.anchorDate, state.dayCount).getTime();
  if (!isRangeLoaded(visStart, visEnd)) {
    fetchCalendarWindow();
  }
}

function setDayCount(count) {
  navigateCalendar(state.anchorDate, { newDayCount: count });
  setLocalPref("layout", "dayCount", state.dayCount);
}

async function handleEdgeShift(deltaDays) {
  state.anchorDate = addDays(state.anchorDate, deltaDays);
  state.miniCalMonth = new Date(state.anchorDate.getFullYear(), state.anchorDate.getMonth(), 1);
  renderAll({ skipTasksRail: true });
  const visStart = state.anchorDate.getTime();
  const visEnd = addDays(state.anchorDate, state.dayCount).getTime();
  const padMs = 24 * 3600 * 1000;
  if (!isRangeLoaded(visStart - padMs, visEnd + padMs)) {
    fetchCalendarWindow({ skipTasksRail: true });
  }
}

async function fetchCalendarWindow({ skipTasksRail = false } = {}) {
  if (!state.data) return;
  const seq = ++state.calendarFetchSeq;
  setCalendarLoading(true);
  const fetchStart = addDays(state.anchorDate, -3);
  const fetchEnd = addDays(state.anchorDate, state.dayCount + 7);
  try {
    const res = await api.getCalendarEvents(fetchStart.toISOString(), fetchEnd.toISOString());
    if (seq !== state.calendarFetchSeq) return;
    const evKey = (ev) => `${ev.account}:${ev.calendarId || "primary"}:${ev.id}`;
    const merged = new Map();
    for (const ev of state.data.calendar?.events || []) merged.set(evKey(ev), ev);
    const incomingEvents = res.events || [];
    for (const ev of incomingEvents) merged.set(evKey(ev), ev);
    const icIncoming = incomingEvents.filter((ev) => ev.account === "icloud");
    const icErr = res.errors?.icloud || null;
    if (!icErr && icIncoming.length) {
      const prevMap = new Map(state.lastIcloudEvents.map((ev) => [evKey(ev), ev]));
      for (const ev of icIncoming) prevMap.set(evKey(ev), ev);
      state.lastIcloudEvents = Array.from(prevMap.values());
    } else if (icErr && !icIncoming.length && state.lastIcloudEvents.length) {
      for (const ev of state.lastIcloudEvents) merged.set(evKey(ev), ev);
    }
    state.data.calendar.events = Array.from(merged.values());
    const nextErrors = { ...(state.data.calendar.errors || {}) };
    if (icErr) nextErrors.icloud = icErr;
    else delete nextErrors.icloud;
    state.data.calendar.errors = nextErrors;
    state.loadedWindows.push({ startMs: fetchStart.getTime(), endMs: fetchEnd.getTime() });
    setCalendarLoading(false);
    renderAll({ skipTasksRail });
  } catch (err) {
    if (seq === state.calendarFetchSeq) {
      setCalendarLoading(false);
      if (!skipTasksRail) toast(err.message, { type: "error" });
    }
  }
}

let overviewFetchSeq = 0;
let overviewEtagWindow = null;

async function loadData(forceRefresh = false) {
  const seq = ++overviewFetchSeq;
  setCalendarLoading(true);
  const fetchStart = addDays(state.anchorDate, -3);
  const fetchEnd = addDays(state.anchorDate, state.dayCount + 7);
  const winKey = `${fetchStart.toISOString()}|${fetchEnd.toISOString()}`;
  if (overviewEtagWindow !== winKey) {
    state.overviewEtag = null;
    overviewEtagWindow = winKey;
  }
  try {
    const res = await api.getOverview(
      state.dayCount,
      forceRefresh,
      fetchStart.toISOString(),
      fetchEnd.toISOString(),
      forceRefresh ? null : state.overviewEtag
    );
    if (seq !== overviewFetchSeq) return;
    if (res.etag) state.overviewEtag = res.etag;
    if (!res.notModified) {
      const incoming = res.data;
      const incomingEvents = incoming?.calendar?.events || [];
      const icErr = incoming?.calendar?.errors?.icloud || null;
      const icIncoming = incomingEvents.filter((ev) => ev.account === "icloud");
      if (!icErr && icIncoming.length) {
        state.lastIcloudEvents = icIncoming;
      } else if (icErr && !icIncoming.length && state.lastIcloudEvents.length && incoming?.calendar) {
        incoming.calendar.events = [...incomingEvents, ...state.lastIcloudEvents];
      }
      state.data = incoming;
      state.loadedWindows = [{ startMs: fetchStart.getTime(), endMs: fetchEnd.getTime() }];
      state.lastSyncedAt = new Date();
      renderAll();
    } else if (forceRefresh) {
      state.lastSyncedAt = new Date();
      renderSidebarSync(state.data?.status);
    }
  } catch (err) {
    if (seq === overviewFetchSeq) {
      if (!state.data) {
        const isAuth = err?.status === 401;
        const msg = isAuth
          ? "Your session expired. Reload to sign in again."
          : (err?.message || "Could not load your schedule and tasks.");
        if (el.calendarMount) {
          el.calendarMount.innerHTML = `
            <div class="error-state-card" role="alert">
              <strong>Couldn't load your calendar</strong>
              <p>${esc(msg)}</p>
              <div class="error-state-actions">
                ${isAuth
                  ? `<button type="button" class="btn-primary" data-init-reload>Reload to sign in</button>`
                  : `<button type="button" class="btn-primary" data-init-retry>Retry</button>`}
              </div>
            </div>
          `;
          el.calendarMount.querySelector("[data-init-retry]")?.addEventListener("click", () => loadData(true));
          el.calendarMount.querySelector("[data-init-reload]")?.addEventListener("click", () => window.location.reload());
        }
        if (el.railBody) {
          el.railBody.innerHTML = `
            <div class="error-state-card" role="alert" style="margin:10px">
              <strong>Tasks unavailable</strong>
              <p>${esc(msg)}</p>
              <div class="error-state-actions">
                ${isAuth
                  ? `<button type="button" class="btn-primary" data-init-reload>Reload</button>`
                  : `<button type="button" class="btn-primary" data-init-retry>Retry</button>`}
              </div>
            </div>
          `;
          el.railBody.querySelector("[data-init-retry]")?.addEventListener("click", () => loadData(true));
          el.railBody.querySelector("[data-init-reload]")?.addEventListener("click", () => window.location.reload());
        }
        if (el.capacityPill) el.capacityPill.textContent = "Offline";
      } else {
        toast(err.message, { type: "error" });
      }
    }
  } finally {
    if (seq === overviewFetchSeq) setCalendarLoading(false);
  }
}

async function forceRefresh({ showFeedback = true } = {}) {
  try {
    await Promise.all([loadCalendarsList(true), loadData(true)]);
    if (showFeedback) toast("Refreshed calendars & tasks");
  } catch (err) {
    if (showFeedback) toast(humanizeError(err?.message), { type: "error" });
  }
}

function bindEvents() {
  document.getElementById("prevRangeBtn").addEventListener("click", () => {
    navigateCalendar(addDays(state.anchorDate, -state.dayCount));
  });
  document.getElementById("nextRangeBtn").addEventListener("click", () => {
    navigateCalendar(addDays(state.anchorDate, state.dayCount));
  });
  document.getElementById("todayBtn").addEventListener("click", () => {
    navigateCalendar(startOfToday(), { scrollToNow: true });
  });

  document.querySelectorAll("[data-day-count]").forEach((btn) => {
    btn.addEventListener("click", () => setDayCount(btn.getAttribute("data-day-count")));
  });
  el.rangeHeading?.addEventListener("click", (e) => toggleDateJumpPopover(e.currentTarget));
  document.getElementById("searchJumpBtn")?.addEventListener("click", () => handleOpenSearchJump());
  document.getElementById("lampFocusBtn")?.addEventListener("click", () => toggleLampFocus());
  document.getElementById("topbarMoreBtn")?.addEventListener("click", (e) => {
    const r = e.currentTarget.getBoundingClientRect();
    showContextMenu(r.left, r.bottom + 6, [
      {
        label: "More day counts",
        children: [2, 4, 10, 14].map((d) => ({
          label: `${d} days`,
          checked: state.dayCount === d,
          onClick: () => setDayCount(d),
        })),
      },
      { divider: true },
      { label: "Out of Office", hint: "O", onClick: () => openEventEditor(null, { initialType: "outOfOffice", initialAccount: "work" }) },
      { label: "Got Time?", hint: "G", onClick: () => handleOpenGotTime() },
      { divider: true },
      { label: "Manage calendars…", onClick: () => handleOpenCalendarManager() },
      { label: "Keyboard shortcuts", hint: "?", onClick: () => openShortcutsDrawer() },
    ]);
  });

  document.querySelectorAll("[data-source-toggle]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const k = btn.getAttribute("data-source-toggle");
      state.visibleSources[k] = !state.visibleSources[k];
      renderAll();
    });
  });

  document.querySelectorAll("[data-rail-source]").forEach((btn) => {
    btn.addEventListener("click", () => {
      state.railSource = btn.getAttribute("data-rail-source");
      document.querySelectorAll("[data-rail-source]").forEach((b) => {
        const on = b === btn;
        b.classList.toggle("active", on);
        b.setAttribute("aria-pressed", String(on));
      });
      renderTasksRailOnly();
    });
  });

  let railSearchTimer = null;
  el.railSearchInput.addEventListener("input", () => {
    state.railSearch = el.railSearchInput.value;
    updateFilterToggleState();
    clearTimeout(railSearchTimer);
    railSearchTimer = setTimeout(() => renderTasksRailOnly(), 100);
  });
  el.railScopeSelect.addEventListener("change", () => {
    state.railScope = el.railScopeSelect.value;
    updateFilterToggleState();
    renderTasksRailOnly();
  });
  el.undatedOnlyToggle?.addEventListener("change", () => {
    state.undatedOnly = el.undatedOnlyToggle.checked;
    updateFilterToggleState();
    renderTasksRailOnly();
  });
  el.showDoneToggle.addEventListener("change", () => {
    state.showDone = el.showDoneToggle.checked;
    setLocalPref("layout", "showDone", state.showDone);
    updateFilterToggleState();
    renderAll();
  });
  el.railFilterToggleBtn?.addEventListener("click", () => {
    const show = Boolean(el.railFiltersWrap?.hidden);
    if (el.railFiltersWrap) el.railFiltersWrap.hidden = !show;
    el.railFilterToggleBtn.setAttribute("aria-expanded", String(show));
    if (show) setTimeout(() => el.railSearchInput?.focus(), 20);
  });

  el.railQuickAddForm.addEventListener("submit", async (e) => {
    e.preventDefault();
    const title = el.railQuickAddInput.value.trim();
    if (!title) return;
    const submitBtn = el.railQuickAddForm.querySelector('button[type="submit"]');
    if (submitBtn?.disabled) return;
    if (submitBtn) submitBtn.disabled = true;
    const kind = el.railAddKind.value;
    try {
      if (kind === "reminder") {
        const listId = state.railScope.startsWith("rem:") ? state.railScope.slice(4) : resolveDefaultReminderListId();
        await api.createReminder({ title, listId, due: null });
        toast(`Added reminder "${title}"`);
      } else {
        const boards = state.data?.trello?.boards || [];
        let listId = null;
        if (state.railScope.startsWith("list:")) listId = state.railScope.slice(5);
        else if (state.railScope.startsWith("board:")) {
          const b = boards.find((x) => x.id === state.railScope.slice(6));
          listId = b?.lists?.[0]?.id || null;
        } else {
          listId = boards[0]?.lists?.[0]?.id || null;
        }
        if (!listId) {
          toast("No Trello list available — configure Trello first.", { type: "error" });
          return;
        }
        await api.createCard({ name: title, listId });
        toast(`Added card "${title}"`);
      }
      el.railQuickAddInput.value = "";
      await loadData();
    } catch (err) {
      toast(err.message, { type: "error" });
    } finally {
      if (submitBtn) submitBtn.disabled = false;
    }
  });

  const mobileTabBtns = Array.from(document.querySelectorAll("[data-mobile-pane]"));
  const activateMobilePane = (btn) => {
    const target = btn.getAttribute("data-mobile-pane");
    closeMobileDrawers();
    mobileTabBtns.forEach((b) => {
      const on = b === btn;
      b.classList.toggle("active", on);
      b.setAttribute("aria-selected", String(on));
    });
    document.getElementById("calendarPane").classList.toggle("active-mobile", target === "calendar");
    el.tasksRail?.classList.toggle("active-mobile", target === "tasks");
    el.leftSidebar?.classList.toggle("active-mobile", target === "sidebar");
    el.agentSidebar?.classList.toggle("active-mobile", target === "agent");
    if (el.agentSidebar) {
      el.agentSidebar.hidden = !(target === "agent" || (state.agentOpen && !window.matchMedia("(max-width: 780px)").matches));
    }
    if (target === "agent" && agentController && !agentController.hasLoaded()) {
      agentController.refresh();
    }
  };
  mobileTabBtns.forEach((btn, idx) => {
    btn.addEventListener("click", () => activateMobilePane(btn));
    btn.addEventListener("keydown", (e) => {
      if (e.key !== "ArrowRight" && e.key !== "ArrowLeft") return;
      e.preventDefault();
      const next = mobileTabBtns[(idx + (e.key === "ArrowRight" ? 1 : -1) + mobileTabBtns.length) % mobileTabBtns.length];
      activateMobilePane(next);
      next.focus();
    });
  });
  document.getElementById("mobileSettingsBtn")?.addEventListener("click", () => handleOpenConnections());

  document.getElementById("brandHomeBtn")?.addEventListener("click", () => {
    navigateCalendar(startOfToday(), { scrollToNow: true });
  });
  document.getElementById("railCalBtn")?.addEventListener("click", () => {
    if (!el.drawer.hidden) {
      requestCloseDrawer();
      return;
    }
    state.leftOpen = !state.leftOpen;
    localStorage.setItem("lumetto.leftOpen", state.leftOpen ? "1" : "0");
    renderTopControls();
  });
  document.getElementById("openVaultBtn")?.addEventListener("click", () => handleOpenVault());
  document.getElementById("organizeDayBtn")?.addEventListener("click", () => handleOpenOrganizeDay());
  document.getElementById("mobileVaultBtn")?.addEventListener("click", () => handleOpenVault());
  document.getElementById("openAgentBtn")?.addEventListener("click", () => toggleAgentSidebar());
  const showThemeMenu = (btn) => {
    const r = btn.getBoundingClientRect();
    const opts = [
      ["Paper", "Paper (Warm Light)"],
      ["Brass", "Brass (Warm Dark)"],
      ["Midnight", "Midnight (Deep Navy)"],
      ["Match System", "Match System"],
    ];
    showContextMenu(
      r.right > window.innerWidth / 2 ? r.left : r.right + 6,
      r.right > window.innerWidth / 2 ? r.bottom + 6 : r.top,
      opts.map(([val, label]) => ({
        label,
        checked: state.themePref === val,
        onClick: () => applyTheme(val, { persistPref: true }),
      }))
    );
  };
  document.getElementById("themeToggleBtn")?.addEventListener("click", (e) => showThemeMenu(e.currentTarget));
  document.getElementById("mobileThemeBtn")?.addEventListener("click", (e) => showThemeMenu(e.currentTarget));
  document.getElementById("cmdDockBtn")?.addEventListener("click", () => openOmnibar("quick"));
  const dockKey = document.getElementById("cmdDockKey");
  if (dockKey && !/mac|iphone|ipad|ipod/i.test(navigator.platform || navigator.userAgent)) {
    dockKey.textContent = "Ctrl+K";
  }
  document.addEventListener("dragstart", () => document.body.classList.add("is-dragging"));
  document.addEventListener("dragend", () => document.body.classList.remove("is-dragging"));
  document.addEventListener("drop", () => document.body.classList.remove("is-dragging"));
  document.getElementById("sidebarOooBtn")?.addEventListener("click", () => {
    openEventEditor(null, { initialType: "outOfOffice", initialAccount: "work" });
  });
  document.getElementById("toggleLeftBtn")?.addEventListener("click", () => {
    if (window.matchMedia("(max-width: 960px)").matches) {
      const open = !el.leftSidebar?.classList.contains("mobile-drawer-open");
      el.tasksRail?.classList.remove("mobile-drawer-open");
      el.leftSidebar?.classList.toggle("mobile-drawer-open", open);
      el.scrim.hidden = !open && el.drawer.hidden;
      return;
    }
    state.leftOpen = !state.leftOpen;
    localStorage.setItem("lumetto.leftOpen", state.leftOpen ? "1" : "0");
    renderTopControls();
  });
  document.getElementById("toggleRightBtn")?.addEventListener("click", () => {
    if (window.matchMedia("(max-width: 780px)").matches) {
      const open = !el.tasksRail?.classList.contains("mobile-drawer-open");
      el.leftSidebar?.classList.remove("mobile-drawer-open");
      el.tasksRail?.classList.toggle("mobile-drawer-open", open);
      el.scrim.hidden = !open && el.drawer.hidden;
      return;
    }
    state.rightOpen = !state.rightOpen;
    if (state.rightOpen && window.innerWidth <= 1240 && state.agentOpen) {
      state.agentOpen = false;
      localStorage.setItem("lumetto.agentOpen", "0");
    }
    localStorage.setItem("lumetto.rightOpen", state.rightOpen ? "1" : "0");
    renderTopControls();
  });
  document.getElementById("manageCalendarsBtn")?.addEventListener("click", () => handleOpenCalendarManager());
  document.getElementById("openShortcutsBtn")?.addEventListener("click", () => openShortcutsDrawer());
  el.refreshBtn.addEventListener("click", () => forceRefresh({ showFeedback: true }));
  document.getElementById("openConnectionsBtn").addEventListener("click", () => handleOpenConnections());
  document.getElementById("sidebarSyncBtn")?.addEventListener("click", () => handleOpenConnections());
  document.getElementById("drawerCloseBtn").addEventListener("click", () => requestCloseDrawer());
  el.scrim.addEventListener("click", () => {
    closeMobileDrawers();
    requestCloseDrawer();
  });
  document.getElementById("quickAddBtn").addEventListener("click", () => openOmnibar("quick"));

  el.omnibar.querySelectorAll("[data-cap-type]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const next = btn.getAttribute("data-cap-type");
      if (next === state.captureType) return;
      const curTitle = el.omnibarFields.querySelector("#obTitle")?.value.trim() || "";
      if (curTitle && !(state.captureType === "ooo" && curTitle === "Out of Office")) {
        const discard = await confirmDialog({
          title: "Switch capture type?",
          message: "Switching tabs will clear what you've typed.",
          confirmLabel: "Switch",
          cancelLabel: "Keep editing",
          danger: true,
        });
        if (!discard) return;
      }
      state.captureType = next;
      setOmnibarError("");
      el.omnibar.querySelectorAll("[data-cap-type]").forEach((b) => b.classList.toggle("active", b === btn));
      renderOmnibarFields(el.omnibarFields, state.captureType, {
        reminderLists: state.data?.reminders?.lists || [],
        boards: state.data?.trello?.boards || [],
        writableCalendars: getWritableGoogleCalendars(),
        defaultAccount: state.defaultAccount,
        defaultMinutes: state.defaultMinutes,
        defaultReminderList: state.defaultReminderList,
        defaultWorkCalendar: state.defaultWorkCalendar,
        defaultPersonalCalendar: state.defaultPersonalCalendar,
        defaultTrelloList: state.defaultTrelloList,
      });
      wireQuickCapturePreview();
      setTimeout(() => el.omnibar.querySelector("#obTitle")?.focus(), 10);
    });
  });
  document.getElementById("omnibarCancelBtn").addEventListener("click", () => {
    setOmnibarError("");
    el.omnibar.close();
  });
  el.omnibarForm.addEventListener("input", () => setOmnibarError(""));
  el.omnibarForm.addEventListener("submit", async (e) => {
    e.preventDefault();
    setOmnibarError("");
    const title = el.omnibarFields.querySelector("#obTitle")?.value.trim();
    if (!title) {
      setOmnibarError("Enter a title to save.");
      return;
    }
    const submitBtn = el.omnibarForm.querySelector('button[type="submit"]');
    if (submitBtn?.disabled) return;
    if (submitBtn) submitBtn.disabled = true;
    try {
      if (state.captureType === "quick") {
        const res = await api.runCapture(
          title,
          lastQuickCaptureTarget.account || state.defaultAccount,
          lastQuickCaptureTarget.listId || null,
          lastQuickCaptureTarget.calendarId || null
        );
        toast(`Captured: ${res.parsed?.title || title} (${res.parsed?.summary || res.parsed?.kind})`);
      } else if (state.captureType === "ooo") {
        const sVal = el.omnibarFields.querySelector("#obStart").value;
        const eVal = el.omnibarFields.querySelector("#obEnd").value;
        if (!sVal || !eVal || eVal < sVal) {
          setOmnibarError("End date must be on or after start date.");
          return;
        }
        await api.createEvent(
          {
            account: "work",
            summary: title,
            start: sVal,
            end: eVal,
            allDay: true,
            eventType: "outOfOffice",
            outOfOfficeProperties: {
              autoDeclineMode: el.omnibarFields.querySelector("#obDeclineMode").value,
              declineMessage: el.omnibarFields.querySelector("#obDeclineMsg").value.trim() || "Declined because I am out of office.",
            },
          }
        );
        toast("Work Out of Office set");
      } else if (state.captureType === "reminder") {
        const dueRaw = el.omnibarFields.querySelector("#obDue")?.value;
        await api.createReminder(
          {
            title,
            listId: el.omnibarFields.querySelector("#obList")?.value || null,
            due: dueRaw ? new Date(dueRaw).toISOString() : null,
          }
        );
        toast("Reminder saved");
      } else if (state.captureType === "card") {
        const listId = el.omnibarFields.querySelector("#obList")?.value;
        if (!listId) {
          setOmnibarError("Select a Trello list (connect Trello in Settings if none appear).");
          return;
        }
        const dueRaw = el.omnibarFields.querySelector("#obDue")?.value;
        await api.createCard(
          {
            name: title,
            listId,
            due: dueRaw ? new Date(dueRaw).toISOString() : null,
          }
        );
        toast("Trello card created");
      } else {
        const ad = Boolean(el.omnibarFields.querySelector("#obAllDay")?.checked);
        const sVal = el.omnibarFields.querySelector("#obStart").value;
        const eVal = el.omnibarFields.querySelector("#obEnd").value;
        if (ad) {
          if (!sVal || !eVal || eVal < sVal) {
            setOmnibarError("End date must be on or after start date.");
            return;
          }
        } else {
          const sMs = new Date(sVal).getTime();
          const eMs = new Date(eVal).getTime();
          if (Number.isNaN(sMs) || Number.isNaN(eMs) || eMs <= sMs) {
            setOmnibarError("End time must be after start time.");
            return;
          }
        }
        const acctRaw = el.omnibarFields.querySelector("#obAcct").value || "personal::primary";
        const sep = acctRaw.indexOf("::");
        const acct = sep >= 0 ? acctRaw.slice(0, sep) : acctRaw;
        const calId = sep >= 0 ? acctRaw.slice(sep + 2) : "primary";
        const endDateExcl = ad
          ? (() => {
              const [y, m, d] = eVal.split("-").map(Number);
              const next = new Date(y, m - 1, d + 1);
              return `${next.getFullYear()}-${String(next.getMonth() + 1).padStart(2, "0")}-${String(next.getDate()).padStart(2, "0")}`;
            })()
          : new Date(eVal).toISOString();
        await api.createEvent(
          {
            account: acct,
            calendarId: calId || "primary",
            summary: title,
            location: el.omnibarFields.querySelector("#obLoc").value.trim(),
            start: ad ? sVal : new Date(sVal).toISOString(),
            end: endDateExcl,
            allDay: ad,
            eventType: "default",
          }
        );
        toast("Event created");
      }
      el.omnibar.close();
      await loadData();
    } catch (err) {
      setOmnibarError(err.message || "Could not save item. Please try again.");
    } finally {
      if (submitBtn) submitBtn.disabled = false;
    }
  });

  window.addEventListener("keydown", (e) => {
    const tag = e.target.tagName;
    const typing = tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || Boolean(e.target?.isContentEditable);
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "k") {
      e.preventDefault();
      handleOpenSearchJump();
      return;
    }
    if (e.key === "Escape") {
      if (activeDateJumpPopover) {
        closeDateJumpPopover();
        return;
      }
      if (el.omnibar?.open || document.getElementById("confirmDialog")?.open) return;
      closeMobileDrawers();
      if (!el.drawer.hidden) requestCloseDrawer();
      return;
    }
    if (typing || e.metaKey || e.ctrlKey || e.altKey || el.omnibar?.open) return;
    const k = e.key.toLowerCase();
    if (k === "n" || k === "c") {
      e.preventDefault();
      openOmnibar("event");
    } else if (k === "f") {
      e.preventDefault();
      handleOpenSearchJump();
    } else if (k === "l") {
      e.preventDefault();
      toggleLampFocus();
    } else if (k === "g") {
      e.preventDefault();
      handleOpenGotTime();
    } else if (k === "o") {
      e.preventDefault();
      openEventEditor(null, { initialType: "outOfOffice", initialAccount: "work" });
    } else if (k === "s" || e.key === "/") {
      e.preventDefault();
      handleOpenVault();
    } else if (k === "a") {
      e.preventDefault();
      toggleAgentSidebar();
    } else if (k === "r") {
      e.preventDefault();
      forceRefresh({ showFeedback: true });
    } else if (k === "t") {
      navigateCalendar(startOfToday(), { scrollToNow: true });
    } else if (k === "1" || k === "d") {
      setDayCount(1);
    } else if (k === "3") {
      setDayCount(3);
    } else if (k === "5") {
      setDayCount(5);
    } else if (k === "7" || k === "w") {
      setDayCount(7);
    } else if (e.key === "\\") {
      state.leftOpen = !state.leftOpen;
      localStorage.setItem("lumetto.leftOpen", state.leftOpen ? "1" : "0");
      renderTopControls();
    } else if (e.key === ".") {
      state.rightOpen = !state.rightOpen;
      if (state.rightOpen && window.innerWidth <= 1240 && state.agentOpen) {
        state.agentOpen = false;
        localStorage.setItem("lumetto.agentOpen", "0");
      }
      localStorage.setItem("lumetto.rightOpen", state.rightOpen ? "1" : "0");
      renderTopControls();
    } else if (e.key === "[" || (e.shiftKey && e.key === "ArrowLeft")) {
      navigateCalendar(addDays(state.anchorDate, -state.dayCount));
    } else if (e.key === "]" || (e.shiftKey && e.key === "ArrowRight")) {
      navigateCalendar(addDays(state.anchorDate, state.dayCount));
    } else if (e.key === "?") {
      e.preventDefault();
      openShortcutsDrawer();
    } else if (k === "j" || e.key === "ArrowRight") {
      handleEdgeShift(1);
    } else if (k === "k" || e.key === "ArrowLeft") {
      handleEdgeShift(-1);
    }
  });
}

const params = new URLSearchParams(window.location.search);
if (params.get("connected")) {
  const conn = params.get("connected");
  toast(conn === "granola" ? "Connected Granola" : `Connected Google Calendar (${conn})`);
  history.replaceState({}, "", "/");
}
if (params.get("auth_error")) {
  toast(`OAuth error: ${params.get("auth_error")}`, { type: "error" });
  history.replaceState({}, "", "/");
}

const agentController = el.agentSidebar
  ? createAgentSidebar({
      mountEl: el.agentSidebar,
      onOpenSettings: () => handleOpenConnections(),
      onActionApplied: async (act) => {
        toast(`${act.label} applied`);
        await loadData(true);
      },
      onClose: () => toggleAgentSidebar(false),
      onChatCleared: (undo) => {
        toast("Started a new chat", { undoLabel: "Undo", onUndo: undo });
      },
      getContext: () => ({
        visibleStart: state.anchorDate.toISOString().slice(0, 10),
        visibleEnd: addDays(state.anchorDate, state.dayCount).toISOString().slice(0, 10),
        selectedDate: state.anchorDate.toISOString().slice(0, 10),
      }),
    })
  : null;

async function handleAiPrepEvent(ev) {
  if (!ev || !agentController) return;
  if (agentController.isBusy()) {
    toast("Assistant is busy — wait for the current reply to finish.");
    return;
  }
  if (!el.drawer.hidden) closeDrawer();
  if (window.matchMedia("(max-width: 780px)").matches) {
    closeMobileDrawers();
    document.querySelectorAll("[data-mobile-pane]").forEach((b) => {
      b.classList.toggle("active", b.getAttribute("data-mobile-pane") === "agent");
    });
    document.getElementById("calendarPane")?.classList.remove("active-mobile");
    el.tasksRail?.classList.remove("active-mobile");
    el.leftSidebar?.classList.remove("active-mobile");
    if (el.agentSidebar) {
      el.agentSidebar.hidden = false;
      el.agentSidebar.classList.add("active-mobile");
    }
  } else {
    toggleAgentSidebar(true);
  }
  const title = (ev.summary || "Untitled meeting").trim();
  const rawStart = String(ev.start || "");
  const datePart = /^\d{4}-\d{2}-\d{2}/.test(rawStart) ? rawStart.slice(0, 10) : state.anchorDate.toISOString().slice(0, 10);
  const account = ev.account === "personal" ? "personal" : "work";
  const meta = [`Event: ${title}`, `Date: ${datePart}`];
  if (ev.start) meta.push(`Start: ${ev.start}`);
  if (ev.end) meta.push(`End: ${ev.end}`);
  meta.push(`Account: ${account}`);
  if ((ev.account === "work" || ev.account === "personal") && ev.id) {
    meta.push(`event_id: ${ev.id}`);
  }
  if (ev.location) meta.push(`Location: ${ev.location}`);
  if (Array.isArray(ev.attendees) && ev.attendees.length) {
    const names = ev.attendees
      .slice(0, 10)
      .map((a) => a.name || a.email || "")
      .filter(Boolean)
      .join(", ");
    if (names) meta.push(`Attendees: ${names}`);
  }
  if (ev.description) {
    const desc = String(ev.description).replace(/\s+/g, " ").trim().slice(0, 400);
    if (desc) meta.push(`Description: ${desc}`);
  }
  const prompt = [
    "Prepare an Obsidian meeting prep note for this calendar event:",
    ...meta,
    "",
    "Gather relevant context from my Obsidian vault, tasks, and recent emails, then call propose_create_prep_note to draft a brief, scannable meeting prep note (~150–250 words, no frontmatter or H1): one-line header (`<Topic>: <day>, <start–end>, with <first names>`) and `Goal: <one sentence>`, a short numbered agenda (3–6 items, 1–2 sentences each with time estimates and key questions folded inline), and an optional condensed `Good to know:` bullet list (2–4 short bullets max) at the bottom. Do NOT add separate Context, Key Questions, or speculative pre-meeting Action Items sections. Pin it to this event.",
  ].join("\n");
  await agentController.runPrompt(prompt);
}

function toggleAgentSidebar(force) {
  const next = typeof force === "boolean" ? force : !state.agentOpen;
  state.agentOpen = next;
  localStorage.setItem("lumetto.agentOpen", next ? "1" : "0");
  if (next && window.innerWidth < 1360 && state.rightOpen) {
    state.rightOpen = false;
    localStorage.setItem("lumetto.rightOpen", "0");
  }
  if (!next && window.matchMedia("(max-width: 780px)").matches) {
    document.querySelectorAll("[data-mobile-pane]").forEach((b) => {
      b.classList.toggle("active", b.getAttribute("data-mobile-pane") === "calendar");
    });
    document.getElementById("calendarPane")?.classList.add("active-mobile");
    el.tasksRail?.classList.remove("active-mobile");
    el.leftSidebar?.classList.remove("active-mobile");
    el.agentSidebar?.classList.remove("active-mobile");
  }
  renderTopControls();
  if (next && agentController) {
    if (!agentController.hasLoaded()) agentController.refresh();
    setTimeout(() => agentController.focusInput(), 40);
  }
}

agentController?.init();
if (state.agentOpen && agentController) agentController.refresh();

let sseRefreshTimer = null;
let sseConnected = false;
let sseHadDisconnect = false;
let pendingBackgroundSync = false;
function connectEventStream() {
  if (typeof EventSource === "undefined") return;
  try {
    const es = new EventSource("/api/v1/stream");
    es.onopen = () => {
      sseConnected = true;
      if (sseHadDisconnect) {
        sseHadDisconnect = false;
        if (document.hidden) {
          pendingBackgroundSync = true;
        } else {
          loadData(false);
        }
        syncInitialPreferences();
      }
    };
    es.onerror = () => {
      sseConnected = false;
      sseHadDisconnect = true;
    };
    es.addEventListener("sync", () => {
      if (Date.now() - getLastWriteAt() < 1500) return;
      if (document.hidden) {
        pendingBackgroundSync = true;
        return;
      }
      clearTimeout(sseRefreshTimer);
      sseRefreshTimer = setTimeout(() => {
        if (!getExternalDrag()) loadData(false);
      }, 600);
    });
    es.addEventListener("obsidian-usage", () => {
      if (state.vaultUsageSync) syncVaultUsage({ enabled: true });
    });
    es.addEventListener("preferences", async (e) => {
      try {
        const msg = JSON.parse(e.data || "{}");
        const groups = Array.isArray(msg.groups) ? msg.groups : [];
        const interested = groups.filter((g) => state.prefSync[g]);
        if (!interested.length) return;
        const res = await api.getPreferences({ groups: interested, since: state.prefVersion });
        const changed = applyIncomingPrefItems(res.items, new Set(interested));
        if (typeof res.version === "number" && res.version > state.prefVersion) {
          state.prefVersion = res.version;
          saveLocalPrefsState();
        }
        if (changed) renderAll();
      } catch { /* ignore malformed SSE frame */ }
    });
  } catch {
    sseConnected = false;
  }
}

window.matchMedia?.("(prefers-color-scheme: dark)")?.addEventListener?.("change", () => {
  if (state.themePref === "Match System") applyTheme("Match System");
});

let resizeRenderTimer = null;
window.addEventListener("resize", () => {
  clearTimeout(resizeRenderTimer);
  resizeRenderTimer = setTimeout(() => {
    if (state.data && !getExternalDrag()) renderAll({ skipTasksRail: true });
  }, 120);
});

function syncContextModeButtons() {
  document.querySelectorAll("[data-ctx-mode]").forEach((btn) => {
    const on = btn.getAttribute("data-ctx-mode") === state.contextMode;
    btn.classList.toggle("active", on);
    btn.setAttribute("aria-pressed", String(on));
  });
}

function setContextMode(next) {
  if (!["all", "work", "focus", "home"].includes(next)) return;
  state.contextMode = next;
  try { localStorage.setItem("lumetto.contextMode", next); } catch { /* ignore */ }
  syncContextModeButtons();
  setLocalPref("newItems", "contextMode", next);
  renderAll();
}

document.querySelectorAll("[data-ctx-mode]").forEach((btn) => {
  btn.addEventListener("click", () => setContextMode(btn.getAttribute("data-ctx-mode")));
});

function checkUpcomingMeetingAlerts() {
  if (!state.alertsEnabled || typeof window === "undefined" || !("Notification" in window) || Notification.permission !== "granted") return;
  const events = state.data?.calendar?.events || [];
  if (!events.length) return;
  let fired = {};
  try { fired = JSON.parse(sessionStorage.getItem("lumetto.firedAlerts") || "{}"); } catch { fired = {}; }
  const now = Date.now();
  const leadMs = state.alertsLead * 60000;
  let changed = false;
  for (const ev of events) {
    if (ev.allDay || ev.myResponse === "declined" || isEventHidden(ev)) continue;
    if (!isCalendarShown(ev.account, ev.calendarId || "primary", ev.calendarName || "")) continue;
    const calKey = `${ev.account || "personal"}/${ev.calendarId || "primary"}`;
    if (state.mutedCalendars?.[calKey]) continue;
    const s = parseDate(ev.start);
    if (!s) continue;
    const startMs = s.getTime();
    const diff = startMs - now;
    if (diff < -60000 || diff > leadMs + 30000) continue;
    const alertId = `${calKey}:${ev.id}:${ev.start}:${state.alertsLead}`;
    if (fired[alertId]) continue;
    fired[alertId] = now;
    changed = true;
    const mins = Math.max(0, Math.round(diff / 60000));
    const when = mins === 0 ? "Starting now" : `Starts in ${mins} min`;
    const body = [when, ev.location || "", ev.calendarName || ""].filter(Boolean).join(" · ");
    try {
      const n = new Notification(ev.summary || "Upcoming event", { body, tag: alertId });
      n.onclick = () => {
        window.focus();
        const url = extractMeetingUrl(ev);
        if (url) window.open(url, "_blank", "noopener,noreferrer");
        else openEventEditor(ev);
        n.close();
      };
    } catch { /* ignore notification errors */ }
  }
  if (changed) {
    try { sessionStorage.setItem("lumetto.firedAlerts", JSON.stringify(fired)); } catch { /* ignore */ }
  }
}

setInterval(checkUpcomingMeetingAlerts, 30000);

applyTheme(state.themePref);
syncContextModeButtons();
updateFilterToggleState();
initPaneResizers();
bindEvents();
(() => {
  const img = document.getElementById("brandAvatarImg");
  const fallback = document.getElementById("brandMarkFallback");
  if (!img || !fallback) return;
  const showAvatar = () => {
    img.hidden = false;
    fallback.hidden = true;
  };
  const showFallback = () => {
    img.hidden = true;
    fallback.hidden = false;
  };
  img.addEventListener("load", showAvatar);
  img.addEventListener("error", showFallback);
  if (img.complete) {
    if (img.naturalWidth > 0) showAvatar();
    else showFallback();
  }
})();
renderTopControls();
loadCalendarsList(false);
syncInitialPreferences();
syncVaultUsage({ enabled: state.vaultUsageSync });
loadData().then(() => maybeShowWhatsNew());
connectEventStream();
document.addEventListener("visibilitychange", () => {
  if (document.hidden) return;
  const res = updateCalendarNowLine(el.calendarMount);
  renderMeetingJoinBar();
  if ((pendingBackgroundSync || res?.dayChanged) && !getExternalDrag()) {
    pendingBackgroundSync = false;
    loadData(false);
  }
});
setInterval(() => {
  if (document.hidden) return;
  const res = updateCalendarNowLine(el.calendarMount);
  renderMeetingJoinBar();
  if (res?.dayChanged && !getExternalDrag()) loadData(false);
}, 60000);
setInterval(() => {
  if (document.hidden) {
    if (!sseConnected) pendingBackgroundSync = true;
    return;
  }
  if (!sseConnected) loadData(false);
}, 120000);
