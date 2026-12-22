from pathlib import Path
import json
import tempfile
import unittest

import private_matrix_inputs as stage


class PrivateMatrixInputs(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name)
        self.source = self.home/"source"
        self.source.mkdir()
        for name in stage.SEEDS:
            (self.source/name).write_text(json.dumps({"movies": [], "shows": [], "episodes": {}}))
        self.art = self.source/"QuiteValid123.jpg"
        self.art.write_bytes(b"\xff\xd8\xfffixture\xff\xd9")
        self.lock = stage.inventory(self.source)
        self.dest = self.home/ stage.DESTINATION

    def test_exact_manifest_stages_without_changing_bytes(self):
        stage.stage(self.source, self.dest, self.lock)
        self.assertEqual(stage.inventory(self.dest), self.lock)
        with self.assertRaises(FileExistsError):
            stage.stage(self.source, self.dest, self.lock)

    def test_mismatch_fails_before_destination_exists(self):
        self.art.write_bytes(b"\xff\xd8\xffchanged\xff\xd9")
        with self.assertRaises(ValueError):
            stage.stage(self.source, self.dest, self.lock)
        self.assertFalse(self.dest.exists())

    def test_rejects_extra_secret_names_symlinks_and_bad_images(self):
        for name in (".env", "private-token.json", "../private-token.json"):
            with self.assertRaises(ValueError):
                stage.checked_name(name)
        self.art.unlink()
        self.art.symlink_to(self.source / stage.SEEDS[0])
        with self.assertRaises(ValueError):
            stage.inventory(self.source)
        self.art.unlink()
        self.art.write_bytes(b"not a jpeg")
        with self.assertRaises(ValueError):
            stage.inventory(self.source)

if __name__ == "__main__":
    unittest.main()
