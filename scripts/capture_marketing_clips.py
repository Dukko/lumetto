#!/usr/bin/env python3
"""Capture 4 crisp looping animated GIF feature clips from site/ using headless Chrome CDP + Pillow.

Outputs under marketing/clips/:
  - 01-busy-mirroring.gif
  - 02-organize-my-day.gif
  - 03-themes-paper-brass-midnight.gif
  - 04-vault-ai-and-craft.gif

Requires:
  - Google Chrome
  - Python `websockets` and `Pillow` (available in .venv/bin/python)
"""

from __future__ import annotations

import asyncio
import base64
import functools
import http.server
import io
import json
import os
import shutil
import socketserver
import subprocess
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

from PIL import Image
import websockets

ROOT = Path(__file__).resolve().parent.parent
SITE_DIR = ROOT / "site"
OUT_DIR = ROOT / "marketing" / "clips"

CHROME_CANDIDATES = [
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "google-chrome",
    "chromium",
    "chromium-browser",
]

VIEWPORT_W = 1120
VIEWPORT_H = 760
TARGET_W = 960


def find_chrome() -> str:
    for c in CHROME_CANDIDATES:
        if os.path.isfile(c):
            return c
        found = shutil.which(c)
        if found:
            return found
    raise RuntimeError("Google Chrome not found")


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, format: str, *args: object) -> None:  # noqa: A002
        pass


def start_static_server(directory: Path) -> tuple[socketserver.TCPServer, int]:
    handler = functools.partial(QuietHandler, directory=str(directory))
    httpd = socketserver.TCPServer(("127.0.0.1", 0), handler)
    port = httpd.server_address[1]
    thread = threading.Thread(target=httpd.serve_forever, daemon=True)
    thread.start()
    return httpd, port


def wait_for_devtools_ws(port_file: Path, timeout: float = 15.0) -> str:
    deadline = time.time() + timeout
    while time.time() < deadline:
        if port_file.exists():
            lines = [ln.strip() for ln in port_file.read_text(encoding="utf-8").splitlines() if ln.strip()]
            if lines:
                port = int(lines[0])
                try:
                    with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/list", timeout=2) as resp:
                        targets = json.loads(resp.read().decode("utf-8"))
                    for t in targets:
                        if t.get("type") == "page" and t.get("webSocketDebuggerUrl"):
                            return t["webSocketDebuggerUrl"]
                except Exception:
                    pass
        time.sleep(0.1)
    raise RuntimeError("Timed out waiting for headless Chrome DevTools endpoint")


class CDP:
    def __init__(self, ws: websockets.ClientConnection) -> None:
        self.ws = ws
        self.next_id = 1

    async def send(self, method: str, params: dict | None = None) -> dict:
        msg_id = self.next_id
        self.next_id += 1
        payload: dict = {"id": msg_id, "method": method}
        if params:
            payload["params"] = params
        await self.ws.send(json.dumps(payload))
        while True:
            raw = await self.ws.recv()
            msg = json.loads(raw)
            if msg.get("id") == msg_id:
                if "error" in msg:
                    raise RuntimeError(f"CDP error in {method}: {msg['error']}")
                return msg.get("result", {})

    async def evaluate(self, expression: str) -> object:
        res = await self.send(
            "Runtime.evaluate",
            {"expression": expression, "returnByValue": True, "awaitPromise": True},
        )
        return res.get("result", {}).get("value")

    async def screenshot(self) -> Image.Image:
        res = await self.send("Page.captureScreenshot", {"format": "png", "fromSurface": True})
        data = base64.b64decode(res["data"])
        img = Image.open(io.BytesIO(data)).convert("RGB")
        target_h = round(img.height * (TARGET_W / img.width))
        if img.width != TARGET_W:
            img = img.resize((TARGET_W, target_h), Image.Resampling.LANCZOS)
        return img


