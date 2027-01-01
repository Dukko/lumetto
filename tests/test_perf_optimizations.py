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


def test_cache_store_mem_and_config_json_cache(tmp_path: Path, monkeypatch):
    from server import config, sync

    db = tmp_path / "cache.db"
    monkeypatch.setattr(config, "CACHE_DB_PATH", db)
    store = sync.CacheStore()
    try:
        etag1, changed1 = store.set("k:1", {"items": [1, 2]})
        assert changed1 is True
        etag2, changed2 = store.set("k:1", {"items": [1, 2]})
        assert etag1 == etag2 and changed2 is False

        # Warm memory hit returns shallow copy
        got = store.get("k:1")
        assert got is not None and got["payload"] == {"items": [1, 2]}
        got["payload"]["cached"] = True
        assert "cached" not in store.get("k:1")["payload"]

        store.delete_prefix("k:")
        assert store.get("k:1") is None
    finally:
        store.close()

    # _read_json_cached returns deepcopy and invalidates on _write_secure_json
    jf = tmp_path / "tokens.json"
    monkeypatch.setattr(config, "DATA_DIR", tmp_path)
    config._write_secure_json(jf, {"work": {"token": "abc"}})
    d1 = config._read_json_cached(jf)
    d1["work"]["token"] = "mutated"
    d2 = config._read_json_cached(jf)
    assert d2["work"]["token"] == "abc"
    config._write_secure_json(jf, {"work": {"token": "xyz"}})
    assert config._read_json_cached(jf)["work"]["token"] == "xyz"


def test_save_links_batch_persists_once(tmp_path: Path, monkeypatch):
    from server import config, timeblocks

    tb_path = tmp_path / "timeblocks.json"
    monkeypatch.setattr(config, "DATA_DIR", tmp_path)
    monkeypatch.setattr(config, "TIMEBLOCKS_PATH", tb_path)

    with patch.object(config, "save_timeblocks", wraps=config.save_timeblocks) as spy:
        saved = timeblocks.save_links_batch([
            ("event:work:1", {"source": "reminder", "reminderId": "r1", "eventId": "1", "summary": "Block 1"}),
            ("event:work:2", {"source": "reminder", "reminderId": "r2", "eventId": "2", "summary": "Block 2"}),
        ])
    assert spy.call_count == 1
    assert len(saved) == 2
    assert {row["eventKey"] for row in saved} == {"event:work:1", "event:work:2"}
    loaded = config.load_timeblocks()
    assert set(loaded.keys()) == {"event:work:1", "event:work:2"}


