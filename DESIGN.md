---
name: Lumetto
description: Warm dark evening-study workspace unifying Google Calendar (Work & Personal), Apple Reminders (EventKit), and Trello projects.
colors:
  brass: "#d49a3a"
  brass-hover: "#e0ab4f"
  canvas-walnut: "#171614"
  rail-umber: "#1d1b18"
  topbar-charcoal: "#1a1815"
  surface-espresso: "#211f1c"
  surface-hover: "#282520"
  surface-active: "#2e2a23"
  border-warm: "#302c26"
  border-strong: "#463f35"
  parchment: "#ede8df"
  text-secondary: "#c2b9ab"
  text-muted: "#9a9082"
  work-rose: "#c76565"
  work-text: "#eba2a2"
  personal-sage: "#6ba07d"
  personal-text: "#9fd1b0"
  reminder-slate: "#6f9fcf"
  reminder-text: "#a7c9f0"
  danger-terracotta: "#d46a60"
  success-moss: "#79b88c"
typography:
  heading:
    fontFamily: "Schibsted Grotesk, system-ui, -apple-system, sans-serif"
    fontSize: "19px"
    fontWeight: 600
    lineHeight: 1.25
    letterSpacing: "-0.02em"
  section-title:
    fontFamily: "Schibsted Grotesk, system-ui, -apple-system, sans-serif"
    fontSize: "14px"
    fontWeight: 600
    lineHeight: 1.3
    letterSpacing: "-0.01em"
  body:
    fontFamily: "Schibsted Grotesk, system-ui, -apple-system, sans-serif"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: 1.45
    letterSpacing: "0em"
  label:
    fontFamily: "Schibsted Grotesk, system-ui, -apple-system, sans-serif"
    fontSize: "11px"
    fontWeight: 600
    lineHeight: 1.2
    letterSpacing: "0.08em"
  code:
    fontFamily: "ui-monospace, SFMono-Regular, Menlo, monospace"
    fontSize: "11px"
    fontWeight: 400
    lineHeight: 1.4
    letterSpacing: "0em"
rounded:
  sm: "5px"
  md: "7px"
  lg: "9px"
  pill: "999px"
spacing:
  xs: "6px"
  sm: "10px"
  md: "16px"
  lg: "22px"
components:
  button-primary:
    backgroundColor: "{colors.brass}"
    textColor: "{colors.canvas-walnut}"
    rounded: "{rounded.md}"
    padding: "7px 12px"
  button-primary-hover:
    backgroundColor: "{colors.brass-hover}"
    textColor: "{colors.canvas-walnut}"
    rounded: "{rounded.md}"
    padding: "7px 12px"
  button-ghost:
    backgroundColor: "transparent"
    textColor: "{colors.text-secondary}"
    rounded: "{rounded.md}"
    padding: "7px 12px"
  card-surface:
    backgroundColor: "{colors.surface-espresso}"
    textColor: "{colors.parchment}"
    rounded: "{rounded.lg}"
    padding: "12px 13px"
  nav-item:
    backgroundColor: "transparent"
    textColor: "{colors.text-secondary}"
    rounded: "{rounded.md}"
    padding: "8px 10px"
  nav-item-active:
    backgroundColor: "{colors.surface-active}"
    textColor: "{colors.parchment}"
    rounded: "{rounded.md}"
    padding: "8px 10px"
---

# Design System: Lumetto

<!-- impeccable:design-map -->
Name: Lumetto
Colors: brass #d49a3a, brass-hover #e0ab4f, canvas-walnut #171614, rail-umber #1d1b18, topbar-charcoal #1a1815, surface-espresso #211f1c, surface-hover #282520, surface-active #2e2a23, border-warm #302c26, border-strong #463f35 (+11 more in the frontmatter)
Fonts: Schibsted Grotesk (heading, section-title, body, label); ui-monospace (code)
Type sizes: heading 19px, section-title 14px, body 13px, label 11px, code 11px
Spacing: xs 6px, sm 10px, md 16px, lg 22px
Radius: sm 5px, md 7px, lg 9px, pill 999px
North Star: "The Evening Study Desk"
Rules:
- The Brass Restraint Rule. Brass appears only on the live now-line, the primary create button, focus rings, active board/checklist progress, and active preview indicators — never as decorative panel chrome.
- The Account Hue Rule. Work Work and Personal events always carry both their color-coded surface/badge tint and an explicit text label (`Work` / `Personal`), never relying on hue alone.
Elevation:
- Slide-over Drawer: -12px 0 36px rgba(0, 0, 0, 0.45)
- Quick Capture Omnibar: 0 24px 64px rgba(0, 0, 0, 0.58)
Don't:
- Don't add one-sided colored accent bars down the left edge of rounded cards.
- Don't nest rounded cards inside rounded cards in the main working panes.
- Don't override HTML `[hidden]` on overlays or drawers with unguarded `display: flex`.
- Don't introduce cold white/blue SaaS KPI tiles or decorative glow halos outside the warm brass vocabulary.
Do:
- Do keep all functional UI text at `11px` or larger and body/hint copy at `12px–13px`.
- Do align timestamps, durations, counters, and checklist ratios with `font-variant-numeric: tabular-nums`.
- Do use full subtle borders plus badges/dots to distinguish accounts and states.
- Do keep themes consistent across Paper (light), Brass (warm dark), and Midnight (cool dark), ensuring readable contrast on custom calendar colors.
- Do draw icons as crisp uniform inline SVGs (`1.8px–2px` stroke) rather than Unicode emojis.
Components (4): Schedule Event Card, Brass Now-Line, Reminder Row, Trello Card
Full: .impeccable/design-full.md (read a section when you need its detail)
