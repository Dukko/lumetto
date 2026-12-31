import { esc, getMeetingInfo, safeHref } from "./calendar.js";
import { getIconEntry, normalizeIconKey, resolveIconSymbol, searchIconGroups } from "./icons.js";
import { mountObsidianSection } from "./obsidian.js";

export function confirmDialog({
  title = "Confirm action",
  message = "Are you sure?",
  confirmLabel = "Confirm",
  cancelLabel = "Cancel",
  danger = true,
} = {}) {
  const dlg = document.getElementById("confirmDialog");
  if (!dlg || typeof dlg.showModal !== "function") {
    return Promise.resolve(window.confirm(message));
  }
  const titleEl = dlg.querySelector("#confirmDialogTitle");
  const msgEl = dlg.querySelector("#confirmDialogMsg");
  const okBtn = dlg.querySelector("#confirmOkBtn");
  const allBtn = dlg.querySelector("#confirmAllBtn");
  const cancelBtn = dlg.querySelector("#confirmCancelBtn");
  if (titleEl) titleEl.textContent = title;
  if (msgEl) msgEl.textContent = message;
  if (okBtn) {
    okBtn.textContent = confirmLabel;
    okBtn.value = "confirm";
    okBtn.className = danger ? "btn-danger" : "btn-primary";
  }
  if (allBtn) allBtn.hidden = true;
  if (cancelBtn) cancelBtn.textContent = cancelLabel;

  return new Promise((resolve) => {
    const finish = () => {
      dlg.removeEventListener("close", onClose);
      dlg.removeEventListener("click", onBackdrop);
      resolve(dlg.returnValue === "confirm");
    };
    const onClose = () => finish();
    const onBackdrop = (e) => {
      if (e.target === dlg) {
        dlg.close("cancel");
      }
    };
    dlg.returnValue = "cancel";
    dlg.addEventListener("close", onClose);
    dlg.addEventListener("click", onBackdrop);
    dlg.showModal();
    setTimeout(() => cancelBtn?.focus(), 0);
  });
}

function isRecurringEvent(ev) {
  return Boolean(
    (ev?.recurringEventId && String(ev.recurringEventId).trim()) ||
    /_\d{8}(?:T\d{6}Z)?$/.test(String(ev?.id || ""))
  );
}

export function confirmDeleteEvent(ev) {
  const title = ev?.summary || "this event";
  if (!isRecurringEvent(ev)) {
    return confirmDialog({
      title: "Delete event?",
      message: `Permanently delete "${title}"?`,
      confirmLabel: "Delete event",
      danger: true,
    }).then((ok) => (ok ? "this" : null));
  }
  const dlg = document.getElementById("confirmDialog");
  const allBtn = dlg?.querySelector("#confirmAllBtn");
  if (!dlg || typeof dlg.showModal !== "function" || !allBtn) {
    const deleteAll = window.confirm(`"${title}" is part of a recurring series.\n\nOK = delete entire series\nCancel = keep event`);
    return Promise.resolve(deleteAll ? "all" : null);
  }
  const titleEl = dlg.querySelector("#confirmDialogTitle");
  const msgEl = dlg.querySelector("#confirmDialogMsg");
  const okBtn = dlg.querySelector("#confirmOkBtn");
  const cancelBtn = dlg.querySelector("#confirmCancelBtn");
  if (titleEl) titleEl.textContent = "Delete recurring event?";
  if (msgEl) msgEl.textContent = `"${title}" is part of a recurring series. Delete just this event or the entire series?`;
  if (okBtn) {
    okBtn.textContent = "Delete this event";
    okBtn.value = "this";
    okBtn.className = "btn-ghost danger";
  }
  allBtn.hidden = false;
  allBtn.textContent = "Delete entire series";
  allBtn.value = "all";
  allBtn.className = "btn-danger";
  if (cancelBtn) cancelBtn.textContent = "Cancel";

  return new Promise((resolve) => {
    const finish = () => {
      dlg.removeEventListener("close", onClose);
      dlg.removeEventListener("click", onBackdrop);
      const val = dlg.returnValue;
      allBtn.hidden = true;
      if (okBtn) {
        okBtn.value = "confirm";
        okBtn.className = "btn-danger";
      }
      resolve(val === "this" || val === "all" ? val : null);
    };
    const onClose = () => finish();
    const onBackdrop = (e) => {
      if (e.target === dlg) dlg.close("cancel");
    };
    dlg.returnValue = "cancel";
    dlg.addEventListener("close", onClose);
    dlg.addEventListener("click", onBackdrop);
    dlg.showModal();
    setTimeout(() => cancelBtn?.focus(), 0);
  });
}

function captureFormSnapshot(root) {
  if (!root) return "";
  const controls = Array.from(root.querySelectorAll("input, select, textarea"));
  return controls
    .filter((el) => el.id && el.type !== "search" && !el.hasAttribute("data-ignore-dirty"))
    .map((el) => `${el.id}=${el.type === "checkbox" || el.type === "radio" ? el.checked : el.value}`)
    .join("\u0001");
}

function toLocalDateTimeInput(iso) {
  if (!iso) return "";
  const dt = new Date(iso);
  if (Number.isNaN(dt.getTime())) return "";
  const pad = (n) => String(n).padStart(2, "0");
  return `${dt.getFullYear()}-${pad(dt.getMonth() + 1)}-${pad(dt.getDate())}T${pad(dt.getHours())}:${pad(dt.getMinutes())}`;
}

function toLocalDateInput(iso) {
  if (!iso) return "";
  if (/^\d{4}-\d{2}-\d{2}$/.test(iso)) return iso;
  const dt = new Date(iso);
  if (Number.isNaN(dt.getTime())) return "";
  const pad = (n) => String(n).padStart(2, "0");
  return `${dt.getFullYear()}-${pad(dt.getMonth() + 1)}-${pad(dt.getDate())}`;
}

function shiftLocalDateStr(dateStr, deltaDays) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(dateStr)) return dateStr;
  const [y, m, d] = dateStr.split("-").map(Number);
  const dt = new Date(y, m - 1, d + deltaDays, 0, 0, 0);
  const pad = (n) => String(n).padStart(2, "0");
  return `${dt.getFullYear()}-${pad(dt.getMonth() + 1)}-${pad(dt.getDate())}`;
}

function exclusiveToInclusiveDateInput(startIso, endIso) {
  const sStr = toLocalDateInput(startIso);
  const eStr = toLocalDateInput(endIso);
  if (!eStr) return sStr;
  if (sStr && eStr > sStr) return shiftLocalDateStr(eStr, -1);
  return eStr;
}

function inclusiveToExclusiveDate(startStr, endStr) {
  const target = endStr && (!startStr || endStr >= startStr) ? endStr : startStr;
  return target ? shiftLocalDateStr(target, 1) : endStr;
}

function parseLocalDateTimeMs(val) {
  const m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})/.exec(String(val || "").trim());
  if (!m) return NaN;
  const [, y, mo, d, hh, mm] = m.map(Number);
  return new Date(y, mo - 1, d, hh, mm, 0, 0).getTime();
}

function parseLocalDateUtcMs(val) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(val || "").trim());
  if (!m) return NaN;
  const [, y, mo, d] = m.map(Number);
  return Date.UTC(y, mo - 1, d);
}

function bindLinkedStartEnd(startEl, endEl, { isAllDay = false } = {}) {
  if (!startEl || !endEl) return;
  if (isAllDay) {
    const s0 = parseLocalDateUtcMs(startEl.value);
    const e0 = parseLocalDateUtcMs(endEl.value);
    let spanDays = Number.isFinite(s0) && Number.isFinite(e0) && e0 >= s0
      ? Math.round((e0 - s0) / 86400000)
      : 0;
    const syncSpan = () => {
      const s = parseLocalDateUtcMs(startEl.value);
      const e = parseLocalDateUtcMs(endEl.value);
      if (Number.isFinite(s) && Number.isFinite(e) && e >= s) {
        spanDays = Math.round((e - s) / 86400000);
        startEl.closest("form")?.querySelector("#evFormErr")?.remove();
      }
    };
    const shiftEnd = () => {
      if (/^\d{4}-\d{2}-\d{2}$/.test(startEl.value)) {
        endEl.value = shiftLocalDateStr(startEl.value, spanDays);
        startEl.closest("form")?.querySelector("#evFormErr")?.remove();
      }
    };
    endEl.addEventListener("input", syncSpan);
    endEl.addEventListener("change", syncSpan);
    startEl.addEventListener("input", shiftEnd);
    startEl.addEventListener("change", shiftEnd);
    return;
  }

  const s0 = parseLocalDateTimeMs(startEl.value);
  const e0 = parseLocalDateTimeMs(endEl.value);
  let durationMs = Number.isFinite(s0) && Number.isFinite(e0) && e0 > s0
    ? e0 - s0
    : 60 * 60000;
  const syncDuration = () => {
    const s = parseLocalDateTimeMs(startEl.value);
    const e = parseLocalDateTimeMs(endEl.value);
    if (Number.isFinite(s) && Number.isFinite(e) && e > s) {
      durationMs = e - s;
      startEl.closest("form")?.querySelector("#evFormErr")?.remove();
    }
  };
  const shiftEnd = () => {
    const nextStart = parseLocalDateTimeMs(startEl.value);
    if (!Number.isFinite(nextStart)) return;
    endEl.value = toLocalDateTimeInput(new Date(nextStart + durationMs).toISOString());
    startEl.closest("form")?.querySelector("#evFormErr")?.remove();
  };
  endEl.addEventListener("input", syncDuration);
  endEl.addEventListener("change", syncDuration);
  startEl.addEventListener("input", shiftEnd);
  startEl.addEventListener("change", shiftEnd);
}

function defaultStartEnd(defaultMinutes = 60) {
  const s = new Date();
  s.setMinutes(s.getMinutes() < 30 ? 30 : 60, 0, 0);
  const mins = Math.max(15, Math.min(240, Number(defaultMinutes) || 60));
  const e = new Date(s.getTime() + mins * 60 * 1000);
  return [toLocalDateTimeInput(s.toISOString()), toLocalDateTimeInput(e.toISOString())];
}

function todayDateStr() {
  return toLocalDateInput(new Date().toISOString());
}

