import { addDays, clearExternalDrag, esc, localDayKey, parseDate, safeHref, setExternalDrag } from "./calendar.js";
import { showContextMenu } from "./context-menu.js";
import { renderIconHtml } from "./icons.js";

const NON_ACTIONABLE_LIST_RE = /\b(done|templates?|info to have|team resources|meeting notes)\b/i;

function fmtTaskDue(dt, allDay, isOverdue) {
  const now = new Date();
  const startToday = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const startDue = new Date(dt.getFullYear(), dt.getMonth(), dt.getDate());
  const diffDays = Math.round((startDue - startToday) / 86400000);
  const timePart = allDay ? "" : ` ${dt.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" })}`;
  let dayPart = "";
  if (diffDays === -1) dayPart = "Yesterday";
  else if (diffDays === 0) dayPart = "Today";
  else if (diffDays === 1) dayPart = "Tomorrow";
  else dayPart = dt.toLocaleDateString([], { month: "short", day: "numeric" });
  return { text: `${dayPart}${timePart}`.trim(), isOverdue };
}

function dateBucket(dt) {
  const now = new Date();
  const startToday = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const startTomorrow = addDays(startToday, 1);
  const startDayAfter = addDays(startToday, 2);
  const startNextWeek = addDays(startToday, 7);
  if (dt < startToday) return "overdue";
  if (dt < startTomorrow) return "today";
  if (dt < startDayAfter) return "tomorrow";
  if (dt < startNextWeek) return "week";
  return "later";
}

function checkSvg() {
  return `<svg width="10" height="10" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="20 6 9 17 4 12"/></svg>`;
}

