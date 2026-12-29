import { api } from "./api.js";
import { esc, safeHref } from "./calendar.js";

const MODEL_LS_KEY = "lumetto.aiModel";
const MESSAGES_SS_KEY = "lumetto.aiMessages";

const STARTER_PROMPTS = [
  "Plan my day",
  "Find a 1h free slot",
  "Prep my next meeting",
  "Review my tasks",
];

const PROVIDER_ORDER = [
  "anthropic",
  "openai",
  "ollama",
  "custom",
  "other",
];

function renderSafeMarkdown(raw) {
  const text = String(raw || "");
  if (!text) return "";
  const codeBlocks = [];
  let work = text.replace(/```(?:[\w+-]*)\n?([\s\S]*?)```/g, (_, code) => {
    const idx = codeBlocks.length;
    codeBlocks.push(`<pre class="agent-code-block"><code>${esc(code.trimEnd())}</code></pre>`);
    return `\u0000CODE${idx}\u0000`;
  });

  work = esc(work);
  work = work.replace(/`([^`\n]+)`/g, '<code class="agent-inline-code">$1</code>');
  work = work.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");

  const lines = work.split("\n");
  const out = [];
  let inList = false;
  for (const line of lines) {
    const listMatch = line.match(/^\s*[-*•]\s+(.*)$/);
    if (listMatch) {
      if (!inList) {
        out.push('<ul class="agent-list">');
        inList = true;
      }
      out.push(`<li>${listMatch[1]}</li>`);
      continue;
    }
    if (inList) {
      out.push("</ul>");
      inList = false;
    }
    if (/^\u0000CODE\d+\u0000$/.test(line.trim())) {
      out.push(line.trim());
    } else if (line.trim() === "") {
      out.push('<div class="agent-spacer"></div>');
    } else {
      out.push(`<p>${line}</p>`);
    }
  }
  if (inList) out.push("</ul>");
  return out.join("\n").replace(/\u0000CODE(\d+)\u0000/g, (_, idx) => codeBlocks[Number(idx)] || "");
}

function formatReset(epochSec) {
  if (!epochSec) return "";
  const ms = epochSec * 1000 - Date.now();
  if (ms <= 0) return "resets soon";
  const mins = Math.round(ms / 60000);
  if (mins < 60) return `resets in ${mins}m`;
  const hrs = Math.floor(mins / 60);
  if (hrs < 48) return `resets in ${hrs}h`;
  const days = Math.round(hrs / 24);
  return `resets in ${days}d`;
}

function loadSessionMessages() {
  try {
    const raw = sessionStorage.getItem(MESSAGES_SS_KEY);
    if (!raw) return [];
    const parsed = JSON.parse(raw);
    return Array.isArray(parsed) ? parsed.slice(-40) : [];
  } catch {
    return [];
  }
}

function saveSessionMessages(messages) {
  try {
    sessionStorage.setItem(MESSAGES_SS_KEY, JSON.stringify(messages.slice(-40)));
  } catch {
    // ignore storage quota errors
  }
}

export function createAgentSidebar({ mountEl, onOpenSettings, onActionApplied, getContext, onClose, onChatCleared = null }) {
  let status = null;
  let loadingStatus = false;
  let selectedModel = localStorage.getItem(MODEL_LS_KEY) || "";
  let messages = loadSessionMessages();
  let streaming = false;
  let abortCtrl = null;
  let activeStatusText = "";
  let lastError = null;

  function ensureModelSelected() {
    const models = status?.models || [];
    if (!models.length) return;
    if (selectedModel && models.some((m) => m.id === selectedModel)) return;
    if (status.defaultModel && models.some((m) => m.id === status.defaultModel)) {
      selectedModel = status.defaultModel;
    } else {
      const preferred = models.find((m) => m.provider === "anthropic") || models.find((m) => m.provider === "openai") || models[0];
      selectedModel = preferred.id;
    }
    try { localStorage.setItem(MODEL_LS_KEY, selectedModel); } catch { /* ignore */ }
  }

  function renderQuotaStrip() {
    const tracker = status?.tracker;
    if (!tracker) return "";
    if (!tracker.available) {
      return "";
    }
    const pills = [];
    for (const acct of tracker.accounts || []) {
      const mainQuotas = (acct.quotas || []).filter((q) => {
        const w = String(q.window || "").toLowerCase();
        return w === "5h" || w === "7d" || w === "weekly" || w === "monthly" || w === "5h gemini" || w === "weekly gemini" || w === "5h claude and gpt";
      });
      if (mainQuotas.length) {
        const top = mainQuotas.slice(0, 2);
        const worst = top.reduce((acc, q) => (q.usedPercent > acc.usedPercent ? q : acc), top[0]);
        const summary = top
          .map((q) => {
            const tag = q.window === "5h" ? "5h" : q.window === "7d" || q.window === "weekly" ? "7d" : q.window === "monthly" ? "mo" : q.window.replace(/\s+/g, " ");
            return `${tag} ${Math.round(q.usedPercent)}%`;
          })
          .join(" · ");
        const tip = mainQuotas
          .map((q) => `${q.label}: ${Math.round(q.usedPercent)}%${q.resetsAt ? ` (${formatReset(q.resetsAt)})` : ""}${q.detail ? ` — ${q.detail}` : ""}`)
          .join("\n");
        pills.push(
          `<span class="agent-quota-pill ${esc(worst.level)}${acct.stale ? " stale" : ""}" title="${esc(`${acct.name}${acct.plan ? ` (${acct.plan})` : ""}\n${tip}`)}"><strong>${esc(acct.name)}</strong> <span class="tnum">${esc(summary)}</span></span>`
        );
      } else if (acct.balance !== null && acct.balance !== undefined) {
        const level = acct.balance < 1 ? "crit" : acct.balance < 3 ? "warn" : "ok";
        const tip = `${acct.name}: $${Number(acct.balance).toFixed(2)} remaining${acct.costToday ? ` · $${Number(acct.costToday).toFixed(3)} today` : ""}`;
        pills.push(
          `<span class="agent-quota-pill ${level}" title="${esc(tip)}"><strong>${esc(acct.name)}</strong> <span class="tnum">$${Number(acct.balance).toFixed(2)}</span></span>`
        );
      }
    }
    if (!pills.length) return "";
    return `<div class="agent-quota-strip" aria-label="AI subscription usage">${pills.join("")}</div>`;
  }

  function renderModelOptions() {
    const models = status?.models || [];
    if (!models.length) {
      return `<option value="">${loadingStatus ? "Loading models…" : "No models loaded"}</option>`;
    }
    const groups = new Map();
    for (const m of models) {
      const key = m.provider || "other";
      if (!groups.has(key)) groups.set(key, { label: m.providerLabel || key, items: [] });
      groups.get(key).items.push(m);
    }
    const orderedKeys = [...groups.keys()].sort((a, b) => {
      const ia = PROVIDER_ORDER.indexOf(a);
      const ib = PROVIDER_ORDER.indexOf(b);
      return (ia === -1 ? 99 : ia) - (ib === -1 ? 99 : ib);
    });
    return orderedKeys
      .map((k) => {
        const g = groups.get(k);
        const opts = g.items
          .map((m) => `<option value="${esc(m.id)}" ${m.id === selectedModel ? "selected" : ""}>${esc(m.id)}</option>`)
          .join("");
        return `<optgroup label="${esc(g.label)}">${opts}</optgroup>`;
      })
      .join("");
  }

  function renderMessagesHtml() {
    if (!messages.length) {
      if (status && !status.configured) {
        return `
          <div class="agent-empty-state">
            <strong>Connect your AI provider</strong>
            <p>Add an OpenAI, Anthropic, Ollama, or custom OpenAI-compatible key in Settings to chat right next to your calendar.</p>
            <button type="button" class="btn-primary" data-agent-open-settings>Open AI settings</button>
          </div>`;
      }
      return `
        <div class="agent-empty-state">
          <strong>Assistant</strong>
          <p>Checks your calendar, free slots, tasks, and Markdown vault notes. Writes always ask before running.</p>
          <div class="agent-starters">
            ${STARTER_PROMPTS.map((p) => `<button type="button" class="agent-starter-chip" data-agent-prompt="${esc(p)}">${esc(p)}</button>`).join("")}
          </div>
        </div>`;
    }

    return messages
      .map((m, mi) => {
        const toolsHtml = (m.tools || [])
          .map((t) => `<span class="agent-tool-chip">${esc(t.label)}</span>`)
          .join("");
        const actionsHtml = (m.actions || [])
          .map((act, ai) => {
            const stateCls = act.state === "applied" ? " applied" : act.state === "dismissed" ? " dismissed" : act.state === "error" ? " error" : act.destructive ? " destructive" : "";
            let footHtml = "";
            if (act.state === "applied") {
              const uri = safeHref(act.result?.obsidianUri, ["obsidian:"]);
              const openLink = uri ? `<a class="pane-action agent-open-uri" href="${esc(uri)}">Open in Obsidian</a>` : "";
              const noteExists = act.tool === "propose_create_prep_note" && act.result?.created === false ? "Already existed (linked)" : "Applied";
              footHtml = `${openLink}<span class="agent-action-status">${esc(noteExists)}</span>`;
            } else if (act.state === "dismissed") {
              footHtml = `<span class="agent-action-status muted">Dismissed</span>`;
            } else if (act.state === "applying") {
              footHtml = `<span class="agent-action-status">Applying…</span>`;
            } else {
              footHtml = `
                <button type="button" class="btn-ghost agent-act-btn" data-act-dismiss="${mi}:${ai}">Dismiss</button>
                <button type="button" class="${act.destructive ? "btn-danger" : "btn-primary"} agent-act-btn" data-act-approve="${mi}:${ai}">${act.destructive ? "Delete" : "Approve"}</button>`;
            }
            return `
              <div class="agent-action-card${stateCls}">
                <div class="agent-action-head">
                  <span class="agent-action-label">${esc(act.label)}</span>
                </div>
                <div class="agent-action-summary">${esc(act.summary)}</div>
                ${act.details ? `<div class="agent-action-details">${esc(act.details)}</div>` : ""}
                ${act.preview ? `<details class="agent-action-preview"><summary>Preview note</summary><pre>${esc(act.preview)}</pre></details>` : ""}
                ${act.error ? `<div class="agent-action-err">${esc(act.error)}</div>` : ""}
                <div class="agent-action-foot">${footHtml}</div>
              </div>`;
          })
          .join("");

        const isLastStreaming = streaming && mi === messages.length - 1 && m.role === "assistant";
        const bubbleHtml = m.role === "user"
          ? esc(m.content)
          : `${renderSafeMarkdown(m.content)}${isLastStreaming && !m.content ? `<span class="agent-thinking">${esc(activeStatusText || "Thinking…")}</span>` : ""}`;
        return `
          <div class="agent-msg ${m.role === "user" ? "user" : "assistant"}"${isLastStreaming ? ' data-agent-stream-msg="1"' : ""}>
            ${toolsHtml ? `<div class="agent-tools-row">${toolsHtml}</div>` : ""}
            <div class="agent-bubble"${isLastStreaming ? ' data-agent-stream-bubble="1"' : ""}>${bubbleHtml}</div>
            ${isLastStreaming && m.content && activeStatusText ? `<div class="agent-status-line">${esc(activeStatusText)}</div>` : ""}
            ${actionsHtml ? `<div class="agent-actions-stack">${actionsHtml}</div>` : ""}
          </div>`;
      })
      .join("");
  }

  function render() {
    const prevInput = mountEl.querySelector("#agentInput")?.value ?? "";
    const hadFocus = document.activeElement?.id === "agentInput";
    const errBanner = lastError
      ? `<div class="agent-error-banner">${esc(lastError)}</div>`
      : status?.proxyError && status?.configured
        ? `<div class="agent-error-banner">${esc(status.proxyError)}</div>`
        : "";

    mountEl.innerHTML = `
      <div class="agent-head">
        <div class="agent-title-row">
          <h2>Assistant</h2>
          <div class="agent-head-actions">
            <button type="button" class="icon-btn sm" id="agentRefreshBtn" title="Refresh models &amp; usage" aria-label="Refresh AI models and usage">
              <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M21 12a9 9 0 1 1-2.64-6.36"/><polyline points="21 3 21 9 15 9"/></svg>
            </button>
            <button type="button" class="icon-btn sm" id="agentClearBtn" title="New chat" aria-label="New chat" ${messages.length ? "" : "disabled"}>
              <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 20h9"/><path d="M16.5 3.5a2.12 2.12 0 1 1 3 3L7 19l-4 1 1-4Z"/></svg>
            </button>
            <button type="button" class="icon-btn sm" id="agentSettingsBtn" title="AI settings" aria-label="Open AI settings">
              <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 0 1-4 0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 0 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33H9a1.65 1.65 0 0 0 1-1.51V3a2 2 0 0 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82V9c.26.6.85 1 1.51 1H21a2 2 0 0 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z"/></svg>
            </button>
            <button type="button" class="icon-btn sm" id="agentCloseBtn" title="Close Assistant" aria-label="Close Assistant">
              <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><line x1="18" y1="6" x2="6" y2="18"/><line x1="6" y1="6" x2="18" y2="18"/></svg>
            </button>
          </div>
        </div>
        <div class="agent-model-row">
          <select id="agentModelSelect" class="compact-select agent-model-select" aria-label="AI model" ${!status?.models?.length ? "disabled" : ""}>
            ${renderModelOptions()}
          </select>
        </div>
        ${renderQuotaStrip()}
        ${errBanner}
      </div>

      <div class="agent-messages" id="agentMessages" aria-live="polite" aria-relevant="additions">
        ${renderMessagesHtml()}
      </div>

      <form class="agent-composer" id="agentForm">
        <textarea id="agentInput" rows="1" aria-label="Message Assistant" placeholder="${status && !status.configured ? "Configure BYOK AI first…" : "Ask about your day, tasks, or notes…"}" ${status && !status.configured ? "disabled" : ""}></textarea>
        ${streaming
          ? `<button type="button" class="btn-ghost agent-send-btn" id="agentStopBtn">Stop</button>`
          : `<button type="submit" class="btn-primary agent-send-btn" id="agentSendBtn" ${status && !status.configured ? "disabled" : ""}>Send</button>`}
      </form>
    `;

    const inputEl = mountEl.querySelector("#agentInput");
    if (inputEl && prevInput && !streaming) {
      inputEl.value = prevInput;
      autoGrow(inputEl);
    }
    if (inputEl && hadFocus) inputEl.focus();

    const msgBox = mountEl.querySelector("#agentMessages");
    if (msgBox) msgBox.scrollTop = msgBox.scrollHeight;

    bindEvents();
  }

  function autoGrow(ta) {
    ta.style.height = "auto";
    ta.style.height = `${Math.min(132, Math.max(36, ta.scrollHeight))}px`;
  }

  let streamRafId = null;

  function scrollIfNearBottom(msgBox) {
    if (!msgBox) return;
    const dist = msgBox.scrollHeight - msgBox.scrollTop - msgBox.clientHeight;
    if (dist < 80) msgBox.scrollTop = msgBox.scrollHeight;
  }

  function patchActiveBubble() {
    streamRafId = null;
    const msgBox = mountEl.querySelector("#agentMessages");
    if (!msgBox) return;
    const bubble = msgBox.querySelector("[data-agent-stream-bubble]");
    const last = messages[messages.length - 1];
    if (!bubble || !last || last.role !== "assistant") {
      updateStreamingMessage();
      return;
    }
    const nearBottom = (msgBox.scrollHeight - msgBox.scrollTop - msgBox.clientHeight) < 80;
    bubble.innerHTML = `${renderSafeMarkdown(last.content)}${!last.content ? `<span class="agent-thinking">${esc(activeStatusText || "Thinking…")}</span>` : ""}`;
    const msgWrap = bubble.closest("[data-agent-stream-msg]");
    if (msgWrap) {
      let statusLine = msgWrap.querySelector(".agent-status-line");
      if (last.content && activeStatusText) {
        if (!statusLine) {
          statusLine = document.createElement("div");
          statusLine.className = "agent-status-line";
          bubble.after(statusLine);
        }
        statusLine.textContent = activeStatusText;
      } else if (statusLine) {
        statusLine.remove();
      }
    }
    if (nearBottom) msgBox.scrollTop = msgBox.scrollHeight;
  }

  function scheduleBubblePatch() {
    if (streamRafId !== null) return;
    streamRafId = requestAnimationFrame(patchActiveBubble);
  }

  function updateStreamingMessage() {
    const msgBox = mountEl.querySelector("#agentMessages");
    if (!msgBox) return;
    const nearBottom = (msgBox.scrollHeight - msgBox.scrollTop - msgBox.clientHeight) < 80;
    msgBox.innerHTML = renderMessagesHtml();
    if (nearBottom) scrollIfNearBottom(msgBox);
    bindMessageButtons();
  }

  function bindMessageButtons() {
    mountEl.querySelector("[data-agent-open-settings]")?.addEventListener("click", () => onOpenSettings?.());
    mountEl.querySelectorAll("[data-agent-prompt]").forEach((btn) => {
      btn.addEventListener("click", () => sendPrompt(btn.getAttribute("data-agent-prompt")));
    });
    mountEl.querySelectorAll("[data-act-dismiss]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const [mi, ai] = btn.getAttribute("data-act-dismiss").split(":").map(Number);
        const act = messages[mi]?.actions?.[ai];
        if (!act) return;
        act.state = "dismissed";
        saveSessionMessages(messages);
        updateStreamingMessage();
      });
    });
    mountEl.querySelectorAll("[data-act-approve]").forEach((btn) => {
      btn.addEventListener("click", async () => {
        const [mi, ai] = btn.getAttribute("data-act-approve").split(":").map(Number);
        const act = messages[mi]?.actions?.[ai];
        if (!act || act.state === "applying" || act.state === "applied") return;
        act.state = "applying";
        act.error = null;
        updateStreamingMessage();
        try {
          const res = await api.executeAiAction(act.tool, act.args || {});
          act.state = "applied";
          act.result = res?.result || null;
          saveSessionMessages(messages);
          updateStreamingMessage();
          onActionApplied?.(act);
        } catch (err) {
          act.state = "error";
          act.error = err.message || "Action failed.";
          saveSessionMessages(messages);
          updateStreamingMessage();
        }
      });
    });
  }

  function bindEvents() {
    mountEl.querySelector("#agentRefreshBtn")?.addEventListener("click", () => loadStatus(true));
    mountEl.querySelector("#agentSettingsBtn")?.addEventListener("click", () => onOpenSettings?.());
    mountEl.querySelector("#agentCloseBtn")?.addEventListener("click", () => onClose?.());
    mountEl.querySelector("#agentClearBtn")?.addEventListener("click", () => {
      if (streaming) abortCtrl?.abort();
      const prevMessages = messages.slice();
      const prevError = lastError;
      messages = [];
      lastError = null;
      saveSessionMessages(messages);
      render();
      if (prevMessages.length && onChatCleared) {
        onChatCleared(() => {
          messages = prevMessages;
          lastError = prevError;
          saveSessionMessages(messages);
          render();
        });
      }
    });
    mountEl.querySelector("#agentModelSelect")?.addEventListener("change", (e) => {
      selectedModel = e.target.value;
      try { localStorage.setItem(MODEL_LS_KEY, selectedModel); } catch { /* ignore */ }
    });
    mountEl.querySelector("#agentStopBtn")?.addEventListener("click", () => abortCtrl?.abort());
    const inputEl = mountEl.querySelector("#agentInput");
    inputEl?.addEventListener("input", () => autoGrow(inputEl));
    inputEl?.addEventListener("keydown", (e) => {
      if (e.key === "Enter" && !e.shiftKey) {
        e.preventDefault();
        sendPrompt(inputEl.value);
      }
    });
    mountEl.querySelector("#agentForm")?.addEventListener("submit", (e) => {
      e.preventDefault();
      sendPrompt(inputEl?.value || "");
    });
    bindMessageButtons();
  }

  async function loadStatus(force = false) {
    loadingStatus = true;
    try {
      status = await api.getAiStatus(force);
      ensureModelSelected();
    } catch (err) {
      lastError = err.message || "Failed to load AI status.";
    } finally {
      loadingStatus = false;
      render();
    }
  }

  async function sendPrompt(rawText) {
    const text = String(rawText || "").trim();
    if (!text || streaming) return;
    if (!status?.configured) {
      onOpenSettings?.();
      return;
    }
    if (!selectedModel) {
      lastError = "No model selected.";
      render();
      return;
    }
    lastError = null;
    const historyPayload = [
      ...messages.filter((m) => (m.role === "user" || m.role === "assistant") && m.content).map((m) => ({
        role: m.role,
        content: m.content,
      })),
      { role: "user", content: text },
    ];
    messages.push({ role: "user", content: text });
    const assistantMsg = { role: "assistant", content: "", tools: [], actions: [] };
    messages.push(assistantMsg);
    saveSessionMessages(messages);

    streaming = true;
    activeStatusText = "Thinking…";
    abortCtrl = new AbortController();
    const inputEl = mountEl.querySelector("#agentInput");
    if (inputEl) inputEl.value = "";
    render();

    try {
      await api.streamAiChat({
        model: selectedModel,
        messages: historyPayload,
        context: getContext?.() || null,
        signal: abortCtrl.signal,
        onEvent: (event, data) => {
          if (event === "delta" && data?.text) {
            assistantMsg.content += data.text;
            activeStatusText = "";
            scheduleBubblePatch();
          } else if (event === "status" && data?.label) {
            activeStatusText = data.label;
            scheduleBubblePatch();
          } else if (event === "tool" && data?.label) {
            assistantMsg.tools.push({ name: data.name || "", label: data.label });
            activeStatusText = "";
            updateStreamingMessage();
          } else if (event === "action" && data?.tool) {
            assistantMsg.actions.push({ ...data, state: "pending", error: null });
            updateStreamingMessage();
          } else if (event === "error" && data?.message) {
            lastError = data.message;
          }
        },
      });
    } catch (err) {
      if (err?.name !== "AbortError") {
        lastError = err.message || "Agent request failed.";
      }
    } finally {
      if (streamRafId !== null) {
        cancelAnimationFrame(streamRafId);
        streamRafId = null;
      }
      streaming = false;
      activeStatusText = "";
      abortCtrl = null;
      if (!assistantMsg.content && !assistantMsg.actions.length && !assistantMsg.tools.length) {
        messages.pop();
      }
      saveSessionMessages(messages);
      render();
    }
  }

  return {
    init() {
      render();
    },
    refresh(force = false) {
      return loadStatus(force);
    },
    focusInput() {
      mountEl.querySelector("#agentInput")?.focus();
    },
    hasLoaded() {
      return status !== null;
    },
    isBusy() {
      return streaming;
    },
    async runPrompt(text) {
      if (streaming) return false;
      if (!status) await loadStatus();
      await sendPrompt(text);
      return true;
    },
  };
}
