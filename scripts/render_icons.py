#!/usr/bin/env python3
"""Render Lumetto Liquid Glass L icon sets (iOS Default/Dark/Tinted, macOS .icns, web favicons)."""

from __future__ import annotations

import argparse
import json
import struct
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MASTER_PNG = ROOT / "design" / "icon-master" / "lumetto-master.png"
IOS_ICONSET = ROOT / "ios" / "Lumetto" / "Assets.xcassets" / "AppIcon.appiconset"
MAC_ICNS = ROOT / "macos" / "AppIcon.icns"
WEB_DIR = ROOT / "web"

MAC_BEVEL_SVG = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <linearGradient id="glass-rim" x1="512" y1="100" x2="512" y2="924" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#FFF7E6" stop-opacity="0.48"/>
      <stop offset="28%" stop-color="#FFE6BA" stop-opacity="0.18"/>
      <stop offset="72%" stop-color="#FFFFFF" stop-opacity="0.06"/>
      <stop offset="100%" stop-color="#FFFFFF" stop-opacity="0.18"/>
    </linearGradient>
    <linearGradient id="glass-top-arc" x1="512" y1="100" x2="512" y2="340" gradientUnits="userSpaceOnUse">
      <stop offset="0%" stop-color="#FFF9EB" stop-opacity="0.10"/>
      <stop offset="100%" stop-color="#FFF9EB" stop-opacity="0"/>
    </linearGradient>
  </defs>
  <rect x="100" y="100" width="824" height="824" rx="185" ry="185" fill="url(#glass-top-arc)"/>
  <rect x="101.5" y="101.5" width="821" height="821" rx="183.5" ry="183.5" fill="none" stroke="url(#glass-rim)" stroke-width="3"/>
