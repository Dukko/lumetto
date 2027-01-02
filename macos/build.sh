#!/bin/sh
# Builds Lumetto.app next to this script. Needs Xcode or the Command Line Tools.
# Optionally pass LUMETTO_TEAM_ID=<10-char Apple Team ID> to substitute YOUR_TEAM_ID in entitlements at sign time.
set -e
cd "$(dirname "$0")"
# Build with the newest SDK for the current macOS look. The app avoids @State because Command Line Tools
# lack the SwiftUI macro plugin; if a macro is still missing, fall back to the 26.5 SDK.
SWIFT_FLAGS=""
if [ "${LUMETTO_TESTING_PRO:-0}" = "1" ]; then
  SWIFT_FLAGS="-Xswiftc -DLUMETTO_TESTING_PRO"
fi
if ! swift build -c release $SWIFT_FLAGS; then
  OLD=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
  [ -d "$OLD" ] || exit 1
  echo "Retrying with the 26.5 SDK"
  export SDKROOT="$OLD"
  swift build -c release $SWIFT_FLAGS
fi
APP=Lumetto.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp AppIcon.icns "$APP/Contents/Resources/"
cp PrivacyInfo.xcprivacy "$APP/Contents/Resources/"
cp "$(swift build -c release --show-bin-path)/Lumetto" "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>Lumetto</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>app.lumetto.client</string>
  <key>CFBundleName</key><string>Lumetto</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.1.1</string>
  <key>CFBundleVersion</key><string>32</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>ITSAppUsesNonExemptEncryption</key><false/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>app.lumetto.client</string>
    <key>CFBundleURLSchemes</key><array><string>lumetto</string></array>
  </dict></array>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>iCalendar Event</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>com.apple.ical.ics</string></array>
  </dict></array>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Lumetto displays and edits your calendars directly on this Mac.</string>
  <key>NSRemindersFullAccessUsageDescription</key><string>Lumetto reads and edits your Apple Reminders directly on this Mac.</string>
</dict></plist>
PLIST
# macOS remembers permissions such as Reminders access by signature. Signed ad hoc, every build looks
# like a new app and asks again, so use the Apple Development certificate Xcode made, if there is one.
CERT_LINE=$(security find-identity -v -p codesigning | awk '/Apple Development/ { print; exit }')
CERT=$(printf '%s\n' "$CERT_LINE" | awk '{ print $2 }')
TEAM_ID="${LUMETTO_TEAM_ID:-$(printf '%s\n' "$CERT_LINE" | sed -n 's/.*(\([A-Z0-9]\{10\}\)).*/\1/p')}"

ENT_DIR=$(mktemp -d)
trap 'rm -rf "$ENT_DIR"' EXIT
if [ -n "$TEAM_ID" ]; then
  sed "s/YOUR_TEAM_ID/$TEAM_ID/g" Lumetto.entitlements > "$ENT_DIR/Lumetto.entitlements"
  sed "s/YOUR_TEAM_ID/$TEAM_ID/g" Widgets.entitlements > "$ENT_DIR/Widgets.entitlements"
else
  cp Lumetto.entitlements "$ENT_DIR/Lumetto.entitlements"
  cp Widgets.entitlements "$ENT_DIR/Widgets.entitlements"
fi

# The widgets. SwiftPM doesn't write the App Intents metadata they need, so Xcode builds them.
APPEX=
XCODE=/Applications/Xcode.app/Contents/Developer
if [ -n "$CERT" ] && [ -d "$XCODE" ]; then
  OUT="$PWD/.build/widgets"
  DEVELOPER_DIR=$XCODE xcodebuild -quiet -project ../ios/Lumetto.xcodeproj -target LumettoWidgetsMac \
    -configuration Release SYMROOT="$OUT/sym" OBJROOT="$OUT/obj" CODE_SIGNING_ALLOWED=NO build
  mkdir -p "$APP/Contents/PlugIns"
  ditto "$OUT/sym/Release/LumettoWidgetsMac.appex" "$APP/Contents/PlugIns/LumettoWidgetsMac.appex"
  APPEX="$APP/Contents/PlugIns/LumettoWidgetsMac.appex"
else
  echo "Skipping the widgets: they need Xcode and an Apple Development certificate."
fi

if [ -n "$APPEX" ]; then
  codesign --force --sign "$CERT" --entitlements "$ENT_DIR/Widgets.entitlements" "$APPEX"
  codesign --force --sign "$CERT" --entitlements "$ENT_DIR/Lumetto.entitlements" "$APP"
elif [ -z "$CERT" ] || ! codesign --force --sign "$CERT" --entitlements "$ENT_DIR/Lumetto.entitlements" "$APP"; then
  echo "No usable Apple Development certificate: signing ad hoc, so macOS will ask for permissions again."
  codesign --force --sign - "$APP"
fi
echo "Built $(pwd)/$APP"
