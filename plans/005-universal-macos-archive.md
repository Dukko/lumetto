# Plan 005: Universal macOS App Store Archive (`LumettoMac`)

## Goal
Package the macOS app inside `ios/Lumetto.xcodeproj` so **iOS, iPadOS, and macOS** ship as a single **Universal Purchase** under App Store Connect record **`app.lumetto.client`** (Team ID **`7JMGXTD37C`**).

## Scope
- `ios/Lumetto.xcodeproj/project.pbxproj`
- `macos/Lumetto.entitlements`, `macos/Widgets.entitlements`, `macos/PrivacyInfo.xcprivacy`, `macos/AppIcon.icns`
- `macos/Sources/Lumetto/`
- `packages/LumettoCore/`

## Steps
1. **Add `LumettoMac` macOS App target to `ios/Lumetto.xcodeproj`:**
   - Platform: macOS (`MACOSX_DEPLOYMENT_TARGET = 26.0`, `SDKROOT = macosx`, `SUPPORTED_PLATFORMS = macosx`).
   - `PRODUCT_BUNDLE_IDENTIFIER = app.lumetto.client` (matches iOS for Universal Purchase).
   - `DEVELOPMENT_TEAM = 7JMGXTD37C`, `CODE_SIGN_STYLE = Automatic`.
   - `CODE_SIGN_ENTITLEMENTS = ../macos/Lumetto.entitlements` (App Sandbox + CloudKit `iCloud.app.lumetto.client` + App Group `7JMGXTD37C.app.lumetto.client` + EventKit + Security-Scoped Bookmarks).
   - Include `macos/Sources/Lumetto/` sources, `macos/PrivacyInfo.xcprivacy`, `macos/AppIcon.icns`, and link `LumettoCore`.
   - Embed `LumettoWidgetsMac.appex` (`app.lumetto.client.widgets`) in **Embed Foundation Extensions** (verify `macos/Widgets.entitlements` is assigned on `LumettoWidgetsMac` target).
   - Verify `Info.plist` usage strings match `macos/build.sh` (`NSCalendarsFullAccessUsageDescription`, `NSRemindersFullAccessUsageDescription`, URL scheme `lumetto`).
2. **Add shared `LumettoMac` scheme:**
   - Reference `ios/Lumetto.storekit` for local StoreKit 2 testing in Debug.
   - Verify `LUMETTO_TESTING_PRO` is **NOT** defined in Release configuration on either iOS or macOS.
3. **Archive & TestFlight upload:**
   - Archive `Lumetto` (iOS) -> Distribute App -> App Store Connect -> Upload.
   - Archive `LumettoMac` (macOS) -> Distribute App -> App Store Connect -> Upload.
   - Confirm both builds appear under the same **Lumetto** (`app.lumetto.client`) App Store Connect record.
4. **CloudKit Production schema & verification:**
   - Run Debug once on Mac + iPhone so all `CKSyncEngine` record types exist in Development.
   - Open CloudKit Console (`icloud.developer.apple.com`) -> container `iCloud.app.lumetto.client` -> **Deploy Schema Changes -> to Production**.
   - Test end-to-end in TestFlight on iPhone + Mac: EventKit access, CloudKit preference sync, StoreKit 2 Sandbox purchase + Restore Purchases sharing Universal Pro across both devices, Widgets, and Share Extension.

## Done criteria
- Both iOS and macOS TestFlight builds upload cleanly under `app.lumetto.client`.
- Zero `LUMETTO_TESTING_PRO` flags in Release builds.
- CloudKit schema is deployed to Production and syncs live between iPhone and Mac.
