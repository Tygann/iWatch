"""Contract for the persistent screenshot-only R2 handoff."""
import hashlib
import io
import os
from datetime import datetime, timezone
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "ci_scripts"))
from marketing_r2 import fixture_path, signed_request, get_fixture, HOST
NOW = datetime(2026, 12, 22, 2, 0, tzinfo=timezone.utc)
SHA = hashlib.sha256(b"fixture").hexdigest()
KEY = "a" * 32
SECRET = "b" * 64

class R2Tests(unittest.TestCase):
    def test_pinned_paths(self):
        self.assertEqual(fixture_path("iwatch", SHA), f"/marketing-fixtures/approved/iwatch/{SHA}.tgz")
        self.assertEqual(fixture_path("renfo", SHA), f"/marketing-fixtures/approved/renfo/{SHA}.zip")
        for app, digest in [("other", SHA), ("../renfo", SHA), ("iwatch", "x"), ("renfo", SHA+"/x")]:
            with self.assertRaises(ValueError): fixture_path(app, digest)
    def test_signed_request_is_header_only_and_exact_host(self):
        r = signed_request("iwatch", SHA, KEY, SECRET, now=NOW)
        self.assertEqual(r.full_url, "https://" + HOST + fixture_path("iwatch", SHA))
        self.assertEqual(r.get_method(), "GET")
        self.assertNotIn(SECRET, str(r.headers))
        self.assertNotIn("?", r.full_url)
        self.assertIn("20261222/auto/s3/aws4_request", r.get_header("Authorization"))
        self.assertIn("SignedHeaders=host;x-amz-content-sha256;x-amz-date", r.get_header("Authorization"))
        self.assertEqual(r.get_header("X-amz-date"), "20261222T020000Z")
        for key, secret in [("", SECRET), (KEY, ""), ("bad\nkey", SECRET)]:
            with self.assertRaises(ValueError): signed_request("iwatch", SHA, key, secret, now=NOW)
    def test_digest_and_size_and_credentials_removed(self):
        env={"MARKETING_R2_ACCESS_KEY_ID":KEY, "MARKETING_R2_SECRET_ACCESS_KEY":SECRET}
        with patch.dict(os.environ,env,clear=True), patch("marketing_r2.build_opener") as opener:
            opener.return_value.open.return_value=io.BytesIO(b"fixture")
            self.assertEqual(get_fixture("renfo",SHA,10), b"fixture")
            self.assertNotIn("MARKETING_R2_SECRET_ACCESS_KEY",os.environ)
        for payload, max_bytes in [(b"bad",10), (b"fixture",5)]:
            with patch.dict(os.environ,env,clear=True), patch("marketing_r2.build_opener") as opener:
                opener.return_value.open.return_value=io.BytesIO(payload)
                with self.assertRaises(ValueError): get_fixture("renfo",SHA,max_bytes)
    def test_missing_keys_fails_closed(self):
        with patch.dict(os.environ,{},clear=True), self.assertRaises(ValueError):
            get_fixture("renfo",SHA,10)
if __name__=="__main__": unittest.main()