export function openEventDrawer({ titleEl, bodyEl, event, groupEvents = null, isEventHidden = () => false, getEventColor = () => null, iconPrefs = {}, onSetIcon = null, defaultMinutes = 60, writableCalendars = [], onDuplicate = null, onCopyToCalendar = null, linkedCard = null, linkedTimeblock = null, initialType = "default", initialAccount = null, initialAllDay = null, initialStart = null, initialEnd = null, initialSummary = "", initialNote = "", hiddenTaskLists = [], onOrganizeWindow = null, onApplyOrganizeWindow = null, onOpenObsidianNote, onFindObsidianPin, onCreatedPrepNote, onAiPrepNote, onScheduleSlot, onObsidianError, onOpenLinkedCard, onCompleteTimeblock, onRsvp, onHide, onUnhide, onSave, onDelete, onClose }) {
  const isNew = !event;
  const members = !isNew && Array.isArray(groupEvents) && groupEvents.length > 1 ? groupEvents : (event ? [event] : []);
  let activeIdx = 0;
  let drawerTab = "event";
  let currentType = event ? (event.eventType || "default") : initialType;
  let isAllDay = event ? Boolean(event.allDay) : (initialAllDay !== null ? Boolean(initialAllDay) : currentType === "outOfOffice");
  let rsvpScope = "this";
  let rsvpBusy = false;
  let iconPickerOpen = false;
  let iconQuery = "";
  let localIconPrefs = { ...(iconPrefs || {}) };
  let draft = null;
  let mountedObsidianKey = "";
  let mountedObsidianNode = null;

  const captureDraft = () => {
    const form = bodyEl.querySelector("#evForm");
    if (!form) return;
    draft = {
      summary: form.querySelector("#evSummary")?.value ?? null,
      account: form.querySelector("#evAccount")?.value ?? null,
      location: form.querySelector("#evLocation")?.value ?? null,
      start: form.querySelector("#evStart")?.value ?? null,
      end: form.querySelector("#evEnd")?.value ?? null,
      desc: form.querySelector("#evDesc")?.value ?? null,
      oooMode: form.querySelector("#oooMode")?.value ?? null,
      oooMessage: form.querySelector("#oooMessage")?.value ?? null,
    };
  };

  const [defS, defE] = defaultStartEnd(defaultMinutes);
  const memberColor = (m) => getEventColor?.(m) || (m.account === "work" ? "var(--work)" : m.account === "icloud" ? "var(--icloud)" : "var(--personal)");

  const renderForm = () => {
    const curEvent = isNew ? null : (members[activeIdx] || event);
    const baseStart = curEvent?.start || initialStart || defS;
    const baseEnd = curEvent?.end || initialEnd || defE;
    const baseAccount = draft?.account || curEvent?.account || initialAccount || (currentType === "outOfOffice" ? "work" : "personal");
    const readOnly = Boolean(curEvent?.readOnly);
    const curHidden = !isNew && Boolean(isEventHidden?.(curEvent));
    const oooProps = curEvent?.outOfOfficeProperties || {};
    const autoDecline = draft?.oooMode || oooProps.autoDeclineMode || "declineAllConflictingInvitations";
    const declineMessage = draft?.oooMessage !== null && draft?.oooMessage !== undefined ? draft.oooMessage : (oooProps.declineMessage || "Declined because I am out of office.");
    const isOoo = currentType === "outOfOffice";
    const canPlanTab = isNew && !readOnly && !isAllDay && Boolean(onOrganizeWindow) && Boolean(onApplyOrganizeWindow);
    const modeTabsHtml = canPlanTab
      ? `<div class="seg" role="tablist" aria-label="Drawer mode" style="align-self:flex-start">
          <button type="button" role="tab" aria-selected="${drawerTab === "event"}" class="seg-btn ${drawerTab === "event" ? "active" : ""}" data-ev-mode="event">Create event</button>
          <button type="button" role="tab" aria-selected="${drawerTab === "plan"}" class="seg-btn ${drawerTab === "plan" ? "active" : ""}" data-ev-mode="plan">Plan tasks</button>
        </div>`
      : "";
    const rawStartVal = isAllDay ? toLocalDateInput(baseStart) || todayDateStr() : toLocalDateTimeInput(baseStart) || defS;
    const rawEndVal = isAllDay ? (!isNew ? exclusiveToInclusiveDateInput(baseStart, baseEnd) : toLocalDateInput(baseEnd)) || todayDateStr() : toLocalDateTimeInput(baseEnd) || defE;
    const dateStartVal = draft?.start && (isAllDay ? /^\d{4}-\d{2}-\d{2}$/.test(draft.start) : draft.start.includes("T")) ? draft.start : rawStartVal;
    const dateEndVal = draft?.end && (isAllDay ? /^\d{4}-\d{2}-\d{2}$/.test(draft.end) : draft.end.includes("T")) ? draft.end : rawEndVal;
    if (canPlanTab && drawerTab === "plan") {
      titleEl.textContent = "Plan tasks in slot";
      bodyEl.innerHTML = `${modeTabsHtml}<div id="evPlanTasksMount"></div>`;
      bodyEl.querySelectorAll("[data-ev-mode]").forEach((btn) => {
        btn.addEventListener("click", () => {
          const next = btn.getAttribute("data-ev-mode");
          if (next === drawerTab) return;
          drawerTab = next;
          renderForm();
        });
      });
      mountOrganizePlanner(bodyEl.querySelector("#evPlanTasksMount"), {
        windowMode: true,
        initialStart: dateStartVal,
        initialEnd: dateEndVal,
        defaultAccount: baseAccount === "personal" ? "personal" : "work",
        writableCalendars,
        hiddenTaskLists,
        onPlan: onOrganizeWindow,
        onApply: onApplyOrganizeWindow,
        onClose,
      });
      return;
    }
    titleEl.textContent = isNew ? (isOoo ? "New Work Out of Office" : "New calendar event") : (curEvent.summary || "Event");
    const defaultTitle = draft?.summary !== null && draft?.summary !== undefined
      ? draft.summary
      : (isNew ? (initialSummary || (isOoo ? "Out of Office" : "")) : (curEvent.summary || ""));
    const defaultLocation = draft?.location !== null && draft?.location !== undefined ? draft.location : (curEvent?.location || "");
    const defaultDesc = draft?.desc !== null && draft?.desc !== undefined ? draft.desc : (curEvent?.description || "");
    const meetInfo = curEvent && !isOoo ? getMeetingInfo(curEvent) : null;
    const canRsvp = !isNew && !isOoo && Boolean(curEvent?.myResponse) && curEvent.account !== "icloud" && curEvent.source !== "disconnected" && !readOnly;
    const attendees = !isNew && !isOoo && Array.isArray(curEvent?.attendees) ? curEvent.attendees : [];
    const rsvpStatusMeta = {
      needsAction: ["needs-action", "Awaiting reply"],
      accepted: ["accepted", "Going"],
      tentative: ["tentative", "Maybe"],
      declined: ["declined", "Declined"],
    };
    const [statusCls, statusLabel] = rsvpStatusMeta[curEvent?.myResponse] || ["needs-action", "Invited"];
    const organizerLabel = curEvent?.organizer?.name || curEvent?.organizer?.email || "";
    const guestIcon = {
      accepted: `<svg width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="20 6 9 17 4 12"/></svg>`,
      tentative: `<svg width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/><path d="M9.5 9.5a2.5 2.5 0 0 1 5 0c0 1.5-2.5 2-2.5 3.5"/><circle cx="12" cy="17" r="0.7" fill="currentColor"/></svg>`,
      declined: `<svg width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><line x1="18" y1="6" x2="6" y2="18"/><line x1="6" y1="6" x2="18" y2="18"/></svg>`,
      needsAction: `<svg width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="9"/></svg>`,
    };
    const guestHtml = attendees.length
      ? `<div class="rsvp-guests">
          ${attendees.slice(0, 8).map((a) => {
            const st = a.responseStatus || "needsAction";
            const label = a.name || a.email || "Guest";
            return `<div class="rsvp-guest ${esc(st)}"><span class="rsvp-guest-mark" aria-hidden="true">${guestIcon[st] || guestIcon.needsAction}</span><span class="rsvp-guest-name">${esc(label)}${a.self ? " (you)" : ""}</span></div>`;
          }).join("")}
          ${attendees.length > 8 ? `<div class="rsvp-guest-more tnum">+${attendees.length - 8} more</div>` : ""}
        </div>`
      : "";
    const rsvpHtml = canRsvp
      ? `<div class="rsvp-card">
          <div class="rsvp-head">
            <span class="rsvp-title">Going?</span>
            <span class="rsvp-status-pill ${statusCls}">${statusLabel}</span>
          </div>
          ${organizerLabel ? `<div class="rsvp-organizer">Organizer: ${esc(organizerLabel)}</div>` : ""}
          <div class="rsvp-actions" role="group" aria-label="RSVP response">
            <button type="button" class="rsvp-btn yes ${curEvent.myResponse === "accepted" ? "active" : ""}" data-rsvp="accepted" aria-pressed="${curEvent.myResponse === "accepted"}" ${rsvpBusy ? "disabled" : ""}>Yes</button>
            <button type="button" class="rsvp-btn maybe ${curEvent.myResponse === "tentative" ? "active" : ""}" data-rsvp="tentative" aria-pressed="${curEvent.myResponse === "tentative"}" ${rsvpBusy ? "disabled" : ""}>Maybe</button>
            <button type="button" class="rsvp-btn no ${curEvent.myResponse === "declined" ? "active" : ""}" data-rsvp="declined" aria-pressed="${curEvent.myResponse === "declined"}" ${rsvpBusy ? "disabled" : ""}>No</button>
          </div>
          ${curEvent.recurringEventId ? `
          <div class="rsvp-scope" role="group" aria-label="RSVP scope">
            <button type="button" class="rsvp-scope-btn ${rsvpScope === "this" ? "active" : ""}" data-rsvp-scope="this" aria-pressed="${rsvpScope === "this"}" ${rsvpBusy ? "disabled" : ""}>This event</button>
            <button type="button" class="rsvp-scope-btn ${rsvpScope === "all" ? "active" : ""}" data-rsvp-scope="all" aria-pressed="${rsvpScope === "all"}" ${rsvpBusy ? "disabled" : ""}>All events</button>
          </div>` : ""}
          ${guestHtml}
        </div>`
      : guestHtml
        ? `<div class="rsvp-card">${organizerLabel ? `<div class="rsvp-organizer">Organizer: ${esc(organizerLabel)}</div>` : ""}${guestHtml}</div>`
        : "";

    const multiCalHtml = members.length > 1
      ? `<div class="ev-cal-tabs-wrap">
          <div class="ev-cal-tabs-head">Appears in <span class="tnum">${members.length}</span> calendars</div>
          <div class="ev-cal-tabs" role="tablist" aria-label="Calendar copies">
            ${members.map((m, idx) => {
              const acctTag = m.account === "work" ? "Work" : m.account === "icloud" ? "iCloud" : "Personal";
              const label = m.calendarName || acctTag;
              return `<button type="button" role="tab" aria-selected="${idx === activeIdx}" class="ev-cal-tab ${idx === activeIdx ? "active" : ""}" data-cal-tab-idx="${idx}" title="${esc(label)} (${acctTag})">
                <span class="ev-cal-tab-dot" style="background:${esc(memberColor(m))}" aria-hidden="true"></span>
                <span class="ev-cal-tab-name">${esc(label)}</span>
                <span class="ev-cal-tab-acct">${acctTag}</span>
              </button>`;
            }).join("")}
          </div>
          ${!curHidden && onHide ? `<button type="button" class="ev-cal-hide-single" id="evHideSingleBtn">Hide only from ${esc(curEvent.calendarName || curEvent.account)}</button>` : ""}
        </div>`
      : "";

    const leftActionsHtml = !isNew
      ? `<div class="drawer-actions-left">
          ${curHidden
            ? (onUnhide ? `<button type="button" class="btn-ghost" id="evUnhideBtn">Unhide</button>` : "")
            : `${onHide ? `<button type="button" class="btn-ghost" id="evHideBtn">${members.length > 1 ? `Hide (${members.length})` : "Hide"}</button>` : ""}
               ${onHide && curEvent.recurringEventId ? `<button type="button" class="btn-ghost" id="evHideSeriesBtn" title="Hide all occurrences of this recurring event">Hide series</button>` : ""}`}
          ${!readOnly ? `<button type="button" class="btn-danger" id="evDeleteBtn">Delete</button>` : ""}
        </div>`
      : "";

    bodyEl.innerHTML = `
      ${modeTabsHtml}
      ${multiCalHtml}
      ${curHidden ? `<div class="notice-banner"><span>This event is hidden from your calendar view. It still exists on your calendar.</span></div>` : ""}
      ${meetInfo ? `
      <div class="meet-join-card">
        <a class="btn-primary meet-join-primary" href="${esc(meetInfo.url)}" target="_blank" rel="noopener noreferrer">
          <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polygon points="23 7 16 12 23 17 23 7"/><rect x="1" y="5" width="15" height="14" rx="2"/></svg>
          <span>${esc(meetInfo.label)}</span>
        </a>
        ${meetInfo.host ? `<span class="meet-join-host">${esc(meetInfo.host)}</span>` : ""}
        <button type="button" class="btn-ghost meet-copy-btn" id="evCopyMeetBtn">Copy link</button>
      </div>` : ""}
      ${rsvpHtml}
      ${linkedTimeblock?.cardId ? `
      <div class="tb-linked-strip">
        <div class="tb-linked-meta">
          <span class="kind-pill trello">Linked card</span>
          <strong>${esc(linkedCard?.name || linkedTimeblock.cardName || "Trello card")}</strong>
          ${linkedCard?.checkTotal ? `<span class="tnum">${linkedCard.checkDone || 0}/${linkedCard.checkTotal}</span>` : ""}
        </div>
        <div class="obs-action-btns">
          ${linkedCard ? `<button type="button" class="pane-action" id="tbOpenCardBtn">Open</button>` : ""}
          ${linkedTimeblock.completed || linkedCard?.dueComplete ? `<span class="status-tag live">Done</span>` : `<button type="button" class="pane-action" id="tbCompleteBtn">Mark done</button>`}
        </div>
      </div>` : (linkedTimeblock && (linkedTimeblock.source === "reminder" || linkedTimeblock.reminderId || linkedTimeblock.reminderTitle) ? `
      <div class="tb-linked-strip">
        <div class="tb-linked-meta">
          <span class="kind-pill reminder">Linked reminder</span>
          <strong>${esc(linkedTimeblock.reminderTitle || linkedTimeblock.summary || "Reminder")}</strong>
        </div>
      </div>` : "")}
      ${initialNote ? `<div class="notice-banner"><span>${esc(initialNote)}</span></div>` : ""}
      ${readOnly ? (curEvent?.source === "disconnected"
        ? `<div class="notice-banner"><strong>Read-only event</strong><span>Connect Google Calendar for ${esc(baseAccount === "work" ? "Work" : "Personal")} in Settings to edit or delete this event.</span></div>`
        : curEvent?.source === "skykeep"
          ? `<div class="notice-banner"><strong>Read-only via SkyKeep</strong><span>${esc(curEvent?.calendarName || "iCloud")} events are read-only in the web UI (SkyKeep CLI does not support editing or deleting calendar events).</span></div>`
          : curEvent?.source === "eventkit"
            ? `<div class="notice-banner"><strong>Read-only calendar</strong><span>iCloud calendars via EventKit are read-only in the web app.</span></div>`
            : `<div class="notice-banner"><strong>Read-only calendar</strong><span>${esc(curEvent?.calendarName || "This calendar")} does not grant edit access, so this event cannot be edited, dragged, or deleted.</span></div>`) : ""}
      ${isNew && !readOnly ? `
      <div class="seg" role="group" aria-label="Event type" style="align-self:flex-start">
        <button type="button" class="seg-btn ${!isOoo ? "active" : ""}" data-ev-type="default" aria-pressed="${!isOoo}">Standard Event</button>
        <button type="button" class="seg-btn ${isOoo ? "active" : ""}" data-ev-type="outOfOffice" aria-pressed="${isOoo}">Out of Office (Work)</button>
      </div>` : ""}
      ${isOoo ? `<div class="notice-banner"><span>Creates a Google Workspace <strong>Out of Office</strong> block on your Work calendar that can automatically decline conflicting meetings.</span></div>` : ""}
      <form id="evForm" class="field" style="gap:12px">
        <div class="field">
          <label for="evSummary">Title</label>
          <input id="evSummary" type="text" required value="${esc(defaultTitle)}" ${readOnly ? "disabled" : ""}>
        </div>
        <div class="field-row">
          <div class="field">
            <label for="evAccount">Calendar</label>
            <select id="evAccount" ${!isNew || readOnly || isOoo ? "disabled" : ""}>
              ${baseAccount === "icloud"
                ? `<option value="icloud::${esc(curEvent?.calendarId || "icloud")}" selected>iCloud (${esc(curEvent?.calendarName || "Calendar")})</option>`
                : isOoo
                  ? `<option value="work::primary" selected>Work</option>`
                  : renderWritableCalendarOptions(writableCalendars, baseAccount, { selectedCalendarId: curEvent?.calendarId || "primary" })}
            </select>
          </div>
          <div class="field" style="justify-content:flex-end;padding-bottom:6px">
            <label class="checkbox-line">
              <input id="evAllDay" type="checkbox" ${isAllDay ? "checked" : ""} ${readOnly ? "disabled" : ""}>
              <span>${isOoo ? "Full day(s)" : "All-day"}</span>
            </label>
          </div>
        </div>
        ${!isOoo ? `
        <div class="field">
          <label for="evLocation">Location</label>
          <input id="evLocation" type="text" value="${esc(defaultLocation)}" ${readOnly ? "disabled" : ""}>
        </div>` : ""}
        <div class="field-row">
          <div class="field">
            <label for="evStart">${isAllDay ? "Start date" : "Start"}</label>
            <input id="evStart" type="${isAllDay ? "date" : "datetime-local"}" required value="${esc(dateStartVal)}" ${readOnly ? "disabled" : ""}>
          </div>
          <div class="field">
            <label for="evEnd">${isAllDay ? "End date (inclusive)" : "End"}</label>
            <input id="evEnd" type="${isAllDay ? "date" : "datetime-local"}" required value="${esc(dateEndVal)}" ${readOnly ? "disabled" : ""}>
          </div>
        </div>
        ${isOoo ? `
        <div class="field">
          <label for="oooMode">Auto-decline meetings</label>
          <select id="oooMode" ${readOnly ? "disabled" : ""}>
            <option value="declineAllConflictingInvitations" ${autoDecline === "declineAllConflictingInvitations" ? "selected" : ""}>Decline new &amp; existing meetings</option>
            <option value="declineOnlyNewConflictingInvitations" ${autoDecline === "declineOnlyNewConflictingInvitations" ? "selected" : ""}>Only decline new invitations</option>
            <option value="declineNone" ${autoDecline === "declineNone" ? "selected" : ""}>Do not auto-decline</option>
          </select>
        </div>
        <div class="field">
          <label for="oooMessage">Decline message</label>
          <textarea id="oooMessage" ${readOnly ? "disabled" : ""}>${esc(declineMessage)}</textarea>
        </div>` : `
        <div class="field">
          <label for="evDesc">Notes</label>
          <textarea id="evDesc" ${readOnly ? "disabled" : ""}>${esc(defaultDesc)}</textarea>
        </div>`}
        <div class="drawer-actions">
          ${leftActionsHtml}
          <div class="drawer-actions-right">
            <button type="button" class="btn-ghost" id="evCancelBtn">Close</button>
            ${readOnly ? "" : `<button type="submit" class="btn-primary">${isNew ? (isOoo ? "Set Out of Office" : "Create event") : "Save changes"}</button>`}
          </div>
        </div>
      </form>
      ${!isNew && (onDuplicate || onCopyToCalendar) ? (() => {
        const curCalId = curEvent.calendarId || "primary";
        const otherCals = (writableCalendars || []).filter(
          (c) => !(c.account === curEvent.account && (c.id || "primary") === curCalId)
        );
        const workCals = otherCals.filter((c) => c.account === "work");
        const perCals = otherCals.filter((c) => c.account === "personal");
        const optHtml = (list) =>
          list.map((c) => `<option value="${esc(c.account)}::${esc(c.id)}">${esc(c.name)}</option>`).join("");
        const selectHtml = onCopyToCalendar && otherCals.length
          ? `<div class="ev-copy-dest">
              <select id="evCopyCalSelect" aria-label="Copy to calendar">
                ${workCals.length ? `<optgroup label="Work">${optHtml(workCals)}</optgroup>` : ""}
                ${perCals.length ? `<optgroup label="Personal">${optHtml(perCals)}</optgroup>` : ""}
              </select>
              <button type="button" class="pane-action" id="evCopyCalBtn">Copy</button>
            </div>`
          : "";
        return `
        <div class="ev-copy-bar">
          <div class="ev-copy-btns">
            ${onDuplicate ? `<button type="button" class="pane-action" id="evDuplicateBtn">Duplicate</button>` : ""}
            ${onDuplicate ? `<button type="button" class="pane-action" id="evDuplicateNextBtn" title="Duplicate to next day">+1 day</button>` : ""}
          </div>
          ${selectHtml}
        </div>`;
      })() : ""}
      ${!isNew && !isOoo && onSetIcon ? (() => {
        const curSymbol = resolveIconSymbol(curEvent.summary || "", localIconPrefs);
        const curEntry = getIconEntry(curSymbol);
        const label = curEntry ? curEntry.name : (curSymbol ? "Custom" : "None");
        return `
        <div class="icon-picker-wrap">
          <div class="icon-picker-row">
            <span class="icon-picker-label">Icon</span>
            <button type="button" class="pane-action icon-picker-trigger" id="evIconToggleBtn" aria-expanded="${iconPickerOpen}">
              ${curEntry ? `<span class="ev-title-icon" aria-hidden="true">${curEntry.svg}</span>` : ""}
              <span>${esc(label)}</span>
            </button>
          </div>
          ${iconPickerOpen ? `
          <div class="icon-picker-panel">
            <div class="icon-picker-controls">
              <button type="button" class="pane-action" data-icon-pick="__auto__">Automatic</button>
              <button type="button" class="pane-action" data-icon-pick="">No icon</button>
              <input type="search" id="evIconSearch" aria-label="Search icons" placeholder="Search icons…" value="${esc(iconQuery)}">
            </div>
            <div class="icon-picker-results" id="evIconResults"></div>
          </div>` : ""}
        </div>`;
      })() : ""}
      ${!isNew && !isOoo ? `<div id="evObsidianMount"></div>` : ""}
    `;

    if (!isNew && !isOoo && onSetIcon) {
      const toggleBtn = bodyEl.querySelector("#evIconToggleBtn");
      toggleBtn?.addEventListener("click", () => {
        captureDraft();
        iconPickerOpen = !iconPickerOpen;
        renderForm();
        if (iconPickerOpen) setTimeout(() => bodyEl.querySelector("#evIconSearch")?.focus(), 20);
      });
      const applyIconChoice = (sym) => {
        captureDraft();
        const key = normalizeIconKey(curEvent.summary || "");
        if (!key) return;
        const val = sym === "__auto__" ? null : sym;
        if (val === null) delete localIconPrefs[key];
        else localIconPrefs[key] = val;
        onSetIcon(curEvent.summary || "", val);
        iconPickerOpen = false;
        renderForm();
      };
      const renderIconGrid = () => {
        const mount = bodyEl.querySelector("#evIconResults");
        if (!mount) return;
        const curSym = resolveIconSymbol(curEvent.summary || "", localIconPrefs);
        const groups = searchIconGroups(iconQuery);
        if (!groups.length) {
          mount.innerHTML = `<span class="hint">No icons matching "${esc(iconQuery.trim())}".</span>`;
          return;
        }
        mount.innerHTML = groups.map((g) => `
          <div class="icon-picker-group">
            <div class="obs-subhead">${esc(g.title)}</div>
            <div class="icon-picker-grid">
              ${g.icons.map((ic) => `<button type="button" class="icon-pick-btn ${curSym === ic.symbol ? "active" : ""}" data-icon-pick="${esc(ic.symbol)}" title="${esc(ic.name)}" aria-label="${esc(ic.name)}">${ic.svg}<span>${esc(ic.name)}</span></button>`).join("")}
            </div>
          </div>
        `).join("");
        mount.querySelectorAll("[data-icon-pick]").forEach((btn) => {
          btn.addEventListener("click", () => applyIconChoice(btn.getAttribute("data-icon-pick")));
        });
      };
      bodyEl.querySelectorAll(".icon-picker-controls [data-icon-pick]").forEach((btn) => {
        btn.addEventListener("click", () => applyIconChoice(btn.getAttribute("data-icon-pick")));
      });
      const searchEl = bodyEl.querySelector("#evIconSearch");
      searchEl?.addEventListener("input", () => {
        iconQuery = searchEl.value;
        renderIconGrid();
      });
      if (iconPickerOpen) renderIconGrid();
    }

    bodyEl.querySelectorAll("[data-ev-mode]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const next = btn.getAttribute("data-ev-mode");
        if (next === drawerTab) return;
        captureDraft();
        drawerTab = next;
        renderForm();
      });
    });

    bodyEl.querySelectorAll("[data-cal-tab-idx]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const nextIdx = Number(btn.getAttribute("data-cal-tab-idx"));
        if (!Number.isInteger(nextIdx) || !members[nextIdx]) return;
        draft = null;
        mountedObsidianKey = "";
        mountedObsidianNode = null;
        activeIdx = nextIdx;
        const nextEv = members[activeIdx];
        currentType = nextEv.eventType || "default";
        isAllDay = Boolean(nextEv.allDay);
        rsvpScope = "this";
        renderForm();
      });
    });

    if (!isNew && !isOoo) {
      const itemKey = `event:${curEvent.account}:${curEvent.id}`;
      const mountEl = bodyEl.querySelector("#evObsidianMount");
      if (mountEl) {
        if (mountedObsidianNode && mountedObsidianKey === itemKey) {
          mountEl.replaceWith(mountedObsidianNode);
        } else {
          mountedObsidianKey = itemKey;
          mountedObsidianNode = mountEl;
          mountObsidianSection(mountEl, {
            itemKey,
            title: curEvent.summary || "",
            dateStr: curEvent.start || "",
            account: curEvent.account || "work",
            attendees: Array.isArray(curEvent.attendees)
              ? curEvent.attendees.map((a) => a?.name || a?.email || "").filter(Boolean)
              : [],
            isEvent: true,
            onOpenNote: (path) => onOpenObsidianNote?.(path, { itemKey, label: curEvent.summary || "Event" }),
            onFindPin: () => onFindObsidianPin?.({ itemKey, label: curEvent.summary || "Event" }, curEvent.summary || ""),
            onCreatedPrep: (res) => onCreatedPrepNote?.(res, { itemKey, label: curEvent.summary || "Event" }),
            onAiPrepNote: onAiPrepNote ? () => onAiPrepNote(curEvent) : null,
            onScheduleSlot: onScheduleSlot || null,
            onUnpinError: onObsidianError,
          });
        }
      }
    }

    bodyEl.querySelectorAll("[data-rsvp-scope]").forEach((btn) => {
      btn.addEventListener("click", () => {
        captureDraft();
        rsvpScope = btn.getAttribute("data-rsvp-scope") === "all" ? "all" : "this";
        renderForm();
      });
    });

    bodyEl.querySelectorAll("[data-rsvp]").forEach((btn) => {
      btn.addEventListener("click", async () => {
        if (!onRsvp || rsvpBusy) return;
        captureDraft();
        const resp = btn.getAttribute("data-rsvp");
        rsvpBusy = true;
        renderForm();
        try {
          const updated = await onRsvp(curEvent, resp, rsvpScope);
          if (updated && typeof updated === "object") {
            curEvent.myResponse = updated.myResponse ?? resp;
            if (Array.isArray(updated.attendees)) curEvent.attendees = updated.attendees;
          }
        } finally {
          rsvpBusy = false;
          renderForm();
        }
      });
    });

    bodyEl.querySelectorAll("[data-ev-type]").forEach((btn) => {
      btn.addEventListener("click", () => {
        captureDraft();
        currentType = btn.getAttribute("data-ev-type");
        isAllDay = currentType === "outOfOffice";
        renderForm();
      });
    });

    bodyEl.querySelector("#evAllDay")?.addEventListener("change", (e) => {
      captureDraft();
      isAllDay = e.target.checked;
      renderForm();
    });

    if (!readOnly) {
      bindLinkedStartEnd(
        bodyEl.querySelector("#evStart"),
        bodyEl.querySelector("#evEnd"),
        { isAllDay }
      );
    }

    bodyEl.querySelector("#evCancelBtn").addEventListener("click", onClose);
    bodyEl.querySelector("#evCopyMeetBtn")?.addEventListener("click", async (e) => {
      if (!meetInfo) return;
      const btn = e.currentTarget;
      try {
        await navigator.clipboard.writeText(meetInfo.url);
        btn.textContent = "Copied";
        window.setTimeout(() => {
          if (btn.isConnected) btn.textContent = "Copy link";
        }, 1500);
      } catch {
        btn.textContent = "Failed";
        window.setTimeout(() => {
          if (btn.isConnected) btn.textContent = "Copy link";
        }, 1500);
      }
    });
    bodyEl.querySelector("#evDeleteBtn")?.addEventListener("click", async () => {
      const scope = await confirmDeleteEvent(curEvent);
      if (scope) onDelete(curEvent, scope);
    });
    bodyEl.querySelector("#evDuplicateBtn")?.addEventListener("click", () => onDuplicate?.(curEvent, { shiftDays: 0 }));
    bodyEl.querySelector("#evDuplicateNextBtn")?.addEventListener("click", () => onDuplicate?.(curEvent, { shiftDays: 1 }));
    bodyEl.querySelector("#evCopyCalBtn")?.addEventListener("click", () => {
      const selVal = bodyEl.querySelector("#evCopyCalSelect")?.value || "";
      const sepIdx = selVal.indexOf("::");
      if (sepIdx < 0) return;
      const acct = selVal.slice(0, sepIdx);
      const cid = selVal.slice(sepIdx + 2);
      const target = (writableCalendars || []).find((c) => c.account === acct && (c.id || "primary") === cid);
      if (target) onCopyToCalendar?.(curEvent, target);
    });
    bodyEl.querySelector("#evHideBtn")?.addEventListener("click", () => onHide?.(members.length > 1 ? members : [curEvent], { series: false }));
    bodyEl.querySelector("#evHideSingleBtn")?.addEventListener("click", () => onHide?.([curEvent], { series: false }));
    bodyEl.querySelector("#evHideSeriesBtn")?.addEventListener("click", () => onHide?.([curEvent], { series: true }));
    bodyEl.querySelector("#evUnhideBtn")?.addEventListener("click", () => onUnhide?.(members.length > 1 ? members : [curEvent]));
    bodyEl.querySelector("#tbOpenCardBtn")?.addEventListener("click", () => onOpenLinkedCard?.(linkedCard));
    bodyEl.querySelector("#tbCompleteBtn")?.addEventListener("click", () => onCompleteTimeblock?.(linkedTimeblock.eventKey));
    const evFormEl = bodyEl.querySelector("#evForm");
    if (!readOnly && evFormEl) {
      const snap = captureFormSnapshot(evFormEl);
      bodyEl._lumettoDirtyCheck = () => captureFormSnapshot(bodyEl.querySelector("#evForm")) !== snap;
    } else {
      bodyEl._lumettoDirtyCheck = null;
    }
    const showEvErr = (msg) => {
      let errEl = bodyEl.querySelector("#evFormErr");
      if (!errEl) {
        errEl = document.createElement("div");
        errEl.id = "evFormErr";
        errEl.className = "notice-banner error";
        errEl.setAttribute("role", "alert");
        evFormEl.prepend(errEl);
      }
      errEl.textContent = msg;
    };
    evFormEl.addEventListener("submit", async (e) => {
      e.preventDefault();
      if (readOnly) return;
      const sVal = bodyEl.querySelector("#evStart").value;
      const eVal = bodyEl.querySelector("#evEnd").value;
      if (!isAllDay) {
        const sMs = new Date(sVal).getTime();
        const eMs = new Date(eVal).getTime();
        if (Number.isNaN(sMs) || Number.isNaN(eMs) || eMs <= sMs) {
          bodyEl.querySelector("#evEnd")?.focus();
          showEvErr("End time must be after start time.");
          return;
        }
      } else if (eVal < sVal) {
        bodyEl.querySelector("#evEnd")?.focus();
        showEvErr("End date must be on or after start date.");
        return;
      }
      const submitBtn = bodyEl.querySelector('#evForm button[type="submit"]');
      if (submitBtn?.disabled) return;
      if (submitBtn) submitBtn.disabled = true;
      const acctRaw = isOoo ? "work::primary" : (bodyEl.querySelector("#evAccount")?.value || "personal::primary");
      const sepIdx = acctRaw.indexOf("::");
      const chosenAcct = sepIdx >= 0 ? acctRaw.slice(0, sepIdx) : acctRaw;
      const chosenCalId = sepIdx >= 0 ? acctRaw.slice(sepIdx + 2) : "primary";
      const payload = {
        account: chosenAcct,
        calendarId: chosenCalId || "primary",
        summary: bodyEl.querySelector("#evSummary").value.trim() || (isOoo ? "Out of Office" : "Untitled"),
        start: isAllDay ? sVal : new Date(sVal).toISOString(),
        end: isAllDay ? (isOoo ? eVal : inclusiveToExclusiveDate(sVal, eVal)) : new Date(eVal).toISOString(),
        allDay: isAllDay,
        eventType: currentType,
      };
      if (isOoo) {
        payload.location = "";
        payload.description = "";
        payload.outOfOfficeProperties = {
          autoDeclineMode: bodyEl.querySelector("#oooMode").value,
          declineMessage: bodyEl.querySelector("#oooMessage").value.trim() || "Declined because I am out of office.",
        };
      } else {
        payload.location = bodyEl.querySelector("#evLocation")?.value.trim() || "";
        payload.description = bodyEl.querySelector("#evDesc")?.value.trim() || "";
      }
      try {
        await onSave(payload, curEvent);
      } finally {
        if (submitBtn && submitBtn.isConnected) submitBtn.disabled = false;
      }
    });
  };

  renderForm();
}

