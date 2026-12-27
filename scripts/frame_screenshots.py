#!/usr/bin/env python3
"""Build Lumetto website showcase images and framed App Store Connect screenshots.

Usage:
  python3 scripts/frame_screenshots.py                 # Uses design/screenshots/raw/*.png when present, else demo UI
  python3 scripts/frame_screenshots.py --demo          # Renders clean vector demo UI mockups for every slot
  python3 scripts/frame_screenshots.py --demo --appstore-only  # Only writes design/screenshots/appstore/*.png
  python3 scripts/frame_screenshots.py --demo --iap-only       # Only writes IAP review screenshots (iap-*.png)
  python3 scripts/frame_screenshots.py --demo --headers-only   # Only writes Header & Search Results assets
  python3 scripts/frame_screenshots.py --demo --duo-only       # Only writes iPhone Duo inner/outer screenshots
  python3 scripts/frame_screenshots.py --ios-63-only           # Resizes existing iPhone 6.9" PNGs to 1206x2622

Outputs:
  - site/assets/showcase-mac.png              (1920x1200 RGBA — floating Brass macOS window for lumetto.dev)
  - site/assets/showcase-ios.png              (900x1840 RGBA  — floating Paper iPhone frame for lumetto.dev)
  - design/screenshots/appstore/ios-*.png     (1320x2868 RGB  — App Store Connect 6.9" spec, opaque)
  - design/screenshots/appstore/ios-6.3/ios-*.png (1206x2622 RGB — App Store Connect 6.1"/6.3" spec, opaque)
  - design/screenshots/appstore/ios-duo-inner/duo-inner-*.png (2007x2853 RGB — iPhone Duo 7.6" inner display)
  - design/screenshots/appstore/ios-duo-outer/duo-outer-*.png (1398x2034 RGB — iPhone Duo 5.4" outer display)
  - design/screenshots/appstore/mac-*.png     (2880x1800 RGB  — Mac App Store 16:10 spec, opaque)
  - design/screenshots/appstore/ipad-*.png    (2752x2064 RGB  — App Store Connect 13" iPad spec, opaque)
  - design/screenshots/appstore/iap-*.png     (1320x2868 RGB  — StoreKit 2 IAP review screenshots, opaque)
  - design/screenshots/appstore/header-*.png  (5244x2950 / 3840x1646 RGB — Product Page Header & Universal assets)
  - design/screenshots/appstore/search-*.png  (3840x2560 RGB — App Store Search Results assets)

Backends:
  - SVG -> PNG: uses `rsvg-convert` if installed, else headless Google Chrome.
  - Compositing: uses Python Pillow when available (strict opaque RGB output), else ImageMagick (`magick`).
"""

from __future__ import annotations

import argparse
import base64
import html
import shutil
import subprocess
import tempfile
import textwrap
from pathlib import Path

try:
    from PIL import Image, ImageDraw, ImageFilter, ImageOps
except ImportError:  # pragma: no cover
    Image = None  # type: ignore[assignment]

ROOT = Path(__file__).resolve().parent.parent
RAW_DIR = ROOT / "design" / "screenshots" / "raw"
OUT_APPSTORE = ROOT / "design" / "screenshots" / "appstore"
OUT_IOS_63 = OUT_APPSTORE / "ios-6.3"
OUT_IOS_DUO_INNER = OUT_APPSTORE / "ios-duo-inner"
OUT_IOS_DUO_OUTER = OUT_APPSTORE / "ios-duo-outer"
SITE_ASSETS = ROOT / "site" / "assets"
ICON_PATH = ROOT / "design" / "icon-master" / "lumetto-master.png"

FONT = "'Helvetica Neue', Helvetica, Arial, sans-serif"
MONO = "Menlo, Monaco, ui-monospace, monospace"

CHROME_CANDIDATES = [
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "google-chrome",
    "chromium",
    "chromium-browser",
]

IOS_SLIDES = [
    ("ios-01-today", "ios-01.png", "dark", "Your day on one timeline", "Calendars, Apple Reminders, and Trello in a single 3-day view."),
    ("ios-02-paper", "ios-02.png", "light", "Paper, Brass, and Midnight", "Daylight and dark themes with custom calendar colors and private iCloud sync."),
    ("ios-03-tasks", "ios-03.png", "dark", "Drag tasks onto open hours", "Turn reminders and Trello cards into time-blocks in one move."),
    ("ios-04-privacy", "ios-04.png", "light", "Busy Mirroring & Smart Slots", "Copy plain \u201cBusy\u201d blocks across calendars without sharing personal titles."),
    ("ios-05-ai-prep", "ios-05.png", "dark", "Vault notes & BYOK AI prep", "Match local Markdown notes to meetings and draft prep sheets with your own AI key."),
]

MAC_SLIDES = [
    ("mac-01-workspace", "mac-01.png", "dark", "workspace", "Calendar, tasks, and notes on one desk", "Native EventKit calendars, Apple Reminders, and Trello synced via private iCloud."),
    ("mac-02-paper", "mac-02.png", "light", "workspace", "Built for bright mornings and late nights", "Switch between Paper, Brass, and Midnight themes across Mac and iPhone."),
    ("mac-03-organize", "mac-03.png", "dark", "organize", "Schedule real work between meetings", "Organize my day splits long tasks into open slots you approve before booking."),
    ("mac-04-mirror", "mac-04.png", "light", "mirror", "Hold work time without sharing personal details", "Mirror personal appointments to Work as plain \u201cBusy\u201d blocks, limited to work hours."),
    ("mac-05-vault", "mac-05.png", "dark", "vault", "Your Markdown vault, with your own AI key", "Pin Obsidian or local notes to meetings and draft prep sheets without overwriting files."),
]

IPAD_SLIDES = [
    ("ipad-01-workspace", "ipad-01.png", "dark", "workspace", "Calendar, tasks, and notes on one desk", "Native EventKit calendars, Apple Reminders, and Trello synced via private iCloud."),
    ("ipad-02-paper", "ipad-02.png", "light", "workspace", "Paper, Brass, and Midnight", "Daylight and dark reading themes with custom calendar colors."),
    ("ipad-03-vault", "ipad-03.png", "dark", "vault", "Your Markdown vault, with your own AI key", "Match local notes to meetings and draft prep sheets without overwriting files."),
]

DUO_INNER_SLIDES = [
    ("duo-inner-01-today", "dark", "today_split", "Unfold your full desk", "Timeline and tasks side by side across the 7.6-inch inner display."),
    ("duo-inner-02-week", "light", "week7", "A full 7-day week in your pocket", "Unfold for all seven days in Paper, Brass, or Midnight themes."),
    ("duo-inner-03-vault", "dark", "vault_split", "Browse notes beside your meeting prep", "Two-column Obsidian and Markdown vault with one-tap action items."),
    ("duo-inner-04-privacy", "light", "mirror_split", "Busy Mirroring & Smart Slots", "Copy private Busy blocks across calendars and fill open hours."),
    ("duo-inner-05-ai-prep", "dark", "ai_split", "BYOK AI prep without leaving your day", "Draft meeting briefs with your own key while viewing your schedule."),
]

DUO_OUTER_SLIDES = [
    ("duo-outer-01-today", "dark", 0, "Your day at a glance", "Quick timeline on the 5.4-inch cover screen. Unfold for your full desk."),
    ("duo-outer-02-paper", "light", 1, "Paper, Brass, and Midnight", "Adaptive themes with custom calendar colors and private iCloud sync."),
    ("duo-outer-03-tasks", "dark", 2, "Check off Reminders & Trello", "Triage tasks one-handed on the cover display, then unfold to plan."),
    ("duo-outer-04-privacy", "light", 3, "Busy Mirroring & Smart Slots", "Hold work hours without sharing personal event titles or locations."),
    ("duo-outer-05-ai-prep", "dark", 4, "Vault notes & BYOK AI prep", "Match local Markdown notes to meetings and draft prep sheets anywhere."),
]

IAP_SLIDES = [
    ("iap-01-monthly", "monthly"),
    ("iap-02-yearly", "yearly"),
    ("iap-03-lifetime", "lifetime"),
]

# (filename, platform, width, height, (safe_x, safe_y, safe_w, safe_h))
HEADER_SPECS = [
    ("header-ios-universal-5244x2950", "ios", 5244, 2950, (1921, 660, 1402, 962)),
    ("header-ios-3840x1646", "ios", 3840, 1646, (1097, 493, 1646, 661)),
    ("search-ios-3840x2560", "ios", 3840, 2560, (836, 765, 2168, 1030)),
    ("header-mac-universal-5244x2950", "mac", 5244, 2950, (1921, 660, 1402, 962)),
    ("header-mac-3840x1646", "mac", 3840, 1646, (1097, 493, 1646, 661)),
    ("search-mac-3840x2560", "mac", 3840, 2560, (836, 765, 2168, 1030)),
]


def _run(cmd: list[str]) -> None:
    subprocess.run(cmd, check=True)


def _find_chrome() -> str | None:
    for cand in CHROME_CANDIDATES:
        if cand.startswith("/"):
            if Path(cand).is_file():
                return cand
        else:
            found = shutil.which(cand)
            if found:
                return found
    return None


def _render_svg_png(svg_text: str, out_png: Path, width: int, height: int, tmp: Path, name: str, scale: int | None = None) -> None:
    rsvg = shutil.which("rsvg-convert")
    if rsvg:
        svg_path = tmp / f"{name}.svg"
        svg_path.write_text(svg_text, encoding="utf-8")
        _run([rsvg, "-w", str(width), "-h", str(height), str(svg_path), "-o", str(out_png)])
        return

    chrome = _find_chrome()
    if not chrome:
        raise RuntimeError("Need either `rsvg-convert` or Google Chrome installed to render SVGs.")

    if scale is None:
        scale = 2 if (width > 2880 and width % 2 == 0 and height % 2 == 0) else 1
    vw, vh = width // scale, height // scale

    html_doc = f"""<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>
  html, body {{
    margin: 0;
    padding: 0;
    width: {vw}px;
    height: {vh}px;
    overflow: hidden;
    background: transparent;
  }}
  svg {{
    display: block;
    width: {vw}px;
    height: {vh}px;
  }}
</style>
</head>
<body>{svg_text}</body>
</html>"""
    html_path = tmp / f"{name}.html"
    html_path.write_text(html_doc, encoding="utf-8")
    profile_dir = tmp / "chrome-profile"
    profile_dir.mkdir(parents=True, exist_ok=True)
    _run([
        chrome,
        "--headless=new",
        "--disable-gpu",
        "--hide-scrollbars",
        f"--force-device-scale-factor={scale}",
        "--default-background-color=00000000",
        f"--window-size={vw},{vh}",
        "--virtual-time-budget=1000",
        f"--user-data-dir={profile_dir}",
        f"--screenshot={out_png}",
        html_path.as_uri(),
    ])
    if Image is not None and out_png.is_file():
        with Image.open(out_png) as im:
            if im.size != (width, height):
                im = ImageOps.fit(im.convert("RGBA"), (width, height), method=Image.Resampling.LANCZOS)
                im.save(out_png, "PNG")


def _icon_data_uri() -> str:
    if ICON_PATH.is_file():
        b64 = base64.b64encode(ICON_PATH.read_bytes()).decode("ascii")
        return f"data:image/png;base64,{b64}"
    return ""


def _svg_text_lines(text: str, cx: int, y: int, font_size: int, fill: str, max_chars: int, line_height: int) -> tuple[str, int]:
    lines = textwrap.wrap(text, width=max_chars) or [text]
    els = []
    for i, line in enumerate(lines):
        els.append(
            f'<text x="{cx}" y="{y + i * line_height}" text-anchor="middle" '
            f'font-family="{FONT}" font-size="{font_size}" fill="{fill}">{html.escape(line)}</text>'
        )
    return "\n  ".join(els), len(lines)


def _rounded_mask(width: int, height: int, radius: int, scale: int = 4) -> "Image.Image":
    big = Image.new("L", (width * scale, height * scale), 0)
    draw = ImageDraw.Draw(big)
    draw.rounded_rectangle(
        [0, 0, width * scale - 1, height * scale - 1],
        radius=radius * scale,
        fill=255,
    )
    return big.resize((width, height), Image.Resampling.LANCZOS)


def _paste_with_shadow(
    canvas: "Image.Image",
    fg_rgba: "Image.Image",
    x: int,
    y: int,
    blur: int = 30,
    offset_y: int = 24,
    opacity: float = 0.46,
) -> None:
    alpha = fg_rgba.getchannel("A")
    shadow_alpha = alpha.point(lambda p: int(p * opacity))
    pad = blur * 3
    sh = Image.new("RGBA", (fg_rgba.width + pad * 2, fg_rgba.height + pad * 2), (0, 0, 0, 0))
    sh.putalpha(
        Image.new("L", sh.size, 0)
    )
    mask_canvas = Image.new("L", sh.size, 0)
    mask_canvas.paste(shadow_alpha, (pad, pad))
    mask_canvas = mask_canvas.filter(ImageFilter.GaussianBlur(blur))
    sh_fill = Image.new("RGBA", sh.size, (0, 0, 0, 255))
    sh_fill.putalpha(mask_canvas)
    canvas.alpha_composite(sh_fill, (x - pad, y - pad + offset_y))
    canvas.alpha_composite(fg_rgba, (x, y))


