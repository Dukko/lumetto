# Workflow Preferences

- After completing and verifying code changes in this repository, immediately commit and push them to the active branch on GitHub—do not pause to ask.
- When changes affect the iOS or macOS apps (including `LumettoCore`), automatically archive and upload updated `Lumetto` (iOS) and `LumettoMac` (macOS) builds to TestFlight once tests and builds pass, without waiting to be asked.
- When changes affect other release targets in this repository, build and release them automatically once verified.

## Versioning & Release

- Single source of truth: `VERSION` (`MAJOR.MINOR.PATCH+BUILD`), managed via `scripts/bump_version.py`.
- Post-App-Store launch: use Semantic Versioning via `python3 scripts/bump_version.py --patch --changelog` (bugfixes), `--minor --changelog` (new features), or `--major --changelog` before shipping each release (use `--build` only for follow-up TestFlight builds on the same unreleased version).
- Always verify `python3 scripts/bump_version.py --check`, commit and push to `main`, create and push the corresponding annotated git tag (`vX.Y.Z`, or `vX.Y-b<build>` for follow-up TestFlight builds), and archive/upload iOS (`Lumetto`) and macOS (`LumettoMac`) with `manageAppVersionAndBuildNumber = false` so TestFlight build numbers match git 1-to-1.
