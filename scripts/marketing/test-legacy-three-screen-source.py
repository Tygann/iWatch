from pathlib import Path
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
SCHEMES = ROOT / "iWatch.xcodeproj/xcshareddata/xcschemes"

class LegacyThreeScreenContract(unittest.TestCase):
    def test_legacy_capture_isolated_from_default_verification_scheme(self):
        scheme = ET.parse(SCHEMES / "iWatch-LegacyThreeScreenCapture.xcscheme").getroot()
        self.assertEqual([x.get("identifier") for x in scheme.findall("./TestAction/Testables/TestableReference/SelectedTests/Test")],
                         ["MarketingCaptureUITests/testCaptureThreeScreens()"])
        self.assertEqual([(x.get("key"), x.get("value"), x.get("isEnabled")) for x in scheme.findall("./TestAction/EnvironmentVariables/EnvironmentVariable")],
                         [("IWATCH_MARKETING_CAPTURE", "1", "YES")])
        main = ET.parse(SCHEMES / "iWatch.xcscheme").getroot()
        self.assertEqual({x.get("BlueprintName") for x in main.findall("./TestAction/Testables/TestableReference/BuildableReference")},
                         {"iWatchTests", "iWatchUITests"})
        self.assertNotIn("IWATCH_MARKETING_CAPTURE", [x.get("key") for x in main.findall("./TestAction/EnvironmentVariables/EnvironmentVariable")])
        script = (ROOT / "scripts/marketing/capture-iwatch.sh").read_text()
        self.assertIn("-scheme iWatch-LegacyThreeScreenCapture -configuration Debug", script)
        self.assertIn("-only-testing:iWatchUITests/MarketingCaptureUITests/testCaptureThreeScreens", script)
        self.assertIn("TEST_RUNNER_IWATCH_MARKETING_CAPTURE=1", script)

if __name__ == "__main__":
    unittest.main()
