#!/usr/bin/env python3
"""Release contract checks and single-source UI compile flags from package.blood."""
import argparse
import plistlib
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent.parent
UI_EXCLUDE = {
    "platform/macos/jobs/job.c",
    "platform/macos/telemetry/telemetry.c",
    "platform/macos/telemetry/ports.c",
    "platform/macos/overlay/overlay.m",
}


def read_package(path: Path) -> tuple[str, list[str], list[str]]:
    text = path.read_text(encoding="utf-8")
    vm = re.search(r'^\s*version:\s*"([^"]+)"', text, re.MULTILINE)
    sm = re.search(r"c_sources:\s*\[([^\]]*)\]", text)
    fm = re.search(r"frameworks:\s*\[([^\]]*)\]", text)
    if not (vm and sm and fm):
        raise ValueError(f"Could not parse version, c_sources, or frameworks in {path}")
    return vm.group(1), re.findall(r'"([^"]+)"', sm.group(1)), re.findall(r'"([^"]+)"', fm.group(1))


def check_versions(root: Path) -> str:
    plist = plistlib.loads((root / "app/Info.plist").read_bytes())
    plist_version = plist.get("CFBundleShortVersionString", "")
    build = plist.get("CFBundleVersion", "")
    pkg_version, sources, _ = read_package(root / "package.blood")
    readme = (root / "README.md").read_text(encoding="utf-8")

    errors = []
    if not re.fullmatch(r"\d+\.\d+\.\d+", plist_version):
        errors.append(f"Info.plist CFBundleShortVersionString must be MAJOR.MINOR.PATCH, got {plist_version!r}")
    if not re.fullmatch(r"[1-9]\d*", str(build)):
        errors.append(f"Info.plist CFBundleVersion must be a positive integer, got {build!r}")
    if pkg_version != plist_version:
        errors.append(f"package.blood version {pkg_version!r} != Info.plist {plist_version!r}")
    for expected in (
        f"# SignalDeck {plist_version}",
        f"SignalDeck-{plist_version}-arm64.dmg",
        f"Because v{plist_version} is ",
    ):
        if expected not in readme:
            errors.append(f"README.md missing expected version text: {expected!r}")
    for src in sources:
        if not (root / src).is_file():
            errors.append(f"package.blood lists missing source: {src}")
    if errors:
        raise ValueError("\n".join(errors))
    return f"{plist_version} (build {build})"


def ui_flags(root: Path) -> list[str]:
    _, sources, frameworks = read_package(root / "package.blood")
    flags = [s for s in sources if s not in UI_EXCLUDE]
    for fw in frameworks:
        flags.extend(["-framework", fw])
    return flags


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--ui-flags", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()

    if args.self_test:
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            (t / "app").mkdir()
            (t / "app/Info.plist").write_bytes(plistlib.dumps({
                "CFBundleShortVersionString": "2.3.4",
                "CFBundleVersion": "9",
            }))
            (t / "package.blood").write_text('version: "2.3.3"\nc_sources: []\nframeworks: []\n')
            (t / "README.md").write_text("# SignalDeck 2.3.4\nSignalDeck-2.3.4-arm64.dmg\nBecause v2.3.4 is \n")
            try:
                check_versions(t)
            except ValueError as err:
                assert "package.blood version" in str(err), err
            else:
                raise AssertionError("Expected mismatch error")
        print("check-contracts self-test passed")
        return 0

    try:
        if args.ui_flags:
            print("\n".join(ui_flags(args.root)))
            return 0
        summary = check_versions(args.root)
        print(f"Release contracts ok: SignalDeck {summary}")
        return 0
    except ValueError as err:
        print(f"Contract check failed:\n{err}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
