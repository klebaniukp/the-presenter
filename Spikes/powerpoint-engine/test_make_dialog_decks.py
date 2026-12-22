"""Tests for make-dialog-decks.py, on a tiny zip that stands in for a deck."""

import importlib.util
import pathlib
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ElementTree
import zipfile

sys.dont_write_bytecode = True  # keep the spike folder free of __pycache__
SCRIPT = pathlib.Path(__file__).with_name("make-dialog-decks.py")
SPEC = importlib.util.spec_from_file_location("make_dialog_decks", SCRIPT)
decks = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(decks)

NAMESPACES = (
    'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
    'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
    'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"'
)
PARTS = {
    "[Content_Types].xml": '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
                           '<Default Extension="xml" ContentType="application/xml"/></Types>',
    "ppt/theme/theme1.xml": f'<a:theme {NAMESPACES}><a:latin typeface="Calibri" panose="020F0502020204030204"/>'
                            '<a:ea typeface=""/></a:theme>',
    "ppt/slides/slide1.xml": f'<p:sld {NAMESPACES}><p:cSld><p:spTree>'
                             '<p:nvGrpSpPr><p:cNvPr id="1" name=""/></p:nvGrpSpPr>'
                             '<p:sp><p:nvSpPr><p:cNvPr id="7" name="Title"/></p:nvSpPr>'
                             '<a:latin typeface="+mn-lt"/></p:sp>'
                             '</p:spTree></p:cSld></p:sld>',
    "ppt/slides/_rels/slide1.xml.rels": f'<Relationships xmlns="{decks.PACKAGE_RELATIONSHIPS}"></Relationships>',
    "ppt/media/image1.bin": "untouched",
}


class MakeDialogDecksTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.folder = pathlib.Path(temporary.name)
        self.source = self.folder / "P1.pptx"
        self.write(PARTS)

    def write(self, parts):
        with zipfile.ZipFile(self.source, "w", zipfile.ZIP_DEFLATED) as deck:
            for name, text in parts.items():
                deck.writestr(name, text)

    def make(self):
        return decks.make_dialog_decks(self.source, self.folder / "out")

    def part(self, deck, name):
        with zipfile.ZipFile(deck) as archive:
            self.assertIsNone(archive.testzip())
            return archive.read(name).decode("utf-8", errors="replace")

    def test_leaves_the_source_unchanged(self):
        before = self.source.read_bytes()
        modified = self.source.stat().st_mtime_ns
        self.make()
        self.assertEqual(self.source.read_bytes(), before)
        self.assertEqual(self.source.stat().st_mtime_ns, modified)

    def test_names_the_three_decks(self):
        self.assertEqual(
            [path.name for path in self.make()],
            ["P1-truncated.pptx", "P1-missing-font.pptx", "P1-missing-video.pptx"])

    def test_truncated_deck_is_no_longer_a_zip(self):
        truncated = self.make()[0]
        self.assertLess(truncated.stat().st_size, self.source.stat().st_size)
        self.assertFalse(zipfile.is_zipfile(truncated))

    def test_missing_font_replaces_named_fonts_only(self):
        deck = self.make()[1]
        theme = self.part(deck, "ppt/theme/theme1.xml")
        self.assertIn(f'typeface="{decks.MISSING_FONT}" panose=', theme)
        self.assertNotIn("Calibri", theme)
        self.assertIn('<a:ea typeface=""/>', theme)
        self.assertIn('typeface="+mn-lt"', self.part(deck, "ppt/slides/slide1.xml"))
        self.assertEqual(self.part(deck, "ppt/media/image1.bin"), "untouched")

    def test_missing_video_adds_a_linked_video_to_the_first_slide(self):
        deck = self.make()[2]
        slide = self.part(deck, "ppt/slides/slide1.xml")
        relationships = self.part(deck, "ppt/slides/_rels/slide1.xml.rels")
        types = self.part(deck, "[Content_Types].xml")
        for text in (slide, relationships, types):
            ElementTree.fromstring(text)  # well formed
        self.assertIn('<p:cNvPr id="8" name="Missing video">', slide)
        self.assertIn('r:link="rIdMissingVideo"', slide)
        self.assertIn(f'Target="{decks.MISSING_VIDEO}" TargetMode="External"', relationships)
        self.assertIn('Extension="png"', types)
        with zipfile.ZipFile(deck) as archive:
            self.assertTrue(archive.read(decks.POSTER).startswith(b"\x89PNG"))

    def test_writes_nothing_when_a_deck_cannot_be_made(self):
        for missing in ("ppt/theme/theme1.xml", "ppt/slides/slide1.xml"):
            with self.subTest(missing=missing):
                self.write({name: text for name, text in PARTS.items() if name != missing})
                with self.assertRaises(decks.DeckError):
                    self.make()
                self.assertFalse((self.folder / "out").exists())

    def test_rejects_a_file_that_is_not_a_zip(self):
        self.source.write_bytes(b"not a deck")
        with self.assertRaises(decks.DeckError):
            self.make()


if __name__ == "__main__":
    unittest.main()
