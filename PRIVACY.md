# Privacy Policy — Lumetto

**Last updated:** 2026-12-26

Lumetto is built to keep your schedule, tasks, and notes on your own devices.

## Data We Collect

- **None.** Lumetto does not operate tracking servers, collect analytics, sell personal data, or run advertising SDKs.

## How Your Data Is Processed

- **Calendars & Reminders (Apple Apps):** Accessed locally through Apple EventKit with your explicit permission. Event titles, locations, and reminders stay on-device unless you enable optional integrations below.
- **Cross-Device Preferences (CloudKit):** In the App Store edition, display settings, custom colors, icons, hidden-event flags, and time-block links sync via your private Apple iCloud (CloudKit) database. The developer cannot read this data.
- **Trello (Optional):** When you connect Trello, your API credentials are stored locally in the Apple Keychain (or `.data/config.json` with `0600` permissions in self-hosted mode) and sent only to `api.trello.com`.
- **Google Calendar (Optional Self-Hosted):** Uses only `calendar` and `userinfo.profile` scopes (no Gmail scope). OAuth tokens are stored exclusively inside your self-hosted `.data/` directory (`0600`).
- **Markdown / Obsidian Vault (Optional Pro):** Accessed strictly within folders you explicitly select (Security-Scoped Bookmarks on Apple platforms or `LUMETTO_VAULT_PATH` when self-hosted). Lumetto creates meeting prep notes non-destructively (`O_CREAT | O_EXCL`) and never overwrites existing notes.
- **BYOK AI Assistant (Optional Pro):** Only when you configure your own API key (OpenAI, Anthropic, or local Ollama), relevant calendar/task/note excerpts for your prompt are sent directly from your device/server to the provider you chose.

## Deleting Your Data

- Disconnect integrations inside **Settings → Connections** to remove stored tokens immediately.
- Uninstalling the app removes local data; iCloud data can be managed in **System Settings → Apple Account → iCloud**.

## Contact

Questions or privacy requests: **support@lumetto.dev**
