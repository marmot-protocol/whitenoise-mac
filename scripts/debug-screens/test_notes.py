"""Exercise the installed agent commands against a private, temporary notes folder."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
import uuid


class NotesToolTests(unittest.TestCase):
    def test_reply_and_check_a_shared_note_without_allowing_settlement(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            scripts = Path(__file__).resolve().parent
            sources = scripts.parents[1] / "whitenoise-mac/DebugSupport/DebugScreens/Notes"
            command = root / "bin/notes"
            command.parent.mkdir()
            subprocess.run(["xcrun", "swiftc", "-D", "DEBUG", "-parse-as-library",
                            *sources.glob("DebugNoteStore*.swift"), scripts / "notes.swift",
                            "-o", command], check=True)

            def run(*args, rejected=False):
                result = subprocess.run([command, *args], capture_output=True, text=True)
                if rejected:
                    self.assertNotEqual(result.returncode, 0)
                else:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    return json.loads(result.stdout) if result.stdout else None

            self.assertEqual(run("list"), [])
            note, revision, picture = (str(uuid.uuid4()).upper() for _ in range(3))
            names = ["Sign In: wrong key", "Sign In: signing in"]
            original = dict(branch="develop", inputs={"develop": "d" * 40})
            comment = dict(id=note, revision=revision, date="2026-01-01T00:00:00Z", number=0, names=names,
                           captured=names[0], version=original, window="Main", theme="light", picture=picture,
                           text="Check the spacing", scope="both", images=[], replies=[],
                           targets={name: dict(status="open") for name in names})
            states = {name: dict(status="needsWork", version=original, seen=[]) for name in names}
            extra = "Sign In: before typing"
            states[extra] = dict(status="needsWork", version=original, seen=["light"])
            (root / "notes.json").write_text(json.dumps(dict(schema=1, states=states, comments=[comment])))
            listing = run("list")
            self.assertEqual(len(listing), 1)
            self.assertEqual(listing[0]["names"], names)
            run("settle", note, rejected=True)
            for branch, commit in [("develop", "a" * 40), ("release/one", "a" * 40),
                                   ("layout", "a" * 37 + "Ａ")]:
                run("ready", note, revision, branch, commit, rejected=True)
            run("reply", note, "Check the new margin.")
            run("ready", note, revision, "layout", "a" * 40, rejected=True)
            result = run("read", note)
            self.assertEqual(result["comment"]["replies"][0]["text"], "Check the new margin.")
            self.assertEqual(Path(result["picture"]).resolve(), (root / "pictures" / (picture + ".png")).resolve())
            run("ready", note, result["comment"]["revision"], "layout", "a" * 40, names[0])
            targets = run("read", note)["comment"]["targets"]
            self.assertEqual(targets[names[0]]["status"], "ready")
            self.assertEqual(targets[names[1]]["status"], "open")

            # A mixed selection must not bypass the open thread or partially advance.
            self.assertEqual(run("needs-work"), [extra])
            run("ready-state", "layout", "a" * 40, extra, names[1], rejected=True)
            run("ready-state", "debug-view-comments", "a" * 40, extra, rejected=True)
            run("ready-state", "layout", "a" * 40, extra)
            self.assertEqual(run("needs-work"), [])
            state = json.loads((root / "notes.json").read_text())["states"][extra]
            self.assertEqual(state, dict(status="ready", version=dict(branch="layout", inputs={"layout": "a" * 40}),
                                         seen=["light"]))
            run("ready-state", "another", "b" * 40, extra, rejected=True)
