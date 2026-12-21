#!/usr/bin/env python3
"""Linux-safe tests for the strict capture export contract."""
from pathlib import Path
import json
import struct
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("export-captures.py")
NAMES = ("dashboard", "movie-detail", "watchlist")
MAGIC = b"\x89PNG\r\n\x1a\n" + struct.pack(">I4s", 13, b"IHDR")

class ExportTest(unittest.TestCase):
    def launch(self, tweak=None, dimensions=(1206,2622)):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            dest = root / "out"
            att = []
            for key in NAMES:
                (root / (key + ".png")).write_bytes(MAGIC + struct.pack(">II", *dimensions))
                att.append({"exportedFileName": key + ".png",
                            "suggestedHumanReadableName": f"iwatch-marketing-{key}_0_ABCD.png"})
            att.append({"exportedFileName": "unexpected.png", "suggestedHumanReadableName": "System Screenshot"})
            if tweak:
                tweak(att)
            (root / "manifest.json").write_text(json.dumps([
                {"testIdentifier": "MarketingCaptureUITests/testCaptureThreeScreens()", "attachments": att},
                {"testIdentifier": "OtherTests/testPrivateContent()", "attachments": att}
            ]))
            result=subprocess.run([sys.executable, str(SCRIPT), str(root), str(dest),
                                   "--base-sha", "public-ref", "--working-tree-status", "clean",
                                   "--runtime", "iOS-27-2", "--xcode-version", "Xcode"], capture_output=True)
            return result.returncode, (sorted(p.name for p in dest.iterdir()) if dest.exists() else [])

    def test_only_intentionally_named_screens(self):
        self.assertEqual(self.launch(), (0, ["capture.json", "dashboard.png", "movie-detail.png", "watchlist.png"]))

    def test_duplicate_is_rejected(self):
        self.assertNotEqual(self.launch(lambda a:a.append(a[0]))[0], 0)

    def test_missing_does_not_create_output(self):
        code, files=self.launch(lambda a:a.pop(0))
        self.assertNotEqual(code, 0)
        self.assertEqual(files, [])

    def test_unexpected_size_rejected(self):
        self.assertNotEqual(self.launch(dimensions=(100,100))[0], 0)

    def test_external_source_and_failure_rejected(self):
        self.assertNotEqual(self.launch(lambda a:a[0].update(exportedFileName="../dashboard.png"))[0], 0)
        self.assertNotEqual(self.launch(lambda a:a[0].update(isAssociatedWithFailure=True))[0], 0)

if __name__ == "__main__":
    unittest.main()
