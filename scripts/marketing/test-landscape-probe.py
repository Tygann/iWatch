from pathlib import Path
import sys
import unittest
import struct
import subprocess
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/"ci_scripts"))
from iwatch_landscape_probe import EXPECTED,MAGIC,MODEL,RUNTIME,verify_device,verify_png

class ProbeTests(unittest.TestCase):
    def test_ui_guard_uses_supported_ipad_idiom(self):
        source = (Path(__file__).resolve().parents[2] / "iWatchUITests" /
                  "MarketingCaptureUITests.swift").read_text()
        self.assertIn("UIDevice.current.userInterfaceIdiom, .pad", source)
        self.assertNotIn("XCUIDevice.shared.hinge", source)

    def test_native_landscape_only(self):
        verify_png(MAGIC+struct.pack(">II",*EXPECTED))
        with self.assertRaises(ValueError): verify_png(MAGIC+struct.pack(">II",2064,2752))
        with self.assertRaises(ValueError): verify_png(b"not a png")
    def test_exact_model_runtime_and_id_required(self):
        valid={"devices":{RUNTIME:[{"udid":"single","deviceTypeIdentifier":MODEL}]}}
        verify_device(valid,"single")
        with self.assertRaises(ValueError): verify_device(valid,"other")
        with self.assertRaises(ValueError): verify_device({"devices":{"iOS 27.2":valid["devices"][RUNTIME]}},"single")
        valid["devices"][RUNTIME][0]["deviceTypeIdentifier"]=MODEL.replace("13-inch","11-inch")
        with self.assertRaises(ValueError): verify_device(valid,"single")

    def test_pre_hook_requires_the_exact_workflow_and_test_phase(self):
        hook=Path(__file__).resolve().parents[2]/"ci_scripts"/"ci_pre_xcodebuild.sh"
        env={"IWATCH_LANDSCAPE_PROBE":"1", "CI_XCODEBUILD_ACTION":"test-without-building",
             "CI_WORKFLOW":"iPad Capture Probe"}
        def check(**overrides):
            return subprocess.run(["/bin/bash",str(hook)],env={**env,**overrides},capture_output=True)
        self.assertEqual(check(CI_WORKFLOW="Default").returncode,0)
        self.assertEqual(check(CI_XCODEBUILD_ACTION="archive").returncode,0)
        self.assertEqual(check(IWATCH_LANDSCAPE_PROBE="0").returncode,0)
        ready=check()
        self.assertNotEqual(ready.returncode,0)
        self.assertIn(b"did not nominate a test device",ready.stderr)
        self.assertEqual(check(CI_TEST_DESTINATION_UDID="unused",
                               CI_TEST_DESTINATION_DEVICE_TYPE="iPhone 18 Pro").returncode,65)

if __name__=="__main__": unittest.main()
