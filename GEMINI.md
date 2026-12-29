# Workflow Preferences

- After completing and verifying code changes in this repository, immediately commit and push them to the active branch on GitHub—do not pause to ask.
- When changes affect the iOS or macOS apps (including `LumettoCore`), automatically archive and upload updated `Lumetto` (iOS) and `LumettoMac` (macOS) builds to TestFlight once tests and builds pass, without waiting to be asked.
- When changes affect other release targets in this repository, build and release them automatically once verified.

## Versioning & Release

- Single source of truth: `VERSION` (`MAJOR.MINOR.PATCH+BUILD`), managed via `scripts/bump_version.py`.
- Pre-App-Store launch: stay on `1.0` (`1.0.0`) and run `python3 scripts/bump_version.py --build --changelog` before shipping each release (post-launch, use `--patch`, `--minor`, or `--major` as appropriate).
- Always verify `python3 scripts/bump_version.py --check`, commit and push to `main`, create and push the corresponding annotated git tag (`v1.0-b<build>` pre-launch, `vX.Y.Z` post-launch), and archive/upload iOS (`Lumetto`) and macOS (`LumettoMac`) with `manageAppVersionAndBuildNumber = false` so TestFlight build numbers match git 1-to-1.
