from pathlib import Path
import unittest
import xml.etree.ElementTree as ET

from capture_matrix import PROFILES
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[2]/"ci_scripts"))
import iwatch_landscape_probe as probe

ROOT = Path(__file__).resolve().parents[2]


class PhoneDuoContract(unittest.TestCase):
    def test_exact_selectors_and_no_archive(self):
        folder = ROOT/"iWatch.xcodeproj/xcshareddata/xcschemes"
        for suffix, case, token in (
                ("FullPhoneCapture", "testCaptureFullPhoneSet", "IWATCH_FULL_PHONE_CAPTURE"),
                ("FullDuoFoldedCapture", "testCaptureFullDuoFoldedSet", "IWATCH_FULL_DUO_FOLDED_CAPTURE"),
                ("FullDuoUnfoldedCapture", "testCaptureFullDuoUnfoldedSet", "IWATCH_FULL_DUO_UNFOLDED_CAPTURE")):
            scheme = ET.parse(folder/f"iWatch-{suffix}.xcscheme").getroot()
            self.assertEqual([x.get("identifier") for x in scheme.findall(".//SelectedTests/Test")],
                             [f"MarketingCaptureUITests/{case}()"])
            self.assertEqual([x.get("key") for x in scheme.findall(".//EnvironmentVariable")], [token])
            self.assertIsNone(scheme.find("./ArchiveAction"))

    def test_duo_native_framebuffer_cannot_use_ipad_destination(self):
        spec = probe.capture_spec("--duo-unfolded")
        self.assertEqual(spec.display, 3)
        self.assertEqual(spec.geometry, PROFILES["duo-inner"][:2])
        self.assertEqual(spec.requests, 5)
        with self.assertRaises(ValueError):
            probe.verify_device({"devices": {probe.RUNTIME: [{"udid": "id", "deviceTypeIdentifier": probe.MODEL}]}},
                                "id", spec.model_types)
        probe.verify_device({"devices": {probe.RUNTIME: [{"udid": "id", "deviceTypeIdentifier": probe.DUO_MODEL}]}},
                            "id", spec.model_types)
        self.assertEqual(probe.capture_spec(None).display, 1)

if __name__ == "__main__":
    unittest.main()
