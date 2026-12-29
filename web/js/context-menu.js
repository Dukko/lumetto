// Reusable, dependency-free right-click context menu with nested submenus.

function escHtml(str) {
  return String(str ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

let activeMenuEl = null;
let cleanupListeners = null;
let previousFocusEl = null;

export function closeContextMenu({ restoreFocus = true } = {}) {
  if (cleanupListeners) {
    cleanupListeners();
    cleanupListeners = null;
  }
  if (activeMenuEl) {
    activeMenuEl.remove();
    activeMenuEl = null;
  }
  if (restoreFocus && previousFocusEl && previousFocusEl.isConnected) {
    previousFocusEl.focus();
  }
  previousFocusEl = null;
}

const CHEVRON_RIGHT_SVG = `<svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="9 18 15 12 9 6"/></svg>`;
const CHECK_SVG = `<svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="20 6 9 17 4 12"/></svg>`;

function buildMenuList(menuEl, items) {
  for (const item of items || []) {
    if (!item) continue;
    if (item.divider) {
      const sep = document.createElement("div");
      sep.className = "ctx-divider";
      sep.setAttribute("role", "separator");
      menuEl.appendChild(sep);
      continue;
    }
    if (item.header) {
      const hdr = document.createElement("div");
      hdr.className = "ctx-header";
      hdr.textContent = item.header;
      menuEl.appendChild(hdr);
      continue;
    }
    if (Array.isArray(item.children)) {
      const wrap = document.createElement("div");
      wrap.className = "ctx-sub-wrap";
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "ctx-item ctx-has-sub";
      btn.setAttribute("role", "menuitem");
      btn.setAttribute("aria-haspopup", "menu");
      btn.setAttribute("aria-expanded", "false");
      if (item.disabled) btn.disabled = true;
      btn.innerHTML =
        `${item.icon ? `<span class="ctx-icon" aria-hidden="true">${escHtml(item.icon)}</span>` : ""}` +
        `<span class="ctx-label">${escHtml(item.label)}</span>` +
        `<span class="ctx-hint" aria-hidden="true">${CHEVRON_RIGHT_SVG}</span>`;

      const sub = document.createElement("div");
      sub.className = "ctx-submenu";
      sub.setAttribute("role", "menu");
      sub.hidden = true;
      buildMenuList(sub, item.children);

      const openSub = () => {
        if (btn.disabled) return;
        menuEl.querySelectorAll(":scope > .ctx-sub-wrap").forEach((other) => {
          if (other !== wrap) {
            other.querySelector(":scope > .ctx-submenu")?.setAttribute("hidden", "");
            other.querySelector(":scope > button")?.setAttribute("aria-expanded", "false");
          }
        });
        sub.hidden = false;
        btn.setAttribute("aria-expanded", "true");
        sub.classList.remove("flip-left", "flip-up");
        const rect = sub.getBoundingClientRect();
        if (rect.right > window.innerWidth - 8) {
          sub.classList.add("flip-left");
        }
        if (rect.bottom > window.innerHeight - 8) {
          sub.classList.add("flip-up");
        }
      };

      wrap.addEventListener("pointerenter", (e) => {
        if (e.pointerType && e.pointerType !== "mouse") return;
        openSub();
      });
      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        if (sub.hidden) openSub();
        else {
          sub.hidden = true;
          btn.setAttribute("aria-expanded", "false");
        }
      });

      wrap.appendChild(btn);
      wrap.appendChild(sub);
      menuEl.appendChild(wrap);
      continue;
    }

    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = `ctx-item${item.danger ? " danger" : ""}${item.checked ? " is-checked" : ""}`;
    btn.setAttribute("role", "menuitem");
    if (item.disabled) btn.disabled = true;
    const lead = item.swatch
      ? `<span class="ctx-swatch" style="background:${escHtml(item.swatch)}" aria-hidden="true"></span>`
      : item.icon
        ? `<span class="ctx-icon" aria-hidden="true">${escHtml(item.icon)}</span>`
        : "";
    const hint = item.checked
      ? `<span class="ctx-hint" aria-hidden="true">${CHECK_SVG}</span>`
      : item.hint
        ? `<span class="ctx-hint">${escHtml(item.hint)}</span>`
        : "";
    btn.innerHTML = `${lead}<span class="ctx-label">${escHtml(item.label)}</span>${hint}`;
    btn.addEventListener("click", (e) => {
      e.stopPropagation();
      if (btn.disabled) return;
      closeContextMenu();
      item.onClick?.();
    });
    menuEl.appendChild(btn);
  }
}

