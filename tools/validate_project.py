#!/usr/bin/env python3
"""Static and structural validator for GumimiCGM before git commit."""

from __future__ import annotations

import pathlib
import plistlib
import re
import struct
import sys
import wave

ROOT = pathlib.Path(__file__).resolve().parent.parent


def check_entitlements() -> None:
    for name in ("GumimiCGM.entitlements", "GumimiCGMWidget.entitlements"):
        p = ROOT / "Config" / name
        with p.open("rb") as f:
            data = plistlib.load(f)
        if not isinstance(data, dict) or len(data) != 0:
            raise AssertionError(f"Entitlements MUST be empty <dict/> for free 7-day signing! Found in {name}: {data}")
        print(f"[OK] Config/{name} is strictly empty <dict/>")


def check_info_plist() -> None:
    p = ROOT / "Config" / "Info.plist"
    with p.open("rb") as f:
        data = plistlib.load(f)
    for key in (
        "NSBluetoothAlwaysUsageDescription",
        "NSCameraUsageDescription",
        "NSPhotoLibraryUsageDescription",
        "NSCalendarsUsageDescription",
        "NSCalendarsFullAccessUsageDescription",
        "NSSupportsLiveActivities",
        "UIBackgroundModes",
    ):
        if key not in data:
            raise AssertionError(f"Missing Info.plist key: {key}")
    modes = set(data["UIBackgroundModes"])
    if not {"bluetooth-central", "audio"}.issubset(modes):
        raise AssertionError(f"UIBackgroundModes missing required modes: {modes}")
    print("[OK] Config/Info.plist valid with bluetooth-central + audio + Live Activity + calendar permission keys")


def check_app_icon() -> None:
    icon = ROOT / "Resources" / "Assets.xcassets" / "AppIcon.appiconset" / "icon_1024.png"
    if not icon.exists():
        raise AssertionError(f"Missing AppIcon asset: {icon}")
    raw = icon.read_bytes()
    if not raw.startswith(b"\x89PNG\r\n\x1a\n") or len(raw) < 32:
        raise AssertionError("AppIcon PNG signature invalid")
    w, h = struct.unpack(">II", raw[16:24])
    if (w, h) != (1024, 1024):
        raise AssertionError(f"AppIcon dimensions must be 1024x1024, got {w}x{h}")
    print(f"[OK] AppIcon PNG valid ({w}x{h}, {len(raw)} bytes)")


def check_wavs() -> None:
    sounds = ["alarm_urgent.wav", "alarm_high.wav", "alarm_signal.wav"]
    for name in sounds:
        p = ROOT / "Resources" / "Sounds" / name
        if not p.exists():
            raise AssertionError(f"Missing sound file: {p}")
        with wave.open(str(p), "rb") as wf:
            dur = wf.getnframes() / float(wf.getframerate())
            if dur <= 1.0 or dur >= 30.0:
                raise AssertionError(f"Sound {name} duration {dur:.2f}s violates iOS < 30.0s rule")
            if wf.getsampwidth() != 2:
                raise AssertionError(f"Sound {name} must be 16-bit PCM")
            print(f"[OK] Sound {name}: {dur:.2f}s PCM 16-bit @ {wf.getframerate()} Hz")


def check_demo_and_fixtures() -> None:
    demo = ROOT / "Resources" / "Demo" / "demo_sibionics_trace.csv"
    lines = demo.read_text(encoding="utf-8").splitlines()
    if len(lines) < 100:
        raise AssertionError("Demo trace CSV unexpectedly short")
    for fx in ("sibionics_exact_v116a_startup.csv", "sibionics_exact_v115g_replay.csv", "staples.tsv"):
        p = ROOT / "Tests" / "SibionicsKitTests" / "Fixtures" / fx
        if not p.exists():
            raise AssertionError(f"Missing Swift test fixture: {p}")
    foods_main = ROOT / "Resources" / "Foods" / "staples.tsv"
    foods_test = ROOT / "Tests" / "SibionicsKitTests" / "Fixtures" / "staples.tsv"
    if not foods_main.exists():
        raise AssertionError(f"Missing food catalog resource: {foods_main}")
    foods_text = foods_main.read_text(encoding="utf-8")
    foods_lines = [ln for ln in foods_text.splitlines() if ln.strip()]
    if len(foods_lines) < 231:
        raise AssertionError(f"Expected >= 230 foods in {foods_main}, found {len(foods_lines)-1}")
    header_cols = foods_lines[0].split("\t")
    if "carbs" not in header_cols or "ru" not in header_cols:
        raise AssertionError(f"Food catalog missing 'carbs' or 'ru' columns: {foods_lines[0]}")
    if foods_text != foods_test.read_text(encoding="utf-8"):
        raise AssertionError("Resources/Foods/staples.tsv and Tests/.../Fixtures/staples.tsv differ")
    print(f"[OK] Demo CSV ({len(lines)-1} rows), {len(foods_lines)-1} foods TSV, and XCTest fixtures present")


