from pathlib import Path
import tempfile
import unittest

from capture_matrix import PROFILES, SCENES, expected_paths, validate_set


def png(width, height):
    return bytes.fromhex("89504e470d0a1a0a0000000d49484452") + width.to_bytes(4,"big") + height.to_bytes(4,"big")


class CaptureMatrixTests(unittest.TestCase):
    def test_native_matrix_uses_five_scenes_and_distinct_profiles(self):
        self.assertEqual(SCENES, ("shows", "episode-progress", "movie-watchlist", "search", "movie-details"))
        self.assertEqual(sum(len(expected_paths(profile)) for profile in PROFILES), 25)
        self.assertEqual(PROFILES["duo-outer"][:2], (1398, 2034))
        self.assertEqual(PROFILES["duo-inner"][:2], (2853, 2007))

    def fixture(self, root, profile):
        w, h, _, _ = PROFILES[profile]
        for relative in expected_paths(profile):
            path = root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(png(w, h))

    def test_every_scene_is_required_and_posture_is_checked(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.fixture(root, "duo-inner")
            self.assertEqual(len(validate_set(root, "duo-inner", "landscape", "unfolded")), 5)
            with self.assertRaises(ValueError):
                validate_set(root, "duo-inner", "landscape", "folded")
            (root / "dark" / "episode-progress.png").unlink()
            with self.assertRaises(ValueError):
                validate_set(root, "duo-inner", "landscape", "unfolded")

    def test_rejects_rotated_placeholder_and_symlink(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.fixture(root, "ipad")
            shot = root / "dark" / "shows.png"
            shot.write_bytes(png(2064, 2752))
            with self.assertRaises(ValueError):
                validate_set(root, "ipad", "landscape", None)
            shot.unlink()
            shot.symlink_to(root / "dark" / "search.png")
            with self.assertRaises(ValueError):
                validate_set(root, "ipad", "landscape", None)

    def test_iphone_requires_light_and_dark_while_other_lanes_reject_extras(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            self.fixture(base / "phone", "iphone")
            self.fixture(base / "outer", "duo-outer")
            self.assertEqual(len(validate_set(base / "phone", "iphone", "portrait", None)), 10)
            (base / "outer" / "dark" / "pilot.png").write_bytes(png(1398, 2034))
            with self.assertRaises(ValueError):
                validate_set(base / "outer", "duo-outer", "portrait", "folded")


if __name__ == "__main__":
    unittest.main()