def save_gif(frames: list[tuple[Image.Image, int]], out_path: Path, colors: int = 128) -> None:
    if not frames:
        raise RuntimeError(f"No frames captured for {out_path}")
    # Build shared palette from key sampled frames for consistent colors without flicker.
    step = max(1, len(frames) // 6)
    sample_imgs = [img for img, _ in frames[::step]][:6]
    # Compose small mosaic for global palette quantization
    mw = sample_imgs[0].width
    mh = sum(im.height for im in sample_imgs)
    mosaic = Image.new("RGB", (mw, mh))
    y = 0
    for im in sample_imgs:
        mosaic.paste(im, (0, y))
        y += im.height
    palette_img = mosaic.quantize(colors=colors, method=Image.Quantize.MEDIANCUT)

    quantized = [
        img.quantize(palette=palette_img, dither=Image.Dither.NONE)
        for img, _ in frames
    ]
    durations = [dur for _, dur in frames]

    out_path.parent.mkdir(parents=True, exist_ok=True)
    quantized[0].save(
        out_path,
        save_all=True,
        append_images=quantized[1:],
        duration=durations,
        loop=0,
        optimize=True,
        disposal=2,
    )
    size_kb = out_path.stat().st_size / 1024
    print(f"SAVED {out_path.relative_to(ROOT)} ({len(frames)} frames, {size_kb:.1f} KB, {TARGET_W}x{quantized[0].height})")


async def scroll_section_center(cdp: CDP, selector: str) -> None:
    await cdp.evaluate(
        f"""(() => {{
            const el = document.querySelector({json.dumps(selector)});
            if (!el) return;
            const rect = el.getBoundingClientRect();
            const absTop = rect.top + window.scrollY;
            const headerOffset = 62;
            const available = window.innerHeight - headerOffset;
            const target = rect.height < available
                ? absTop - headerOffset - (available - rect.height) / 2
                : absTop - headerOffset - 16;
            window.scrollTo({{ top: Math.max(0, target), behavior: 'instant' }});
        }})()"""
    )
    await asyncio.sleep(0.25)


async def capture_transition(cdp: CDP, frames: list[tuple[Image.Image, int]], steps: int = 5, step_ms: int = 80) -> None:
    for _ in range(steps):
        frames.append((await cdp.screenshot(), step_ms))
        await asyncio.sleep(step_ms / 1000.0)


async def set_theme(cdp: CDP, theme: str) -> None:
    await cdp.evaluate(
        f"""(() => {{
            const btn = document.querySelector('[data-theme-set="{theme}"]');
            if (btn) btn.click();
        }})()"""
    )


async def record_busy_mirroring(cdp: CDP) -> None:
    await set_theme(cdp, "paper")
    await scroll_section_center(cdp, "#privacy-shield")
    await cdp.evaluate(
        """(() => {
            const m = document.getElementById('mirror-enabled');
            const c = document.getElementById('mirror-clip');
            if (!m.checked) m.click();
            if (!c.checked) c.click();
        })()"""
    )
    await asyncio.sleep(0.35)
    frames: list[tuple[Image.Image, int]] = []

    # 1. Start: mirroring ON + work-hours clip ON (Dentist mirrored, Groceries excluded)
    frames.append((await cdp.screenshot(), 1300))

    # 2. Toggle mirroring OFF -> Personal blocks disappear from Work calendar
    await cdp.evaluate("document.getElementById('mirror-enabled').click()")
    await capture_transition(cdp, frames, steps=4, step_ms=70)
    frames.append((await cdp.screenshot(), 1100))

    # 3. Toggle mirroring ON -> Dentist reappears as opaque hatched "Busy"
    await cdp.evaluate("document.getElementById('mirror-enabled').click()")
    await capture_transition(cdp, frames, steps=4, step_ms=70)
    frames.append((await cdp.screenshot(), 1200))

    # 4. Disable work-hours clip -> 5:30 PM groceries mirrors as "Busy"
    await cdp.evaluate("document.getElementById('mirror-clip').click()")
    await capture_transition(cdp, frames, steps=4, step_ms=70)
    frames.append((await cdp.screenshot(), 1300))

    # 5. Re-enable work-hours clip -> 5:30 PM dimmed/excluded again
    await cdp.evaluate("document.getElementById('mirror-clip').click()")
    await capture_transition(cdp, frames, steps=4, step_ms=70)
    frames.append((await cdp.screenshot(), 1200))

    save_gif(frames, OUT_DIR / "01-busy-mirroring.gif", colors=128)


async def record_organize_my_day(cdp: CDP) -> None:
    await set_theme(cdp, "paper")
    await scroll_section_center(cdp, "#organize")
    await cdp.evaluate(
        """(() => {
            const root = document.getElementById('demo-organize');
            if (root && root.dataset.state === 'organized') {
                document.getElementById('organize-toggle').click();
            }
        })()"""
    )
    await asyncio.sleep(0.35)
    frames: list[tuple[Image.Image, int]] = []

    # 1. Queued state
    frames.append((await cdp.screenshot(), 1400))

    # 2. Click "Organize my day"
    await cdp.evaluate("document.getElementById('organize-toggle').click()")
    await capture_transition(cdp, frames, steps=6, step_ms=65)
    frames.append((await cdp.screenshot(), 2200))

    # 3. Reset back to queued state for seamless loop
    await cdp.evaluate("document.getElementById('organize-toggle').click()")
    await capture_transition(cdp, frames, steps=5, step_ms=65)
    frames.append((await cdp.screenshot(), 1100))

    save_gif(frames, OUT_DIR / "02-organize-my-day.gif", colors=128)


async def record_themes(cdp: CDP) -> None:
    # Show the etymology band + top of Organize desk plate so all 3 theme palettes shine vividly.
    await cdp.evaluate(
        """(() => {
            const el = document.querySelector('#why-lumetto');
            if (!el) return;
            const top = el.getBoundingClientRect().top + window.scrollY - 62;
            window.scrollTo({ top: Math.max(0, top), behavior: 'instant' });
        })()"""
    )
    await asyncio.sleep(0.3)

    # First show Hero in Evening Brass, then Etymology+Organize in Paper -> Brass -> Midnight
    frames: list[tuple[Image.Image, int]] = []
    await set_theme(cdp, "paper")
    await cdp.evaluate("window.scrollTo({ top: 0, behavior: 'instant' })")
    await asyncio.sleep(0.35)
    frames.append((await cdp.screenshot(), 1500))

    await cdp.evaluate(
        """(() => {
            const el = document.querySelector('#why-lumetto');
            if (!el) return;
            const top = el.getBoundingClientRect().top + window.scrollY - 62;
            window.scrollTo({ top: Math.max(0, top), behavior: 'instant' });
        })()"""
    )
    await asyncio.sleep(0.35)

    for theme, hold_ms in [("paper", 1300), ("brass", 1400), ("midnight", 1500)]:
        await set_theme(cdp, theme)
        await capture_transition(cdp, frames, steps=4, step_ms=70)
        frames.append((await cdp.screenshot(), hold_ms))

    # Return to paper before looping back to hero
    await set_theme(cdp, "paper")
    await capture_transition(cdp, frames, steps=3, step_ms=70)

    save_gif(frames, OUT_DIR / "03-themes-paper-brass-midnight.gif", colors=128)


async def record_vault_and_craft(cdp: CDP) -> None:
    await set_theme(cdp, "paper")
    await scroll_section_center(cdp, "#vault-ai")
    await asyncio.sleep(0.35)
    frames: list[tuple[Image.Image, int]] = []

    # 1. Vault + BYOK AI section in Paper
    frames.append((await cdp.screenshot(), 2000))

    # 2. Switch Vault + BYOK AI to Brass dark theme to highlight readability
    await set_theme(cdp, "brass")
    await capture_transition(cdp, frames, steps=4, step_ms=70)
    frames.append((await cdp.screenshot(), 1500))

    # 3. Smooth scroll down to #craft section
    start_y = await cdp.evaluate("window.scrollY")
    end_y = await cdp.evaluate(
        """(() => {
            const el = document.querySelector('#craft');
            if (!el) return window.scrollY;
            const rect = el.getBoundingClientRect();
            const top = rect.top + window.scrollY - 62;
            return Math.max(0, top);
        })()"""
    )
    steps = 8
    for i in range(1, steps + 1):
        # Smoothstep easing
        t = i / steps
        eased = t * t * (3 - 2 * t)
        y = float(start_y) + (float(end_y) - float(start_y)) * eased
        await cdp.evaluate(f"window.scrollTo({{ top: {y:.1f}, behavior: 'instant' }})")
        frames.append((await cdp.screenshot(), 65))

    await set_theme(cdp, "paper")
    await capture_transition(cdp, frames, steps=4, step_ms=70)
    frames.append((await cdp.screenshot(), 2200))

    save_gif(frames, OUT_DIR / "04-vault-ai-and-craft.gif", colors=128)


async def run() -> None:
    httpd, port = start_static_server(SITE_DIR)
    chrome_bin = find_chrome()
    tmp_profile = Path(tempfile.mkdtemp(prefix="lumetto-clips-"))
    port_file = tmp_profile / "DevToolsActivePort"
    proc = subprocess.Popen(
        [
            chrome_bin,
            "--headless=new",
            "--disable-gpu",
            "--no-sandbox",
            "--disable-dev-shm-usage",
            "--hide-scrollbars",
            "--remote-debugging-port=0",
            f"--user-data-dir={tmp_profile}",
            f"--window-size={VIEWPORT_W},{VIEWPORT_H}",
            "--force-device-scale-factor=2",
            "about:blank",
        ],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        ws_url = wait_for_devtools_ws(port_file)
        async with websockets.connect(ws_url, max_size=32 * 1024 * 1024) as ws:
            cdp = CDP(ws)
            await cdp.send("Page.enable")
            await cdp.send("Runtime.enable")
            await cdp.send(
                "Emulation.setDeviceMetricsOverride",
                {
                    "width": VIEWPORT_W,
                    "height": VIEWPORT_H,
                    "deviceScaleFactor": 2,
                    "mobile": False,
                },
            )
            await cdp.send("Page.navigate", {"url": f"http://127.0.0.1:{port}/"})
            # Wait for load + fonts + images
            for _ in range(40):
                ready = await cdp.evaluate("document.readyState === 'complete'")
                if ready:
                    break
                await asyncio.sleep(0.15)
            await cdp.evaluate("document.fonts ? document.fonts.ready.then(() => true) : true")
            # Hide sticky header overflow quirks not needed; allow CSS transitions cleanly.
            await asyncio.sleep(0.4)

            await record_busy_mirroring(cdp)
            await record_organize_my_day(cdp)
            await record_themes(cdp)
            await record_vault_and_craft(cdp)
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
        httpd.shutdown()
        httpd.server_close()
        shutil.rmtree(tmp_profile, ignore_errors=True)


if __name__ == "__main__":
    asyncio.run(run())
