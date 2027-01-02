# Changelog

All notable changes to Lumetto are documented in this file.

Pre-launch TestFlight builds stay on marketing version `1.0` (`1.0.0`) with an explicit, incrementing build number tracked in `VERSION` (tagged `v1.0-b<build>`). Post-launch releases follow Semantic Versioning (`1.0.x`, `1.1.0`, … tagged `vX.Y.Z`).

## [1.1.2 (33)] - 2027-01-01 (`v1.1.2`)

### Changed
- Import .ics calendar files by opening them on Mac, iOS, or iPad, or dragging and dropping onto Lumetto (with File > Import .ics File… on Mac)

## [1.1.1 (32)] - 2027-01-01 (`v1.1.1`)

### Changed
- iPad 3-pane WeekView desk with Mini-Month/Sources sidebar, 1/3/5/7/List picker, drag-to-schedule, and inline Tasks/Inspector/AI rail
- Calm iPhone Today bar, unified Day Summary strip, merged 3-day WeekView header, translucent Liquid Glass NextUp, and toolbar Quick Capture
- Active dismissible task filter chips, inline quick-add, redesigned EventSheet and CaptureSheet, and SearchTab iPad width constraint
- WCAG custom calendar color contrast, explicit Work/Personal/Focus badges, dynamic theme updates without view teardown, >=44pt targets, 11pt floor, Reduce Motion, and VoiceOver slot creation
- Balance macOS toolbar (centered day span, unified Today pill, Refresh in More) and add Tasks/Assistant switcher to right rail (6fe74e6)

## [1.1 (31)] - 2027-01-01 (`v1.1-b31`)

### Changed
- Balance macOS toolbar (centered day span, unified Today pill, Refresh in More) and add Tasks/Assistant switcher to right rail

## [1.1 (30)] - 2027-01-01 (`v1.1-b30`)

### Changed
- Pause hidden-tab web sync, memoize icon inference, debounce rail search, and hoist calendar Trello index
- Parallelize bounded batch calendar/Trello writes and batch timeblocks.json persistence
- Warm allCalendars cache with coalescing, add in-memory CacheStore/config caching, and avoid double JSON dumps
- Enable GZip with SSE bypass, fix static/avatar Cache-Control, and keep Obsidian cache warm
- Consume cached Store collections and eliminate redundant view work on iOS and macOS
- Coalesce Store refreshes, cache derived collections, offload widget/prefs I/O, and diff Alerts
- Parallelize calendar/widget fetches, cache iCal parses, and skip completed widget reminders
- Optimize LumettoCore regexes, date parsing, Trello index, and vault reads

## [1.1 (29)] - 2027-01-01 (`v1.1-b29`)

### Changed
- Add timeline event resize lips and fix widget Service Token auth

## [1.1 (28)] - 2027-01-01 (`v1.1-b28`)

### Changed
- Support permanent Cloudflare Access Service Token authentication

## [1.1 (27)] - 2026-12-31 (`v1.1.0`)

### Added
- feat(search): unified full-range search across events, tasks, and vault notes
- feat(planner): auto-block Focus Time on workdays, onboarding calendar defaults, and un-plannable task exclusions
- feat(meetings): one-click Join controls, streamlined agenda-first meeting prep, and single-vs-series recurring event deletion
- feat(ux): Lamp Focus 3-hour spotlight, Trello cards on timeline, drag landing shadows, and in-app Changelog / What's New

## [1.0 (26)] - 2026-12-30 (`v1.0-b26`)

### Changed
- Implement unified full-range search across server, iOS, macOS, and web

## [1.0 (25)] - 2026-12-30 (`v1.0-b25`)

### Changed
- Allow marking tasks un-plannable in Organize my day

## [1.0 (24)] - 2026-12-30 (`v1.0-b24`)

### Changed
- Auto-block Focus Time on work days and add onboarding defaults

## [1.0 (23)] - 2026-12-30 (`v1.0-b23`)

### Changed
- Streamline meeting prep notes to brief agenda-first format
- site: add PeerPush launch badge to footer

## [1.0 (22)] - 2026-12-29 (`v1.0-b22`)

### Added
- feat(calendar): offer deleting single event or entire series for recurring events

### Fixed
- fix(web): remove duplicate status declaration in connections drawer

### Changed
- Merge remote-tracking branch 'origin/main'

## [1.0 (21)] - 2026-12-29 (`v1.0-b21`)

### Added
- feat(meetings): surface one-click Join controls and expand meeting link detection

## [1.0 (20)] - 2026-12-29 (`v1.0-b20`)

### Added
- feat(granola): add optional free-tier Granola MCP sync and Copy for Granola

### Fixed
- fix(web): import localDayKey for Lamp Focus and center What's New dialog

## [1.0 (19)] - 2026-12-29 (`v1.0-b19`)

### Added
- feat(calendar): add snapped drag landing shadow and dim all-day events in Lamp Focus

## [1.0 (18)] - 2026-12-29 (`v1.0-b18`)

### Fixed
- fix(planner): schedule Trello cards directly via PATCH and enforce working hours in Organize my day

## [1.0 (17)] - 2026-12-29 (`v1.0-b17`)

### Fixed
- fix(ios): use valid frame height parameters for DayGrid task overflow button

## [1.0 (16)] - 2026-12-29 (`v1.0-b16`)

### Added
- feat(trello): show dated cards on calendar timeline without calendar event duplication

## [1.0 (15)] - 2026-12-28 (`v1.0-b15`)

### Added
- feat(release): add in-app Changelog viewer, What's New splash, and save micro-experiences roadmap

## [1.0 (14)] - 2026-12-28 (`v1.0-b14`)

### Added
- feat(ux): add Lamp Focus 3-hour spotlight, task completion brass spark, and all-clear lamp across macOS, iOS, and Web

## [1.0 (13)] - 2026-12-28 (`v1.0-b13`)

### Added
- Unified versioning via `VERSION`, `server/version.py`, and `scripts/bump_version.py` across iOS, macOS, extensions, Python server, and web.
- Version and build number display in iOS Settings, macOS Settings, server `/api/v1/health` & `/api/v1/settings/connections`, and web Settings footer.
- `CHANGELOG.md` and annotated git release tags (`v1.0-b<build>` pre-launch, `vX.Y.Z` post-launch).

### Changed
- Synced all targets to `1.0` (`1.0.0`) build `13` to match and overtake prior TestFlight builds (iOS `12`, macOS `10`).
- Recent pre-tag highlights included calendar management & iCal subscriptions, per-calendar alert muting synced with hidden calendars, macOS sidebar bottom bar, iPad resizable split column, force refresh shortcuts/pull-to-refresh, and cross-platform UX/accessibility polish.
