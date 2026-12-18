"""Regression tests for the HarmonyOS UTF-8 BOM check."""
from pathlib import Path
import tempfile
import unittest

from check_bom import find_bom_files, has_utf8_bom, is_text_file


class BomCheckTests(unittest.TestCase):
    def test_detects_only_a_leading_utf8_bom(self) -> None:
        self.assertTrue(has_utf8_bom(b"\xef\xbb\xbftext"))
        self.assertFalse(has_utf8_bom(b"text\xef\xbb\xbf"))
        self.assertFalse(has_utf8_bom(b"text"))

    def test_scans_text_and_skips_binary_assets(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with_bom = root / "source.ets"
            without_bom = root / "plain.cjs"
            binary = root / "icon.png"
            with_bom.write_bytes(b"\xef\xbb\xbfsource")
            without_bom.write_bytes(b"source")
            binary.write_bytes(b"\xef\xbb\xbf" + bytes([0, 1, 2]))
            self.assertTrue(is_text_file(with_bom))
            self.assertFalse(is_text_file(binary))
            self.assertEqual(find_bom_files([with_bom, without_bom, binary]), [with_bom])


if __name__ == "__main__":
    unittest.main()