# Lumetto Commercial App Plans

Self-contained implementation plans for shipping **Lumetto v1.0** on the Mac & iOS App Store as a **local-first freemium app** (EventKit + CloudKit + StoreKit 2, with optional self-hosted server mode).

## Execution order

| Plan | Title | Effort | Depends on | Status |
|---|---|---|---|---|
| [001](001-local-first-engine-and-cloudkit.md) | Standalone EventKit + Trello REST + Security-Scoped Bookmarks + CloudKit sync | L | — | DONE |
| [002](002-storekit2-pro-paywall.md) | StoreKit 2 Universal Pro subscription, entitlements, and Paywall UI | M | 001 | DONE |
| [003](003-byok-ai-and-generic-vault.md) | BYOK AI (OpenAI/Anthropic/Ollama), Apple Foundation Models & generic Markdown vault | M | 001, 002 | DONE |
| [004](004-app-store-sandbox-and-submission.md) | Mac App Sandbox, `PrivacyInfo.xcprivacy`, metadata & App Store submission checklist | M | 001–003 | DONE |
| [005](005-universal-macos-archive.md) | Universal macOS App Store archive (`LumettoMac` target + CloudKit Prod schema) | S | 004 | READY FOR ARCHIVE |
| [006](006-micro-experiences-changelog-and-whats-new.md) | Micro-experiences, in-app Changelog viewer & What's New splash | M | — | IN PROGRESS (M1) |

## Free vs. Pro gate keys (keep aligned with `server/entitlements.py`)

- `smart_scheduling` — Organize my day & multi-hour auto-chunking
- `busy_mirroring` — Cross-calendar Busy Mirroring privacy shield
- `vault_integration` — Obsidian / Markdown vault matching, prep notes & pinning
- `ai_assistant` — BYOK AI assistant & overnight Auto-Prep
