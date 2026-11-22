#!/usr/bin/env python3
"""Fetch exact upstream ctqvva/JugglucoNG Sibionics, prediction, and alarm files + golden fixtures."""

from __future__ import annotations

import pathlib
import sys
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
VENDOR_DIR = ROOT / "vendor" / "jugglucong"
DEMO_DIR = ROOT / "Resources" / "Demo"

BASE_URL = "https://raw.githubusercontent.com/ctqvva/JugglucoNG/main/"

UPSTREAM_FILES = [
    "LICENSE.txt",
    "Common/src/main/java/tk/glucodata/drivers/sibionics/v116a/SibionicsExactV116A.kt",
    "Common/src/main/java/tk/glucodata/drivers/sibionics/SibionicsExactV115GCore.kt",
    "Common/src/main/java/tk/glucodata/drivers/sibionics/SibionicsExactV115GClip.kt",
    "Common/src/main/java/tk/glucodata/drivers/sibionics/SibionicsAlgorithm.kt",
    "Common/src/main/java/tk/glucodata/drivers/sibionics/SibionicsProtocol.kt",
    "Common/src/main/java/tk/glucodata/drivers/sibionics/SibionicsConstants.kt",
    "Common/src/main/java/tk/glucodata/drivers/sibionics/SibionicsProbeSensitivity.kt",
    "Common/src/main/java/tk/glucodata/drivers/sibionics/SibionicsRegistry.kt",
    "Common/src/main/java/tk/glucodata/drivers/sibionics/SibionicsResetPolicy.kt",
    "Common/src/main/java/tk/glucodata/drivers/sibionics/SibionicsSessionPolicy.kt",
    "Common/src/main/java/tk/glucodata/data/prediction/GlucosePredictionKernel.kt",
    "Common/src/main/java/tk/glucodata/alerts/DeltaAlarmState.kt",
    "Common/src/test/resources/sibionics_exact_v116a_startup.csv",
    "Common/src/test/resources/sibionics_v116a_device_trace.csv",
    "Common/src/test/resources/sibionics_exact_v115g_replay.csv",
    "Common/src/test/java/tk/glucodata/drivers/sibionics/SibionicsExactV116ACoreTest.kt",
    "Common/src/test/java/tk/glucodata/drivers/sibionics/SibionicsExactV115GCoreTest.kt",
]


def download_file(rel_path: str) -> pathlib.Path:
    dest = VENDOR_DIR / rel_path
    dest.parent.mkdir(parents=True, exist_ok=True)
    url = BASE_URL + rel_path
    req = urllib.request.Request(url, headers={"User-Agent": "GumimiCGM-Fetcher/1.0"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        data = resp.read()
    dest.write_bytes(data)
    return dest


def main() -> int:
    VENDOR_DIR.mkdir(parents=True, exist_ok=True)
    DEMO_DIR.mkdir(parents=True, exist_ok=True)

    for rel in UPSTREAM_FILES:
        dest = download_file(rel)
        print(f"Fetched {rel} ({dest.stat().st_size} bytes)")

    # Write GPL-3.0 LICENSE at repo root with attribution
    upstream_license = (VENDOR_DIR / "LICENSE.txt").read_text(encoding="utf-8", errors="replace")
    notice = (
        "GumimiCGM — iOS CGM companion app for Sibionics sensors\n"
        "Derived from and containing protocol/algorithm code ported from:\n"
        "  - JugglucoNG (https://github.com/ctqvva/JugglucoNG) by ctqvva and contributors\n"
        "  - Juggluco (https://github.com/j-kaltes/Juggluco) by Jaap Korthals Altes\n\n"
        "Licensed under the GNU General Public License v3.0 (GPL-3.0).\n"
        "=========================================================================\n\n"
    )
    (ROOT / "LICENSE").write_text(notice + upstream_license, encoding="utf-8")

    # Populate Resources/Demo/demo_sibionics_trace.csv from real device trace (up to 480 rows)
    device_trace = VENDOR_DIR / "Common/src/test/resources/sibionics_v116a_device_trace.csv"
    lines = device_trace.read_text(encoding="utf-8").splitlines()
    if len(lines) < 2:
        raise RuntimeError("sibionics_v116a_device_trace.csv is unexpectedly empty")
    demo_lines = lines[: min(len(lines), 481)]
    (DEMO_DIR / "demo_sibionics_trace.csv").write_text("\n".join(demo_lines) + "\n", encoding="utf-8")
    print(f"Created Resources/Demo/demo_sibionics_trace.csv with {len(demo_lines) - 1} data rows")
    return 0


if __name__ == "__main__":
    sys.exit(main())
