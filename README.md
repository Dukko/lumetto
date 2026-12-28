# Lumetto

A calm, local-first productivity workspace unifying **Calendar**, **Reminders**, **Trello**, and optional **Markdown/Obsidian** meeting prep — **100% free when self-hosted** via Docker, with optional **Lumetto Pro** on the Apple App Store for macOS and iOS.

> **Built with AI assistance:** Lumetto is designed, directed, and maintained by a human developer with substantial coding assistance from AI tools. See [Development Note](#development-note) below for details.

## Self-Hosted vs. Apple Apps

| Capability | Self-Hosted (Docker / Web UI) | Apple Apps — Free | Apple Apps — Lumetto Pro |
|---|---|---|---|
| Unified draggable Calendar (`1`–`14` day view, Paper / Brass / Midnight themes) | Included | Included | Included |
| Native Apple Calendar & Reminders (EventKit on macOS / iOS; optional SkyKeep on Linux) | Included | Included | Included |
| Trello boards, cards, and checklist two-way sync | Included | Included | Included |
| Natural-language Quick Capture, RSVP, event collapsing & hiding | Included | Included | Included |
| Shared Preferences sync (`/api/v1/preferences`) & REST API (`lm_` tokens) | Included | Included | Included |
| **Smart Scheduling:** *Organize my day* & multi-hour auto-chunking | Included | — | **Pro** |
| **Busy Mirroring:** Privacy shield copying opaque *"Busy"* blocks across accounts | Included | — | **Pro** |
| **Markdown / Obsidian Vault:** Meeting matching, prep notes & note pinning | Included | — | **Pro** |
| **BYOK AI Assistant:** Agent sidebar & overnight Auto-Prep (OpenAI / Anthropic / Ollama) | Included | — | **Pro** |

> **Apple App Store v1.0** runs 100% locally via **EventKit** + **CloudKit** + **StoreKit 2** with zero server hosting required. Self-hosted Docker mode is completely optional and unlocks every feature in the Web UI & REST API for free with no license key required.

## Quickstart (Free Self-Hosted via Docker)

```bash
cp .env.example .env
docker compose pull && docker compose up -d
```

This pulls the prebuilt multi-arch image (`ghcr.io/dukko/lumetto:latest` for `linux/amd64` and `linux/arm64`). To build locally from source instead, run `docker compose up -d --build`.

Open `http://localhost:8430`.

- Configure Google Calendar OAuth (calendar + profile scopes only — **no Gmail restricted scope**) and Trello in **Settings → Connections**.
- All features — including Smart Scheduling, Busy Mirroring, Markdown/Obsidian Vault, and BYOK AI — are enabled out of the box on self-hosted deployments.

### Optional: Self-Hosted Apple Reminders & iCloud Calendar (SkyKeep)

Native macOS and iOS apps read iCloud Calendar and Reminders directly via **EventKit** and never need SkyKeep. For self-hosted Linux Web UI users who want Apple Reminders and iCloud Calendar in the browser, Lumetto ships an opt-in sidecar behind a Docker Compose profile (disabled by default) pinned to **Skykeep `v0.4.1`** (`linux/amd64` and `linux/arm64`, with full create, edit, complete, and delete for Apple Reminders plus read-only iCloud Calendar):

```bash
# 1. Start the optional SkyKeep sidecar (add ENABLE_NOVNC=1 and port 127.0.0.1:6085:6085 once for Apple 2FA login)
docker compose --profile skykeep up -d

# 2. Point Lumetto at your SkyKeep CLI or wrapper script (e.g. bin/skykeep-docker)
LUMETTO_SKYKEEP_BIN=/path/to/bin/skykeep-docker
```

Leave `LUMETTO_SKYKEEP_BIN` empty to keep SkyKeep completely disabled (default).

## Apple Monorepo Layout

- `packages/LumettoCore/` — shared Swift package (models, smart capture, settings merge, scheduling helpers)
- `macos/` — native macOS SwiftUI app
- `ios/` — native iOS SwiftUI app & Share Extension
- `widgets/` — WidgetKit & Live Activity targets
- `plans/` — self-contained implementation plans for local-first EventKit/CloudKit, StoreKit 2 Pro paywall, BYOK AI/Vault, and App Store submission

## Running Tests

```bash
pytest -v
```

## Development Note

Lumetto is an independent project developed with substantial AI coding assistance (for architecture exploration, implementation, refactoring, and tests) under human direction and review. While the codebase is actively used and tested, please inspect the code before deploying in sensitive environments, and feel free to open an issue or PR if you spot bugs, rough edges, or security concerns.

## Privacy

Lumetto has zero third-party analytics, ads, or telemetry. See [PRIVACY.md](./PRIVACY.md).

## License

See [LICENSE](./LICENSE).
