import unittest
from public_movie_result import select, png_size, PNG
import struct

class NativeProof(unittest.TestCase):
    def setUp(self):
        self.d={"modelName":"iPad Pro 13-inch (M5)","architecture":"arm64","platform":"iOS Simulator","osVersion":"27.3","osBuildNumber":"24C64","deviceId":"1"}
        self.s={"result":"Passed","passedTests":1,"failedTests":0,"skippedTests":0,"devicesAndConfigurations":[{"device":self.d}]}
        self.a={"suggestedHumanReadableName":"iwatch-marketing-dark-movie-details-public_0_uuid.png","exportedFileName":"capture.png","deviceId":"1","isAssociatedWithFailure":False}
        self.m=[{"testIdentifier":"MarketingCaptureUITests/testCapturePublicMovieScene()","attachments":[self.a]}]

    def test_one_real_attachment_only(self):
        self.assertEqual(select(self.s,self.m)[0],"capture.png")

    def test_fake_mode_or_unverified_device_cannot_pass(self):
        self.a["suggestedHumanReadableName"]="iwatch-marketing-synthetic-ipad-landscape_0_uuid.png"
        with self.assertRaises(ValueError):select(self.s,self.m)
        self.d["modelName"]="iPad"
        with self.assertRaises(ValueError):select(self.s,self.m)

    def test_bad_path_duplicates_and_unfinished_are_rejected(self):
        self.m[0]["attachments"]*=2
        with self.assertRaises(ValueError):select(self.s,self.m)
        self.m[0]["attachments"].pop()
        self.a["exportedFileName"]="../capture.png"
        with self.assertRaises(ValueError):select(self.s,self.m)
        self.s["result"]="Failed"
        with self.assertRaises(ValueError):select(self.s,self.m)

    def test_undistorted_expected_size(self):
        self.assertEqual(png_size(PNG+struct.pack(">II",2752,2064)),(2752,2064))
        with self.assertRaises(ValueError):png_size(b"wrong")
if __name__=="__main__":unittest.main()
