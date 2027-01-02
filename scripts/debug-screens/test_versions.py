"""Run /usr/bin/python3 -B -m unittest discover -s scripts/debug-screens -p test_versions.py."""
import fcntl
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import patch

import versions as v


class VersionsTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.folder = Path(temporary.name).resolve()
        self.repo = self.folder / "sample"
        self.repo.mkdir()
        env = patch.dict(os.environ, {"HOME": str(self.folder), "GIT_CONFIG_NOSYSTEM": "1",
                                     "PATH": os.environ["PATH"]}, clear=True)
        env.start()
        self.addCleanup(env.stop)
        self.git("init", "-q", "-b", "develop")
        self.git("config", "user.name", "Sample Author")
        self.git("config", "user.email", "sample@example.invalid")
        self.base = self.commit("app.swift", "before")
        self.git("branch", "master")
        self.git("update-ref", "refs/remotes/origin/master", self.base)
        self.git("update-ref", "refs/remotes/origin/develop", self.base)
        self.git("switch", "-c", v.DEBUG)
        self.commit(v.SCREENS + "/README.md", "Fixtures")
        self.git("switch", "-c", v.TOOL)
        self.tool = self.commit("Config/Info.plist", plistlib.dumps({"CFBundleURLTypes": ["scheme"]}).decode())
        self.home = self.folder / "Library/Application Support/White Noise Debug Notes"
        self.script = v.install(self.repo, self.home)
        self.store = v.Versions(self.home, self.folder / "isolated cache")
        self.git("switch", "-c", "task/one", "develop")
        self.head = self.commit("whitenoise-mac/Views/Onboarding/SignIn.swift", "After")

    def git(self, *args):
        return v.git(self.repo, *args)

    def commit(self, relative, value):
        path = self.repo / relative
        path.parent.mkdir(exist_ok=True, parents=True)
        path.write_text(value)
        self.git("add", relative)
        self.git("commit", "-qm", "Fixture")
        return self.git("rev-parse", "HEAD")

    def fake_product(self, folder, cache, manifest):
        self.assertFalse((folder / "unsaved.swift").exists())
        self.assertFalse(v.git(folder, "remote"))
        self.assertEqual(v.git(folder, "branch", "--show-current"), v.MIX)
        self.assertNotEqual(subprocess.run([folder / ".git/hooks/pre-push"], cwd=folder,
                                           capture_output=True).returncode, 0)
        path = Path(manifest["app"])
        (path / "Contents").mkdir(parents=True)
        info = {"CFBundleIdentifier": v.BUNDLE, "WNDebugVersion": json.dumps(manifest)}
        (path / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        (path / "Contents/source").write_text((folder / v.SCREENS / "DebugBranchFixtures.swift").read_text())

    def mix(self, branch):
        self.store.load()
        with patch.object(v, "compile_mix", self.fake_product):
            return self.store.build(branch)

    def test_installed_list_is_local_and_base_updates_are_all_checked_first(self):
        self.git("switch", "develop")
        remote = self.folder / "remote"
        self.git("clone", "-q", "--bare", str(self.repo), str(remote))
        self.git("remote", "add", "origin", str(remote))
        v.git(remote, "update-ref", "refs/heads/develop", self.head)
        result = subprocess.run(["/usr/bin/python3", self.script, "list"], cwd=self.folder, check=True,
                                capture_output=True, text=True)
        entry = json.loads(result.stdout)["versions"][0]
        self.assertEqual(entry["inputs"]["develop"], self.base)
        self.assertFalse(self.store.index.exists())
        (self.repo / "dirty").write_text("unsaved")
        with self.assertRaisesRegex(RuntimeError, "local edits"):
            v.sync_bases(self.repo)
        self.assertEqual(self.git("rev-parse", "HEAD"), self.base)
        self.assertEqual((self.repo / "dirty").read_text(), "unsaved")
        (self.repo / "dirty").unlink()
        self.git("update-ref", "refs/heads/master", self.tool)
        v.git(remote, "update-ref", "refs/heads/master", self.head)
        with self.assertRaisesRegex(RuntimeError, "master.*diverged"):
            v.sync_bases(self.repo)
        self.assertEqual(self.git("rev-parse", "HEAD"), self.base)
        self.git("update-ref", "refs/heads/master", self.base)
        v.sync_bases(self.repo)
        for branch in ("develop", "master"):
            self.assertEqual(self.git("rev-parse", branch), self.head)

    def test_reinstall_after_fast_forward_uses_the_permanent_branch_for_every_mix(self):
        old = self.mix("task/one")
        self.git("switch", v.DEBUG)
        self.git("merge", "--ff-only", v.TOOL)
        v.install(self.repo, self.home)
        self.store = v.Versions(self.home, self.folder / "isolated cache")
        latest = self.commit("Config/Info.plist", plistlib.dumps({"CFBundleURLTypes": ["new"]}).decode())
        self.store.load()
        entries = {item["branch"]: item for item in self.store.catalog()["versions"]}
        self.assertEqual(set(entries), {"develop", "task/one", v.ALL})
        self.assertEqual(entries["task/one"]["build"], old)
        for entry in entries.values():
            self.assertEqual(entry["inputs"][v.DEBUG], latest)
            self.assertNotIn(v.TOOL, entry["inputs"])
        fresh = self.mix("task/one")
        self.assertEqual(fresh["inputs"], entries["task/one"]["inputs"])

    def test_mix_is_private_and_catalog_uses_pinned_inputs(self):
        self.git("branch", "task-two", self.head)
        fixture = v.fixture_path(self.home, "task/one")
        fixture.mkdir(parents=True)
        (fixture / "Fixtures.swift").write_text("[FakePart.sample]")
        (fixture / "screens.json").write_text('["Sign In: empty"]')
        one = self.mix("task/one")
        second = self.mix("task-two")
        combined = self.mix(v.ALL)
        for build in [one, combined]:
            self.assertEqual(build["inputs"]["task/one"], self.head)
            self.assertEqual(build["inputs"][v.TOOL], self.tool)
            self.assertEqual(build["screens"], ["Sign In: empty"])
            self.assertIn("Onboarding", build["areas"])
            self.assertIn("FakePart.sample", (Path(build["app"]) / "Contents/source").read_text())
        self.assertNotIn("FakePart.sample", (Path(second["app"]) / "Contents/source").read_text())
        self.assertFalse(self.git("status", "--porcelain"))
        self.assertFalse((self.repo / v.SCREENS).exists())
        self.assertEqual(self.git("rev-parse", "HEAD"), self.head)
        self.assertEqual(list(self.store.cache.glob("mix-*")), [])
        new = self.commit("ui.swift", "revision")
        (self.repo / "unsaved.swift").write_text("Uncommitted")
        self.store.load()
        versions = {entry["branch"]: entry for entry in self.store.catalog()["versions"]}
        self.assertEqual(set(versions), {"develop", "task/one", "task-two", "@all"})
        self.assertEqual(versions["task/one"]["build"], one)
        self.assertEqual(versions["task/one"]["inputs"]["task/one"], new)
        self.assertTrue(versions[v.ALL]["dirty"])
        with self.assertRaisesRegex(RuntimeError, "Commit changes"):
            self.mix("task/one")
        self.assertEqual(self.mix(v.ALL)["inputs"]["task/one"], new)
        self.git("switch", v.TOOL)
        self.assertEqual(self.mix("task-two")["inputs"][v.TOOL], self.tool)
        with self.assertRaisesRegex(RuntimeError, "Commit changes"):
            self.store.build(v.BASE, self.folder / "stamp.plist")

    def test_bad_screen_list_only_affects_its_consumers_and_keeps_cached_builds(self):
        self.git("branch", "unaffected", self.head)
        one = self.mix("task/one")
        combined = self.mix(v.ALL)
        fixture = v.fixture_path(self.home, "task/one")
        fixture.mkdir(parents=True)
        for invalid in ("{", '["Sign In", false]'):
            (fixture / "screens.json").write_text(invalid)
            entries = {v["branch"]: v for v in self.store.catalog()["versions"]}
            for cached in (one, combined):
                item = entries[cached["branch"]]
                self.assertIn("task/one", item["error"])
                self.assertEqual(item["build"], cached)
                self.assertEqual(item["inputs"]["task/one"], self.head)
            self.assertIsNone(entries["unaffected"]["error"])
            self.assertIsNone(entries[v.BASE]["error"])
            with self.assertRaisesRegex(RuntimeError, "screens.json"):
                self.mix(v.ALL)

    def test_rebuild_keeps_running_app_until_next_success_and_preserves_receipts(self):
        branch = "task/one"
        other = self.mix(v.BASE)
        first = self.mix(branch)
        running = Path(first["app"])
        receipt = running.parent / "validated"
        receipt.write_text(first["id"])
        with patch.object(v.subprocess, "check_output", return_value=str(running) + "/Contents/MacOS/App"):
            second = self.mix(branch)
            third = self.mix(branch)
        self.assertTrue(running.exists())
        self.assertFalse(Path(second["app"]).exists())
        self.assertEqual(v.read(self.store.index)["builds"], [other, first, third])
        latest = self.mix(branch)
        self.assertFalse(running.exists())
        self.assertFalse(Path(third["app"]).exists())
        self.assertEqual(receipt.read_text(), first["id"])
        self.assertTrue(Path(other["app"]).exists())
        self.assertEqual(v.read(self.store.index)["builds"], [other, latest])

    def test_rebuild_during_handoff_keeps_launching_copy_until_next_cleanup(self):
        branch = "task/one"
        old = Path(self.mix(branch)["app"])
        # The picker has reserved this version, but the process is not visible to ps yet.
        fd = os.open(old.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            fcntl.flock(fd, fcntl.LOCK_SH)
            latest = self.mix(branch)
            self.assertTrue(old.is_dir())
            self.assertEqual(v.read(self.store.index)["builds"][-1], latest)
            with self.assertRaisesRegex(RuntimeError, "opening"):
                self.store.cleanup(branch, prune=True)
        finally:
            os.close(fd)
        self.store.cleanup(branch, prune=True)
        self.assertFalse(old.exists())
        self.assertTrue(Path(latest["app"]).is_dir())

    def test_bad_cached_plist_cannot_hide_a_successful_rebuild(self):
        for branch, damage in (("task/one", plistlib.dumps(["not a dictionary"])),
                               (v.BASE, b'<?xml version="1.0"?><plist><dict>')):
            with self.subTest(branch=branch):
                first = self.mix(branch)
                old = Path(first["app"])
                (old / "Contents/Info.plist").write_bytes(damage)
                latest = self.mix(branch)
                self.assertTrue(old.is_dir())
                self.assertTrue(Path(latest["app"]).is_dir())
                builds = v.read(self.store.index)["builds"]
                self.assertEqual([b for b in builds if b["branch"] == branch], [first, latest])

    def test_prune_only_superseded_apps_with_approval(self):
        for branch in (v.BASE, v.ALL):
            first = self.mix(branch)
            old = Path(first["app"])
            with patch.object(v.subprocess, "check_output", return_value=str(old)):
                second = self.mix(branch)
            receipt = old.parent / "validated"
            receipt.write_text(first["id"])
            command = ["/usr/bin/python3", self.script, "prune", branch]
            self.assertNotEqual(subprocess.run(command, capture_output=True).returncode, 0)
            with patch.object(v.subprocess, "check_output", return_value=str(old) + "/Contents/MacOS/App"):
                with self.assertRaisesRegex(RuntimeError, "running"):
                    self.store.cleanup(branch, prune=True)
            newer = Path(second["app"]) / "Contents/Info.plist"
            original = newer.read_bytes()
            newer.write_bytes(plistlib.dumps({"CFBundleIdentifier": "other.app"}))
            with self.assertRaisesRegex(RuntimeError, "cached app has changed"):
                self.store.cleanup(branch, prune=True)
            newer.write_bytes(original)
            self.assertTrue(old.exists())
            subprocess.run(command + ["--approved"], check=True, capture_output=True)
            self.assertFalse(old.exists())
            self.assertEqual(receipt.read_text(), first["id"])
            self.assertTrue(Path(second["app"]).exists())
            self.store.load()
            item = next(entry for entry in self.store.catalog()["versions"] if entry["branch"] == branch)
            self.assertEqual(item["build"], second)

    def test_registration_requires_a_mix_only_launcher_and_catalog(self):
        # Type-check generated registration against tiny stand-ins. No app or app target runs.
        folder = self.folder / v.SCREENS
        folder.mkdir(parents=True)
        v.register(self.folder, ['[DebugPart(title: "New", sections: [])]', "[]"])
        models = self.folder / "Catalog.swift"
        models.write_text("""
            enum DebugParts { static let baseParts: [DebugPart] = [] }
            struct DebugPart {
                let title: String
                let sections: [DebugSection]
                var valuesToPaste: [String] = []
            }
            struct DebugSection {
                let title: String
                let screens: [String]
                init(_ title: String, _ screens: [String]) { self.title = title; self.screens = screens }
            }
            enum DebugLaunch {
                #if WITH_GUARD
                static let isMix = true
                #endif
            }
            let catalog: [DebugPart] = DebugParts.all
        """)
        source = folder / "DebugBranchFixtures.swift"
        def check(*args):
            return subprocess.run(["xcrun", "swiftc", "-typecheck", "-DDEBUG", "-DDEBUG_SCREENS_MIX",
                                   models, *args], cwd=self.folder, capture_output=True, text=True)
        good = check("-DWITH_GUARD", source)
        self.assertEqual(good.returncode, 0, good.stderr)
        self.assertNotEqual(check("-DWITH_GUARD").returncode, 0)
        self.assertNotEqual(check(source).returncode, 0)

    def test_promotion_freezes_only_the_built_fixture_even_after_branch_deletion(self):
        folder = v.fixture_path(self.home, "task/one")
        folder.mkdir(parents=True)
        source = folder / "Fixtures.swift"
        source.write_text("[Sample.part]")
        built = self.mix("task/one")
        source.write_text("[Other.part]")
        later = self.mix("task/one")
        (Path(later["app"]).parent / "validated").write_text(later["id"])
        with self.assertRaisesRegex(RuntimeError, "has not merged"):
            self.store.promote("task/one", self.head)
        self.git("switch", "develop")
        self.git("merge", "--ff-only", "task/one")
        self.git("update-ref", "refs/remotes/origin/develop", self.head)
        self.git("branch", "-d", "task/one")
        self.store.load()
        self.assertIn(self.head, self.store.catalog()["merged"])
        source.write_text("[Different.part]")
        with self.assertRaisesRegex(RuntimeError, "Only fixtures built"):
            self.store.promote("task/one", self.head)
        source.write_text("[Sample.part]")
        receipt = Path(built["app"]).parent / "validated"
        receipt.write_text(later["id"])
        with self.assertRaisesRegex(RuntimeError, "Open a matching version"):
            self.store.promote("task/one", self.head)
        receipt.write_text(built["id"])
        self.store.cleanup("task/one", prune=True)
        self.store.promote("task/one", self.head)
        source.write_text("[Different.part]")
        current = self.mix(v.BASE)
        registered = (Path(current["app"]) / "Contents/source").read_text()
        self.assertIn("Sample.part", registered)
        self.assertNotIn("Different.part", registered)
        self.store.retire("task/one")
        self.assertNotIn(v.FIXTURES, self.mix(v.BASE)["inputs"])
        self.assertEqual(source.read_text(), "[Different.part]")

    def test_stamp_preserves_dev_scheme_and_mix_has_no_scheme(self):
        self.git("switch", v.TOOL)
        self.store.load()
        path = self.folder / "Dev.plist"
        manifest = self.store.build(v.BASE, path)
        info = plistlib.loads(path.read_bytes())
        self.assertEqual(info["CFBundleURLTypes"], ["scheme"])
        self.assertEqual(json.loads(info["WNDebugVersion"]), manifest)
        self.assertEqual(manifest["inputs"][v.TOOL], self.tool)
        mix = self.folder / "Mix.plist"
        manifest["branch"] = "name-with-$(SETTING)"
        v.stamp(self.repo, mix, manifest, True)
        info = plistlib.loads(mix.read_bytes())
        self.assertNotIn("CFBundleURLTypes", info)
        self.assertNotIn("$", info["WNDebugVersion"])
        self.assertEqual(json.loads(info["WNDebugVersion"]), manifest)

    def test_dev_build_merges_latest_develop_only_in_scratch_and_preserves_dev_identity(self):
        self.git("switch", "-c", "ci", "develop")
        latest = self.commit("ci.txt", "new on develop")
        self.git("switch", v.TOOL)
        info = {"CFBundleURLTypes": [{"CFBundleURLSchemes": ["marmot-dev"]}]}
        tool = self.commit("Config/Info.plist", plistlib.dumps(info).decode())
        remote = self.folder / "remote"
        self.git("clone", "-q", "--bare", str(self.repo), str(remote))
        self.git("remote", "add", "origin", str(remote))
        v.git(remote, "update-ref", "refs/heads/develop", latest)
        output = self.folder / "new destination"
        args = SimpleNamespace(command="build-dev", output=output)
        unsaved = self.repo / "unsaved.swift"
        unsaved.write_text("edits")
        with self.assertRaisesRegex(RuntimeError, "Commit changes"):
            self.store.run(args)
        self.assertFalse(output.exists())
        unsaved.unlink()

        # Exercise the real signing lookup, stamp and product checks with stand-ins for
        # just and Xcode. Neither command may reach the host toolchain.
        just = self.folder / "just"
        just.write_text("#!/bin/sh\n[ \"$*\" = '--evaluate LOCAL_SIGNING' ] || exit 1\necho 'CODE_SIGN_IDENTITY=\"Test Team\"'\n")
        just.chmod(0o700)
        os.environ["PATH"] = str(self.folder) + os.pathsep + os.environ["PATH"]
        run = subprocess.run

        def compile_or_run(command, **kwargs):
            if command[0] in ("git", str(just)):
                return run(command, **kwargs)
            self.assertEqual(command[0], "xcodebuild")
            self.assertIn("CODE_SIGN_IDENTITY=Test Team", command)
            self.assertFalse(any("DEBUG_SCREENS_MIX" in arg or "INFOPLIST_FILE=" in arg for arg in command))
            folder = kwargs["cwd"]
            self.assertEqual((folder / "ci.txt").read_text(), "new on develop")
            self.assertFalse((folder / v.SCREENS / "DebugBranchFixtures.swift").exists())
            self.assertFalse((folder / "Config/Development.xcconfig").exists())
            stamped = plistlib.loads((folder / "Config/Info.plist").read_bytes())
            stamped.update(CFBundleIdentifier="dev.ipf.whitenoise.mac.dev", WhiteNoiseBuildFlavor="development")
            product = Path(command[command.index("-derivedDataPath") + 1]) / "Build/Products/Debug/White Noise Dev.app"
            (product / "Contents").mkdir(parents=True)
            (product / "Contents/Info.plist").write_bytes(plistlib.dumps(stamped))
            return subprocess.CompletedProcess(command, 0)

        with patch.object(v.subprocess, "run", compile_or_run):
            result = self.store.run(args)
        product = output / "White Noise Dev.app"
        self.assertEqual(result["builtApp"], str(product))
        stamped = plistlib.loads((product / "Contents/Info.plist").read_bytes())
        self.assertEqual(stamped["CFBundleURLTypes"], info["CFBundleURLTypes"])
        manifest = json.loads(stamped["WNDebugVersion"])
        self.assertEqual(result["manifest"], manifest)
        self.assertEqual(manifest["app"], "/Applications/White Noise Dev.app")
        self.assertEqual(manifest["inputs"], {"develop": latest, v.TOOL: tool})
        self.assertFalse(self.store.index.exists())
        self.assertEqual(self.git("rev-parse", "HEAD"), tool)
        self.assertFalse(self.git("status", "--porcelain"))
        self.assertFalse((self.repo / "ci.txt").exists())
        with self.assertRaisesRegex(RuntimeError, "new output"):
            self.store.run(args)
        self.assertEqual(plistlib.loads((product / "Contents/Info.plist").read_bytes()), stamped)

    def test_dev_output_cannot_be_an_app_or_an_applications_alias(self):
        for name in ("Applications", "Example.app"):
            parent = self.folder / name
            parent.mkdir()
            alias = self.folder / ("alias-" + name)
            alias.symlink_to(parent)
            with self.assertRaisesRegex(RuntimeError, "outside Applications"):
                v.dev_destination(alias / "somewhere", self.repo)
            self.assertEqual(list(parent.iterdir()), [])

    def test_conflict_keeps_last_build(self):
        old = self.mix(v.ALL)
        self.commit("app.swift", "change A")
        self.git("switch", "-c", "change-b", "develop")
        self.commit("app.swift", "change B")
        with self.assertRaisesRegex(RuntimeError, "Merge conflict"):
            self.mix(v.ALL)
        self.assertTrue(Path(old["app"]).exists())
        self.assertEqual(v.read(self.store.index)["builds"], [old])
        self.assertEqual((self.repo / "app.swift").read_text(), "change B")
        self.assertFalse(self.git("status", "--porcelain"))

    def test_hook_checks_each_destination_and_reverted_history(self):
        v.install_hook(self.repo)
        hook = self.repo / ".git/hooks/pre-push"
        previous = hook.read_bytes()
        with self.assertRaises(FileExistsError):
            v.install_hook(self.repo)
        self.assertEqual(hook.read_bytes(), previous)
        self.git("config", "core.hooksPath", str(self.folder / "custom"))
        with self.assertRaisesRegex(RuntimeError, "already has a hooks path"):
            v.install_hook(self.repo)
        self.assertEqual(self.git("config", "core.hooksPath"), str(self.folder / "custom"))
        debug = self.git("rev-parse", v.DEBUG)
        self.git("switch", "-c", "contaminated", v.DEBUG)
        self.git("revert", "--no-edit", debug)
        bad = self.git("rev-parse", "HEAD")
        zero = "0" * 40
        good = (f"HEAD {self.head} refs/heads/normal {zero}\n"
                f"(delete) {zero} refs/heads/old {bad}\n"
                f"HEAD {debug} refs/heads/ui-debug-views {zero}\n"
                f"HEAD {self.head} refs/tags/v1 {zero}\n")
        def run(lines):
            return subprocess.run([hook], cwd=self.repo, input=lines, capture_output=True, text=True)
        self.assertEqual(run(good).returncode, 0)
        for oid, dest in [(debug, "heads/develop"), (bad, "heads/topic"), (self.tool, "tags/v2"),
                          (self.head, f"heads/{v.MIX}"), (self.tool, "heads/ui-debug-views")]:
            self.assertNotEqual(run(good + f"HEAD {oid} refs/{dest} {zero}\n").returncode, 0)

    def test_squash_must_match_before_cleanup_and_stays_known(self):
        previous = self.head
        self.mix("task/one")
        fix = self.commit("colors.swift", "updated")
        self.commit("settings.swift", "still waiting")
        self.head = self.git("rev-parse", "HEAD")
        build = self.mix("task/one")
        self.git("switch", "develop")
        other = self.commit("other.swift", "unrelated")
        self.git("update-ref", "refs/remotes/origin/develop", other)
        self.store.load()
        with self.assertRaisesRegex(RuntimeError, "does not match"):
            self.store.record_squash("task/one", self.head, other)
        with self.assertRaisesRegex(RuntimeError, "still active"):
            self.store.cleanup("task/one")
        self.git("merge", "--squash", "task/one")
        self.git("commit", "-qm", "Squash")
        squash = self.git("rev-parse", "HEAD")
        self.git("update-ref", "refs/remotes/origin/develop", squash)
        self.store.load()
        self.store.state["heads"]["e" * 40] = ["task/one"]  # pruned after a force push
        self.store.record_squash("task/one", self.head, squash)
        self.assertNotIn("e" * 40, self.store.state["squashes"])
        self.store.load()
        self.assertNotIn("task/one", self.store.active)
        self.assertEqual(self.store.catalog()["cleanupCandidates"], ["task/one"])
        self.store.cleanup("task/one")
        self.assertEqual(self.store.catalog()["cleanupCandidates"], [])
        self.assertFalse(Path(build["app"]).exists())
        self.store.load()
        self.assertIn(self.head, self.store.catalog()["merged"])
        self.assertIn(previous, self.store.catalog()["merged"])
        def included(*inputs):
            result = subprocess.run(["/usr/bin/python3", self.script, "list", "--inside", ",".join(inputs),
                                     "--fixes", ",".join([previous, fix, self.head, "f" * 40])],
                                    cwd=self.folder, check=True, capture_output=True, text=True)
            return set(json.loads(result.stdout)["included"])
        self.assertEqual(included(previous), {previous})
        self.assertEqual(included(other, self.tool), set())
        self.assertEqual(included(self.head, self.tool), {previous, fix, self.head})
        self.assertEqual(included(squash), {previous, fix, self.head})


if __name__ == "__main__":
    unittest.main()
