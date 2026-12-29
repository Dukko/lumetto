#!/usr/bin/env python3
"""Unified version and build-number manager for Lumetto.

Single source of truth: repo-root ``VERSION`` in ``MAJOR.MINOR.PATCH+BUILD`` format.
Synchronizes:
  - VERSION
  - ios/Lumetto.xcodeproj/project.pbxproj (MARKETING_VERSION & CURRENT_PROJECT_VERSION)
  - macos/build.sh (CFBundleShortVersionString & CFBundleVersion)
  - pyproject.toml ([project].version)
  - server/version.py (FALLBACK_VERSION)
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
from datetime import date
import json
from pathlib import Path
import re
import subprocess
import sys

REPO_ROOT = Path(__file__).resolve().parent.parent
_VERSION_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)\+(\d+)$")
_MARKETING_RE = re.compile(r"MARKETING_VERSION = [^;]+;")
_BUILD_RE = re.compile(r"CURRENT_PROJECT_VERSION = [^;]+;")
_SHORT_PLIST_RE = re.compile(r"(<key>CFBundleShortVersionString</key><string>)[^<]+(</string>)")
_BUILD_PLIST_RE = re.compile(r"(<key>CFBundleVersion</key><string>)[^<]+(</string>)")
_FALLBACK_RE = re.compile(r'^(FALLBACK_VERSION = ")[^"]+(")$', re.MULTILINE)
_PROJECT_SECTION_RE = re.compile(r"(?ms)^\[project\]\s*\n(.*?)(?=^\[|\Z)")
_PROJECT_VERSION_RE = re.compile(r'^(version = ")[^"]+(")$', re.MULTILINE)
_CHANGELOG_HEADING_RE = re.compile(r"^## \[([^\]]+)\]\s*-\s*(\S+)\s*\(`([^`]+)`\)\s*$")
_BUILD_IN_DISPLAY_RE = re.compile(r"\((\d+)\)\s*$")
_CONVENTIONAL_PREFIX_RE = re.compile(r"^(?:feat|fix|chore|refactor|perf|docs|style|test|build|ci)(?:\([^)]+\))?!?\s*:\s*", re.IGNORECASE)
RELEASE_NOTES_REL = "packages/LumettoCore/Sources/LumettoCore/ReleaseNotes.swift"


def clean_changelog_entry(line: str) -> str:
    text = line.strip()
    if text.startswith("- "):
        text = text[2:].strip()
    cleaned = _CONVENTIONAL_PREFIX_RE.sub("", text).strip()
    if cleaned and cleaned[0].islower():
        cleaned = cleaned[0].upper() + cleaned[1:]
    return cleaned


def _load_highlights(root: Path) -> dict[str, dict]:
    path = root / "RELEASE_HIGHLIGHTS.json"
    if not path.exists():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except (OSError, json.JSONDecodeError):
        return {}


def parse_changelog(root: Path) -> list[dict]:
    path = root / "CHANGELOG.md"
    if not path.exists():
        return []
    highlights_map = _load_highlights(root)
    entries: list[dict] = []
    current: dict | None = None
    section: str | None = None

    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        hm = _CHANGELOG_HEADING_RE.match(line)
        if hm:
            display = hm.group(1).strip()
            rel_date = hm.group(2).strip()
            tag = hm.group(3).strip()
            bm = _BUILD_IN_DISPLAY_RE.search(display)
            build_num = int(bm.group(1)) if bm else 0
            hl = highlights_map.get(str(build_num), {}) if build_num else {}
            current = {
                "displayVersion": display,
                "build": build_num,
                "date": rel_date,
                "tag": tag,
                "headline": hl.get("headline"),
                "subtitle": hl.get("subtitle"),
                "highlights": hl.get("highlights") if isinstance(hl.get("highlights"), list) else [],
                "added": [],
                "fixed": [],
                "changed": [],
            }
            entries.append(current)
            section = None
            continue
        if current is None:
            continue
        if line == "### Added":
            section = "added"
        elif line == "### Fixed":
            section = "fixed"
        elif line == "### Changed":
            section = "changed"
        elif line.startswith("- ") and section in ("added", "fixed", "changed"):
            cleaned = clean_changelog_entry(line)
            if cleaned:
                current[section].append(cleaned)

    return entries


def _swift_str(value: str) -> str:
    escaped = (
        value.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "")
    )
    return f'"{escaped}"'


def _swift_opt_str(value: str | None) -> str:
    return _swift_str(value) if isinstance(value, str) and value else "nil"


def _swift_str_list(items: list[str]) -> str:
    if not items:
        return "[]"
    inner = ",\n                ".join(_swift_str(x) for x in items)
    return f"[\n                {inner},\n            ]"


def render_swift_release_notes(root: Path, current_build: int) -> str:
    entries = parse_changelog(root)
    entry_blocks: list[str] = []
    for entry in entries:
        hl_blocks: list[str] = []
        for idx, hl in enumerate(entry.get("highlights") or []):
            hl_id = f"{entry['build']}-{idx}"
            hl_blocks.append(
                "                ReleaseHighlight(\n"
                f"                    id: {_swift_str(hl_id)},\n"
                f"                    icon: {_swift_str(str(hl.get('icon') or 'sparkles'))},\n"
                f"                    title: {_swift_str(str(hl.get('title') or ''))},\n"
                f"                    summary: {_swift_str(str(hl.get('summary') or ''))},\n"
                f"                    action: {_swift_opt_str(hl.get('action'))},\n"
                f"                    actionLabel: {_swift_opt_str(hl.get('actionLabel'))}\n"
                "                )"
            )
        hl_code = "[]" if not hl_blocks else "[\n" + ",\n".join(hl_blocks) + ",\n            ]"
        entry_blocks.append(
            "        ReleaseEntry(\n"
            f"            id: {_swift_str(entry['tag'])},\n"
            f"            displayVersion: {_swift_str(entry['displayVersion'])},\n"
            f"            build: {int(entry['build'])},\n"
            f"            tag: {_swift_str(entry['tag'])},\n"
            f"            date: {_swift_str(entry['date'])},\n"
            f"            headline: {_swift_opt_str(entry.get('headline'))},\n"
            f"            subtitle: {_swift_opt_str(entry.get('subtitle'))},\n"
            f"            highlights: {hl_code},\n"
            f"            added: {_swift_str_list(entry.get('added') or [])},\n"
            f"            fixed: {_swift_str_list(entry.get('fixed') or [])},\n"
            f"            changed: {_swift_str_list(entry.get('changed') or [])}\n"
            "        )"
        )
    entries_code = "[]" if not entry_blocks else "[\n" + ",\n".join(entry_blocks) + ",\n    ]"
    return f"""// Generated by scripts/bump_version.py from CHANGELOG.md and RELEASE_HIGHLIGHTS.json.
