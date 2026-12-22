import unittest

from capture_matrix import SCENES
from full_ipad_result import CASE, select, select_profile


class ResultSelection(unittest.TestCase):
    def setUp(self):
        self.device = {"deviceId": "expected", "modelName": "iPad Pro 13-inch (M5)",
                       "architecture": "arm64", "platform": "iOS Simulator",
                       "osVersion": "27.3", "osBuildNumber": "24C64"}
        self.summary = {"result": "Passed", "passedTests": 1, "failedTests": 0, "skippedTests": 0,
                        "devicesAndConfigurations": [{"device": self.device}]}
        self.attachments = [
            {"suggestedHumanReadableName": f"iwatch-marketing-dark-{scene}_123.png",
             "exportedFileName": f"{i}.png", "deviceId": self.device["deviceId"], "isAssociatedWithFailure": False}
            for i, scene in enumerate(SCENES)
        ]
        self.manifest = [{"testIdentifier": CASE, "attachments": self.attachments}]

    def test_accepts_exact_five_attachments_from_the_exact_case(self):
        files, device = select(self.summary, self.manifest)
        self.assertIs(device, self.device)
        self.assertEqual(tuple(files), SCENES)

    def test_regular_phone_requires_two_theme_sets_and_exact_model(self):
        self.device["modelName"] = "iPhone 18 Pro"
        self.manifest[0]["testIdentifier"] = "MarketingCaptureUITests/testCaptureFullPhoneSet()"
        with self.assertRaises(ValueError):
            select_profile(self.summary, self.manifest, "iphone")
        self.attachments.extend(dict(item, suggestedHumanReadableName=item["suggestedHumanReadableName"].replace("-dark-", "-light-"),
                                     exportedFileName="light-"+item["exportedFileName"])
                                for item in list(self.attachments))
        files, _ = select_profile(self.summary, self.manifest, "iphone")
        self.assertEqual(len(files), 10)
        self.device["modelName"] = "iPhone 18 Pro Max"
        with self.assertRaises(ValueError):
            select_profile(self.summary, self.manifest, "iphone")

    def test_duo_folded_result_cannot_be_relabelled_unfolded(self):
        self.device["modelName"] = "iPhone Duo"
        self.manifest[0]["testIdentifier"] = "MarketingCaptureUITests/testCaptureFullDuoFoldedSet()"
        files, _ = select_profile(self.summary, self.manifest, "duo-outer")
        self.assertEqual(len(files), 5)
        with self.assertRaises(ValueError):
            select_profile(self.summary, self.manifest, "duo-inner")

    def test_rejects_misattributed_duplicate_missing_and_legacy_capture(self):
        self.attachments[0]["deviceId"] = "wrong"
        with self.assertRaises(ValueError):
            select(self.summary, self.manifest)
        self.attachments[0]["deviceId"] = "expected"
        self.attachments.append(self.attachments[0].copy())
        with self.assertRaises(ValueError):
            select(self.summary, self.manifest)
        self.attachments.pop()
        self.attachments.pop()
        with self.assertRaises(ValueError):
            select(self.summary, self.manifest)
        self.manifest[0]["testIdentifier"] = "MarketingCaptureUITests/testCapturePublicMovieScene()"
        with self.assertRaises(ValueError):
            select(self.summary, self.manifest)

if __name__ == "__main__":
    unittest.main()
