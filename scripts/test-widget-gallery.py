"""Source-level privacy and routing guards; Xcode previews cover rendering."""
import re
import unittest
from pathlib import Path

SOURCE = (Path(__file__).resolve().parents[1] / "iWatchWidgets/LibraryWidgets.swift").read_text()


class WidgetGalleryTests(unittest.TestCase):
    def test_gallery_snapshot_does_not_read_personal_data(self):
        self.assertRegex(SOURCE, r"context.isPreview \? sample\(\) : entry")
        timeline = SOURCE.split("func getTimeline", 1)[1].split("private func saved", 1)[0]
        self.assertNotIn("sample()", timeline)
        self.assertIn("let snapshot = saved()", timeline)

    def test_original_art_only_used_for_gallery_entries(self):
        self.assertEqual(SOURCE.count("isSample: true"), 1)
        self.assertIn("var isSample = false", SOURCE)
        self.assertEqual(SOURCE.count("sampleIndex: entry.isSample ?"), 2)
        self.assertRegex(SOURCE, r"else if let sampleIndex\s*\{\s*GalleryPoster")
        self.assertIn("Canvas {", SOURCE)

    def test_supported_previews_use_the_same_sample_and_live_routes_survive(self):
        previews = re.findall(r'#Preview\("[^"]+", as: \.(system\w+)\).*?galleryEntry\(\.(\w+)\)',
                              SOURCE, re.S)
        self.assertCountEqual(previews, [(size, kind)
                                        for size in ("systemSmall", "systemMedium")
                                        for kind in ("continuing", "upcoming")])
        self.assertEqual(SOURCE.count("entry.isSample ? LibraryWidgetSnapshot.Route.shows.url : row.route.url"), 2)


if __name__ == "__main__":
    unittest.main()