def _mac_window_svg(theme: str = "dark", variant: str = "workspace", show_traffic_lights: bool = True) -> str:
    """Crisp 1600x1000 vector render of Lumetto's 3-pane macOS workspace."""
    is_dark = theme == "dark"
    if is_dark:
        bg = "#171614"
        rail = "#1d1b18"
        topbar = "#1a1815"
        card = "#211f1c"
        card_alt = "#282520"
        border = "#302c26"
        border_hi = "#463f35"
        text = "#ede8df"
        sub = "#c2b9ab"
        muted = "#9a9082"
        accent = "#d49a3a"
        accent_ink = "#171614"
        work_bg = "#352121"
        work_bd = "#c76565"
        work_tx = "#f2c2c2"
        pers_bg = "#1f2e25"
        pers_bd = "#6ba07d"
        pers_tx = "#b4dfc2"
        rem_bg = "#1c2836"
        rem_bd = "#6f9fcf"
        rem_tx = "#b5d2f0"
        tr_bg = "#302617"
        tr_bd = "#d49a3a"
        tr_tx = "#f3d79e"
        grid_line = "#27231e"
        today_bg = "#201c16"
        pill_bg = "#2b261e"
        hatch_col = "rgba(212,154,58,0.12)"
    else:
        bg = "#f6f3ee"
        rail = "#efeae1"
        topbar = "#f3efe8"
        card = "#fffdf9"
        card_alt = "#f0ebe2"
        border = "#ddd5c7"
        border_hi = "#c7bca9"
        text = "#1c1915"
        sub = "#4e473e"
        muted = "#70685c"
        accent = "#1e6f68"
        accent_ink = "#faf8f4"
        work_bg = "#f9e7e7"
        work_bd = "#c76565"
        work_tx = "#7a2c2c"
        pers_bg = "#e4f2e8"
        pers_bd = "#4f8d65"
        pers_tx = "#225736"
        rem_bg = "#e5eef7"
        rem_bd = "#5084b8"
        rem_tx = "#214b76"
        tr_bg = "#f7eee0"
        tr_bd = "#b88124"
        tr_tx = "#6e4b0e"
        grid_line = "#e4ddd0"
        today_bg = "#f2ede3"
        pill_bg = "#e6dfd3"
        hatch_col = "rgba(30,111,104,0.10)"

    icon_uri = _icon_data_uri()
    icon_el = (
        f'<image href="{icon_uri}" x="14" y="13" width="26" height="26" clip-path="url(#brandClip)"/>'
        if icon_uri
        else f'<rect x="14" y="13" width="26" height="26" rx="6" fill="{accent}"/><text x="27" y="31" text-anchor="middle" font-family="{FONT}" font-size="14" font-weight="700" fill="{accent_ink}">L</text>'
    )

    mini_rows = [
        ("21", False), ("22", False), ("23", False), ("24", False), ("25", False), ("26", True), ("27", False),
        ("28", False), ("29", False), ("30", False), ("31", False), ("1", False), ("2", False), ("3", False),
        ("4", False), ("5", False), ("6", False), ("7", False), ("8", False), ("9", False), ("10", False),
    ]
    mini_svg = []
    for idx, lbl in enumerate(["S", "M", "T", "W", "T", "F", "S"]):
        mini_svg.append(f'<text x="{82 + idx * 26}" y="138" text-anchor="middle" font-family="{FONT}" font-size="10" font-weight="600" fill="{muted}">{lbl}</text>')
    for idx, (d, active) in enumerate(mini_rows):
        row = idx // 7
        col = idx % 7
        cx = 82 + col * 26
        cy = 160 + row * 22
        if active:
            mini_svg.append(f'<circle cx="{cx}" cy="{cy - 3.5}" r="9.5" fill="{accent}"/>')
            mini_svg.append(f'<text x="{cx}" y="{cy}" text-anchor="middle" font-family="{FONT}" font-size="10.5" font-weight="700" fill="{accent_ink}">{d}</text>')
        else:
            col_fill = text if idx < 11 else muted
            mini_svg.append(f'<text x="{cx}" y="{cy}" text-anchor="middle" font-family="{FONT}" font-size="10.5" fill="{col_fill}">{d}</text>')

    col_x = 336
    col_w = 183
    grid_top = 136
    hour_h = 74
    days = [
        ("MON", "26", True),
        ("TUE", "27", False),
        ("WED", "28", False),
        ("THU", "29", False),
        ("FRI", "30", False),
    ]
    cal_svg = [f'<rect x="{col_x}" y="96" width="{col_w}" height="904" fill="{today_bg}"/>']
    for i, (dow, num, is_today) in enumerate(days):
        dx = col_x + i * col_w
        if i > 0:
            cal_svg.append(f'<line x1="{dx}" y1="96" x2="{dx}" y2="1000" stroke="{border}" stroke-width="1"/>')
        cal_svg.append(f'<text x="{dx + 14}" y="119" font-family="{FONT}" font-size="11" font-weight="600" letter-spacing="0.6" fill="{accent if is_today else muted}">{dow}</text>')
        if is_today:
            cal_svg.append(f'<rect x="{dx + col_w - 40}" y="102" width="28" height="24" rx="12" fill="{accent}"/>')
            cal_svg.append(f'<text x="{dx + col_w - 26}" y="119" text-anchor="middle" font-family="{FONT}" font-size="12.5" font-weight="700" fill="{accent_ink}">{num}</text>')
        else:
            cal_svg.append(f'<text x="{dx + col_w - 24}" y="119" text-anchor="middle" font-family="{FONT}" font-size="13" font-weight="600" fill="{sub}">{num}</text>')

    hours = ["8 AM", "9 AM", "10 AM", "11 AM", "12 PM", "1 PM", "2 PM", "3 PM", "4 PM", "5 PM", "6 PM"]
    for h_idx, h_lbl in enumerate(hours):
        yy = grid_top + 48 + h_idx * hour_h
        cal_svg.append(f'<line x1="336" y1="{yy}" x2="1250" y2="{yy}" stroke="{grid_line}" stroke-width="1"/>')
        cal_svg.append(f'<text x="326" y="{yy + 4}" text-anchor="end" font-family="{MONO}" font-size="10.5" fill="{muted}">{h_lbl}</text>')

    cal_svg.append(f'<line x1="274" y1="{grid_top}" x2="1250" y2="{grid_top}" stroke="{border}" stroke-width="1"/>')
    cal_svg.append(f'<line x1="274" y1="{grid_top + 48}" x2="1250" y2="{grid_top + 48}" stroke="{border}" stroke-width="1"/>')
    cal_svg.append(f'<text x="326" y="{grid_top + 28}" text-anchor="end" font-family="{FONT}" font-size="10.5" fill="{muted}">All day</text>')
    cal_svg.append(f'<rect x="{col_x + 8}" y="{grid_top + 10}" width="{col_w * 2 - 16}" height="28" rx="7" fill="{pers_bg}" stroke="{pers_bd}" stroke-width="1"/>')
    cal_svg.append(f'<text x="{col_x + 20}" y="{grid_top + 28}" font-family="{FONT}" font-size="12" font-weight="600" fill="{pers_tx}">Product Design Sprint</text>')
    cal_svg.append(f'<rect x="{col_x + col_w * 3 + 8}" y="{grid_top + 10}" width="{col_w - 16}" height="28" rx="7" fill="{tr_bg}" stroke="{tr_bd}" stroke-width="1"/>')
    cal_svg.append(f'<text x="{col_x + col_w * 3 + 20}" y="{grid_top + 28}" font-family="{FONT}" font-size="12" font-weight="600" fill="{tr_tx}">Busy (mirrored)</text>')

    def ev_box(day_i: int, start_h: float, dur_h: float, title: str, time_str: str, fill: str, stroke: str, ink: str, tag: str = "", dashed: bool = False, sub_col: tuple[int, int] = (0, 1)) -> str:
        sub_idx, sub_count = sub_col
        full_w = col_w - 16
        gap = 4 if sub_count > 1 else 0
        w = (full_w - gap * (sub_count - 1)) / sub_count
        x = col_x + day_i * col_w + 8 + sub_idx * (w + gap)
        y = grid_top + 48 + (start_h - 8.0) * hour_h + 2
        h = max(46.0, dur_h * hour_h - 4)
        dash_attr = ' stroke-dasharray="6 4"' if dashed else ""
        s = (
            f'<rect x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h:.1f}" rx="8" fill="{fill}" stroke="{stroke}" stroke-opacity="0.82" stroke-width="1.2"{dash_attr}/>'
            f'<text x="{x + 10:.1f}" y="{y + 21:.1f}" font-family="{FONT}" font-size="{11.5 if sub_count > 1 else 12.5}" font-weight="600" fill="{ink}">{html.escape(title)}</text>'
            f'<text x="{x + 10:.1f}" y="{y + 38:.1f}" font-family="{MONO}" font-size="{9.5 if sub_count > 1 else 10.5}" fill="{ink}" opacity="0.82">{html.escape(time_str)}</text>'
        )
        if tag and h >= 72 and sub_count == 1:
            tw = max(56.0, len(tag) * 6.4 + 16)
            s += (
                f'<rect x="{x + 10:.1f}" y="{y + h - 24:.1f}" width="{tw:.1f}" height="16" rx="8" fill="{stroke}" fill-opacity="0.22"/>'
                f'<text x="{x + 18:.1f}" y="{y + h - 12.5:.1f}" font-family="{FONT}" font-size="9.5" font-weight="600" fill="{ink}">{html.escape(tag)}</text>'
            )
        return s

    organize_highlight = variant == "organize"
    mirror_highlight = variant == "mirror"
    events = [
        ev_box(0, 9.0, 1.0, "Design critique", "9:00 \u2013 10:00 AM", work_bg, work_bd, work_tx, "Prep note"),
        ev_box(0, 10.5, 1.5, "Write Q2 spec", "10:30 \u2013 12:00 PM", tr_bg, accent if organize_highlight else tr_bd, tr_tx, "Proposed" if organize_highlight else "Trello block", dashed=organize_highlight),
        ev_box(0, 12.5, 1.0, "Lunch with Marco", "12:30 \u2013 1:30 PM", pers_bg, pers_bd, pers_tx),
        ev_box(0, 14.5, 1.5, "Edit release notes", "2:30 \u2013 4:00 PM", rem_bg, accent if organize_highlight else rem_bd, rem_tx, "Proposed" if organize_highlight else "Auto-chunk", dashed=organize_highlight),
        ev_box(1, 9.5, 1.0, "Weekly planning", "9:30 \u2013 10:30 AM", work_bg, work_bd, work_tx),
        ev_box(1, 11.5, 1.25, "Client onboarding", "11:30 \u2013 12:45 PM", work_bg, work_bd, work_tx, "Zoom"),
        ev_box(1, 15.0, 1.0, "Dentist" if mirror_highlight else "Dentist appointment", "3:00 PM" if mirror_highlight else "3:00 \u2013 4:00 PM", pers_bg, pers_bd, pers_tx, sub_col=(0, 2) if mirror_highlight else (0, 1)),
        ev_box(2, 8.75, 1.5, "Deep writing", "8:45 \u2013 10:15 AM", tr_bg, tr_bd, tr_tx, "Trello block"),
        ev_box(2, 11.0, 1.0, "Team standup", "11:00 \u2013 12:00 PM", work_bg, work_bd, work_tx),
        ev_box(2, 13.5, 1.25, "Busy", "1:30 \u2013 2:45 PM", "url(#mirrorHatch)" if mirror_highlight else card_alt, accent if mirror_highlight else border_hi, text if mirror_highlight else muted, "No title" if mirror_highlight else ""),
        ev_box(2, 16.0, 1.0, "Gym session", "4:00 \u2013 5:00 PM", pers_bg, pers_bd, pers_tx),
        ev_box(3, 9.0, 1.0, "Design review", "9:00 \u2013 10:00 AM", work_bg, work_bd, work_tx, "Pinned note" if variant == "vault" else "Prep note"),
        ev_box(3, 10.75, 1.25, "Ship v1.0 checklist", "10:45 \u2013 12:00 PM", tr_bg, tr_bd, tr_tx),
        ev_box(3, 14.0, 1.0, "1:1 with Alex", "2:00 \u2013 3:00 PM", work_bg, work_bd, work_tx),
        ev_box(4, 9.5, 1.5, "Weekly review", "9:30 \u2013 11:00 AM", rem_bg, rem_bd, rem_tx),
        ev_box(4, 12.0, 1.0, "Coffee with Sam", "12:00 \u2013 1:00 PM", pers_bg, pers_bd, pers_tx),
        ev_box(4, 14.0, 0.5 if organize_highlight else 1.5, "Book train tickets", "2:00 \u2013 2:30 PM" if organize_highlight else "2:00 \u2013 3:30 PM", tr_bg, accent if organize_highlight else tr_bd, tr_tx, "Proposed" if organize_highlight else "Auto-chunk", dashed=organize_highlight),
    ]
    if mirror_highlight:
        events.append(ev_box(1, 15.0, 1.0, "Busy", "Work", "url(#mirrorHatch)", accent, text, sub_col=(1, 2)))
    cal_svg.extend(events)

    now_y = grid_top + 48 + (10.3 - 8.0) * hour_h
    cal_svg.append(f'<line x1="{col_x}" y1="{now_y:.1f}" x2="1250" y2="{now_y:.1f}" stroke="{accent}" stroke-width="2"/>')
    cal_svg.append(f'<rect x="282" y="{now_y - 10:.1f}" width="46" height="20" rx="10" fill="{accent}"/>')
    cal_svg.append(f'<text x="305" y="{now_y + 3.5:.1f}" text-anchor="middle" font-family="{MONO}" font-size="10" font-weight="700" fill="{accent_ink}">10:18</text>')
    cal_svg.append(f'<circle cx="{col_x}" cy="{now_y:.1f}" r="4.5" fill="{accent}"/>')

    # Right rail varies by slide variant
    if variant == "organize":
        right_rail = f"""
    <text x="1272" y="92" font-family="{FONT}" font-size="17" font-weight="700" fill="{text}">Organize my day</text>
    <rect x="1270" y="112" width="310" height="44" rx="10" fill="{pill_bg}" stroke="{accent}" stroke-opacity="0.55" stroke-width="1"/>
    <text x="1286" y="139" font-family="{MONO}" font-size="11.5" font-weight="600" fill="{accent}">3 tasks &#183; 3h 30m &#183; no conflicts</text>

    <text x="1272" y="186" font-family="{FONT}" font-size="10.5" font-weight="700" letter-spacing="0.8" fill="{muted}">PROPOSED BLOCKS</text>

    <rect x="1270" y="200" width="310" height="84" rx="12" fill="{card}" stroke="{accent}" stroke-width="1.2"/>
    <circle cx="1290" cy="226" r="6" fill="{tr_bd}"/>
    <text x="1306" y="230" font-family="{FONT}" font-size="13.5" font-weight="700" fill="{text}">Write Q2 spec</text>
    <text x="1306" y="250" font-family="{MONO}" font-size="11" fill="{sub}">Mon 10:30 AM &#8211; 12:00 PM (90m)</text>
    <text x="1306" y="269" font-family="{FONT}" font-size="11" fill="{muted}">Trello &#183; Chunk 1 of 2</text>

    <rect x="1270" y="296" width="310" height="84" rx="12" fill="{card}" stroke="{border_hi}" stroke-width="1"/>
    <circle cx="1290" cy="322" r="6" fill="{rem_bd}"/>
    <text x="1306" y="326" font-family="{FONT}" font-size="13.5" font-weight="700" fill="{text}">Edit release notes</text>
    <text x="1306" y="346" font-family="{MONO}" font-size="11" fill="{sub}">Mon 2:30 &#8211; 4:00 PM (90m)</text>
    <text x="1306" y="365" font-family="{FONT}" font-size="11" fill="{muted}">Apple Reminders &#183; Open focus slot</text>

    <rect x="1270" y="392" width="310" height="84" rx="12" fill="{card}" stroke="{border_hi}" stroke-width="1"/>
    <circle cx="1290" cy="418" r="6" fill="{tr_bd}"/>
    <text x="1306" y="422" font-family="{FONT}" font-size="13.5" font-weight="700" fill="{text}">Book train tickets</text>
    <text x="1306" y="442" font-family="{MONO}" font-size="11" fill="{sub}">Fri 2:00 &#8211; 2:30 PM (30m)</text>
    <text x="1306" y="461" font-family="{FONT}" font-size="11" fill="{muted}">Trello &#183; Personal</text>

    <rect x="1270" y="500" width="310" height="92" rx="12" fill="{card_alt}" stroke="{border}" stroke-width="1"/>
    <text x="1288" y="528" font-family="{FONT}" font-size="12" font-weight="600" fill="{text}">Review before booking</text>
    <text x="1288" y="549" font-family="{FONT}" font-size="11.5" fill="{muted}">Every block waits for your approval.</text>
    <text x="1288" y="567" font-family="{FONT}" font-size="11.5" fill="{muted}">Delete one to return it to your queue.</text>

    <rect x="1270" y="904" width="204" height="40" rx="10" fill="{accent}"/>
    <text x="1372" y="929" text-anchor="middle" font-family="{FONT}" font-size="13" font-weight="700" fill="{accent_ink}">Approve &amp; Book</text>
    <rect x="1486" y="904" width="94" height="40" rx="10" fill="{card}" stroke="{border_hi}" stroke-width="1"/>
    <text x="1533" y="929" text-anchor="middle" font-family="{FONT}" font-size="13" font-weight="600" fill="{text}">Reset</text>"""
    elif variant == "mirror":
        right_rail = f"""
    <text x="1272" y="92" font-family="{FONT}" font-size="17" font-weight="700" fill="{text}">Busy Mirroring</text>
    <rect x="1270" y="112" width="310" height="44" rx="10" fill="{pill_bg}" stroke="{accent}" stroke-opacity="0.55" stroke-width="1"/>
    <text x="1286" y="139" font-family="{MONO}" font-size="11.5" font-weight="600" fill="{accent}">Personal &#8594; Work &#183; titles hidden</text>

    <text x="1272" y="188" font-family="{FONT}" font-size="10.5" font-weight="700" letter-spacing="0.8" fill="{muted}">PRIVACY RULES</text>
    <rect x="1270" y="202" width="310" height="58" rx="12" fill="{card}" stroke="{border}" stroke-width="1"/>
    <text x="1288" y="236" font-family="{FONT}" font-size="12.5" font-weight="600" fill="{text}">Mirror as &#8220;Busy&#8221;</text>
    <rect x="1522" y="220" width="42" height="22" rx="11" fill="{accent}"/>
    <circle cx="1552" cy="231" r="8" fill="{accent_ink}"/>

    <rect x="1270" y="272" width="310" height="58" rx="12" fill="{card}" stroke="{border}" stroke-width="1"/>
    <text x="1288" y="306" font-family="{FONT}" font-size="12.5" font-weight="600" fill="{text}">Limit to work hours (9 &#8211; 4)</text>
    <rect x="1522" y="290" width="42" height="22" rx="11" fill="{accent}"/>
    <circle cx="1552" cy="301" r="8" fill="{accent_ink}"/>

    <rect x="1270" y="342" width="310" height="58" rx="12" fill="{card}" stroke="{border}" stroke-width="1"/>
    <text x="1288" y="376" font-family="{FONT}" font-size="12.5" font-weight="600" fill="{text}">Block title</text>
    <text x="1560" y="376" text-anchor="end" font-family="{MONO}" font-size="12" fill="{sub}">Busy</text>

    <text x="1272" y="438" font-family="{FONT}" font-size="10.5" font-weight="700" letter-spacing="0.8" fill="{muted}">LIVE PREVIEW</text>
    <rect x="1270" y="452" width="310" height="92" rx="12" fill="{pers_bg}" stroke="{pers_bd}" stroke-width="1"/>
    <text x="1288" y="476" font-family="{MONO}" font-size="10.5" fill="{pers_tx}">TUE 3:00 &#8211; 4:00 PM &#183; PERSONAL</text>
    <text x="1288" y="499" font-family="{FONT}" font-size="13.5" font-weight="700" fill="{pers_tx}">Dentist appointment</text>
    <text x="1288" y="521" font-family="{FONT}" font-size="11.5" fill="{pers_tx}" opacity="0.85">Dr. Alvarez, Suite 300</text>

    <rect x="1270" y="560" width="310" height="92" rx="12" fill="url(#mirrorHatch)" stroke="{accent}" stroke-width="1.2"/>
    <text x="1288" y="584" font-family="{MONO}" font-size="10.5" fill="{accent}">TUE 3:00 &#8211; 4:00 PM &#183; WORK COPY</text>
    <text x="1288" y="607" font-family="{FONT}" font-size="13.5" font-weight="700" fill="{text}">Busy</text>
    <text x="1288" y="629" font-family="{FONT}" font-size="11.5" fill="{muted}">Title, location, and notes stripped</text>

    <rect x="1270" y="904" width="148" height="40" rx="10" fill="{card}" stroke="{border_hi}" stroke-width="1"/>
    <text x="1344" y="929" text-anchor="middle" font-family="{FONT}" font-size="13" font-weight="600" fill="{text}">Preview</text>
    <rect x="1430" y="904" width="150" height="40" rx="10" fill="{accent}"/>
    <text x="1505" y="929" text-anchor="middle" font-family="{FONT}" font-size="13" font-weight="700" fill="{accent_ink}">Sync Now</text>"""
    elif variant == "vault":
        right_rail = f"""
    <text x="1272" y="92" font-family="{FONT}" font-size="17" font-weight="700" fill="{text}">Vault &amp; AI Prep</text>
    <rect x="1270" y="112" width="310" height="38" rx="10" fill="{card}" stroke="{accent}" stroke-opacity="0.6" stroke-width="1"/>
    <text x="1286" y="136" font-family="{MONO}" font-size="11" fill="{accent}">Meeting Notes/Design review.md</text>

    <rect x="1270" y="166" width="310" height="316" rx="14" fill="{card}" stroke="{border}" stroke-width="1"/>
    <rect x="1288" y="184" width="68" height="20" rx="10" fill="{pill_bg}" stroke="{border_hi}" stroke-width="1"/>
    <text x="1322" y="198" text-anchor="middle" font-family="{FONT}" font-size="10" font-weight="700" fill="{accent}">PINNED</text>
    <text x="1562" y="198" text-anchor="end" font-family="{MONO}" font-size="10" fill="{muted}">Read / Create</text>
    <text x="1288" y="232" font-family="{FONT}" font-size="16" font-weight="700" fill="{text}">Design review</text>
    <text x="1288" y="253" font-family="{MONO}" font-size="10.5" fill="{muted}">Thu, Dec 29 &#183; With Marco &#183; Room 4A</text>
    <line x1="1288" y1="268" x2="1562" y2="268" stroke="{border}" stroke-width="1"/>
    <text x="1288" y="294" font-family="{FONT}" font-size="12" fill="{sub}">Final check before v1.0 archive.</text>
    <text x="1288" y="314" font-family="{FONT}" font-size="12" fill="{sub}">Review 3-day grid, themes, and</text>
    <text x="1288" y="334" font-family="{FONT}" font-size="12" fill="{sub}">Busy block mirroring rules.</text>

    <rect x="1288" y="358" width="14" height="14" rx="4" fill="{accent}"/>
    <text x="1312" y="370" font-family="{FONT}" font-size="12" fill="{text}">Verify iPhone &amp; Mac spacing</text>
    <rect x="1288" y="388" width="14" height="14" rx="4" fill="none" stroke="{border_hi}" stroke-width="1.5"/>
    <text x="1312" y="400" font-family="{FONT}" font-size="12" fill="{text}">Send frames to Marco</text>
    <rect x="1288" y="418" width="14" height="14" rx="4" fill="none" stroke="{border_hi}" stroke-width="1.5"/>
    <text x="1312" y="430" font-family="{FONT}" font-size="12" fill="{text}">Check CloudKit Prod schema</text>
    <text x="1288" y="462" font-family="{FONT}" font-size="10.5" fill="{muted}">Never overwrites existing notes.</text>

    <text x="1272" y="518" font-family="{FONT}" font-size="10.5" font-weight="700" letter-spacing="0.8" fill="{muted}">BYOK AI PROVIDERS</text>
    <rect x="1270" y="532" width="148" height="36" rx="9" fill="{card}" stroke="{accent}" stroke-width="1"/>
    <text x="1344" y="555" text-anchor="middle" font-family="{FONT}" font-size="11.5" font-weight="600" fill="{text}">Apple AI</text>
    <rect x="1430" y="532" width="150" height="36" rx="9" fill="{card}" stroke="{border}" stroke-width="1"/>
    <text x="1505" y="555" text-anchor="middle" font-family="{FONT}" font-size="11.5" fill="{sub}">OpenAI</text>
    <rect x="1270" y="578" width="148" height="36" rx="9" fill="{card}" stroke="{border}" stroke-width="1"/>
    <text x="1344" y="601" text-anchor="middle" font-family="{FONT}" font-size="11.5" fill="{sub}">Anthropic</text>
    <rect x="1430" y="578" width="150" height="36" rx="9" fill="{card}" stroke="{border}" stroke-width="1"/>
    <text x="1505" y="601" text-anchor="middle" font-family="{FONT}" font-size="11.5" fill="{sub}">Local Ollama</text>

    <rect x="1270" y="904" width="310" height="40" rx="10" fill="{accent}"/>
    <text x="1425" y="929" text-anchor="middle" font-family="{FONT}" font-size="13" font-weight="700" fill="{accent_ink}">Draft Prep Note</text>"""
    else:
        tasks = [
            ("TODAY", [
                ("Send Q2 draft to Marco", "Rem \u00b7 Today 11:30 AM", rem_bd),
                ("Finalize App Store shots", "Trello \u00b7 Launch Board", tr_bd),
                ("Book train tickets", "Rem \u00b7 Personal", rem_bd),
            ]),
            ("UPCOMING", [
                ("Review pricing page copy", "Trello \u00b7 Marketing", tr_bd),
                ("Renew domain SSL check", "Rem \u00b7 Tomorrow 9 AM", rem_bd),
                ("Prepare Friday demo", "Trello \u00b7 Product", tr_bd),
                ("Water balcony plants", "Rem \u00b7 Home", rem_bd),
            ]),
            ("UNDATED", [
                ("Clean up archive tags", "Trello \u00b7 Backlog", tr_bd),
                ("Research lighting desk", "Rem \u00b7 Ideas", rem_bd),
            ]),
        ]
        rail_items = []
        ty = 166
        for section, rows in tasks:
            rail_items.append(f'<text x="1272" y="{ty}" font-family="{FONT}" font-size="10.5" font-weight="700" letter-spacing="0.8" fill="{muted}">{section}</text>')
            ty += 12
            for title, meta, dot_col in rows:
                rail_items.append(f'<rect x="1270" y="{ty}" width="310" height="58" rx="10" fill="{card}" stroke="{border}" stroke-width="1"/>')
                rail_items.append(f'<circle cx="1290" cy="{ty + 22}" r="7" fill="none" stroke="{dot_col}" stroke-width="1.8"/>')
                rail_items.append(f'<text x="1308" y="{ty + 26}" font-family="{FONT}" font-size="13" font-weight="600" fill="{text}">{html.escape(title)}</text>')
                rail_items.append(f'<text x="1308" y="{ty + 44}" font-family="{FONT}" font-size="11" fill="{muted}">{html.escape(meta)}</text>')
                ty += 66
            ty += 14
        right_rail = f"""
    <text x="1272" y="92" font-family="{FONT}" font-size="17" font-weight="700" fill="{text}">Tasks</text>
    <rect x="1486" y="70" width="94" height="30" rx="8" fill="{card}" stroke="{accent}" stroke-width="1.2"/>
    <text x="1533" y="89" text-anchor="middle" font-family="{FONT}" font-size="12" font-weight="600" fill="{accent}">Organize</text>

    <rect x="1270" y="112" width="310" height="34" rx="9" fill="{card}" stroke="{border}" stroke-width="1"/>
    <rect x="1274" y="116" width="94" height="26" rx="6" fill="{card_alt}"/>
    <text x="1321" y="133" text-anchor="middle" font-family="{FONT}" font-size="12" font-weight="700" fill="{text}">All</text>
    <text x="1426" y="133" text-anchor="middle" font-family="{FONT}" font-size="12" fill="{muted}">Reminders</text>
    <text x="1528" y="133" text-anchor="middle" font-family="{FONT}" font-size="12" fill="{muted}">Trello</text>
    {''.join(rail_items)}"""

    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1600 1000" width="1600" height="1000">
  <defs>
    <clipPath id="winClip"><rect width="1600" height="1000" rx="18"/></clipPath>
    <clipPath id="brandClip"><rect x="14" y="13" width="26" height="26" rx="6"/></clipPath>
    <pattern id="mirrorHatch" width="12" height="12" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">
      <rect width="12" height="12" fill="{card_alt}"/>
      <line x1="0" y1="0" x2="0" y2="12" stroke="{hatch_col}" stroke-width="5"/>
    </pattern>
  </defs>
  <g clip-path="url(#winClip)">
    <rect width="1600" height="1000" fill="{bg}"/>

    <rect x="0" y="0" width="54" height="1000" fill="{rail}"/>
    <line x1="54" y1="0" x2="54" y2="1000" stroke="{border}" stroke-width="1"/>
    {icon_el}
    <rect x="11" y="64" width="32" height="32" rx="8" fill="{card_alt}" stroke="{border_hi}" stroke-width="1"/>
    <rect x="20" y="74" width="14" height="12" rx="2.5" fill="none" stroke="{accent}" stroke-width="1.8"/>
    <line x1="20" y1="78" x2="34" y2="78" stroke="{accent}" stroke-width="1.6"/>
    <rect x="20" y="120" width="14" height="14" rx="2.5" fill="none" stroke="{muted}" stroke-width="1.6"/>
    <line x1="23" y1="125" x2="31" y2="125" stroke="{muted}" stroke-width="1.4"/>
    <line x1="23" y1="129" x2="29" y2="129" stroke="{muted}" stroke-width="1.4"/>
    <circle cx="27" cy="176" r="6" fill="none" stroke="{muted}" stroke-width="1.6"/>
    <circle cx="27" cy="962" r="7" fill="none" stroke="{muted}" stroke-width="1.6"/>

    <rect x="54" y="0" width="1546" height="54" fill="{topbar}"/>
    <line x1="54" y1="54" x2="1600" y2="54" stroke="{border}" stroke-width="1"/>
    {('<circle cx="78" cy="27" r="6" fill="#ff5f57"/><circle cx="98" cy="27" r="6" fill="#febc2e"/><circle cx="118" cy="27" r="6" fill="#28c840"/>' if show_traffic_lights else '')}
    <text x="{148 if show_traffic_lights else 76}" y="33" font-family="{FONT}" font-size="18" font-weight="700" fill="{text}">Dec 26 &#8211; 30</text>
    <rect x="{266 if show_traffic_lights else 194}" y="16" width="44" height="22" rx="11" fill="{pill_bg}" stroke="{border}" stroke-width="1"/>
    <text x="{288 if show_traffic_lights else 216}" y="31" text-anchor="middle" font-family="{MONO}" font-size="11" font-weight="600" fill="{sub}">W52</text>
    <rect x="{322 if show_traffic_lights else 250}" y="13" width="66" height="28" rx="7" fill="{card}" stroke="{border}" stroke-width="1"/>
    <text x="{355 if show_traffic_lights else 283}" y="31" text-anchor="middle" font-family="{FONT}" font-size="12.5" font-weight="600" fill="{text}">Today</text>
    <text x="{404 if show_traffic_lights else 332}" y="31" font-family="{MONO}" font-size="11.5" fill="{muted}">5h booked &#183; 4 blocks</text>

    <rect x="1312" y="13" width="128" height="28" rx="7" fill="{card}" stroke="{border}" stroke-width="1"/>
    <rect x="1376" y="16" width="28" height="22" rx="5" fill="{card_alt}"/>
    <text x="1330" y="31" text-anchor="middle" font-family="{FONT}" font-size="11.5" fill="{muted}">1</text>
    <text x="1360" y="31" text-anchor="middle" font-family="{FONT}" font-size="11.5" fill="{muted}">3</text>
    <text x="1390" y="31" text-anchor="middle" font-family="{FONT}" font-size="11.5" font-weight="700" fill="{text}">5</text>
    <text x="1421" y="31" text-anchor="middle" font-family="{FONT}" font-size="11.5" fill="{muted}">7</text>
    <rect x="1454" y="13" width="54" height="28" rx="7" fill="{card}" stroke="{border}" stroke-width="1"/>
    <text x="1481" y="31" text-anchor="middle" font-family="{FONT}" font-size="11.5" font-weight="600" fill="{sub}">OOO</text>
    <rect x="1518" y="13" width="64" height="28" rx="7" fill="{accent}"/>
    <text x="1550" y="31" text-anchor="middle" font-family="{FONT}" font-size="12.5" font-weight="700" fill="{accent_ink}">+ New</text>

    <rect x="54" y="54" width="220" height="946" fill="{rail}"/>
    <line x1="274" y1="54" x2="274" y2="1000" stroke="{border}" stroke-width="1"/>
    <text x="72" y="96" font-family="{FONT}" font-size="13.5" font-weight="700" fill="{text}">December 2026</text>
    {''.join(mini_svg)}

    <rect x="70" y="232" width="188" height="32" rx="8" fill="{card}" stroke="{border}" stroke-width="1"/>
    <rect x="74" y="236" width="38" height="24" rx="6" fill="{card_alt}"/>
    <text x="93" y="252" text-anchor="middle" font-family="{FONT}" font-size="11" font-weight="700" fill="{text}">All</text>
    <text x="134" y="252" text-anchor="middle" font-family="{FONT}" font-size="11" fill="{muted}">Work</text>
    <text x="176" y="252" text-anchor="middle" font-family="{FONT}" font-size="11" fill="{muted}">Focus</text>
    <text x="228" y="252" text-anchor="middle" font-family="{FONT}" font-size="11" fill="{muted}">Personal</text>

    <text x="72" y="298" font-family="{FONT}" font-size="10.5" font-weight="700" letter-spacing="0.8" fill="{muted}">SOURCES</text>
    <circle cx="80" cy="328" r="5" fill="{work_bd}"/><text x="96" y="332" font-family="{FONT}" font-size="13" font-weight="600" fill="{text}">Work</text>
    <text x="242" y="332" text-anchor="end" font-family="{MONO}" font-size="11" fill="{muted}">3 cals</text>
    <circle cx="80" cy="364" r="5" fill="{pers_bd}"/><text x="96" y="368" font-family="{FONT}" font-size="13" font-weight="600" fill="{text}">Personal</text>
    <text x="242" y="368" text-anchor="end" font-family="{MONO}" font-size="11" fill="{muted}">2 cals</text>
    <circle cx="80" cy="400" r="5" fill="{rem_bd}"/><text x="96" y="404" font-family="{FONT}" font-size="13" font-weight="600" fill="{text}">Reminders</text>
    <text x="242" y="404" text-anchor="end" font-family="{MONO}" font-size="11" fill="{muted}">6 open</text>
    <circle cx="80" cy="436" r="5" fill="{tr_bd}"/><text x="96" y="440" font-family="{FONT}" font-size="13" font-weight="600" fill="{text}">Trello</text>
    <text x="242" y="440" text-anchor="end" font-family="{MONO}" font-size="11" fill="{muted}">3 boards</text>

    <rect x="68" y="924" width="192" height="58" rx="12" fill="{card}" stroke="{border}" stroke-width="1"/>
    <circle cx="84" cy="946" r="4.5" fill="{pers_bd}"/>
    <text x="96" y="950" font-family="{FONT}" font-size="12" font-weight="600" fill="{text}">iCloud Synced</text>
    <text x="84" y="968" font-family="{FONT}" font-size="10.5" fill="{muted}">EventKit + Private CloudKit</text>

    <line x1="274" y1="96" x2="1250" y2="96" stroke="{border}" stroke-width="1"/>
    {''.join(cal_svg)}

    <rect x="520" y="922" width="486" height="48" rx="24" fill="{card}" stroke="{border_hi}" stroke-width="1.2"/>
    <rect x="534" y="934" width="38" height="24" rx="7" fill="{pill_bg}" stroke="{border}" stroke-width="1"/>
    <text x="553" y="950" text-anchor="middle" font-family="{MONO}" font-size="11" font-weight="700" fill="{accent}">&#8984;K</text>
    <text x="586" y="951" font-family="{FONT}" font-size="13" fill="{sub}">Quick capture: <tspan fill="{muted}">&#8220;Coffee tomorrow 10am @work&#8221;</tspan></text>

    <rect x="1250" y="54" width="350" height="946" fill="{rail}"/>
    <line x1="1250" y1="54" x2="1250" y2="1000" stroke="{border}" stroke-width="1"/>
    {right_rail}
  </g>
  <rect x="0.75" y="0.75" width="1598.5" height="998.5" rx="18" fill="none" stroke="{border_hi}" stroke-width="1.5"/>
