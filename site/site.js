(function () {
  "use strict";

  var VALID_THEMES = ["paper", "brass", "midnight"];
  var STORAGE_KEY = "lumetto-site-theme";

  function normalizeTheme(value) {
    return VALID_THEMES.indexOf(value) >= 0 ? value : "paper";
  }

  function applyTheme(theme, persist) {
    var next = normalizeTheme(theme);
    document.documentElement.dataset.theme = next;
    if (persist) {
      try {
        localStorage.setItem(STORAGE_KEY, next);
      } catch (e) {
        // Ignore storage errors in private browsing.
      }
    }
    var buttons = document.querySelectorAll("[data-theme-set]");
    for (var i = 0; i < buttons.length; i++) {
      var btn = buttons[i];
      var active = btn.getAttribute("data-theme-set") === next;
      btn.setAttribute("aria-pressed", active ? "true" : "false");
    }
  }

  function initTheme() {
    var initial = document.documentElement.dataset.theme || "paper";
    try {
      var saved = localStorage.getItem(STORAGE_KEY);
      if (saved) initial = saved;
    } catch (e) {
      // Default to paper below the evening brass hero.
    }
    applyTheme(initial, false);

    document.addEventListener("click", function (ev) {
      var target = ev.target.closest("[data-theme-set]");
      if (!target) return;
      applyTheme(target.getAttribute("data-theme-set"), true);
    });
  }

  function initOrganizeDemo() {
    var root = document.getElementById("demo-organize");
    if (!root) return;

    var toggle = document.getElementById("organize-toggle");
    var status = document.getElementById("organize-status");
    if (!toggle || !status) return;

    function render(organized) {
      root.dataset.state = organized ? "organized" : "queue";
      toggle.setAttribute("aria-pressed", organized ? "true" : "false");
      toggle.textContent = organized ? "Reset preview" : "Organize my day";
      status.textContent = organized
        ? "3 tasks placed in open slots · 2h 45m scheduled · no conflicts"
        : "3 tasks queued · 2h 45m fits in today\u2019s open slots";
    }

    render(false);
    toggle.addEventListener("click", function () {
      var next = root.dataset.state !== "organized";
      render(next);
    });
  }

  function initMirrorDemo() {
    var root = document.getElementById("demo-mirror");
    if (!root) return;

    var mirrorToggle = document.getElementById("mirror-enabled");
    var clipToggle = document.getElementById("mirror-clip");
    var status = document.getElementById("mirror-status");
    var eveningBlock = document.getElementById("mirror-evening-block");
    if (!mirrorToggle || !clipToggle || !status) return;

    function render() {
      var enabled = mirrorToggle.checked;
      var clip = clipToggle.checked;

      clipToggle.disabled = !enabled;
      root.dataset.mirror = enabled ? "on" : "off";
      root.dataset.clip = clip ? "on" : "off";

      var workBlocks = root.querySelectorAll("[data-mirror-slot]");
      var visibleCount = 0;
      for (var i = 0; i < workBlocks.length; i++) {
        var block = workBlocks[i];
        var isAfterHours = block.getAttribute("data-after-hours") === "true";
        var show = enabled && (!isAfterHours || !clip);
        block.hidden = !show;
        if (show) visibleCount += 1;
      }

      if (eveningBlock) {
        eveningBlock.classList.toggle("is-clipped", enabled && clip);
      }

      if (!enabled) {
        status.textContent = "Mirroring paused \u00b7 no personal blocks on Work calendar";
      } else if (visibleCount === 1) {
        status.textContent = "1 personal event shown as \u201cBusy\u201d \u00b7 titles hidden \u00b7 5:30 PM outside work hours";
      } else {
        status.textContent = visibleCount + " personal events shown as \u201cBusy\u201d \u00b7 titles hidden";
      }
    }

    mirrorToggle.addEventListener("change", render);
    clipToggle.addEventListener("change", render);
    render();
  }

  function initDockerCopy() {
    var btn = document.getElementById("copy-docker");
    var code = document.getElementById("docker-cmd");
    if (!btn || !code) return;

    var label = btn.querySelector("span");
    var timer = null;

    btn.addEventListener("click", function () {
      var text = (code.textContent || "").trim();
      if (!text) return;

      function done() {
        btn.dataset.copied = "true";
        if (label) label.textContent = "Copied";
        if (timer) clearTimeout(timer);
        timer = setTimeout(function () {
          btn.dataset.copied = "false";
          if (label) label.textContent = "Copy";
        }, 1800);
      }

      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(text).then(done).catch(function () {
          fallbackCopy(text, done);
        });
      } else {
        fallbackCopy(text, done);
      }
    });
  }

  function fallbackCopy(text, done) {
    var ta = document.createElement("textarea");
    ta.value = text;
    ta.setAttribute("readonly", "");
    ta.style.position = "fixed";
    ta.style.opacity = "0";
    document.body.appendChild(ta);
    ta.select();
    try {
      document.execCommand("copy");
      done();
    } catch (e) {
      // Clipboard unavailable.
    }
    document.body.removeChild(ta);
  }

  document.addEventListener("DOMContentLoaded", function () {
    initTheme();
    initOrganizeDemo();
    initMirrorDemo();
    initDockerCopy();
  });
})();
