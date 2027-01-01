from __future__ import annotations

from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient

from server import main
from server.integrations import obsidian


def test_static_cache_control_and_gzip_headers():
    client = TestClient(main.app)

    r_html = client.get("/", headers={"Accept-Encoding": "gzip"})
    assert r_html.status_code == 200
    assert r_html.headers.get("cache-control") == "no-cache"
    assert r_html.headers.get("content-encoding") == "gzip"

    r_js = client.get("/js/app.js", headers={"Accept-Encoding": "gzip"})
    assert r_js.status_code == 200
    assert r_js.headers.get("cache-control") == "no-cache"
    assert r_js.headers.get("content-encoding") == "gzip"

    # API routes without explicit cache-control keep no-store
    r_health = client.get("/api/v1/health")
    assert r_health.status_code == 200
    assert "no-store" in (r_health.headers.get("cache-control") or "")

    # SSE paths bypass GZip wrapper
    assert "/api/v1/stream" in main._SelectiveGZipMiddleware._SSE_PATHS
    assert "/api/v1/ai/chat" in main._SelectiveGZipMiddleware._SSE_PATHS


def test_obsidian_file_cache_stays_warm_across_invalidate(tmp_path: Path):
    note_a = tmp_path / "alpha.md"
    note_b = tmp_path / "beta.md"
    note_a.write_text("---\ntitle: Alpha\n---\n\nFirst content", encoding="utf-8")
    note_b.write_text("---\ntitle: Beta\n---\n\nSecond content", encoding="utf-8")

    client = obsidian.ObsidianClient(str(tmp_path), "Test")
    obsidian.invalidate_obsidian_cache()
    first = client._load_index(force=True)
    assert len(first) == 2

    # Invalidate index cache; modify only note_b so note_a stays a cache hit.
    obsidian.invalidate_obsidian_cache()
    note_b.write_text("---\ntitle: Beta Updated\n---\n\nLonger changed content", encoding="utf-8")

    reads: list[str] = []
    orig_read = Path.read_text

    def tracking_read(self: Path, *args, **kwargs):
        reads.append(self.name)
        return orig_read(self, *args, **kwargs)

    with patch.object(Path, "read_text", tracking_read):
        second = client._load_index(force=False)

    assert reads == ["beta.md"]
    titles = {e["title"] for e in second}
    assert titles == {"Alpha", "Beta Updated"}