// Do not edit manually.
import Foundation

public struct ReleaseHighlight: Identifiable, Hashable, Sendable {{
    public let id: String
    public let icon: String
    public let title: String
    public let summary: String
    public let action: String?
    public let actionLabel: String?

    public init(
        id: String,
        icon: String,
        title: String,
        summary: String,
        action: String? = nil,
        actionLabel: String? = nil
    ) {{
        self.id = id
        self.icon = icon
        self.title = title
        self.summary = summary
        self.action = action
        self.actionLabel = actionLabel
    }}
}}

public struct ReleaseEntry: Identifiable, Hashable, Sendable {{
    public let id: String
    public let displayVersion: String
    public let build: Int
    public let tag: String
    public let date: String
    public let headline: String?
    public let subtitle: String?
    public let highlights: [ReleaseHighlight]
    public let added: [String]
    public let fixed: [String]
    public let changed: [String]

    public init(
        id: String,
        displayVersion: String,
        build: Int,
        tag: String,
        date: String,
        headline: String? = nil,
        subtitle: String? = nil,
        highlights: [ReleaseHighlight] = [],
        added: [String] = [],
        fixed: [String] = [],
        changed: [String] = []
    ) {{
        self.id = id
        self.displayVersion = displayVersion
        self.build = build
        self.tag = tag
        self.date = date
        self.headline = headline
        self.subtitle = subtitle
        self.highlights = highlights
        self.added = added
        self.fixed = fixed
        self.changed = changed
    }}
}}

