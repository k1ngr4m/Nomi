#!/usr/bin/env python3
"""Unified per-platform version management script for the Nomi monorepo.

Root `VERSION` tracks:
    base=0.3.1
    server=0.3.1.0002
    ios=0.3.1
    macos=0.3.1.0001

Usage:
    python3 scripts/version.py show
    python3 scripts/version.py check
    python3 scripts/version.py set <MAJOR.MINOR.PATCH> [--build <INT>]
    python3 scripts/version.py bump dev --target <server|ios|macos|apple|all>
    python3 scripts/version.py release
    python3 scripts/version.py bump <major|minor|patch>
"""

from __future__ import annotations

import argparse
import re
import sys
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
VERSION_FILE = ROOT / "VERSION"
PYPROJECT_FILE = ROOT / "server" / "pyproject.toml"
SERVER_VERSION_FILE = ROOT / "server" / "app" / "version.py"
PBXPROJ_FILE = ROOT / "apple" / "NomiApp" / "Nomi.xcodeproj" / "project.pbxproj"
SWIFT_VERSION_FILE = (
    ROOT / "apple" / "NomiCore" / "Sources" / "NomiCore" / "Services" / "GeneratedAppVersion.swift"
)

SEMVER_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")
DEV_VERSION_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)(?:\.(\d{4}))?$")
TARGETS = ("server", "ios", "macos")


@dataclass
class VersionState:
    base: str
    server: str
    ios: str
    macos: str


def parse_semver(value: str) -> tuple[int, int, int]:
    match = SEMVER_RE.match(value.strip())
    if not match:
        raise ValueError(f"Invalid SemVer '{value}': expected MAJOR.MINOR.PATCH (e.g. 0.3.1)")
    return int(match.group(1)), int(match.group(2)), int(match.group(3))


def parse_platform_version(value: str) -> tuple[str, int | None]:
    match = DEV_VERSION_RE.match(value.strip())
    if not match:
        raise ValueError(
            f"Invalid platform version '{value}': expected X.Y.Z or X.Y.Z.NNNN (e.g. 0.3.1 or 0.3.1.0001)"
        )
    base = f"{match.group(1)}.{match.group(2)}.{match.group(3)}"
    dev_num = int(match.group(4)) if match.group(4) is not None else None
    return base, dev_num


def to_pep440(version: str) -> str:
    base, dev_num = parse_platform_version(version)
    if dev_num is None:
        return base
    return f"{base}.{dev_num}"


def increment_dev(version: str, base: str) -> str:
    cur_base, dev_num = parse_platform_version(version)
    if cur_base != base or dev_num is None:
        next_num = 1
    else:
        next_num = dev_num + 1
    return f"{base}.{next_num:04d}"


def read_version_state() -> VersionState:
    if not VERSION_FILE.exists():
        raise FileNotFoundError(f"Missing {VERSION_FILE}")
    raw = VERSION_FILE.read_text(encoding="utf-8").strip()
    if SEMVER_RE.match(raw):
        return VersionState(base=raw, server=raw, ios=raw, macos=raw)

    kv: dict[str, str] = {}
    for line in raw.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if "=" not in line:
            raise ValueError(f"Malformed line in {VERSION_FILE}: {line}")
        k, v = line.split("=", 1)
        kv[k.strip()] = v.strip()

    base = kv.get("base", "")
    parse_semver(base)
    server = kv.get("server", base)
    ios = kv.get("ios", base)
    macos = kv.get("macos", base)
    for name, val in (("server", server), ("ios", ios), ("macos", macos)):
        p_base, _ = parse_platform_version(val)
        if p_base != base:
            raise ValueError(f"{name} version '{val}' does not match base '{base}'")
    return VersionState(base=base, server=server, ios=ios, macos=macos)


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


def read_swift_versions() -> dict[str, str]:
    if not SWIFT_VERSION_FILE.exists():
        raise FileNotFoundError(f"Missing {SWIFT_VERSION_FILE}")
    text = SWIFT_VERSION_FILE.read_text(encoding="utf-8")
    result: dict[str, str] = {}
    for key, swift_name in (
        ("base", "baseVersion"),
        ("server", "serverVersion"),
        ("ios", "iosVersion"),
        ("macos", "macosVersion"),
    ):
        m = re.search(rf'public static let {swift_name}\s*=\s*"([^"]+)"', text)
        if not m:
            raise ValueError(f"Could not find {swift_name} in {SWIFT_VERSION_FILE}")
        result[key] = m.group(1)
    return result


def read_pbxproj_versions() -> tuple[list[str], list[int]]:
    text = PBXPROJ_FILE.read_text(encoding="utf-8")
    marketing = re.findall(r"MARKETING_VERSION\s*=\s*([^;\s]+);", text)
    builds = [int(b) for b in re.findall(r"CURRENT_PROJECT_VERSION\s*=\s*(\d+);", text)]
    if not marketing or not builds:
        raise ValueError(f"Could not find MARKETING_VERSION / CURRENT_PROJECT_VERSION in {PBXPROJ_FILE}")
    return marketing, builds