function fmtDur(mins) {
  const hrs = Math.floor(mins / 60);
  const rem = mins % 60;
  if (hrs && rem) return `${hrs}h ${rem}m`;
  if (hrs) return `${hrs}h`;
  return `${rem}m`;
}

function toDateOnlyInput(iso) {
  return toLocalDateInput(iso);
}

function renderWritableCalendarOptions(writableCalendars, defaultAccount = "work", { showHours = false, selectedCalendarId = null } = {}) {
  const list = Array.isArray(writableCalendars) ? writableCalendars : [];
  if (!list.length) {
    const workLbl = showHours ? "Work (9–4)" : "Work";
    const perLbl = showHours ? "Personal (8–8)" : "Personal";
    return `<option value="work::primary" ${defaultAccount !== "personal" ? "selected" : ""}>${workLbl}</option>` +
      `<option value="personal::primary" ${defaultAccount === "personal" ? "selected" : ""}>${perLbl}</option>`;
  }
  const work = list.filter((c) => c.account === "work");
  const per = list.filter((c) => c.account === "personal");
  const preferredPool = defaultAccount === "personal" ? per : work;
  const exactMatch = selectedCalendarId
    ? list.find((c) => c.account === defaultAccount && (c.id || "primary") === selectedCalendarId)
    : null;
  const preferred = exactMatch || preferredPool.find((c) => c.primary || c.id === "primary") || preferredPool[0] || list[0];
  const selKey = `${preferred.account}::${preferred.id || "primary"}`;
  const optHtml = (items) =>
    items.map((c) => {
      const id = c.id || "primary";
      const key = `${c.account}::${id}`;
      return `<option value="${esc(key)}" ${key === selKey ? "selected" : ""}>${esc(c.name || id)}</option>`;
    }).join("");
  const workGrp = work.length ? `<optgroup label="Work${showHours ? " (9–4)" : ""}">${optHtml(work)}</optgroup>` : "";
  const perGrp = per.length ? `<optgroup label="Personal${showHours ? " (8–8)" : ""}">${optHtml(per)}</optgroup>` : "";
  return workGrp + perGrp;
}

function parseCalendarChoice(raw) {
  const s = String(raw || "work::primary");
  const idx = s.indexOf("::");
  if (idx === -1) {
    return { account: s === "personal" ? "personal" : "work", calendarId: "primary" };
  }
  const account = s.slice(0, idx) === "personal" ? "personal" : "work";
  const calendarId = s.slice(idx + 2) || "primary";
  return { account, calendarId };
}

function mountChunkScheduler(container, {
  title,
  defaultAccount = "work",
  writableCalendars = [],
  dueIso = null,
  cardId = null,
  reminderId = null,
  onPlanChunks,
  onBookBatch,
  onFindSingleSlot = null,
  onBookSingleSlot = null,
}) {
  if (!container || !onPlanChunks) return;
  let plannedChunks = [];
  let planMeta = null;

  const isCard = Boolean(cardId);
  const dlVal = toDateOnlyInput(dueIso);
  container.innerHTML = `
    <div class="conn-section" style="padding:11px 12px">
      <div class="conn-head">
        <h3>${isCard ? "Schedule on timeline" : "Time-Block (Auto-Chunk)"}</h3>
        <div class="obs-action-btns">
          ${onFindSingleSlot ? `<button type="button" class="pane-action" data-tb-single>Quick 1h slot</button>` : ""}
        </div>
      </div>
      <div class="tb-chunk-grid">
        <div class="field">
          <label for="tbHours">Total hours</label>
          <input id="tbHours" type="number" data-tb-hours min="0.25" max="40" step="0.25" value="2">
          <div class="tb-presets">
            ${[1, 2, 4, 6].map((h) => `<button type="button" class="tb-preset-btn" data-tb-preset="${h}">${h}h</button>`).join("")}
          </div>
        </div>
        <div class="field">
          <label for="tbMin">Min chunk</label>
          <select id="tbMin" data-tb-min>
            <option value="15">15m</option>
            <option value="30" selected>30m</option>
            <option value="45">45m</option>
            <option value="60">60m</option>
            <option value="90">90m</option>
          </select>
        </div>
        <div class="field">
          <label for="tbMax">Max chunk</label>
          <select id="tbMax" data-tb-max>
            <option value="60">1h</option>
            <option value="90">1h 30m</option>
            <option value="120" selected>2h</option>
            <option value="180">3h</option>
          </select>
        </div>
        ${isCard ? "" : `<div class="field">
          <label for="tbAccount">Calendar</label>
          <select id="tbAccount" data-tb-account>
            ${renderWritableCalendarOptions(writableCalendars, defaultAccount, { showHours: true })}
          </select>
        </div>`}
        <div class="field tb-span-2">
          <label for="tbDeadline">Deadline (optional)</label>
          <input id="tbDeadline" type="date" data-tb-deadline value="${esc(dlVal)}">
        </div>
      </div>
      <div class="obs-action-btns" style="margin-top:8px">
        <button type="button" class="btn-primary" data-tb-plan>Plan chunks</button>
      </div>
      <div data-tb-results class="slot-list" style="margin-top:8px">
        <span class="hint">${isCard ? "Sets the card’s due time on the calendar timeline without creating a calendar event." : "Splits multi-hour work across open gaps (respects Work 9–4 &amp; OOO)."}</span>
      </div>
    </div>
  `;

  const resultsEl = container.querySelector("[data-tb-results]");
  const hoursInput = container.querySelector("[data-tb-hours]");

  const renderPlanResults = () => {
    if (!plannedChunks.length) {
      if (planMeta) {
        resultsEl.innerHTML = `<span class="hint">No open slots fit at least ${planMeta.minChunk}m before the scan window ended.</span>`;
      }
      return;
    }
    const scheduledMins = plannedChunks.reduce((acc, c) => acc + (c.durationMinutes || 0), 0);
    const reqMins = planMeta?.requestedMinutes || scheduledMins;
    const remMins = Math.max(0, reqMins - scheduledMins);
    const summaryText = remMins === 0
      ? `${fmtDur(scheduledMins)} scheduled across ${plannedChunks.length} block${plannedChunks.length === 1 ? "" : "s"}`
      : `${fmtDur(scheduledMins)} of ${fmtDur(reqMins)} fit · ${fmtDur(remMins)} remaining`;
    resultsEl.innerHTML = `
      <div class="tb-plan-summary tnum ${remMins > 0 ? "warn" : ""}">${esc(summaryText)}</div>
      ${plannedChunks.map((ch, idx) => `
        <div class="tb-chunk-row">
          <span class="tnum">${esc(ch.label)}</span>
          <button type="button" class="tb-chunk-remove" data-tb-rm="${idx}" title="Remove this slot" aria-label="Remove slot"><svg width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" aria-hidden="true"><line x1="18" y1="6" x2="6" y2="18"/><line x1="6" y1="6" x2="18" y2="18"/></svg></button>
        </div>`).join("")}
      <div class="obs-action-btns" style="margin-top:6px">
        <button type="button" class="btn-primary tnum" data-tb-book-all>${isCard ? "Schedule on timeline" : `Book all (${plannedChunks.length} block${plannedChunks.length === 1 ? "" : "s"})`}</button>
      </div>
    `;
    resultsEl.querySelectorAll("[data-tb-rm]").forEach((btn) => {
      btn.addEventListener("click", () => {
        plannedChunks.splice(Number(btn.getAttribute("data-tb-rm")), 1);
        renderPlanResults();
      });
    });
    resultsEl.querySelector("[data-tb-book-all]")?.addEventListener("click", async (e) => {
      const btn = e.currentTarget;
      btn.disabled = true;
      btn.textContent = isCard ? "Scheduling…" : "Booking…";
      const { account, calendarId } = parseCalendarChoice(container.querySelector("[data-tb-account]")?.value || defaultAccount);
      try {
        await onBookBatch({
          title,
          account,
          calendarId,
          cardId,
          reminderId,
          chunks: plannedChunks.map((c) => ({ start: c.start, end: c.end })),
          scheduledMinutes: scheduledMins,
        });
      } catch (err) {
        btn.disabled = false;
        btn.textContent = isCard ? "Schedule on timeline" : `Book all (${plannedChunks.length})`;
        resultsEl.insertAdjacentHTML("beforeend", `<span class="hint">${esc(err.message)}</span>`);
      }
    });
  };

  container.querySelectorAll("[data-tb-preset]").forEach((btn) => {
    btn.addEventListener("click", () => {
      hoursInput.value = btn.getAttribute("data-tb-preset");
    });
  });

  container.querySelector("[data-tb-single]")?.addEventListener("click", async () => {
    if (!onFindSingleSlot) return;
    resultsEl.innerHTML = `<span class="hint">Checking calendars…</span>`;
    try {
      const res = await onFindSingleSlot();
      const slots = (res.slots || []).slice(0, 4);
      if (!slots.length) {
        resultsEl.innerHTML = `<span class="hint">No 60m open slots found in the next 5 workdays.</span>`;
        return;
      }
      resultsEl.innerHTML = slots.map((s, idx) => `
        <div class="slot-row">
          <span class="tnum">${esc(s.label)}</span>
          <button type="button" class="pane-action" data-book-slot="${idx}">${isCard ? "Schedule" : "Book"}</button>
        </div>`).join("");
      resultsEl.querySelectorAll("[data-book-slot]").forEach((btn) => {
        btn.addEventListener("click", () => {
          const slot = slots[Number(btn.getAttribute("data-book-slot"))];
          if (slot && onBookSingleSlot) onBookSingleSlot(slot);
        });
      });
    } catch (err) {
      resultsEl.innerHTML = `<span class="hint">${esc(err.message)}</span>`;
    }
  });

  container.querySelector("[data-tb-plan]")?.addEventListener("click", async () => {
    const hrs = Math.max(0.25, Math.min(40, Number(hoursInput.value) || 2));
    const totalMinutes = Math.round(hrs * 60);
    const minChunkMinutes = Number(container.querySelector("[data-tb-min]").value) || 30;
    const maxChunkMinutes = Math.max(minChunkMinutes, Number(container.querySelector("[data-tb-max]").value) || 120);
    const { account, calendarId } = parseCalendarChoice(container.querySelector("[data-tb-account]")?.value || defaultAccount);
    const deadline = container.querySelector("[data-tb-deadline]").value || null;
    const workStart = isCard ? 9 : (account === "personal" ? 8 : 9);
    const workEnd = isCard ? 16 : (account === "personal" ? 20 : 16);
    resultsEl.innerHTML = `<span class="hint">Finding open chunks across your calendar…</span>`;
    try {
      const res = await onPlanChunks({
        account,
        calendarId,
        totalMinutes,
        minChunkMinutes,
        maxChunkMinutes,
        workStart,
        workEnd,
        days: 14,
        deadline,
        includeWeekends: !isCard && account === "personal",
      });
      plannedChunks = [...(res.chunks || [])];
      planMeta = { requestedMinutes: res.requestedMinutes || totalMinutes, minChunk: minChunkMinutes };
      renderPlanResults();
    } catch (err) {
      resultsEl.innerHTML = `<span class="hint">${esc(err.message)}</span>`;
    }
  });
}

