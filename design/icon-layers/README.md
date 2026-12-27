# Lumetto Icon Assets (Liquid Glass `L`)

The shipping **Lumetto** icon is the **Sculpted Frosted Glass `L` + Inner Amber Orb** artwork stored at [`design/icon-master/lumetto-master.png`](../icon-master/lumetto-master.png).

## Icon Composer SVG layers (Xcode 26)

Drop these separated `1024×1024` vector layers into **Apple Icon Composer** to build a native `.icon` bundle with live OS refraction and specular motion (front to back):

1. `03-glass-L.svg` — Thick frosted translucent crystal `L` silhouette with Fresnel rim stroke *(enable Liquid Glass refraction & subtle drop shadow)*
2. `02-amber-orb.svg` — Glowing molten honey-amber (`#E5A135`) to luminous ivory (`#FFF2D0`) orb tucked behind the inner elbow
3. `01-background.svg` — Full-bleed `#161412` walnut-espresso radial backdrop *(use for Default/Dark; let Icon Composer manage Clear/Tinted glass)*

## Regenerate production PNG / ICNS / Favicon exports

From the repo root (requires ImageMagick `magick` and `rsvg-convert`):

```bash
python3 scripts/render_icons.py
```

Outputs derived from `design/icon-master/lumetto-master.png`:
- `ios/Lumetto/Assets.xcassets/AppIcon.appiconset/icon.png` (Default, `1024×1024` opaque RGB)
- `ios/Lumetto/Assets.xcassets/AppIcon.appiconset/icon-dark.png` (Dark, `1024×1024` opaque RGB)
- `ios/Lumetto/Assets.xcassets/AppIcon.appiconset/icon-tinted.png` (Tinted frosted monochrome, `1024×1024` opaque RGB)
- `ios/Lumetto/Assets.xcassets/AppIcon.appiconset/Contents.json`
- `macos/AppIcon.icns` (Tahoe squircle with pixel-aligned specular glass rim & ambient shadow)
- `web/apple-touch-icon.png`, `web/favicon-192x192.png`, `web/favicon-32x32.png`, `web/favicon.ico`