export function renderTasksRail(container, summaryEl, scopeSelectEl, {
  remindersData,
  trelloData,
  sourceFilter,
  searchQuery,
  scopeValue,
  showDone,
  undatedOnly = false,
  undatedOpen,
  undatedLimit,
  anchorDate,
  dayCount,
  isTaskListVisible = () => true,
  iconPrefs = {},
  contextMode = "all",
  lampFocus = false,
  onJumpToDate,
  onToggleUndated,
  onShowMoreUndated,
  onToggleReminder,
  onSelectReminder,
  onToggleCardDone,
  onSelectCard,
  onOpenConnections,
  onClearContextMode = null,
  onContextMenuReminder = null,
  onContextMenuCard = null,
}) {
  const filterWrap = document.getElementById("railFiltersWrap");
  const filterBtn = document.getElementById("railFilterToggleBtn");
  if (filterWrap) filterWrap.hidden = filterBtn?.getAttribute("aria-expanded") !== "true";
  const rLists = remindersData?.lists || [];
  const tBoards = trelloData?.boards || [];

  // Populate unified board/list dropdown
  const prevScope = scopeValue || "all";
  let scopeHtml = `<option value="all">All lists &amp; boards</option>`;
  if (rLists.length) {
    scopeHtml += `<optgroup label="Apple Reminders">` +
      rLists.map((l) => `<option value="rem:${esc(l.id)}">${esc(l.title)}</option>`).join("") +
      `</optgroup>`;
  }
  if (tBoards.length) {
    scopeHtml += `<optgroup label="Trello Boards">` +
      tBoards.map((b) => `<option value="board:${esc(b.id)}">${esc(b.name)}</option>`).join("") +
      `</optgroup>`;
    const listOpts = tBoards.flatMap((b) =>
      (b.lists || []).map((l) => `<option value="list:${esc(l.id)}">${esc(b.name)} / ${esc(l.name)}</option>`)
    );
    if (listOpts.length) {
      scopeHtml += `<optgroup label="Trello Lists">${listOpts.join("")}</optgroup>`;
    }
  }
  if (scopeSelectEl._lastHtml !== scopeHtml) {
    scopeSelectEl.innerHTML = scopeHtml;
    scopeSelectEl._lastHtml = scopeHtml;
  }
  const hasPrev = Array.from(scopeSelectEl.options).some((o) => o.value === prevScope);
  scopeSelectEl.value = hasPrev ? prevScope : "all";
  const activeScope = scopeSelectEl.value;
  const explicitListSelected = activeScope.startsWith("list:");

  const q = (searchQuery || "").trim().toLowerCase();
  const matchesQuery = (text) => !q || text.toLowerCase().includes(q);
  const matchesMode = (kind, text) => {
    if (!contextMode || contextMode === "all") return true;
    const low = String(text || "").toLowerCase();
    const isFocus = /\b(focus|deep work|writing|study|research|design|build|draft|plan|review|sprint)\b/.test(low);
    const isWork = /\b(work|meeting|sync|client|project|team|roadmap|launch|deck|proposal|review|sprint)\b/.test(low);
    if (contextMode === "focus") return isFocus;
    if (contextMode === "work") return kind === "trello" ? (isWork || !isFocus) : isWork;
    if (contextMode === "home") return kind === "reminder" ? !isWork : !isWork && !isFocus;
    return true;
  };

  const items = [];
  const notices = [];

  // Reminders
  if (sourceFilter !== "trello") {
    if (remindersData?.error) {
      notices.push(`
        <div class="notice-banner ${remindersData.code === "needs_auth" ? "" : "error"}">
          <strong>${remindersData.code === "needs_auth" ? (remindersData.source === "skykeep" ? "SkyKeep needs sign-in" : "EventKit needs sign-in") : "Reminders offline"}</strong>
          <span>${esc(remindersData.error)}</span>
          <div class="notice-actions">
            <button type="button" class="pane-action" data-action="open-conn">Setup</button>
          </div>
        </div>
      `);
    } else if (!activeScope.startsWith("board:") && !activeScope.startsWith("list:")) {
      const targetListId = activeScope.startsWith("rem:") ? activeScope.slice(4) : null;
      for (const r of remindersData?.items || []) {
        if (targetListId && r.listId !== targetListId) continue;
        if (!targetListId && !isTaskListVisible("reminders", r.listTitle || "")) continue;
        if (r.completed && !showDone) continue;
        if (!matchesQuery(`${r.title} ${r.listTitle || ""} ${r.notes || ""}`)) continue;
        if (!matchesMode("reminder", `${r.title} ${r.listTitle || ""} ${r.notes || ""}`)) continue;
        items.push({
          kind: "reminder",
          id: r.id,
          title: r.title,
          dueDt: parseDate(r.due),
          allDay: Boolean(r.allDay),
          done: Boolean(r.completed),
          meta: r.listTitle || "Reminders",
          flagged: Boolean(r.flagged),
          raw: r,
        });
      }
    }
  }

  // Trello cards
  if (sourceFilter !== "reminders") {
    if (trelloData?.error) {
      notices.push(`
        <div class="notice-banner ${trelloData.code === "unconfigured" ? "" : "error"}">
          <strong>${trelloData.code === "unconfigured" ? "Trello not connected" : "Trello sync issue"}</strong>
          <span>${esc(trelloData.error)}</span>
          <div class="notice-actions">
            <button type="button" class="pane-action" data-action="open-conn">Configure</button>
          </div>
        </div>
      `);
    } else if (!activeScope.startsWith("rem:")) {
      const targetBoardId = activeScope.startsWith("board:") ? activeScope.slice(6) : null;
      const targetListId = activeScope.startsWith("list:") ? activeScope.slice(5) : null;
      for (const c of trelloData?.cards || []) {
        if (targetBoardId && c.boardId !== targetBoardId) continue;
        if (targetListId && c.listId !== targetListId) continue;
        if (!targetListId && !isTaskListVisible("trello", c.listId || "")) continue;
        const listName = c.listName || "";
        const isDoneList = /\bdone\b/i.test(listName);
        const isDone = Boolean(c.dueComplete) || isDoneList;
        if (!showDone && isDone) continue;
        // Skip non-actionable reference/template lists unless explicitly selected or showing done
        if (!explicitListSelected && !showDone && !c.due && NON_ACTIONABLE_LIST_RE.test(listName)) continue;
        if (!matchesQuery(`${c.name} ${c.boardName || ""} ${listName} ${c.desc || ""}`)) continue;
        if (!matchesMode("trello", `${c.name} ${c.boardName || ""} ${listName} ${c.desc || ""}`)) continue;
        items.push({
          kind: "trello",
          id: c.id,
          title: c.name,
          dueDt: parseDate(c.due),
          allDay: false,
          done: Boolean(c.dueComplete),
          meta: `${c.boardName} · ${listName}`,
          checkDone: c.checkDone || 0,
          checkTotal: c.checkTotal || 0,
          raw: c,
        });
      }
    }
  }

  const dated = items
    .filter((i) => i.dueDt !== null)
    .sort((a, b) => (a.done - b.done) || (a.dueDt.getTime() - b.dueDt.getTime()));
  const undated = items
    .filter((i) => i.dueDt === null)
    .sort((a, b) => (a.done - b.done) || a.title.localeCompare(b.title));

  summaryEl.textContent = undatedOnly
    ? `${undated.length} undated (filtered)`
    : `${dated.length} dated · ${undated.length} undated`;

  const visStartKey = anchorDate ? localDayKey(anchorDate) : null;
  const visEndKey = anchorDate && dayCount ? localDayKey(addDays(anchorDate, dayCount - 1)) : null;
  const lampNow = new Date();
  const lampEndMs = lampNow.getTime() + 180 * 60000;
  const lampEndOfTodayMs = addDays(new Date(lampNow.getFullYear(), lampNow.getMonth(), lampNow.getDate()), 1).getTime();

  const renderRow = (it) => {
    const dueInfo = it.dueDt ? fmtTaskDue(it.dueDt, it.allDay, !it.done && dateBucket(it.dueDt) === "overdue") : null;
    const dueKey = it.dueDt ? localDayKey(it.dueDt) : null;
    const outsideRange = Boolean(dueKey && visStartKey && visEndKey && (dueKey < visStartKey || dueKey > visEndKey));
    const inLamp = !it.done && it.dueDt && (it.allDay ? it.dueDt.getTime() < lampEndOfTodayMs : it.dueDt.getTime() <= lampEndMs);
    const lampDimCls = lampFocus && !inLamp ? "lamp-dimmed" : "";
    const progressHtml = it.kind === "trello" && it.checkTotal
      ? `<div class="task-progress-row"><div class="task-progress"><div class="task-progress-fill" style="width:${Math.round((it.checkDone / it.checkTotal) * 100)}%"></div></div><span class="tnum">${it.checkDone}/${it.checkTotal}</span></div>`
      : "";
    const dueHtml = dueInfo
      ? `<span class="tnum ${dueInfo.isOverdue ? "overdue-text" : ""}">${esc(dueInfo.text)}</span>`
      : "";
    const jumpHtml = outsideRange && onJumpToDate
      ? `<button type="button" class="task-jump-btn" draggable="false" data-task-jump="${dueKey}" title="Jump calendar to ${esc(dueInfo?.text || dueKey)}" aria-label="Jump calendar to date"><svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round"><polyline points="9 18 15 12 9 6"/></svg></button>`
      : "";
    const checkCls = `task-check ${it.kind === "trello" ? "trello" : ""} ${dueInfo?.isOverdue ? "overdue" : ""} ${it.done ? "checked" : ""}`;
    return `
      <div class="task-row ${it.done ? "done" : ""} ${lampDimCls}" draggable="true" data-drag-kind="${it.kind}" data-drag-id="${esc(it.id)}" data-drag-title="${esc(it.title)}">
        <button type="button" class="${checkCls}" draggable="false" data-task-toggle="${it.kind}:${esc(it.id)}" aria-pressed="${Boolean(it.done)}" aria-label="Toggle ${esc(it.title)}">${it.done ? checkSvg() : ""}</button>
        <button type="button" class="task-body task-body-btn" data-task-open="${it.kind}:${esc(it.id)}">
          <span class="task-title">${it.kind === "reminder" ? renderIconHtml(it.title, iconPrefs) : ""}${esc(it.title)}</span>
          <span class="task-meta">
            <span class="kind-pill ${it.kind}">${it.kind === "trello" ? "Trello" : "Rem"}</span>
            ${dueHtml}
            <span>${esc(it.meta)}</span>
            ${it.flagged ? `<span class="flag-badge">Flagged</span>` : ""}
          </span>
          ${progressHtml}
        </button>
        ${jumpHtml}
      </div>
    `;
  };

  const ctxLabels = { work: "Work", focus: "Focus", home: "Personal" };
  const modeBannerHtml = contextMode && contextMode !== "all"
    ? `<div class="active-mode-chip"><span>Filtered by <strong>${esc(ctxLabels[contextMode] || contextMode)}</strong> mode</span><button type="button" class="pane-action" data-action="clear-ctx-mode">Clear</button></div>`
    : "";
  let html = modeBannerHtml + notices.join("");

  if (undatedOnly) {
    html += `<div class="group-head"><span>Undated</span><span class="tnum">${undated.length}</span></div>`;
    if (!undated.length) {
      html += `<div class="empty-state"><strong>No undated items</strong><span>No undated reminders or Trello cards match this filter.</span></div>`;
    } else {
      const slice = undated.slice(0, undatedLimit);
      html += slice.map(renderRow).join("");
      if (undated.length > slice.length) {
        const remaining = undated.length - slice.length;
        html += `<button type="button" class="show-more-btn" id="showMoreUndatedBtn">Show more (<span class="tnum">${remaining}</span> remaining)</button>`;
      }
    }
  } else {
    // Dated stream grouped chronologically
    const bucketLabels = [
      ["overdue", "Overdue"],
      ["today", "Today"],
      ["tomorrow", "Tomorrow"],
      ["week", "Next 7 Days"],
      ["later", "Later"],
    ];
    const buckets = new Map(bucketLabels.map(([k]) => [k, []]));
    for (const it of dated) {
      const b = dateBucket(it.dueDt);
      buckets.get(b).push(it);
    }

    let hasDated = false;
    for (const [key, label] of bucketLabels) {
      const arr = buckets.get(key);
      if (!arr.length) continue;
      hasDated = true;
      html += `<div class="group-head ${key === "overdue" ? "overdue" : ""}"><span>${esc(label)}</span><span class="tnum">${arr.length}</span></div>`;
      html += arr.map(renderRow).join("");
    }

    if (!hasDated && !notices.length) {
      if (!q) {
        html += `
          <div class="all-clear-lamp">
            <div class="all-clear-lamp-glow" aria-hidden="true">
              <svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M8 2h8l4 10H4Z"/><path d="M12 12v8"/><path d="M8 22h8"/></svg>
            </div>
            <strong>All clear for today</strong>
            <span>Nothing left on your desk — enjoy the quiet.</span>
          </div>`;
      } else {
        html += `<div class="empty-state"><strong>No matching dated items</strong><span>Drag an undated item onto the calendar to schedule it.</span></div>`;
      }
    }

    // Bottom Undated section (capped for fast rendering on large Trello boards)
    html += `
      <button type="button" class="undated-divider" id="undatedToggleBtn" aria-expanded="${undatedOpen ? "true" : "false"}">
        <span>Undated · <span class="tnum">${undated.length}</span></span>
        <span>${undatedOpen ? "Hide" : "Show"}</span>
      </button>
    `;

    if (undatedOpen) {
      if (!undated.length) {
        html += `<div class="empty-state" style="padding:12px">No undated items matching this filter.</div>`;
      } else {
        const slice = undated.slice(0, undatedLimit);
        html += slice.map(renderRow).join("");
        if (undated.length > slice.length) {
          const remaining = undated.length - slice.length;
          html += `<button type="button" class="show-more-btn" id="showMoreUndatedBtn">Show more (<span class="tnum">${remaining}</span> remaining)</button>`;
        }
      }
    }
  }

  container.innerHTML = html;

  container.querySelector('[data-action="open-conn"]')?.addEventListener("click", onOpenConnections);
  container.querySelector('[data-action="clear-ctx-mode"]')?.addEventListener("click", () => onClearContextMode?.());
  container.querySelector("#undatedToggleBtn")?.addEventListener("click", onToggleUndated);
  container.querySelector("#showMoreUndatedBtn")?.addEventListener("click", onShowMoreUndated);

  // Drag start -> drop onto Calendar days, headers, or mini-calendar!
  container.querySelectorAll(".task-row[draggable='true']").forEach((row) => {
    row.addEventListener("dragstart", (e) => {
      if (e.target.closest(".task-check, .task-jump-btn")) {
        e.preventDefault();
        return;
      }
      const payload = {
        kind: row.getAttribute("data-drag-kind"),
        id: row.getAttribute("data-drag-id"),
        title: row.getAttribute("data-drag-title") || "",
      };
      setExternalDrag(payload);
      row.classList.add("dragging-src");
      e.dataTransfer.setData("application/x-lumetto", JSON.stringify(payload));
      e.dataTransfer.setData("text/plain", payload.title);
      e.dataTransfer.effectAllowed = "move";
    });
    row.addEventListener("dragend", () => {
      row.classList.remove("dragging-src");
      clearExternalDrag();
    });
    row.addEventListener("contextmenu", (e) => {
      const kind = row.getAttribute("data-drag-kind");
      const id = row.getAttribute("data-drag-id");
      if (kind === "reminder" && onContextMenuReminder) {
        const r = (remindersData?.items || []).find((x) => x.id === id);
        if (!r) return;
        e.preventDefault();
        e.stopPropagation();
        onContextMenuReminder(e, r);
      } else if (kind === "trello" && onContextMenuCard) {
        const c = (trelloData?.cards || []).find((x) => x.id === id);
        if (!c) return;
        e.preventDefault();
        e.stopPropagation();
        onContextMenuCard(e, c);
      }
    });
  });

  container.querySelectorAll("[data-task-jump]").forEach((btn) => {
    btn.addEventListener("click", (e) => {
      e.stopPropagation();
      const dt = parseDate(btn.getAttribute("data-task-jump"));
      if (dt && onJumpToDate) onJumpToDate(dt);
    });
  });

  container.querySelectorAll("[data-task-toggle]").forEach((btn) => {
    btn.addEventListener("click", (e) => {
      e.stopPropagation();
      const [kind, ...rest] = btn.getAttribute("data-task-toggle").split(":");
      const id = rest.join(":");
      if (kind === "reminder") {
        const r = (remindersData?.items || []).find((x) => x.id === id);
        if (r) onToggleReminder(r, btn);
      } else {
        const c = (trelloData?.cards || []).find((x) => x.id === id);
        if (c) onToggleCardDone(c, btn);
      }
    });
  });

  container.querySelectorAll("[data-task-open]").forEach((btn) => {
    const openItem = () => {
      const [kind, ...rest] = btn.getAttribute("data-task-open").split(":");
      const id = rest.join(":");
      if (kind === "reminder") {
        const r = (remindersData?.items || []).find((x) => x.id === id);
        if (r) onSelectReminder(r);
      } else {
        const c = (trelloData?.cards || []).find((x) => x.id === id);
        if (c) onSelectCard(c);
      }
    };
    btn.addEventListener("click", openItem);
    btn.addEventListener("keydown", (e) => {
      if (e.key === "Enter" || e.key === " ") {
        e.preventDefault();
        openItem();
      }
    });
  });
}
