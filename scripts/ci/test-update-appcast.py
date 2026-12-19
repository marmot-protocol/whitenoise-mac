#!/usr/bin/env python3
"""Unit tests for scripts/ci/update-appcast.py."""

from __future__ import annotations

import importlib.util
import pathlib
import unittest
import xml.etree.ElementTree as ET

SCRIPT_PATH = pathlib.Path(__file__).with_name("update-appcast.py")
SPEC = importlib.util.spec_from_file_location("update_appcast", SCRIPT_PATH)
assert SPEC and SPEC.loader
MOD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MOD)

SPARKLE_NS = MOD.SPARKLE_NS


def sp(tag: str) -> str:
    return f"{{{SPARKLE_NS}}}{tag}"


class UpdateAppcastTests(unittest.TestCase):
    def test_creates_fresh_appcast_with_single_item(self) -> None:
        xml_text = MOD.update_appcast(
            existing_xml=None,
            version="2026.12.18",
            build_number="33",
            dmg_url="https://github.com/marmot-protocol/whitenoise-mac/releases/download/v2026.12.18/White-Noise-2026.12.18-arm64.dmg",
            ed_signature="abc123==",
            length=12345678,
            min_macos="15.6",
            release_notes_markdown="### Fixes\n- Fixed `code` blocks\n",
            pub_date="Sat, 19 Dec 2026 12:00:00 +0000",
        )
        root = ET.fromstring(xml_text)
        items = root.findall("./channel/item")
        self.assertEqual(len(items), 1)
        item = items[0]
        self.assertEqual(item.findtext("title"), "Version 2026.12.18")
        self.assertEqual(item.findtext(sp("version")), "33")
        self.assertEqual(item.findtext(sp("shortVersionString")), "2026.12.18")
        self.assertEqual(item.findtext(sp("minimumSystemVersion")), "15.6")
        self.assertIn("<code>code</code>", item.findtext("description") or "")
        enclosure = item.find("enclosure")
        assert enclosure is not None
        self.assertEqual(enclosure.attrib[sp("edSignature")], "abc123==")
        self.assertEqual(enclosure.attrib["length"], "12345678")

    def test_preserves_older_items_sorted_newest_first_and_deduplicates(self) -> None:
        first = MOD.update_appcast(
            existing_xml=None,
            version="2026.12.18",
            build_number="33",
            dmg_url="https://example.com/33.dmg",
            ed_signature="sig33",
            length=100,
            min_macos="15.6",
        )
        second = MOD.update_appcast(
            existing_xml=first,
            version="2026.12.19",
            build_number="34",
            dmg_url="https://example.com/34.dmg",
            ed_signature="sig34",
            length=200,
            min_macos="15.6",
        )
        # Re-running build 34 updates it in place without duplicating.
        updated = MOD.update_appcast(
            existing_xml=second,
            version="2026.12.19",
            build_number="34",
            dmg_url="https://example.com/34-rebuilt.dmg",
            ed_signature="sig34b",
            length=250,
            min_macos="15.6",
        )
        root = ET.fromstring(updated)
        items = root.findall("./channel/item")
        self.assertEqual([i.findtext(sp("version")) for i in items], ["34", "33"])
        self.assertEqual(
            items[0].find("enclosure").attrib["url"],
            "https://example.com/34-rebuilt.dmg",
        )

    def test_rejects_non_https_url(self) -> None:
        with self.assertRaises(ValueError):
            MOD.update_appcast(
                existing_xml=None,
                version="2026.12.18",
                build_number="33",
                dmg_url="http://example.com/33.dmg",
                ed_signature="sig",
                length=100,
                min_macos="15.6",
            )


if __name__ == "__main__":
    unittest.main()
