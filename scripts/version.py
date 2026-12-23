#!/usr/bin/env python3
"""Unified version management script for the Nomi monorepo.

Usage:
    python3 scripts/version.py show
    python3 scripts/version.py check
    python3 scripts/version.py set <MAJOR.MINOR.PATCH> [--build <INT>]
    python3 scripts/version.py bump <major|minor|patch>
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
VERSION_FILE = ROOT / "VERSION"
PYPROJECT_FILE = ROOT / "server" / "pyproject.toml"
SERVER_VERSION_FILE = ROOT / "server" / "app" / "version.py"
PBXPROJ_FILE = ROOT / "apple" / "NomiApp" / "Nomi.xcodeproj" / "project.pbxproj"

SEMVER_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")


def parse_semver(value: str) -> tuple[int, int, int]:
    match = SEMVER_RE.match(value.strip())
    if not match:
        raise ValueError(f"Invalid SemVer '{value}': expected MAJOR.MINOR.PATCH (e.g. 0.2.0)")
    return int(match.group(1)), int(match.group(2)), int(match.group(3))


def read_root_version() -> str:
    if not VERSION_FILE.exists():
        raise FileNotFoundError(f"Missing {VERSION_FILE}")
    version = VERSION_FILE.read_text(encoding="utf-8").strip()
    parse_semver(version)
    return version


def read_pyproject_version() -> str:
    text = PYPROJECT_FILE.read_text(encoding="utf-8")
    match = re.search(r'(?m)^version\s*=\s*"([^"]+)"\s*$', text)
    if not match:
        raise ValueError(f"Could not find version in {PYPROJECT_FILE}")
    return match.group(1)


def read_server_version() -> str:
    text = SERVER_VERSION_FILE.read_text(encoding="utf-8")
    match = re.search(r'(?m)^__version__\s*=\s*"([^"]+)"\s*$', text)
    if not match:
        raise ValueError(f"Could not find __version__ in {SERVER_VERSION_FILE}")
    return match.group(1)


def read_pbxproj_versions() -> tuple[list[str], list[int]]:
    text = PBXPROJ_FILE.read_text(encoding="utf-8")
    marketing = re.findall(r"MARKETING_VERSION\s*=\s*([^;\s]+);", text)
    builds = [int(b) for b in re.findall(r"CURRENT_PROJECT_VERSION\s*=\s*(\d+);", text)]
    if not marketing or not builds:
        raise ValueError(f"Could not find MARKETING_VERSION / CURRENT_PROJECT_VERSION in {PBXPROJ_FILE}")
    return marketing, builds


def write_all_versions(new_version: str, new_build: int) -> None:
    parse_semver(new_version)
    if new_build < 1:
        raise ValueError("Build number must be a positive integer")

    # 1. Root VERSION file
    VERSION_FILE.write_text(f"{new_version}\n", encoding="utf-8")

    # 2. server/pyproject.toml
    pyproject_text = PYPROJECT_FILE.read_text(encoding="utf-8")
    updated_pyproject, count = re.subn(
        r'(?m)^(version\s*=\s*)"[^"]+"(\s*)$',
        rf'\g<1>"{new_version}"\g<2>',
        pyproject_text,
        count=1,
    )
    if count != 1:
        raise RuntimeError(f"Failed to update version in {PYPROJECT_FILE}")
    PYPROJECT_FILE.write_text(updated_pyproject, encoding="utf-8")

    # 3. server/app/version.py
    SERVER_VERSION_FILE.write_text(
        '"""Single source of truth for the Nomi server version.\n'
        "\n"
        "Managed by `scripts/version.py`. Do not edit manually.\n"
        '"""\n'
        "\n"
        f'__version__ = "{new_version}"\n',
        encoding="utf-8",
    )

    # 4. apple/NomiApp/Nomi.xcodeproj/project.pbxproj
    pbx_text = PBXPROJ_FILE.read_text(encoding="utf-8")
    pbx_text, m_count = re.subn(
        r"(MARKETING_VERSION\s*=\s*)[^;\s]+(;)",
        rf"\g<1>{new_version}\g<2>",
        pbx_text,
    )
    pbx_text, b_count = re.subn(
        r"(CURRENT_PROJECT_VERSION\s*=\s*)\d+(;)",
        rf"\g<1>{new_build}\g<2>",
        pbx_text,
    )
    if m_count == 0 or b_count == 0:
        raise RuntimeError(f"Failed to update Xcode version fields in {PBXPROJ_FILE}")
    PBXPROJ_FILE.write_text(pbx_text, encoding="utf-8")