export function openReminderDrawer({ titleEl, bodyEl, reminder, lists, writableCalendars = [], focusScheduler = false, isUnplannable = false, onToggleUnplannable = null, onSave, onDelete, onToggle, onPlanChunks, onBookBatch, onClose }) {
  titleEl.textContent = reminder.title;
  const listOpts = (lists || [])
    .map((l) => `<option value="${esc(l.id)}" ${l.id === reminder.listId ? "selected" : ""}>${esc(l.title)}</option>`)
    .join("");
  const curPriority = [0, 1, 5, 9].includes(Number(reminder.priority)) ? Number(reminder.priority) : 0;
  const initAllDay = Boolean(reminder.due && reminder.allDay);
  const initDueVal = initAllDay ? toLocalDateInput(reminder.due) : toLocalDateTimeInput(reminder.due);

  bodyEl.innerHTML = `
    <form id="remForm" class="field" style="gap:12px">
      <div class="field">
        <label for="remTitle">Title</label>
        <input id="remTitle" type="text" required value="${esc(reminder.title)}">
      </div>
      <div class="field-row">
        <div class="field">
          <label for="remList">List</label>
          <select id="remList">${listOpts}</select>
        </div>
        <div class="field">
          <label for="remPriority">Priority</label>
          <select id="remPriority">
            <option value="0" ${curPriority === 0 ? "selected" : ""}>None</option>
            <option value="1" ${curPriority === 1 ? "selected" : ""}>High</option>
            <option value="5" ${curPriority === 5 ? "selected" : ""}>Medium</option>
            <option value="9" ${curPriority === 9 ? "selected" : ""}>Low</option>
          </select>
        </div>
      </div>
      <div class="field">
        <label for="remDue">Due</label>
        <div class="field-due-row">
          <input id="remDue" type="${initAllDay ? "date" : "datetime-local"}" value="${esc(initDueVal)}">
          <button type="button" class="btn-ghost" id="remClearDueBtn" ${initDueVal ? "" : "hidden"}>Clear</button>
        </div>
      </div>
      <div class="field-row" style="gap:16px">
        <label class="checkbox-line">
          <input id="remAllDay" type="checkbox" ${initAllDay ? "checked" : ""}>
          <span>All-day due date</span>
        </label>
        <label class="checkbox-line">
          <input id="remFlagged" type="checkbox" ${reminder.flagged ? "checked" : ""}>
          <span>Flagged</span>
        </label>
      </div>
      ${onToggleUnplannable ? `
      <label class="checkbox-line">
        <input id="remUnplannable" type="checkbox" ${isUnplannable ? "checked" : ""}>
        <span>Exclude from auto-planning (won't appear in Organize my day)</span>
      </label>` : ""}
      <div class="field">
        <label for="remNotes">Notes</label>
        <textarea id="remNotes">${esc(reminder.notes || "")}</textarea>
      </div>
      <div class="drawer-actions">
        <div style="display:flex;gap:8px;flex-wrap:wrap">
          ${onDelete ? `<button type="button" class="btn-danger" id="remDeleteBtn">Delete</button>` : ""}
          <button type="button" class="btn-ghost" id="remToggleBtn">${reminder.completed ? "Reopen" : "Mark complete"}</button>
        </div>
        <div class="drawer-actions-right">
          <button type="button" class="btn-ghost" id="remCloseBtn">Cancel</button>
          <button type="submit" class="btn-primary">Save</button>
        </div>
      </div>
    </form>
    <div id="remChunkMount"></div>
  `;

  mountChunkScheduler(bodyEl.querySelector("#remChunkMount"), {
    title: reminder.title,
    defaultAccount: "personal",
    writableCalendars,
    dueIso: reminder.due,
    reminderId: reminder.id,
    onPlanChunks,
    onBookBatch,
  });

  if (focusScheduler) {
    setTimeout(() => {
      const m = bodyEl.querySelector("#remChunkMount");
      m?.scrollIntoView({ behavior: "smooth", block: "start" });
      m?.querySelector("[data-tb-hours]")?.focus();
    }, 60);
  }

  const dueInput = bodyEl.querySelector("#remDue");
  const allDayInput = bodyEl.querySelector("#remAllDay");
  const clearDueBtn = bodyEl.querySelector("#remClearDueBtn");

  const syncDueClearBtn = () => {
    if (clearDueBtn) clearDueBtn.hidden = !dueInput.value;
  };
  dueInput.addEventListener("input", syncDueClearBtn);
  dueInput.addEventListener("change", syncDueClearBtn);
  clearDueBtn?.addEventListener("click", () => {
    dueInput.value = "";
    allDayInput.checked = false;
    dueInput.type = "datetime-local";
    syncDueClearBtn();
  });
  allDayInput.addEventListener("change", () => {
    const cur = dueInput.value;
    if (allDayInput.checked) {
      dueInput.type = "date";
      dueInput.value = cur ? cur.slice(0, 10) : todayDateStr();
    } else {
      dueInput.type = "datetime-local";
      dueInput.value = cur ? (cur.includes("T") ? cur : `${cur.slice(0, 10)}T09:00`) : "";
    }
    syncDueClearBtn();
  });

  bodyEl.querySelector("#remCloseBtn").addEventListener("click", onClose);
  bodyEl.querySelector("#remUnplannable")?.addEventListener("change", (e) => {
    onToggleUnplannable?.(e.target.checked);
  });
  bodyEl.querySelector("#remToggleBtn").addEventListener("click", () => {
    onToggle(reminder);
    onClose({ force: true });
  });
  bodyEl.querySelector("#remDeleteBtn")?.addEventListener("click", async () => {
    const ok = await confirmDialog({
      title: "Delete reminder?",
      message: `Permanently delete "${reminder.title || "this reminder"}"?`,
      confirmLabel: "Delete reminder",
      danger: true,
    });
    if (ok) onDelete(reminder);
  });
  const remFormEl = bodyEl.querySelector("#remForm");
  if (remFormEl) {
    const remSnap = captureFormSnapshot(remFormEl);
    bodyEl._lumettoDirtyCheck = () => captureFormSnapshot(bodyEl.querySelector("#remForm")) !== remSnap;
  }
  bodyEl.querySelector("#remForm").addEventListener("submit", async (e) => {
    e.preventDefault();
    if (!onSave) return;
    const submitBtn = bodyEl.querySelector('#remForm button[type="submit"]');
    if (submitBtn?.disabled) return;
    const titleVal = bodyEl.querySelector("#remTitle").value.trim();
    if (!titleVal) return;
    const listVal = bodyEl.querySelector("#remList").value;
    const notesVal = bodyEl.querySelector("#remNotes").value;
    const flaggedVal = bodyEl.querySelector("#remFlagged").checked;
    const priorityVal = Number(bodyEl.querySelector("#remPriority").value);
    const rawDue = dueInput.value.trim();
    const isAllDay = Boolean(rawDue && allDayInput.checked);

    const patch = {};
    if (titleVal !== (reminder.title || "")) patch.title = titleVal;
    if (listVal && listVal !== (reminder.listId || "")) patch.listId = listVal;
    if (notesVal !== (reminder.notes || "")) patch.notes = notesVal;
    if (flaggedVal !== Boolean(reminder.flagged)) patch.flagged = flaggedVal;
    if (priorityVal !== curPriority) patch.priority = priorityVal;

    const origDueNorm = initDueVal;
    if (rawDue !== origDueNorm || isAllDay !== initAllDay) {
      if (!rawDue) {
        patch.due = null;
        if (initAllDay) patch.allDay = false;
      } else if (isAllDay) {
        patch.due = rawDue;
        patch.allDay = true;
      } else {
        patch.due = new Date(rawDue).toISOString();
        patch.allDay = false;
      }
    }

    if (!Object.keys(patch).length) {
      onClose();
      return;
    }

    if (submitBtn) submitBtn.disabled = true;
    try {
      await onSave(patch, reminder);
    } finally {
      if (submitBtn && submitBtn.isConnected) submitBtn.disabled = false;
    }
  });
}

export function openCardDrawer({ titleEl, bodyEl, card, boards, writableCalendars = [], focusScheduler = false, isUnplannable = false, onToggleUnplannable = null, onOpenObsidianNote, onFindObsidianPin, onObsidianError, onFindFreeSlots, onBookSlot, onPlanChunks, onBookBatch, onSave, onArchive, onToggleCheckItem, onClose }) {
  const isNew = !card;
  titleEl.textContent = isNew ? "New Trello card" : card.name;
  const listOptions = boards
    .flatMap((b) =>
      b.lists.map((l) => `<option value="${esc(l.id)}" ${card && card.listId === l.id ? "selected" : ""}>${esc(b.name)} — ${esc(l.name)}</option>`)
    )
    .join("");

  const checklistsHtml = !isNew && card.checklists && card.checklists.length
    ? card.checklists
        .map(
          (cl) => `
          <div class="conn-section" style="padding:11px 12px">
            <div class="conn-head"><h3>${esc(cl.name)}</h3></div>
            <div class="t-check-inline">
              ${cl.items
                .map(
                  (ci) => `
                  <label class="t-check-row ${ci.complete ? "done" : ""}">
                    <input type="checkbox" ${ci.complete ? "checked" : ""} data-d-ci-card="${esc(card.id)}" data-d-ci-id="${esc(ci.id)}">
                    <span>${esc(ci.name)}</span>
                  </label>
                `
                )
                .join("")}
            </div>
          </div>
        `
        )
        .join("")
    : "";

  bodyEl.innerHTML = `
    <form id="cardForm" class="field" style="gap:12px">
      <div class="field">
        <label for="cardName">Card title</label>
        <input id="cardName" type="text" required value="${esc(card?.name || "")}">
      </div>
      <div class="field-row">
        <div class="field">
          <label for="cardList">Board &amp; list</label>
          <select id="cardList" required>${listOptions}</select>
        </div>
        <div class="field">
          <label for="cardDue">Due date</label>
          <div class="field-due-row">
            <input id="cardDue" type="datetime-local" value="${esc(toLocalDateTimeInput(card?.due))}">
            <button type="button" class="btn-ghost" id="cardClearDueBtn" ${card?.due ? "" : "hidden"}>Clear</button>
          </div>
        </div>
      </div>
      <label class="checkbox-line">
        <input id="cardDueComplete" type="checkbox" ${card?.dueComplete ? "checked" : ""}>
        <span>Mark due date complete</span>
      </label>
      ${!isNew && onToggleUnplannable ? `
      <label class="checkbox-line">
        <input id="cardUnplannable" type="checkbox" ${isUnplannable ? "checked" : ""}>
        <span>Exclude from auto-planning (won't appear in Organize my day)</span>
      </label>` : ""}
      <div class="field">
        <label for="cardDesc">Description</label>
        <textarea id="cardDesc">${esc(card?.desc || "")}</textarea>
      </div>
      ${checklistsHtml}
      <div class="drawer-actions">
        ${!isNew ? `<button type="button" class="btn-danger" id="cardArchiveBtn">Archive</button>` : ""}
        <div class="drawer-actions-right">
          ${(() => { const href = safeHref(card?.shortUrl); return href ? `<a class="btn-ghost" href="${esc(href)}" target="_blank" rel="noreferrer" style="text-decoration:none">Trello</a>` : ""; })()}
          <button type="button" class="btn-ghost" id="cardCancelBtn">Cancel</button>
          <button type="submit" class="btn-primary">${isNew ? "Create card" : "Save"}</button>
        </div>
      </div>
    </form>
    ${!isNew ? `
    <div id="cardChunkMount"></div>
    <div id="cardObsidianMount"></div>` : ""}
  `;

  if (!isNew) {
    mountChunkScheduler(bodyEl.querySelector("#cardChunkMount"), {
      title: card.name,
      defaultAccount: "work",
      writableCalendars,
      dueIso: card.due,
      cardId: card.id,
      onPlanChunks,
      onBookBatch,
      onFindSingleSlot: onFindFreeSlots,
      onBookSingleSlot: (slot) => onBookSlot?.(card, slot),
    });
    if (focusScheduler) {
      setTimeout(() => {
        const m = bodyEl.querySelector("#cardChunkMount");
        m?.scrollIntoView({ behavior: "smooth", block: "start" });
        m?.querySelector("[data-tb-hours]")?.focus();
      }, 60);
    }
    const itemKey = `card:${card.id}`;
    mountObsidianSection(bodyEl.querySelector("#cardObsidianMount"), {
      itemKey,
      title: card.name || "",
      dateStr: card.due || "",
      isEvent: false,
      onOpenNote: (path) => onOpenObsidianNote?.(path, { itemKey, label: card.name || "Card" }),
      onFindPin: () => onFindObsidianPin?.({ itemKey, label: card.name || "Card" }, card.name || ""),
      onUnpinError: onObsidianError,
    });
  }

  const cardDueInput = bodyEl.querySelector("#cardDue");
  const cardClearDueBtn = bodyEl.querySelector("#cardClearDueBtn");
  const syncCardClear = () => {
    if (cardClearDueBtn) cardClearDueBtn.hidden = !cardDueInput?.value;
  };
  cardDueInput?.addEventListener("input", syncCardClear);
  cardDueInput?.addEventListener("change", syncCardClear);
  cardClearDueBtn?.addEventListener("click", () => {
    if (cardDueInput) cardDueInput.value = "";
    syncCardClear();
  });

  const cardFormEl = bodyEl.querySelector("#cardForm");
  if (cardFormEl) {
    const cardSnap = captureFormSnapshot(cardFormEl);
    bodyEl._lumettoDirtyCheck = () => captureFormSnapshot(bodyEl.querySelector("#cardForm")) !== cardSnap;
  }

  bodyEl.querySelector("#cardCancelBtn").addEventListener("click", onClose);
  bodyEl.querySelector("#cardUnplannable")?.addEventListener("change", (e) => {
    onToggleUnplannable?.(e.target.checked);
  });
  bodyEl.querySelector("#cardArchiveBtn")?.addEventListener("click", () => onArchive(card));
  bodyEl.querySelectorAll("[data-d-ci-id]").forEach((chk) => {
    chk.addEventListener("change", async () => {
      const next = chk.checked;
      const row = chk.closest(".t-check-row");
      chk.disabled = true;
      row?.classList.toggle("done", next);
      try {
        await onToggleCheckItem(card.id, chk.getAttribute("data-d-ci-id"), next);
      } catch {
        chk.checked = !next;
        row?.classList.toggle("done", !next);
      } finally {
        if (chk.isConnected) chk.disabled = false;
      }
    });
  });
  bodyEl.querySelector("#cardForm").addEventListener("submit", async (e) => {
    e.preventDefault();
    const submitBtn = bodyEl.querySelector('#cardForm button[type="submit"]');
    if (submitBtn?.disabled) return;
    if (submitBtn) submitBtn.disabled = true;
    try {
      const dueVal = bodyEl.querySelector("#cardDue").value;
      await onSave(
        {
          name: bodyEl.querySelector("#cardName").value.trim(),
          listId: bodyEl.querySelector("#cardList").value,
          due: dueVal ? new Date(dueVal).toISOString() : null,
          dueComplete: bodyEl.querySelector("#cardDueComplete").checked,
          desc: bodyEl.querySelector("#cardDesc").value.trim(),
        },
        card
      );
    } finally {
      if (submitBtn && submitBtn.isConnected) submitBtn.disabled = false;
    }
  });
}

function formatHourOption(h) {
  if (h === 24) return "Midnight (end)";
  if (h === 0) return "12 AM";
  if (h === 12) return "12 PM";
  return h < 12 ? `${h} AM` : `${h - 12} PM`;
}

export function openCalendarManagerDrawer({
  titleEl,
  bodyEl,
  calendars = [],
  mutedCalendars = {},
  isCalendarShown = null,
  onToggleMute = null,
  onCreateCalendar,
  onSubscribeCalendar,
  onUpdateCalendar,
  onDeleteCalendar,
  onClose,
}) {
  titleEl.textContent = "Manage Calendars";
  const render = () => {
    const groups = [
      ["work", "Work (Google)"],
      ["personal", "Personal (Google)"],
      ["icloud", "iCloud (EventKit · read-only)"],
    ];
    const listHtml = groups.map(([acct, heading]) => {
      const items = (calendars || []).filter((c) => c.account === acct);
      if (!items.length) return "";
      const rows = items.map((c) => {
        const cid = c.id || "primary";
        const key = `${acct}/${cid}`;
        const isPrimary = Boolean(c.primary) || cid === "primary";
        const isOwner = acct !== "icloud" && (isPrimary || c.accessRole === "owner");
        const canEdit = acct !== "icloud" && !c.readOnly;
        const canDelete = acct !== "icloud" && !isPrimary;
        const muted = Boolean(mutedCalendars?.[key]);
        const shown = typeof isCalendarShown === "function" ? Boolean(isCalendarShown(c)) : true;
        const roleBadge = acct === "icloud"
          ? "Read-only"
          : isPrimary
            ? "Primary"
            : isOwner
              ? "Owner"
              : canEdit
                ? "Editor"
                : "Subscribed";
        const safeColor = /^#[0-9a-fA-F]{6}$/.test(c.color || "") ? c.color : (acct === "work" ? "#c76565" : acct === "personal" ? "#6ba07d" : "#8d9be0");
        const muteBtn = onToggleMute
          ? (shown
              ? `<button type="button" class="pane-action" data-cm-mute="${esc(key)}" title="${muted ? "Unmute alerts for this calendar" : "Mute alerts for this calendar"}" aria-pressed="${muted}">${muted ? "Muted" : "Alerts on"}</button>`
              : `<button type="button" class="pane-action" disabled title="Hidden calendars automatically have alerts off">Hidden · Off</button>`)
          : "";
        return `
          <div class="cal-mgr-row" data-cm-row="${esc(key)}">
            <div class="cal-mgr-top">
              <span class="source-dot" style="background:${esc(safeColor)}" aria-hidden="true"></span>
              <span class="cal-mgr-name">${esc(c.name || cid)}</span>
              <span class="status-tag">${esc(roleBadge)}</span>
              ${muteBtn}
            </div>
            ${acct !== "icloud" ? `
            <div class="cal-mgr-edit">
              <input type="text" data-cm-name="${esc(key)}" value="${esc(c.name || "")}" aria-label="Calendar name for ${esc(c.name || cid)}" maxlength="120">
              <input type="color" data-cm-color="${esc(key)}" value="${esc(safeColor)}" aria-label="Calendar color for ${esc(c.name || cid)}">
              <button type="button" class="pane-action" data-cm-save="${esc(key)}" data-cm-acct="${esc(acct)}" data-cm-id="${esc(cid)}">Save</button>
              ${canDelete
                ? `<button type="button" class="pane-action danger" data-cm-del="${esc(key)}" data-cm-acct="${esc(acct)}" data-cm-id="${esc(cid)}" data-cm-perm="${isOwner ? "1" : "0"}" data-cm-label="${esc(c.name || cid)}">${isOwner ? "Delete" : "Unsubscribe"}</button>`
                : ""}
            </div>` : ""}
          </div>`;
      }).join("");
      return `<div class="conn-section"><div class="conn-head"><h3>${esc(heading)}</h3><span class="status-tag tnum">${items.length}</span></div><div class="cal-mgr-group">${rows}</div></div>`;
    }).join("");

    bodyEl.innerHTML = `
      <div class="field" style="gap:14px">
        ${listHtml || `<div class="empty-state"><strong>No calendars found</strong><span>Connect Google Calendar in Settings to create or subscribe to calendars.</span></div>`}

        <div class="conn-section">
          <div class="conn-head"><h3>Create Google calendar</h3></div>
          <form id="cmCreateForm" class="field" style="gap:9px">
            <div class="field-row">
              <div class="field">
                <label for="cmCreateAcct">Account</label>
                <select id="cmCreateAcct">
                  <option value="work">Work</option>
                  <option value="personal">Personal</option>
                </select>
              </div>
              <div class="field">
                <label for="cmCreateColor">Color</label>
                <input id="cmCreateColor" type="color" value="#6ba07d">
              </div>
            </div>
            <div class="field">
              <label for="cmCreateName">Calendar name</label>
              <input id="cmCreateName" type="text" required maxlength="120" placeholder="e.g., Focus Blocks">
            </div>
            <div class="field">
              <label for="cmCreateDesc">Description (optional)</label>
              <input id="cmCreateDesc" type="text" placeholder="Optional description">
            </div>
            <button type="submit" class="btn-primary" style="align-self:flex-start">Create calendar</button>
          </form>
        </div>

        <div class="conn-section">
          <div class="conn-head"><h3>Subscribe to Google calendar</h3></div>
          <p class="conn-help">Add a public or shared Google Calendar by its Calendar ID (usually an email address or <code>…@group.calendar.google.com</code>).</p>
          <form id="cmSubForm" class="field" style="gap:9px">
            <div class="field-row">
              <div class="field">
                <label for="cmSubAcct">Account</label>
                <select id="cmSubAcct">
                  <option value="work">Work</option>
                  <option value="personal">Personal</option>
                </select>
              </div>
              <div class="field">
                <label for="cmSubColor">Color</label>
                <input id="cmSubColor" type="color" value="#6f9fcf">
              </div>
            </div>
            <div class="field">
              <label for="cmSubId">Google Calendar ID</label>
              <input id="cmSubId" type="text" required maxlength="256" placeholder="team@group.calendar.google.com">
            </div>
            <div class="field">
              <label for="cmSubName">Display name (optional)</label>
              <input id="cmSubName" type="text" maxlength="120" placeholder="Override display name">
            </div>
            <button type="submit" class="btn-ghost" style="align-self:flex-start">Subscribe</button>
          </form>
        </div>

        <div class="drawer-actions">
          <div></div>
          <button type="button" class="btn-ghost" id="cmCloseBtn">Done</button>
        </div>
      </div>
    `;

    bodyEl.querySelector("#cmCloseBtn")?.addEventListener("click", () => onClose?.());
    bodyEl.querySelectorAll("[data-cm-mute]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const key = btn.getAttribute("data-cm-mute");
        const nextMuted = !mutedCalendars[key];
        mutedCalendars[key] = nextMuted;
        onToggleMute?.(key, nextMuted);
        btn.setAttribute("aria-pressed", String(nextMuted));
        btn.textContent = nextMuted ? "Muted" : "Alerts on";
        btn.title = nextMuted ? "Unmute alerts for this calendar" : "Mute alerts for this calendar";
      });
    });
    bodyEl.querySelectorAll("[data-cm-save]").forEach((btn) => {
      btn.addEventListener("click", async () => {
        const key = btn.getAttribute("data-cm-save");
        const acct = btn.getAttribute("data-cm-acct");
        const cid = btn.getAttribute("data-cm-id");
        const name = bodyEl.querySelector(`[data-cm-name="${CSS.escape(key)}"]`)?.value.trim();
        const color = bodyEl.querySelector(`[data-cm-color="${CSS.escape(key)}"]`)?.value;
        btn.disabled = true;
        try {
          await onUpdateCalendar?.(acct, cid, { name: name || null, color: color || null });
        } finally {
          if (btn.isConnected) btn.disabled = false;
        }
      });
    });
    bodyEl.querySelectorAll("[data-cm-del]").forEach((btn) => {
      btn.addEventListener("click", async () => {
        const acct = btn.getAttribute("data-cm-acct");
        const cid = btn.getAttribute("data-cm-id");
        const perm = btn.getAttribute("data-cm-perm") === "1";
        const label = btn.getAttribute("data-cm-label") || cid;
        const ok = await confirmDialog({
          title: perm ? "Delete calendar?" : "Unsubscribe from calendar?",
          message: perm
            ? `Permanently delete "${label}" and all its events from Google Calendar?`
            : `Remove "${label}" from your calendar list?`,
          confirmLabel: perm ? "Delete calendar" : "Unsubscribe",
          danger: true,
        });
        if (!ok) return;
        btn.disabled = true;
        try {
          await onDeleteCalendar?.(acct, cid, perm);
        } finally {
          if (btn.isConnected) btn.disabled = false;
        }
      });
    });
    bodyEl.querySelector("#cmCreateForm")?.addEventListener("submit", async (e) => {
      e.preventDefault();
      const submitBtn = e.currentTarget.querySelector('button[type="submit"]');
      if (submitBtn) submitBtn.disabled = true;
      try {
        await onCreateCalendar?.({
          account: bodyEl.querySelector("#cmCreateAcct").value,
          name: bodyEl.querySelector("#cmCreateName").value.trim(),
          description: bodyEl.querySelector("#cmCreateDesc").value.trim() || null,
          color: bodyEl.querySelector("#cmCreateColor").value,
        });
      } finally {
        if (submitBtn?.isConnected) submitBtn.disabled = false;
      }
    });
    bodyEl.querySelector("#cmSubForm")?.addEventListener("submit", async (e) => {
      e.preventDefault();
      const submitBtn = e.currentTarget.querySelector('button[type="submit"]');
      if (submitBtn) submitBtn.disabled = true;
      try {
        await onSubscribeCalendar?.({
          account: bodyEl.querySelector("#cmSubAcct").value,
          calendarId: bodyEl.querySelector("#cmSubId").value.trim(),
          name: bodyEl.querySelector("#cmSubName").value.trim() || null,
          color: bodyEl.querySelector("#cmSubColor").value,
        });
      } finally {
        if (submitBtn?.isConnected) submitBtn.disabled = false;
      }
    });
  };
  render();
}

const WHATS_NEW_ICONS = {
  lamp: '<path d="M8 2h8l4 10H4Z"/><path d="M12 12v8"/><path d="M8 22h8"/>',
  spark: '<path d="M12 3l1.9 5.1L19 10l-5.1 1.9L12 17l-1.9-5.1L5 10l5.1-1.9L12 3z"/>',
  changelog: '<rect x="3" y="4" width="18" height="16" rx="2"/><line x1="7" y1="9" x2="17" y2="9"/><line x1="7" y1="13" x2="14" y2="13"/><line x1="7" y1="17" x2="11" y2="17"/>',
};

export function openChangelogDrawer({ titleEl, bodyEl, data, onShowWhatsNew = null }) {
  titleEl.textContent = "Changelog";
  const releases = Array.isArray(data?.releases) ? data.releases : [];
  const latestHl = data?.latestHighlightRelease || null;
  const currentBuild = Number(data?.currentBuild) || 0;

  const groupHtml = (label, items, cls) => {
    if (!Array.isArray(items) || !items.length) return "";
    return `
      <div class="changelog-group ${cls}">
        <div class="changelog-group-label">${esc(label)}</div>
        <ul>${items.map((line) => `<li>${esc(line)}</li>`).join("")}</ul>
      </div>`;
  };

  bodyEl.innerHTML = `
    <div class="field" style="gap:12px">
      ${latestHl && onShowWhatsNew ? `
        <button type="button" class="changelog-replay-card" id="replayWhatsNewBtn">
          <span class="changelog-replay-icon" aria-hidden="true">
            <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">${WHATS_NEW_ICONS.spark}</svg>
          </span>
          <span class="changelog-replay-meta">
            <strong>What’s New in ${esc(latestHl.displayVersion)}</strong>
            <span>${esc(latestHl.headline || "Replay feature highlights")}</span>
          </span>
          <span aria-hidden="true" style="color:var(--text-muted)">›</span>
        </button>` : ""}
      ${releases.length ? releases.map((r) => `
        <article class="changelog-card">
          <div class="changelog-card-head">
            <div style="display:flex;align-items:center;gap:8px">
              <strong>${esc(r.displayVersion)}</strong>
              ${Number(r.build) === currentBuild ? `<span class="changelog-badge">Current</span>` : ""}
            </div>
            <span class="changelog-meta tnum">${esc(r.date)} · ${esc(r.tag)}</span>
          </div>
          ${groupHtml("Added", r.added, "is-added")}
          ${groupHtml("Fixed", r.fixed, "is-fixed")}
          ${groupHtml("Changed", r.changed, "is-changed")}
        </article>
      `).join("") : `<div class="empty-state"><strong>No release notes yet</strong><span>Release notes will appear here after your next build.</span></div>`}
    </div>
  `;

  bodyEl.querySelector("#replayWhatsNewBtn")?.addEventListener("click", () => {
    if (latestHl) onShowWhatsNew?.(latestHl);
  });
}

export function showWhatsNewModal({ release, onTryAction = null, onOpenChangelog = null, onDismiss = null }) {
  if (!release) return;
  let dlg = document.getElementById("whatsNewDialog");
  if (!dlg) {
    dlg = document.createElement("dialog");
    dlg.id = "whatsNewDialog";
    dlg.className = "whats-new-dialog";
    document.body.appendChild(dlg);
  }
  const items = Array.isArray(release.highlights) ? release.highlights : [];
  dlg.innerHTML = `
    <div class="whats-new-inner">
      <div class="whats-new-head">
        <div class="whats-new-lamp-glow" aria-hidden="true">
          <svg width="28" height="28" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">${WHATS_NEW_ICONS.lamp}</svg>
        </div>
        <span class="changelog-badge tnum">${esc(release.displayVersion)}</span>
        <h2>${esc(release.headline || "What’s New in Lumetto")}</h2>
        ${release.subtitle ? `<p>${esc(release.subtitle)}</p>` : ""}
      </div>
      <div class="whats-new-list">
        ${items.map((it) => {
          const svgPath = WHATS_NEW_ICONS[it.webIcon] || WHATS_NEW_ICONS.spark;
          return `
            <div class="whats-new-item">
              <span class="whats-new-icon" aria-hidden="true">
                <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">${svgPath}</svg>
              </span>
              <div class="whats-new-item-copy">
                <strong>${esc(it.title)}</strong>
                <span>${esc(it.summary)}</span>
                ${it.action && it.actionLabel && onTryAction ? `
                  <button type="button" class="pane-action whats-new-try-btn" data-wn-action="${esc(it.action)}">${esc(it.actionLabel)}</button>` : ""}
              </div>
            </div>`;
        }).join("")}
      </div>
      <div class="whats-new-actions">
        ${onOpenChangelog ? `<button type="button" class="btn-ghost" id="wnFullChangelogBtn">Full Changelog</button>` : `<div></div>`}
        <button type="button" class="btn-primary" id="wnContinueBtn">Continue</button>
      </div>
    </div>
  `;

  const finish = (cb) => {
    if (dlg.open) dlg.close();
    onDismiss?.();
    cb?.();
  };
  dlg.querySelector("#wnContinueBtn")?.addEventListener("click", () => finish());
  dlg.querySelector("#wnFullChangelogBtn")?.addEventListener("click", () => finish(onOpenChangelog));
  dlg.querySelectorAll("[data-wn-action]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const act = btn.getAttribute("data-wn-action");
      finish(() => onTryAction?.(act));
    });
  });
  dlg.onclick = (e) => {
    if (e.target === dlg) finish();
  };
  dlg.oncancel = (e) => {
    e.preventDefault();
    finish();
  };
  if (!dlg.open) dlg.showModal();
}

