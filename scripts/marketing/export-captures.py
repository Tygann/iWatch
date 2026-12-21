#!/usr/bin/env python3
"""Export only the three intentionally named attachments, never XCTest diagnostics."""
import argparse
import json
import re
import shutil
import struct
from pathlib import Path

NAMES = ("dashboard", "movie-detail", "watchlist")
SIZE = (1206, 2622)
PNG_MAGIC = b"\x89PNG\r\n\x1a\n"

def captures(directory, width, height):
    result = {}
    raw = json.loads((directory / "manifest.json").read_text())
    test = [entry for entry in raw
            if re.search(r"MarketingCaptureUITests(?:/|\.)testCaptureThreeScreens\(\)$",
                         entry.get("testIdentifier", ""))]
    if len(test) != 1:
        raise ValueError(f"expected exactly one capture test, found {len(test)}")
    for att in test[0].get("attachments", []):
        title = att.get("suggestedHumanReadableName", "")
        name = next((n for n in NAMES if re.match(
            rf"^iwatch-marketing-{n}(?:$|[_.])", title, re.I)), None)
        if not name:
            continue
        source = att.get("exportedFileName", "")
        if source != Path(source).name or not source or name in result or att.get("isAssociatedWithFailure"):
            raise ValueError(f"invalid or duplicate attachment for {name}")
        file = directory / source
        if file.is_symlink() or not file.is_file():
            raise ValueError(f"missing/unsafe file for {name}")
        with file.open("rb") as png:
            header = png.read(24)
            if len(header) != 24 or header[:8] != PNG_MAGIC or header[12:16] != b"IHDR":
                raise ValueError(f"{name} is not a PNG")
            if struct.unpack(">II", header[16:24]) != (width, height):
                raise ValueError(f"{name} has unexpected dimensions")
        result[name] = file
    if result.keys() != set(NAMES):
        raise ValueError(f"missing captures: {', '.join(sorted(set(NAMES) - result.keys()))}")
    return result

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("attachments", type=Path)
    p.add_argument("output", type=Path)
    p.add_argument("--base-sha", required=True)
    p.add_argument("--working-tree-status", choices=("clean", "local-patch"), required=True)
    p.add_argument("--device", default="iPhone 17")
    p.add_argument("--runtime", required=True)
    p.add_argument("--xcode-version", required=True)
    a = p.parse_args()
    files = captures(a.attachments, *SIZE)
    a.output.mkdir(parents=True, exist_ok=False)
    for scene, source in files.items():
        shutil.copyfile(source, a.output / f"{scene}.png")
    data = {"schemaVersion": 1, "app": "iWatch", "fixture": "synthetic-iwatch-en-US-v1", "locale": "en-US",
            "captureSource": "iOS Simulator (not an illustration)", "build": {
                "baseSHA": a.base_sha, "workingTreeStatus": a.working_tree_status, "device": a.device,
                "runtime": a.runtime, "xcode": a.xcode_version}, "width": SIZE[0], "height": SIZE[1],
            "files": [f"{x}.png" for x in NAMES]}
    (a.output / "capture.json").write_text(json.dumps(data, indent=2) + "\n")

if __name__ == "__main__":
    main()
