import { addDays, clearExternalDrag, esc, hasExternalDrag, localDayKey, parseDate, readExternalDrag } from "./calendar.js";

export function isoWeekNumber(dt) {
  const target = new Date(dt.getFullYear(), dt.getMonth(), dt.getDate());
  const dayNr = (target.getDay() + 6) % 7;
  target.setDate(target.getDate() - dayNr + 3);
  const firstThursday = new Date(target.getFullYear(), 0, 4);
  const firstDayNr = (firstThursday.getDay() + 6) % 7;
  firstThursday.setDate(firstThursday.getDate() - firstDayNr + 3);
  const diff = target - firstThursday;
  return 1 + Math.round(diff / (7 * 86400000));
}

export function renderMiniCalendar(mountEl, {
  viewMonth,
  anchorDate,
  dayCount,
  events,
  reminders,
  trelloCards,
  onPrevMonth,
  onNextMonth,
  onSelectDate,
  onDropExternalItem,
}) {
  const year = viewMonth.getFullYear();
  const month = viewMonth.getMonth();
  const firstOfMonth = new Date(year, month, 1);
  const startOffset = firstOfMonth.getDay(); // Sunday = 0
  const gridStart = addDays(firstOfMonth, -startOffset);
  const todayKey = localDayKey(new Date());

  const rangeStartKey = localDayKey(anchorDate);
  const rangeEnd = addDays(anchorDate, dayCount - 1);
  const rangeEndKey = localDayKey(rangeEnd);

  // Build fast set of dates containing any visible event/reminder/trello item
  const gridEnd = addDays(gridStart, 42);
  const dotDays = new Set();
  for (const ev of events || []) {
    if (ev.myResponse === "declined") continue;
    const s = parseDate(ev.start);
    if (!s) continue;
    if (ev.allDay) {
      const rawE = parseDate(ev.end);
      const e = rawE && rawE > s ? rawE : addDays(s, 1);
      const curStart = s < gridStart ? gridStart : new Date(s.getFullYear(), s.getMonth(), s.getDate());
      const curEnd = e > gridEnd ? gridEnd : e;
      for (let cur = curStart; cur < curEnd; cur = addDays(cur, 1)) {
        dotDays.add(localDayKey(cur));
      }
    } else {
      dotDays.add(localDayKey(s));
    }
  }
  for (const r of reminders || []) {
    if (r.completed || !r.due) continue;
    const d = parseDate(r.due);
    if (d) dotDays.add(localDayKey(d));
  }
  for (const c of trelloCards || []) {
    if (c.dueComplete || !c.due) continue;
    const d = parseDate(c.due);
    if (d) dotDays.add(localDayKey(d));
  }

  const monthLabel = firstOfMonth.toLocaleDateString([], { month: "long", year: "numeric" });
  const dowLabels = ["S", "M", "T", "W", "T", "F", "S"];

  let cellsHtml = dowLabels.map((d) => `<span class="mc-dow">${d}</span>`).join("");
  for (let i = 0; i < 42; i += 1) {
    const d = addDays(gridStart, i);
    const key = localDayKey(d);
    const inMonth = d.getMonth() === month;
    const isToday = key === todayKey;
    const inRange = key >= rangeStartKey && key <= rangeEndKey;
    const isStart = key === rangeStartKey;
    const isEnd = key === rangeEndKey;
    const hasDot = dotDays.has(key);
    const cls = [
      "mc-day",
      inMonth ? "" : "outside",
      isToday ? "is-today" : "",
      inRange ? "in-range" : "",
      isStart ? "range-start" : "",
      isEnd ? "range-end" : "",
    ]
      .filter(Boolean)
      .join(" ");

    cellsHtml += `
      <button type="button" class="${cls}" data-mc-date="${key}"${isToday ? ' aria-current="date"' : ""} aria-label="${esc(d.toLocaleDateString([], { weekday: "long", month: "long", day: "numeric" }))}">
        <span class="mc-num tnum">${d.getDate()}</span>
        ${hasDot ? `<span class="mc-dot" aria-hidden="true"></span>` : ""}
      </button>
    `;
  }

  mountEl.innerHTML = `
    <div class="mc-head">
      <span class="mc-title">${esc(monthLabel)}</span>
      <div class="mc-nav">
        <button type="button" class="mc-nav-btn" data-mc-prev aria-label="Previous month">
          <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round"><polyline points="15 18 9 12 15 6"/></svg>
        </button>
        <button type="button" class="mc-nav-btn" data-mc-next aria-label="Next month">
          <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round"><polyline points="9 18 15 12 9 6"/></svg>
        </button>
      </div>
    </div>
    <div class="mc-grid">${cellsHtml}</div>
  `;

  mountEl.querySelector("[data-mc-prev]")?.addEventListener("click", onPrevMonth);
  mountEl.querySelector("[data-mc-next]")?.addEventListener("click", onNextMonth);
  mountEl.querySelectorAll("[data-mc-date]").forEach((btn) => {
    const key = btn.getAttribute("data-mc-date");
    btn.addEventListener("click", () => {
      const dt = parseDate(key);
      if (dt) onSelectDate(dt);
    });
    btn.addEventListener("dragover", (e) => {
      if (!hasExternalDrag(e)) return;
      e.preventDefault();
      e.dataTransfer.dropEffect = "move";
      btn.classList.add("drop-over");
    });
    btn.addEventListener("dragleave", () => btn.classList.remove("drop-over"));
    btn.addEventListener("drop", (e) => {
      e.preventDefault();
      btn.classList.remove("drop-over");
      const payload = readExternalDrag(e);
      clearExternalDrag();
      if (payload && onDropExternalItem) onDropExternalItem(payload, key, null);
    });
  });
}