def write_all_versions(state: VersionState, new_build: int) -> None:
    parse_semver(state.base)
    for val in (state.server, state.ios, state.macos):
        p_base, _ = parse_platform_version(val)
        if p_base != state.base:
            raise ValueError(f"Platform version '{val}' does not match base '{state.base}'")
    if new_build < 1:
        raise ValueError("Build number must be a positive integer")

    # 1. Root VERSION file
    VERSION_FILE.write_text(
        f"base={state.base}\n"
        f"server={state.server}\n"
        f"ios={state.ios}\n"
        f"macos={state.macos}\n",
        encoding="utf-8",
    )

    # 2. server/pyproject.toml (PEP 440 compatible)
    pep_server = to_pep440(state.server)
    pyproject_text = PYPROJECT_FILE.read_text(encoding="utf-8")
    updated_pyproject, count = re.subn(
        r'(?m)^(version\s*=\s*)"[^"]+"(\s*)$',
        rf'\g<1>"{pep_server}"\g<2>',
        pyproject_text,
        count=1,
    )
    if count != 1:
        raise RuntimeError(f"Failed to update version in {PYPROJECT_FILE}")
    PYPROJECT_FILE.write_text(updated_pyproject, encoding="utf-8")

    # 3. server/app/version.py (full display version for /api/health)
    SERVER_VERSION_FILE.write_text(
        '"""Single source of truth for the Nomi server version.\n'
        "\n"
        "Managed by `scripts/version.py`. Do not edit manually.\n"
        '"""\n'
        "\n"
        f'__version__ = "{state.server}"\n',
        encoding="utf-8",
    )

    # 4. apple/NomiCore GeneratedAppVersion.swift (per-platform display versions)
    SWIFT_VERSION_FILE.write_text(
        "// Generated by `scripts/version.py`. Do not edit manually.\n"
        "import Foundation\n"
        "\n"
        "public enum NomiVersionConstants {\n"
        f'    public static let baseVersion = "{state.base}"\n'
        f'    public static let serverVersion = "{state.server}"\n'
        f'    public static let iosVersion = "{state.ios}"\n'
        f'    public static let macosVersion = "{state.macos}"\n'
        "\n"
        "    public static var currentPlatformDisplayVersion: String {\n"
        "        #if os(iOS)\n"
        "        return iosVersion\n"
        "        #elseif os(macOS)\n"
        "        return macosVersion\n"
        "        #else\n"
        "        return baseVersion\n"
        "        #endif\n"
        "    }\n"
        "}\n",
        encoding="utf-8",
    )

    # 5. apple/NomiApp/Nomi.xcodeproj/project.pbxproj
    pbx_text = PBXPROJ_FILE.read_text(encoding="utf-8")
    pbx_text, m_count = re.subn(
        r"(MARKETING_VERSION\s*=\s*)[^;\s]+(;)",
        rf"\g<1>{state.base}\g<2>",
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
    state = read_version_state()
    py_v = read_pyproject_version()
    srv_v = read_server_version()
    swift_v = read_swift_versions()
    marketing, builds = read_pbxproj_versions()
    print(f"BASE VERSION:            {state.base}")
    print(f"SERVER VERSION:          {state.server}  (pyproject: {py_v}, app/version.py: {srv_v})")
    print(f"iOS VERSION:             {state.ios}  (swift: {swift_v['ios']})")
    print(f"macOS VERSION:           {state.macos}  (swift: {swift_v['macos']})")
    print(f"Xcode MARKETING_VERSION: {', '.join(sorted(set(marketing)))}")
    print(f"Xcode BUILD_NUMBER:      {', '.join(str(b) for b in sorted(set(builds)))}")
    return 0


def cmd_check() -> int:
    state = read_version_state()
    py_v = read_pyproject_version()
    srv_v = read_server_version()
    swift_v = read_swift_versions()
    marketing, builds = read_pbxproj_versions()

    expected_pep = to_pep440(state.server)
    errors: list[str] = []
    if py_v != expected_pep:
        errors.append(f"server/pyproject.toml ({py_v}) != expected PEP 440 ({expected_pep})")
    if srv_v != state.server:
        errors.append(f"server/app/version.py ({srv_v}) != VERSION server ({state.server})")
    if swift_v["base"] != state.base:
        errors.append(f"GeneratedAppVersion.baseVersion ({swift_v['base']}) != VERSION base ({state.base})")
    if swift_v["server"] != state.server:
        errors.append(f"GeneratedAppVersion.serverVersion ({swift_v['server']}) != VERSION server ({state.server})")
    if swift_v["ios"] != state.ios:
        errors.append(f"GeneratedAppVersion.iosVersion ({swift_v['ios']}) != VERSION ios ({state.ios})")
    if swift_v["macos"] != state.macos:
        errors.append(f"GeneratedAppVersion.macosVersion ({swift_v['macos']}) != VERSION macos ({state.macos})")
    if set(marketing) != {state.base}:
        errors.append(f"Xcode MARKETING_VERSION ({set(marketing)}) != VERSION base ({state.base})")
    if len(set(builds)) != 1:
        errors.append(f"Xcode CURRENT_PROJECT_VERSION inconsistent across configs: {builds}")

    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    print(
        f"OK: synchronized (base={state.base}, server={state.server}, "
        f"ios={state.ios}, macos={state.macos}, build={builds[0]})"
    )
    return 0


def cmd_set(version: str, build: int | None) -> int:
    parse_semver(version)
    current = read_version_state()
    _, builds = read_pbxproj_versions()
    current_build = max(builds)
    target_build = build if build is not None else (current_build + 1 if version != current.base else current_build)
    new_state = VersionState(base=version, server=version, ios=version, macos=version)
    write_all_versions(new_state, target_build)
    print(f"Set Nomi base & all platform versions to v{version} (build {target_build})")
    return 0


def cmd_release(build: int | None) -> int:
    current = read_version_state()
    _, builds = read_pbxproj_versions()
    current_build = max(builds)
    has_dev = any(
        parse_platform_version(v)[1] is not None
        for v in (current.server, current.ios, current.macos)
    )
    target_build = build if build is not None else (current_build + 1 if has_dev else current_build)
    released = VersionState(
        base=current.base,
        server=current.base,
        ios=current.base,
        macos=current.base,
    )
    write_all_versions(released, target_build)
    print(f"Released Nomi v{released.base} across server/ios/macos (build {target_build})")
    return 0


def cmd_bump(part: str, target: str) -> int:
    current = read_version_state()
    _, builds = read_pbxproj_versions()
    current_build = max(builds)

    if part == "dev":
        if target == "apple":
            selected = {"ios", "macos"}
        elif target == "all":
            selected = {"server", "ios", "macos"}
        else:
            selected = {target}

        new_server = increment_dev(current.server, current.base) if "server" in selected else current.server
        new_ios = increment_dev(current.ios, current.base) if "ios" in selected else current.ios
        new_macos = increment_dev(current.macos, current.base) if "macos" in selected else current.macos
        bump_xcode_build = bool(selected & {"ios", "macos"})
        new_build = current_build + 1 if bump_xcode_build else current_build

        updated = VersionState(
            base=current.base,
            server=new_server,
            ios=new_ios,
            macos=new_macos,
        )
        write_all_versions(updated, new_build)
        print(
            f"Bumped dev version ({target}): server={updated.server}, "
            f"ios={updated.ios}, macos={updated.macos} (build {new_build})"
        )
        return 0

    major, minor, patch = parse_semver(current.base)
    if part == "major":
        new_base = f"{major + 1}.0.0"
    elif part == "minor":
        new_base = f"{major}.{minor + 1}.0"
    elif part == "patch":
        new_base = f"{major}.{minor}.{patch + 1}"
    else:
        raise ValueError(f"Unknown bump part: {part}")

    new_build = current_build + 1
    updated = VersionState(base=new_base, server=new_base, ios=new_base, macos=new_base)
    write_all_versions(updated, new_build)
    print(f"Bumped Nomi base version to v{new_base} (build {new_build})")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Nomi monorepo version manager")
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("show", help="Show version numbers across all platforms")
    sub.add_parser("check", help="Verify all targets match the root VERSION file")

    set_p = sub.add_parser("set", help="Set a base SemVer across all platforms")
    set_p.add_argument("version", help="Target SemVer (MAJOR.MINOR.PATCH)")
    set_p.add_argument("--build", type=int, default=None, help="Explicit Xcode CURRENT_PROJECT_VERSION")

    rel_p = sub.add_parser("release", help="Strip 4-digit dev suffixes across all platforms for official release")
    rel_p.add_argument("--build", type=int, default=None, help="Explicit Xcode CURRENT_PROJECT_VERSION")

    bump_p = sub.add_parser("bump", help="Bump dev build suffix or SemVer base")
    bump_p.add_argument("part", choices=["dev", "major", "minor", "patch"], help="Component to bump")
    bump_p.add_argument(
        "--target",
        choices=["server", "ios", "macos", "apple", "all"],
        default="all",
        help="Target platform(s) when bumping dev suffix (default: all)",
    )

    args = parser.parse_args()
    if args.command == "show":
        return cmd_show()
    if args.command == "check":
        return cmd_check()
    if args.command == "set":
        return cmd_set(args.version, args.build)
    if args.command == "release":
        return cmd_release(args.build)
    if args.command == "bump":
        return cmd_bump(args.part, args.target)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
