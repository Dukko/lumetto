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

## Themes (Paper · Brass · Midnight)

Lumetto ships three curated themes sharing the same semantic token contract across light and dark reading environments:
- **Paper (Light Linen + Warm Ochre):** warm linen surfaces (`#faf7f0`) paired with warm ochre brass accents (`#96620f`) for bright daytime use.
- **Brass (Warm Dark Evening Study):** walnut-and-espresso dark base (`#171614` / `#1d1b18` / `#211f1c`) paired with parchment ink (`#ede8df`) and warm brass accent (`#e5a83b` / `#d49a3a`).
- **Midnight (Cool Deep Dark):** slate-charcoal dark base for low-light rooms and OLED displays.

All primary actions, live now-line, focus rings, account hues (`Work` rose, `Personal` sage, `iCloud` blue/indigo), and tabular numerals maintain readable contrast across all three themes.

## Creative North Star: "The Evening Study Desk"

Lumetto sits on a warm walnut-and-espresso dark palette designed for calm, sustained morning check-ins and pinned-tab use across Work work and personal projects. Rather than adopting the stark white-and-blue SaaS KPI-card dashboard or high-contrast neon mission-control tropes, it pairs recessed dark-umber navigation with crisp hairline dividers, high-contrast parchment typography, and one warm brass accent for primary actions and the live current-time line.

Every visual element serves fast daily scanning across three temporal cadences: scheduled time blocks, checkable daily reminders, and multi-step Trello project cards. Standard platform controls carry every interaction so the tool disappears into the task.

**Key Characteristics:**
- Warm walnut-slate base (`#171614`) layered with recessed umber rail (`#1d1b18`) and espresso working cards (`#211f1c`).
- Single brass accent (`#d49a3a`) reserved strictly for primary actions, live now-line, active focus rings, and selection highlights.
- Distinct, muted dual-account hues: rose (`#c76565`) for Work Work and sage (`#6ba07d`) for Personal.
- Strict tabular numerals (`font-variant-numeric: tabular-nums`) on every timestamp, duration, counter, and checklist ratio.

## Colors

A restrained warm dark palette with semantic account colors doing real filtering and categorization work.

### Primary
- **Brass** (`#d49a3a`): Primary action button (`+ Quick add`), live now-line indicator, active focus ring, and active board/checklist progress fills.
- **Brass Hover** (`#e0ab4f`): Hover shift for primary buttons.

### Secondary
- **Work Rose** (`#c76565`) & **Work Text** (`#eba2a2`): Border tints, account dot, and accessible badge text for Work calendar events. Diagonal rose-brass hatching marks **Out of Office** (`outOfOffice`) blocks.
- **Personal Sage** (`#6ba07d`) & **Personal Text** (`#9fd1b0`): Border tints, account dot, completed check state, and accessible badge text for Personal calendar events.
- **Reminder Slate** (`#6f9fcf`) & **Reminder Text** (`#a7c9f0`): Circular checkboxes, calendar chips, and timed reminder blocks synced via EventKit.

### Neutral
- **Canvas Walnut** (`#171614`): App backdrop and darkest surface.
- **Rail Umber** (`#1d1b18`): Left navigation rail, slide-over drawer, and omnibar dialog surface.
- **Topbar Charcoal** (`#1a1815`): Fixed top control bar.
- **Surface Espresso** (`#211f1c`): Default card, reminder row, input, and sync box surface.
- **Surface Hover** (`#282520`) / **Surface Active** (`#2e2a23`): Interactive hover and selected control backgrounds.
- **Warm Hairline** (`#302c26`) / **Strong Border** (`#463f35`): Structural dividers and card edges.
- **Parchment** (`#ede8df`): Primary readable ink.
- **Muted Warm Gray** (`#c2b9ab` secondary / `#9a9082` muted): Metadata, timestamps, and labels kept at readable contrast.

### Named Rules
**The Brass Restraint Rule.** Brass appears only on the live now-line, the primary create button, focus rings, active board/checklist progress, and active preview indicators — never as decorative panel chrome.
**The Account Hue Rule.** Work Work and Personal events always carry both their color-coded surface/badge tint and an explicit text label (`Work` / `Personal`), never relying on hue alone.

## Typography

**Display / Body / Label Font:** `Schibsted Grotesk`, falling back to `system-ui, -apple-system, sans-serif`. One crisp workhorse neo-grotesque carries headings, controls, cards, and data labels without mixing display serifs or decorative monospace.

### Hierarchy
- **Heading** (`600`, `19px`, line-height `1.25`, tracking `-0.02em`): Top bar active date title.
- **Section Title** (`600`, `14px`, line-height `1.3`, tracking `-0.01em`): Pane headings (`Schedule`, `Apple Reminders`, `Trello Projects`) and drawer headers.
- **Body** (`400–600`, `13px`, line-height `1.45`): Card titles, reminder text, form inputs, and navigation links.
- **Label** (`600`, `11px`, line-height `1.2`, tracking `0.08em`, uppercase): Rail section labels, reminder group headers (`Overdue`, `Today`, `Upcoming`), and status badges. Every functional label respects the `11px` floor.
- **Code** (`ui-monospace, SFMono-Regular, Menlo, monospace`, `400`, `11px`, line-height `1.4`): Copyable OAuth redirect URIs, CLI setup commands, and binary paths inside the Connections drawer.

## Layout

