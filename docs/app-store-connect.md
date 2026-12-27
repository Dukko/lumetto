# App Store Connect Submission Pack — Lumetto v1.0

Copy-paste metadata and release checklist for the **Universal Purchase** app record **`app.lumetto.client`** (Team ID **`7JMGXTD37C`**) covering **iPhone, iPad, and Mac**.

## 1. App Information

- **Name:** `Lumetto`
- **Subtitle (≤ 30 chars):** `Calendar, reminders & notes` *(27 chars)*
- **Bundle ID:** `app.lumetto.client`
- **SKU:** `lumetto-universal-v1`
- **Primary Category:** `Productivity`
- **Secondary Category:** *(optional)* `Business`
- **Primary Language:** `English (U.S.)`
- **Content Rights:** Does not contain third-party content
- **Age Rating:** `4+` (no objectionable content)

## 2. Version 1.0 Listing Copy

- **iOS / iPadOS Promotional Text (164/170 chars):**
  > Apple Calendar, Reminders, Trello, and Markdown notes in one local-first app. Built for iPhone, iPhone Duo, and iPad with widgets, Live Activities, and iCloud sync.

- **iOS / iPadOS Keywords (97/100 chars):**
  `calendar,reminders,trello,timeblock,planner,tasks,agenda,schedule,widgets,obsidian,markdown,notes`

- **macOS Promotional Text (164/170 chars):**
  > Apple Calendar, Reminders, Trello boards, and Markdown notes on one Mac desk. Includes 1–14 day views, menu bar agenda, keyboard shortcuts, and private iCloud sync.

- **macOS Keywords (99/100 chars):**
  `calendar,reminders,trello,timeblock,obsidian,markdown,menubar,planner,tasks,agenda,schedule,widgets`

- **Support URL:** `https://lumetto.dev/support/`
- **Marketing URL:** `https://lumetto.dev/`
- **Privacy Policy URL:** `https://lumetto.dev/privacy/`
- **Terms of Use URL:** `https://lumetto.dev/terms/` *(also referenced inside the Paywall)*

- **Description:**
  ```text
  Lumetto puts your calendar, tasks, and meeting notes on one desk.

  Built natively for iPhone, iPad, and Mac, Lumetto reads the calendars and reminders already configured in Apple Settings through EventKit. No separate account or server is required. Your preferences, custom calendar colors, hidden events, and time-block links sync privately through your own iCloud (CloudKit) database.

  Free core features
  • Unified draggable calendar (1 to 14 day view on Mac, Today and 3-day Week on iPhone)
  • Native Apple Calendar and Reminders via EventKit (iCloud, Google, Outlook, Exchange)
  • Two-way Trello board, card, and checklist sync (API key stored in Apple Keychain)
  • Natural-language Quick Capture, inline RSVP replies, and Out of Office events
  • Collapse duplicate meetings across accounts and hide noisy holds without deleting them
  • Paper (light), Brass (warm dark), and Midnight (slate dark) themes
  • Made for iPhone Duo: unfolded dual-pane Today desk and Tasks, full 7-day Week grid, two-column Vault reader, and automatic cover-screen continuity
  • Home Screen, Lock Screen, and Mac menu bar Widgets, plus Live Activities for meetings
  • Optional connection to a self-hosted Lumetto Docker server

  Lumetto Pro (Universal Purchase — one purchase covers iPhone, iPad, and Mac)
  • Smart Scheduling: Organize my day splits long tasks into chunks and proposes open slots around your meetings.
  • Busy Mirroring: Copy personal events to a work calendar as plain "Busy" blocks with no titles, locations, or notes, optionally limited to work hours.
  • Markdown / Obsidian Vault: Match local or iCloud Drive notes to upcoming meetings, pin reference notes, and create new prep sheets without overwriting existing files.
  • BYOK AI Assistant: Use Apple Intelligence on-device, OpenAI, Anthropic, or local Ollama to summarize meeting context and draft prep notes using your own key.

  Lumetto collects no analytics, advertising identifiers, or personal data. All credentials stay in the Apple Keychain.

  Privacy Policy: https://lumetto.dev/privacy/
  Terms of Use: https://lumetto.dev/terms/
  Support: https://lumetto.dev/support/
  ```

## 3. App Privacy Answers

- **Do you or your third-party partners collect data from this app?** **No** (`Data Not Collected`)
- Matches `PrivacyInfo.xcprivacy` across all targets (`Lumetto`, `LumettoMac`, `LumettoWidgets`, `LumettoWidgetsMac`, `LumettoShare`):
  - `NSPrivacyTracking = false`
  - `NSPrivacyTrackingDomains = []`
  - `NSPrivacyCollectedDataTypes = []`
  - `NSPrivacyAccessedAPICategoryUserDefaults`: `CA92.1`, `1C8F.1`
  - `NSPrivacyAccessedAPICategoryFileTimestamp`: `C617.1`
- Export Compliance: `ITSAppUsesNonExemptEncryption = false` is set in both `ios/support/App-Info.plist` and `macos/App-Info.plist`.

## 4. In-App Purchases & Subscriptions (StoreKit 2)

Matches `ios/Lumetto.storekit` and `EntitlementStore.swift`.

