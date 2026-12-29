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