public enum ReleaseNotes: Sendable {{
    public static let currentBuild: Int = {current_build}

    public static let entries: [ReleaseEntry] = {entries_code}

    public static var latestHighlightRelease: ReleaseEntry? {{
        entries.first(where: {{ !$0.highlights.isEmpty }})
    }}

    /// Returns the newest release with curated highlights to show in the What's New splash,
    /// or `nil` on fresh installs, highlight-less bugfix builds, or already-seen builds.
    public static func shouldPresentWhatsNew(
        currentBuild: Int = currentBuild,
        lastSeenBuild: Int,
        isFreshInstall: Bool,
        entries: [ReleaseEntry] = entries
    ) -> ReleaseEntry? {{
        guard !isFreshInstall else {{ return nil }}
        guard let candidate = entries.first(where: {{ !$0.highlights.isEmpty && $0.build <= currentBuild }}) else {{
            return nil
        }}
        return candidate.build > lastSeenBuild ? candidate : nil
    }}
}}
"""


def sync_release_notes(root: Path, info: VersionInfo) -> bool:
    notes_path = root / RELEASE_NOTES_REL
    content = render_swift_release_notes(root, info.build)
    if not notes_path.exists() or notes_path.read_text(encoding="utf-8") != content:
        notes_path.write_text(content, encoding="utf-8")
        return True
    return False


@dataclass(frozen=True)
class VersionInfo:
    major: int
    minor: int
    patch: int
    build: int

    @property
    def semver(self) -> str:
        return f"{self.major}.{self.minor}.{self.patch}"

    @property
    def marketing(self) -> str:
        return f"{self.major}.{self.minor}" if self.patch == 0 else self.semver

    @property
    def display(self) -> str:
        return f"{self.marketing} ({self.build})"

    @property
    def raw(self) -> str:
        return f"{self.semver}+{self.build}"

    @property
    def build_tag(self) -> str:
        return f"v{self.marketing}-b{self.build}"

    @property
    def release_tag(self) -> str:
        return f"v{self.semver}"


def parse_version(raw: str) -> VersionInfo:
    m = _VERSION_RE.match(raw.strip())
    if not m:
        raise ValueError(f"Invalid version {raw!r}; expected MAJOR.MINOR.PATCH+BUILD")
    return VersionInfo(
        major=int(m.group(1)),
        minor=int(m.group(2)),
        patch=int(m.group(3)),
        build=int(m.group(4)),
    )


def bump(info: VersionInfo, part: str) -> VersionInfo:
    if part == "build":
        return VersionInfo(info.major, info.minor, info.patch, info.build + 1)
    if part == "patch":
        return VersionInfo(info.major, info.minor, info.patch + 1, info.build + 1)
    if part == "minor":
        return VersionInfo(info.major, info.minor + 1, 0, info.build + 1)
    if part == "major":
        return VersionInfo(info.major + 1, 0, 0, info.build + 1)
    raise ValueError(f"Unknown bump part: {part!r}")


def _replace_project_version(text: str, new_semver: str) -> tuple[str, bool]:
    m = _PROJECT_SECTION_RE.search(text)
    if not m:
        raise RuntimeError("Missing [project] section in pyproject.toml")
    body = m.group(1)
    new_body, count = _PROJECT_VERSION_RE.subn(rf"\g<1>{new_semver}\g<2>", body, count=1)
    if count != 1:
        raise RuntimeError("Missing version field in [project] section of pyproject.toml")
    updated = text[: m.start(1)] + new_body + text[m.end(1) :]
    return updated, updated != text


def sync_files(root: Path, info: VersionInfo) -> list[str]:
    changed: list[str] = []

    version_path = root / "VERSION"
    expected_version = f"{info.raw}\n"
    if not version_path.exists() or version_path.read_text(encoding="utf-8") != expected_version:
        version_path.write_text(expected_version, encoding="utf-8")
        changed.append("VERSION")

    pbx_path = root / "ios/Lumetto.xcodeproj/project.pbxproj"
    pbx = pbx_path.read_text(encoding="utf-8")
    pbx_next, m_count = _MARKETING_RE.subn(f"MARKETING_VERSION = {info.marketing};", pbx)
    if m_count < 10:
        raise RuntimeError(f"Expected >=10 MARKETING_VERSION entries in project.pbxproj, found {m_count}")
    pbx_next, b_count = _BUILD_RE.subn(f"CURRENT_PROJECT_VERSION = {info.build};", pbx_next)
    if b_count < 10:
        raise RuntimeError(f"Expected >=10 CURRENT_PROJECT_VERSION entries in project.pbxproj, found {b_count}")
    if pbx_next != pbx:
        pbx_path.write_text(pbx_next, encoding="utf-8")
        changed.append("ios/Lumetto.xcodeproj/project.pbxproj")

    build_sh_path = root / "macos/build.sh"
    build_sh = build_sh_path.read_text(encoding="utf-8")
    build_next, s_count = _SHORT_PLIST_RE.subn(rf"\g<1>{info.marketing}\g<2>", build_sh)
    if s_count != 1:
        raise RuntimeError(f"Expected 1 CFBundleShortVersionString in macos/build.sh, found {s_count}")
    build_next, v_count = _BUILD_PLIST_RE.subn(rf"\g<1>{info.build}\g<2>", build_next)
    if v_count != 1:
        raise RuntimeError(f"Expected 1 CFBundleVersion in macos/build.sh, found {v_count}")
    if build_next != build_sh:
        build_sh_path.write_text(build_next, encoding="utf-8")
        changed.append("macos/build.sh")

    pyproject_path = root / "pyproject.toml"
    pyproject = pyproject_path.read_text(encoding="utf-8")
    pyproject_next, pyproject_changed = _replace_project_version(pyproject, info.semver)
    if pyproject_changed:
        pyproject_path.write_text(pyproject_next, encoding="utf-8")
        changed.append("pyproject.toml")

    server_ver_path = root / "server/version.py"
    server_ver = server_ver_path.read_text(encoding="utf-8")
    server_next, f_count = _FALLBACK_RE.subn(rf"\g<1>{info.raw}\g<2>", server_ver, count=1)
    if f_count != 1:
        raise RuntimeError("Missing FALLBACK_VERSION in server/version.py")
    if server_next != server_ver:
        server_ver_path.write_text(server_next, encoding="utf-8")
        changed.append("server/version.py")

    return changed


def check_files(root: Path) -> list[str]:
    mismatches: list[str] = []
    version_path = root / "VERSION"
    if not version_path.exists():
        return ["Missing VERSION file"]
    info = parse_version(version_path.read_text(encoding="utf-8"))

    pbx = (root / "ios/Lumetto.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
    marketing_vals = sorted(set(re.findall(r"MARKETING_VERSION = ([^;]+);", pbx)))
    build_vals = sorted(set(re.findall(r"CURRENT_PROJECT_VERSION = ([^;]+);", pbx)))
    if marketing_vals != [info.marketing]:
        mismatches.append(f"project.pbxproj MARKETING_VERSION={marketing_vals} (expected [{info.marketing!r}])")
    if build_vals != [str(info.build)]:
        mismatches.append(f"project.pbxproj CURRENT_PROJECT_VERSION={build_vals} (expected ['{info.build}'])")

    build_sh = (root / "macos/build.sh").read_text(encoding="utf-8")
    sh_short = re.findall(r"<key>CFBundleShortVersionString</key><string>([^<]+)</string>", build_sh)
    sh_build = re.findall(r"<key>CFBundleVersion</key><string>([^<]+)</string>", build_sh)
    if sh_short != [info.marketing]:
        mismatches.append(f"macos/build.sh CFBundleShortVersionString={sh_short} (expected [{info.marketing!r}])")
    if sh_build != [str(info.build)]:
        mismatches.append(f"macos/build.sh CFBundleVersion={sh_build} (expected ['{info.build}'])")

    pyproject = (root / "pyproject.toml").read_text(encoding="utf-8")
    proj_m = _PROJECT_SECTION_RE.search(pyproject)
    proj_ver = _PROJECT_VERSION_RE.findall(proj_m.group(1)) if proj_m else []
    proj_val = re.search(r'^version = "([^"]+)"$', proj_m.group(1), re.MULTILINE) if proj_m else None
    if not proj_ver or not proj_val or proj_val.group(1) != info.semver:
        actual = proj_val.group(1) if proj_val else None
        mismatches.append(f"pyproject.toml [project].version={actual!r} (expected {info.semver!r})")

    server_ver = (root / "server/version.py").read_text(encoding="utf-8")
    fb_val = re.search(r'^FALLBACK_VERSION = "([^"]+)"$', server_ver, re.MULTILINE)
    if not fb_val or fb_val.group(1) != info.raw:
        actual = fb_val.group(1) if fb_val else None
        mismatches.append(f"server/version.py FALLBACK_VERSION={actual!r} (expected {info.raw!r})")

    notes_path = root / RELEASE_NOTES_REL
    expected_notes = render_swift_release_notes(root, info.build)
    if not notes_path.exists():
        mismatches.append(f"Missing {RELEASE_NOTES_REL} (run scripts/bump_version.py --sync-notes)")
    elif notes_path.read_text(encoding="utf-8") != expected_notes:
        mismatches.append(f"{RELEASE_NOTES_REL} is out of date with CHANGELOG.md / RELEASE_HIGHLIGHTS.json")

    return mismatches


def _git_commits_since_last_tag(root: Path) -> list[str]:
    try:
        latest_tag = subprocess.run(
            ["git", "-C", str(root), "describe", "--tags", "--abbrev=0"],
            capture_output=True,
            text=True,
            check=False,
        )
        rng = [f"{latest_tag.stdout.strip()}..HEAD"] if latest_tag.returncode == 0 and latest_tag.stdout.strip() else ["-n", "20"]
        log = subprocess.run(
            ["git", "-C", str(root), "log", *rng, "--format=%s"],
            capture_output=True,
            text=True,
            check=False,
        )
        if log.returncode != 0:
            return []
        return [
            line.strip()
            for line in log.stdout.splitlines()
            if line.strip() and not line.strip().startswith("chore(release):")
        ]
    except OSError:
        return []


def _format_changelog_section(
    info: VersionInfo,
    *,
    tag: str,
    notes: list[str] | None,
    release_date: str,
    root: Path,
) -> str:
    heading = f"## [{info.display}] - {release_date} (`{tag}`)"
    entries = notes if notes else _git_commits_since_last_tag(root)
    added: list[str] = []
    fixed: list[str] = []
    changed: list[str] = []
    for raw in entries:
        lower = raw.lower()
        if lower.startswith("feat"):
            added.append(raw)
        elif lower.startswith("fix"):
            fixed.append(raw)
        else:
            changed.append(raw)

    lines = [heading]
    if added:
        lines.append("")
        lines.append("### Added")
        lines.extend(f"- {item}" for item in added)
    if fixed:
        lines.append("")
        lines.append("### Fixed")
        lines.extend(f"- {item}" for item in fixed)
    if changed or (not added and not fixed):
        lines.append("")
        lines.append("### Changed")
        if changed:
            lines.extend(f"- {item}" for item in changed)
        else:
            lines.append("- Maintenance release.")
    return "\n".join(lines) + "\n"


def update_changelog(
    root: Path,
    info: VersionInfo,
    *,
    tag: str,
    notes: list[str] | None = None,
    release_date: str | None = None,
) -> bool:
    changelog_path = root / "CHANGELOG.md"
    existing = changelog_path.read_text(encoding="utf-8") if changelog_path.exists() else "# Changelog\n\n"
    if f"## [{info.display}]" in existing:
        return False

    section = _format_changelog_section(
        info,
        tag=tag,
        notes=notes,
        release_date=release_date or date.today().isoformat(),
        root=root,
    )
    match = re.search(r"(?m)^## ", existing)
    if match:
        updated = existing[: match.start()] + section + "\n" + existing[match.start() :]
    else:
        sep = "" if existing.endswith("\n\n") else ("\n" if existing.endswith("\n") else "\n\n")
        updated = existing + sep + section
    changelog_path.write_text(updated, encoding="utf-8")
    return True


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Manage Lumetto version and build numbers.")
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--build", action="store_true", help="Increment build number only (default).")
    action.add_argument("--patch", action="store_true", help="Increment patch version and build number.")
    action.add_argument("--minor", action="store_true", help="Increment minor version and build number.")
    action.add_argument("--major", action="store_true", help="Increment major version and build number.")
    action.add_argument("--set", dest="set_version", metavar="MAJOR.MINOR.PATCH+BUILD", help="Set explicit version+build.")
    action.add_argument("--check", action="store_true", help="Verify all files match VERSION.")
    action.add_argument("--sync-notes", action="store_true", help="Regenerate ReleaseNotes.swift without bumping.")
    action.add_argument("--print", dest="print_version", action="store_true", help="Print current version display.")
    action.add_argument("--print-tag", action="store_true", help="Print tag name for current version.")

    parser.add_argument("--changelog", action="store_true", help="Prepend a section to CHANGELOG.md.")
    parser.add_argument("--note", action="append", default=None, help="Changelog entry (repeatable).")
    parser.add_argument("--tag", action="store_true", help="Create annotated git tag for the resulting version.")
    parser.add_argument("--release-tag", action="store_true", help="Force vX.Y.Z tag format instead of vX.Y-bBUILD.")
    parser.add_argument("--root", type=Path, default=REPO_ROOT, help="Repository root override.")
    args = parser.parse_args(argv)

    root: Path = args.root.resolve()
    version_path = root / "VERSION"

    if args.check:
        mismatches = check_files(root)
        if mismatches:
            for item in mismatches:
                print(f"ERROR: {item}", file=sys.stderr)
            return 1
        info = parse_version(version_path.read_text(encoding="utf-8"))
        print(f"OK: all targets match {info.display} ({info.raw})")
        return 0

    if args.sync_notes:
        info = parse_version(version_path.read_text(encoding="utf-8"))
        changed = sync_release_notes(root, info)
        print(f"Synced {RELEASE_NOTES_REL} for {info.display}" + (" (updated)" if changed else " (unchanged)"))
        return 0

    if args.print_version:
        info = parse_version(version_path.read_text(encoding="utf-8"))
        print(info.display)
        return 0

    if args.print_tag:
        info = parse_version(version_path.read_text(encoding="utf-8"))
        print(info.release_tag if args.release_tag else info.build_tag)
        return 0

    if args.set_version:
        target = parse_version(args.set_version)
        use_release_tag = args.release_tag
    else:
        current = parse_version(version_path.read_text(encoding="utf-8"))
        if args.major:
            part = "major"
        elif args.minor:
            part = "minor"
        elif args.patch:
            part = "patch"
        else:
            part = "build"
        target = bump(current, part)
        use_release_tag = args.release_tag or part in ("patch", "minor", "major")

    tag = target.release_tag if use_release_tag else target.build_tag
    changed = sync_files(root, target)
    if args.changelog:
        if update_changelog(root, target, tag=tag, notes=args.note):
            changed.append("CHANGELOG.md")
    if sync_release_notes(root, target):
        changed.append(RELEASE_NOTES_REL)

    print(f"Set version to {target.display} ({target.raw}) [tag: {tag}]")
    if changed:
        print("Updated: " + ", ".join(changed))

    if args.tag:
        subprocess.run(
            ["git", "-C", str(root), "tag", "-a", tag, "-m", f"Lumetto {target.display}"],
            check=True,
        )
        print(f"Created tag {tag}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