| Product ID | Type | Reference Name | Price | Intro Offer | Family Sharing |
|---|---|---|---|---|---|
| `app.lumetto.pro.monthly` | Auto-Renewable Subscription | Lumetto Pro Monthly | `$4.99 / month` | 14-day free trial | Enabled |
| `app.lumetto.pro.yearly` | Auto-Renewable Subscription | Lumetto Pro Yearly | `$29.99 / year` | 14-day free trial | Enabled |
| `app.lumetto.pro.lifetime` | Non-Consumable | Lumetto Pro Lifetime | `$44.99` once | — | Enabled |

- **Subscription Group:** `Lumetto Pro`
- **Localization (`en_US`):**
  - Monthly display name: `Lumetto Pro Monthly` — `All Lumetto Pro features billed monthly. Includes a 14-day free trial.`
  - Yearly display name: `Lumetto Pro Yearly` — `All Lumetto Pro features billed annually. Includes a 14-day free trial.`
  - Lifetime display name: `Lumetto Pro Lifetime` — `Unlock all Lumetto Pro features permanently with a one-time purchase.`
- Remember to attach all 3 IAPs / subscriptions to the Version 1.0 submission before clicking **Submit for Review**.

## 5. App Review Notes

```text
No Lumetto account or login is required to review the app.

Local-First Mode (Default):
- Lumetto reads calendars and reminders directly from Apple EventKit on the device/Mac once permission is granted.
- Core Calendar, Reminders, Quick Capture, RSVP, Themes, Widgets, and Trello integration work with no backend server.
- Local Network permission (NSLocalNetworkUsageDescription) is used only if a user opts into connecting their own self-hosted Lumetto Docker server in Settings → Connections.

iPhone Duo & Multi-Window Support:
- Lumetto supports multiple scenes (UIApplicationSupportsMultipleScenes) and adaptive SwiftUI layouts built with iOS 27.1 ArrangementView (guarded with #available for iOS 26 fallback).
- Unfolded (regular horizontal size class): Today pairs the day timeline with a companion Tasks pane, Week adds a 7-day grid option, Tasks pairs the queue with today's schedule, and Vault uses a two-column NavigationSplitView.
- Folded on the 5.4" outer screen (compact width): views automatically adapt to single-column layouts and a 3-day Week grid without losing state.

Lumetto Pro (StoreKit 2):
- Tap any PRO badge or open Settings → Connections & Pro → Upgrade to Lumetto Pro to view the paywall.
- Monthly ($4.99/mo) and Yearly ($29.99/yr) include a 14-day free trial; Lifetime ($44.99) is a one-time Universal Purchase covering iPhone, iPad, and Mac.
- Restore Purchases is available in both the paywall sheet and Settings → Connections & Pro.
- Privacy Policy and Terms of Use links are available in the paywall sheet, iOS Settings → About, and the macOS Help menu.

Optional Integrations (Not Required for Review):
- Trello sync accepts a user-supplied Trello API key and token stored in Apple Keychain.
- Markdown / Obsidian Vault uses standard system folder pickers (Security-Scoped Bookmarks) and creates new prep notes non-destructively (O_CREAT | O_EXCL).
- BYOK AI accepts a user-supplied OpenAI, Anthropic, or local Ollama endpoint/key stored in Keychain, or uses Apple Intelligence on-device when available.
```

## 6. Remaining Manual Steps (Account & Signing Required)

1. **Xcode Signing:** Open `ios/Lumetto.xcodeproj`, sign into your Apple ID for Team **`7JMGXTD37C`** under *Xcode → Settings → Accounts*, and confirm Automatic Signing provisions:
   - `app.lumetto.client` (iOS + macOS, iCloud/CloudKit `iCloud.app.lumetto.client`, Push Notifications, App Group)
   - `app.lumetto.client.widgets` (iOS + macOS)
   - `app.lumetto.client.share` (iOS)
2. **Create App Store Connect Records:** Create the Universal app record `app.lumetto.client`, enroll in the Apple Small Business Program (15% commission), and create the 3 StoreKit products listed in Section 4.
3. **Archive & Upload Both Platforms:**
   - Select scheme **`Lumetto`** (`Any iOS Device`) → *Product → Archive* → *Distribute App → App Store Connect → Upload*.
   - Select scheme **`LumettoMac`** (`Any Mac`) → *Product → Archive* → *Distribute App → App Store Connect → Upload*.
   - Confirm both builds appear under the single **`Lumetto`** App Store Connect record.
4. **Deploy CloudKit Schema to Production:** Launch a Debug build once on Mac and iPhone signed into iCloud so `CKSyncEngine` creates `LumettoSettingsZone`, `LumettoPreference`, and `LumettoTimeblockLink` in Development. Then open `icloud.developer.apple.com` → `iCloud.app.lumetto.client` → **Deploy Schema Changes → to Production**.
5. **TestFlight Verification:** Test EventKit access, CloudKit sync, StoreKit 2 Sandbox purchase + Restore Purchases across iPhone and Mac, Widgets, and the iOS Share Extension.
6. **Screenshots & "Made for iPhone Duo" Badge:** Capture real Simulator & Mac screenshots using `--demo` / `LUMETTO_DEMO=1` (see `design/screenshots/README.md`) and run `python3 scripts/frame_screenshots.py`. Upload the iPhone Duo inner (`ios-duo-inner/*.png`, `2007×2853`) and outer (`ios-duo-outer/*.png`, `1398×2034`) screenshots in App Store Connect to automatically enable the **Made for iPhone Duo** badge on your product page.
7. **Post-Approval:** Swap the `mailto:` launch buttons in `site/index.html` and `site/pro/index.html` with your live App Store URL.
