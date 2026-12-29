import { esc, extractMeetingUrl, safeHref } from "./calendar.js";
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
  const cancelBtn = dlg.querySelector("#confirmCancelBtn");
  if (titleEl) titleEl.textContent = title;
  if (msgEl) msgEl.textContent = message;
  if (okBtn) {
    okBtn.textContent = confirmLabel;
    okBtn.className = danger ? "btn-danger" : "btn-primary";
  }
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
    const meetUrl = curEvent && !isOoo ? extractMeetingUrl(curEvent) : null;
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
    const guestGlyph = { accepted: "✓", tentative: "~", declined: "✕", needsAction: "?" };
    const guestHtml = attendees.length
      ? `<div class="rsvp-guests">
          ${attendees.slice(0, 8).map((a) => {
            const st = a.responseStatus || "needsAction";
            const label = a.name || a.email || "Guest";
            return `<div class="rsvp-guest ${esc(st)}"><span class="rsvp-guest-mark" aria-hidden="true">${guestGlyph[st] || "?"}</span><span class="rsvp-guest-name">${esc(label)}${a.self ? " (you)" : ""}</span></div>`;
          }).join("")}
          ${attendees.length > 8 ? `<div class="rsvp-guest-more">+${attendees.length - 8} more</div>` : ""}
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
            <button type="button" class="rsvp-scope-btn ${rsvpScope === "this" ? "active" : ""}" data-rsvp-scope="this" ${rsvpBusy ? "disabled" : ""}>This event</button>
            <button type="button" class="rsvp-scope-btn ${rsvpScope === "all" ? "active" : ""}" data-rsvp-scope="all" ${rsvpBusy ? "disabled" : ""}>All events</button>
          </div>` : ""}
          ${guestHtml}
        </div>`
      : guestHtml
        ? `<div class="rsvp-card">${organizerLabel ? `<div class="rsvp-organizer">Organizer: ${esc(organizerLabel)}</div>` : ""}${guestHtml}</div>`
        : "";

    const multiCalHtml = members.length > 1
      ? `<div class="ev-cal-tabs-wrap">
          <div class="ev-cal-tabs-head">Appears in ${members.length} calendars</div>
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
      ${meetUrl ? `<a class="btn-primary" href="${esc(meetUrl)}" target="_blank" rel="noreferrer" style="text-decoration:none;align-self:flex-start">Join video meeting</a>` : ""}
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
        ? `<div class="notice-banner"><strong>Read-only via disconnected</strong><span>Connect Google OAuth for ${esc(baseAccount === "work" ? "Work" : "Personal")} in Connections to edit or delete this event.</span></div>`
        : curEvent?.source === "skykeep"
          ? `<div class="notice-banner"><strong>Read-only via SkyKeep</strong><span>${esc(curEvent?.calendarName || "iCloud")} events are read-only in the web UI (SkyKeep CLI does not support editing or deleting calendar events).</span></div>`
          : curEvent?.source === "eventkit"
            ? `<div class="notice-banner"><strong>Read-only via EventKit</strong><span>${esc(curEvent?.calendarName || "iCloud")} events are read-only in the web UI (Apple Reminders (EventKit) does not support editing or deleting events).</span></div>`
            : `<div class="notice-banner"><strong>Read-only calendar</strong><span>${esc(curEvent?.calendarName || "This calendar")} does not grant edit access, so this event cannot be edited, dragged, or deleted.</span></div>`) : ""}
      ${isNew && !readOnly ? `
      <div class="seg" role="group" aria-label="Event type" style="align-self:flex-start">
        <button type="button" class="seg-btn ${!isOoo ? "active" : ""}" data-ev-type="default">Standard Event</button>
        <button type="button" class="seg-btn ${isOoo ? "active" : ""}" data-ev-type="outOfOffice">Out of Office (Work)</button>
      </div>` : ""}
      ${isOoo ? `<div class="notice-banner"><span>Creates a Google Workspace <strong>Out of Office</strong> block on <code></code> that can automatically decline conflicting meetings.</span></div>` : ""}
      <form id="evForm" class="field" style="gap:12px">
        <div class="field">
          <label for="evSummary">Title</label>
          <input id="evSummary" type="text" required value="${esc(defaultTitle)}" ${readOnly ? "disabled" : ""}>
        </div>
        <div class="field-row">
          <div class="field">
            <label for="evAccount">Account</label>
            <select id="evAccount" ${!isNew || readOnly || isOoo ? "disabled" : ""}>
              ${baseAccount === "icloud"
                ? `<option value="icloud" selected>iCloud (${esc(curEvent?.calendarName || "Calendar")})</option>`
                : `<option value="work" ${baseAccount === "work" || isOoo ? "selected" : ""}>Work</option>
                   <option value="personal" ${baseAccount === "personal" && !isOoo ? "selected" : ""}>Personal</option>`}
            </select>
          </div>
          ${isOoo ? `
          <div class="field" style="justify-content:flex-end;padding-bottom:6px">
            <label class="checkbox-line">
              <input id="evAllDay" type="checkbox" ${isAllDay ? "checked" : ""} ${readOnly ? "disabled" : ""}>
              <span>Full day(s)</span>
            </label>
          </div>` : `
          <div class="field">
            <label for="evLocation">Location</label>
            <input id="evLocation" type="text" value="${esc(defaultLocation)}" ${readOnly ? "disabled" : ""}>
          </div>`}
        </div>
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
              <input type="search" id="evIconSearch" placeholder="Search icons…" value="${esc(iconQuery)}">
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
    bodyEl.querySelector("#evDeleteBtn")?.addEventListener("click", async () => {
      const ok = await confirmDialog({
        title: "Delete event?",
        message: `Permanently delete "${curEvent?.summary || "this event"}"?`,
        confirmLabel: "Delete event",
        danger: true,
      });
      if (ok) onDelete(curEvent);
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
      const payload = {
        account: isOoo ? "work" : bodyEl.querySelector("#evAccount").value,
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

function renderWritableCalendarOptions(writableCalendars, defaultAccount = "work", { showHours = false } = {}) {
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
  const preferred = preferredPool.find((c) => c.primary || c.id === "primary") || preferredPool[0] || list[0];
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

  const dlVal = toDateOnlyInput(dueIso);
  container.innerHTML = `
    <div class="conn-section" style="padding:11px 12px">
      <div class="conn-head">
        <h3>Time-Block (Auto-Chunk)</h3>
        <div class="obs-action-btns">
          ${onFindSingleSlot ? `<button type="button" class="pane-action" data-tb-single>Quick 1h slot</button>` : ""}
        </div>
      </div>
      <div class="tb-chunk-grid">
        <div class="field">
          <label>Total hours</label>
          <input type="number" data-tb-hours min="0.25" max="40" step="0.25" value="2">
          <div class="tb-presets">
            ${[1, 2, 4, 6].map((h) => `<button type="button" class="tb-preset-btn" data-tb-preset="${h}">${h}h</button>`).join("")}
          </div>
        </div>
        <div class="field">
          <label>Min chunk</label>
          <select data-tb-min>
            <option value="15">15m</option>
            <option value="30" selected>30m</option>
            <option value="45">45m</option>
            <option value="60">60m</option>
            <option value="90">90m</option>
          </select>
        </div>
        <div class="field">
          <label>Max chunk</label>
          <select data-tb-max>
            <option value="60">1h</option>
            <option value="90">1h 30m</option>
            <option value="120" selected>2h</option>
            <option value="180">3h</option>
          </select>
        </div>
        <div class="field">
          <label>Calendar</label>
          <select data-tb-account>
            ${renderWritableCalendarOptions(writableCalendars, defaultAccount, { showHours: true })}
          </select>
        </div>
        <div class="field tb-span-2">
          <label>Deadline (optional)</label>
          <input type="date" data-tb-deadline value="${esc(dlVal)}">
        </div>
      </div>
      <div class="obs-action-btns" style="margin-top:8px">
        <button type="button" class="btn-primary" data-tb-plan>Plan chunks</button>
      </div>
      <div data-tb-results class="slot-list" style="margin-top:8px">
        <span class="hint">Splits multi-hour work across open gaps (respects Work 9–4 &amp; OOO).</span>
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
      <div class="tb-plan-summary ${remMins > 0 ? "warn" : ""}">${esc(summaryText)}</div>
      ${plannedChunks.map((ch, idx) => `
        <div class="tb-chunk-row">
          <span class="tnum">${esc(ch.label)}</span>
          <button type="button" class="tb-chunk-remove" data-tb-rm="${idx}" title="Remove this slot" aria-label="Remove slot">&times;</button>
        </div>`).join("")}
      <div class="obs-action-btns" style="margin-top:6px">
        <button type="button" class="btn-primary" data-tb-book-all>Book all (${plannedChunks.length} block${plannedChunks.length === 1 ? "" : "s"})</button>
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
      btn.textContent = "Booking…";
      const { account, calendarId } = parseCalendarChoice(container.querySelector("[data-tb-account]").value);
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
        btn.textContent = `Book all (${plannedChunks.length})`;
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
          <button type="button" class="pane-action" data-book-slot="${idx}">Book</button>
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
    const { account, calendarId } = parseCalendarChoice(container.querySelector("[data-tb-account]").value);
    const deadline = container.querySelector("[data-tb-deadline]").value || null;
    const workStart = account === "personal" ? 8 : 9;
    const workEnd = account === "personal" ? 20 : 16;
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
        includeWeekends: account === "personal",
      });
      plannedChunks = [...(res.chunks || [])];
      planMeta = { requestedMinutes: res.requestedMinutes || totalMinutes, minChunk: minChunkMinutes };
      renderPlanResults();
    } catch (err) {
      resultsEl.innerHTML = `<span class="hint">${esc(err.message)}</span>`;
    }
  });
}

export function openReminderDrawer({ titleEl, bodyEl, reminder, lists, writableCalendars = [], onSave, onDelete, onToggle, onPlanChunks, onBookBatch, onClose }) {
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
        <div class="field-row" style="align-items:center">
          <input id="remDue" type="${initAllDay ? "date" : "datetime-local"}" value="${esc(initDueVal)}" style="flex:1">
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

export function openCardDrawer({ titleEl, bodyEl, card, boards, writableCalendars = [], onOpenObsidianNote, onFindObsidianPin, onObsidianError, onFindFreeSlots, onBookSlot, onPlanChunks, onBookBatch, onSave, onArchive, onToggleCheckItem, onClose }) {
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

export function openEmailTaskDrawer({
  titleEl,
  bodyEl,
  message,
  reminderLists = [],
  boards = [],
  defaultAccount = "personal",
  defaultMinutes = 60,
  defaultReminderList = "",
  onCreateReminder,
  onCreateCard,
  onCreateEvent,
  onArchiveEmail,
  onClose,
}) {
  let kind = "reminder";
  const senderClean = String(message.sender || "").replace(/<.*>/, "").trim();
  const initialNotes = [
    senderClean ? `From: ${senderClean}` : "",
    message.snippet || "",
    message.webUrl ? `Email: ${message.webUrl}` : "",
  ].filter(Boolean).join("\n");
  const defaultRemId = (reminderLists || []).find((l) => l.title === defaultReminderList)?.id || "";
  const [defS] = defaultStartEnd(defaultMinutes);
  let draftTitle = message.subject || "";
  let draftNotes = initialNotes;
  let draftDue = "";
  let draftStart = defS;
  let draftMinutes = Math.max(15, Math.min(120, Number(defaultMinutes) || 60));
  let draftAccount = defaultAccount === "work" ? "work" : "personal";
  let draftRemList = defaultRemId;
  let draftCardList = boards[0]?.lists?.[0]?.id || "";
  let archiveAfter = false;

  const render = () => {
    titleEl.textContent = "File email as task";
    const remOpts = `<option value="" ${!draftRemList ? "selected" : ""}>Default list</option>` +
      (reminderLists || []).map((l) => `<option value="${esc(l.id)}" ${l.id === draftRemList ? "selected" : ""}>${esc(l.title)}</option>`).join("");
    const cardOpts = (boards || [])
      .flatMap((b) => (b.lists || []).map((l) => `<option value="${esc(l.id)}" ${l.id === draftCardList ? "selected" : ""}>${esc(b.name)} — ${esc(l.name)}</option>`))
      .join("");
    const lenOpts = Array.from(new Set([15, 30, 45, 60, 90, 120, draftMinutes]))
      .sort((a, b) => a - b)
      .map((m) => `<option value="${m}" ${m === draftMinutes ? "selected" : ""}>${m} minutes</option>`)
      .join("");

    bodyEl.innerHTML = `
      <form id="mailTaskForm" class="field" style="gap:12px">
        <div class="field">
          <label for="mtTitle">Title</label>
          <input id="mtTitle" type="text" required value="${esc(draftTitle)}">
        </div>
        <div class="seg" role="group" aria-label="Destination" style="align-self:flex-start">
          <button type="button" class="seg-btn ${kind === "reminder" ? "active" : ""}" data-mt-kind="reminder">Reminder</button>
          <button type="button" class="seg-btn ${kind === "card" ? "active" : ""}" data-mt-kind="card">Trello</button>
          <button type="button" class="seg-btn ${kind === "event" ? "active" : ""}" data-mt-kind="event">Calendar</button>
        </div>
        ${kind === "reminder" ? `
          <div class="field-row">
            <div class="field"><label for="mtRemList">Reminder list</label><select id="mtRemList">${remOpts}</select></div>
            <div class="field"><label for="mtDue">Due (optional)</label><input id="mtDue" type="datetime-local" value="${esc(draftDue)}"></div>
          </div>` : kind === "card" ? `
          <div class="field-row">
            <div class="field"><label for="mtCardList">Board &amp; list</label><select id="mtCardList" required>${cardOpts || `<option value="">No Trello lists</option>`}</select></div>
            <div class="field"><label for="mtDue">Due (optional)</label><input id="mtDue" type="datetime-local" value="${esc(draftDue)}"></div>
          </div>` : `
          <div class="field-row">
            <div class="field"><label for="mtAccount">Calendar</label><select id="mtAccount"><option value="personal" ${draftAccount === "personal" ? "selected" : ""}>Personal</option><option value="work" ${draftAccount === "work" ? "selected" : ""}>Work</option></select></div>
            <div class="field"><label for="mtLength">Length</label><select id="mtLength">${lenOpts}</select></div>
          </div>
          <div class="field"><label for="mtStart">Start</label><input id="mtStart" type="datetime-local" required value="${esc(draftStart)}"></div>`}
        <div class="field">
          <label for="mtNotes">Notes</label>
          <textarea id="mtNotes">${esc(draftNotes)}</textarea>
        </div>
        <label class="checkbox-line">
          <input id="mtArchive" type="checkbox" ${archiveAfter ? "checked" : ""}>
          <span>Archive the email too</span>
        </label>
        <div class="drawer-actions">
          ${message.webUrl ? `<a class="btn-ghost" href="${esc(message.webUrl)}" target="_blank" rel="noreferrer" style="text-decoration:none">Open in Gmail</a>` : ""}
          <div class="drawer-actions-right">
            <button type="button" class="btn-ghost" id="mtCancelBtn">Cancel</button>
            <button type="submit" class="btn-primary">Add</button>
          </div>
        </div>
      </form>
    `;

    const captureDraft = () => {
      draftTitle = bodyEl.querySelector("#mtTitle")?.value ?? draftTitle;
      draftNotes = bodyEl.querySelector("#mtNotes")?.value ?? draftNotes;
      draftDue = bodyEl.querySelector("#mtDue")?.value ?? draftDue;
      draftStart = bodyEl.querySelector("#mtStart")?.value ?? draftStart;
      draftMinutes = Number(bodyEl.querySelector("#mtLength")?.value) || draftMinutes;
      draftAccount = bodyEl.querySelector("#mtAccount")?.value || draftAccount;
      draftRemList = bodyEl.querySelector("#mtRemList")?.value ?? draftRemList;
      draftCardList = bodyEl.querySelector("#mtCardList")?.value || draftCardList;
      archiveAfter = Boolean(bodyEl.querySelector("#mtArchive")?.checked);
    };

    bodyEl.querySelectorAll("[data-mt-kind]").forEach((btn) => {
      btn.addEventListener("click", () => {
        captureDraft();
        kind = btn.getAttribute("data-mt-kind");
        render();
      });
    });
    bodyEl.querySelector("#mtCancelBtn")?.addEventListener("click", onClose);
    bodyEl.querySelector("#mailTaskForm")?.addEventListener("submit", async (e) => {
      e.preventDefault();
      captureDraft();
      const title = draftTitle.trim();
      if (!title) return;
      let ok = false;
      if (kind === "reminder") {
        ok = await onCreateReminder?.({
          title,
          listId: draftRemList || null,
          due: draftDue ? new Date(draftDue).toISOString() : null,
        });
      } else if (kind === "card") {
        if (!draftCardList) return;
        ok = await onCreateCard?.({
          name: title,
          listId: draftCardList,
          due: draftDue ? new Date(draftDue).toISOString() : null,
          desc: draftNotes.trim(),
        });
      } else {
        const sDt = new Date(draftStart);
        const eDt = new Date(sDt.getTime() + draftMinutes * 60000);
        ok = await onCreateEvent?.({
          account: draftAccount,
          summary: title,
          start: sDt.toISOString(),
          end: eDt.toISOString(),
          allDay: false,
          description: draftNotes.trim(),
          eventType: "default",
        });
      }
      if (ok && archiveAfter) await onArchiveEmail?.(message);
      if (ok) onClose?.();
    });
  };
  render();
}

export function openConnectionsDrawer({ titleEl, bodyEl, status, tokens = [], mirrorConfig = null, autoPrepConfig = null, aiModels = [], newlyCreatedToken = null, prefSync = null, displaySettings = null, reminderLists = [], vaultUsageSync = true, onUpdateSetting, onToggleVaultSync, onTogglePrefSync, onSave, onDisconnectGoogle, onCopy, onCreateToken, onRevokeToken, onSaveMirror, onSyncMirror, onSaveAutoPrep, onRunAutoPrep }) {
  titleEl.textContent = "Settings & Connections";
  const g = status.google || {};
  const t = status.trello || {};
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
    <div class="conn-section">
      <div class="conn-head">
        <h3>Google Calendar OAuth</h3>
        <span class="status-tag ${g.oauthConfigured ? "live" : "warn"}">${g.oauthConfigured ? "Ready" : "Setup needed"}</span>
      </div>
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
        <div class="oauth-info"><strong>Work</strong><span> · ${work.connected ? "OAuth live" : "Disconnected"}</span></div>
        ${work.connected
          ? `<div class="oauth-btns">
              <a class="btn-ghost" href="/api/v1/auth/google/start?account=work" style="text-decoration:none">Reconnect</a>
              <button type="button" class="btn-ghost" data-disc="work">Disconnect</button>
            </div>`
          : `<a class="btn-primary" href="/api/v1/auth/google/start?account=work" style="text-decoration:none">Connect Work</a>`}
      </div>
      <div class="oauth-row">
        <div class="oauth-info"><strong>Personal</strong><span> · ${personal.connected ? "OAuth live" : "Disconnected"}</span></div>
        ${personal.connected
          ? `<div class="oauth-btns">
              <a class="btn-ghost" href="/api/v1/auth/google/start?account=personal" style="text-decoration:none">Reconnect</a>
              <button type="button" class="btn-ghost" data-disc="personal">Disconnect</button>
            </div>`
          : `<a class="btn-primary" href="/api/v1/auth/google/start?account=personal" style="text-decoration:none">Connect Personal</a>`}
      </div>
    </div>

    <div class="conn-section">
      <div class="conn-head">
        <h3>Trello API</h3>
        <span class="status-tag ${t.configured ? "live" : "warn"}">${t.configured ? "Configured" : "Not set"}</span>
      </div>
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

    <div class="conn-section">
      <div class="conn-head">
        <h3>Apple Calendar &amp; Reminders</h3>
        <span class="status-tag ${status.skykeep?.connected ? "live" : status.skykeep?.configured ? "warn" : "live"}">${status.skykeep?.connected ? "SkyKeep live" : status.skykeep?.configured ? esc(status.skykeep?.status || "Offline") : "Native on Apple"}</span>
      </div>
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

    <div class="conn-section">
      <div class="conn-head">
        <h3>Markdown / Obsidian Vault</h3>
        <span class="status-tag ${status.obsidian?.connected ? "live" : "warn"}">${status.obsidian?.connected ? "Connected" : "Missing"}</span>
      </div>
      <p class="conn-help">${esc(status.obsidian?.detail || "Direct local Markdown indexing.")} Hidden dot-folders plus <code>private</code>, <code>backups</code>, and <code>templates</code> are excluded automatically.</p>
      <div class="code-box"><span>${esc(status.obsidian?.vaultPath || "(not set — configure LUMETTO_VAULT_PATH)")}</span></div>
    </div>

    <div class="conn-section">
      <div class="conn-head">
        <h3>AI Assistant (BYOK)</h3>
        <span class="status-tag ${status.ai?.configured ? "live" : "warn"}">${status.ai?.configured ? "Configured" : "Setup needed"}</span>
      </div>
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

    <div class="conn-section">
      <div class="conn-head">
        <h3>Overnight Meeting Auto-Prep</h3>
        <span class="status-tag ${autoPrepConfig?.running || autoPrepConfig?.enabled ? "live" : ""}">${autoPrepConfig?.running ? "Running…" : autoPrepConfig?.enabled ? "Scheduled" : "Off"}</span>
      </div>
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

    <div class="conn-section">
      <div class="conn-head">
        <h3>Native App API Tokens</h3>
        <span class="status-tag ${tokens.length ? "live" : ""}">${tokens.length} active</span>
      </div>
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
        <input id="apiTokenName" type="text" required placeholder="e.g., iPhone App or Shortcuts">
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

    <div class="conn-section">
      <div class="conn-head">
        <h3>Privacy Shield (Busy Mirroring)</h3>
        <span class="status-tag ${mirrorConfig?.enabled ? "live" : ""}">${mirrorConfig?.enabled ? "Auto" : "Manual"}</span>
      </div>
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
        <div class="obs-action-btns">
          <button type="submit" class="btn-ghost">Save settings</button>
          <button type="button" class="pane-action" id="mirrorPreviewBtn">Preview (Dry Run)</button>
          <button type="button" class="btn-primary" id="mirrorSyncBtn">Sync now</button>
        </div>
      </form>
    </div>

    </div>
    <div class="field" style="gap:14px" data-conn-pane="display" ${activeTab === "display" ? "" : "hidden"}>
    ${displaySettings ? `
    <div class="conn-section">
      <div class="conn-head">
        <h3>Display &amp; Defaults</h3>
      </div>
      <div class="field" style="gap:9px">
        <div class="field-row">
          <div class="field">
            <label for="dsTheme">Theme</label>
            <select id="dsTheme">
              <option value="Paper" ${displaySettings.themePref === "Paper" ? "selected" : ""}>Paper (Linen Light)</option>
              <option value="Brass" ${displaySettings.themePref === "Brass" ? "selected" : ""}>Brass (Obsidian Dark)</option>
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
      </div>
    </div>` : ""}

    ${prefSync ? `
    <div class="conn-section">
      <div class="conn-head">
        <h3>Preference Sync (this browser)</h3>
        <span class="status-tag ${Object.values(prefSync).some(Boolean) ? "live" : ""}">${Object.values(prefSync).filter(Boolean).length} / ${Object.keys(prefSync).length} on</span>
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
      </div>
    </div>` : ""}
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

  bodyEl.querySelector("#dsTheme")?.addEventListener("change", (e) => onUpdateSetting?.("appearance", "theme", e.target.value));
  bodyEl.querySelector("#dsHourHeight")?.addEventListener("change", (e) => onUpdateSetting?.("layout", "hourHeight", Number(e.target.value)));
  bodyEl.querySelector("#dsFirstHour")?.addEventListener("change", (e) => onUpdateSetting?.("layout", "firstHour", Number(e.target.value)));
  bodyEl.querySelector("#dsLastHour")?.addEventListener("change", (e) => onUpdateSetting?.("layout", "lastHour", Number(e.target.value)));
  bodyEl.querySelector("#dsOpenHour")?.addEventListener("change", (e) => onUpdateSetting?.("layout", "openHour", Number(e.target.value)));
  bodyEl.querySelector("#dsDefAccount")?.addEventListener("change", (e) => onUpdateSetting?.("newItems", "defaultAccount", e.target.value));
  bodyEl.querySelector("#dsDefMins")?.addEventListener("change", (e) => onUpdateSetting?.("newItems", "defaultMinutes", Number(e.target.value)));
  bodyEl.querySelector("#dsDefRemList")?.addEventListener("change", (e) => onUpdateSetting?.("newItems", "defaultReminderList", e.target.value));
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
    });
  });
  bodyEl.querySelector("#mirrorPreviewBtn")?.addEventListener("click", () => {
    onSyncMirror?.({ dryRun: true, direction: bodyEl.querySelector("#mirrorDir").value });
  });
  bodyEl.querySelector("#mirrorSyncBtn")?.addEventListener("click", () => {
    onSyncMirror?.({ dryRun: false, direction: bodyEl.querySelector("#mirrorDir").value });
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

  const connForms = ["#googleCredsForm", "#trelloCredsForm", "#skykeepCredsForm", "#aiCredsForm", "#mirrorForm", "#autoPrepForm"];
  const snapConnForms = () => connForms.map((sel) => captureFormSnapshot(bodyEl.querySelector(sel))).join("\u0002");
  const initConnSnap = snapConnForms();
  bodyEl._lumettoDirtyCheck = () => {
    if (!bodyEl.querySelector("#googleCredsForm")) return false;
    return snapConnForms() !== initConnSnap;
  };
}

export function renderOmnibarFields(container, type, { reminderLists, boards, defaultAccount = "personal", defaultMinutes = 60, defaultReminderList = "" }) {
  if (type === "quick") {
    container.innerHTML = `
      <div class="field">
        <label for="obTitle">Natural-language capture</label>
        <input id="obTitle" type="text" required placeholder="Callie sync Thu 2pm 45m @work · Buy milk tomorrow 9am #rem" autofocus>
      </div>
      <div class="quick-preview" id="obQuickPreview">Try tags like <code>@work</code>, <code>#rem</code>, <code>#trello</code>, <code>#ooo</code>, or <code>Dec 28-30</code>.</div>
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
      .flatMap((b) => b.lists.map((l) => `<option value="${esc(l.id)}">${esc(b.name)} — ${esc(l.name)}</option>`))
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
    container.innerHTML = `
      <div class="field"><label for="obTitle">Event title</label><input id="obTitle" type="text" required placeholder="e.g., Coffee with advisor" autofocus></div>
      <div class="field-row">
        <div class="field"><label for="obAcct">Account</label><select id="obAcct"><option value="work" ${defaultAccount === "work" ? "selected" : ""}>Work</option><option value="personal" ${defaultAccount !== "work" ? "selected" : ""}>Personal</option></select></div>
        <div class="field"><label for="obLoc">Location</label><input id="obLoc" type="text" placeholder="Optional"></div>
      </div>
      <div class="field-row">
        <div class="field"><label for="obStart">Start</label><input id="obStart" type="datetime-local" required value="${esc(s)}"></div>
        <div class="field"><label for="obEnd">End</label><input id="obEnd" type="datetime-local" required value="${esc(e)}"></div>
      </div>
    `;
    bindLinkedStartEnd(container.querySelector("#obStart"), container.querySelector("#obEnd"), { isAllDay: false });
  }
}

function mountOrganizePlanner(container, {
  windowMode = false,
  initialStart = "",
  initialEnd = "",
  defaultAccount = "work",
  writableCalendars = [],
  hiddenTaskLists = [],
  onPlan,
  onApply,
  onClose,
}) {
  let account = defaultAccount === "personal" ? "personal" : "work";
  let calendarId = "primary";
  let targetDate = "";
  let lookaheadDays = 14;
  let sources = "all";
  let includeUndated = true;
  let lastPlan = null;
  let selectedIdx = new Set();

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
    <div id="orgPlanMount" class="slot-list"><span class="hint">Finding open gaps and pulling upcoming tasks…</span></div>
    <div class="drawer-actions">
      
      <div class="drawer-actions-right">
        <button type="button" class="btn-ghost" id="orgCloseBtn">Close</button>
        <button type="button" class="btn-primary" id="orgApplyBtn" disabled>Book selected</button>
      </div>
    </div>
  `;

  const mount = container.querySelector("#orgPlanMount");
  const applyBtn = container.querySelector("#orgApplyBtn");
  const dateInput = container.querySelector("#orgDate");
  const winStartInput = container.querySelector("#orgWinStart");
  const winEndInput = container.querySelector("#orgWinEnd");

  const updateApplyBtn = () => {
    const n = selectedIdx.size;
    applyBtn.disabled = n === 0;
    applyBtn.textContent = n ? `Book selected (${n})` : "Book selected";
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
        <label class="org-block-row">
          <input type="checkbox" data-org-chk="${idx}" ${selectedIdx.has(idx) ? "checked" : ""}>
          <span class="org-block-meta">
            <span class="org-block-title">${esc(b.title)}</span>
            <span class="org-block-sub tnum">${esc(b.label)}${esc(partialNote)}</span>
            <span class="org-block-tags">
              <span class="org-badge src">${srcLabel}</span>
              <span class="org-badge ${badgeCls}">${esc(b.reason)}</span>
            </span>
          </span>
        </label>`;
    }).join("");
    const unschHtml = unsch.length
      ? `<details class="agent-action-preview" style="margin-top:6px"><summary>Didn't fit (${unsch.length})</summary><ul class="agent-list">${unsch.slice(0, 20).map((u) => `<li>${esc(u.title)} (${esc(u.reason)})</li>`).join("")}</ul></details>`
      : "";
    mount.innerHTML = `<div class="tb-plan-summary">${esc(summaryText)}</div>${blocksHtml}${unschHtml}`;
    mount.querySelectorAll("[data-org-chk]").forEach((cb) => {
      cb.addEventListener("change", () => {
        const i = Number(cb.getAttribute("data-org-chk"));
        if (cb.checked) selectedIdx.add(i);
        else selectedIdx.delete(i);
        updateApplyBtn();
      });
    });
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
        payload.workStart = account === "personal" ? 8 : 9;
        payload.workEnd = account === "personal" ? 20 : 16;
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
    applyBtn.disabled = true;
    applyBtn.textContent = "Booking…";
    try {
      await onApply({ account, calendarId, blocks: chosen });
    } catch (err) {
      applyBtn.disabled = false;
      updateApplyBtn();
      mount.insertAdjacentHTML("afterbegin", `<div class="notice-banner error"><span>${esc(err.message)}</span></div>`);
    }
  });

  runPlan({ useCurrentDate: false });
}

export function openOrganizeDayDrawer({
  titleEl,
  bodyEl,
  defaultAccount = "work",
  writableCalendars = [],
  hiddenTaskLists = [],
  onPlan,
  onApply,
  onClose,
}) {
  titleEl.textContent = "Organize my day";
  mountOrganizePlanner(bodyEl, {
    windowMode: false,
    defaultAccount,
    writableCalendars,
    hiddenTaskLists,
    onPlan,
    onApply,
    onClose,
  });
}