export function openConnectionsDrawer({ titleEl, bodyEl, status, tokens = [], mirrorConfig = null, autoPrepConfig = null, granolaConfig = null, aiModels = [], newlyCreatedToken = null, prefSync = null, displaySettings = null, alertSettings = null, calendars = [], reminderLists = [], trelloBoards = [], unplannableTasks = {}, onAllowTask = null, vaultUsageSync = true, onUpdateSetting, onUpdateAlerts, onToggleMuteCalendar, onToggleVaultSync, onTogglePrefSync, onOpenShortcuts, onOpenCalendarManager, onOpenChangelog = null, onSave, onDisconnectGoogle, onCopy, onCreateToken, onRevokeToken, onSaveMirror, onSyncMirror, onSaveAutoPrep, onRunAutoPrep, onDisconnectGranola, onSaveGranola, onSyncGranola }) {
  titleEl.textContent = "Settings & Connections";
  const g = status.google || {};
  const t = status.trello || {};
  const gr = granolaConfig || status.granola || {};
  const work = g.accounts?.work || {};
  const personal = g.accounts?.personal || {};
  const redirectUri = g.redirectUri || "";
  const isInsecureIp = /^http:\/\//i.test(redirectUri) && !/^http:\/\/(localhost|127\.0\.0\.1)(:|\/|$)/i.test(redirectUri);
  let activeTab = "display";
  try {
    const saved = localStorage.getItem("lumetto.connTab");
    if (saved === "display" || saved === "connections") activeTab = saved;
  } catch { /* ignore */ }
  if (newlyCreatedToken?.token) activeTab = "connections";

  bodyEl.innerHTML = `
    <div class="seg" role="tablist" aria-label="Settings sections" style="align-self:flex-start">
      <button type="button" role="tab" aria-selected="${activeTab === "display"}" class="seg-btn ${activeTab === "display" ? "active" : ""}" data-conn-tab="display">Display &amp; Sync</button>
      <button type="button" role="tab" aria-selected="${activeTab === "connections"}" class="seg-btn ${activeTab === "connections" ? "active" : ""}" data-conn-tab="connections">Connections &amp; Setup</button>
    </div>
    <div class="field" style="gap:14px" data-conn-pane="connections" ${activeTab === "connections" ? "" : "hidden"}>
    <details class="conn-accordion" ${!g.oauthConfigured || !(work.connected && personal.connected) ? "open" : ""}>
      <summary><h3>Google Calendar OAuth</h3>
        <span class="status-tag ${g.oauthConfigured ? "live" : "warn"}">${g.oauthConfigured ? "Ready" : "Setup needed"}</span></summary>
      <div class="conn-accordion-body">
        ${isInsecureIp ? `
      <div class="notice-banner">
        <strong>Insecure HTTP IP detected</strong>
        <span>Google OAuth rejects <code>http://</code> LAN/Tailscale IP redirect URIs (<code>Error 400: invalid_request</code>). Open Lumetto at <code>https://your-lumetto-host.example</code> or set an HTTPS Redirect URI override below.</span>
      </div>` : ""}
      <div class="code-box">
        <span>${esc(redirectUri)}</span>
        <button type="button" class="pane-action" data-copy="${esc(redirectUri)}">Copy</button>
      </div>
      <form id="googleCredsForm" class="field" style="gap:9px">
        <div class="field">
          <label for="gClientId">Client ID ${g.clientIdPreview ? `(${esc(g.clientIdPreview)})` : ""}</label>
          <input id="gClientId" type="text" placeholder="Paste Google OAuth Client ID">
        </div>
        <div class="field">
          <label for="gClientSecret">Client Secret ${g.hasClientSecret ? "(saved)" : ""}</label>
          <input id="gClientSecret" type="password" placeholder="Paste Client Secret">
        </div>
        <div class="field">
          <label for="gRedirectUri">Redirect URI override (optional)</label>
          <input id="gRedirectUri" type="url" value="${esc(g.customRedirectUri || "")}" placeholder="https://your-lumetto-host.example/api/v1/auth/google/callback">
        </div>
        <div><button type="submit" class="btn-primary">Save Google OAuth keys</button></div>
      </form>
      <div class="oauth-row">
        <div class="oauth-info"><strong>Work</strong><span>${work.connected ? "OAuth live" : "Disconnected"}</span></div>
        ${work.connected
          ? `<div class="oauth-btns">
              <a class="btn-ghost" href="/api/v1/auth/google/start?account=work" style="text-decoration:none">Reconnect</a>
              <button type="button" class="btn-ghost" data-disc="work">Disconnect</button>
            </div>`
          : `<a class="btn-primary" href="/api/v1/auth/google/start?account=work" style="text-decoration:none">Connect Work</a>`}
      </div>
      <div class="oauth-row">
        <div class="oauth-info"><strong>Personal</strong><span>${personal.connected ? "OAuth live" : "Disconnected"}</span></div>
        ${personal.connected
          ? `<div class="oauth-btns">
              <a class="btn-ghost" href="/api/v1/auth/google/start?account=personal" style="text-decoration:none">Reconnect</a>
              <button type="button" class="btn-ghost" data-disc="personal">Disconnect</button>
            </div>`
          : `<a class="btn-primary" href="/api/v1/auth/google/start?account=personal" style="text-decoration:none">Connect Personal</a>`}
      </div>
      </div>
    </details>

    <details class="conn-accordion" ${!t.configured ? "open" : ""}>
      <summary><h3>Trello API</h3>
        <span class="status-tag ${t.configured ? "live" : "warn"}">${t.configured ? "Configured" : "Not set"}</span></summary>
      <div class="conn-accordion-body">
        <p class="conn-help">
        Generate an API key &amp; <code>ATTA…</code> token at <a href="https://trello.com/power-ups/admin" target="_blank" rel="noreferrer">trello.com/power-ups/admin</a>.
      </p>
      <form id="trelloCredsForm" class="field" style="gap:9px">
        <div class="field">
          <label for="tKey">API Key ${t.keyPreview ? `(${esc(t.keyPreview)})` : ""}</label>
          <input id="tKey" type="text" placeholder="Paste Trello API Key">
        </div>
        <div class="field">
          <label for="tToken">Token ${t.hasToken ? "(saved)" : ""}</label>
          <input id="tToken" type="password" placeholder="Paste ATTA… Token">
        </div>
        <div><button type="submit" class="btn-primary">Save Trello keys</button></div>
      </form>
      </div>
    </details>

    <details class="conn-accordion" ${!status.skykeep?.configured ? "open" : ""}>
      <summary><h3>Apple Calendar &amp; Reminders</h3>
        <span class="status-tag ${status.skykeep?.connected ? "live" : status.skykeep?.configured ? "warn" : "live"}">${status.skykeep?.connected ? "SkyKeep live" : status.skykeep?.configured ? esc(status.skykeep?.status || "Offline") : "Native on Apple"}</span></summary>
      <div class="conn-accordion-body">
        <p class="conn-help">Native macOS and iOS apps sync Apple Calendar &amp; Reminders directly via EventKit. For self-hosted Linux Web UI use, you can optionally point to a SkyKeep CLI binary or <code>bin/skykeep-docker</code> wrapper.</p>
      ${status.skykeep?.configured && status.skykeep?.detail ? `<p class="conn-help">${esc(status.skykeep.detail)}</p>` : ""}
      <form id="skykeepCredsForm" class="field" style="gap:9px">
        <div class="field">
          <label for="skBin">Optional SkyKeep binary path (self-hosted only)</label>
          <input id="skBin" type="text" value="${esc(status.skykeep?.binary || "")}" placeholder="Leave empty to disable (e.g., /path/to/bin/skykeep-docker)">
        </div>
        <div style="display:flex;gap:8px;align-items:center">
          <button type="submit" class="btn-primary">Save SkyKeep path</button>
          ${status.skykeep?.configured ? `<button type="button" class="btn-ghost" id="skClearBtn">Disable</button>` : ""}
        </div>
      </form>
      </div>
    </details>

    <details class="conn-accordion" ${!status.obsidian?.connected ? "open" : ""}>
      <summary><h3>Markdown / Obsidian Vault</h3>
        <span class="status-tag ${status.obsidian?.connected ? "live" : "warn"}">${status.obsidian?.connected ? "Connected" : "Missing"}</span></summary>
      <div class="conn-accordion-body">
        <p class="conn-help">${esc(status.obsidian?.detail || "Direct local Markdown indexing.")} Hidden dot-folders plus <code>private</code>, <code>backups</code>, and <code>templates</code> are excluded automatically.</p>
      <div class="code-box"><span>${esc(status.obsidian?.vaultPath || "(not set — configure LUMETTO_VAULT_PATH)")}</span></div>
      </div>
    </details>

    <details class="conn-accordion" ${!status.ai?.configured ? "open" : ""}>
      <summary><h3>AI Assistant (BYOK)</h3>
        <span class="status-tag ${status.ai?.configured ? "live" : "warn"}">${status.ai?.configured ? "Configured" : "Setup needed"}</span></summary>
      <div class="conn-accordion-body">
        <p class="conn-help">Bring your own key for OpenAI, Anthropic, local Ollama, or any custom OpenAI-compatible endpoint.</p>
      <form id="aiCredsForm" class="field" style="gap:9px">
        <div class="field">
          <label for="aiProvider">Provider</label>
          <select id="aiProvider">
            <option value="openai" ${status.ai?.provider === "openai" ? "selected" : ""}>OpenAI</option>
            <option value="anthropic" ${status.ai?.provider === "anthropic" ? "selected" : ""}>Anthropic</option>
            <option value="ollama" ${status.ai?.provider === "ollama" ? "selected" : ""}>Ollama (local)</option>
            <option value="custom" ${status.ai?.provider === "custom" ? "selected" : ""}>Custom OpenAI-compatible</option>
          </select>
        </div>
        <div class="field">
          <label for="aiBaseUrl">API Base URL</label>
          <input id="aiBaseUrl" type="url" value="${esc(status.ai?.baseUrl || "https://api.openai.com/v1")}" placeholder="https://api.openai.com/v1">
        </div>
        <div class="field">
          <label for="aiApiKey">API Key ${status.ai?.keyPreview ? `(${esc(status.ai.keyPreview)})` : ""}</label>
          <input id="aiApiKey" type="password" placeholder="Paste provider API key (leave empty for Ollama)">
        </div>
        <div class="field">
          <label for="aiDefaultModel">Default model (optional)</label>
          <input id="aiDefaultModel" type="text" list="aiModelsList" autocomplete="off" value="${esc(status.ai?.defaultModel || "")}" placeholder="e.g., gpt-4o-mini or claude-sonnet-4-5">
        </div>
        <datalist id="aiModelsList">
          ${(aiModels || []).map((m) => `<option value="${esc(m.id)}">${esc(m.providerLabel || m.ownedBy || "")}</option>`).join("")}
        </datalist>
        <div><button type="submit" class="btn-primary">Save AI settings</button></div>
      </form>
      </div>
    </details>

    <details class="conn-accordion" ${false ? "open" : ""}>
      <summary><h3>Overnight Meeting Auto-Prep</h3>
        <span class="status-tag ${autoPrepConfig?.running || autoPrepConfig?.enabled ? "live" : ""}">${autoPrepConfig?.running ? "Running…" : autoPrepConfig?.enabled ? "Scheduled" : "Off"}</span></summary>
      <div class="conn-accordion-body">
        <p class="conn-help">Pre-authorized background job: automatically drafts and pins Obsidian prep notes in <code>Meeting Notes/</code> for next-day Work meetings (no per-note approval, never overwrites existing notes, skips OOO/all-day/declined/mirror blocks).</p>
      <form id="autoPrepForm" class="field" style="gap:9px">
        <div class="field-row">
          <div class="field">
            <label for="autoPrepHour">Run nightly at</label>
            <select id="autoPrepHour">
              ${[
                [21, "9:00 PM (for tomorrow)"],
                [22, "10:00 PM (for tomorrow)"],
                [23, "11:00 PM (for tomorrow)"],
                [0, "12:00 AM (for today)"],
                [2, "2:00 AM (for today)"],
                [4, "4:00 AM (for today)"],
                [6, "6:00 AM (for today)"],
              ].map(([h, lbl]) => `<option value="${h}" ${Number(autoPrepConfig?.hour ?? 22) === h ? "selected" : ""}>${lbl}</option>`).join("")}
            </select>
          </div>
          <div class="field" style="justify-content:flex-end;padding-bottom:6px">
            <label class="checkbox-line">
              <input id="autoPrepEnabled" type="checkbox" ${autoPrepConfig?.enabled ? "checked" : ""}>
              <span>Enable auto-prep</span>
            </label>
          </div>
        </div>
        <div class="field">
          <label for="autoPrepModel">Model override (optional)</label>
          <input id="autoPrepModel" type="text" list="aiModelsList" autocomplete="off" value="${esc(autoPrepConfig?.model || "")}" placeholder="Default AI model">
        </div>
        ${autoPrepConfig?.lastRunAt ? `<span class="hint">Last run (${esc(autoPrepConfig.lastTargetDate || "")}): ${esc(autoPrepConfig.lastSummary || "done")}</span>` : ""}
        <div class="obs-action-btns">
          <button type="submit" class="btn-ghost">Save settings</button>
          <button type="button" class="pane-action" id="autoPrepPreviewBtn">Preview tomorrow</button>
          <button type="button" class="btn-primary" id="autoPrepRunBtn">Run now</button>
        </div>
      </form>
      </div>
    </details>

    <details class="conn-accordion" ${false ? "open" : ""}>
      <summary><h3>Granola Meetings (Optional)</h3>
        <span class="status-tag ${gr.running || gr.connected ? "live" : ""}">${gr.running ? "Syncing…" : gr.syncEnabled && gr.connected ? "Auto-sync" : gr.connected ? "Connected" : "Not connected"}</span></summary>
      <div class="conn-accordion-body">
        <p class="conn-help">Connect Granola’s read-only free-tier MCP (last 30 days) via OAuth. After meetings finish, Lumetto matches each Granola summary to your Obsidian prep note and condenses both into one note. Before a meeting, use <strong>Copy for Granola</strong> on any prep note.</p>
        <div class="oauth-row">
          <div class="oauth-info">
            <strong>${gr.connected ? esc(gr.email || "Granola") : "Granola account"}</strong>
            <span>${gr.connected ? esc([gr.workspace, gr.plan ? `${gr.plan} plan` : ""].filter(Boolean).join(" · ") || "OAuth connected") : "Disconnected"}</span>
          </div>
          ${gr.connected
            ? `<div class="oauth-btns">
                <a class="btn-ghost" href="/api/v1/auth/granola/start" style="text-decoration:none">Reconnect</a>
                <button type="button" class="btn-ghost" id="granolaDiscBtn">Disconnect</button>
              </div>`
            : `<a class="btn-primary" href="/api/v1/auth/granola/start" style="text-decoration:none">Connect Granola</a>`}
        </div>
        <form id="granolaForm" class="field" style="gap:9px;margin-top:10px">
          <div class="field-row">
            <div class="field">
              <label for="granolaMode">Sync mode</label>
              <select id="granolaMode">
                <option value="condense" ${(gr.syncMode || "condense") === "condense" ? "selected" : ""}>AI condense prep + Granola</option>
                <option value="merge" ${gr.syncMode === "merge" ? "selected" : ""}>Direct merge (no AI)</option>
              </select>
            </div>
            <div class="field">
              <label for="granolaLookback">Lookback window</label>
              <select id="granolaLookback">
                ${[3, 7, 14, 30].map((d) => `<option value="${d}" ${Number(gr.lookbackDays || 7) === d ? "selected" : ""}>${d} days</option>`).join("")}
              </select>
            </div>
          </div>
          <label class="checkbox-line">
            <input id="granolaEnabled" type="checkbox" ${gr.syncEnabled ? "checked" : ""}>
            <span>Auto-sync after meetings (every ~10 min)</span>
          </label>
          <label class="checkbox-line">
            <input id="granolaCreateMissing" type="checkbox" ${gr.createIfMissing ? "checked" : ""}>
            <span>Also create notes for unprepped Granola meetings</span>
          </label>
          <div class="field">
            <label for="granolaRedirectUri">OAuth callback URI override (optional)</label>
            <input id="granolaRedirectUri" type="url" value="${esc(gr.customRedirectUri || "")}" placeholder="${esc(gr.redirectUri || "https://your-lumetto-host.example/api/v1/auth/granola/callback")}">
          </div>
          ${gr.redirectUri ? `<div class="code-box"><span>${esc(gr.redirectUri)}</span><button type="button" class="pane-action" data-copy="${esc(gr.redirectUri)}">Copy</button></div>` : ""}
          ${gr.lastSyncAt ? `<span class="hint">Last sync: ${esc(gr.lastSummary || "done")}</span>` : ""}
          <div class="obs-action-btns">
            <button type="submit" class="btn-ghost">Save settings</button>
            <button type="button" class="pane-action" id="granolaPreviewBtn" ${!gr.connected ? "disabled" : ""}>Preview (Dry Run)</button>
            <button type="button" class="btn-primary" id="granolaSyncBtn" ${!gr.connected ? "disabled" : ""}>Sync now</button>
          </div>
        </form>
      </div>
    </details>

    <details class="conn-accordion" ${Boolean(newlyCreatedToken?.token) ? "open" : ""}>
      <summary><h3>Native App API Tokens</h3>
        <span class="status-tag tnum ${tokens.length ? "live" : ""}">${tokens.length} active</span></summary>
      <div class="conn-accordion-body">
        <p class="conn-help">Long-lived Bearer tokens for native apps, widgets, and Shortcuts. Tokens are hashed server-side and shown once.</p>
      ${newlyCreatedToken?.token ? `
      <div class="notice-banner">
        <strong>Copy token now (${esc(newlyCreatedToken.name)})</strong>
        <div class="code-box">
          <span>${esc(newlyCreatedToken.token)}</span>
          <button type="button" class="pane-action" data-copy="${esc(newlyCreatedToken.token)}">Copy</button>
        </div>
      </div>` : ""}
      <form id="apiTokenForm" class="token-create-row">
        <input id="apiTokenName" type="text" aria-label="New API token name" required placeholder="e.g., iPhone App or Shortcuts">
        <button type="submit" class="btn-primary">Create</button>
      </form>
      <div class="token-list">
        ${tokens.length ? tokens.map((tok) => `
        <div class="token-row">
          <div class="token-meta">
            <strong>${esc(tok.name)}</strong>
            <span class="tnum">${esc(tok.prefix)}… · ${tok.lastUsedAt ? `Used ${esc(tok.lastUsedAt.slice(0, 10))}` : "Never used"}</span>
          </div>
          <button type="button" class="pane-action" data-revoke-tok="${esc(tok.id)}">Revoke</button>
        </div>`).join("") : `<span class="hint">No API tokens created yet.</span>`}
      </div>
      </div>
    </details>

    <details class="conn-accordion" ${false ? "open" : ""}>
      <summary><h3>Privacy Shield (Busy Mirroring)</h3>
        <span class="status-tag ${mirrorConfig?.enabled ? "live" : ""}">${mirrorConfig?.enabled ? "Auto" : "Manual"}</span></summary>
      <div class="conn-accordion-body">
        <p class="conn-help">Mirrors opaque <code>${esc(mirrorConfig?.label || "Busy")}</code> blocks between calendars without leaking titles, locations, or notes. Personal → Work mirrors Mon–Fri 9am–4pm only.</p>
      <form id="mirrorForm" class="field" style="gap:9px">
        <div class="field-row">
          <div class="field">
            <label for="mirrorDir">Direction</label>
            <select id="mirrorDir">
              <option value="personal_to_work" ${(mirrorConfig?.direction || "personal_to_work") === "personal_to_work" ? "selected" : ""}>Personal → Work</option>
              <option value="work_to_personal" ${mirrorConfig?.direction === "work_to_personal" ? "selected" : ""}>Work → Personal</option>
              <option value="both" ${mirrorConfig?.direction === "both" ? "selected" : ""}>Both directions</option>
            </select>
          </div>
          <div class="field" style="justify-content:flex-end;padding-bottom:6px">
            <label class="checkbox-line">
              <input id="mirrorEnabled" type="checkbox" ${mirrorConfig?.enabled ? "checked" : ""}>
              <span>Auto-sync</span>
            </label>
          </div>
        </div>
        <div class="field-row">
          <div class="field">
            <label for="mirrorDays">Look ahead</label>
            <select id="mirrorDays">
              ${[7, 14, 30, 60].map((d) => `<option value="${d}" ${Number(mirrorConfig?.daysAhead || 30) === d ? "selected" : ""}>${d} days</option>`).join("")}
            </select>
          </div>
          <div class="field">
            <label for="mirrorLabel">Block label</label>
            <input id="mirrorLabel" type="text" maxlength="60" value="${esc(mirrorConfig?.label || "Busy")}" placeholder="Busy">
          </div>
        </div>
        <div class="obs-action-btns">
          <button type="submit" class="btn-ghost">Save settings</button>
          <button type="button" class="pane-action" id="mirrorPreviewBtn">Preview (Dry Run)</button>
          <button type="button" class="btn-primary" id="mirrorSyncBtn">Sync now</button>
        </div>
      </form>
      </div>
    </details>

    </div>
    <div class="field" style="gap:14px" data-conn-pane="display" ${activeTab === "display" ? "" : "hidden"}>
    ${displaySettings ? `
    <div class="conn-section">
      <div class="conn-head">
        <h3>Display &amp; Defaults</h3>
        <span class="status-tag live" id="dsSavedBadge" hidden>Saved</span>
      </div>
      <div class="field" style="gap:9px">
        <div class="field-row">
          <div class="field">
            <label for="dsTheme">Theme</label>
            <select id="dsTheme">
              <option value="Paper" ${displaySettings.themePref === "Paper" ? "selected" : ""}>Paper (Linen Light)</option>
              <option value="Brass" ${displaySettings.themePref === "Brass" ? "selected" : ""}>Brass (Warm Dark)</option>
              <option value="Midnight" ${displaySettings.themePref === "Midnight" ? "selected" : ""}>Midnight (Deep Blue)</option>
              <option value="Match System" ${displaySettings.themePref === "Match System" ? "selected" : ""}>Match System</option>
            </select>
          </div>
          <div class="field">
            <label for="dsHourHeight">Hour height</label>
            <select id="dsHourHeight">
              ${[44, 60, 76, 92].map((px) => `<option value="${px}" ${Number(displaySettings.hourHeight) === px ? "selected" : ""}>${px}px</option>`).join("")}
            </select>
          </div>
        </div>
        <div class="field-row">
          <div class="field">
            <label for="dsFirstHour">From hour</label>
            <select id="dsFirstHour">
              ${Array.from({ length: 24 }, (_, h) => `<option value="${h}" ${Number(displaySettings.firstHour) === h ? "selected" : ""}>${formatHourOption(h)}</option>`).join("")}
            </select>
          </div>
          <div class="field">
            <label for="dsLastHour">To hour</label>
            <select id="dsLastHour">
              ${Array.from({ length: 24 }, (_, i) => i + 1).map((h) => `<option value="${h}" ${Number(displaySettings.lastHour) === h ? "selected" : ""}>${formatHourOption(h)}</option>`).join("")}
            </select>
          </div>
          <div class="field">
            <label for="dsOpenHour">Opens at</label>
            <select id="dsOpenHour">
              <option value="-1" ${Number(displaySettings.openHour) === -1 ? "selected" : ""}>Current time</option>
              ${Array.from({ length: 24 }, (_, h) => `<option value="${h}" ${Number(displaySettings.openHour) === h ? "selected" : ""}>${formatHourOption(h)}</option>`).join("")}
            </select>
          </div>
        </div>
        <div class="field-row">
          <div class="field">
            <label for="dsDefAccount">Default calendar</label>
            <select id="dsDefAccount">
              <option value="personal" ${displaySettings.defaultAccount !== "work" ? "selected" : ""}>Personal</option>
              <option value="work" ${displaySettings.defaultAccount === "work" ? "selected" : ""}>Work</option>
            </select>
          </div>
          <div class="field">
            <label for="dsDefMins">Event length</label>
            <select id="dsDefMins">
              ${[15, 30, 45, 60, 90, 120].map((m) => `<option value="${m}" ${Number(displaySettings.defaultMinutes) === m ? "selected" : ""}>${m} min</option>`).join("")}
            </select>
          </div>
        </div>
        <div class="field">
          <label for="dsDefRemList">Default reminder list</label>
          <select id="dsDefRemList">
            <option value="" ${!displaySettings.defaultReminderList ? "selected" : ""}>Default list</option>
            ${(reminderLists || []).filter((l) => l.title).map((l) => `<option value="${esc(l.title)}" ${displaySettings.defaultReminderList === l.title ? "selected" : ""}>${esc(l.title)}</option>`).join("")}
          </select>
        </div>
        <div class="field-row">
          <div class="field">
            <label for="dsDefWorkCal">Default Work calendar</label>
            <select id="dsDefWorkCal">
              <option value="" ${!displaySettings.defaultWorkCalendar ? "selected" : ""}>Automatic</option>
              ${(calendars || []).filter((c) => c.account === "work" || c.account === "personal").map((c) => {
                const k = `${c.account}::${c.id || "primary"}`;
                const acct = c.account === "work" ? "Work" : "Personal";
                return `<option value="${esc(k)}" ${displaySettings.defaultWorkCalendar === k ? "selected" : ""}>${esc(c.name || c.id)} (${acct})</option>`;
              }).join("")}
            </select>
          </div>
          <div class="field">
            <label for="dsDefPersonalCal">Default Personal calendar</label>
            <select id="dsDefPersonalCal">
              <option value="" ${!displaySettings.defaultPersonalCalendar ? "selected" : ""}>Automatic</option>
              ${(calendars || []).filter((c) => c.account === "work" || c.account === "personal").map((c) => {
                const k = `${c.account}::${c.id || "primary"}`;
                const acct = c.account === "work" ? "Work" : "Personal";
                return `<option value="${esc(k)}" ${displaySettings.defaultPersonalCalendar === k ? "selected" : ""}>${esc(c.name || c.id)} (${acct})</option>`;
              }).join("")}
            </select>
          </div>
        </div>
        <div class="field">
          <label for="dsDefTrelloList">Default Trello list</label>
          <select id="dsDefTrelloList">
            <option value="" ${!displaySettings.defaultTrelloList ? "selected" : ""}>First available list</option>
            ${(trelloBoards || []).flatMap((b) => (b.lists || []).map((l) => `<option value="${esc(l.id)}" ${displaySettings.defaultTrelloList === l.id ? "selected" : ""}>${esc(b.name)} — ${esc(l.name)}</option>`)).join("")}
          </select>
        </div>
        <label class="checkbox-line">
          <input type="checkbox" id="dsAutoFocusTime" ${displaySettings.autoFocusTime !== false ? "checked" : ""}>
          <span>Auto-add “Focus Time” on work days</span>
        </label>
        ${(() => {
          const entries = Object.entries(unplannableTasks || {}).filter(([, v]) => String(v || "").trim()).sort((a, b) => String(a[1]).localeCompare(String(b[1])));
          if (!entries.length) return "";
          return `
          <div class="field" id="dsUnplannableSection" style="margin-top:4px">
            <label>Excluded from auto-planning</label>
            <div class="sync-switch-list">
              ${entries.map(([k, label]) => `
                <div class="sync-switch-row" data-unplan-row="${esc(k)}">
                  <span class="sync-switch-meta"><strong>${esc(label)}</strong></span>
                  <button type="button" class="pane-action" data-allow-task="${esc(k)}">Allow</button>
                </div>
              `).join("")}
            </div>
          </div>`;
        })()}
        <div class="obs-action-btns">
          <button type="button" class="btn-ghost" id="dsOpenCalMgrBtn">Manage calendars…</button>
          <button type="button" class="btn-ghost" id="dsOpenShortcutsBtn">Keyboard shortcuts (?)</button>
        </div>
      </div>
    </div>` : ""}

    ${prefSync ? `
    <div class="conn-section">
      <div class="conn-head">
        <h3>Preference Sync (this browser)</h3>
        <span class="status-tag tnum ${Object.values(prefSync).some(Boolean) ? "live" : ""}" id="prefSyncCountBadge">${Object.values(prefSync).filter(Boolean).length} / ${Object.keys(prefSync).length} on</span>
      </div>
      <p class="conn-help">These switches stay in this browser only. Turning a group on adopts server values and uploads local choices only for unset items; turning it off keeps local choices as they are.</p>
      <div class="sync-switch-list">
        ${[
          ["calendars", "Calendars", "Visible & hidden calendars per account"],
          ["calendarColors", "Calendar colors", "Custom hex colors per calendar"],
          ["hiddenEvents", "Hidden events", "Events hidden from the calendar view"],
          ["taskLists", "Task lists", "Visible Trello & Reminders lists"],
          ["icons", "Icons", "Custom title icons synced with Mac & iPhone"],
          ["appearance", "Appearance", "Theme (Paper, Brass, Midnight, System)"],
          ["layout", "Layout", "Visible hours, height, days & completed toggle"],
          ["newItems", "New items", "Default account, event length & reminder list"],
        ].map(([grp, label, desc]) => `
        <label class="sync-switch-row">
          <span class="sync-switch-meta">
            <strong>${esc(label)}</strong>
            <span>${esc(desc)}</span>
          </span>
          <input type="checkbox" data-pref-sync="${grp}" ${prefSync[grp] ? "checked" : ""}>
        </label>`).join("")}
        <label class="sync-switch-row">
          <span class="sync-switch-meta">
            <strong>Vault suggestions</strong>
            <span>Share note opens &amp; dismissals with Mac &amp; iPhone</span>
          </span>
          <input type="checkbox" data-vault-sync ${vaultUsageSync ? "checked" : ""}>
        </label>
        <div class="obs-action-btns">
          <button type="button" class="btn-ghost" id="dsOpenCalMgrBtn">Manage calendars…</button>
          <button type="button" class="btn-ghost" id="dsOpenShortcutsBtn">Keyboard shortcuts (?)</button>
        </div>
      </div>
    </div>` : ""}
    ${alertSettings ? (() => {
      const supported = typeof window !== "undefined" && "Notification" in window;
      const perm = supported ? Notification.permission : "unsupported";
      const statusNote = !supported
        ? "Browser notifications are not supported in this browser."
        : perm === "denied"
          ? "Notifications are blocked in your browser site settings."
          : perm === "granted"
            ? "Permission granted."
            : "You'll be asked for notification permission when enabled.";
      const muted = alertSettings.mutedCalendars || {};
      const isShown = typeof alertSettings.isCalendarShown === "function" ? alertSettings.isCalendarShown : () => true;
      const orderedCalendars = [...(calendars || [])].sort((a, b) => Number(Boolean(isShown(b))) - Number(Boolean(isShown(a))));
      const calRows = orderedCalendars.map((c) => {
        const cid = c.id || "primary";
        const key = `${c.account}/${cid}`;
        const acctLabel = c.account === "work" ? "Work" : c.account === "icloud" ? "iCloud" : "Personal";
        const shown = Boolean(isShown(c));
        const checked = shown && !muted[key];
        return `
          <label class="sync-switch-row" style="${shown ? "" : "opacity:0.6"}">
            <span class="sync-switch-meta">
              <strong>${esc(c.name || cid)}</strong>
              <span>${esc(acctLabel)}${shown ? "" : " · Hidden"}</span>
            </span>
            <input type="checkbox" data-alert-cal="${esc(key)}" ${checked ? "checked" : ""} ${shown ? "" : "disabled"}>
          </label>`;
      }).join("");
      return `
    <div class="conn-section">
      <div class="conn-head">
        <h3>Meeting Alerts (this browser)</h3>
        <span class="status-tag ${alertSettings.enabled && perm === "granted" ? "live" : ""}" id="alertsStatusBadge">${alertSettings.enabled ? (perm === "granted" ? "On" : "Blocked") : "Off"}</span>
      </div>
      <p class="conn-help" id="alertsPermNote">${esc(statusNote)}</p>
      <div class="field" style="gap:9px">
        <label class="checkbox-line">
          <input type="checkbox" id="alertsEnabledToggle" ${alertSettings.enabled ? "checked" : ""} ${!supported ? "disabled" : ""}>
          <span>Notify before upcoming meetings</span>
        </label>
        <div class="field">
          <label for="alertsLeadSelect">Alert timing</label>
          <select id="alertsLeadSelect">
            ${[0, 5, 10, 15, 30, 60].map((m) => `<option value="${m}" ${Number(alertSettings.leadMinutes) === m ? "selected" : ""}>${m === 0 ? "At start time" : `${m} minutes before`}</option>`).join("")}
          </select>
        </div>
        ${calRows ? `<div class="sync-switch-list">${calRows}</div>` : `<span class="hint">No calendars loaded yet.</span>`}
        <span class="hint">Hidden calendars automatically have alerts off.</span>
      </div>
    </div>`;
    })() : ""}
    ${status?.appVersion ? `
      <button type="button" class="settings-version-btn" id="openChangelogFromSettingsBtn" title="View changelog">
        <span>Lumetto <span class="tnum">${esc(status.appVersion)}</span></span>
        <span aria-hidden="true">›</span>
      </button>` : ""}
    </div>
  `;

  bodyEl.querySelectorAll("[data-conn-tab]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const next = btn.getAttribute("data-conn-tab");
      try { localStorage.setItem("lumetto.connTab", next); } catch { /* ignore */ }
      bodyEl.querySelectorAll("[data-conn-tab]").forEach((b) => {
        const on = b.getAttribute("data-conn-tab") === next;
        b.classList.toggle("active", on);
        b.setAttribute("aria-selected", String(on));
      });
      bodyEl.querySelectorAll("[data-conn-pane]").forEach((p) => {
        p.hidden = p.getAttribute("data-conn-pane") !== next;
      });
    });
  });

  bodyEl.querySelector("#dsOpenCalMgrBtn")?.addEventListener("click", () => onOpenCalendarManager?.());
  bodyEl.querySelector("#dsOpenShortcutsBtn")?.addEventListener("click", () => onOpenShortcuts?.());
  bodyEl.querySelector("#openChangelogFromSettingsBtn")?.addEventListener("click", () => onOpenChangelog?.());
  bodyEl.querySelector("#dsTheme")?.addEventListener("change", (e) => onUpdateSetting?.("appearance", "theme", e.target.value));
  bodyEl.querySelector("#dsHourHeight")?.addEventListener("change", (e) => onUpdateSetting?.("layout", "hourHeight", Number(e.target.value)));
  bodyEl.querySelector("#dsFirstHour")?.addEventListener("change", (e) => onUpdateSetting?.("layout", "firstHour", Number(e.target.value)));
  bodyEl.querySelector("#dsLastHour")?.addEventListener("change", (e) => onUpdateSetting?.("layout", "lastHour", Number(e.target.value)));
  bodyEl.querySelector("#dsOpenHour")?.addEventListener("change", (e) => onUpdateSetting?.("layout", "openHour", Number(e.target.value)));
  bodyEl.querySelector("#dsDefAccount")?.addEventListener("change", (e) => onUpdateSetting?.("newItems", "defaultAccount", e.target.value));
  bodyEl.querySelector("#dsDefMins")?.addEventListener("change", (e) => onUpdateSetting?.("newItems", "defaultMinutes", Number(e.target.value)));
  bodyEl.querySelector("#dsDefRemList")?.addEventListener("change", (e) => onUpdateSetting?.("newItems", "defaultReminderList", e.target.value));
  bodyEl.querySelector("#dsDefWorkCal")?.addEventListener("change", (e) => onUpdateSetting?.("newItems", "defaultWorkCalendar", e.target.value));
  bodyEl.querySelector("#dsDefPersonalCal")?.addEventListener("change", (e) => onUpdateSetting?.("newItems", "defaultPersonalCalendar", e.target.value));
  bodyEl.querySelector("#dsDefTrelloList")?.addEventListener("change", (e) => onUpdateSetting?.("newItems", "defaultTrelloList", e.target.value));
  bodyEl.querySelector("#dsAutoFocusTime")?.addEventListener("change", (e) => onUpdateSetting?.("newItems", "autoFocusTime", e.target.checked));
  bodyEl.querySelectorAll("[data-allow-task]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const key = btn.getAttribute("data-allow-task");
      if (!key) return;
      onAllowTask?.(key);
      btn.closest("[data-unplan-row]")?.remove();
      const list = bodyEl.querySelector("#dsUnplannableSection .sync-switch-list");
      if (list && !list.children.length) bodyEl.querySelector("#dsUnplannableSection")?.remove();
    });
  });
  bodyEl.querySelector("#alertsEnabledToggle")?.addEventListener("change", async (e) => {
    const res = await onUpdateAlerts?.({ enabled: e.target.checked });
    if (res && typeof res.enabled === "boolean") e.target.checked = res.enabled;
    const badge = bodyEl.querySelector("#alertsStatusBadge");
    const note = bodyEl.querySelector("#alertsPermNote");
    if (badge && res?.badge) {
      badge.textContent = res.badge;
      badge.classList.toggle("live", Boolean(res.live));
    }
    if (note && res?.note) note.textContent = res.note;
  });
  bodyEl.querySelector("#alertsLeadSelect")?.addEventListener("change", (e) => {
    onUpdateAlerts?.({ leadMinutes: Number(e.target.value) });
  });
  bodyEl.querySelectorAll("[data-alert-cal]").forEach((cb) => {
    cb.addEventListener("change", () => {
      onToggleMuteCalendar?.(cb.getAttribute("data-alert-cal"), !cb.checked);
    });
  });
  bodyEl.querySelector("[data-vault-sync]")?.addEventListener("change", (e) => onToggleVaultSync?.(e.target.checked));

  bodyEl.querySelectorAll("[data-pref-sync]").forEach((cb) => {
    cb.addEventListener("change", () => {
      onTogglePrefSync?.(cb.getAttribute("data-pref-sync"), cb.checked);
    });
  });

  bodyEl.querySelector("#mirrorForm")?.addEventListener("submit", (e) => {
    e.preventDefault();
    onSaveMirror?.({
      direction: bodyEl.querySelector("#mirrorDir").value,
      enabled: bodyEl.querySelector("#mirrorEnabled").checked,
      daysAhead: Number(bodyEl.querySelector("#mirrorDays")?.value) || 30,
      label: bodyEl.querySelector("#mirrorLabel")?.value.trim() || "Busy",
    });
  });
  bodyEl.querySelector("#mirrorPreviewBtn")?.addEventListener("click", () => {
    onSyncMirror?.({
      dryRun: true,
      direction: bodyEl.querySelector("#mirrorDir").value,
      days: Number(bodyEl.querySelector("#mirrorDays")?.value) || 30,
    });
  });
  bodyEl.querySelector("#mirrorSyncBtn")?.addEventListener("click", () => {
    onSyncMirror?.({
      dryRun: false,
      direction: bodyEl.querySelector("#mirrorDir").value,
      days: Number(bodyEl.querySelector("#mirrorDays")?.value) || 30,
    });
  });
  bodyEl.querySelector("#autoPrepForm")?.addEventListener("submit", (e) => {
    e.preventDefault();
    onSaveAutoPrep?.({
      enabled: bodyEl.querySelector("#autoPrepEnabled").checked,
      hour: Number(bodyEl.querySelector("#autoPrepHour").value),
      model: bodyEl.querySelector("#autoPrepModel").value.trim(),
    });
  });
  bodyEl.querySelector("#autoPrepPreviewBtn")?.addEventListener("click", () => {
    onRunAutoPrep?.({
      dryRun: true,
      model: bodyEl.querySelector("#autoPrepModel").value.trim() || null,
    });
  });
  bodyEl.querySelector("#autoPrepRunBtn")?.addEventListener("click", () => {
    onRunAutoPrep?.({
      dryRun: false,
      model: bodyEl.querySelector("#autoPrepModel").value.trim() || null,
    });
  });
  bodyEl.querySelector("#granolaDiscBtn")?.addEventListener("click", async () => {
    const ok = await confirmDialog({
      title: "Disconnect Granola?",
      message: "Stop syncing Granola meeting summaries into Obsidian? Existing notes will not be removed.",
      confirmLabel: "Disconnect",
      danger: true,
    });
    if (ok) onDisconnectGranola?.();
  });
  bodyEl.querySelector("#granolaForm")?.addEventListener("submit", (e) => {
    e.preventDefault();
    onSaveGranola?.({
      syncEnabled: bodyEl.querySelector("#granolaEnabled").checked,
      syncMode: bodyEl.querySelector("#granolaMode").value,
      lookbackDays: Number(bodyEl.querySelector("#granolaLookback").value) || 7,
      createIfMissing: bodyEl.querySelector("#granolaCreateMissing").checked,
      redirectUri: bodyEl.querySelector("#granolaRedirectUri").value.trim(),
    });
  });
  bodyEl.querySelector("#granolaPreviewBtn")?.addEventListener("click", () => {
    onSyncGranola?.({
      dryRun: true,
      lookbackDays: Number(bodyEl.querySelector("#granolaLookback").value) || 7,
    });
  });
  bodyEl.querySelector("#granolaSyncBtn")?.addEventListener("click", () => {
    onSyncGranola?.({
      dryRun: false,
      lookbackDays: Number(bodyEl.querySelector("#granolaLookback").value) || 7,
    });
  });

  bodyEl.querySelectorAll("[data-copy]").forEach((btn) => {
    btn.addEventListener("click", () => onCopy(btn.getAttribute("data-copy")));
  });
  bodyEl.querySelectorAll("[data-disc]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const acct = btn.getAttribute("data-disc");
      const ok = await confirmDialog({
        title: "Disconnect Google account?",
        message: `Disconnect ${acct === "work" ? "Work" : "Personal"} Google OAuth?`,
        confirmLabel: "Disconnect",
        danger: true,
      });
      if (ok) onDisconnectGoogle(acct);
    });
  });
  bodyEl.querySelectorAll("[data-revoke-tok]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const ok = await confirmDialog({
        title: "Revoke API token?",
        message: "Devices using this token will stop syncing immediately.",
        confirmLabel: "Revoke token",
        danger: true,
      });
      if (ok) onRevokeToken?.(btn.getAttribute("data-revoke-tok"));
    });
  });
  bodyEl.querySelector("#apiTokenForm")?.addEventListener("submit", (e) => {
    e.preventDefault();
    const name = bodyEl.querySelector("#apiTokenName").value.trim();
    if (name && onCreateToken) onCreateToken(name);
  });
  bodyEl.querySelector("#googleCredsForm").addEventListener("submit", (e) => {
    e.preventDefault();
    const uriVal = bodyEl.querySelector("#gRedirectUri").value.trim();
    const payload = {
      google_client_id: bodyEl.querySelector("#gClientId").value.trim() || null,
      google_client_secret: bodyEl.querySelector("#gClientSecret").value.trim() || null,
    };
    if (uriVal) payload.google_redirect_uri = uriVal;
    else if (g.customRedirectUri) payload.clear = ["google_redirect_uri"];
    onSave(payload);
  });
  bodyEl.querySelector("#trelloCredsForm").addEventListener("submit", (e) => {
    e.preventDefault();
    onSave({
      trello_api_key: bodyEl.querySelector("#tKey").value.trim() || null,
      trello_token: bodyEl.querySelector("#tToken").value.trim() || null,
    });
  });
  bodyEl.querySelector("#skykeepCredsForm")?.addEventListener("submit", (e) => {
    e.preventDefault();
    const binVal = bodyEl.querySelector("#skBin")?.value.trim() || "";
    if (binVal) onSave({ skykeep_bin: binVal });
    else onSave({ clear: ["skykeep_bin"] });
  });
  bodyEl.querySelector("#skClearBtn")?.addEventListener("click", () => {
    onSave({ clear: ["skykeep_bin"] });
  });
  const defaultAiUrls = {
    openai: "https://api.openai.com/v1",
    anthropic: "https://api.anthropic.com/v1",
    ollama: "http://localhost:11434/v1",
  };
  const aiProviderSel = bodyEl.querySelector("#aiProvider");
  const aiBaseUrlInp = bodyEl.querySelector("#aiBaseUrl");
  aiProviderSel?.addEventListener("change", () => {
    if (!aiBaseUrlInp) return;
    const nextUrl = defaultAiUrls[aiProviderSel.value];
    const cur = aiBaseUrlInp.value.trim();
    if (nextUrl && (!cur || Object.values(defaultAiUrls).includes(cur))) {
      aiBaseUrlInp.value = nextUrl;
    }
  });
  bodyEl.querySelector("#aiCredsForm")?.addEventListener("submit", (e) => {
    e.preventDefault();
    const payload = {
      ai_provider: bodyEl.querySelector("#aiProvider").value,
      ai_api_base_url: bodyEl.querySelector("#aiBaseUrl").value.trim() || null,
      ai_api_key: bodyEl.querySelector("#aiApiKey").value.trim() || null,
    };
    const defModel = bodyEl.querySelector("#aiDefaultModel").value.trim();
    if (defModel) payload.ai_default_model = defModel;
    else if (status.ai?.defaultModel) payload.clear = ["ai_default_model"];
    onSave(payload);
  });

  const connForms = ["#googleCredsForm", "#trelloCredsForm", "#skykeepCredsForm", "#aiCredsForm", "#mirrorForm", "#autoPrepForm", "#granolaForm"];
  const snapConnForms = () => connForms.map((sel) => captureFormSnapshot(bodyEl.querySelector(sel))).join("\u0002");
  const initConnSnap = snapConnForms();
  bodyEl._lumettoDirtyCheck = () => {
    if (!bodyEl.querySelector("#googleCredsForm")) return false;
    return snapConnForms() !== initConnSnap;
  };
}

