from __future__ import annotations

from typing import Any

PRO_FEATURES: tuple[str, ...] = (
    "smart_scheduling",
    "busy_mirroring",
    "vault_integration",
    "ai_assistant",
)

PRO_FEATURE_LABELS: dict[str, str] = {
    "smart_scheduling": "Smart scheduling (Organize my day & auto-chunking)",
    "busy_mirroring": "Cross-calendar Busy Mirroring privacy shield",
    "vault_integration": "Obsidian / Markdown vault matching & meeting prep",
    "ai_assistant": "AI Agent & overnight Auto-Prep (BYOK)",
}

UPGRADE_URL = "https://lumetto.dev/pro"


def get_entitlements(cfg: dict[str, Any] | None = None) -> dict[str, Any]:
    """Self-hosted Lumetto includes all features for free with no license key required."""
    del cfg
    return {
        "tier": "pro",
        "proFeatures": {f: True for f in PRO_FEATURES},
        "upgradeUrl": UPGRADE_URL,
        "licenseActive": True,
        "licenseSource": "self_hosted",
        "licenseEmail": None,
    }


def has_pro_feature(cfg: dict[str, Any] | None, feature: str) -> bool:
    ent = get_entitlements(cfg)
    return bool((ent.get("proFeatures") or {}).get(feature, False))


def require_pro_feature(cfg: dict[str, Any] | None, feature: str) -> None:
    """No-op on self-hosted deployments where all features are free."""
    del cfg, feature
