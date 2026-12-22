from pathlib import Path
import sys
import unittest
import struct
import subprocess
import tempfile
from unittest.mock import patch
import uuid
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/"ci_scripts"))
import iwatch_landscape_probe as probe
from iwatch_landscape_probe import EXPECTED,MAGIC,MODEL,RUNTIME,verify_device,verify_png,validated_request_count

class ProbeTests(unittest.TestCase):
    def test_matrix_request_is_separate_from_the_single_shot_protocol(self):
        self.assertEqual(validated_request_count(None), ("iwatch-apple-landscape-probe.request", 1))
        self.assertEqual(validated_request_count("--five-scenes"), ("iwatch-apple-ipad-matrix.request", 5))
        with self.assertRaises(ValueError):
            validated_request_count("--unbounded")

    def test_watcher_checks_and_services_exactly_five_native_requests(self):
        udid = str(uuid.uuid4()).upper()
        nonces = [str(uuid.uuid4()).upper() for _ in range(5)]
        expected_png = MAGIC + struct.pack(">II", *EXPECTED)
        with tempfile.TemporaryDirectory() as tmp:
            runner = Path(tmp) / udid
            (runner / "tmp").mkdir(parents=True)
            request = runner / "tmp" / "iwatch-apple-ipad-matrix.request"
            request.write_text(nonces[0])
            delivered = []
            replace = probe.os.replace

            def simctl(*args):
                if args[0] == "list":
                    return ('{"devices":{"%s":[{"udid":"%s","deviceTypeIdentifier":"%s"}]}}'
                            % (RUNTIME, udid, MODEL)).encode()
                if args[0] == "get_app_container":
                    return str(runner).encode()
                self.assertIn("--display=1", args)
                self.assertEqual(args[1], udid)
                Path(args[-1]).write_bytes(expected_png)
                return b""

            def deliver(source, output):
                replace(source, output)
                delivered.append(output)
                if len(delivered) < len(nonces):
                    request.write_text(nonces[len(delivered)])

            with patch.object(probe, "simctl", side_effect=simctl), patch.object(probe.os, "replace", side_effect=deliver):
                probe.run(udid, "--five-scenes")
            self.assertEqual([item.name for item in delivered], [f"iwatch-landscape-{nonce}.png" for nonce in nonces])
            self.assertTrue(all(item.read_bytes() == expected_png for item in delivered))

    def test_ui_guard_uses_supported_ipad_idiom(self):
        source = (Path(__file__).resolve().parents[2] / "iWatchUITests" /
                  "MarketingCaptureUITests.swift").read_text()
        self.assertIn("UIDevice.current.userInterfaceIdiom, .pad", source)
        legacy, new = source.split("    private enum MatrixTarget", 1)
        self.assertNotIn("XCUIDevice.shared.hinge", legacy)
        self.assertEqual(source.count("XCUIDevice.shared.hinge"), 1)
        self.assertIn("if target.requiresHinge {", new)
        self.assertIn("#if compiler(>=6.4.4)\n            let hinge = try XCTUnwrap(XCUIDevice.shared.hinge", new)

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
