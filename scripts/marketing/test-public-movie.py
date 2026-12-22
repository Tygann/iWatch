import hashlib
from pathlib import Path
import tempfile
import sys
import unittest
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/"ci_scripts"))
from public_movie_inputs import ASSETS, check_bytes, fit

class PublicCapture(unittest.TestCase):
    def test_only_public_pinned_input(self):
        self.assertEqual(len(ASSETS), 2)
        for name, (url, sha) in ASSETS.items():
            self.assertTrue(name.startswith("public-capture-br2049-"))
            self.assertRegex(url, r"^https://image\.tmdb\.org/t/p/w(500|1280)/[a-zA-Z0-9]+\.jpg$")
            self.assertRegex(sha, r"^[0-9a-f]{64}$")
    def test_fails_for_html_and_mismatched_hash(self):
        with self.assertRaises(ValueError): check_bytes(b"not a jpeg","0"*64)
        fixture=b"\xff\xd8\xff" + 1200*b"x" + b"\xff\xd9"
        with self.assertRaises(ValueError): check_bytes(fixture,"0"*64)
        check_bytes(fixture,hashlib.sha256(fixture).hexdigest())
    def test_destination_no_symlink(self):
        with tempfile.TemporaryDirectory() as root:
            outer=Path(root)
            (outer/"outside").mkdir()
            (outer/"images").symlink_to(outer/"outside")
            with self.assertRaises(ValueError): fit(outer/"images")
if __name__=="__main__":unittest.main()