</svg>"""


def _ios_screen_svg(theme: str = "light", slide_idx: int = 0) -> str:
    """Crisp 660x1434 vector render of Lumetto's iPhone 3-day WeekView."""
    is_dark = theme == "dark"
    if is_dark:
        bg = "#171614"
        surf = "#211f1c"
        border = "#302c26"
        text = "#ede8df"
        sub = "#c2b9ab"
        muted = "#9a9082"
        accent = "#d49a3a"
        accent_ink = "#171614"
        work_bg, work_bd, work_tx = "#352121", "#c76565", "#f2c2c2"
        pers_bg, pers_bd, pers_tx = "#1f2e25", "#6ba07d", "#b4dfc2"
        rem_bg, rem_bd, rem_tx = "#1c2836", "#6f9fcf", "#b5d2f0"
        tr_bg, tr_bd, tr_tx = "#302617", "#d49a3a", "#f3d79e"
        grid = "#26221d"
        hatch_col = "rgba(212,154,58,0.14)"
    else:
        bg = "#f6f3ee"
        surf = "#fffdf9"
        border = "#ddd5c7"
        text = "#1c1915"
        sub = "#4e473e"
        muted = "#70685c"
        accent = "#1e6f68"
        accent_ink = "#faf8f4"
        work_bg, work_bd, work_tx = "#f9e7e7", "#c76565", "#7a2c2c"
        pers_bg, pers_bd, pers_tx = "#e4f2e8", "#4f8d65", "#225736"
        rem_bg, rem_bd, rem_tx = "#e5eef7", "#5084b8", "#214b76"
        tr_bg, tr_bd, tr_tx = "#f7eee0", "#b88124", "#6e4b0e"
        grid = "#e6dfd3"
        hatch_col = "rgba(30,111,104,0.11)"

    gx = 76
    cw = 190
    top_y = 296
    hh = 112

    hours = ["8 AM", "9", "10", "11", "12 PM", "1", "2", "3", "4", "5 PM"]
    grid_lines = []
    for idx, lbl in enumerate(hours):
        y = top_y + idx * hh
        grid_lines.append(f'<line x1="{gx}" y1="{y}" x2="646" y2="{y}" stroke="{grid}" stroke-width="1.5"/>')
        grid_lines.append(f'<text x="{gx - 10}" y="{y + 5}" text-anchor="end" font-family="{MONO}" font-size="15" fill="{muted}">{lbl}</text>')

    def tile(col_i: int, sh: float, dh: float, title: str, tstr: str, f: str, s: str, ink: str, dashed: bool = False) -> str:
        x = gx + col_i * cw + 6
        w = cw - 12
        y = top_y + (sh - 8.0) * hh + 3
        h = max(62.0, dh * hh - 6)
        dash = ' stroke-dasharray="8 5"' if dashed else ""
        return (
            f'<rect x="{x}" y="{y:.1f}" width="{w}" height="{h:.1f}" rx="14" fill="{f}" stroke="{s}" stroke-opacity="0.82" stroke-width="1.6"{dash}/>'
            f'<text x="{x + 14}" y="{y + 30:.1f}" font-family="{FONT}" font-size="17.5" font-weight="700" fill="{ink}">{html.escape(title)}</text>'
            f'<text x="{x + 14}" y="{y + 54:.1f}" font-family="{MONO}" font-size="13.5" fill="{ink}" opacity="0.84">{html.escape(tstr)}</text>'
        )

    if slide_idx == 2:
        tiles = [
            tile(0, 9.0, 1.25, "Write Q2 spec", "Trello block", tr_bg, accent, tr_tx, dashed=True),
            tile(0, 11.0, 1.0, "Design review", "11 \u2013 12 PM", work_bg, work_bd, work_tx),
            tile(0, 13.5, 1.5, "Focus: Launch", "Auto-chunk", rem_bg, accent, rem_tx, dashed=True),
            tile(1, 9.5, 1.0, "Marco 1:1", "9:30 AM", work_bg, work_bd, work_tx),
            tile(1, 12.0, 1.0, "Errands", "Personal", pers_bg, pers_bd, pers_tx),
            tile(2, 10.0, 1.5, "Draft notes", "Trello block", tr_bg, tr_bd, tr_tx),
            tile(2, 14.0, 1.0, "Coffee", "2 \u2013 3 PM", pers_bg, pers_bd, pers_tx),
        ]
    else:
        show_bottom = slide_idx not in (3, 4)
        tiles = [
            tile(0, 8.75, 1.0, "Design review", "8:45 AM", work_bg, work_bd, work_tx),
            tile(0, 10.25, 1.5, "Write Q2 spec", "10:15 \u2013 11:45", tr_bg, tr_bd, tr_tx),
            tile(0, 12.5, 1.0, "Lunch w/ Marco", "12:30 PM", pers_bg, pers_bd, pers_tx),
            tile(1, 9.25, 1.0, "Weekly plan", "9:15 AM", work_bg, work_bd, work_tx),
            tile(1, 11.25, 1.25, "Busy", "Mirrored", "url(#iosMirrorHatch)" if slide_idx == 3 else surf, accent if slide_idx == 3 else border, text if slide_idx == 3 else muted),
            tile(2, 9.0, 1.5, "Deep writing", "9:00 \u2013 10:30", tr_bg, tr_bd, tr_tx),
            tile(2, 11.5, 1.0, "Team demo", "11:30 AM", work_bg, work_bd, work_tx),
        ]
        if show_bottom:
            tiles.extend([
                tile(0, 14.5, 1.5, "Focus block", "2:30 \u2013 4:00", rem_bg, rem_bd, rem_tx),
                tile(1, 14.75, 1.0, "Dentist", "2:45 PM", pers_bg, pers_bd, pers_tx),
                tile(2, 15.0, 1.0, "Gym", "3:00 PM", pers_bg, pers_bd, pers_tx),
            ])

    now_y = top_y + (10.15 - 8.0) * hh
    extra_card = ""
    if slide_idx == 3:
        extra_card = (
            f'<rect x="28" y="1020" width="604" height="236" rx="22" fill="{surf}" stroke="{accent}" stroke-width="1.8"/>'
            f'<text x="56" y="1062" font-family="{FONT}" font-size="14" font-weight="700" letter-spacing="0.8" fill="{accent}">BUSY MIRRORING &#183; PERSONAL &#8594; WORK</text>'
            f'<text x="56" y="1102" font-family="{FONT}" font-size="22" font-weight="700" fill="{text}">1 personal event shown as &#8220;Busy&#8221;</text>'
            f'<text x="56" y="1142" font-family="{FONT}" font-size="17" fill="{sub}">&#8226; Dentist 2:45 PM &#8594; &#8220;Busy&#8221; on Work</text>'
            f'<text x="56" y="1174" font-family="{FONT}" font-size="17" fill="{sub}">&#8226; Titles, locations, and notes stripped</text>'
            f'<text x="56" y="1206" font-family="{FONT}" font-size="17" fill="{sub}">&#8226; Limited to work hours (9 AM &#8211; 4 PM)</text>'
        )
    elif slide_idx == 4:
        extra_card = (
            f'<rect x="28" y="1020" width="604" height="236" rx="22" fill="{surf}" stroke="{border}" stroke-width="1.6"/>'
            f'<text x="56" y="1062" font-family="{FONT}" font-size="14" font-weight="700" letter-spacing="0.8" fill="{accent}">MEETING PREP &#183; BYOK AI</text>'
            f'<text x="56" y="1102" font-family="{FONT}" font-size="22" font-weight="700" fill="{text}">Design review (Dec 26)</text>'
            f'<text x="56" y="1142" font-family="{FONT}" font-size="17" fill="{sub}">&#8226; Confirm v1.0 launch checklist &amp; icons</text>'
            f'<text x="56" y="1174" font-family="{FONT}" font-size="17" fill="{sub}">&#8226; Verify CloudKit Prod schema</text>'
            f'<text x="56" y="1206" font-family="{FONT}" font-size="17" fill="{sub}">&#8226; Saved safely to Meeting Notes/</text>'
        )

    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 660 1434" width="660" height="1434">
  <defs>
    <pattern id="iosMirrorHatch" width="14" height="14" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">
      <rect width="14" height="14" fill="{surf}"/>
      <line x1="0" y1="0" x2="0" y2="14" stroke="{hatch_col}" stroke-width="6"/>
    </pattern>
  </defs>
  <rect width="660" height="1434" fill="{bg}"/>

  <text x="58" y="54" font-family="{FONT}" font-size="22" font-weight="700" fill="{text}">9:41</text>
  <rect x="248" y="26" width="164" height="44" rx="22" fill="#000000"/>
  <rect x="572" y="38" width="38" height="20" rx="5" fill="none" stroke="{text}" stroke-width="2.2"/>
  <rect x="576" y="42" width="26" height="12" rx="2.5" fill="{text}"/>

  <text x="32" y="138" font-family="{FONT}" font-size="38" font-weight="700" letter-spacing="-1" fill="{text}">Dec 26 &#8211; 28</text>
  <rect x="536" y="106" width="92" height="42" rx="21" fill="{accent}"/>
  <text x="582" y="134" text-anchor="middle" font-family="{FONT}" font-size="18" font-weight="700" fill="{accent_ink}">+ New</text>

  <text x="168" y="200" text-anchor="middle" font-family="{FONT}" font-size="15" font-weight="700" fill="{accent}">SAT</text>
  <rect x="142" y="208" width="52" height="36" rx="18" fill="{accent}"/>
  <text x="168" y="233" text-anchor="middle" font-family="{FONT}" font-size="20" font-weight="700" fill="{accent_ink}">26</text>

  <text x="358" y="200" text-anchor="middle" font-family="{FONT}" font-size="15" font-weight="600" fill="{muted}">SUN</text>
  <text x="358" y="233" text-anchor="middle" font-family="{FONT}" font-size="20" font-weight="600" fill="{sub}">27</text>

  <text x="548" y="200" text-anchor="middle" font-family="{FONT}" font-size="15" font-weight="600" fill="{muted}">MON</text>
  <text x="548" y="233" text-anchor="middle" font-family="{FONT}" font-size="20" font-weight="600" fill="{sub}">28</text>

  <rect x="{gx + 4}" y="254" width="{cw * 2 - 8}" height="32" rx="9" fill="{pers_bg}" stroke="{pers_bd}" stroke-width="1.2"/>
  <text x="{gx + 18}" y="276" font-family="{FONT}" font-size="15" font-weight="600" fill="{pers_tx}">Product Design Sprint</text>

  <line x1="20" y1="{top_y}" x2="646" y2="{top_y}" stroke="{border}" stroke-width="1.5"/>
  <line x1="{gx + cw}" y1="184" x2="{gx + cw}" y2="1280" stroke="{border}" stroke-width="1"/>
  <line x1="{gx + cw * 2}" y1="184" x2="{gx + cw * 2}" y2="1280" stroke="{border}" stroke-width="1"/>
  {''.join(grid_lines)}
  {''.join(tiles)}

  <line x1="{gx}" y1="{now_y:.1f}" x2="646" y2="{now_y:.1f}" stroke="{accent}" stroke-width="3"/>
  <circle cx="{gx}" cy="{now_y:.1f}" r="7" fill="{accent}"/>

  {extra_card}

  <rect x="0" y="1294" width="660" height="140" fill="{surf}"/>
  <line x1="0" y1="1294" x2="660" y2="1294" stroke="{border}" stroke-width="1.5"/>
  <text x="90" y="1354" text-anchor="middle" font-family="{FONT}" font-size="16" font-weight="600" fill="{muted}">Today</text>
  <text x="250" y="1354" text-anchor="middle" font-family="{FONT}" font-size="16" font-weight="700" fill="{accent}">Calendar</text>
  <text x="415" y="1354" text-anchor="middle" font-family="{FONT}" font-size="16" font-weight="600" fill="{muted}">Tasks</text>
  <text x="570" y="1354" text-anchor="middle" font-family="{FONT}" font-size="16" font-weight="600" fill="{muted}">Vault</text>
  <rect x="232" y="1404" width="196" height="8" rx="4" fill="{text}" opacity="0.28"/>
