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

  function initWaitlistForms() {
    var forms = document.querySelectorAll("[data-waitlist-form]");
    if (!forms.length) return;
    var emailRe = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;

    function bindForm(form) {
      var input = form.querySelector('input[name="email"]');
      var hp = form.querySelector('input[name="website"]');
      var button = form.querySelector('button[type="submit"]');
      var status = form.querySelector(".waitlist-status");
      if (!input || !button || !status) return;

      var defaultLabel = button.textContent || "Notify me on launch";
      var source = form.getAttribute("data-waitlist-source") || "site";

      function setStatus(message, kind) {
        status.textContent = message || "";
        status.classList.remove("is-success", "is-error");
        if (kind) status.classList.add(kind === "success" ? "is-success" : "is-error");
      }

      form.addEventListener("submit", function (ev) {
        ev.preventDefault();
        var email = (input.value || "").trim().toLowerCase();
        if (!email || !emailRe.test(email)) {
          setStatus("Please enter a valid email address.", "error");
          input.focus();
          return;
        }

        button.disabled = true;
        button.textContent = "Joining\u2026";
        setStatus("", null);

        fetch("/api/waitlist", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            email: email,
            source: source,
            website: hp ? hp.value : ""
          })
        })
          .then(function (res) {
            return res.json().catch(function () { return {}; }).then(function (data) {
              return { ok: res.ok, data: data };
            });
          })
          .then(function (result) {
            if (!result.ok || !result.data || result.data.ok !== true) {
              var msg = (result.data && result.data.error) || "Could not join right now. Please try again.";
              setStatus(msg, "error");
              button.disabled = false;
              button.textContent = defaultLabel;
              return;
            }
            if (result.data.alreadyRegistered) {
              setStatus("You\u2019re already on the list \u2014 we\u2019ll email you on launch day.", "success");
            } else {
              setStatus("You\u2019re on the list \u2014 one email on launch day.", "success");
            }
            input.value = "";
            button.disabled = false;
            button.textContent = defaultLabel;
          })
          .catch(function () {
            setStatus("Network error \u2014 please try again in a moment.", "error");
            button.disabled = false;
            button.textContent = defaultLabel;
          });
      });
    }

    for (var i = 0; i < forms.length; i++) {
      bindForm(forms[i]);
    }
  }

  function formatTimecode(sec) {
    var total = Math.max(0, Math.floor(Number.isFinite(sec) ? sec : 0));
    var mins = Math.floor(total / 60);
    var rem = total % 60;
    return mins + ":" + (rem < 10 ? "0" + rem : String(rem));
  }

  function initWalkthroughPlayer() {
    var player = document.getElementById("walkthrough-player");
    var video = document.getElementById("walkthrough-video");
    var playBtn = document.getElementById("walkthrough-play-btn");
    var ccToggle = document.getElementById("walkthrough-cc-toggle");
    var captionEl = document.getElementById("walkthrough-caption-text");
    var timeEl = document.getElementById("walkthrough-time");
    if (!player || !video || !captionEl || !timeEl) return;

    var FALLBACK_CUES = [
      { start: 0.0, end: 8.0, text: "[Warm ambient Rhodes piano] Calendar, Apple Reminders, Trello & Markdown notes \u2014 on one calm desk." },
      { start: 8.0, end: 13.8, text: "Free core forever \u00b7 Reads calendars & reminders directly via EventKit, with private iCloud sync and zero Lumetto servers." },
      { start: 13.8, end: 20.0, text: "Three high-contrast lighting themes \u00b7 Paper, Brass, and Midnight." },
      { start: 20.0, end: 33.0, text: 'Busy Mirroring (Pro) \u00b7 Block work hours as plain "Busy" \u2014 titles, locations, and notes never cross accounts.' },
      { start: 33.0, end: 39.5, text: "Organize my day (Pro) \u00b7 Splits long tasks into open calendar gaps for your approval before anything is scheduled." },
      { start: 39.5, end: 46.0, text: "Markdown / Obsidian Vault (Pro) \u00b7 Non-destructive meeting prep notes with Apple Intelligence, OpenAI, Anthropic, or local Ollama." },
      { start: 46.0, end: 55.0, text: "Made for iPhone Duo \u00b7 Zero telemetry \u00b7 Plus a 100% free MIT self-hosted Docker edition." },
      { start: 55.0, end: 60.5, text: "Free core forever \u00b7 Universal Purchase across iPhone, iPad, and Mac \u00b7 lumetto.dev" }
    ];

    var chapters = Array.prototype.slice.call(player.querySelectorAll(".chapter-btn[data-seek]"));
    var track = video.textTracks && video.textTracks.length ? video.textTracks[0] : null;
    var captionsOn = true;

    function getCaptionText(currentTime) {
      if (track && track.activeCues && track.activeCues.length) {
        var chosen = track.activeCues[track.activeCues.length - 1];
        for (var c = 0; c < track.activeCues.length; c++) {
          var candidate = track.activeCues[c];
          if (currentTime >= candidate.startTime && currentTime < candidate.endTime) {
            chosen = candidate;
            break;
          }
        }
        return String(chosen.text || "").replace(/\s*\n\s*/g, " ").trim();
      }
      for (var i = 0; i < FALLBACK_CUES.length; i++) {
        var cue = FALLBACK_CUES[i];
        if (currentTime >= cue.start && currentTime < cue.end) {
          return cue.text;
        }
      }
      return FALLBACK_CUES[FALLBACK_CUES.length - 1].text;
    }

    function updateChapters(currentTime) {
      if (!chapters.length) return;
      var activeIdx = 0;
      for (var i = 0; i < chapters.length; i++) {
        var start = parseFloat(chapters[i].getAttribute("data-seek") || "0");
        if (currentTime + 0.05 >= start) {
          activeIdx = i;
        }
      }
      for (var j = 0; j < chapters.length; j++) {
        if (j === activeIdx) {
          chapters[j].setAttribute("aria-current", "true");
        } else {
          chapters[j].removeAttribute("aria-current");
        }
      }
    }

    function syncUI() {
      var now = Number.isFinite(video.currentTime) ? video.currentTime : 0;
      var dur = Number.isFinite(video.duration) && video.duration > 0 ? video.duration : 60;
      timeEl.textContent = formatTimecode(now) + " / " + formatTimecode(dur);
      var text = getCaptionText(now);
      if (captionEl.textContent !== text) {
        captionEl.textContent = text;
      }
      updateChapters(now);
    }

    if (track) {
      // Load WebVTT cues silently without colliding with the video's built-in lower-third pill.
      track.mode = "hidden";
      track.addEventListener("cuechange", syncUI);
    }

    video.addEventListener("loadedmetadata", syncUI);
    video.addEventListener("timeupdate", syncUI);
    video.addEventListener("seeked", syncUI);
    video.addEventListener("play", function () {
      player.dataset.started = "true";
    });

    if (playBtn) {
      playBtn.addEventListener("click", function () {
        player.dataset.started = "true";
        video.play().catch(function () {
          // Autoplay or decoding may require native controls in restricted contexts.
        });
      });
    }

    if (ccToggle) {
      ccToggle.addEventListener("click", function () {
        captionsOn = !captionsOn;
        player.dataset.captions = captionsOn ? "on" : "off";
        ccToggle.setAttribute("aria-pressed", captionsOn ? "true" : "false");
        ccToggle.textContent = captionsOn ? "CC: On" : "CC: Off";
        if (track) {
          track.mode = captionsOn ? "hidden" : "disabled";
        }
      });
    }

    for (var k = 0; k < chapters.length; k++) {
      (function (btn) {
        btn.addEventListener("click", function () {
          var targetSec = parseFloat(btn.getAttribute("data-seek") || "0");
          player.dataset.started = "true";
          try {
            video.currentTime = targetSec;
          } catch (e) {
            // Seek may throw before metadata arrives; wait for loadedmetadata.
          }
          timeEl.textContent = formatTimecode(targetSec) + " / " + formatTimecode(Number.isFinite(video.duration) && video.duration > 0 ? video.duration : 60);
          captionEl.textContent = getCaptionText(targetSec);
          updateChapters(targetSec);
          video.play().catch(function () {});
        });
      })(chapters[k]);
    }

    syncUI();
  }

  document.addEventListener("DOMContentLoaded", function () {
    initTheme();
    initWalkthroughPlayer();
    initOrganizeDemo();
    initMirrorDemo();
    initDockerCopy();
    initWaitlistForms();
  });
})();
