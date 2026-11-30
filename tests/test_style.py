"""Run with Python 3 and the factory Subtitle.moti from a supported Final Cut installation."""
from collections import Counter
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
STYLESHEET = ROOT / "Style/SF Outline.xsl"
FACTORY = Path(sys.argv.pop(1))


def transform(source):
    return subprocess.run(
        ["/usr/bin/xsltproc", "--nonet", str(STYLESHEET), "-"],
        input=source, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )


class SubtitleStyleTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.original_bytes = FACTORY.read_bytes()
        cls.original = ET.fromstring(cls.original_bytes)
        result = transform(cls.original_bytes)
        if result.returncode:
            raise RuntimeError(result.stderr.decode())
        cls.output = ET.fromstring(result.stdout)
        cls.text_node = next(n for n in cls.output.iter("scenenode") if n.find("style") is not None)
        cls.style = cls.text_node.find("style")

    def test_native_objects_and_behavior_wiring_survive(self):
        # Reconstructing a partial scene can pass an XML syntax check and crash Motion at import.
        graph_tags = {"factory", "scenenode", "style", "layer", "behavior", "footage",
                      "channelBehavior", "target", "timing", "timemarker"}
        def graph(root):
            return Counter((n.tag, tuple(sorted(n.attrib.items()))) for n in root.iter() if n.tag in graph_tags)
        self.assertEqual(graph(self.original), graph(self.output))

    def test_preserves_original_and_builds_identically_twice(self):
        self.assertEqual(self.original_bytes, FACTORY.read_bytes())
        self.assertEqual(transform(self.original_bytes).stdout, transform(self.original_bytes).stdout)

    def test_title_is_editable_and_not_flattened(self):
        text = self.text_node.findtext("parameter[@name='Object']/parameter[@name='Text']/text")
        run = self.text_node.find("styleRun")
        self.assertEqual(text, "Your caption")
        self.assertEqual(int(run.get("length")), len(text.encode("utf-16-le")) // 2)
        self.assertEqual(run.get("style"), self.style.get("id"))

    def test_white_bold_face_and_black_outline(self):
        self.assertEqual(self.style.findtext("parameter[@name='Font']/font"), "SFProDisplay-Bold")
        face = self.style.find("parameter[@name='Face']")
        edge = self.style.find("parameter[@name='Outline']")
        self.assertFalse(int(edge.get("flags")) & 32768, "Motion disables a style group with this flag")
        for group, expected in ((face, 1), (edge, 0)):
            channels = group.findall("parameter[@name='Color']/parameter")
            self.assertEqual({c.get("name"): float(c.get("value")) for c in channels},
                             dict.fromkeys(["Red", "Green", "Blue"], expected))
        self.assertGreater(float(edge.find("parameter[@name='Width']").get("value")), 0)
        self.assertAlmostEqual(float(self.style.find("parameter[@name='Size']").get("value")) * 1.2 / 2, 92.5, places=2)

    def test_bottom_aligned_with_consistent_wide_margins(self):
        obj = self.text_node.find("parameter[@name='Object']")
        cached = self.text_node.find("paragraphMarginsCached")
        for side in ["Left", "Right", "Bottom", "Top"]:
            self.assertEqual(cached.get(side.lower()), obj.find(f"parameter[@name='{side} Margin']").get("value"))
        self.assertEqual(float(cached.get("left")), -float(cached.get("right")))
        self.assertEqual(obj.find("parameter[@name='Alignment']/parameter[@name='Vertical Alignment']").get("value"), "2")
        self.assertEqual(self.text_node.find("paragraphStyle/parameter[@name='Alignment']").get("value"), "1")
        bottom_snapshots = [float(n.get("value")) for n in self.text_node.findall(".//parameter[@name='Bottom Margin']/curve")]
        self.assertIn(float(cached.get("bottom")), bottom_snapshots)

    def test_static_type_on_transparent_background(self):
        opacity = self.output.find(".//scenenode[@name='Shape']/parameter[@name='Properties']//parameter[@name='Opacity']")
        self.assertEqual(float(opacity.get("value")), 0)
        animation = self.output.find(".//scenenode[@name='Animation Style']/parameter[@name='Object']/parameter[@name='Animation Style']")
        self.assertEqual(float(animation.get("value")), 0)

    def test_install_reinstall_and_protection_of_edits(self):
        builder = ROOT / "Style/build-title.zsh"
        with tempfile.TemporaryDirectory(prefix="SF Outline test ") as tmp:
            destination = Path(tmp) / "Titles" / "SF Outline"
            command = [str(builder), str(FACTORY.resolve()), str(destination)]
            subprocess.run(command, check=True)
            title = destination / "SF Outline.moti"
            self.assertTrue(title.read_bytes().startswith(b'<?xml'))
            self.assertTrue((destination / "large.png").is_file())
            self.assertTrue((destination / "small.png").is_file())
            originally_written = title.stat().st_mtime_ns
            subprocess.run(command, check=True)
            self.assertEqual(originally_written, title.stat().st_mtime_ns)
            custom = title.read_bytes().replace(b"Your caption", b"Custom title")
            title.write_bytes(custom)
            blocked = subprocess.run(command, capture_output=True)
            self.assertNotEqual(blocked.returncode, 0)
            self.assertEqual(title.read_bytes(), custom)

    def test_bad_update_preserves_existing_title(self):
        builder = ROOT / "Style/build-title.zsh"
        with tempfile.TemporaryDirectory() as tmp:
            destination = Path(tmp) / "SF Outline"
            subprocess.run([str(builder), str(FACTORY.resolve()), str(destination)], check=True)
            title = destination / "SF Outline.moti"
            expected = title.read_bytes()
            invalid = Path(tmp) / "unrecognized.moti"
            invalid.write_text("<ozml/>")
            result = subprocess.run([str(builder), str(invalid), str(destination)], capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(title.read_bytes(), expected)

    def test_unknown_factory_layout_fails_closed(self):
        result = transform(b"<ozml><scene/></ozml>")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, b"")


if __name__ == "__main__":
    unittest.main(verbosity=2)
