# Plan 004: App Sandbox, Privacy Manifest & App Store Submission

## Goal
Prepare the macOS, iOS, Share Extension, and WidgetKit targets to pass **App Review** on the first submission.

## Steps
1. **Bundle IDs & Entitlements**:
   - Replace `YOUR_TEAM_ID` in `ios/Lumetto.xcodeproj/project.pbxproj`, `macos/build.sh`, and `.entitlements` files with your Apple Developer Team ID.
   - Enable **App Sandbox** on macOS (`com.apple.security.app-sandbox`), adding only:
     - `com.apple.security.network.client`
     - `com.apple.security.personal-information.calendars`
     - `com.apple.security.files.user-selected.read-write`
     - `com.apple.security.files.bookmarks.app-scope`
   - Configure iCloud/CloudKit container `iCloud.app.lumetto.client` and shared App Group `group.app.lumetto.client`.
2. **Privacy Manifest (`PrivacyInfo.xcprivacy`)**:
   - Declare `NSPrivacyTracking = false`, empty tracking domains, and `NSPrivacyAccessedAPITypes` for `UserDefaults` (`CA92.1`) and file timestamps (`C617.1`) if used.
3. **Usage Descriptions (`Info.plist`)**:
   - Clear, user-facing strings for `NSCalendarsFullAccessUsageDescription` and `NSRemindersFullAccessUsageDescription`.
4. **App Store Connect Checklist**:
   - Enroll in the **Apple Small Business Program** (15% commission instead of 30%).
   - Host `PRIVACY.md` and a support page on a public HTTPS domain.
   - Capture crisp screenshots in **Paper** (light) and **Brass** (dark) themes for macOS, iPhone, Widgets, and Live Activities.
   - Provide App Review notes explaining local-first EventKit mode, optional Self-Hosted mode, and StoreKit 2 test account instructions.

## Done criteria
- Zero App Sandbox violations when reading/writing EventKit and bookmarked Markdown folders.
- Clean archive & TestFlight upload for both macOS and iOS.
