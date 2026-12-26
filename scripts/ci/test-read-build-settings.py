#!/usr/bin/env python3
"""Unit tests for scripts/ci/read-build-settings.py."""

from __future__ import annotations

import importlib.util
import pathlib
import tempfile
import unittest

SCRIPT_PATH = pathlib.Path(__file__).with_name("read-build-settings.py")
SPEC = importlib.util.spec_from_file_location("read_build_settings", SCRIPT_PATH)
assert SPEC and SPEC.loader
MOD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MOD)


class ReadBuildSettingsTests(unittest.TestCase):
    def test_xcconfig_include_override_and_slash_escape(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            (root / "Base.xcconfig").write_text(
                'WN_FLAVOR = production\n'
                'WN_URL = https:/$()/example.com/appcast.xml // trailing comment\n'
                '#include? "MissingOptional.xcconfig"\n',
                encoding="utf-8",
            )
            (root / "Child.xcconfig").write_text(
                '#include "Base.xcconfig"\n'
                'WN_FLAVOR = staging\n'
                'FLAGS = $(inherited) -DEXTRA\n',
                encoding="utf-8",
            )
            parsed = MOD.parse_xcconfig(root / "Child.xcconfig")
            self.assertEqual(parsed["WN_FLAVOR"], "staging")
            self.assertEqual(parsed["WN_URL"], "https://example.com/appcast.xml")
            self.assertEqual(parsed["FLAGS"], "-DEXTRA")

    def test_resolves_repo_flavors_and_direct_target(self) -> None:
        pbxproj = pathlib.Path(__file__).resolve().parents[2] / "whitenoise-mac.xcodeproj" / "project.pbxproj"
        settings = MOD.resolve_all_build_settings(pbxproj)

        rel = settings[("whitenoise-mac", "Release")]
        self.assertEqual(rel["PRODUCT_BUNDLE_IDENTIFIER"], "dev.ipf.whitenoise.mac")
        self.assertEqual(rel["WN_FLAVOR"], "production")
        self.assertEqual(rel["PRODUCT_NAME"], "White Noise")

        dbg = settings[("whitenoise-mac", "Debug")]
        self.assertEqual(dbg["PRODUCT_BUNDLE_IDENTIFIER"], "dev.ipf.whitenoise.mac.dev")
        self.assertEqual(dbg["WN_FLAVOR"], "development")
        self.assertEqual(dbg["PRODUCT_NAME"], "White Noise Dev")

        stg = settings[("whitenoise-mac", "Release-Staging")]
        self.assertEqual(stg["PRODUCT_BUNDLE_IDENTIFIER"], "dev.ipf.whitenoise.mac.staging")
        self.assertEqual(stg["WN_FLAVOR"], "staging")

        direct = settings[("whitenoise-mac-direct", "Release")]
        self.assertEqual(direct["WN_SPARKLE_FEED_URL"], "https://marmot-protocol.github.io/whitenoise-mac/appcast.xml")
        self.assertEqual(direct["INFOPLIST_FILE"], "Config/Info-Direct.plist")


if __name__ == "__main__":
    unittest.main()