</svg>"""


def _build_showcase_mac(mac_screen: Path, out_png: Path, tmp: Path) -> None:
    if Image is not None:
        canvas = Image.new("RGBA", (1920, 1200), (0, 0, 0, 0))
        with Image.open(mac_screen) as im:
            win = ImageOps.fit(im.convert("RGBA"), (1680, 1050), method=Image.Resampling.LANCZOS)
        win.putalpha(_rounded_mask(1680, 1050, 20))
        _paste_with_shadow(canvas, win, (1920 - 1680) // 2, (1200 - 1050) // 2 - 6, blur=30, offset_y=26, opacity=0.45)
        canvas.save(out_png, "PNG", optimize=True)
        return
    _run([
        "magick",
        str(mac_screen),
        "-resize", "1680x1050",
        "(", "+clone", "-background", "#000000", "-shadow", "45x34+0+28", ")",
        "+swap", "-background", "none", "-layers", "merge", "+repage",
        "-gravity", "center", "-extent", "1920x1200",
        "-strip", f"PNG32:{out_png}",
    ])


def _build_showcase_ios(ios_screen: Path, out_png: Path, tmp: Path) -> None:
    if Image is not None:
        canvas = Image.new("RGBA", (900, 1840), (0, 0, 0, 0))
        phone = Image.new("RGBA", (760, 1560), (0, 0, 0, 0))
        draw = ImageDraw.Draw(phone)
        draw.rounded_rectangle([8, 8, 751, 1551], radius=112, fill=(27, 26, 24, 255), outline=(74, 70, 64, 255), width=5)
        draw.rounded_rectangle([22, 22, 737, 1537], radius=98, fill=(13, 12, 11, 255))
        with Image.open(ios_screen) as im:
            scr = ImageOps.fit(im.convert("RGBA"), (692, 1492), method=Image.Resampling.LANCZOS)
        scr.putalpha(_rounded_mask(692, 1492, 84))
        phone.alpha_composite(scr, (34, 34))
        _paste_with_shadow(canvas, phone, (900 - 760) // 2, (1840 - 1560) // 2 - 8, blur=26, offset_y=22, opacity=0.42)
        canvas.save(out_png, "PNG", optimize=True)
        return
    bezel_svg = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 760 1560" width="760" height="1560">
  <rect x="8" y="8" width="744" height="1544" rx="112" fill="#1b1a18" stroke="#4a4640" stroke-width="5"/>
  <rect x="22" y="22" width="716" height="1516" rx="98" fill="#0d0c0b"/>
  <rect x="34" y="34" width="692" height="1492" rx="86" fill="none" stroke="#2d2b28" stroke-width="2"/>
</svg>"""
    bezel_png = tmp / "ios_bezel.png"
    mask_png = tmp / "ios_screen_mask.png"
    screen_fit = tmp / "ios_screen_fit.png"
    framed = tmp / "ios_framed.png"
    _render_svg_png(bezel_svg, bezel_png, 760, 1560, tmp, "ios_bezel")
    _run(["magick", "-size", "692x1492", "xc:none", "-fill", "white", "-draw", "roundrectangle 0,0 691,1491 84,84", str(mask_png)])
    _run(["magick", str(ios_screen), "-resize", "692x1492^", "-gravity", "center", "-extent", "692x1492", str(screen_fit)])
    _run(["magick", str(screen_fit), str(mask_png), "-alpha", "off", "-compose", "CopyOpacity", "-composite", str(framed)])
    phone = tmp / "ios_phone.png"
    _run(["magick", str(bezel_png), str(framed), "-gravity", "center", "-composite", str(phone)])
    _run([
        "magick", str(phone),
        "-resize", "760x1560",
        "(", "+clone", "-background", "#000000", "-shadow", "42x28+0+22", ")",
        "+swap", "-background", "none", "-layers", "merge", "+repage",
        "-gravity", "center", "-extent", "900x1840",
        "-strip", f"PNG32:{out_png}",
    ])


def _frame_appstore_ios(screen_png: Path, out_png: Path, theme: str, headline: str, subcopy: str, tmp: Path, tag: str) -> None:
    is_dark = theme == "dark"
    bg_a, bg_b = ("#1d1914", "#0e0d0b") if is_dark else ("#f8f4ed", "#eae2d5")
    glow = "#d89a38" if is_dark else "#1e6f68"
    ink = "#f2ece2" if is_dark else "#1c1915"
    sub = "#c5bcb0" if is_dark else "#524a3f"
    bezel_col = "#161513" if is_dark else "#23211e"
    rim_col = "#4c463d" if is_dark else "#565047"

    sub_svg, sub_lines = _svg_text_lines(subcopy, 660, 294, 34, sub, max_chars=44, line_height=46)
    bezel_y = 468 if sub_lines > 1 else 428
    bezel_h = 2168 if sub_lines > 1 else 2208
    scr_h = bezel_h - 60
    scr_y = bezel_y + 30

    bg_svg = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1320 2868" width="1320" height="2868">
  <defs>
    <linearGradient id="g" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="{bg_a}"/>
      <stop offset="100%" stop-color="{bg_b}"/>
    </linearGradient>
    <radialGradient id="gl" cx="50%" cy="62%" r="55%">
      <stop offset="0%" stop-color="{glow}" stop-opacity="0.18"/>
      <stop offset="100%" stop-color="{glow}" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <rect width="1320" height="2868" fill="url(#g)"/>
  <rect width="1320" height="2868" fill="url(#gl)"/>
  <text x="660" y="212" text-anchor="middle" font-family="{FONT}" font-size="70" font-weight="700" letter-spacing="-1.6" fill="{ink}">{html.escape(headline)}</text>
  {sub_svg}
  <rect x="148" y="{bezel_y}" width="1024" height="{bezel_h}" rx="142" fill="{bezel_col}" stroke="{rim_col}" stroke-width="6"/>