def check_braces_and_syntax() -> None:
    files = list((ROOT / "Sources").rglob("*.swift")) + list((ROOT / "Tests").rglob("*.swift")) + list((ROOT / "Sources").rglob("*.c")) + list((ROOT / "Sources").rglob("*.h"))
    if len(files) < 20:
        raise AssertionError(f"Expected >= 20 source files, found {len(files)}")
    for f in files:
        txt = f.read_text(encoding="utf-8")
        # Strip string literals & comments naively? No, check raw brace balance ignoring quoted strings/char literals
        # Note generated C files have no odd braces inside strings; Swift strings may contain \(...) balanced.
        depth = 0
        in_str = False
        esc = False
        for ch in txt:
            if esc:
                esc = False
                continue
            if ch == "\\" and in_str:
                esc = True
                continue
            if ch == '"':
                in_str = not in_str
                continue
            if not in_str:
                if ch == "{":
                    depth += 1
                elif ch == "}":
                    depth -= 1
                    if depth < 0:
                        raise AssertionError(f"Negative brace depth in {f}")
        if depth != 0:
            raise AssertionError(f"Unbalanced braces (depth={depth}) in {f}")
        if f.suffix == ".swift":
            if re.search(r"\bimport\s+android\b|\bfun\s+[a-zA-Z_]", txt):
                raise AssertionError(f"Kotlin/Android artifact found in Swift file {f}")
            if re.search(r"\b(UIImage|UIScreen|UIPasteboard|UIApplication|UIGraphicsPDFRenderer|UIViewController|UIColor|UIBezierPath)\b", txt):
                if "import UIKit" not in txt:
                    raise AssertionError(f"Missing 'import UIKit' in {f}")
            if re.search(r"\bObservableObject\b|\@Published\b", txt):
                if "import Combine" not in txt and "import SwiftUI" not in txt:
                    raise AssertionError(f"Missing 'import Combine' or 'import SwiftUI' in {f}")
            if re.search(r"\b(NWListener|NWConnection|NWParameters|NWEndpoint)\b", txt):
                if "import Network" not in txt:
                    raise AssertionError(f"Missing 'import Network' in {f}")
            if re.search(r"\bCGImagePropertyOrientation\b", txt):
                if "import ImageIO" not in txt:
                    raise AssertionError(f"Missing 'import ImageIO' in {f}")
            if txt.count(".fileExporter(") > 1 or txt.count(".fileImporter(") > 1:
                raise AssertionError(f"Multiple .fileExporter/.fileImporter modifiers conflict on iOS 16 in {f}")
            if re.search(r"id:\s*\\\.(0|1|2|3)\b", txt):
                raise AssertionError(f"Forbidden tuple index keypath found in {f}")
    print(f"[OK] Checked {len(files)} Swift/C/H source files: balanced braces, UIKit/Combine/Network imports, & clean Swift idioms")


def check_workflow_and_project_yml() -> None:
    wf = (ROOT / ".github" / "workflows" / "build-ios-ipa.yml").read_text(encoding="utf-8")
    for req in (
        "macos-15",
        "swift test",
        "xcodegen generate",
        "CODE_SIGNING_ALLOWED=NO",
        "GumimiCGMWidget.appex",
        "GumimiCGM.app Payload/",
        "GumimiCGM-unsigned.ipa",
    ):
        if req not in wf:
            raise AssertionError(f"Workflow missing required token: {req}")
    proj = (ROOT / "project.yml").read_text(encoding="utf-8")
    for req in (
        "GumimiCGM.entitlements",
        "GumimiCGMWidget.entitlements",
        "Config/Info.plist",
        "Config/WidgetInfo.plist",
        "libsqlite3.tbd",
        "alarm_urgent.wav",
        "demo_sibionics_trace.csv",
        "Resources/Foods/staples.tsv",
        'MARKETING_VERSION: "3.1.0"',
        "    dependencies:",
        "Resources/Assets.xcassets",
        "ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon",
    ):
        if req not in proj:
            raise AssertionError(f"project.yml missing required entry: {req}")
    print("[OK] GitHub Actions workflow and project.yml verified")


def main() -> int:
    check_entitlements()
    check_info_plist()
    check_app_icon()
    check_wavs()
    check_demo_and_fixtures()
    check_braces_and_syntax()
    check_workflow_and_project_yml()
    print("ALL STATIC & INTEGRITY CHECKS PASSED.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
