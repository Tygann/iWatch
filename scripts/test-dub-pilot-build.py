import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


HOOK = Path(__file__).resolve().parents[1] / "ci_scripts" / "ci_post_clone.sh"
REV = "a123456789abcdef0123456789abcdef01234567"


class DubPilotBuildTest(unittest.TestCase):
    def test_only_exact_internal_workflow_and_checkout_are_eligible(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "ci_scripts").mkdir()
            (root / "iWatch").mkdir()
            (root / "bin").mkdir()
            plist = root / "iWatch" / "Info.plist"
            hook = root / "ci_scripts" / HOOK.name
            shutil.copy2(HOOK, hook)
            for name, body in {
                "date": 'echo "$CLOCK"',
                "git": 'echo "$CHECKOUT_REV"',
                "plutil": '[ "$1" = -lint ] || printf "%s\n" "$4" > "$5"',
            }.items():
                program = root / "bin" / name
                program.write_text("#!/bin/sh\n" + body + "\n")
                program.chmod(0o755)
            valid = {
                "PATH": str(root / "bin") + os.pathsep + os.environ["PATH"],
                "CI_XCODE_CLOUD": "TRUE",
                "CI_WORKFLOW_ID": "9d1f80df-4e9f-44d0-ab8e-4c4c8f01d1c6",
                "CI_BRANCH": "arc/iwatch-fast-preview",
                "CI_COMMIT": REV,
                "IWATCH_DUB_PILOT_COMMIT": REV,
                "CHECKOUT_REV": REV,
                "CLOCK": "1797206400",
            }
            for key, invalid in {
                "CI_XCODE_CLOUD": "",
                "CI_WORKFLOW_ID": "other-workflow",
                "CI_BRANCH": "main",
                "CI_COMMIT": "wrong-build",
                "IWATCH_DUB_PILOT_COMMIT": "YES",
                "CHECKOUT_REV": "different-checkout",
                "CLOCK": "1797724800",
            }.items():
                with self.subTest(key=key):
                    plist.write_text("unchanged")
                    subprocess.run([hook], env=valid | {key: invalid}, check=True)
                    self.assertEqual(plist.read_text(), "unchanged")
            subprocess.run([hook], env=valid, check=True)
            self.assertEqual(plist.read_text().strip(), "YES")


if __name__ == "__main__":
    unittest.main()
