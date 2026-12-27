# Plan 002: StoreKit 2 Pro Paywall & Entitlements

## Goal
Gate the 4 **Lumetto Pro** pillars cleanly using **StoreKit 2** on macOS & iOS while keeping the core Calendar + Reminders + Trello + Quick Capture + Self-Hosted mode free forever.

## Products (App Store Connect — Universal Purchase)
- `app.lumetto.pro.monthly` — \$4.99/mo (14-day free trial)
- `app.lumetto.pro.yearly` — \$29.99/yr (14-day free trial, highlighted default)
- `app.lumetto.pro.lifetime` — \$44.99 one-time non-consumable

## Gate keys (match `server/entitlements.py`)
- `smart_scheduling`
- `busy_mirroring`
- `vault_integration`
- `ai_assistant`

## Steps
1. Add `EntitlementStore` (`@MainActor ObservableObject` / `@Observable`) in `LumettoCore` / app target:
   - Load products via `Product.products(for:)`.
   - Observe `Transaction.updates` and check `Transaction.currentEntitlements` on launch.
   - If connected to a Self-Hosted server, OR-combine StoreKit 2 Pro status with `GET /api/v1/entitlements` (so a self-hosted `LMPRO` license key also unlocks Pro on native clients).
2. Add subtle `PRO` pill badges on locked entry points (**Organize my day**, **Busy Mirroring**, **Vault**, **AI Assistant**).
3. Build a calm, Paper/Brass-themed **Paywall Sheet**:
   - Lists the 4 Pro pillars cleanly (no dark patterns, clear "Free core stays free forever" note).
   - Monthly / Yearly / Lifetime selector, **Start 14-day free trial**, **Restore Purchases**, **Privacy Policy**, and **Terms of Use** links.
4. Add a `.storekit` local configuration file for Xcode testing without App Store Connect sandbox latency.

## Done criteria
- Every Pro endpoint and native Pro sheet verifies `entitlements.has(.feature)`.
- Purchasing, expiring, revoking, and restoring work cleanly via Xcode StoreKit testing.
