# Micro-Experiences, In-App Changelog & What's New Roadmap

Delight thesis: **Lumetto behaves like a real brass study lamp on your desk** — warm, calm, immediate, and rewarding without clutter, neon, or gamification. All motion honors `accessibilityReduceMotion` / `prefers-reduced-motion: reduce`.

## Milestone 1 — Unified Changelog & What's New Splash (`1.0 (15)`) — **IN PROGRESS**

- **Single source of truth:** `CHANGELOG.md` + `RELEASE_HIGHLIGHTS.json`, compiled by `scripts/bump_version.py` into:
  - `packages/LumettoCore/Sources/LumettoCore/ReleaseNotes.swift` (offline, zero `project.pbxproj` edits, shared across macOS/iOS/iPadOS).
  - `GET /api/v1/changelog` in `server/main.py` (for the Web client).
- **Conventional-commit cleanup:** Strips prefixes (`feat(ux): `, `fix(alerts): `, etc.) automatically so in-app notes read naturally.
- **Clickable Version row in Settings:**
  - iOS / iPadOS: `Settings → About → Version` pushes `ChangelogView`.
  - macOS: `Settings → Calendar → About → Version` opens `ChangelogView` sheet, plus `Help → What's New & Changelog…`.
  - Web: Settings footer `Lumetto X.Y (B)` button opens the Changelog drawer.
- **Post-update What's New splash:**
  - Appears once after upgrading to a build with curated `RELEASE_HIGHLIGHTS.json` entries (never stacks on top of first-run onboarding; quiet on routine bugfix builds).
  - Includes direct `"Try Lamp Focus"` action CTA, `"Full Changelog"` link, and replay button inside `ChangelogView`.

## Milestone 2 — Phase 1: Core Rhythm Micro-Experiences (`1.0 (16)`) — **PLANNED**

1. **Adjustable Lamp Focus (`1h / 3h / Rest of day`) + Everywhere**
   - Extend Lamp Focus to iOS `WeekView` (spotlight Today column while dimming adjacent days) and macOS `MenuBarView`.
   - Tap/click the `Next 3 hours` pill in `LampFocusBanner` (or press `Shift+L`) to cycle beam width between **1 hour** (sprint), **3 hours** (default), and **Rest of day**.
   - Add a live countdown inside the banner (`"Next: Design Review in 14m"` or `"Clear for 3 hours"`).
2. **"Starting Soon" Meeting Ember (≤ 5 min before start)**
   - Upcoming meetings within 5 minutes (or currently live) get a gentle breathing brass border and elevated Join button.
3. **Quick Capture "Landed" Flash**
   - Brief `450ms` warm brass sweep over a newly created event block or task row so you immediately see where it landed.
4. **Checklist Mini-Sparks & Quiet Momentum**
   - Individual Trello checklist toggles emit a smaller 4-ray brass spark; reaching `N/N` sweeps the progress bar from brass to sage with a full spark.
   - Quiet `"N done today"` pill in the tasks header once at least one item is completed today (no streaks or gamified badges).

## Milestone 3 — Phase 2: Atmosphere & Craft + Optional Phase 3 Sound (`1.0 (17)`) — **PLANNED**

5. **Now-Pill Lamp Toggle:** Double-click / tap the live brass timestamp pill (`10:22 PM`) on the timeline to toggle Lamp Focus directly.
6. **Top-Edge Brass Sync Shimmer:** Whisper-thin brass hairline shimmer along the calendar top divider while force-refreshing.
7. **Smooth Theme Crossfade:** `220ms` crossfade when switching Paper ↔ Brass ↔ Midnight.
8. **Time-of-Day Quiet Copy:** Context-aware empty/all-clear copy (`"Clear morning ahead"`, `"Desk is clear"`, `"Quiet evening — lamp resting"` after 8 PM).
9. **Spatial Free-Slot Glow:** Soft warm-brass dashed pools previewing candidate slots on the calendar when using Got Time? / Organize My Day.
10. **Optional Acoustic Cues (Off by Default):** Settings toggle (`Sound effects`) for an ultra-quiet desk-lamp click (Lamp Focus toggle) and soft muted chime (completion / day cleared), respecting system mute and Focus modes.
