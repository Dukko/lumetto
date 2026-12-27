# App Store Connect & Website Screenshots

`scripts/frame_screenshots.py` builds:
1. **Website showcase assets** (`site/assets/showcase-mac.png`, `site/assets/showcase-ios.png`) — skip with `--appstore-only`
2. **Exact-spec App Store Connect slides** under `design/screenshots/appstore/` (gitignored, opaque RGB):
   - **iPhone 6.9" (`1320×2868`):** `ios-01-today.png` … `ios-05-ai-prep.png`
   - **iPhone 6.1" / 6.3" (`1206×2622`):** `ios-6.3/ios-01-today.png` … `ios-6.3/ios-05-ai-prep.png`
   - **iPhone Duo 7.6" Inner (`2007×2853`):** `ios-duo-inner/duo-inner-01-today.png` … `ios-duo-inner/duo-inner-05-ai-prep.png`
   - **iPhone Duo 5.4" Outer (`1398×2034`):** `ios-duo-outer/duo-outer-01-today.png` … `ios-duo-outer/duo-outer-05-ai-prep.png`
   - **macOS 16:10 (`2880×1800`):** `mac-01-workspace.png` … `mac-05-vault.png`
   - **iPad 13" landscape (`2752×2064`):** `ipad-01-workspace.png` … `ipad-03-vault.png`
   - **StoreKit 2 IAP Review (`1320×2868`, raw in-app `PaywallSheet`):** `iap-01-monthly.png`, `iap-02-yearly.png`, `iap-03-lifetime.png`
   - **Product Page Header & Search Results (opaque RGB, artwork strictly inside Apple Art Safe Areas):**
     - Universal 16:9 (`5244×2950`, safe area `1402×962` at `1921,660`): `header-ios-universal-5244x2950.png`, `header-mac-universal-5244x2950.png`
     - Product Page Header 21:9 (`3840×1646`, safe area `1646×661` at `1097,493`): `header-ios-3840x1646.png`, `header-mac-3840x1646.png`
     - Search Results 3:2 (`3840×2560`, safe area `2168×1030` at `836,765`): `search-ios-3840x2560.png`, `search-mac-3840x2560.png`

## Option 1 — Frame real Xcode Simulator & Mac captures (recommended before submission)

Launch Lumetto in **Screenshot Demo Mode** first (Debug builds only — keeps all real calendars, reminders, Trello, Keychain, Vault, and CloudKit data completely untouched and unlocks Pro features for all slides):

```bash
# iOS Simulator
xcrun simctl launch booted app.lumetto.client --demo

# macOS app (or add --demo to Scheme → Run → Arguments Passed On Launch in Xcode)
LUMETTO_DEMO=1 open /path/to/Debug/Lumetto.app
```

You can also toggle **Settings → Developer → Screenshot Demo Mode** inside any Debug build.

Save raw captures into `design/screenshots/raw/` (gitignored):

```bash
mkdir -p design/screenshots/raw

# iPhone Simulator (1320×2868)
xcrun simctl io booted screenshot design/screenshots/raw/ios-01.png
xcrun simctl io booted screenshot design/screenshots/raw/ios-02.png
xcrun simctl io booted screenshot design/screenshots/raw/ios-03.png
xcrun simctl io booted screenshot design/screenshots/raw/ios-04.png
xcrun simctl io booted screenshot design/screenshots/raw/ios-05.png

# macOS Lumetto window (Cmd+Shift+4 → Space → Click window)
# Save as mac-01.png … mac-05.png (and optionally ipad-01.png … ipad-03.png) in design/screenshots/raw/
```

Then run:

```bash
python3 scripts/frame_screenshots.py --appstore-only
```

Any missing raw file automatically falls back to the matching clean demo UI render.

## Option 2 — Generate clean vector demo mockups

```bash
python3 scripts/frame_screenshots.py --demo --appstore-only
python3 scripts/frame_screenshots.py --demo --duo-only       # iPhone Duo 7.6" inner & 5.4" outer PNGs only
python3 scripts/frame_screenshots.py --ios-63-only           # Export 1206×2622 iPhone 6.1"/6.3" PNGs only
python3 scripts/frame_screenshots.py --demo --iap-only       # IAP review screenshots only
python3 scripts/frame_screenshots.py --demo --headers-only   # Header & Search Results assets only
```

Uses **Google Chrome + Python Pillow** natively on macOS (or `rsvg-convert` + ImageMagick `magick` on Linux).
