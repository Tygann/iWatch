#!/usr/bin/env python3
"""Exercise the CI guard using only deliberately fake fixture data."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCANNER = Path(__file__).with_name("check-committed-config.py").resolve()
MARKER = "CI_TEST_FIXTURE_" + "A" * 32


class ConfigurationGuardTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.git("init", "-q")
        self.git("config", "user.email", "ci-fixture@example.invalid")
        self.git("config", "user.name", "CI test fixture")
        self.base = self.commit()

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root, text=True).strip()

    def write(self, path, content):
        destination = self.root / path
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_text(content)

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-qm", "fixture", "--allow-empty")
        return self.git("rev-parse", "HEAD")

    def scan(self, *args):
        result = subprocess.run([sys.executable, SCANNER, *args], cwd=self.root, capture_output=True, text=True)
        self.assertNotIn(MARKER, result.stdout + result.stderr)
        return result.returncode

    def test_example_template_is_allowed(self):
        self.write("iWatch/Secrets.example.plist", f'TMDB_API_KEY = "{MARKER}"\n')
        self.commit()
        self.assertEqual(self.scan("--base", self.base), 0)

    def test_accepts_clean_head_but_rejects_secret_added_and_removed_in_range(self):
        self.write("test.env", f'TMDB_API_KEY = "{MARKER}"\n')
        contaminated = self.commit()
        (self.root / "test.env").unlink()
        self.commit()
        self.assertEqual(self.scan(), 0)
        self.assertEqual(self.scan("--base", self.base), 1)
        self.assertEqual(self.scan("--base", contaminated), 0)

    def test_rejects_local_plist_without_logging(self):
        self.write("iWatch/Secrets.plist", f"<string>{MARKER}</string>\n")
        self.commit()
        self.assertEqual(self.scan("--base", self.base), 1)

    def test_fails_closed_if_base_unavailable(self):
        self.assertEqual(self.scan("--base", "nonexistent-ref"), 2)


if __name__ == "__main__":
    unittest.main()