def cmd_show() -> int:
    root_v = read_root_version()
    py_v = read_pyproject_version()
    srv_v = read_server_version()
    marketing, builds = read_pbxproj_versions()
    print(f"VERSION:                 {root_v}")
    print(f"server/pyproject.toml:   {py_v}")
    print(f"server/app/version.py:   {srv_v}")
    print(f"Xcode MARKETING_VERSION: {', '.join(sorted(set(marketing)))}")
    print(f"Xcode BUILD_NUMBER:      {', '.join(str(b) for b in sorted(set(builds)))}")
    return 0


def cmd_check() -> int:
    root_v = read_root_version()
    py_v = read_pyproject_version()
    srv_v = read_server_version()
    marketing, builds = read_pbxproj_versions()

    errors: list[str] = []
    if py_v != root_v:
        errors.append(f"server/pyproject.toml ({py_v}) != VERSION ({root_v})")
    if srv_v != root_v:
        errors.append(f"server/app/version.py ({srv_v}) != VERSION ({root_v})")
    if set(marketing) != {root_v}:
        errors.append(f"Xcode MARKETING_VERSION ({set(marketing)}) != VERSION ({root_v})")
    if len(set(builds)) != 1:
        errors.append(f"Xcode CURRENT_PROJECT_VERSION inconsistent across configs: {builds}")

    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    print(f"OK: all targets synchronized at v{root_v} (build {builds[0]})")
    return 0


def cmd_set(version: str, build: int | None) -> int:
    parse_semver(version)
    current_v = read_root_version()
    _, builds = read_pbxproj_versions()
    current_build = max(builds)
    target_build = build if build is not None else (current_build + 1 if version != current_v else current_build)
    write_all_versions(version, target_build)
    print(f"Updated Nomi version to v{version} (build {target_build})")
    return 0


def cmd_bump(part: str) -> int:
    major, minor, patch = parse_semver(read_root_version())
    if part == "major":
        new_version = f"{major + 1}.0.0"
    elif part == "minor":
        new_version = f"{major}.{minor + 1}.0"
    elif part == "patch":
        new_version = f"{major}.{minor}.{patch + 1}"
    else:
        raise ValueError(f"Unknown bump part: {part}")

    _, builds = read_pbxproj_versions()
    new_build = max(builds) + 1
    write_all_versions(new_version, new_build)
    print(f"Bumped Nomi version to v{new_version} (build {new_build})")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Nomi monorepo version manager")
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("show", help="Show version numbers across all targets")
    sub.add_parser("check", help="Verify all targets match the root VERSION file")

    set_p = sub.add_parser("set", help="Set an explicit SemVer across all targets")
    set_p.add_argument("version", help="Target SemVer (MAJOR.MINOR.PATCH)")
    set_p.add_argument("--build", type=int, default=None, help="Explicit Xcode CURRENT_PROJECT_VERSION")

    bump_p = sub.add_parser("bump", help="Bump SemVer and increment Xcode build number")
    bump_p.add_argument("part", choices=["major", "minor", "patch"], help="SemVer component to bump")

    args = parser.parse_args()
    if args.command == "show":
        return cmd_show()
    if args.command == "check":
        return cmd_check()
    if args.command == "set":
        return cmd_set(args.version, args.build)
    if args.command == "bump":
        return cmd_bump(args.part)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
