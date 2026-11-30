"""Check review scope and failure handling without calling a model."""
import argparse
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location("review", Path(__file__).parents[1] / "scripts/review.py")
review = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(review)


class ReviewTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.git("init", "-q")
        self.git("config", "user.email", "test@example.invalid")
        self.git("config", "user.name", "Review Test")
        (self.repo / "source.txt").write_text("base\n")
        self.git("add", ".")
        self.git("commit", "-qm", "base")
        self.base = self.git("rev-parse", "HEAD").strip()
        (self.repo / "source.txt").write_text("first change\n")
        self.git("commit", "-qam", "first change")
        (self.repo / "second.txt").write_text("second change\n")
        self.git("add", ".")
        self.git("commit", "-qm", "second change")
        self.head = self.git("rev-parse", "HEAD").strip()
        (self.repo / "source.txt").write_text("local edit\n")
        (self.repo / "untracked.txt").write_text("excluded\n")

    def git(self, *args):
        return review.git(self.repo, *args).decode()

    def prepare(self, worktree=False):
        bundle = self.root / ("local-bundle" if worktree else "committed-bundle")
        bundle.mkdir()
        args = argparse.Namespace(repo=str(self.repo), base=self.base, head=self.head,
                                  context=None, worktree=worktree)
        with patch.object(review.tempfile, "mkdtemp", return_value=str(bundle)), contextlib.redirect_stdout(io.StringIO()):
            review.prepare(args)
        return bundle

    def test_complete_branch_excludes_local_edits_and_preserves_checkout(self):
        before = self.git("status", "--porcelain=v1")
        bundle = self.prepare()
        self.assertEqual((bundle / "head/source.txt").read_text(), "first change\n")
        self.assertEqual((bundle / "head/second.txt").read_text(), "second change\n")
        diff = (bundle / "diff.patch").read_text()
        self.assertIn("+first change", diff)
        self.assertIn("+second change", diff)
        self.assertNotIn("local edit", diff)
        self.assertEqual(self.git("status", "--porcelain=v1"), before)

    def test_worktree_includes_staged_addition_and_deletion_but_lists_untracked(self):
        (self.repo / "added.txt").write_text("staged new file\n")
        self.git("add", "added.txt")
        (self.repo / "second.txt").unlink()
        bundle = self.prepare(worktree=True)
        self.assertEqual((bundle / "head/source.txt").read_text(), "local edit\n")
        self.assertTrue((bundle / "head/added.txt").is_file())
        self.assertFalse((bundle / "head/second.txt").exists())
        self.assertFalse((bundle / "head/untracked.txt").exists())
        self.assertEqual(json.loads((bundle / "manifest.json").read_text())["excluded_untracked"], ["untracked.txt"])

    def test_worktree_never_copies_a_file_removed_from_the_index(self):
        # `git rm --cached` keeps the file on disk but untracks it; its local contents (often
        # private settings) must not reach the reviewer through the HEAD snapshot.
        (self.repo / "second.txt").write_text("private local value\n")
        self.git("rm", "-q", "--cached", "second.txt")
        bundle = self.prepare(worktree=True)
        self.assertFalse((bundle / "head/second.txt").exists())
        self.assertNotIn("private local value", (bundle / "diff.patch").read_text())

    def test_worktree_handles_a_directory_replaced_by_a_file(self):
        (self.repo / "config").mkdir()
        (self.repo / "config/value.txt").write_text("nested\n")
        self.git("add", ".")
        self.git("commit", "-qm", "add config directory")
        self.head = self.git("rev-parse", "HEAD").strip()
        self.git("rm", "-rq", "config")
        (self.repo / "config").write_text("now a file\n")
        self.git("add", "config")
        bundle = self.prepare(worktree=True)
        self.assertEqual((bundle / "head/config").read_text(), "now a file\n")

    def test_worktree_handles_a_file_replaced_by_a_directory(self):
        # Covered by removing paths that left the index before copying; this keeps it that way.
        self.git("rm", "-q", "second.txt")
        (self.repo / "second.txt").mkdir()
        (self.repo / "second.txt/inner.txt").write_text("nested now\n")
        self.git("add", "second.txt/inner.txt")
        bundle = self.prepare(worktree=True)
        self.assertEqual((bundle / "head/second.txt/inner.txt").read_text(), "nested now\n")

    def test_advanced_base_uses_common_ancestor_not_endpoint_diff(self):
        ancestor = self.base
        self.base = self.git("commit-tree", self.head + "^{tree}", "-p", ancestor,
                             "-m", "integration advanced independently").strip()
        bundle = self.prepare()
        self.assertEqual(json.loads((bundle / "manifest.json").read_text())["merge_base"], ancestor)
        diff = (bundle / "diff.patch").read_text()
        self.assertIn("+first change", diff)
        self.assertIn("+second change", diff)

    def test_submodule_omission_is_explicit(self):
        self.git("update-index", "--add", "--cacheinfo", "160000," + self.head + ",vendor")
        self.git("commit", "-qm", "add submodule reference")
        self.head = self.git("rev-parse", "HEAD").strip()
        bundle = self.prepare()
        self.assertIn("vendor", json.loads((bundle / "manifest.json").read_text())["omitted_head"])

    def check_rejected_response(self, response):
        bundle = self.prepare()
        args = argparse.Namespace(bundle=str(bundle), model=review.MODEL, effort=review.EFFORT, timeout=5)
        def fake_run(command, **kwargs):
            kwargs["stdout"].write(json.dumps(response))
            return subprocess.CompletedProcess(command, 0)
        with patch.object(review.subprocess, "run", side_effect=fake_run):
            with self.assertRaises(ValueError):
                review.run(args)
        self.assertFalse((bundle / "findings.json").exists())

    def test_cli_defaults_use_opus_55_high(self):
        with patch.object(review.sys, "argv", ["review.py", "run", "--bundle", "unused"]), \
             patch.object(review, "run") as run:
            self.assertEqual(review.main(), 0)
        args = run.call_args.args[0]
        self.assertEqual(args.model, "claude-opus-5-5")
        self.assertEqual(args.effort, "high")

    def test_auth_error_never_becomes_clean_review(self):
        self.check_rejected_response({"subtype": "success", "is_error": True, "result": "OAuth expired"})

    def test_model_fallback_never_becomes_requested_review(self):
        self.check_rejected_response({"subtype": "success", "is_error": False,
                                     "structured_output": {"findings": [], "coverage": [], "limitations": []},
                                     "modelUsage": {review.MODEL: {"outputTokens": 0}, "another-model": {"outputTokens": 20}}})


if __name__ == "__main__":
    unittest.main()
