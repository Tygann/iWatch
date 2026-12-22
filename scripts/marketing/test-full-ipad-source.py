from pathlib import Path
import re
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]

class SourceContract(unittest.TestCase):
    def test_private_scheme_selects_only_ipad_matrix(self):
        scheme = ET.parse(ROOT / "iWatch.xcodeproj/xcshareddata/xcschemes/iWatch-FullIPadCapture.xcscheme").getroot()
        self.assertEqual([x.get("identifier") for x in scheme.findall(".//SelectedTests/Test")],
                         ["MarketingCaptureUITests/testCaptureFullIPadSet()"])
        self.assertEqual([x.get("key") for x in scheme.findall(".//EnvironmentVariable")],
                         ["IWATCH_FULL_IPAD_CAPTURE"])
        self.assertIsNone(scheme.find("./ArchiveAction"))

    def test_five_matrix_scenes_and_offline_fixture(self):
        test = (ROOT / "iWatchUITests/MarketingCaptureUITests.swift").read_text()
        self.assertEqual(set(re.findall(r'captureExactLandscape\("iwatch-marketing-dark-([a-z-]+)", requestCount: 5\)', test)),
                         {"shows", "episode-progress", "movie-watchlist", "movie-details", "search"})
        source = (ROOT / "iWatch/App/MarketingCapture.swift").read_text()
        self.assertIn('if fullMatrix {', source)
        self.assertIn('UITEST_MARKETING_SEVERANCE', source)
        self.assertIn('file.lastPathComponent == fileName', source)

if __name__ == "__main__":
    unittest.main()