export function showContextMenu(clientX, clientY, items) {
  previousFocusEl = document.activeElement instanceof HTMLElement ? document.activeElement : null;
  const savedTrigger = previousFocusEl;
  closeContextMenu({ restoreFocus: false });
  if (!items || !items.length) return;
  previousFocusEl = savedTrigger;

  const menu = document.createElement("div");
  menu.className = "ctx-menu";
  menu.setAttribute("role", "menu");
  menu.style.left = `${clientX}px`;
  menu.style.top = `${clientY}px`;
  buildMenuList(menu, items);
  document.body.appendChild(menu);
  activeMenuEl = menu;
  const firstBtn = menu.querySelector("button.ctx-item:not(:disabled)");
  setTimeout(() => firstBtn?.focus(), 0);

  // Clamp inside viewport with 8px margin
  const r = menu.getBoundingClientRect();
  const maxLeft = Math.max(8, window.innerWidth - r.width - 8);
  const maxTop = Math.max(8, window.innerHeight - r.height - 8);
  menu.style.left = `${Math.max(8, Math.min(clientX, maxLeft))}px`;
  menu.style.top = `${Math.max(8, Math.min(clientY, maxTop))}px`;

  const onPointerDown = (e) => {
    if (!menu.contains(e.target)) closeContextMenu();
  };
  const onContextElsewhere = (e) => {
    if (!menu.contains(e.target)) closeContextMenu();
  };
  const onScroll = (e) => {
    if (menu.contains(e.target)) return;
    closeContextMenu();
  };
  const onResize = () => closeContextMenu();
  const onKeyDown = (e) => {
    if (e.key === "Escape") {
      e.preventDefault();
      e.stopPropagation();
      closeContextMenu();
      return;
    }
    if (e.key === "Tab") {
      closeContextMenu();
      return;
    }
    const focused = document.activeElement;
    const scopeMenu = focused?.closest?.(".ctx-submenu, .ctx-menu") || menu;
    const btns = Array.from(scopeMenu.querySelectorAll(":scope > button.ctx-item:not(:disabled), :scope > .ctx-sub-wrap > button.ctx-item:not(:disabled)"));
    if (e.key === "ArrowRight") {
      const subWrap = focused?.closest?.(".ctx-sub-wrap");
      const sub = subWrap?.querySelector(":scope > .ctx-submenu");
      if (sub) {
        e.preventDefault();
        sub.hidden = false;
        focused.setAttribute("aria-expanded", "true");
        sub.querySelector("button.ctx-item:not(:disabled)")?.focus();
      }
      return;
    }
    if (e.key === "ArrowLeft") {
      const curSub = focused?.closest?.(".ctx-submenu");
      if (curSub) {
        e.preventDefault();
        curSub.hidden = true;
        const parentBtn = curSub.closest(".ctx-sub-wrap")?.querySelector(":scope > button");
        parentBtn?.setAttribute("aria-expanded", "false");
        parentBtn?.focus();
      }
      return;
    }
    if (e.key === "Home" && btns.length) {
      e.preventDefault();
      btns[0].focus();
      return;
    }
    if (e.key === "End" && btns.length) {
      e.preventDefault();
      btns[btns.length - 1].focus();
      return;
    }
    if (e.key !== "ArrowDown" && e.key !== "ArrowUp") return;
    e.preventDefault();
    if (!btns.length) return;
    const idx = btns.indexOf(focused);
    const nextIdx = e.key === "ArrowDown"
      ? (idx < 0 ? 0 : (idx + 1) % btns.length)
      : (idx <= 0 ? btns.length - 1 : idx - 1);
    btns[nextIdx].focus();
  };

  window.addEventListener("pointerdown", onPointerDown, true);
  window.addEventListener("contextmenu", onContextElsewhere, true);
  window.addEventListener("scroll", onScroll, true);
  window.addEventListener("resize", onResize);
  window.addEventListener("keydown", onKeyDown, true);

  cleanupListeners = () => {
    window.removeEventListener("pointerdown", onPointerDown, true);
    window.removeEventListener("contextmenu", onContextElsewhere, true);
    window.removeEventListener("scroll", onScroll, true);
    window.removeEventListener("resize", onResize);
    window.removeEventListener("keydown", onKeyDown, true);
  };
}