export function renderOmnibarFields(container, type, { reminderLists, boards, writableCalendars = [], defaultAccount = "personal", defaultMinutes = 60, defaultReminderList = "", defaultWorkCalendar = "", defaultPersonalCalendar = "", defaultTrelloList = "" }) {
  if (type === "quick") {
    container.innerHTML = `
      <div class="field">
        <label for="obTitle">Natural-language capture</label>
        <input id="obTitle" type="text" required placeholder="Callie sync Thu 2pm 45m @work · Buy milk tomorrow 9am #rem" autofocus>
      </div>
      <div class="quick-preview" id="obQuickPreview" aria-live="polite">Start typing to review the parsed item before saving.</div>
      <div class="quick-hints">Tags: <code>@work</code>, <code>@personal</code>, <code>#rem</code>, <code>#trello</code>, <code>#ooo</code>, <code>Dec 28-30</code></div>
    `;
  } else if (type === "ooo") {
    const d = todayDateStr();
    container.innerHTML = `
      <div class="field"><label for="obTitle">Out of Office label</label><input id="obTitle" type="text" required value="Out of Office" autofocus></div>
      <div class="field-row">
        <div class="field"><label for="obStart">Start date</label><input id="obStart" type="date" required value="${esc(d)}"></div>
        <div class="field"><label for="obEnd">End date (inclusive)</label><input id="obEnd" type="date" required value="${esc(d)}"></div>
      </div>
      <div class="field">
        <label for="obDeclineMode">Auto-decline (Work)</label>
        <select id="obDeclineMode">
          <option value="declineAllConflictingInvitations">Decline new &amp; existing meetings</option>
          <option value="declineOnlyNewConflictingInvitations">Only decline new invitations</option>
          <option value="declineNone">Do not auto-decline</option>
        </select>
      </div>
      <div class="field"><label for="obDeclineMsg">Decline message</label><input id="obDeclineMsg" type="text" value="Declined because I am out of office."></div>
    `;
    bindLinkedStartEnd(container.querySelector("#obStart"), container.querySelector("#obEnd"), { isAllDay: true });
  } else if (type === "reminder") {
    const defId = (reminderLists || []).find((l) => l.title === defaultReminderList)?.id || "";
    const opts = (reminderLists || []).map((l) => `<option value="${esc(l.id)}" ${l.id === defId ? "selected" : ""}>${esc(l.title)}</option>`).join("");
    container.innerHTML = `
      <div class="field"><label for="obTitle">Reminder</label><input id="obTitle" type="text" required placeholder="e.g., Submit travel reimbursement" autofocus></div>
      <div class="field-row">
        <div class="field"><label for="obList">List</label><select id="obList">${opts || `<option value="">Default list</option>`}</select></div>
        <div class="field"><label for="obDue">Due (optional)</label><input id="obDue" type="datetime-local"></div>
      </div>
    `;
  } else if (type === "card") {
    const opts = (boards || [])
      .flatMap((b) => b.lists.map((l) => `<option value="${esc(l.id)}" ${defaultTrelloList && l.id === defaultTrelloList ? "selected" : ""}>${esc(b.name)} — ${esc(l.name)}</option>`))
      .join("");
    container.innerHTML = `
      <div class="field"><label for="obTitle">Card title</label><input id="obTitle" type="text" required placeholder="e.g., Draft Week 2 rubric" autofocus></div>
      <div class="field-row">
        <div class="field"><label for="obList">Board &amp; list</label><select id="obList" required>${opts}</select></div>
        <div class="field"><label for="obDue">Due (optional)</label><input id="obDue" type="datetime-local"></div>
      </div>
    `;
  } else {
    const [s, e] = defaultStartEnd(defaultMinutes);
    const defCalKey = defaultAccount === "work" ? defaultWorkCalendar : defaultPersonalCalendar;
    const defParsed = defCalKey ? parseCalendarChoice(defCalKey) : null;
    container.innerHTML = `
      <div class="field"><label for="obTitle">Event title</label><input id="obTitle" type="text" required placeholder="e.g., Coffee with advisor" autofocus></div>
      <div class="field-row">
        <div class="field"><label for="obAcct">Calendar</label><select id="obAcct">${renderWritableCalendarOptions(writableCalendars, defParsed ? defParsed.account : defaultAccount, { selectedCalendarId: defParsed ? defParsed.calendarId : null })}</select></div>
        <div class="field" style="justify-content:flex-end;padding-bottom:6px">
          <label class="checkbox-line">
            <input id="obAllDay" type="checkbox">
            <span>All-day</span>
          </label>
        </div>
      </div>
      <div class="field"><label for="obLoc">Location</label><input id="obLoc" type="text" placeholder="Optional"></div>
      <div class="field-row">
        <div class="field"><label for="obStart" id="obStartLabel">Start</label><input id="obStart" type="datetime-local" required value="${esc(s)}"></div>
        <div class="field"><label for="obEnd" id="obEndLabel">End</label><input id="obEnd" type="datetime-local" required value="${esc(e)}"></div>
      </div>
    `;
    const allDayCb = container.querySelector("#obAllDay");
    const sInp = container.querySelector("#obStart");
    const eInp = container.querySelector("#obEnd");
    bindLinkedStartEnd(sInp, eInp, { isAllDay: false });
    allDayCb?.addEventListener("change", () => {
      const ad = allDayCb.checked;
      const curS = sInp.value;
      const curE = eInp.value;
      sInp.type = ad ? "date" : "datetime-local";
      eInp.type = ad ? "date" : "datetime-local";
      container.querySelector("#obStartLabel").textContent = ad ? "Start date" : "Start";
      container.querySelector("#obEndLabel").textContent = ad ? "End date (inclusive)" : "End";
      if (ad) {
        sInp.value = curS ? curS.slice(0, 10) : todayDateStr();
        eInp.value = curE ? curE.slice(0, 10) : sInp.value;
      } else {
        const [ds, de] = defaultStartEnd(defaultMinutes);
        sInp.value = curS ? `${curS.slice(0, 10)}T09:00` : ds;
        eInp.value = curE ? `${curE.slice(0, 10)}T10:00` : de;
      }
      bindLinkedStartEnd(sInp, eInp, { isAllDay: ad });
    });
  }
}