</svg>"""
    bg_png = tmp / f"{tag}_bg.png"
    _render_svg_png(bg_svg, bg_png, 1320, 2868, tmp, f"{tag}_bg")

    if Image is not None:
        with Image.open(bg_png) as bg_im:
            canvas = bg_im.convert("RGBA")
        with Image.open(screen_png) as scr_im:
            scr = ImageOps.fit(scr_im.convert("RGBA"), (964, scr_h), method=Image.Resampling.LANCZOS)
        scr.putalpha(_rounded_mask(964, scr_h, 114))
        canvas.alpha_composite(scr, (178, scr_y))
        canvas.convert("RGB").save(out_png, "PNG", optimize=True)
        return

    mask_png = tmp / f"{tag}_mask.png"
    fit_png = tmp / f"{tag}_fit.png"
    masked = tmp / f"{tag}_masked.png"
    _run(["magick", "-size", f"964x{scr_h}", "xc:none", "-fill", "white", "-draw", f"roundrectangle 0,0 963,{scr_h - 1} 114,114", str(mask_png)])
    _run(["magick", str(screen_png), "-resize", f"964x{scr_h}^", "-gravity", "center", "-extent", f"964x{scr_h}", str(fit_png)])
    _run(["magick", str(fit_png), str(mask_png), "-alpha", "off", "-compose", "CopyOpacity", "-composite", str(masked)])
    _run([
        "magick", str(bg_png), str(masked), "-geometry", f"+178+{scr_y}", "-composite",
        "-background", bg_b, "-alpha", "remove", "-alpha", "off", "-strip",
        f"PNG24:{out_png}",
    ])


def _frame_appstore_mac(screen_png: Path, out_png: Path, theme: str, headline: str, subcopy: str, tmp: Path, tag: str) -> None:
    is_dark = theme == "dark"
    bg_a, bg_b = ("#1d1914", "#0e0d0b") if is_dark else ("#f8f4ed", "#e9e1d4")
    glow = "#d89a38" if is_dark else "#1e6f68"
    ink = "#f2ece2" if is_dark else "#1c1915"
    sub = "#c5bcb0" if is_dark else "#524a3f"

    bg_svg = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 2880 1800" width="2880" height="1800">
  <defs>
    <linearGradient id="g" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="{bg_a}"/>
      <stop offset="100%" stop-color="{bg_b}"/>
    </linearGradient>
    <radialGradient id="gl" cx="50%" cy="62%" r="55%">
      <stop offset="0%" stop-color="{glow}" stop-opacity="0.16"/>
      <stop offset="100%" stop-color="{glow}" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <rect width="2880" height="1800" fill="url(#g)"/>
  <rect width="2880" height="1800" fill="url(#gl)"/>
  <text x="1440" y="126" text-anchor="middle" font-family="{FONT}" font-size="68" font-weight="700" letter-spacing="-1.6" fill="{ink}">{html.escape(headline)}</text>
  <text x="1440" y="190" text-anchor="middle" font-family="{FONT}" font-size="32" fill="{sub}">{html.escape(subcopy)}</text>
</svg>"""
    bg_png = tmp / f"{tag}_bg.png"
    _render_svg_png(bg_svg, bg_png, 2880, 1800, tmp, f"{tag}_bg")

    if Image is not None:
        with Image.open(bg_png) as bg_im:
            canvas = bg_im.convert("RGBA")
        with Image.open(screen_png) as scr_im:
            win = ImageOps.fit(scr_im.convert("RGBA"), (2320, 1450), method=Image.Resampling.LANCZOS)
        win.putalpha(_rounded_mask(2320, 1450, 26))
        _paste_with_shadow(canvas, win, (2880 - 2320) // 2, 238, blur=30, offset_y=24, opacity=0.45 if is_dark else 0.26)
        canvas.convert("RGB").save(out_png, "PNG", optimize=True)
        return

    win_fit = tmp / f"{tag}_win.png"
    win_mask = tmp / f"{tag}_win_mask.png"
    win_rounded = tmp / f"{tag}_win_rounded.png"
    win_sh = tmp / f"{tag}_sh.png"
    _run(["magick", str(screen_png), "-resize", "2320x1450^", "-gravity", "center", "-extent", "2320x1450", str(win_fit)])
    _run(["magick", "-size", "2320x1450", "xc:none", "-fill", "white", "-draw", "roundrectangle 0,0 2319,1449 26,26", str(win_mask)])
    _run(["magick", str(win_fit), str(win_mask), "-alpha", "off", "-compose", "CopyOpacity", "-composite", str(win_rounded)])
    _run([
        "magick", str(win_rounded),
        "(", "+clone", "-background", "#000000", "-shadow", "46x32+0+24", ")",
        "+swap", "-background", "none", "-layers", "merge", "+repage",
        str(win_sh),
    ])
    _run([
        "magick", str(bg_png), str(win_sh), "-gravity", "north", "-geometry", "+0+236", "-composite",
        "-background", bg_b, "-alpha", "remove", "-alpha", "off", "-strip",
        f"PNG24:{out_png}",
    ])


def _frame_appstore_ipad(screen_png: Path, out_png: Path, theme: str, headline: str, subcopy: str, tmp: Path, tag: str) -> None:
    is_dark = theme == "dark"
    bg_a, bg_b = ("#1d1914", "#0e0d0b") if is_dark else ("#f8f4ed", "#e9e1d4")
    glow = "#d89a38" if is_dark else "#1e6f68"
    ink = "#f2ece2" if is_dark else "#1c1915"
    sub = "#c5bcb0" if is_dark else "#524a3f"
    bezel_col = "#161513" if is_dark else "#23211e"
    rim_col = "#4c463d" if is_dark else "#565047"

    bg_svg = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 2752 2064" width="2752" height="2064">
  <defs>
    <linearGradient id="g" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="{bg_a}"/>
      <stop offset="100%" stop-color="{bg_b}"/>
    </linearGradient>
    <radialGradient id="gl" cx="50%" cy="62%" r="55%">
      <stop offset="0%" stop-color="{glow}" stop-opacity="0.16"/>
      <stop offset="100%" stop-color="{glow}" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <rect width="2752" height="2064" fill="url(#g)"/>
  <rect width="2752" height="2064" fill="url(#gl)"/>
  <text x="1376" y="148" text-anchor="middle" font-family="{FONT}" font-size="70" font-weight="700" letter-spacing="-1.6" fill="{ink}">{html.escape(headline)}</text>
  <text x="1376" y="216" text-anchor="middle" font-family="{FONT}" font-size="33" fill="{sub}">{html.escape(subcopy)}</text>
</svg>"""
    bg_png = tmp / f"{tag}_bg.png"
    _render_svg_png(bg_svg, bg_png, 2752, 2064, tmp, f"{tag}_bg")

    scr_w, scr_h = 2288, 1430
    bz_w, bz_h = scr_w + 96, scr_h + 96
    bz_x = (2752 - bz_w) // 2
    bz_y = 326

    if Image is not None:
        with Image.open(bg_png) as bg_im:
            canvas = bg_im.convert("RGBA")
        bezel = Image.new("RGBA", (bz_w, bz_h), (0, 0, 0, 0))
        draw = ImageDraw.Draw(bezel)
        draw.rounded_rectangle([0, 0, bz_w - 1, bz_h - 1], radius=72, fill=bezel_col, outline=rim_col, width=5)
        with Image.open(screen_png) as scr_im:
            scr = ImageOps.fit(scr_im.convert("RGBA"), (scr_w, scr_h), method=Image.Resampling.LANCZOS)
        scr.putalpha(_rounded_mask(scr_w, scr_h, 38))
        bezel.alpha_composite(scr, (48, 48))
        _paste_with_shadow(canvas, bezel, bz_x, bz_y, blur=30, offset_y=26, opacity=0.45 if is_dark else 0.28)
        canvas.convert("RGB").save(out_png, "PNG", optimize=True)
        return

    bz_svg = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {bz_w} {bz_h}" width="{bz_w}" height="{bz_h}">
  <rect x="3" y="3" width="{bz_w - 6}" height="{bz_h - 6}" rx="72" fill="{bezel_col}" stroke="{rim_col}" stroke-width="5"/>
</svg>"""
    bz_png = tmp / f"{tag}_bz.png"
    mask_png = tmp / f"{tag}_mask.png"
    fit_png = tmp / f"{tag}_fit.png"
    masked = tmp / f"{tag}_masked.png"
    _render_svg_png(bz_svg, bz_png, bz_w, bz_h, tmp, f"{tag}_bz")
    _run(["magick", "-size", f"{scr_w}x{scr_h}", "xc:none", "-fill", "white", "-draw", f"roundrectangle 0,0 {scr_w - 1},{scr_h - 1} 38,38", str(mask_png)])
    _run(["magick", str(screen_png), "-resize", f"{scr_w}x{scr_h}^", "-gravity", "center", "-extent", f"{scr_w}x{scr_h}", str(fit_png)])
    _run(["magick", str(fit_png), str(mask_png), "-alpha", "off", "-compose", "CopyOpacity", "-composite", str(masked)])
    _run([
        "magick", str(bg_png), str(bz_png), "-geometry", f"+{bz_x}+{bz_y}", "-composite",
        str(masked), "-geometry", f"+{bz_x + 48}+{bz_y + 48}", "-composite",
        "-background", bg_b, "-alpha", "remove", "-alpha", "off", "-strip",
        f"PNG24:{out_png}",
    ])


def _iap_paywall_svg(selected: str) -> str:
    """Faithful 660x1434 raw iPhone render of PaywallSheet for App Store Connect IAP Review."""
    bg = "#171614"
    surf = "#211f1c"
    border = "#302c26"
    text = "#ede8df"
    sub = "#c2b9ab"
    muted = "#9a9082"
    accent = "#d49a3a"
    accent_ink = "#171614"

    features = [
        (
            "Smart Scheduling",
            "Organize my day & auto-schedule tasks into calendar chunks.",
            '<path d="M12 3l1.6 4.4L18 9l-4.4 1.6L12 15l-1.6-4.4L6 9l4.4-1.6L12 3zM19 15l.8 2.2L22 18l-2.2.8L19 21l-.8-2.2L16 18l2.2-.8L19 15z"/>',
        ),
        (
            "Busy Mirroring",
            "Privacy-shield Busy blocks mirrored across calendars with zero titles.",
            '<path d="M17.94 17.94A10.94 10.94 0 0 1 12 20c-7 0-11-8-11-8a21.8 21.8 0 0 1 5.06-5.94M9.9 4.24A9.12 9.12 0 0 1 12 4c7 0 11 8 11 8a21.8 21.8 0 0 1-2.16 3.19M1 1l22 22"/>',
        ),
        (
            "Markdown / Obsidian Vault",
            "Search, browse, pin, and draft non-destructive meeting prep notes.",
            '<path d="M4 19.5A2.5 2.5 0 0 1 6.5 17H20M4 19.5A2.5 2.5 0 0 0 6.5 22H20V2H6.5A2.5 2.5 0 0 0 4 4.5v15z"/>',
        ),
        (
            "BYOK AI Assistant",
            "Bring your own OpenAI, Anthropic, Ollama, or on-device AI for meeting prep.",
            '<path d="M12 2l1.8 5.2L19 9l-5.2 1.8L12 16l-1.8-5.2L5 9l5.2-1.8L12 2zM19 16l.8 2.2L22 19l-2.2.8L19 21l-.8-2.2L16 19l2.2-.8L19 16z"/>',
        ),
    ]

    feat_svg = []
    for idx, (title, desc, icon_paths) in enumerate(features):
        y = 338 + idx * 106
        lines = textwrap.wrap(desc, width=52)
        if len(lines) == 1:
            desc_svg = f'<text x="108" y="{y + 62}" font-family="{FONT}" font-size="16" fill="{muted}">{html.escape(lines[0])}</text>'
        else:
            desc_svg = (
                f'<text x="108" y="{y + 56}" font-family="{FONT}" font-size="15.5" fill="{muted}">{html.escape(lines[0])}</text>'
                f'<text x="108" y="{y + 76}" font-family="{FONT}" font-size="15.5" fill="{muted}">{html.escape(lines[1])}</text>'
            )
        feat_svg.append(
            f'<rect x="34" y="{y}" width="592" height="94" rx="16" fill="{surf}" stroke="{border}" stroke-width="1.4"/>'
            f'<g transform="translate(56, {y + 24}) scale(1.25)" fill="none" stroke="{accent}" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">{icon_paths}</g>'
            f'<text x="108" y="{y + 34}" font-family="{FONT}" font-size="20.5" font-weight="600" fill="{text}">{html.escape(title)}</text>'
            f'{desc_svg}'
        )

    plans = [
        ("yearly", "Yearly", "14-day free trial \u00b7 Save 50%", "$29.99 / year", "Best Value"),
        ("monthly", "Monthly", "14-day free trial \u00b7 Cancel anytime", "$4.99 / month", None),
        ("lifetime", "Lifetime", "One-time purchase \u00b7 Universal macOS & iOS", "$44.99 once", None),
    ]
    plan_svg = []
    for idx, (pid, title, detail, price, badge) in enumerate(plans):
        y = 782 + idx * 108
        is_sel = pid == selected
        fill = "rgba(212,154,58,0.14)" if is_sel else surf
        stroke = accent if is_sel else border
        sw = 2.2 if is_sel else 1.4
        if is_sel:
            radio = (
                f'<circle cx="68" cy="{y + 48}" r="15" fill="{accent}"/>'
                f'<path d="M61 {y + 48}l5 5 9-10" fill="none" stroke="{accent_ink}" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/>'
            )
        else:
            radio = f'<circle cx="68" cy="{y + 48}" r="14" fill="none" stroke="{muted}" stroke-width="2"/>'
        badge_el = ""
        if badge:
            badge_el = (
                f'<rect x="176" y="{y + 22}" width="96" height="24" rx="12" fill="{accent}"/>'
                f'<text x="224" y="{y + 39}" text-anchor="middle" font-family="{FONT}" font-size="12.5" font-weight="700" fill="{accent_ink}">{html.escape(badge)}</text>'
            )
        plan_svg.append(
            f'<rect x="34" y="{y}" width="592" height="96" rx="16" fill="{fill}" stroke="{stroke}" stroke-width="{sw}"/>'
            f'{radio}'
            f'<text x="102" y="{y + 42}" font-family="{FONT}" font-size="22" font-weight="600" fill="{text}">{html.escape(title)}</text>'
            f'{badge_el}'
            f'<text x="102" y="{y + 70}" font-family="{FONT}" font-size="15.5" fill="{muted}">{html.escape(detail)}</text>'
            f'<text x="602" y="{y + 56}" text-anchor="end" font-family="{FONT}" font-size="21.5" font-weight="700" fill="{text}">{html.escape(price)}</text>'
        )

    cta_label = "Unlock Lifetime" if selected == "lifetime" else "Start 14-day free trial"
    if selected == "lifetime":
        disc_lines = [
            "One-time purchase billed to your Apple Account.",
            "Covers iPhone, iPad, and Mac with no recurring renewal.",
        ]
        disc_y = 1256
    else:
        disc_lines = [
            "Payment is charged to your Apple Account after the 14-day free",
            "trial ends. Subscriptions renew automatically unless canceled at",
            "least 24 hours before the end of the current period. Manage or",
            "cancel anytime in Apple Account Settings.",
        ]
        disc_y = 1244

    disc_svg = "\n  ".join(
        f'<text x="330" y="{disc_y + i * 21}" text-anchor="middle" font-family="{FONT}" font-size="14" fill="{muted}">{html.escape(line)}</text>'
        for i, line in enumerate(disc_lines)
    )

    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 660 1434" width="660" height="1434">
  <rect width="660" height="1434" fill="{bg}"/>

  <text x="58" y="54" font-family="{FONT}" font-size="22" font-weight="700" fill="{text}">9:41</text>
  <rect x="248" y="26" width="164" height="44" rx="22" fill="#000000"/>
  <rect x="572" y="38" width="38" height="20" rx="5" fill="none" stroke="{text}" stroke-width="2.2"/>
  <rect x="576" y="42" width="26" height="12" rx="2.5" fill="{text}"/>

  <circle cx="56" cy="116" r="22" fill="{surf}" stroke="{border}" stroke-width="1.2"/>
  <path d="M49 109l14 14M63 109l-14 14" stroke="{sub}" stroke-width="2.4" stroke-linecap="round"/>
  <text x="330" y="124" text-anchor="middle" font-family="{FONT}" font-size="23" font-weight="600" fill="{text}">Lumetto Pro</text>
  <line x1="0" y1="154" x2="660" y2="154" stroke="{border}" stroke-width="1"/>

  <g transform="translate(34, 182) scale(1.45)" fill="none" stroke="{accent}" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
    <path d="M12 10V4M4.93 10.93l1.41 1.41M19.07 10.93l-1.41 1.41M2 18h20M8 18a4 4 0 0 1 8 0"/>
  </g>
  <text x="80" y="213" font-family="{FONT}" font-size="31" font-weight="700" letter-spacing="-0.6" fill="{text}">Lumetto Pro</text>
  <text x="34" y="250" font-family="{FONT}" font-size="18.5" fill="{muted}">Automation for scheduling, Busy Mirroring, Markdown vaults,</text>
  <text x="34" y="276" font-family="{FONT}" font-size="18.5" fill="{muted}">and BYOK AI. Calendar, Reminders, Trello, Quick Capture,</text>
  <text x="34" y="302" font-family="{FONT}" font-size="18.5" fill="{muted}">and Self-Hosted mode stay free.</text>

  {''.join(feat_svg)}
  {''.join(plan_svg)}

  <rect x="34" y="1142" width="592" height="72" rx="16" fill="{accent}"/>
  <text x="330" y="1186" text-anchor="middle" font-family="{FONT}" font-size="24" font-weight="700" fill="{accent_ink}">{html.escape(cta_label)}</text>

  {disc_svg}

  <text x="150" y="1358" text-anchor="middle" font-family="{FONT}" font-size="16" font-weight="500" fill="{sub}">Restore Purchases</text>
  <text x="348" y="1358" text-anchor="middle" font-family="{FONT}" font-size="16" font-weight="500" fill="{sub}">Privacy Policy</text>
  <text x="514" y="1358" text-anchor="middle" font-family="{FONT}" font-size="16" font-weight="500" fill="{sub}">Terms of Use</text>

  <rect x="232" y="1404" width="196" height="8" rx="4" fill="{text}" opacity="0.28"/>
</svg>"""


def _render_iap_review(selected: str, out_png: Path, tmp: Path, tag: str) -> None:
    raw_png = tmp / f"{tag}_raw.png"
    _render_svg_png(_iap_paywall_svg(selected), raw_png, 1320, 2868, tmp, tag, scale=1)
    if Image is not None:
        with Image.open(raw_png) as im:
            im.convert("RGB").save(out_png, "PNG", optimize=True)
        return
    _run(["magick", str(raw_png), "-background", "#171614", "-alpha", "remove", "-alpha", "off", "-strip", f"PNG24:{out_png}"])


def _header_backdrop_svg(width: int, height: int, safe_box: tuple[int, int, int, int]) -> str:
    """Atmospheric Evening Brass backdrop with subtle calendar grid & warm lamp glow."""
    sx, sy, sw, sh = safe_box
    cx = sx + sw / 2
    cy = sy + sh / 2
    grid_lines = []
    step_x = max(140, int(width / 22))
    step_y = max(120, int(height / 14))
    offset_x = int(cx) % step_x
    offset_y = int(cy) % step_y
    for x in range(offset_x, width, step_x):
        grid_lines.append(f'<line x1="{x}" y1="0" x2="{x}" y2="{height}" stroke="#d49a3a" stroke-opacity="0.065" stroke-width="2"/>')
    for y in range(offset_y, height, step_y):
        grid_lines.append(f'<line x1="0" y1="{y}" x2="{width}" y2="{y}" stroke="#d49a3a" stroke-opacity="0.055" stroke-width="2"/>')

    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="{width}" height="{height}">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#1c1813"/>
      <stop offset="52%" stop-color="#13110e"/>
      <stop offset="100%" stop-color="#0c0b09"/>
    </linearGradient>
    <radialGradient id="lamp" cx="{cx / width:.4f}" cy="{cy / height:.4f}" r="0.46">
      <stop offset="0%" stop-color="#dfa03a" stop-opacity="0.24"/>
      <stop offset="48%" stop-color="#c9892a" stop-opacity="0.09"/>
      <stop offset="100%" stop-color="#13110e" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="gridMaskGrad" cx="{cx / width:.4f}" cy="{cy / height:.4f}" r="0.54">
      <stop offset="0%" stop-color="#ffffff" stop-opacity="1"/>
      <stop offset="72%" stop-color="#ffffff" stop-opacity="0.45"/>
      <stop offset="100%" stop-color="#ffffff" stop-opacity="0"/>
    </radialGradient>
    <mask id="gridMask"><rect width="{width}" height="{height}" fill="url(#gridMaskGrad)"/></mask>
    <linearGradient id="nowLine" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0%" stop-color="#dfa03a" stop-opacity="0"/>
      <stop offset="22%" stop-color="#dfa03a" stop-opacity="0.32"/>
      <stop offset="50%" stop-color="#dfa03a" stop-opacity="0.62"/>
      <stop offset="78%" stop-color="#dfa03a" stop-opacity="0.32"/>
      <stop offset="100%" stop-color="#dfa03a" stop-opacity="0"/>
    </linearGradient>
  </defs>
  <rect width="{width}" height="{height}" fill="url(#bg)"/>
  <g mask="url(#gridMask)">{''.join(grid_lines)}</g>
  <rect width="{width}" height="{height}" fill="url(#lamp)"/>
  <rect x="0" y="{cy - 1.5:.1f}" width="{width}" height="3" fill="url(#nowLine)"/>
</svg>"""


def _make_phone_rgba(screen_png: Path, target_h: int, accent_rim: bool = False) -> "Image.Image":
    """Return a crisp rounded iPhone RGBA bezel scaled to `target_h`."""
    w = int(round(target_h * 760 / 1560))
    pad = max(6, int(round(target_h * 34 / 1560)))
    outer_r = max(14, int(round(target_h * 112 / 1560)))
    inner_r = max(10, int(round(target_h * 84 / 1560)))
    rim_w = max(2, int(round(target_h * 6 / 1560)))
    phone = Image.new("RGBA", (w, target_h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(phone)
    rim_col = (196, 152, 74, 215) if accent_rim else (84, 77, 67, 255)
    draw.rounded_rectangle([1, 1, w - 2, target_h - 2], radius=outer_r, fill=(22, 20, 18, 255), outline=rim_col, width=rim_w)
    scr_w, scr_h = w - pad * 2, target_h - pad * 2
    with Image.open(screen_png) as im:
        scr = ImageOps.fit(im.convert("RGBA"), (scr_w, scr_h), method=Image.Resampling.LANCZOS)
    scr.putalpha(_rounded_mask(scr_w, scr_h, inner_r))
    phone.alpha_composite(scr, (pad, pad))
    return phone


def _render_header_asset(
    platform: str,
    out_png: Path,
    width: int,
    height: int,
    safe_box: tuple[int, int, int, int],
    mac_screen_png: Path,
    ios_screens: dict[str, Path],
    tmp: Path,
    tag: str,
) -> None:
    """Render an App Store Connect Header / Universal / Search Results creative asset."""
    if Image is None:
        raise RuntimeError("Pillow is required to render App Store Connect header & search assets.")
    bg_png = tmp / f"{tag}_bg.png"
    _render_svg_png(_header_backdrop_svg(width, height, safe_box), bg_png, width, height, tmp, f"{tag}_bg")
    with Image.open(bg_png) as bg_im:
        canvas = bg_im.convert("RGBA")

    sx, sy, sw, sh = safe_box
    cx = sx + sw // 2
    cy = sy + sh // 2

    if platform == "mac":
        max_w = int(sw * 0.92)
        max_h = int(sh * 0.92)
        with Image.open(mac_screen_png) as im:
            win = ImageOps.contain(im.convert("RGBA"), (max_w, max_h), method=Image.Resampling.LANCZOS)
        win.putalpha(_rounded_mask(win.width, win.height, max(12, int(win.width * 0.016))))
        _paste_with_shadow(canvas, win, cx - win.width // 2, cy - win.height // 2, blur=28, offset_y=22, opacity=0.55)
    else:
        side_scale = 0.84
        ratio = sw / sh
        offset_ratio = 0.94 if ratio >= 1.5 else 0.78
        phone_ar = 760 / 1560
        # Compute largest center phone height whose 3-phone bounding box stays strictly inside safe_box.
        unit_group_w = (2 * offset_ratio + side_scale) * phone_ar
        hc = int(min((sh * 0.90), (sw * 0.90) / unit_group_w))
        hs = int(round(hc * side_scale))
        wc = int(round(hc * phone_ar))
        dx = int(round(wc * offset_ratio))

        left_phone = _make_phone_rgba(ios_screens["paper"], hs, accent_rim=False)
        right_phone = _make_phone_rgba(ios_screens["vault"], hs, accent_rim=False)
        center_phone = _make_phone_rgba(ios_screens["today"], hc, accent_rim=True)

        _paste_with_shadow(canvas, left_phone, cx - dx - left_phone.width // 2, cy - left_phone.height // 2 + int(hc * 0.02), blur=22, offset_y=18, opacity=0.45)
        _paste_with_shadow(canvas, right_phone, cx + dx - right_phone.width // 2, cy - right_phone.height // 2 + int(hc * 0.02), blur=22, offset_y=18, opacity=0.45)
        _paste_with_shadow(canvas, center_phone, cx - center_phone.width // 2, cy - center_phone.height // 2, blur=28, offset_y=22, opacity=0.58)

    canvas.convert("RGB").save(out_png, "PNG", optimize=True)


def _duo_inner_screen_svg(theme: str, variant: str) -> str:
    """Crisp 1338x1902 vector render of Lumetto unfolded on the 7.6-inch iPhone Duo inner display."""
    is_dark = theme == "dark"
    if is_dark:
        bg = "#171614"
        surf = "#211f1c"
        surf_alt = "#282520"
        border = "#322e27"
        border_hi = "#4a4338"
        text = "#ede8df"
        sub = "#c5bcb0"
        muted = "#9b9182"
        accent = "#d49a3a"
        accent_ink = "#171614"
        work_bg, work_bd, work_tx = "#352121", "#c76565", "#f2c2c2"
        pers_bg, pers_bd, pers_tx = "#1f2e25", "#6ba07d", "#b4dfc2"
        rem_bg, rem_bd, rem_tx = "#1c2836", "#6f9fcf", "#b5d2f0"
        tr_bg, tr_bd, tr_tx = "#302617", "#d49a3a", "#f3d79e"
        grid = "#26221d"
        hatch_col = "rgba(212,154,58,0.14)"
        fold_shade = "rgba(0,0,0,0.38)"
    else:
        bg = "#f6f3ee"
        surf = "#fffdf9"
        surf_alt = "#f0ebe2"
        border = "#ddd5c7"
        border_hi = "#c7bca9"
        text = "#1c1915"
        sub = "#4e473e"
        muted = "#70685c"
        accent = "#1e6f68"
        accent_ink = "#faf8f4"
        work_bg, work_bd, work_tx = "#f9e7e7", "#c76565", "#7a2c2c"
        pers_bg, pers_bd, pers_tx = "#e4f2e8", "#4f8d65", "#225736"
        rem_bg, rem_bd, rem_tx = "#e5eef7", "#5084b8", "#214b76"
        tr_bg, tr_bd, tr_tx = "#f7eee0", "#b88124", "#6e4b0e"
        grid = "#e6dfd3"
        hatch_col = "rgba(30,111,104,0.11)"
        fold_shade = "rgba(60,50,35,0.10)"

    active_tab = {"today_split": 0, "week7": 1, "vault_split": 3, "mirror_split": 0, "ai_split": 0}.get(variant, 0)
    tabs_y = 1806
    tab_items = [("Today", 167), ("Calendar", 502), ("Tasks", 836), ("Vault", 1170)]
    tab_svg = "".join(
        f'<text x="{tx}" y="{tabs_y + 40}" text-anchor="middle" font-family="{FONT}" font-size="22" '
        f'font-weight="{"700" if idx == active_tab else "600"}" fill="{accent if idx == active_tab else muted}">{lbl}</text>'
        for idx, (lbl, tx) in enumerate(tab_items)
    )

    def event_card(x: float, y: float, w: float, h: float, title: str, tstr: str, fill: str, stroke: str, ink: str, dashed: bool = False, small: bool = False) -> str:
        dash = ' stroke-dasharray="8 5"' if dashed else ""
        fs = 15 if small else 20
        ts = 12 if small else 15
        parts = [
            f'<rect x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h:.1f}" rx="12" fill="{fill}" stroke="{stroke}" stroke-opacity="0.82" stroke-width="1.5"{dash}/>',
            f'<text x="{x + 12:.1f}" y="{y + (24 if small else 30):.1f}" font-family="{FONT}" font-size="{fs}" font-weight="700" fill="{ink}">{html.escape(title)}</text>',
        ]
        if h >= 52 and tstr:
            parts.append(
                f'<text x="{x + 12:.1f}" y="{y + (44 if small else 55):.1f}" font-family="{MONO}" font-size="{ts}" fill="{ink}" opacity="0.84">{html.escape(tstr)}</text>'
            )
        return "".join(parts)

    if variant == "week7":
        gx, cw, top_y, hh = 82, 174, 286, 134
        days = [("SUN", "20"), ("MON", "21"), ("TUE", "22"), ("WED", "23"), ("THU", "24"), ("FRI", "25"), ("SAT", "26")]
        hdr_els = []
        for i, (dow, num) in enumerate(days):
            cx = gx + i * cw + cw / 2
            is_today = i == 6
            if i > 0:
                hdr_els.append(f'<line x1="{gx + i * cw}" y1="168" x2="{gx + i * cw}" y2="1770" stroke="{border}" stroke-width="1.2"/>')
            hdr_els.append(f'<text x="{cx:.1f}" y="198" text-anchor="middle" font-family="{FONT}" font-size="16" font-weight="700" fill="{accent if is_today else muted}">{dow}</text>')
            if is_today:
                hdr_els.append(f'<rect x="{cx - 28:.1f}" y="208" width="56" height="40" rx="20" fill="{accent}"/>')
                hdr_els.append(f'<text x="{cx:.1f}" y="236" text-anchor="middle" font-family="{FONT}" font-size="22" font-weight="700" fill="{accent_ink}">{num}</text>')
            else:
                hdr_els.append(f'<text x="{cx:.1f}" y="236" text-anchor="middle" font-family="{FONT}" font-size="22" font-weight="600" fill="{sub}">{num}</text>')

        grid_els = []
        for h_i, lbl in enumerate(["8a", "9a", "10a", "11a", "12p", "1p", "2p", "3p", "4p", "5p", "6p"]):
            yy = top_y + 52 + h_i * hh
            grid_els.append(f'<line x1="{gx}" y1="{yy}" x2="1300" y2="{yy}" stroke="{grid}" stroke-width="1.4"/>')
            grid_els.append(f'<text x="{gx - 12}" y="{yy + 6}" text-anchor="end" font-family="{MONO}" font-size="16" fill="{muted}">{lbl}</text>')

        def wk_ev(di: int, sh: float, dh: float, title: str, tstr: str, f: str, s: str, ink: str, dashed: bool = False) -> str:
            return event_card(gx + di * cw + 6, top_y + 52 + (sh - 8.0) * hh + 3, cw - 12, max(62.0, dh * hh - 6), title, tstr, f, s, ink, dashed=dashed, small=True)

        evs = [
            f'<rect x="{gx + cw + 6}" y="{top_y + 8}" width="{cw * 3 - 12}" height="34" rx="10" fill="{pers_bg}" stroke="{pers_bd}" stroke-width="1.4"/>'
            f'<text x="{gx + cw + 20}" y="{top_y + 31}" font-family="{FONT}" font-size="16" font-weight="600" fill="{pers_tx}">Product Design Sprint</text>',
            wk_ev(0, 10.0, 1.5, "Brunch w/ Sam", "10:00a", pers_bg, pers_bd, pers_tx),
            wk_ev(1, 9.0, 1.0, "Design critique", "9:00a", work_bg, work_bd, work_tx),
            wk_ev(1, 11.0, 1.5, "Write Q2 spec", "Trello", tr_bg, tr_bd, tr_tx),
            wk_ev(1, 14.5, 1.5, "Release notes", "Focus", rem_bg, rem_bd, rem_tx),
            wk_ev(2, 9.5, 1.0, "Weekly plan", "9:30a", work_bg, work_bd, work_tx),
            wk_ev(2, 12.0, 1.0, "Lunch w/ Marco", "12:00p", pers_bg, pers_bd, pers_tx),
            wk_ev(2, 15.0, 1.0, "Busy", "Mirrored", "url(#duoHatch)", accent, text),
            wk_ev(3, 8.75, 1.5, "Deep writing", "Trello", tr_bg, tr_bd, tr_tx),
            wk_ev(3, 11.5, 1.0, "Team demo", "11:30a", work_bg, work_bd, work_tx),
            wk_ev(3, 14.0, 1.25, "Onboarding", "Zoom", work_bg, work_bd, work_tx),
            wk_ev(4, 9.0, 1.0, "Design review", "Prep note", work_bg, work_bd, work_tx),
            wk_ev(4, 11.0, 1.25, "v1.0 checklist", "Trello", tr_bg, tr_bd, tr_tx),
            wk_ev(4, 15.0, 1.0, "Gym", "3:00p", pers_bg, pers_bd, pers_tx),
            wk_ev(5, 9.5, 1.5, "Weekly review", "9:30a", rem_bg, rem_bd, rem_tx),
            wk_ev(5, 13.0, 1.0, "Coffee", "Personal", pers_bg, pers_bd, pers_tx),
            wk_ev(5, 14.5, 1.0, "Book trains", "Proposed", tr_bg, accent, tr_tx, dashed=True),
            wk_ev(6, 9.0, 1.0, "Morning plan", "9:00a", work_bg, work_bd, work_tx),
            wk_ev(6, 10.5, 1.5, "Write Q2 spec", "Auto-chunk", tr_bg, accent, tr_tx, dashed=True),
            wk_ev(6, 13.5, 1.0, "Dentist", "1:30p", pers_bg, pers_bd, pers_tx),
        ]
        now_y = top_y + 52 + (10.2 - 8.0) * hh
        body_svg = f"""
  <rect x="0" y="64" width="1338" height="92" fill="{surf}"/>
  <line x1="0" y1="156" x2="1338" y2="156" stroke="{border}" stroke-width="1.5"/>
  <text x="36" y="122" font-family="{FONT}" font-size="30" font-weight="700" fill="{text}">Dec 20 &#8211; 26</text>
  <rect x="479" y="84" width="380" height="52" rx="14" fill="{surf_alt}" stroke="{border}" stroke-width="1.4"/>
  <rect x="606" y="90" width="126" height="40" rx="10" fill="{surf}" stroke="{border_hi}" stroke-width="1"/>
  <text x="542" y="118" text-anchor="middle" font-family="{FONT}" font-size="19" font-weight="600" fill="{muted}">3 Days</text>
  <text x="669" y="118" text-anchor="middle" font-family="{FONT}" font-size="19" font-weight="700" fill="{text}">7 Days</text>
  <text x="796" y="118" text-anchor="middle" font-family="{FONT}" font-size="19" font-weight="600" fill="{muted}">Agenda</text>
  <rect x="1190" y="86" width="112" height="48" rx="24" fill="{accent}"/>
  <text x="1246" y="118" text-anchor="middle" font-family="{FONT}" font-size="20" font-weight="700" fill="{accent_ink}">+ New</text>
  <rect x="{gx + 6 * cw}" y="264" width="{cw}" height="1506" fill="{surf}" fill-opacity="0.55"/>
  <line x1="0" y1="{top_y}" x2="1338" y2="{top_y}" stroke="{border}" stroke-width="1.4"/>
  <line x1="0" y1="{top_y + 52}" x2="1338" y2="{top_y + 52}" stroke="{border}" stroke-width="1.4"/>
  {''.join(hdr_els)}
  {''.join(grid_els)}
  {''.join(evs)}
  <line x1="{gx + 6 * cw}" y1="{now_y:.1f}" x2="1300" y2="{now_y:.1f}" stroke="{accent}" stroke-width="3"/>
  <circle cx="{gx + 6 * cw}" cy="{now_y:.1f}" r="7" fill="{accent}"/>"""
        fold_opacity = "0.28"
    elif variant == "vault_split":
        folders = [("Meeting Notes", "18"), ("Product Specs", "9"), ("Daily Notes", "42"), ("Architecture", "6")]
        folder_svg = []
        fy = 540
        for name, cnt in folders:
            folder_svg.append(f'<rect x="34" y="{fy}" width="598" height="66" rx="14" fill="{surf}" stroke="{border}" stroke-width="1.2"/>')
            folder_svg.append(f'<rect x="56" y="{fy + 22}" width="24" height="20" rx="4" fill="{accent}" fill-opacity="0.22" stroke="{accent}" stroke-width="1.6"/>')
            folder_svg.append(f'<text x="96" y="{fy + 40}" font-family="{FONT}" font-size="21" font-weight="600" fill="{text}">{name}</text>')
            folder_svg.append(f'<text x="606" y="{fy + 40}" text-anchor="end" font-family="{MONO}" font-size="18" fill="{muted}">{cnt}</text>')
            fy += 78
        notes = [
            ("Design review", "Meeting Notes &#183; Dec 26", True),
            ("Q2 Roadmap draft", "Product Specs &#183; Dec 24", False),
            ("CloudKit Launch Checklist", "Architecture &#183; Dec 22", False),
            ("Weekly retro notes", "Daily Notes &#183; Dec 20", False),
        ]
        note_svg = []
        ny = 936
        for ntitle, nmeta, sel in notes:
            note_svg.append(f'<rect x="34" y="{ny}" width="598" height="88" rx="14" fill="{accent if sel else surf}" fill-opacity="{"0.16" if sel else "1"}" stroke="{accent if sel else border}" stroke-width="{"1.8" if sel else "1.2"}"/>')
            note_svg.append(f'<text x="58" y="{ny + 36}" font-family="{FONT}" font-size="21" font-weight="700" fill="{text}">{ntitle}</text>')
            note_svg.append(f'<text x="58" y="{ny + 66}" font-family="{MONO}" font-size="15.5" fill="{accent if sel else muted}">{nmeta}</text>')
            ny += 102
        body_svg = f"""
  <rect x="0" y="64" width="1338" height="86" fill="{surf}"/>
  <line x1="0" y1="150" x2="1338" y2="150" stroke="{border}" stroke-width="1.5"/>
  <text x="38" y="120" font-family="{FONT}" font-size="30" font-weight="700" fill="{text}">Obsidian Vault</text>
  <rect x="520" y="84" width="112" height="44" rx="12" fill="{surf_alt}" stroke="{border}" stroke-width="1.2"/>
  <text x="576" y="113" text-anchor="middle" font-family="{FONT}" font-size="17" font-weight="600" fill="{sub}">Folder</text>
  <text x="706" y="118" font-family="{MONO}" font-size="18" fill="{muted}">Meeting Notes/Design review.md</text>
  <rect x="1116" y="84" width="184" height="44" rx="12" fill="{surf_alt}" stroke="{border}" stroke-width="1.2"/>
  <text x="1208" y="113" text-anchor="middle" font-family="{FONT}" font-size="17" font-weight="600" fill="{accent}">Open in Obsidian</text>

  <rect x="34" y="182" width="598" height="58" rx="16" fill="{surf}" stroke="{border}" stroke-width="1.4"/>
  <text x="60" y="218" font-family="{FONT}" font-size="20" fill="{muted}">Search your Markdown vault&#8230;</text>

  <text x="38" y="286" font-family="{FONT}" font-size="16" font-weight="700" letter-spacing="1" fill="{muted}">PINNED</text>
  <rect x="34" y="302" width="598" height="92" rx="14" fill="{surf}" stroke="{accent}" stroke-width="1.6"/>
  <text x="58" y="340" font-family="{FONT}" font-size="21" font-weight="700" fill="{text}">Design review</text>
  <text x="58" y="370" font-family="{MONO}" font-size="15.5" fill="{accent}">Meeting Notes &#183; Linked to Sat 9:00 AM</text>
  <rect x="34" y="406" width="598" height="72" rx="14" fill="{surf}" stroke="{border}" stroke-width="1.2"/>
  <text x="58" y="450" font-family="{FONT}" font-size="20" font-weight="600" fill="{text}">v1.0 App Store Launch Plan</text>

  <text x="38" y="522" font-family="{FONT}" font-size="16" font-weight="700" letter-spacing="1" fill="{muted}">FOLDERS</text>
  {''.join(folder_svg)}
  <text x="38" y="916" font-family="{FONT}" font-size="16" font-weight="700" letter-spacing="1" fill="{muted}">NOTES</text>
  {''.join(note_svg)}

  <rect x="704" y="182" width="596" height="1540" rx="22" fill="{surf}" stroke="{border}" stroke-width="1.4"/>
  <rect x="740" y="218" width="96" height="28" rx="14" fill="{surf_alt}" stroke="{border_hi}" stroke-width="1"/>
  <text x="788" y="238" text-anchor="middle" font-family="{FONT}" font-size="13" font-weight="700" fill="{accent}">PINNED</text>
  <text x="740" y="302" font-family="{FONT}" font-size="38" font-weight="700" fill="{text}">Design review</text>
  <text x="740" y="338" font-family="{MONO}" font-size="17" fill="{muted}">Sat, Dec 26 &#183; 9:00 &#8211; 10:00 AM &#183; With Marco</text>
  <line x1="740" y1="366" x2="1264" y2="366" stroke="{border}" stroke-width="1.4"/>

  <rect x="740" y="396" width="524" height="264" rx="18" fill="{surf_alt}" stroke="{border}" stroke-width="1.2"/>
  <text x="768" y="434" font-family="{FONT}" font-size="15" font-weight="700" letter-spacing="0.8" fill="{accent}">ACTION ITEMS &#183; TAP + TO PROMOTE</text>
  <text x="768" y="484" font-family="{FONT}" font-size="21" fill="{text}">Confirm iPhone Duo split ratios</text>
  <circle cx="1226" cy="476" r="18" fill="none" stroke="{accent}" stroke-width="2"/><text x="1226" y="483" text-anchor="middle" font-family="{FONT}" font-size="22" fill="{accent}">+</text>
  <line x1="768" y1="510" x2="1244" y2="510" stroke="{border}" stroke-width="1"/>
  <text x="768" y="556" font-family="{FONT}" font-size="21" fill="{text}">Upload 7.6&quot; and 5.4&quot; screenshots</text>
  <circle cx="1226" cy="548" r="18" fill="none" stroke="{accent}" stroke-width="2"/><text x="1226" y="555" text-anchor="middle" font-family="{FONT}" font-size="22" fill="{accent}">+</text>
  <line x1="768" y1="582" x2="1244" y2="582" stroke="{border}" stroke-width="1"/>
  <text x="768" y="626" font-family="{FONT}" font-size="21" fill="{text}">Verify CloudKit Production schema</text>
  <circle cx="1226" cy="618" r="18" fill="none" stroke="{accent}" stroke-width="2"/><text x="1226" y="625" text-anchor="middle" font-family="{FONT}" font-size="22" fill="{accent}">+</text>

  <text x="740" y="718" font-family="{FONT}" font-size="24" font-weight="700" fill="{text}">Agenda</text>
  <text x="740" y="762" font-family="{FONT}" font-size="21" fill="{sub}">1. Walk through unfolded Today + Tasks desk</text>
  <text x="740" y="800" font-family="{FONT}" font-size="21" fill="{sub}">2. Check 7-day Week view column spacing</text>
  <text x="740" y="838" font-family="{FONT}" font-size="21" fill="{sub}">3. Confirm Busy Mirroring strips titles &amp; notes</text>
  <text x="740" y="876" font-family="{FONT}" font-size="21" fill="{sub}">4. Review Paper, Brass, and Midnight contrast</text>

  <text x="740" y="950" font-family="{FONT}" font-size="24" font-weight="700" fill="{text}">Notes</text>
  <text x="740" y="994" font-family="{FONT}" font-size="20.5" fill="{sub}">Local Markdown files stay untouched in your</text>
  <text x="740" y="1028" font-family="{FONT}" font-size="20.5" fill="{sub}">iCloud Drive folder. Prep sheets are created</text>
  <text x="740" y="1062" font-family="{FONT}" font-size="20.5" fill="{sub}">with exclusive-create so existing notes are</text>
  <text x="740" y="1096" font-family="{FONT}" font-size="20.5" fill="{sub}">never overwritten.</text>

  <rect x="740" y="1160" width="524" height="128" rx="18" fill="{surf_alt}" stroke="{border_hi}" stroke-width="1.2"/>
  <text x="768" y="1202" font-family="{FONT}" font-size="16" font-weight="700" letter-spacing="0.8" fill="{muted}">LINKED EVENT</text>
  <rect x="768" y="1220" width="6" height="44" rx="3" fill="{work_bd}"/>
  <text x="788" y="1240" font-family="{FONT}" font-size="20" font-weight="700" fill="{text}">Design review</text>
  <text x="788" y="1264" font-family="{MONO}" font-size="15.5" fill="{muted}">Work Calendar &#183; Room 4A</text>"""
        fold_opacity = "0.52"
    else:
        # Left pane = Today day timeline (used by today_split, mirror_split, ai_split)
        gx, top_y, hh = 92, 316, 134
        grid_els = []
        for h_i, lbl in enumerate(["8 AM", "9", "10", "11", "12 PM", "1", "2", "3", "4", "5 PM"]):
            yy = top_y + h_i * hh
            grid_els.append(f'<line x1="{gx}" y1="{yy}" x2="636" y2="{yy}" stroke="{grid}" stroke-width="1.5"/>')
            grid_els.append(f'<text x="{gx - 14}" y="{yy + 6}" text-anchor="end" font-family="{MONO}" font-size="16" fill="{muted}">{lbl}</text>')

        is_mirror = variant == "mirror_split"
        is_ai = variant == "ai_split"
        left_events = [
            event_card(gx + 10, top_y + 1.0 * hh + 4, 524, 1.0 * hh - 8, "Design review", "9:00 \u2013 10:00 AM", work_bg, accent if is_ai else work_bd, work_tx),
            event_card(gx + 10, top_y + 2.5 * hh + 4, 524, 1.5 * hh - 8, "Write Q2 spec", "10:30 AM \u2013 12:00 PM", tr_bg, tr_bd, tr_tx),
            event_card(gx + 10, top_y + 4.5 * hh + 4, 524, 1.0 * hh - 8, "Lunch with Marco", "12:30 \u2013 1:30 PM", pers_bg, pers_bd, pers_tx),
            event_card(
                gx + 10, top_y + 6.5 * hh + 4, 256 if is_mirror else 524, 1.0 * hh - 8,
                "Dentist" if is_mirror else "Edit release notes",
                "2:30 PM" if is_mirror else "2:30 \u2013 3:30 PM",
                pers_bg if is_mirror else rem_bg, pers_bd if is_mirror else rem_bd, pers_tx if is_mirror else rem_tx,
            ),
            event_card(gx + 10, top_y + 8.0 * hh + 4, 524, 1.0 * hh - 8, "Gym session", "4:00 \u2013 5:00 PM", pers_bg, pers_bd, pers_tx),
        ]
        if is_mirror:
            left_events.append(event_card(gx + 278, top_y + 6.5 * hh + 4, 256, 1.0 * hh - 8, "Busy", "Work copy", "url(#duoHatch)", accent, text))

        now_y = top_y + 2.3 * hh
        week_days = [("S", "20"), ("M", "21"), ("T", "22"), ("W", "23"), ("T", "24"), ("F", "25"), ("S", "26")]
        strip_svg = []
        for idx, (dow, num) in enumerate(week_days):
            cx = 76 + idx * 86
            sel = idx == 6
            strip_svg.append(f'<text x="{cx}" y="196" text-anchor="middle" font-family="{FONT}" font-size="14" font-weight="600" fill="{muted}">{dow}</text>')
            if sel:
                strip_svg.append(f'<circle cx="{cx}" cy="238" r="24" fill="{accent}"/>')
                strip_svg.append(f'<text x="{cx}" y="246" text-anchor="middle" font-family="{FONT}" font-size="21" font-weight="700" fill="{accent_ink}">{num}</text>')
            else:
                strip_svg.append(f'<text x="{cx}" y="246" text-anchor="middle" font-family="{FONT}" font-size="21" font-weight="600" fill="{sub}">{num}</text>')

        if variant == "mirror_split":
            right_pane = f"""
  <rect x="669" y="150" width="669" height="86" fill="{surf}"/>
  <line x1="669" y1="236" x2="1338" y2="236" stroke="{border}" stroke-width="1.2"/>
  <text x="706" y="203" font-family="{FONT}" font-size="26" font-weight="700" fill="{text}">Busy Mirroring</text>
  <text x="706" y="294" font-family="{FONT}" font-size="16" font-weight="700" letter-spacing="1" fill="{muted}">PRIVACY RULES</text>
  <rect x="704" y="312" width="596" height="82" rx="16" fill="{surf}" stroke="{border}" stroke-width="1.4"/>
  <text x="732" y="361" font-family="{FONT}" font-size="22" font-weight="600" fill="{text}">Mirror Personal &#8594; Work as &#8220;Busy&#8221;</text>
  <rect x="1210" y="335" width="64" height="36" rx="18" fill="{accent}"/><circle cx="1256" cy="353" r="13" fill="{accent_ink}"/>
  <rect x="704" y="410" width="596" height="82" rx="16" fill="{surf}" stroke="{border}" stroke-width="1.4"/>
  <text x="732" y="459" font-family="{FONT}" font-size="22" font-weight="600" fill="{text}">Limit to work hours (9 AM &#8211; 4 PM)</text>
  <rect x="1210" y="433" width="64" height="36" rx="18" fill="{accent}"/><circle cx="1256" cy="451" r="13" fill="{accent_ink}"/>
  <rect x="704" y="508" width="596" height="82" rx="16" fill="{surf}" stroke="{border}" stroke-width="1.4"/>
  <text x="732" y="557" font-family="{FONT}" font-size="22" font-weight="600" fill="{text}">Block title</text>
  <text x="1272" y="557" text-anchor="end" font-family="{MONO}" font-size="21" fill="{sub}">Busy</text>

  <text x="706" y="654" font-family="{FONT}" font-size="16" font-weight="700" letter-spacing="1" fill="{muted}">LIVE PREVIEW</text>
  <rect x="704" y="672" width="596" height="148" rx="18" fill="{pers_bg}" stroke="{pers_bd}" stroke-width="1.6"/>
  <text x="734" y="712" font-family="{MONO}" font-size="16" font-weight="600" fill="{pers_tx}">SAT 2:30 &#8211; 3:30 PM &#183; PERSONAL</text>
  <text x="734" y="754" font-family="{FONT}" font-size="26" font-weight="700" fill="{pers_tx}">Dentist appointment</text>
  <text x="734" y="790" font-family="{FONT}" font-size="19" fill="{pers_tx}" opacity="0.86">Dr. Alvarez, Suite 300</text>

  <rect x="704" y="846" width="596" height="148" rx="18" fill="url(#duoHatch)" stroke="{accent}" stroke-width="1.8"/>
  <text x="734" y="886" font-family="{MONO}" font-size="16" font-weight="600" fill="{accent}">SAT 2:30 &#8211; 3:30 PM &#183; WORK COPY</text>
  <text x="734" y="928" font-family="{FONT}" font-size="26" font-weight="700" fill="{text}">Busy</text>
  <text x="734" y="964" font-family="{FONT}" font-size="19" fill="{muted}">Title, location, and notes stripped</text>

  <rect x="704" y="1032" width="596" height="148" rx="18" fill="{surf}" stroke="{border}" stroke-width="1.4"/>
  <text x="734" y="1074" font-family="{FONT}" font-size="18" font-weight="700" fill="{text}">Smart Slots ready</text>
  <text x="734" y="1110" font-family="{FONT}" font-size="19" fill="{sub}">2 open focus windows found after</text>
  <text x="734" y="1142" font-family="{FONT}" font-size="19" fill="{sub}">blocking mirrored personal events.</text>

  <rect x="704" y="1668" width="286" height="72" rx="18" fill="{surf}" stroke="{border_hi}" stroke-width="1.4"/>
  <text x="847" y="1712" text-anchor="middle" font-family="{FONT}" font-size="22" font-weight="600" fill="{text}">Preview</text>
  <rect x="1014" y="1668" width="286" height="72" rx="18" fill="{accent}"/>
  <text x="1157" y="1712" text-anchor="middle" font-family="{FONT}" font-size="22" font-weight="700" fill="{accent_ink}">Sync Now</text>"""
        elif variant == "ai_split":
            right_pane = f"""
  <rect x="669" y="150" width="669" height="86" fill="{surf}"/>
  <line x1="669" y1="236" x2="1338" y2="236" stroke="{border}" stroke-width="1.2"/>
  <text x="706" y="203" font-family="{FONT}" font-size="26" font-weight="700" fill="{text}">BYOK AI Prep</text>
  <rect x="1170" y="175" width="130" height="36" rx="18" fill="{surf_alt}" stroke="{accent}" stroke-width="1.2"/>
  <text x="1235" y="199" text-anchor="middle" font-family="{FONT}" font-size="15" font-weight="700" fill="{accent}">Apple AI</text>

  <text x="706" y="294" font-family="{FONT}" font-size="16" font-weight="700" letter-spacing="1" fill="{muted}">PROVIDER</text>
  <rect x="704" y="312" width="138" height="48" rx="12" fill="{surf}" stroke="{accent}" stroke-width="1.6"/>
  <text x="773" y="343" text-anchor="middle" font-family="{FONT}" font-size="17" font-weight="700" fill="{text}">Apple AI</text>
  <rect x="854" y="312" width="138" height="48" rx="12" fill="{surf}" stroke="{border}" stroke-width="1.2"/>
  <text x="923" y="343" text-anchor="middle" font-family="{FONT}" font-size="17" fill="{sub}">OpenAI</text>
  <rect x="1004" y="312" width="146" height="48" rx="12" fill="{surf}" stroke="{border}" stroke-width="1.2"/>
  <text x="1077" y="343" text-anchor="middle" font-family="{FONT}" font-size="17" fill="{sub}">Anthropic</text>
  <rect x="1162" y="312" width="138" height="48" rx="12" fill="{surf}" stroke="{border}" stroke-width="1.2"/>
  <text x="1231" y="343" text-anchor="middle" font-family="{FONT}" font-size="17" fill="{sub}">Ollama</text>

  <rect x="704" y="394" width="596" height="580" rx="22" fill="{surf}" stroke="{border_hi}" stroke-width="1.4"/>
  <text x="740" y="442" font-family="{FONT}" font-size="15" font-weight="700" letter-spacing="1" fill="{accent}">DRAFT BRIEF &#183; DESIGN REVIEW</text>
  <text x="740" y="492" font-family="{FONT}" font-size="27" font-weight="700" fill="{text}">Ready for your 9:00 AM call</text>
  <line x1="740" y1="518" x2="1264" y2="518" stroke="{border}" stroke-width="1.2"/>
  <text x="740" y="566" font-family="{FONT}" font-size="20.5" fill="{sub}">&#8226; Reviewed 2 linked notes from Meeting Notes/</text>
  <text x="740" y="608" font-family="{FONT}" font-size="20.5" fill="{sub}">&#8226; Open task: finalize iPhone Duo split ratios</text>
  <text x="740" y="650" font-family="{FONT}" font-size="20.5" fill="{sub}">&#8226; Open task: upload 7.6&quot; &amp; 5.4&quot; screenshots</text>
  <text x="740" y="692" font-family="{FONT}" font-size="20.5" fill="{sub}">&#8226; Suggested question: ship 7-day grid default?</text>
  <rect x="740" y="746" width="524" height="106" rx="14" fill="{surf_alt}" stroke="{border}" stroke-width="1"/>
  <text x="766" y="790" font-family="{MONO}" font-size="16" fill="{accent}">Key stored in Apple Keychain</text>
  <text x="766" y="822" font-family="{FONT}" font-size="18" fill="{muted}">Zero Lumetto proxy servers or tracking.</text>
  <rect x="740" y="882" width="524" height="60" rx="14" fill="{accent}"/>
  <text x="1002" y="920" text-anchor="middle" font-family="{FONT}" font-size="21" font-weight="700" fill="{accent_ink}">Save New Prep Sheet to Vault</text>

  <rect x="704" y="1008" width="596" height="122" rx="18" fill="{surf}" stroke="{border}" stroke-width="1.2"/>
  <text x="736" y="1054" font-family="{FONT}" font-size="19" font-weight="600" fill="{text}">Ask about today&#8217;s schedule&#8230;</text>
  <text x="736" y="1094" font-family="{MONO}" font-size="15.5" fill="{muted}">Context: Dec 26 events + 4 tasks</text>"""
        else:
            groups = [
                ("OVERDUE &#183; 1", [
                    ("Send invoice to Marco", "Rem &#183; Yesterday", "#c76565", False),
                ]),
                ("DUE TODAY &#183; 3", [
                    ("Write Q2 product spec", "Trello &#183; Product", tr_bd, False),
                    ("Upload Duo screenshots", "Rem &#183; Launch", rem_bd, False),
                    ("Book train tickets", "Rem &#183; Personal", pers_bd, True),
                ]),
                ("UP NEXT &#183; 4", [
                    ("Review App Store metadata", "Trello &#183; Marketing", tr_bd, False),
                    ("Check CloudKit Prod schema", "Rem &#183; Engineering", rem_bd, False),
                    ("Renew domain SSL check", "Rem &#183; Tomorrow 9 AM", rem_bd, False),
                    ("Water balcony plants", "Rem &#183; Home", pers_bd, False),
                ]),
            ]
            task_els = []
            ty = 282
            for sec, rows in groups:
                task_els.append(f'<text x="706" y="{ty}" font-family="{FONT}" font-size="15.5" font-weight="700" letter-spacing="1" fill="{muted}">{sec}</text>')
                ty += 18
                for rtitle, rmeta, rcol, done in rows:
                    task_els.append(f'<rect x="704" y="{ty}" width="596" height="86" rx="16" fill="{surf}" stroke="{border}" stroke-width="1.3"/>')
                    if done:
                        task_els.append(f'<circle cx="742" cy="{ty + 43}" r="14" fill="{rcol}"/>')
                    else:
                        task_els.append(f'<circle cx="742" cy="{ty + 43}" r="14" fill="none" stroke="{rcol}" stroke-width="2.5"/>')
                    task_els.append(f'<text x="774" y="{ty + 37}" font-family="{FONT}" font-size="21" font-weight="600" fill="{muted if done else text}"{" text-decoration=\"line-through\"" if done else ""}>{rtitle}</text>')
                    task_els.append(f'<text x="774" y="{ty + 66}" font-family="{MONO}" font-size="15.5" fill="{muted}">{rmeta}</text>')
                    ty += 98
                ty += 22

            right_pane = f"""
  <rect x="669" y="150" width="669" height="86" fill="{surf}"/>
  <line x1="669" y1="236" x2="1338" y2="236" stroke="{border}" stroke-width="1.2"/>
  <text x="706" y="203" font-family="{FONT}" font-size="26" font-weight="700" fill="{text}">Tasks</text>
  <rect x="802" y="177" width="38" height="32" rx="16" fill="{surf_alt}"/>
  <text x="821" y="200" text-anchor="middle" font-family="{MONO}" font-size="17" font-weight="700" fill="{sub}">4</text>
  <rect x="1156" y="174" width="144" height="38" rx="19" fill="{surf_alt}" stroke="{accent}" stroke-width="1.2"/>
  <text x="1228" y="200" text-anchor="middle" font-family="{FONT}" font-size="16" font-weight="700" fill="{accent}">Organize</text>
  {''.join(task_els)}"""

        body_svg = f"""
  <rect x="0" y="64" width="1338" height="86" fill="{surf}"/>
  <line x1="0" y1="150" x2="1338" y2="150" stroke="{border}" stroke-width="1.5"/>
  <text x="38" y="120" font-family="{FONT}" font-size="30" font-weight="700" fill="{text}">Sat, Dec 26</text>
  <rect x="1188" y="84" width="114" height="46" rx="23" fill="{accent}"/>
  <text x="1245" y="115" text-anchor="middle" font-family="{FONT}" font-size="20" font-weight="700" fill="{accent_ink}">+ New</text>
  {''.join(strip_svg)}
  <line x1="0" y1="286" x2="669" y2="286" stroke="{border}" stroke-width="1.3"/>
  {''.join(grid_els)}
  {''.join(left_events)}
  <line x1="{gx}" y1="{now_y:.1f}" x2="636" y2="{now_y:.1f}" stroke="{accent}" stroke-width="3"/>
  <circle cx="{gx}" cy="{now_y:.1f}" r="7" fill="{accent}"/>
  {right_pane}"""
        fold_opacity = "0.52"

    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1338 1902" width="1338" height="1902">
  <defs>
    <pattern id="duoHatch" width="14" height="14" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">
      <rect width="14" height="14" fill="{surf}"/>
      <line x1="0" y1="0" x2="0" y2="14" stroke="{hatch_col}" stroke-width="6"/>
    </pattern>
    <linearGradient id="foldGrad" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0%" stop-color="#000000" stop-opacity="0"/>
      <stop offset="50%" stop-color="#000000" stop-opacity="{fold_opacity}"/>
      <stop offset="100%" stop-color="#000000" stop-opacity="0"/>
    </linearGradient>
  </defs>
  <rect width="1338" height="1902" fill="{bg}"/>
  <rect width="1338" height="64" fill="{surf}"/>
  <text x="46" y="42" font-family="{FONT}" font-size="22" font-weight="700" fill="{text}">9:41</text>
  <rect x="1248" y="24" width="44" height="22" rx="6" fill="none" stroke="{text}" stroke-width="2.2"/>
  <rect x="1252" y="28" width="32" height="14" rx="3" fill="{text}"/>
  {body_svg}
  <rect x="653" y="0" width="32" height="1902" fill="url(#foldGrad)" opacity="{"0.12" if variant == "week7" else "0.22"}"/>
  {"" if variant == "week7" else f'<line x1="669" y1="64" x2="669" y2="1776" stroke="{border}" stroke-width="1.6"/>'}
  <rect x="0" y="1776" width="1338" height="126" fill="{surf}"/>
  <line x1="0" y1="1776" x2="1338" y2="1776" stroke="{border}" stroke-width="1.5"/>
  {tab_svg}
  <rect x="524" y="1872" width="290" height="8" rx="4" fill="{text}" opacity="0.28"/>
</svg>"""


def _duo_outer_screen_svg(theme: str, slide_idx: int) -> str:
    """Crisp 699x1017 vector render sized natively for the 5.4-inch iPhone Duo cover display."""
    is_dark = theme == "dark"
    if is_dark:
        bg = "#171614"
        surf = "#211f1c"
        border = "#302c26"
        text = "#ede8df"
        sub = "#c2b9ab"
        muted = "#9a9082"
        accent = "#d49a3a"
        accent_ink = "#171614"
        work_bg, work_bd, work_tx = "#352121", "#c76565", "#f2c2c2"
        pers_bg, pers_bd, pers_tx = "#1f2e25", "#6ba07d", "#b4dfc2"
        rem_bg, rem_bd, rem_tx = "#1c2836", "#6f9fcf", "#b5d2f0"
        tr_bg, tr_bd, tr_tx = "#302617", "#d49a3a", "#f3d79e"
        grid = "#26221d"
        hatch_col = "rgba(212,154,58,0.14)"
    else:
        bg = "#f6f3ee"
        surf = "#fffdf9"
        border = "#ddd5c7"
        text = "#1c1915"
        sub = "#4e473e"
        muted = "#70685c"
        accent = "#1e6f68"
        accent_ink = "#faf8f4"
        work_bg, work_bd, work_tx = "#f9e7e7", "#c76565", "#7a2c2c"
        pers_bg, pers_bd, pers_tx = "#e4f2e8", "#4f8d65", "#225736"
        rem_bg, rem_bd, rem_tx = "#e5eef7", "#5084b8", "#214b76"
        tr_bg, tr_bd, tr_tx = "#f7eee0", "#b88124", "#6e4b0e"
        grid = "#e6dfd3"
        hatch_col = "rgba(30,111,104,0.11)"

    if slide_idx == 2:
        rows = [
            ("Write Q2 product spec", "Trello &#183; Due Today", tr_bd, False),
            ("Upload Duo screenshots", "Reminders &#183; Launch", rem_bd, False),
            ("Book train tickets", "Reminders &#183; Personal", pers_bd, True),
            ("Send invoice to Marco", "Reminders &#183; Overdue", "#c76565", False),
            ("Review metadata copy", "Trello &#183; Marketing", tr_bd, False),
            ("Check CloudKit schema", "Reminders &#183; Tomorrow", rem_bd, False),
        ]
        card_els = []
        cy = 236
        for rtitle, rmeta, rcol, done in rows:
            card_els.append(f'<rect x="28" y="{cy}" width="643" height="92" rx="18" fill="{surf}" stroke="{border}" stroke-width="1.5"/>')
            if done:
                card_els.append(f'<circle cx="68" cy="{cy + 46}" r="14" fill="{rcol}"/>')
            else:
                card_els.append(f'<circle cx="68" cy="{cy + 46}" r="14" fill="none" stroke="{rcol}" stroke-width="2.5"/>')
            card_els.append(f'<text x="102" y="{cy + 40}" font-family="{FONT}" font-size="22" font-weight="600" fill="{muted if done else text}"{" text-decoration=\"line-through\"" if done else ""}>{rtitle}</text>')
            card_els.append(f'<text x="102" y="{cy + 70}" font-family="{MONO}" font-size="16" fill="{muted}">{rmeta}</text>')
            cy += 108
        main_svg = f"""
  <text x="32" y="132" font-family="{FONT}" font-size="38" font-weight="700" fill="{text}">Tasks</text>
  <rect x="560" y="96" width="108" height="44" rx="22" fill="{accent}"/>
  <text x="614" y="125" text-anchor="middle" font-family="{FONT}" font-size="19" font-weight="700" fill="{accent_ink}">+ New</text>
  <rect x="28" y="162" width="643" height="48" rx="14" fill="{surf}" stroke="{border}" stroke-width="1.3"/>
  <rect x="34" y="168" width="206" height="36" rx="10" fill="{accent}" fill-opacity="0.16"/>
  <text x="137" y="193" text-anchor="middle" font-family="{FONT}" font-size="17" font-weight="700" fill="{accent}">All</text>
  <text x="350" y="193" text-anchor="middle" font-family="{FONT}" font-size="17" fill="{muted}">Reminders</text>
  <text x="560" y="193" text-anchor="middle" font-family="{FONT}" font-size="17" fill="{muted}">Trello</text>
  {''.join(card_els)}"""
        active_tab = 2
    else:
        gx, cw, top_y, hh = 76, 200, 266, 102
        grid_lines = []
        for idx, lbl in enumerate(["8a", "9a", "10a", "11a", "12p", "1p"]):
            y = top_y + idx * hh
            grid_lines.append(f'<line x1="{gx}" y1="{y}" x2="676" y2="{y}" stroke="{grid}" stroke-width="1.4"/>')
            grid_lines.append(f'<text x="{gx - 12}" y="{y + 6}" text-anchor="end" font-family="{MONO}" font-size="15" fill="{muted}">{lbl}</text>')

        def otile(ci: int, sh: float, dh: float, title: str, tstr: str, f: str, s: str, ink: str) -> str:
            x = gx + ci * cw + 6
            w = cw - 12
            y = top_y + (sh - 8.0) * hh + 3
            h = max(62.0, dh * hh - 6)
            return (
                f'<rect x="{x}" y="{y:.1f}" width="{w}" height="{h:.1f}" rx="14" fill="{f}" stroke="{s}" stroke-opacity="0.82" stroke-width="1.6"/>'
                f'<text x="{x + 14}" y="{y + 30:.1f}" font-family="{FONT}" font-size="18" font-weight="700" fill="{ink}">{html.escape(title)}</text>'
                f'<text x="{x + 14}" y="{y + 54:.1f}" font-family="{MONO}" font-size="14" fill="{ink}" opacity="0.84">{html.escape(tstr)}</text>'
            )

        tiles = [
            otile(0, 8.75, 1.0, "Design review", "8:45a", work_bg, work_bd, work_tx),
            otile(0, 10.25, 1.5, "Write Q2 spec", "10:15a", tr_bg, tr_bd, tr_tx),
            otile(1, 9.25, 1.0, "Weekly plan", "9:15a", work_bg, work_bd, work_tx),
            otile(1, 10.85, 0.95 if slide_idx in (3, 4) else 1.15, "Busy", "Mirrored", "url(#duoOuterHatch)" if slide_idx == 3 else surf, accent if slide_idx == 3 else border, text if slide_idx == 3 else muted),
            otile(2, 9.0, 1.5, "Deep writing", "9:00a", tr_bg, tr_bd, tr_tx),
            otile(2, 10.95 if slide_idx in (3, 4) else 11.5, 0.95 if slide_idx in (3, 4) else 1.0, "Team demo", "11:00a" if slide_idx in (3, 4) else "11:30a", work_bg, work_bd, work_tx),
        ]
        if slide_idx not in (3, 4):
            tiles.extend([
                otile(0, 12.25, 1.0, "Lunch", "12:15p", pers_bg, pers_bd, pers_tx),
                otile(1, 12.75, 0.9, "Dentist", "12:45p", pers_bg, pers_bd, pers_tx),
                otile(2, 12.75, 0.9, "Gym", "12:45p", pers_bg, pers_bd, pers_tx),
            ])
        extra = ""
        if slide_idx == 3:
            extra = (
                f'<rect x="0" y="692" width="699" height="206" fill="{bg}"/>'
                f'<rect x="28" y="704" width="643" height="176" rx="20" fill="{surf}" stroke="{accent}" stroke-width="1.8"/>'
                f'<text x="54" y="742" font-family="{FONT}" font-size="14" font-weight="700" letter-spacing="0.8" fill="{accent}">BUSY MIRRORING &#183; PERSONAL &#8594; WORK</text>'
                f'<text x="54" y="782" font-family="{FONT}" font-size="22" font-weight="700" fill="{text}">Titles &amp; notes stripped</text>'
                f'<text x="54" y="818" font-family="{FONT}" font-size="17" fill="{sub}">Dentist 2:45 PM &#8594; &#8220;Busy&#8221; on Work</text>'
                f'<text x="54" y="848" font-family="{FONT}" font-size="17" fill="{sub}">Limited to work hours (9 AM &#8211; 4 PM)</text>'
            )
        elif slide_idx == 4:
            extra = (
                f'<rect x="0" y="692" width="699" height="206" fill="{bg}"/>'
                f'<rect x="28" y="704" width="643" height="176" rx="20" fill="{surf}" stroke="{border}" stroke-width="1.6"/>'
                f'<text x="54" y="742" font-family="{FONT}" font-size="14" font-weight="700" letter-spacing="0.8" fill="{accent}">MEETING PREP &#183; BYOK AI</text>'
                f'<text x="54" y="782" font-family="{FONT}" font-size="22" font-weight="700" fill="{text}">Design review (Dec 26)</text>'
                f'<text x="54" y="818" font-family="{FONT}" font-size="17" fill="{sub}">&#8226; Confirm v1.0 Duo screenshots</text>'
                f'<text x="54" y="848" font-family="{FONT}" font-size="17" fill="{sub}">&#8226; Saved safely to Meeting Notes/</text>'
            )
        now_y = top_y + (10.15 - 8.0) * hh
        main_svg = f"""
  <text x="32" y="132" font-family="{FONT}" font-size="38" font-weight="700" letter-spacing="-1" fill="{text}">Dec 26 &#8211; 28</text>
  <rect x="560" y="96" width="108" height="44" rx="22" fill="{accent}"/>
  <text x="614" y="125" text-anchor="middle" font-family="{FONT}" font-size="19" font-weight="700" fill="{accent_ink}">+ New</text>
  <text x="176" y="182" text-anchor="middle" font-family="{FONT}" font-size="15" font-weight="700" fill="{accent}">SAT</text>
  <rect x="150" y="190" width="52" height="36" rx="18" fill="{accent}"/>
  <text x="176" y="216" text-anchor="middle" font-family="{FONT}" font-size="20" font-weight="700" fill="{accent_ink}">26</text>
  <text x="376" y="182" text-anchor="middle" font-family="{FONT}" font-size="15" font-weight="600" fill="{muted}">SUN</text>
  <text x="376" y="216" text-anchor="middle" font-family="{FONT}" font-size="20" font-weight="600" fill="{sub}">27</text>
  <text x="576" y="182" text-anchor="middle" font-family="{FONT}" font-size="15" font-weight="600" fill="{muted}">MON</text>
  <text x="576" y="216" text-anchor="middle" font-family="{FONT}" font-size="20" font-weight="600" fill="{sub}">28</text>
  <rect x="{gx + 4}" y="232" width="{cw * 2 - 8}" height="28" rx="8" fill="{pers_bg}" stroke="{pers_bd}" stroke-width="1.2"/>
  <text x="{gx + 16}" y="252" font-family="{FONT}" font-size="14" font-weight="600" fill="{pers_tx}">Product Design Sprint</text>
  <line x1="20" y1="{top_y}" x2="676" y2="{top_y}" stroke="{border}" stroke-width="1.4"/>
  <line x1="{gx + cw}" y1="168" x2="{gx + cw}" y2="886" stroke="{border}" stroke-width="1"/>
  <line x1="{gx + cw * 2}" y1="168" x2="{gx + cw * 2}" y2="886" stroke="{border}" stroke-width="1"/>
  {''.join(grid_lines)}
  {''.join(tiles)}
  <line x1="{gx}" y1="{now_y:.1f}" x2="676" y2="{now_y:.1f}" stroke="{accent}" stroke-width="3"/>
  <circle cx="{gx}" cy="{now_y:.1f}" r="7" fill="{accent}"/>
  {extra}"""
        active_tab = 1

    tab_items = [("Today", 92), ("Calendar", 262), ("Tasks", 436), ("Vault", 606)]
    tab_svg = "".join(
        f'<text x="{tx}" y="948" text-anchor="middle" font-family="{FONT}" font-size="18" '
        f'font-weight="{"700" if idx == active_tab else "600"}" fill="{accent if idx == active_tab else muted}">{lbl}</text>'
        for idx, (lbl, tx) in enumerate(tab_items)
    )

    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 699 1017" width="699" height="1017">
  <defs>
    <pattern id="duoOuterHatch" width="14" height="14" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">
      <rect width="14" height="14" fill="{surf}"/>
      <line x1="0" y1="0" x2="0" y2="14" stroke="{hatch_col}" stroke-width="6"/>
    </pattern>
  </defs>
  <rect width="699" height="1017" fill="{bg}"/>
  <text x="48" y="48" font-family="{FONT}" font-size="22" font-weight="700" fill="{text}">9:41</text>
  <rect x="266" y="22" width="166" height="40" rx="20" fill="#000000"/>
  <rect x="614" y="34" width="38" height="20" rx="5" fill="none" stroke="{text}" stroke-width="2.2"/>
  <rect x="618" y="38" width="26" height="12" rx="2.5" fill="{text}"/>
  {main_svg}
  <rect x="0" y="898" width="699" height="119" fill="{surf}"/>
  <line x1="0" y1="898" x2="699" y2="898" stroke="{border}" stroke-width="1.5"/>
  {tab_svg}
  <rect x="252" y="990" width="196" height="8" rx="4" fill="{text}" opacity="0.28"/>
</svg>"""


def _frame_appstore_duo_inner(screen_png: Path, out_png: Path, theme: str, headline: str, subcopy: str, tmp: Path, tag: str) -> None:
    if Image is None:
        raise RuntimeError("Pillow is required to frame iPhone Duo inner screenshots.")
    is_dark = theme == "dark"
    bg_a, bg_b = ("#1d1914", "#0e0d0b") if is_dark else ("#f8f4ed", "#eae2d5")
    glow = "#d89a38" if is_dark else "#1e6f68"
    ink = "#f2ece2" if is_dark else "#1c1915"
    sub = "#c5bcb0" if is_dark else "#524a3f"
    bezel_col = "#161513" if is_dark else "#23211e"
    rim_col = "#4c463d" if is_dark else "#565047"
    hinge_col = "#36312a" if is_dark else "#454038"

    sub_svg, sub_lines = _svg_text_lines(subcopy, 1003, 272, 38, sub, max_chars=52, line_height=52)
    bezel_y = 432 if sub_lines > 1 else 396
    scr_w, scr_h = 1560, 2218
    bezel_pad = 28
    bezel_w, bezel_h = scr_w + bezel_pad * 2, scr_h + bezel_pad * 2
    bezel_x = (2007 - bezel_w) // 2

    bg_svg = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 2007 2853" width="2007" height="2853">
  <defs>
    <linearGradient id="g" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="{bg_a}"/>
      <stop offset="100%" stop-color="{bg_b}"/>
    </linearGradient>
    <radialGradient id="gl" cx="50%" cy="62%" r="54%">
      <stop offset="0%" stop-color="{glow}" stop-opacity="0.18"/>
      <stop offset="100%" stop-color="{glow}" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <rect width="2007" height="2853" fill="url(#g)"/>
  <rect width="2007" height="2853" fill="url(#gl)"/>
  <text x="1003" y="186" text-anchor="middle" font-family="{FONT}" font-size="84" font-weight="700" letter-spacing="-1.8" fill="{ink}">{html.escape(headline)}</text>
  {sub_svg}
  <rect x="975" y="{bezel_y - 8}" width="56" height="16" rx="5" fill="{hinge_col}"/>
  <rect x="975" y="{bezel_y + bezel_h - 8}" width="56" height="16" rx="5" fill="{hinge_col}"/>
  <rect x="{bezel_x}" y="{bezel_y}" width="{bezel_w}" height="{bezel_h}" rx="72" fill="{bezel_col}" stroke="{rim_col}" stroke-width="6"/>
</svg>"""
    bg_png = tmp / f"{tag}_bg.png"
    _render_svg_png(bg_svg, bg_png, 2007, 2853, tmp, f"{tag}_bg")
    with Image.open(bg_png) as bg_im:
        canvas = bg_im.convert("RGBA")
    with Image.open(screen_png) as scr_im:
        scr = ImageOps.fit(scr_im.convert("RGBA"), (scr_w, scr_h), method=Image.Resampling.LANCZOS)
    scr.putalpha(_rounded_mask(scr_w, scr_h, 48))
    canvas.alpha_composite(scr, (bezel_x + bezel_pad, bezel_y + bezel_pad))
    canvas.convert("RGB").save(out_png, "PNG", optimize=True)


def _frame_appstore_duo_outer(screen_png: Path, out_png: Path, theme: str, headline: str, subcopy: str, tmp: Path, tag: str) -> None:
    if Image is None:
        raise RuntimeError("Pillow is required to frame iPhone Duo outer screenshots.")
    is_dark = theme == "dark"
    bg_a, bg_b = ("#1d1914", "#0e0d0b") if is_dark else ("#f8f4ed", "#eae2d5")
    glow = "#d89a38" if is_dark else "#1e6f68"
    ink = "#f2ece2" if is_dark else "#1c1915"
    sub = "#c5bcb0" if is_dark else "#524a3f"
    bezel_col = "#161513" if is_dark else "#23211e"
    rim_col = "#4c463d" if is_dark else "#565047"
    spine_col = "#36312a" if is_dark else "#454038"

    sub_svg, sub_lines = _svg_text_lines(subcopy, 699, 232, 30, sub, max_chars=42, line_height=42)
    bezel_y = 398 if sub_lines > 1 else 366
    scr_w, scr_h = 960, 1396
    bezel_pad = 26
    bezel_w, bezel_h = scr_w + bezel_pad * 2, scr_h + bezel_pad * 2
    bezel_x = (1398 - bezel_w) // 2

    bg_svg = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1398 2034" width="1398" height="2034">
  <defs>
    <linearGradient id="g" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="{bg_a}"/>
      <stop offset="100%" stop-color="{bg_b}"/>
    </linearGradient>
    <radialGradient id="gl" cx="50%" cy="62%" r="54%">
      <stop offset="0%" stop-color="{glow}" stop-opacity="0.18"/>
      <stop offset="100%" stop-color="{glow}" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <rect width="1398" height="2034" fill="url(#g)"/>
  <rect width="1398" height="2034" fill="url(#gl)"/>
  <text x="699" y="156" text-anchor="middle" font-family="{FONT}" font-size="64" font-weight="700" letter-spacing="-1.4" fill="{ink}">{html.escape(headline)}</text>
  {sub_svg}
  <rect x="{bezel_x - 10}" y="{bezel_y + 38}" width="24" height="{bezel_h - 76}" rx="12" fill="{spine_col}"/>
  <rect x="{bezel_x}" y="{bezel_y}" width="{bezel_w}" height="{bezel_h}" rx="86" fill="{bezel_col}" stroke="{rim_col}" stroke-width="6"/>
</svg>"""
    bg_png = tmp / f"{tag}_bg.png"
    _render_svg_png(bg_svg, bg_png, 1398, 2034, tmp, f"{tag}_bg")
    with Image.open(bg_png) as bg_im:
        canvas = bg_im.convert("RGBA")
    with Image.open(screen_png) as scr_im:
        scr = ImageOps.fit(scr_im.convert("RGBA"), (scr_w, scr_h), method=Image.Resampling.LANCZOS)
    scr.putalpha(_rounded_mask(scr_w, scr_h, 64))
    canvas.alpha_composite(scr, (bezel_x + bezel_pad, bezel_y + bezel_pad))
    canvas.convert("RGB").save(out_png, "PNG", optimize=True)


def _export_ios_63(src_69: Path, out_png: Path) -> None:
    """Export an opaque 1206x2622 RGB PNG for iPhone 6.1\"/6.3\" App Store Connect slots."""
    if Image is None:
        raise RuntimeError("Pillow is required to export iPhone 6.1\"/6.3\" screenshots.")
    if not src_69.is_file():
        raise FileNotFoundError(f"Missing iPhone 6.9\" source screenshot: {src_69}")
    out_png.parent.mkdir(parents=True, exist_ok=True)
    with Image.open(src_69) as im:
        fitted = ImageOps.fit(im.convert("RGB"), (1206, 2622), method=Image.Resampling.LANCZOS)
        fitted.save(out_png, "PNG", optimize=True)


def main() -> int:
    parser = argparse.ArgumentParser(description="Build Lumetto showcase & App Store screenshots.")
    parser.add_argument("--demo", action="store_true", help="Ignore raw captures and render vector demo mockups.")
    parser.add_argument("--appstore-only", action="store_true", help="Skip overwriting site/assets/showcase-*.png.")
    parser.add_argument("--iap-only", action="store_true", help="Only render StoreKit 2 IAP review screenshots.")
    parser.add_argument("--headers-only", action="store_true", help="Only render Product Page Header & Search Results assets.")
    parser.add_argument("--duo-only", action="store_true", help="Only render iPhone Duo inner (2007x2853) and outer (1398x2034) screenshots.")
    parser.add_argument("--ios-63-only", action="store_true", help="Only export 1206x2622 iPhone 6.1\"/6.3\" PNGs from existing iPhone 6.9\" slides.")
    args = parser.parse_args()

    targeted = args.iap_only or args.headers_only or args.duo_only or args.ios_63_only
    run_standard = not targeted
    run_iap = (not targeted) or args.iap_only
    run_headers = (not targeted) or args.headers_only
    run_duo = (not targeted) or args.duo_only
    run_ios_63 = (not targeted) or args.ios_63_only

    OUT_APPSTORE.mkdir(parents=True, exist_ok=True)
    if run_standard and not args.appstore_only:
        SITE_ASSETS.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="lumetto-shots-") as tmp_str:
        tmp = Path(tmp_str)
        mac_cache: dict[tuple[str, str, bool], Path] = {}

        def get_demo_mac(theme: str, variant: str, show_traffic_lights: bool = True) -> Path:
            key = (theme, variant, show_traffic_lights)
            if key not in mac_cache:
                suffix = f"{theme}_{variant}" + ("" if show_traffic_lights else "_ipad")
                path = tmp / f"demo_mac_{suffix}.png"
                _render_svg_png(_mac_window_svg(theme, variant, show_traffic_lights=show_traffic_lights), path, 1600, 1000, tmp, f"demo_mac_{suffix}")
                mac_cache[key] = path
            return mac_cache[key]

        if run_standard:
            if not args.appstore_only:
                raw_mac_1 = RAW_DIR / "mac-01.png"
                raw_ios_1 = RAW_DIR / "ios-02.png"
                demo_ios_light = tmp / "demo_ios_light.png"
                _render_svg_png(_ios_screen_svg("light", 1), demo_ios_light, 660, 1434, tmp, "demo_ios_light")
                _build_showcase_mac(raw_mac_1 if (not args.demo and raw_mac_1.is_file()) else get_demo_mac("dark", "workspace"), SITE_ASSETS / "showcase-mac.png", tmp)
                _build_showcase_ios(raw_ios_1 if (not args.demo and raw_ios_1.is_file()) else demo_ios_light, SITE_ASSETS / "showcase-ios.png", tmp)

            # App Store Connect iPhone 6.9" slides (1320x2868 RGB)
            for idx, (out_name, raw_name, theme, headline, subcopy) in enumerate(IOS_SLIDES):
                raw_path = RAW_DIR / raw_name
                if not args.demo and raw_path.is_file():
                    src = raw_path
                else:
                    src = tmp / f"demo_{out_name}.png"
                    _render_svg_png(_ios_screen_svg(theme, idx), src, 660, 1434, tmp, f"demo_{out_name}")
                _frame_appstore_ios(src, OUT_APPSTORE / f"{out_name}.png", theme, headline, subcopy, tmp, out_name)

            # Mac App Store 16:10 slides (2880x1800 RGB)
            for out_name, raw_name, theme, variant, headline, subcopy in MAC_SLIDES:
                raw_path = RAW_DIR / raw_name
                src = raw_path if (not args.demo and raw_path.is_file()) else get_demo_mac(theme, variant)
                _frame_appstore_mac(src, OUT_APPSTORE / f"{out_name}.png", theme, headline, subcopy, tmp, out_name)

            # App Store Connect iPad 13" landscape slides (2752x2064 RGB)
            for out_name, raw_name, theme, variant, headline, subcopy in IPAD_SLIDES:
                raw_path = RAW_DIR / raw_name
                src = raw_path if (not args.demo and raw_path.is_file()) else get_demo_mac(theme, variant, show_traffic_lights=False)
                _frame_appstore_ipad(src, OUT_APPSTORE / f"{out_name}.png", theme, headline, subcopy, tmp, out_name)

        if run_ios_63:
            # App Store Connect iPhone 6.1"/6.3" slides (1206x2622 RGB)
            for out_name, *_ in IOS_SLIDES:
                _export_ios_63(OUT_APPSTORE / f"{out_name}.png", OUT_IOS_63 / f"{out_name}.png")

        if run_duo:
            OUT_IOS_DUO_INNER.mkdir(parents=True, exist_ok=True)
            OUT_IOS_DUO_OUTER.mkdir(parents=True, exist_ok=True)
            for out_name, theme, variant, headline, subcopy in DUO_INNER_SLIDES:
                src = tmp / f"demo_{out_name}.png"
                _render_svg_png(_duo_inner_screen_svg(theme, variant), src, 1338, 1902, tmp, f"demo_{out_name}", scale=1)
                _frame_appstore_duo_inner(src, OUT_IOS_DUO_INNER / f"{out_name}.png", theme, headline, subcopy, tmp, out_name)
            for out_name, theme, s_idx, headline, subcopy in DUO_OUTER_SLIDES:
                src = tmp / f"demo_{out_name}.png"
                _render_svg_png(_duo_outer_screen_svg(theme, s_idx), src, 699, 1017, tmp, f"demo_{out_name}", scale=1)
                _frame_appstore_duo_outer(src, OUT_IOS_DUO_OUTER / f"{out_name}.png", theme, headline, subcopy, tmp, out_name)

        if run_iap:
            # StoreKit 2 IAP Review screenshots (1320x2868 RGB, raw in-app PaywallSheet)
            for out_name, selected in IAP_SLIDES:
                _render_iap_review(selected, OUT_APPSTORE / f"{out_name}.png", tmp, out_name)

        if run_headers:
            hdr_mac = tmp / "hdr_mac_2x.png"
            _render_svg_png(_mac_window_svg("dark", "workspace", show_traffic_lights=True), hdr_mac, 2400, 1500, tmp, "hdr_mac_2x", scale=1)
            ios_screens: dict[str, Path] = {}
            for key, theme, idx in [("today", "dark", 0), ("paper", "light", 1), ("vault", "dark", 4)]:
                p = tmp / f"hdr_ios_{key}.png"
                _render_svg_png(_ios_screen_svg(theme, idx), p, 990, 2151, tmp, f"hdr_ios_{key}", scale=1)
                ios_screens[key] = p
            for out_name, platform, w, h, safe_box in HEADER_SPECS:
                _render_header_asset(platform, OUT_APPSTORE / f"{out_name}.png", w, h, safe_box, hdr_mac, ios_screens, tmp, out_name)

    print("SCREENSHOTS_OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
