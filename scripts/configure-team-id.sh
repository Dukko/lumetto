#!/bin/sh
# Configures your Apple Developer Team ID locally across Xcode project, entitlements, and Shared.swift
# before archiving/TestFlight upload. Run with `--reset` before pushing so no personal Team ID is committed.
set -eu
cd "$(dirname "$0")/.."

if [ "${1:-}" = "--reset" ]; then
  git checkout -- ios/Lumetto.xcodeproj/project.pbxproj macos/Lumetto.entitlements macos/Widgets.entitlements packages/LumettoCore/Sources/LumettoCore/Shared.swift
  echo "Reset Team ID placeholders to YOUR_TEAM_ID."
  exit 0
fi

TEAM_ID="${1:-}"
if [ -z "$TEAM_ID" ]; then
  echo "Usage: $0 <10-CHAR-APPLE-TEAM-ID> | --reset" >&2
  exit 1
fi

for f in \
  ios/Lumetto.xcodeproj/project.pbxproj \
  macos/Lumetto.entitlements \
  macos/Widgets.entitlements \
  packages/LumettoCore/Sources/LumettoCore/Shared.swift
do
  sed -i '' "s/YOUR_TEAM_ID/$TEAM_ID/g" "$f"
done

echo "Configured Apple Developer Team ID ($TEAM_ID) locally. Run '$0 --reset' before committing."
