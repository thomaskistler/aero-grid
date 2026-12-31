# SPDX-License-Identifier: GPL-2.0-only
"""Verify exact native menu icon alpha and inverse selection artwork offline."""
import hashlib
from pathlib import Path
import unittest
import xml.etree.ElementTree as ET

from tool_test_support import load_tool

ROOT = Path(__file__).resolve().parents[1]
tiles = load_tool("menu_tiles", "generate-menu-tiles.py")
capture = load_tool("menu_capture", "capture-editor.py")


class MenuTilesTests(unittest.TestCase):
    def test_title_uses_approved_wordmark_without_a_substitute_font(self):
        title = ET.parse(ROOT / "src/WIDGETS/AeroGrid/assets/menu-title.svg").getroot()
        reference = ET.parse(ROOT / "docs/assets/branding/aerogrid-logo.svg").getroot()
        wordmark = title.find(".//*[@id='wordmark']")
        approved = reference.find(".//*[@id='wordmark']")
        self.assertIsNotNone(wordmark)
        self.assertEqual(wordmark.get("fill"), "#000000")
        self.assertEqual(wordmark.get("transform"), approved.get("transform"))
        self.assertEqual(wordmark.get("fill-rule"), approved.get("fill-rule"))
        self.assertEqual([path.attrib for path in wordmark], [path.attrib for path in approved])
        self.assertEqual(title.findall(".//{http://www.w3.org/2000/svg}text"), [])
        self.assertEqual(title.findall(".//{http://www.w3.org/2000/svg}image"), [])

    def test_title_tab_dimensions_and_colors(self):
        for size in tiles.DISPLAYS.values():
            rows = tiles.png.read_png(ROOT / f"src/WIDGETS/AeroGrid/assets/menu-title-{size}.png")
            self.assertEqual(len(rows), int(25 * size / 45 + 0.5))
            self.assertEqual(len(rows[0]), int(122 * size / 45 + 0.5))
            colors = {pixel[:3] for row in rows for pixel in row if pixel[3] == 255}
            self.assertIn((0, 0, 0), colors)
            self.assertIn((255, 255, 255), colors)
            self.assertEqual(rows[-1][0][3], 0, "title tab must taper on both sides")

    def test_native_dimensions_and_inverse_artwork(self):
        sizes = {36: 24, 45: 30, 62: 41}
        for size, dimension in sizes.items():
            for icon in tiles.ICONS:
                images = {}
                for name, foreground in (("black", 0), ("white", 255)):
                    path = ROOT / f"src/WIDGETS/AeroGrid/assets/menu-{icon}-{name}-{size}.png"
                    rows = tiles.png.read_png(path)
                    self.assertEqual(len(rows), dimension)
                    self.assertTrue(all(len(row) == dimension for row in rows))
                    self.assertTrue(all(pixel[:3] == (foreground,) * 3 for row in rows for pixel in row))
                    images[name] = bytes(pixel[3] for row in rows for pixel in row)
                self.assertEqual(images["white"], images["black"], "selection only changes foreground color")
                self.assertIn(0, images["white"])
                self.assertIn(255, images["white"])
                self.assertGreater(len(set(images["white"])), 2, "retain the native antialiased line art")

    def test_official_v212_masks_are_not_rescaled_or_replaced(self):
        # SHA256 of 255 - grayscale in the official v2.12.0 mask_menu_*.png.
        expected = {
            ("model", 36): "3eb087a537fa618ba339155ed54962ddaf9d01f049ec60ef3606e383cecf1dac",
            ("theme", 36): "bf852c5d4f1be02f69fc4010ee35d63baeba4f535a09713cba92953f030d91ad",
            ("stats", 36): "855b4bbf069bb848fa614c687f7794824e2793094f9529e32a5b726a3ecd2f52",
            ("notes", 36): "8627cdb18be1f62df8dc66192dbf4010936d687822cb0040343fe8190de4bf67",
            ("model", 45): "1650222969f41623cbf6a5fc08e5a4e1b8cb7d57db5413c87b715fe99601cb1c",
            ("theme", 45): "5ad3e1eab025bf20e18e64f47fa87fb5a2bbf65e48d9aedd49919475562bf294",
            ("stats", 45): "658fcc0aa0f1d50675c41aaae4d3a0b223ccf24e27cf4446e4b71b385424985e",
            ("notes", 45): "0d49dafa2dc0a450c112218385d5e9edf28b7479ac900da5aed327cf4eb1aaaa",
            ("model", 62): "2c58417f8fad8867dd26e3af5b64c50eb9fc70ceeb22c6255e42cf60c00fc8fc",
            ("theme", 62): "2cde45a04134bff6b767940a71ec14af625463c608086fbddb3f7360f5350039",
            ("stats", 62): "fb4e05fb137d64bda383e21cfaf7d3d4841a3c3bbd786624f0be0c7fd19ee4e8",
            ("notes", 62): "4ba86545e0422de9cac0147548f6003a38648d08d2a82a59187aa2f210ed9f6b",
        }
        for (icon, size), digest in expected.items():
            rows = tiles.png.read_png(ROOT / f"src/WIDGETS/AeroGrid/assets/menu-{icon}-white-{size}.png")
            alpha = bytes(pixel[3] for row in rows for pixel in row)
            self.assertEqual(hashlib.sha256(alpha).hexdigest(), digest)

    def test_frame_verification_rejects_missing_or_wrong_inverse_artwork(self):
        rows = [bytearray(480 * 3) for _ in range(272)]

        def rectangle(left, top, width, height, value):
            for y in range(top, top + height):
                rows[y][left * 3:(left + width) * 3] = bytes([value] * width * 3)

        rectangle(208, 58, 64, 10, 255)
        rectangle(34, 49, 412, 3, 255)
        rectangle(180, 53, 120, 21, 255)
        rectangle(46, 81, 88, 80, 255)
        rectangle(81, 90, 12, 12, 0)
        for left in (181, 281, 381):
            rectangle(left, 90, 12, 12, 255)
        self.assertEqual(capture.verify_menu_grid(rows, 1)["selected"], 1)
        rectangle(34, 49, 412, 3, 0)
        with self.assertRaisesRegex(RuntimeError, "title rule"):
            capture.verify_menu_grid(rows, 1)
        rectangle(34, 49, 412, 3, 255)
        with self.assertRaisesRegex(RuntimeError, "invert"):
            capture.verify_menu_grid(rows, 2)
        rectangle(81, 90, 12, 12, 255)
        with self.assertRaisesRegex(RuntimeError, "icon is missing"):
            capture.verify_menu_grid(rows, 1)


if __name__ == "__main__":
    unittest.main()