function computeFocusBlocksClient(selectedBlocks, targetDateStr, existingEvents = []) {
  if (!selectedBlocks?.length || !targetDateStr) return [];
  const dParts = String(targetDateStr).slice(0, 10).split("-").map(Number);
  if (dParts.length !== 3 || dParts.some((n) => !Number.isFinite(n))) return [];
  const dayDate = new Date(dParts[0], dParts[1] - 1, dParts[2]);
  const dow = dayDate.getDay();
  if (dow === 0 || dow === 6) return [];
  const dayStart = new Date(dParts[0], dParts[1] - 1, dParts[2], 0, 0, 0).getTime();
  const dayEnd = dayStart + 86400000;
  for (const ev of existingEvents || []) {
    if (ev.eventType !== "outOfOffice" || !ev.allDay || ev.myResponse === "declined") continue;
    const es = new Date(ev.start).getTime();
    const ee = ev.end ? new Date(ev.end).getTime() : es + 86400000;
    if (Number.isFinite(es) && es < dayEnd && ee > dayStart) return [];
  }
  const sorted = selectedBlocks
    .map((b) => ({ s: new Date(b.start).getTime(), e: new Date(b.end).getTime(), sRaw: b.start, eRaw: b.end }))
    .filter((b) => Number.isFinite(b.s) && Number.isFinite(b.e) && b.e > b.s)
    .sort((a, b) => a.s - b.s);
  const dayTotalTasks = sorted.length;
  if (dayTotalTasks < 2) return [];
  const dayTotalMins = sorted.reduce((acc, b) => acc + Math.round((b.e - b.s) / 60000), 0);
  const maxGapMs = 30 * 60000;
  const clusters = [];
  for (const b of sorted) {
    const mins = Math.round((b.e - b.s) / 60000);
    const prev = clusters[clusters.length - 1];
    if (prev && b.s - prev.e <= maxGapMs) {
      if (b.e > prev.e) {
        prev.e = b.e;
        prev.eRaw = b.eRaw;
      }
      prev.taskCount += 1;
      prev.taskMinutes += mins;
    } else {
      clusters.push({ s: b.s, e: b.e, sRaw: b.sRaw, eRaw: b.eRaw, taskCount: 1, taskMinutes: mins });
    }
  }
  const existingFocus = (existingEvents || [])
    .filter((ev) => ev.myResponse !== "declined" && !ev.allDay && String(ev.summary || "").toLowerCase().includes("focus time"))
    .map((ev) => ({ s: new Date(ev.start).getTime(), e: new Date(ev.end).getTime() }))
    .filter((x) => Number.isFinite(x.s) && Number.isFinite(x.e));
  const out = [];
  for (const cl of clusters) {
    const qualifies = (cl.taskCount >= 2 && cl.taskMinutes >= 60) || (dayTotalTasks >= 2 && dayTotalMins >= 90 && cl.taskMinutes >= 45);
    if (!qualifies) continue;
    if (existingFocus.some((ef) => ef.s < cl.e && ef.e > cl.s)) continue;
    const dur = Math.max(15, Math.round((cl.e - cl.s) / 60000));
    const fmtTime = (ms) => new Date(ms).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
    out.push({
      title: "Focus Time",
      start: cl.sRaw,
      end: cl.eRaw,
      durationMinutes: dur,
      taskCount: cl.taskCount,
      description: `Protected focus block scheduled by Lumetto (${cl.taskCount} tasks · ${fmtDur(dur)})`,
      label: `${fmtTime(cl.s)} – ${fmtTime(cl.e)} (${fmtDur(dur)})`,
    });
  }
  return out;
}

function mountOrganizePlanner(container, {
  windowMode = false,
  initialStart = "",
  initialEnd = "",
  defaultAccount = "work",
  defaultWorkCalendar = "",
  autoFocusTime = true,
  existingEvents = [],
  unplannableTitles = [],
  writableCalendars = [],
  hiddenTaskLists = [],
  onExcludeTask = null,
  onPlan,
  onApply,
  onClose,
}) {
  let account = defaultAccount === "personal" ? "personal" : "work";
  let calendarId = "primary";
  let addFocus = Boolean(autoFocusTime);
  const parsedWorkDef = defaultWorkCalendar ? parseCalendarChoice(defaultWorkCalendar) : { account: "work", calendarId: "primary" };
  let focusAccount = parsedWorkDef.account;
  let focusCalendarId = parsedWorkDef.calendarId;
  let targetDate = "";
  let lookaheadDays = 14;
  let sources = "all";
  let includeUndated = true;
  const savedWorkStart = Number(localStorage.getItem("lumetto.organizeWorkStart"));
  const savedWorkEnd = Number(localStorage.getItem("lumetto.organizeWorkEnd"));
  let workStart = Number.isFinite(savedWorkStart) && savedWorkStart >= 5 && savedWorkStart <= 21 ? Math.round(savedWorkStart) : 9;
  let workEnd = Number.isFinite(savedWorkEnd) && savedWorkEnd > workStart && savedWorkEnd <= 22 ? Math.round(savedWorkEnd) : Math.max(workStart + 1, 16);
  let lastPlan = null;
  let selectedIdx = new Set();

  const fmtHourOpt = (h) => (h === 0 ? "12 AM" : h < 12 ? `${h} AM` : h === 12 ? "12 PM" : `${h - 12} PM`);
  const workStartOpts = Array.from({ length: 7 }, (_, i) => i + 6)
    .map((h) => `<option value="${h}"${h === workStart ? " selected" : ""}>${fmtHourOpt(h)}</option>`).join("");
  const workEndOpts = Array.from({ length: 9 }, (_, i) => i + 12)
    .map((h) => `<option value="${h}"${h === workEnd ? " selected" : ""}>${fmtHourOpt(h)}</option>`).join("");

  const rangeFieldsHtml = windowMode
    ? `<div class="field">
          <label for="orgWinStart">Start</label>
          <input type="datetime-local" id="orgWinStart" value="${esc(initialStart)}">
        </div>
        <div class="field">
          <label for="orgWinEnd">End</label>
          <input type="datetime-local" id="orgWinEnd" value="${esc(initialEnd)}">
        </div>`
    : `<div class="field">
          <label for="orgDate">Target day</label>
          <input type="date" id="orgDate" value="">
        </div>
        <div class="field">
          <label for="orgWorkStart">Work start</label>
          <select id="orgWorkStart">${workStartOpts}</select>
        </div>
        <div class="field">
          <label for="orgWorkEnd">Work end</label>
          <select id="orgWorkEnd">${workEndOpts}</select>
        </div>`;

  container.innerHTML = `
    <div class="conn-section" style="padding:11px 12px">
      <div class="tb-chunk-grid">
        ${rangeFieldsHtml}
        <div class="field">
          <label for="orgAccount">Calendar</label>
          <select id="orgAccount">
            ${renderWritableCalendarOptions(writableCalendars, account, { showHours: !windowMode })}
          </select>
        </div>
        <div class="field">
          <label for="orgLookahead">Pull from next</label>
          <select id="orgLookahead">
            <option value="3">3 days</option>
            <option value="7">7 days</option>
            <option value="14" selected>14 days</option>
            <option value="30">30 days</option>
          </select>
        </div>
        <div class="field${windowMode ? " tb-span-2" : ""}">
          <label for="orgSources">Sources</label>
          <select id="orgSources">
            <option value="all" selected>All tasks</option>
            <option value="trello">Trello only</option>
            <option value="reminders">Reminders only</option>
          </select>
        </div>
      </div>
      <div style="display:flex;align-items:center;justify-content:space-between;margin-top:8px;gap:8px">
        <label class="checkbox-line">
          <input type="checkbox" id="orgUndated" checked>
          <span>Include undated</span>
        </label>
        <button type="button" class="pane-action" id="orgReplanBtn">Re-plan</button>
      </div>
    </div>
    <div id="orgFocusMount"></div>
    <div id="orgPlanMount" class="slot-list"><span class="hint">Finding open gaps and pulling upcoming tasks…</span></div>
    <div class="drawer-actions">
      
      <div class="drawer-actions-right">
        <button type="button" class="btn-ghost" id="orgCloseBtn">Close</button>
        <button type="button" class="btn-primary tnum" id="orgApplyBtn" disabled>Book selected</button>
      </div>
    </div>
  `;

  const mount = container.querySelector("#orgPlanMount");
  const focusMount = container.querySelector("#orgFocusMount");
  const applyBtn = container.querySelector("#orgApplyBtn");
  const dateInput = container.querySelector("#orgDate");
  const winStartInput = container.querySelector("#orgWinStart");
  const winEndInput = container.querySelector("#orgWinEnd");

  const workStartSelect = container.querySelector("#orgWorkStart");
  const workEndSelect = container.querySelector("#orgWorkEnd");

  const getActiveFocusBlocks = () => {
    const chosen = (lastPlan?.blocks || []).filter((_, idx) => selectedIdx.has(idx));
    const dateStr = lastPlan?.date || (windowMode ? (winStartInput?.value || "").slice(0, 10) : targetDate);
    return computeFocusBlocksClient(chosen, dateStr, existingEvents);
  };

  const renderFocusSection = () => {
    if (!focusMount) return;
    const focusBlocks = getActiveFocusBlocks();
    if (!focusBlocks.length) {
      focusMount.innerHTML = "";
      return;
    }
    const itemsHtml = focusBlocks
      .map((fb) => `<div class="org-block-sub tnum" style="margin-top:4px">Focus Time · ${esc(fb.label)} · ${fb.taskCount} tasks</div>`)
      .join("");
    focusMount.innerHTML = `
      <div class="conn-section" style="padding:10px 12px;margin-bottom:8px">
        <label class="checkbox-line">
          <input type="checkbox" id="orgFocusToggle" ${addFocus ? "checked" : ""}>
          <span><strong>Add “Focus Time” to Work calendar</strong></span>
        </label>
        ${addFocus ? `
          <div class="field" style="margin-top:8px">
            <label for="orgFocusCal">Work calendar</label>
            <select id="orgFocusCal">${renderWritableCalendarOptions(writableCalendars, focusAccount, { selectedCalendarId: focusCalendarId })}</select>
          </div>
          ${itemsHtml}
        ` : ""}
      </div>
    `;
    focusMount.querySelector("#orgFocusToggle")?.addEventListener("change", (e) => {
      addFocus = e.target.checked;
      renderFocusSection();
      updateApplyBtn();
    });
    focusMount.querySelector("#orgFocusCal")?.addEventListener("change", (e) => {
      const picked = parseCalendarChoice(e.target.value);
      focusAccount = picked.account;
      focusCalendarId = picked.calendarId;
    });
  };

  const isAllTrelloSelected = () => {
    const chosen = (lastPlan?.blocks || []).filter((_, idx) => selectedIdx.has(idx));
    return chosen.length > 0 && chosen.every((b) => String(b.source || "trello").toLowerCase() === "trello");
  };

  const updateApplyBtn = () => {
    const n = selectedIdx.size;
    applyBtn.disabled = n === 0;
    const willFocus = addFocus && getActiveFocusBlocks().length > 0;
    const verb = isAllTrelloSelected() ? "Schedule" : "Book";
    const base = n ? `${verb} selected (${n})` : "Schedule selected";
    applyBtn.textContent = willFocus ? `${base} + Focus Time` : base;
  };

  const renderPlan = () => {
    if (!lastPlan) return;
    const blocks = lastPlan.blocks || [];
    const unsch = lastPlan.unscheduled || [];
    const sum = lastPlan.summary || {};
    if (!blocks.length) {
      mount.innerHTML = `<span class="hint">No open gaps or matching tasks fit in this ${windowMode ? "time slot" : `day (${esc(lastPlan.date)})`}.</span>`;
      updateApplyBtn();
      return;
    }
    const pulled = sum.pulledForwardCount ? ` · ${sum.pulledForwardCount} pulled from future days` : "";
    const summaryText = `${fmtDur(sum.bookedMinutes || 0)} planned across ${blocks.length} task${blocks.length === 1 ? "" : "s"}${pulled}`;
    const blocksHtml = blocks.map((b, idx) => {
      const badgeCls = b.bucket === "overdue" ? "overdue" : b.bucket === "pulled_forward" ? "pulled" : b.bucket === "today" ? "today" : "undated";
      const srcLabel = b.source === "reminder" ? "Rem" : "Trello";
      const partialNote = b.isPartial ? ` · part of ${fmtDur(b.estimatedMinutes)}` : "";
      return `
        <div class="org-block-row" style="align-items:flex-start;gap:8px">
          <label style="display:flex;align-items:flex-start;gap:8px;flex:1;min-width:0;cursor:pointer">
            <input type="checkbox" data-org-chk="${idx}" ${selectedIdx.has(idx) ? "checked" : ""}>
            <span class="org-block-meta">
              <span class="org-block-title">${esc(b.title)}</span>
              <span class="org-block-sub tnum">${esc(b.label)}${esc(partialNote)}</span>
              <span class="org-block-tags">
                <span class="org-badge src">${srcLabel}</span>
                <span class="org-badge ${badgeCls}">${esc(b.reason)}</span>
              </span>
            </span>
          </label>
          ${onExcludeTask ? `<button type="button" class="pane-action" data-org-exclude="${idx}" title="Never suggest in Organize my day" style="flex-shrink:0">Don’t plan</button>` : ""}
        </div>`;
    }).join("");
    const unschHtml = unsch.length
      ? `<details class="agent-action-preview" style="margin-top:6px"><summary>Didn't fit (<span class="tnum">${unsch.length}</span>)</summary><ul class="agent-list">${unsch.slice(0, 20).map((u) => `<li>${esc(u.title)} (${esc(u.reason)})</li>`).join("")}</ul></details>`
      : "";
    mount.innerHTML = `<div class="tb-plan-summary tnum">${esc(summaryText)}</div>${blocksHtml}${unschHtml}`;
    mount.querySelectorAll("[data-org-chk]").forEach((cb) => {
      cb.addEventListener("change", () => {
        const i = Number(cb.getAttribute("data-org-chk"));
        if (cb.checked) selectedIdx.add(i);
        else selectedIdx.delete(i);
        renderFocusSection();
        updateApplyBtn();
      });
    });
    mount.querySelectorAll("[data-org-exclude]").forEach((btn) => {
      btn.addEventListener("click", (e) => {
        e.preventDefault();
        e.stopPropagation();
        const i = Number(btn.getAttribute("data-org-exclude"));
        const blk = blocks[i];
        if (!blk?.title) return;
        onExcludeTask?.(blk.title);
        runPlan({ useCurrentDate: true });
      });
    });
    renderFocusSection();
    updateApplyBtn();
  };

  const runPlan = async ({ useCurrentDate = true } = {}) => {
    const picked = parseCalendarChoice(container.querySelector("#orgAccount").value);
    account = picked.account;
    calendarId = picked.calendarId;
    lookaheadDays = Number(container.querySelector("#orgLookahead").value) || 14;
    sources = container.querySelector("#orgSources").value || "all";
    includeUndated = container.querySelector("#orgUndated").checked;
    mount.innerHTML = `<span class="hint">Finding open gaps and pulling upcoming tasks…</span>`;
    applyBtn.disabled = true;
    try {
      const payload = {
        account,
        calendarId,
        lookaheadDays,
        sources,
        includeUndated,
        excludeLists: hiddenTaskLists,
      };
      if (windowMode) {
        const sv = winStartInput?.value || "";
        const ev = winEndInput?.value || "";
        if (!sv || !ev) {
          mount.innerHTML = `<span class="hint">Choose both a start and end time.</span>`;
          return;
        }
        payload.windowStart = new Date(sv).toISOString();
        payload.windowEnd = new Date(ev).toISOString();
      } else {
        targetDate = useCurrentDate ? (dateInput?.value || "") : "";
        payload.date = targetDate || null;
        if (workStartSelect && workEndSelect) {
          workStart = Math.max(5, Math.min(21, Number(workStartSelect.value) || 9));
          workEnd = Math.max(workStart + 1, Math.min(22, Number(workEndSelect.value) || 16));
          workStartSelect.value = String(workStart);
          workEndSelect.value = String(workEnd);
          localStorage.setItem("lumetto.organizeWorkStart", String(workStart));
          localStorage.setItem("lumetto.organizeWorkEnd", String(workEnd));
        }
        payload.workStart = workStart;
        payload.workEnd = workEnd;
      }
      lastPlan = await onPlan(payload);
      if (!windowMode && lastPlan?.date && dateInput && !dateInput.value) dateInput.value = lastPlan.date;
      selectedIdx = new Set((lastPlan?.blocks || []).map((_, i) => i));
      renderPlan();
    } catch (err) {
      mount.innerHTML = `<span class="hint">${esc(err.message)}</span>`;
    }
  };

  container.querySelector("#orgReplanBtn").addEventListener("click", () => runPlan({ useCurrentDate: true }));
  container.querySelector("#orgAccount").addEventListener("change", () => runPlan({ useCurrentDate: true }));
  container.querySelector("#orgLookahead").addEventListener("change", () => runPlan({ useCurrentDate: true }));
  container.querySelector("#orgSources").addEventListener("change", () => runPlan({ useCurrentDate: true }));
  container.querySelector("#orgUndated").addEventListener("change", () => runPlan({ useCurrentDate: true }));
  dateInput?.addEventListener("change", () => runPlan({ useCurrentDate: true }));
  workStartSelect?.addEventListener("change", () => runPlan({ useCurrentDate: true }));
  workEndSelect?.addEventListener("change", () => runPlan({ useCurrentDate: true }));
  winStartInput?.addEventListener("change", () => runPlan({ useCurrentDate: true }));
  winEndInput?.addEventListener("change", () => runPlan({ useCurrentDate: true }));
  container.querySelector("#orgCloseBtn").addEventListener("click", onClose);
  applyBtn.addEventListener("click", async () => {
    if (!lastPlan || !selectedIdx.size) return;
    const chosen = (lastPlan.blocks || [])
      .filter((_, idx) => selectedIdx.has(idx))
      .map((b) => ({
        title: b.title,
        start: b.start,
        end: b.end,
        source: b.source,
        taskId: b.taskId,
      }));
    const chosenFocus = addFocus
      ? getActiveFocusBlocks().map((fb) => ({
          title: fb.title,
          start: fb.start,
          end: fb.end,
          description: fb.description,
        }))
      : [];
    applyBtn.disabled = true;
    applyBtn.textContent = isAllTrelloSelected() ? "Scheduling…" : "Booking…";
    try {
      await onApply({
        account,
        calendarId,
        blocks: chosen,
        focusBlocks: chosenFocus,
        focusAccount,
        focusCalendarId,
      });
    } catch (err) {
      applyBtn.disabled = false;
      updateApplyBtn();
      mount.insertAdjacentHTML("afterbegin", `<div class="notice-banner error"><span>${esc(err.message)}</span></div>`);
    }
  });

  runPlan({ useCurrentDate: false });
}

