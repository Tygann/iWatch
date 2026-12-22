from datetime import datetime, timezone
import hashlib
import io
import json
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "ci_scripts"))
from cloud_matrix_inputs import authorize_get, stage_download, validate_archive

NOW = datetime(2026, 12, 22, 2, 0, tzinfo=timezone.utc)
PATH = "https://" + "1"*32 + ".r2.cloudflarestorage.com/ledger/iwatch-matrix/capture.tgz"
QUERY = ("X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=key%2F20261222%2Fauto%2Fs3%2Faws4_request"
         "&X-Amz-Date=20261222T020000Z&X-Amz-Expires=900&X-Amz-SignedHeaders=host&X-Amz-Signature=" + "0"*64)


class CloudInputTests(unittest.TestCase):
    def fixture(self, prepend=None):
        fixture = json.dumps({"movies": [], "shows": [], "episodes": {}}).encode()
        files = {"marketseed.json": fixture, "marketseed-severance.json": fixture}
        lock = {"version": 1, "files": {n: hashlib.sha256(b).hexdigest() for n,b in files.items()}}
        entries = {"MarketingCaptureMatrixArt/"+n:b for n,b in files.items()}
        entries["private-matrix-input-lock.json"] = json.dumps(lock).encode()
        stream = io.BytesIO()
        with tarfile.open(fileobj=stream, mode="w:gz") as arc:
            if prepend:
                arc.addfile(prepend, io.BytesIO(b""))
            for name, data in entries.items():
                item=tarfile.TarInfo(name)
                item.size=len(data)
                arc.addfile(item, io.BytesIO(data))
        return stream.getvalue()

    def test_only_live_short_lived_r2_object_get_is_allowed(self):
        authorize_get(PATH+"?"+QUERY, NOW)
        bad = ["http://"+PATH.split("://",1)[1],
               PATH.replace(".r2.cloudflarestorage.com",".example.com"),
               PATH.replace("/iwatch-matrix/", "/other/")]
        for url in bad:
            with self.assertRaises(ValueError):
                authorize_get(url+"?"+QUERY, NOW)
        for query in [QUERY.replace("Expires=900", "Expires=7200"),
                      QUERY.replace("Date=20261222T020000Z", "Date=20261222T010000Z"),
                      QUERY+"&X-Amz-Expires=1"]:
            with self.assertRaises(ValueError):
                authorize_get(PATH+"?"+query, NOW)

    def test_exact_archive_hash_and_safe_file_inventory(self):
        good=self.fixture()
        with tempfile.TemporaryDirectory() as directory:
            dest=Path(directory)/"MarketingCaptureMatrixArt"
            with self.assertRaises(ValueError):
                stage_download(io.BytesIO(good), "0"*64, dest)
            self.assertFalse(dest.exists())
            stage_download(io.BytesIO(good), hashlib.sha256(good).hexdigest(), dest)
            self.assertTrue((dest/"marketseed-severance.json").is_file())

    def test_archive_rejects_links_and_non_allowlisted_entries(self):
        symlink=tarfile.TarInfo("MarketingCaptureMatrixArt/SomeSafe123456.jpg")
        symlink.type=tarfile.SYMTYPE
        symlink.linkname="/etc/passwd"
        for item in [symlink, tarfile.TarInfo("../unexpected"), tarfile.TarInfo("MarketingCaptureMatrixArt/marketseed.json")]:
            with tempfile.TemporaryDirectory() as directory, self.assertRaises(ValueError):
                validate_archive(io.BytesIO(self.fixture(item)), Path(directory))

    def test_only_exact_workflow_branch_scheme_action_and_destination(self):
        hook = ROOT/"ci_scripts/ci_pre_xcodebuild.sh"
        env = {"CI_XCODE_CLOUD":"TRUE", "CI_XCODE_SCHEME":"iWatch-MarketingCapture",
               "CI_WORKFLOW":"Marketing Matrix Duo Folded (Private)",
               "CI_BRANCH":"arc/iwatch-native-matrix", "IWATCH_MATRIX_PROFILE":"duo-outer",
               "CI_XCODEBUILD_ACTION":"test-without-building", "CI_TEST_DESTINATION_DEVICE_TYPE":"iPhone Duo",
               "CI_TEST_DESTINATION_RUNTIME":"iOS 27.3", "CI_TEST_DESTINATION_UDID":"11111111-1111-1111-1111-111111111111"}
        def run(**changes):
            return subprocess.run(["/bin/bash", str(hook)], env=dict(env, **changes), capture_output=True)
        self.assertEqual(run().returncode, 0)
        self.assertEqual(run(CI_WORKFLOW="Default").stderr, b"")
        self.assertEqual(run(CI_BRANCH="main").stderr, b"")
        self.assertEqual(run(CI_WORKFLOW="Marketing Matrix iPad (Private)").returncode, 65)
        self.assertEqual(run(CI_XCODEBUILD_ACTION="archive").returncode, 65)
        self.assertEqual(run(CI_XCODE_SCHEME="iWatch").returncode, 65)
        self.assertEqual(run(CI_TEST_DESTINATION_DEVICE_TYPE="iPhone").returncode, 65)
        self.assertEqual(run(CI_TEST_DESTINATION_RUNTIME="iOS 27.2").returncode, 65)
        self.assertEqual(run(CI_TEST_DESTINATION_UDID="booted").returncode, 65)

    def test_indexed_scheme_has_only_full_cloud_dispatcher(self):
        s=ET.parse(ROOT/"iWatch.xcodeproj/xcshareddata/xcschemes/iWatch-MarketingCapture.xcscheme").getroot()
        self.assertEqual([x.get("identifier") for x in s.findall(".//SelectedTests/Test")],
                         ["MarketingCaptureUITests/testCaptureFullCloudProfile()"])
        self.assertIsNone(s.find("ArchiveAction"))
        app=(ROOT/"iWatchUITests/MarketingCaptureUITests.swift").read_text()
        self.assertIn('environment["IWATCH_MATRIX_PROFILE"]', app)
        self.assertNotIn('environment["IWATCH_FIXTURE_URL"]', app)


if __name__ == "__main__":
    unittest.main()