- **Desktop shell:** Full-height flex column with a `52px` whisper-quiet top bar (sidebar toggles, Month/Range heading + ISO week pill `W52`, Prev/Today/Next, capacity pill, compact `1 / 3 / 5 / 7` + `More` day selector, `OOO`, Refresh, `+ New (N)`) above a split workspace: collapsible `224px` left **Mini-Month & Calendars Sidebar**, draggable vertical time-grid **Calendar** (`minmax(0, 1fr)`), collapsible `348px` unified **Tasks Side Rail** (`Tasks`, `Email`, `Vault`), and optional right-docked **AI Agent** sidebar (`A`).
- **Left Sidebar (`\`):** Interactive mini-month calendar (highlighting the active visible range, solid accent Today circle, and scheduled-item dots), grouped calendar picker (`Work Work`, `Personal`, `iCloud`) with custom color pickers, plus `Reminders` and `Trello` source filters and compact bottom sync status card.
- **Calendar grid:** Sticky day headers with dynamic `GMT` offset + sticky all-day/multi-day continuous tray over a scrollable time grid with live gutter time pill, 15-minute pointer drag snap, edge-pan chevron cues, duplicate-event collapsing with multi-calendar color tabs, video meeting link detection, RSVP state, and right-click context menu.
- **Tasks Side Rail (`.`):** Source tabs (`All | Reminders | Trello` + `Email` triage), search, board/list dropdown, `Done` toggle, inline quick-add, chronological **Dated** stream (with hover date-jump button for out-of-range items), and collapsible **Undated** section at the bottom.
- **Mobile (`<= 780px`):** Segmented bottom/top mobile tabs (`Calendar`, `Tasks`, `Sources`, `Agent`) displaying one full-width pane at a time; desktop left/right sidebar toggles stay hidden.

## Elevation & Depth

Lumetto relies primarily on **tonal surface layering and hairline borders** (`#171614` → `#1d1b18` → `#211f1c` with `#302c26` edges) rather than heavy drop shadows inside the main desk.

**Shadow Vocabulary:**
- **Slide-over Drawer:** `-12px 0 36px rgba(0, 0, 0, 0.45)` — separates editing panels from the dimmed working desk (`opacity: 0.58`).
- **Quick Capture Omnibar:** `0 24px 64px rgba(0, 0, 0, 0.58)` — floats the native `<dialog>` above a translucent scrim.

## Shapes

- **Compact controls (`5px`):** Segmented active segments, board filter tabs, tags, and compact action buttons.
- **Interactive rows & buttons (`7px`):** Navigation items, buttons, inputs, reminder rows, and calendar event cards.
- **Grouped cards & banners (`9px`):** Trello cards, connection sections, notices, and empty states.
- **Pills (`999px`):** Capacity indicator, status tags, and live account dots.
- Full subtle borders frame every rounded card; no one-sided colored side-bars are used on rounded containers.

## Components

- **Primary Button (`+ Quick add`):** Solid brass (`#d49a3a`), dark walnut ink (`#171614`), `7px` radius, `7px 12px` padding, keyboard hint chip (`N`). Hover shifts to `#e0ab4f`; `:focus-visible` shows a `2px` brass outline offset `2px`.
- **Ghost / Danger Buttons:** Transparent or soft terracotta (`rgba(212,106,96,0.14)`) with full borders for secondary and destructive drawer actions.
- **Rail Navigation & Connections Card:** `8px 10px` full-width buttons with SVG outline icons (`15px`, `1.8px` stroke) and right-aligned tabular counts. Bottom Connections card surfaces live per-source state (`OAuth live`, `iCal read-only`, `Sign in`, `Not set`).
- **Schedule Event Card:** Full subtle account-tinted border, account badge (`Work` or `Personal`), optional `Read-only iCal` tag, right-aligned tabular duration, and dimmed opacity (`0.52`) for past events.
- **Brass Now-Line:** Inline flex divider with solid brass timestamp chip and `2px` brass rule separating elapsed and upcoming schedule blocks.
- **Reminder Row:** Circular completion button (`17px`, terracotta outline when overdue, filled sage when done) beside inline clickable title and list/due metadata.
- **Trello Card:** Board & color label chips, clickable title, `3px` brass checklist progress bar, inline checkbox toggles on the lead card (all cards in expanded board view), and compact list-move `<select>`.
- **Slide-over Inspector & Connections Drawer:** Right-docked `440px` sheet (`[hidden]` strictly `display: none !important;`) with `180ms cubic-bezier(0.22, 1, 0.36, 1)` entry transition.

## Do's and Don'ts

### Do:
- **Do** keep all functional UI text at `11px` or larger and body/hint copy at `12px–13px`.
- **Do** align timestamps, durations, counters, and checklist ratios with `font-variant-numeric: tabular-nums`.
- **Do** use full subtle borders plus badges/dots to distinguish accounts and states.
- **Do** keep themes consistent across Paper (light), Brass (warm dark), and Midnight (cool dark), ensuring readable contrast on custom calendar colors.
- **Do** draw icons as crisp uniform inline SVGs (`1.8px–2px` stroke) rather than Unicode emojis.

### Don't:
- **Don't** add one-sided colored accent bars down the left edge of rounded cards.
- **Don't** nest rounded cards inside rounded cards in the main working panes.
- **Don't** override HTML `[hidden]` on overlays or drawers with unguarded `display: flex`.
- **Don't** introduce cold white/blue SaaS KPI tiles or decorative glow halos outside the warm brass vocabulary.