export function openSearchJumpDrawer({
  titleEl,
  bodyEl,
  events = [],
  reminders = [],
  cards = [],
  anchorDateStr = "",
  onJumpDate,
  onSelectEvent,
  onSelectReminder,
  onSelectCard,
  onSelectNote = null,
  onRemoteSearch = null,
}) {
  titleEl.textContent = "Search & Jump to Date";
  bodyEl.innerHTML = `
    <div class="field" style="gap:12px">
      <div class="field">
        <label for="sjQuery">Search events, tasks &amp; notes</label>
        <input id="sjQuery" type="search" placeholder="Search titles, locations, attendees, or notes…" autofocus>
      </div>
      <div class="seg-tabs" role="tablist" aria-label="Search scope">
        <button type="button" class="seg-tab active" data-sj-scope="all" role="tab" aria-selected="true">All</button>
        <button type="button" class="seg-tab" data-sj-scope="events" role="tab" aria-selected="false">Events</button>
        <button type="button" class="seg-tab" data-sj-scope="tasks" role="tab" aria-selected="false">Tasks</button>
        <button type="button" class="seg-tab" data-sj-scope="notes" role="tab" aria-selected="false">Notes</button>
      </div>
      <form id="sjDateForm" class="field">
        <label for="sjDate">Jump to date</label>
        <div class="field-due-row">
          <input id="sjDate" type="date" value="${esc(anchorDateStr)}">
          <button type="submit" class="btn-primary">Jump</button>
          <button type="button" class="btn-ghost" id="sjTodayBtn">Today</button>
        </div>
      </form>
      <div id="sjStatus" class="hint" hidden></div>
      <div class="search-result-list" id="sjResults" aria-live="polite"></div>
    </div>
  `;

  const qInput = bodyEl.querySelector("#sjQuery");
  const resultsEl = bodyEl.querySelector("#sjResults");
  const statusEl = bodyEl.querySelector("#sjStatus");
  let scope = "all";
  let remoteTimer = null;
  let searchSeq = 0;
  let remoteHits = null;

  const tokenize = (raw) => String(raw || "").toLowerCase().split(/\s+/).filter(Boolean);
  const matchesTokens = (tokens, fields) => {
    if (!tokens.length) return true;
    const hay = fields.filter(Boolean).join(" ").toLowerCase();
    return tokens.every((t) => hay.includes(t));
  };

  const eventKey = (ev) => `${ev.account || ""}/${ev.calendarId || ""}/${ev.id || ""}`;
  const sortEventHits = (list) => {
    const nowMs = Date.now();
    return list.sort((a, b) => {
      const am = a.item?.start ? new Date(a.item.start).getTime() : NaN;
      const bm = b.item?.start ? new Date(b.item.start).getTime() : NaN;
      const aValid = Number.isFinite(am);
      const bValid = Number.isFinite(bm);
      if (!aValid && !bValid) return String(a.title).localeCompare(String(b.title));
      if (!aValid) return 1;
      if (!bValid) return -1;
      const aUp = am >= nowMs;
      const bUp = bm >= nowMs;
      if (aUp !== bUp) return aUp ? -1 : 1;
      return aUp ? am - bm : bm - am;
    });
  };

  const renderResults = () => {
    const q = (qInput?.value || "").trim();
    const tokens = tokenize(q);
    const wantsEvents = scope === "all" || scope === "events";
    const wantsTasks = scope === "all" || scope === "tasks";
    const wantsNotes = scope === "all" || scope === "notes";

    const evHits = [];
    if (wantsEvents) {
      const seenEv = new Set();
      const evPool = [...(remoteHits?.events || []), ...(events || [])];
      for (const ev of evPool) {
        const k = eventKey(ev);
        if (seenEv.has(k)) continue;
        const att = (ev.attendees || []).flatMap((a) => [a?.name, a?.email]);
        const fields = [ev.summary, ev.location, ev.description, ev.calendarName, ev.account, ev.organizer?.name, ev.organizer?.email, ...att];
        const isRemote = (remoteHits?.events || []).includes(ev);
        if (!isRemote && q && !matchesTokens(tokens, fields)) continue;
        seenEv.add(k);
        const dStr = String(ev.start || "").slice(0, 10);
        evHits.push({
          kind: "event",
          title: ev.summary || "Untitled",
          meta: `${dStr}${ev.allDay ? " · All day" : ""}${ev.location ? ` · ${ev.location}` : ""}`,
          pill: ev.account === "work" ? "Work" : ev.account === "icloud" ? "iCloud" : "Personal",
          pillCls: ev.account === "work" ? "work" : ev.account === "icloud" ? "rem" : "personal",
          item: ev,
        });
      }
      sortEventHits(evHits);
    }

    const taskHits = [];
    if (wantsTasks) {
      const seenRem = new Set();
      const remPool = [...(remoteHits?.reminders || []), ...(reminders || [])];
      for (const r of remPool) {
        if (seenRem.has(r.id)) continue;
        const isRemote = (remoteHits?.reminders || []).includes(r);
        if (!isRemote && q && !matchesTokens(tokens, [r.title, r.listTitle, r.notes])) continue;
        seenRem.add(r.id);
        taskHits.push({
          kind: "reminder",
          sortKey: String(r.due || "9999"),
          title: r.title || "Untitled reminder",
          meta: `${r.due ? String(r.due).slice(0, 10) : "Undated"} · ${r.listTitle || "Reminders"}`,
          pill: "Rem",
          pillCls: "rem",
          item: r,
        });
      }

      const seenCard = new Set();
      const cardPool = [...(remoteHits?.cards || []), ...(cards || [])];
      for (const c of cardPool) {
        if (seenCard.has(c.id)) continue;
        const isRemote = (remoteHits?.cards || []).includes(c);
        const clFields = (c.checklists || []).flatMap((cl) => [cl.name, ...(cl.items || []).map((ci) => ci.name)]);
        if (!isRemote && q && !matchesTokens(tokens, [c.name, c.boardName, c.listName, c.desc, ...clFields])) continue;
        seenCard.add(c.id);
        taskHits.push({
          kind: "card",
          sortKey: String(c.due || "9999"),
          title: c.name || "Untitled card",
          meta: `${c.due ? String(c.due).slice(0, 10) : "Undated"} · ${c.boardName || "Trello"}`,
          pill: "Trello",
          pillCls: "trello",
          item: c,
        });
      }
      taskHits.sort((a, b) => a.sortKey.localeCompare(b.sortKey));
    }

    const noteHits = [];
    if (wantsNotes && remoteHits?.notes?.length) {
      for (const n of remoteHits.notes) {
        noteHits.push({
          kind: "note",
          title: n.title || n.relPath || n.path || "Untitled note",
          meta: [n.folder, n.date, n.snippet].filter(Boolean).join(" · ").slice(0, 120),
          pill: "Note",
          pillCls: "work",
          item: n,
        });
      }
    }

    const shown = [...evHits.slice(0, 25), ...taskHits.slice(0, 25), ...noteHits.slice(0, 20)];
    if (!shown.length) {
      const msg = q
        ? `No matches for "${esc(q)}"${scope !== "all" ? ` in ${esc(scope)}` : ""}.`
        : "Type to search events, reminders, Trello cards, and vault notes.";
      resultsEl.innerHTML = `<div class="empty-state"><strong>${q ? "No matches" : "Search Lumetto"}</strong><span>${msg}</span></div>`;
      return;
    }
    resultsEl.innerHTML = shown.map((h, i) => `
      <button type="button" class="search-result-row" data-sj-idx="${i}">
        <span class="search-result-title">${esc(h.title)}</span>
        <span class="search-result-meta">
          <span class="kind-pill ${h.pillCls}">${esc(h.pill)}</span>
          <span class="tnum">${esc(h.meta)}</span>
        </span>
      </button>
    `).join("");
    resultsEl.querySelectorAll("[data-sj-idx]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const hit = shown[Number(btn.getAttribute("data-sj-idx"))];
        if (!hit) return;
        if (hit.kind === "event") onSelectEvent?.(hit.item);
        else if (hit.kind === "reminder") onSelectReminder?.(hit.item);
        else if (hit.kind === "card") onSelectCard?.(hit.item);
        else if (hit.kind === "note") onSelectNote?.(hit.item);
      });
    });
  };

  const triggerSearch = () => {
    clearTimeout(remoteTimer);
    remoteHits = null;
    renderResults();
    const q = (qInput?.value || "").trim();
    if (!onRemoteSearch || q.length < 2) {
      if (statusEl) {
        statusEl.hidden = true;
        statusEl.textContent = "";
      }
      return;
    }
    const seq = ++searchSeq;
    if (statusEl) {
      statusEl.hidden = false;
      statusEl.textContent = "Searching full history & vault…";
    }
    remoteTimer = setTimeout(async () => {
      try {
        const res = await onRemoteSearch({ q, scope });
        if (seq !== searchSeq || !bodyEl.isConnected) return;
        remoteHits = res || null;
        renderResults();
      } catch {
        // Keep local results quietly on offline / error.
      } finally {
        if (seq === searchSeq && statusEl && statusEl.isConnected) {
          statusEl.hidden = true;
          statusEl.textContent = "";
        }
      }
    }, 250);
  };

  bodyEl.querySelectorAll("[data-sj-scope]").forEach((btn) => {
    btn.addEventListener("click", () => {
      scope = btn.getAttribute("data-sj-scope") || "all";
      bodyEl.querySelectorAll("[data-sj-scope]").forEach((b) => {
        const on = b === btn;
        b.classList.toggle("active", on);
        b.setAttribute("aria-selected", String(on));
      });
      triggerSearch();
    });
  });

  qInput?.addEventListener("input", triggerSearch);
  bodyEl.querySelector("#sjDateForm")?.addEventListener("submit", (e) => {
    e.preventDefault();
    const val = bodyEl.querySelector("#sjDate")?.value;
    if (val) onJumpDate?.(val);
  });
  bodyEl.querySelector("#sjTodayBtn")?.addEventListener("click", () => onJumpDate?.("today"));
  renderResults();
  setTimeout(() => qInput?.focus(), 20);
}

export function openGotTimeDrawer({
  titleEl,
  bodyEl,
  onFindSlots,
  onCopy,
  onBookSlot,
  onClose,
}) {
  titleEl.textContent = "Got Time?";
  bodyEl.innerHTML = `
    <div class="field" style="gap:12px">
      <div class="field-row">
        <div class="field">
          <label for="gtDuration">Duration</label>
          <select id="gtDuration">
            ${[15, 30, 45, 60, 90, 120].map((m) => `<option value="${m}" ${m === 60 ? "selected" : ""}>${m} min</option>`).join("")}
          </select>
        </div>
        <div class="field">
          <label for="gtDays">Look ahead</label>
          <select id="gtDays">
            ${[3, 5, 7, 14].map((d) => `<option value="${d}" ${d === 5 ? "selected" : ""}>${d} days</option>`).join("")}
          </select>
        </div>
      </div>
      <div class="field-row">
        <div class="field">
          <label for="gtWorkStart">From</label>
          <select id="gtWorkStart">
            ${Array.from({ length: 15 }, (_, i) => i + 6).map((h) => `<option value="${h}" ${h === 9 ? "selected" : ""}>${formatHourOption(h)}</option>`).join("")}
          </select>
        </div>
        <div class="field">
          <label for="gtWorkEnd">To</label>
          <select id="gtWorkEnd">
            ${Array.from({ length: 15 }, (_, i) => i + 10).map((h) => `<option value="${h}" ${h === 16 ? "selected" : ""}>${formatHourOption(h)}</option>`).join("")}
          </select>
        </div>
        <div class="field">
          <label for="gtBuffer">Buffer</label>
          <select id="gtBuffer">
            ${[0, 10, 15, 30].map((b) => `<option value="${b}" ${b === 15 ? "selected" : ""}>${b}m</option>`).join("")}
          </select>
        </div>
      </div>
      <div class="obs-action-btns">
        <button type="button" class="btn-primary" id="gtRefreshBtn">Find open times</button>
        <button type="button" class="btn-ghost" id="gtCopyAllBtn" disabled>Copy all times</button>
      </div>
      <div id="gtResults" aria-live="polite"><span class="hint">Loading open slots…</span></div>
      <div class="drawer-actions">
        <div></div>
        <button type="button" class="btn-ghost" id="gtCloseBtn">Done</button>
      </div>
    </div>
  `;

  const resultsEl = bodyEl.querySelector("#gtResults");
  const copyAllBtn = bodyEl.querySelector("#gtCopyAllBtn");
  let lastSlots = [];

  const loadSlots = async () => {
    const duration = Number(bodyEl.querySelector("#gtDuration").value) || 60;
    const days = Number(bodyEl.querySelector("#gtDays").value) || 5;
    const workStart = Number(bodyEl.querySelector("#gtWorkStart").value) || 9;
    const workEnd = Math.max(workStart + 1, Number(bodyEl.querySelector("#gtWorkEnd").value) || 16);
    const buffer = Number(bodyEl.querySelector("#gtBuffer").value) || 0;
    resultsEl.innerHTML = `<span class="hint">Checking your calendar…</span>`;
    copyAllBtn.disabled = true;
    try {
      const res = await onFindSlots({ days, duration, workStart, workEnd, buffer });
      const slots = Array.isArray(res?.slots) ? res.slots : [];
      lastSlots = slots;
      if (!slots.length) {
        resultsEl.innerHTML = `<div class="empty-state"><strong>No open slots</strong><span>Try a shorter duration, smaller buffer, or more days.</span></div>`;
        return;
      }
      copyAllBtn.disabled = false;
      const byDay = new Map();
      for (const s of slots) {
        const dKey = String(s.start || "").slice(0, 10) || "Available";
        if (!byDay.has(dKey)) byDay.set(dKey, []);
        byDay.get(dKey).push(s);
      }
      resultsEl.innerHTML = Array.from(byDay.entries()).map(([day, items]) => {
        const dt = new Date(`${day}T12:00:00`);
        const dayTitle = Number.isNaN(dt.getTime()) ? day : dt.toLocaleDateString([], { weekday: "short", month: "short", day: "numeric" });
        const rows = items.map((s) => {
          const idx = slots.indexOf(s);
          return `
            <div class="slot-row">
              <span class="tnum">${esc(s.label || `${s.start}–${s.end}`)}</span>
              <div class="obs-action-btns">
                <button type="button" class="pane-action" data-gt-copy="${idx}">Copy</button>
                <button type="button" class="pane-action" data-gt-book="${idx}">Book</button>
              </div>
            </div>`;
        }).join("");
        return `<div class="gt-day-group"><div class="gt-day-title">${esc(dayTitle)}</div>${rows}</div>`;
      }).join("");
      resultsEl.querySelectorAll("[data-gt-copy]").forEach((btn) => {
        btn.addEventListener("click", () => {
          const slot = lastSlots[Number(btn.getAttribute("data-gt-copy"))];
          if (slot) onCopy?.(slot.label || `${slot.start} – ${slot.end}`);
        });
      });
      resultsEl.querySelectorAll("[data-gt-book]").forEach((btn) => {
        btn.addEventListener("click", () => {
          const slot = lastSlots[Number(btn.getAttribute("data-gt-book"))];
          if (slot) onBookSlot?.(slot);
        });
      });
    } catch (err) {
      resultsEl.innerHTML = `<div class="notice-banner error"><span>${esc(err.message || "Could not fetch free slots.")}</span></div>`;
    }
  };

  bodyEl.querySelector("#gtRefreshBtn")?.addEventListener("click", loadSlots);
  bodyEl.querySelector("#gtCloseBtn")?.addEventListener("click", () => onClose?.());
  copyAllBtn?.addEventListener("click", () => {
    if (!lastSlots.length) return;
    const text = lastSlots.slice(0, 12).map((s) => `- ${s.label || `${s.start} – ${s.end}`}`).join("\n");
    onCopy?.(text);
  });
  ["#gtDuration", "#gtDays", "#gtWorkStart", "#gtWorkEnd", "#gtBuffer"].forEach((sel) => {
    bodyEl.querySelector(sel)?.addEventListener("change", loadSlots);
  });
  loadSlots();
}

export function openOrganizeDayDrawer({
  titleEl,
  bodyEl,
  defaultAccount = "work",
  defaultWorkCalendar = "",
  autoFocusTime = true,
  existingEvents = [],
  unplannableTitles = [],
  writableCalendars = [],
  hiddenTaskLists = [],
  onExcludeTask = null,
  onPlan,
  onApply,
  onClose,
}) {
  titleEl.textContent = "Organize my day";
  mountOrganizePlanner(bodyEl, {
    windowMode: false,
    defaultAccount,
    defaultWorkCalendar,
    autoFocusTime,
    existingEvents,
    unplannableTitles,
    writableCalendars,
    hiddenTaskLists,
    onExcludeTask,
    onPlan,
    onApply,
    onClose,
  });
}

