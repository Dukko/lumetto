# Plan 001: Local-First Engine & CloudKit Sync

## Goal
Make the macOS and iOS apps work **100% standalone** with zero Linux/Docker server required, while keeping **Self-Hosted Server mode** as an optional advanced toggle in Settings.

## Scope
- `packages/LumettoCore/Sources/LumettoCore/`
- `macos/Sources/Lumetto/`
- `ios/Lumetto/`

## Steps
1. **Protocol-backed data layer (`LumettoDataSource`)**:
   - Define `protocol LumettoDataSource` covering calendar events, calendars, reminders, Trello boards/cards, time-block links, preferences, and optional vault operations.
   - Keep existing `API.swift` as `SelfHostedDataSource` (enabled only when the user opts into Self-Hosted mode and enters a server URL + Bearer token).
   - Add `LocalDataSource`:
     - **Calendar & Reminders:** Native `EventKit` (`EKEventStore`) reading/writing iCloud, Google, Outlook, and Exchange accounts already signed into macOS/iOS.
     - **Trello:** Direct `URLSession` calls to `api.trello.com` using API key + token stored securely in Apple Keychain.
     - **Markdown / Obsidian Vault:** User-selected folder via Security-Scoped Bookmarks (`NSOpenPanel` / `UIDocumentPickerViewController`), persisted in Keychain/UserDefaults (`startAccessingSecurityScopedResource`).
2. **CloudKit private database sync (`CKSyncEngine`)**:
   - Sync `calendars`, `calendarColors`, `hiddenEvents`, `taskLists`, `icons`, `appearance`, `layout`, `newItems` (`contextMode`), and `timeblockLinks` via the user's private iCloud database (zero developer server costs).
3. **Generalized accounts**:
   - Replace static `"Work"` / `"Personal"` assumptions in SwiftUI views with arbitrary account labels derived from `EKCalendar.source.title` (or user-defined labels in Self-Hosted mode).
4. **On-device scheduling & Busy Mirroring engines**:
   - Port `find_free_slots`, `plan_chunks`, `organize_day`, and `reconcile_mirrors` pure logic into `LumettoCore` with `swift test` coverage.
   - Schedule lightweight background mirror refreshes via `BGAppRefreshTask` (iOS) and timer/wake hook (macOS).

## Done criteria
- Fresh install works end-to-end with zero server URL configured.
- `swift test` passes in `packages/LumettoCore/` covering chunking, organize-day deduplication, and mirror loop prevention.
- Preferences sync between macOS and iOS via private CloudKit.