</svg>
"""


def _run(cmd: list[str]) -> None:
    subprocess.run(cmd, check=True)


def _pack_icns(size_pngs: dict[int, Path], out_path: Path) -> None:
    specs = [
        (b"ic07", 128),
        (b"ic08", 256),
        (b"ic09", 512),
        (b"ic10", 1024),
        (b"ic11", 32),
        (b"ic12", 64),
        (b"ic13", 256),
        (b"ic14", 512),
    ]
    chunks: list[bytes] = []
    toc_entries: list[bytes] = []
    for ctype, px in specs:
        payload = size_pngs[px].read_bytes()
        total_len = 8 + len(payload)
        chunks.append(struct.pack(">4sI", ctype, total_len) + payload)
        toc_entries.append(struct.pack(">4sI", ctype, total_len))
    toc_body = b"".join(toc_entries)
    toc_chunk = struct.pack(">4sI", b"TOC ", 8 + len(toc_body)) + toc_body
    body = toc_chunk + b"".join(chunks)
    out_path.write_bytes(struct.pack(">4sI", b"icns", 8 + len(body)) + body)


def render_all(mac_preview: Path | None = None) -> None:
    if not MASTER_PNG.is_file():
        raise FileNotFoundError(f"Master icon not found: {MASTER_PNG}")

    IOS_ICONSET.mkdir(parents=True, exist_ok=True)
    WEB_DIR.mkdir(parents=True, exist_ok=True)
    MAC_ICNS.parent.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="lumetto-icons-") as tmp_str:
        tmp = Path(tmp_str)

        # 1. iOS Default (opaque 8-bit RGB PNG24)
        icon_default = IOS_ICONSET / "icon.png"
        _run(
            [
                "magick",
                str(MASTER_PNG),
                "-resize",
                "1024x1024^",
                "-gravity",
                "center",
                "-extent",
                "1024x1024",
                "-background",
                "#161412",
                "-alpha",
                "remove",
                "-alpha",
                "off",
                "-strip",
                f"PNG24:{icon_default}",
            ]
        )

        # 2. iOS Dark (deeper obsidian blacks + luminous warm amber orb)
        icon_dark = IOS_ICONSET / "icon-dark.png"
        _run(
            [
                "magick",
                str(icon_default),
                "-level",
                "4%,100%,0.95",
                "-modulate",
                "102,110,100",
                "-background",
                "#080706",
                "-alpha",
                "remove",
                "-alpha",
                "off",
                "-strip",
                f"PNG24:{icon_dark}",
            ]
        )

        # 3. iOS Tinted (high-contrast frosted crystal monochrome silhouette)
        icon_tinted = IOS_ICONSET / "icon-tinted.png"
        _run(
            [
                "magick",
                str(icon_default),
                "-colorspace",
                "Gray",
                "-level",
                "6%,96%,1.08",
                "-type",
                "TrueColor",
                "-background",
                "#0E0E0E",
                "-alpha",
                "remove",
                "-alpha",
                "off",
                "-strip",
                f"PNG24:{icon_tinted}",
            ]
        )

        # 4. Update AppIcon.appiconset Contents.json (Default + Dark + Tinted)
        contents = {
            "images": [
                {"filename": "icon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"},
                {
                    "appearances": [{"appearance": "luminosity", "value": "dark"}],
                    "filename": "icon-dark.png",
                    "idiom": "universal",
                    "platform": "ios",
                    "size": "1024x1024",
                },
                {
                    "appearances": [{"appearance": "luminosity", "value": "tinted"}],
                    "filename": "icon-tinted.png",
                    "idiom": "universal",
                    "platform": "ios",
                    "size": "1024x1024",
                },
            ],
            "info": {"author": "xcode", "version": 1},
        }
        (IOS_ICONSET / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n", encoding="utf-8")

        # 5. macOS Tahoe squircle with pixel-aligned specular glass rim & ambient shadow
        bevel_svg = tmp / "bevel.svg"
        bevel = tmp / "bevel.png"
        mask = tmp / "mask.png"
        inner = tmp / "inner.png"
        rounded = tmp / "rounded.png"
        beveled = tmp / "beveled.png"
        shadow_only = tmp / "shadow_only.png"
        mac1024 = tmp / "mac1024.png"

        bevel_svg.write_text(MAC_BEVEL_SVG, encoding="utf-8")
        _run(["rsvg-convert", "-w", "1024", "-h", "1024", str(bevel_svg), "-o", str(bevel)])

        _run(
            [
                "magick",
                "-size",
                "824x824",
                "xc:none",
                "-fill",
                "white",
                "-draw",
                "roundrectangle 0,0 823,823 185,185",
                str(mask),
            ]
        )
        _run(["magick", str(icon_default), "-resize", "824x824", str(inner)])
        _run(
            [
                "magick",
                str(inner),
                str(mask),
                "-alpha",
                "off",
                "-compose",
                "CopyOpacity",
                "-composite",
                str(rounded),
            ]
        )
        _run(
            [
                "magick",
                "-size",
                "1024x1024",
                "xc:none",
                str(rounded),
                "-gravity",
                "center",
                "-composite",
                str(bevel),
                "-gravity",
                "center",
                "-composite",
                str(beveled),
            ]
        )
        _run(
            [
                "magick",
                str(rounded),
                "-background",
                "#000000",
                "-alpha",
                "extract",
                "-background",
                "#000000",
                "-alpha",
                "shape",
                "-background",
                "none",
                "-gravity",
                "center",
                "-extent",
                "1024x1024",
                "-blur",
                "0x18",
                "-channel",
                "A",
                "-evaluate",
                "multiply",
                "0.36",
                "+channel",
                "-page",
                "+0+14",
                "-background",
                "none",
                "-flatten",
                str(shadow_only),
            ]
        )
        _run(
            [
                "magick",
                "-size",
                "1024x1024",
                "xc:none",
                str(shadow_only),
                "-gravity",
                "center",
                "-composite",
                str(beveled),
                "-gravity",
                "center",
                "-composite",
                "-colorspace",
                "sRGB",
                "-strip",
                f"PNG32:{mac1024}",
            ]
        )

        if mac_preview is not None:
            mac_preview.write_bytes(mac1024.read_bytes())

        size_pngs: dict[int, Path] = {}
        for px in (32, 64, 128, 256, 512, 1024):
            out = tmp / f"mac_{px}.png"
            _run(["magick", str(mac1024), "-resize", f"{px}x{px}", "-strip", f"PNG32:{out}"])
            size_pngs[px] = out
        _pack_icns(size_pngs, MAC_ICNS)

        # 6. Web favicons & Apple Touch Icon
        _run(["magick", str(icon_default), "-resize", "180x180", "-alpha", "remove", "-alpha", "off", "-strip", f"PNG24:{WEB_DIR / 'apple-touch-icon.png'}"])
        _run(["magick", str(icon_default), "-resize", "192x192", "-alpha", "remove", "-alpha", "off", "-strip", f"PNG24:{WEB_DIR / 'favicon-192x192.png'}"])
        _run(["magick", str(icon_default), "-resize", "32x32", "-strip", f"PNG24:{WEB_DIR / 'favicon-32x32.png'}"])
        _run(["magick", str(icon_default), "-define", "icon:auto-resize=32,16", str(WEB_DIR / "favicon.ico")])


def main() -> int:
    parser = argparse.ArgumentParser(description="Render Lumetto Liquid Glass L icon sets.")
    parser.add_argument("--mac-preview", type=Path, default=None, help="Optional path to save macOS 1024px preview PNG.")
    args = parser.parse_args()
    render_all(mac_preview=args.mac_preview)
    print("RENDERED_OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
