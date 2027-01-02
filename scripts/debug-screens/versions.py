#!/usr/bin/python3
"""Build Debug Screens over local commits, without changing a task checkout."""
import argparse
import contextlib
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import shlex
import subprocess
import sys
import tempfile
import time
import uuid
from xml.parsers.expat import ExpatError

BASE = "develop"
TOOL = "debug-view-comments"
DEBUG = "ui-debug-views"
MIX = "wn-debug-mix"
ALL = "@all"
FIXTURES = "@fixtures"
SPECIAL = {BASE, "master", TOOL, DEBUG, MIX, ALL, FIXTURES}
SCREENS = "whitenoise-mac/DebugSupport/DebugScreens"
PROTECTED = (SCREENS, "whitenoise-macTests/DebugScreens*",
             "whitenoise-macTests/Support/HostedDebugApp.swift", "scripts/debug-screens")
BUNDLE = "dev.ipf.whitenoise.mac.debugscreens"
DEV_APP = Path("/Applications/White Noise Dev.app")
HERE = Path(__file__).resolve()


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def git(repo, *args, check=True):
    result = subprocess.run(["git", "--no-optional-locks", *args], cwd=repo,
                            capture_output=True, text=True, env={**os.environ, "GIT_TERMINAL_PROMPT": "0"})
    if not check:
        return result
    require(result.returncode == 0, result.stderr.strip() or result.stdout.strip() or "Git failed.")
    return result.stdout.rstrip("\n")


def ancestor(repo, sha, tip):
    result = git(repo, "merge-base", "--is-ancestor", sha, tip, check=False)
    require(result.returncode in (0, 1), result.stderr)
    return result.returncode == 0


def check_task(repo, sha):
    # Full history catches a debug merge followed by a revert, even on a new remote branch.
    require(not git(repo, "rev-list", "-1", "--full-history", sha, "--", *PROTECTED),
            "This history contains Debug Screens. Start the task from origin/develop.")


def guard(repo, lines):
    for line in lines:
        local, sha, remote, _ = line.split()
        if not sha.strip("0"):
            continue
        require(f"refs/heads/{MIX}" not in (local, remote), "The temporary build branch cannot be pushed.")
        if remote == f"refs/heads/{DEBUG}" and sha == git(repo, "rev-parse", f"refs/heads/{DEBUG}"):
            continue
        # Git tags can point directly to data, with no commits to inspect.
        if remote.startswith("refs/tags/") and git(repo, "cat-file", "-t", sha + "^{}") != "commit":
            continue
        check_task(repo, sha)


def install_hook(repo):
    require(git(repo, "config", "--get", "core.hooksPath", check=False).returncode == 1,
            "The repository already has a hooks path. Leave it in place and chain the guard manually.")
    hook = repo / git(repo, "rev-parse", "--git-path", "hooks/pre-push")
    hook.parent.mkdir(exist_ok=True)
    with hook.open("xb") as output:
        output.write(HERE.read_bytes())
    hook.chmod(0o700)
    return str(hook)


def write(path, data):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temp:
        temp.write(data)
        temp.flush()
        os.fsync(temp.fileno())
    os.replace(temp.name, path)


def save(path, record):
    write(path, json.dumps(record, indent=2, sort_keys=True).encode())


def read(path):
    data = json.loads(path.read_text())
    require(data.get("schema") == 1, "Update the Debug Screens tools before using this version.")
    return data


def worktrees(repo):
    result = {}
    for entry in git(repo, "worktree", "list", "--porcelain", "-z").split("\0\0"):
        fields = dict(item.split(" ", 1) for item in entry.split("\0") if " " in item)
        if "branch" in fields:
            result[fields["branch"].removeprefix("refs/heads/")] = Path(fields["worktree"])
    return result


def sync_bases(repo):
    git(repo, "fetch", "origin")
    checkouts = worktrees(repo)
    updates = []
    for branch in (BASE, "master"):
        local = git(repo, "rev-parse", f"refs/heads/{branch}")
        remote = git(repo, "rev-parse", f"refs/remotes/origin/{branch}")
        checkout = checkouts.get(branch)
        if checkout:
            require(not git(checkout, "status", "--porcelain"), f"{branch} has local edits.")
        if local != remote and not ancestor(repo, remote, local):
            require(ancestor(repo, local, remote), f"{branch} and origin/{branch} have diverged.")
            updates.append((branch, local, remote, checkout))
    for branch, local, remote, checkout in updates:
        if checkout:
            require(git(checkout, "symbolic-ref", "HEAD") == f"refs/heads/{branch}",
                    f"The {branch} checkout has changed.")
            git(checkout, "pull", "--ff-only", "origin", branch)
        else:
            git(repo, "update-ref", f"refs/heads/{branch}", remote, local)
        print(f"{branch} advanced from {local[:8]} to {remote[:8]}.", file=sys.stderr)


@contextlib.contextmanager
def scratch(repo, cache, commits):
    # A fresh repository with no remotes, no shared index and a local hook rejecting every push.
    # The surrounding lock serializes all builds, including ones requested from another app.
    cache.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="mix-", dir=cache) as name:
        folder = Path(name)
        git(folder, "init", "-q", "--template=", "-b", MIX)
        hooks = folder / ".git/hooks"
        hooks.mkdir(exist_ok=True)
        git(folder, "config", "core.hooksPath", str(hooks))
        hook = hooks / "pre-push"
        hook.write_text('#!/bin/sh\necho "Debug builds stay on this Mac." >&2\nexit 1\n')
        hook.chmod(0o700)
        for key in ("user.name", "user.email"):
            git(folder, "config", key, git(repo, "config", "--get", key))
        git(folder, "fetch", "--no-tags", str(repo), *sorted(set(commits)))
        yield folder


def merge(folder, inputs, tool):
    git(folder, "checkout", "-B", MIX, inputs[tool])
    for branch, sha in inputs.items():
        if branch in (tool, FIXTURES):
            continue
        result = git(folder, "-c", "rerere.enabled=false", "-c", "commit.gpgSign=false",
                     "merge", "--no-ff", "--no-edit", sha, check=False)
        if result.returncode:
            files = git(folder, "diff", "--name-only", "--diff-filter=U")
            if files:
                who = "Debug Screens and develop" if branch == BASE else branch
                raise RuntimeError(f"Merge conflict in {who}.\n{files}")
            raise RuntimeError(result.stderr.strip() or result.stdout.strip())


def fixture_path(root, branch):
    return root / "Fixtures" / hashlib.sha256(branch.encode()).hexdigest()


def fixtures(root, tasks, promoted):
    snippets = {}
    screens = set()
    for branch in sorted(set(tasks) | set(promoted)):
        folder = fixture_path(root, branch)
        if branch in promoted:
            # A promoted fixture must never track later edits to an old task's folder.
            snippets[branch] = promoted[branch]["swift"]
        elif (folder / "Fixtures.swift").exists():
            snippets[branch] = (folder / "Fixtures.swift").read_text()
        if branch in tasks and (folder / "screens.json").exists():
            try:
                names = json.loads((folder / "screens.json").read_text())
            except (ValueError, OSError, RecursionError) as error:
                raise RuntimeError(f"Check screens.json for {branch}. {error}") from error
            require(isinstance(names, list) and all(isinstance(item, str) for item in names),
                    f"Use a list of full state names in screens.json for {branch}.")
            screens.update(names)
    return snippets, sorted(screens)


def register(folder, snippets):
    target = folder / SCREENS / "DebugBranchFixtures.swift"
    with target.open("x") as file:
        file.write("""#if !DEBUG || !DEBUG_SCREENS_MIX
#error("Build branch fixtures with the Debug Screens mix configuration.")
#else
import SwiftUI
#if canImport(MarmotKit)
import MarmotKit
#endif

extension DebugParts {
    static let all = DebugBranchFixtures.apply(to: baseParts)
}

enum DebugBranchFixtures {
    static func apply(to original: [DebugPart]) -> [DebugPart] {
        let _ = DebugLaunch.isMix
        var result = original
        let additions: [[DebugPart]] = [
""" + "\n,\n".join(snippets) + """
        ]
        for part in additions.joined() {
            guard let index = result.firstIndex(where: { $0.title == part.title }) else {
                result.append(part)
                continue
            }
            let existing = result[index]
            var sections = existing.sections
            for section in part.sections {
                if let i = sections.firstIndex(where: { $0.title == section.title }) {
                    sections[i] = DebugSection(section.title, sections[i].screens + section.screens)
                } else {
                    sections.append(section)
                }
            }
            result[index] = DebugPart(title: existing.title, sections: sections,
                                      valuesToPaste: existing.valuesToPaste + part.valuesToPaste)
        }
        return result
    }
}
#endif
""")


def changed_areas(repo, inputs, tasks):
    # Approximate reach. A common view or copy change can affect any area.
    routes = {
        "Onboarding": ("onboarding", "signup", "signin", "login", "welcom", "remotesigner"),
        "Chat": ("conversation", "message", "transcript", "timeline", "poll", "reaction"),
        "Composer": ("composer", "dictation", "sticker", "emoji", "gif"),
        "Chat Info": ("groupdetails", "chatinfo", "member", "groupdisband"),
        "New Chats, Groups and Media": ("newchat", "group", "media", "attachment", "image"),
        "Settings": ("settings", "preferences", "profile", "relay", "storage"),
        "Recovery": ("recovery", "safety", "historynotice"),
        "Device Linking": ("device", "linking"),
        "App Lock": ("applock", "lockscreen"),
        "Agents": ("agent",),
        "Sidebar": ("sidebar", "chatlist"),
    }
    areas = set()
    shared = False
    for task in tasks:
        paths = git(repo, "diff", "--name-only", "-z", "--no-renames", inputs[BASE] + "..." + inputs[task])
        for path in paths.split("\0"):
            if not path or path.startswith(("whitenoise-macTests/", "whitenoise-macUITests/")):
                continue
            matches = {area for area, keys in routes.items() if any(key in path.lower() for key in keys)}
            areas.update(matches)
            shared |= not matches or path.startswith(("whitenoise-mac/Core/", "whitenoise-mac/Models/"))
    return sorted(areas), shared


def stamp(folder, output, manifest, mix):
    info = plistlib.loads((folder / "Config/Info.plist").read_bytes())
    if mix:
        info.pop("CFBundleURLTypes", None)
    # Prevent Xcode expanding a branch name containing a build setting expression.
    info["WNDebugVersion"] = json.dumps(manifest).replace("$", r"\u0024")
    with output.open("xb") as file:
        plistlib.dump(info, file)


def dev_destination(folder, repo):
    require(not folder.exists() and not folder.is_symlink(), "Choose a new output folder.")
    require(folder.parent.is_dir(), "Choose an existing parent folder.")
    destination = folder.parent.resolve(strict=True) / folder.name
    require(not any(part.casefold() == "applications" or part.casefold().endswith(".app")
                    for part in destination.parts), "Choose a folder outside Applications and app bundles.")
    require(repo.resolve() not in destination.parents, "Choose a folder outside the repository.")
    return destination / DEV_APP.name


def compile_mix(folder, cache, manifest, dev_output=None):
    mix = dev_output is None
    plist = folder / "Config/DebugScreens.plist"
    stamp(folder, plist, manifest, mix)
    # Only modify the app's plist in this disposable checkout. A command-line override
    # also applies to the MarmotKit resource bundle, whose source root is different.
    plist.replace(folder / "Config/Info.plist")
    if mix:
        with (folder / "Config/Development.xcconfig").open("a") as config:
            config.write("\nPRODUCT_BUNDLE_IDENTIFIER = " + BUNDLE + "\n")
    # A removed resource from another branch must never survive inside this app.
    derived = folder / "DerivedData"
    log = cache / "build.log"
    # Finder-launched apps have a minimal PATH. Use the project's local development
    # identity so successive mixes keep the same identity on this Mac.
    just = shutil.which("just", path=os.environ.get("PATH", "") + ":/opt/homebrew/bin:/usr/local/bin")
    require(just, "Install just to build a Debug Screens version.")
    signing = subprocess.check_output([just, "--evaluate", "LOCAL_SIGNING"], cwd=folder, text=True)
    command = ["xcodebuild", "build", "-quiet", "-project", "whitenoise-mac.xcodeproj",
               "-scheme", "whitenoise-mac (Production)", "-configuration", "Debug",
               "-destination", "platform=macOS,arch=arm64", "-derivedDataPath", str(derived),
               "-clonedSourcePackagesDirPath", str(cache / "Packages"),
               *shlex.split(signing)]
    if mix:
        command.append("SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG DEBUG_SCREENS_MIX")
    with log.open("w") as output:
        result = subprocess.run(command, cwd=folder, stdout=output, stderr=subprocess.STDOUT)
    if result.returncode:
        raise RuntimeError(f"Build failed. See {log}.")
    product = derived / "Build/Products/Debug/White Noise Dev.app"
    info = plistlib.loads((product / "Contents/Info.plist").read_bytes())
    schemes = [scheme for entry in info.get("CFBundleURLTypes", []) for scheme in entry.get("CFBundleURLSchemes", [])]
    valid_urls = "CFBundleURLTypes" not in info if mix else schemes == ["marmot-dev"]
    require(info["CFBundleIdentifier"] == (BUNDLE if mix else "dev.ipf.whitenoise.mac.dev")
            and info["WhiteNoiseBuildFlavor"] == "development" and valid_urls
            and json.loads(info["WNDebugVersion"]) == manifest,
            "The build has the wrong identity or version.")
    output = Path(manifest["app"]) if mix else dev_output
    output.parent.mkdir(mode=0o700)
    shutil.copytree(product, output, symlinks=True)


def install(repo, root):
    tool = git(repo, "branch", "--show-current")
    require(tool in (DEBUG, TOOL), "Install from the Debug Screens checkout.")
    main = git(repo, "worktree", "list", "--porcelain", "-z").split("\0")[0].removeprefix("worktree ")
    target = root / "bin"
    config = target / "version-source.json"
    if config.exists():
        require(read(config)["repo"] == main, "The tools already belong to another repository.")
    else:
        require(not any((target / name).exists() for name in ("versions.py", "DebugScreens.md")),
                "There are already files with these names in the tools folder.")
    save(config, dict(schema=1, repo=main, tool=tool))
    write(target / "versions.py", HERE.read_bytes())
    write(target / "DebugScreens.md", (repo / SCREENS / "README.md").read_bytes())
    return str(target / "versions.py")


def is_sha(value):
    return re.fullmatch("[0-9a-f]{40}", value) is not None


def known_commits(repo, candidates):
    hashes = {item for item in candidates if is_sha(item)}
    if not hashes:
        return set()
    result = subprocess.run(["git", "cat-file", "--batch-check=%(objectname) %(objecttype)"],
                            cwd=repo, input="\n".join(hashes) + "\n", env={**os.environ, "GIT_NO_LAZY_FETCH": "1"},
                            capture_output=True, text=True, check=True)
    return {line.split()[0] for line in result.stdout.splitlines() if line.endswith(" commit")}


def contained(repo, commits, tips):
    if not tips or not commits:
        return set()
    # Walk all candidate histories together, stopping at the supplied build inputs.
    missing = git(repo, "rev-list", *commits, *("^" + sha for sha in tips)).splitlines()
    return commits.difference(missing)


class Versions:
    def __init__(self, root, cache):
        self.root = root
        self.cache = cache
        config = read(root / "bin/version-source.json")
        self.repo = Path(config["repo"])
        self.tool = config["tool"]
        self.index = root / "Versions/index.json"

    def load(self):
        self.state = (read(self.index) if self.index.exists() else
                      dict(schema=1, builds=[], heads={}, squashes={}, promoted={}))
        self.base = git(self.repo, "rev-parse", "refs/remotes/origin/develop")
        self.refs = dict(line.split(" ", 1) for line in git(
            self.repo, "for-each-ref", "--format=%(refname:strip=2) %(objectname)", "refs/heads").splitlines())
        require(self.tool in self.refs, "The Debug Screens branch is missing. Reinstall the tools.")
        self.branches = {key: value for key, value in self.refs.items()
                         if key not in SPECIAL and not key.startswith(("release/", "automation/"))}
        # Retain merge evidence even after a branch or its build disappears. Missing local
        # objects alone never prove a merge. One walk covers all previously built heads.
        candidates = set(self.branches.values()) | set(self.state["heads"])
        candidates.update(self.state["squashes"].values())
        self.merged = contained(self.repo, known_commits(self.repo, candidates), {self.base})
        self.merged.update(key for key, value in self.state["squashes"].items() if value in self.merged)
        self.dirty = {branch for branch, path in worktrees(self.repo).items()
                      if branch in self.branches or branch in (self.tool, BASE, "master")
                      if path.is_dir() and git(path, "status", "--porcelain")}
        self.active = sorted(branch for branch, sha in self.branches.items()
                             if sha not in self.merged or branch in self.dirty)
        self.promoted = {name: item for name, item in self.state["promoted"].items() if item["head"] in self.merged}

    def included(self, inside, fixes):
        if not inside or not fixes:
            return set()
        # A verified squash counts only once the squash itself is in this particular build.
        # Old task commits can still be relevant after a branch disappears.
        receipts = self.state["squashes"]
        known = known_commits(self.repo, inside | fixes | set(receipts) | set(receipts.values()))
        tips = inside & known
        squashes = contained(self.repo, set(receipts.values()) & known, tips)
        heads = {key for key, value in receipts.items() if value in squashes}
        return (fixes & heads) | contained(self.repo, fixes & known, tips | (heads & known))

    def targets(self, branch):
        require(branch in [BASE, *self.active, ALL], "This branch is no longer active.")
        tasks = self.active if branch == ALL else ([] if branch == BASE else [branch])
        inputs = {BASE: self.base, self.tool: self.refs[self.tool]}
        inputs.update((name, self.refs[name]) for name in tasks)
        return inputs, tasks

    def snapshot(self, branch):
        inputs, tasks = self.targets(branch)
        swift, screens = fixtures(self.root, tasks, self.promoted)
        if swift or screens:
            inputs[FIXTURES] = hashlib.sha256(json.dumps([swift, screens]).encode()).hexdigest()
        return inputs, tasks, swift, screens

    def catalog(self, inside=frozenset(), fixes=frozenset()):
        versions = []
        for branch in [BASE, *self.active, ALL]:
            error = None
            try:
                inputs = self.snapshot(branch)[0]
            except (OSError, RuntimeError, ValueError) as problem:
                # A malformed local fixture should not hide the rest of the catalog.
                inputs = self.targets(branch)[0]
                error = str(problem)
            build = next((item for item in reversed(self.state["builds"])
                          if item["branch"] == branch and Path(item["app"]).is_dir()), None)
            versions.append(dict(branch=branch, inputs=inputs, dirty=bool(self.dirty.intersection(inputs)),
                                 build=build, error=error))
        latest = {item["branch"]: item for item in self.state["builds"]}
        candidates = sorted(name for name, item in latest.items()
                            if name not in SPECIAL and name not in self.active
                            and item["inputs"].get(name) in self.merged)
        return dict(schema=1, versions=versions, merged=sorted(self.merged), cleanupCandidates=candidates,
                    included=sorted(self.included(inside, fixes)))

    def build(self, branch, output_plist=None, dev_output=None):
        inputs, tasks, swift, screens = self.snapshot(branch)
        dev = output_plist or dev_output
        blocked = self.dirty.intersection({BASE, "master", self.tool if dev else branch})
        require(not blocked, "Commit changes before building " + ", ".join(sorted(blocked)) + ".")
        dirty = self.dirty.intersection(inputs)
        if dirty:
            print("Using committed changes only for " + ", ".join(sorted(dirty)) + ".", file=sys.stderr)
        for name in tasks:
            check_task(self.repo, inputs[name])
        areas, shared = changed_areas(self.repo, inputs, tasks)
        key = uuid.uuid4().hex
        app = self.index.parent / key / "Debug Screens.app"
        result = dict(id=key, branch=branch, inputs=inputs, builtAt=time.time(), app=str(app),
                      areas=areas, screens=screens, shared=shared)
        if dev:
            # Installed Dev only has tracked states. The menu can offer a Current app
            # mix containing promoted local fixtures without mislabelling this build.
            inputs.pop(FIXTURES, None)
            result["app"] = str(DEV_APP)
        if output_plist:
            path = worktrees(self.repo)[self.tool]
            require(ancestor(self.repo, self.base, inputs[self.tool]),
                    "Use build-dev to include the latest origin/develop.")
            stamp(path, output_plist, result, False)
            return result
        with scratch(self.repo, self.cache, [sha for name, sha in inputs.items() if name != FIXTURES]) as folder:
            merge(folder, inputs, self.tool)
            if dev_output:
                compile_mix(folder, self.cache, result, dev_output)
                return dict(builtApp=str(dev_output), manifest=result)
            register(folder, swift.values())
            compile_mix(folder, self.cache, result)
        self.state["builds"].append(result)
        for name in tasks:
            head = inputs[name]
            branches = self.state["heads"].setdefault(head, [])
            if name not in branches:
                branches.append(name)
            if name in swift and name not in self.promoted:
                # Keep the digest tied to this precise launch receipt, even after pruning its app.
                entries = self.state.setdefault("builtFixtures", {}).setdefault(key, {})
                entries[name] = dict(head=head, digest=hashlib.sha256(swift[name].encode()).hexdigest())
        save(self.index, self.state)
        # Publish the new version first. Retention failures must not hide a successful build.
        try:
            self.cleanup(branch, prune=True, automatic=True)
        except (OSError, RuntimeError, ValueError, KeyError, TypeError, plistlib.InvalidFileException,
                subprocess.SubprocessError) as error:
            print(f"Automatic cleanup deferred for {branch}: {error}", file=sys.stderr)
        return result

    def record_squash(self, branch, head, squash):
        self.require_head(branch, head)
        require(is_sha(squash) and ancestor(self.repo, squash, self.base),
                "Use the full SHA of the squash commit on origin/develop.")
        with scratch(self.repo, self.cache, [head, squash]) as folder:
            parent = git(folder, "rev-parse", squash + "^")
            tree = git(folder, "merge-tree", "--write-tree", parent, head)
            require(tree == git(folder, "rev-parse", squash + "^{tree}"),
                    "This commit does not match the branch changes.")
        earlier = {key for key, names in self.state["heads"].items() if branch in names}
        for previous in known_commits(self.repo, earlier):
            if ancestor(self.repo, previous, head):
                self.state["squashes"][previous] = squash
        self.state["squashes"][head] = squash
        save(self.index, self.state)

    def require_head(self, branch, head):
        require(branch not in SPECIAL and is_sha(head) and
                (branch in self.state["heads"].get(head, []) or self.branches.get(branch) == head),
                "Use the branch name and its full built commit.")

    def promote(self, branch, head):
        self.require_head(branch, head)
        require(head in self.merged, "This branch has not merged.")
        require(branch not in self.state["promoted"], "These fixtures were already promoted.")
        snippet = (fixture_path(self.root, branch) / "Fixtures.swift").read_text()
        expected = dict(head=head, digest=hashlib.sha256(snippet.encode()).hexdigest())
        matching = [key for key, entries in self.state.get("builtFixtures", {}).items()
                    if entries.get(branch) == expected and re.fullmatch("[0-9a-f]{32}", key)]
        require(matching, "Only fixtures built with the merged commit can be promoted.")
        for key in matching:
            receipt = self.index.parent / key / "validated"
            if receipt.is_file() and receipt.resolve() == receipt and receipt.read_bytes() == key.encode():
                break
        else:
            raise RuntimeError("Open a matching version in Debug Screens before promoting its fixtures.")
        self.state["promoted"][branch] = dict(head=head, swift=snippet)
        save(self.index, self.state)

    def retire(self, branch):
        require(branch in self.state["promoted"], "This branch has no promoted fixtures.")
        del self.state["promoted"][branch]
        save(self.index, self.state)

    def checked_app(self, item):
        path = self.index.parent / item["id"] / "Debug Screens.app"
        require(re.fullmatch("[0-9a-f]{32}", item["id"]) and item["app"] == str(path)
                and path.resolve() == path, "Invalid build location.")
        if path.exists():
            try:
                info = plistlib.loads((path / "Contents/Info.plist").read_bytes())
            except (ExpatError, plistlib.InvalidFileException) as error:
                raise RuntimeError("The cached app metadata is unreadable. Leave it in place.") from error
            require(isinstance(info, dict) and info.get("CFBundleIdentifier") == BUNDLE
                    and json.loads(info["WNDebugVersion"]) == item,
                    "The cached app has changed. Leave it in place.")
        return path

    def cleanup(self, branch, prune=False, automatic=False):
        builds = [item for item in self.state["builds"] if item["branch"] == branch]
        if prune:
            # Keep every record from the last available build onward. A missing or moved
            # newer app isn't a replacement for the one the menu can still open.
            last = max((i for i, item in enumerate(builds) if Path(item["app"]).is_dir()), default=0)
            if automatic:
                require(last == len(builds) - 1, "The new app is missing.")
            if last == 0:
                return
            replacement = self.checked_app(builds[last])
            require(replacement.is_dir() and all(item["app"] != str(replacement) for item in builds[:last]),
                    "The newer build is missing or duplicated.")
            builds = builds[:last]
        else:
            require(branch not in SPECIAL and branch not in self.active, "This branch is still active.")
            require(builds and builds[-1]["inputs"][branch] in self.merged, "The last build has not merged.")
        # DebugHandoff shares the version directory lock until launch. Take exclusive
        # locks before checking processes so no new handoff can start during removal.
        with contextlib.ExitStack() as locks:
            candidates = []
            for item in builds:
                path = self.checked_app(item)
                if path.exists():
                    fd = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
                    locks.callback(os.close, fd)
                    try:
                        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    except BlockingIOError:
                        require(automatic, "Wait for the version to finish opening before removing it.")
                        continue
                candidates.append(item)
            self.remove_idle(candidates, automatic)

    def remove_idle(self, candidates, automatic):
        processes = subprocess.check_output(["ps", "-axww", "-o", "command="], text=True)
        removable = []
        for item in candidates:
            path = Path(item["app"])
            if str(path) in processes:
                require(automatic, "Close the running branch version before removing it.")
                continue
            removable.append(item)
        if not removable:
            return
        for item in removable:
            path = Path(item["app"])
            if path.exists():
                shutil.rmtree(path)
        self.state["builds"] = [item for item in self.state["builds"] if item not in removable]
        save(self.index, self.state)

    def run(self, args):
        if args.command == "list":
            self.load()
            return self.catalog(set(args.inside.split(",")) - {""}, set(args.fixes.split(",")) - {""})
        self.index.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with (self.index.parent / "build.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            if args.command == "build-dev":
                output = dev_destination(args.output, self.repo)
            if args.command in ("build", "build-dev"):
                sync_bases(self.repo)
            self.load()
            if args.command == "build-dev":
                return self.build(BASE, dev_output=output)
            if args.command == "stamp":
                return self.build(BASE, args.output)
            if args.command == "build":
                return self.build(args.branch)
            if args.command == "fixtures":
                require(args.branch in self.active, "Choose an active task branch.")
                folder = fixture_path(self.root, args.branch)
                folder.mkdir(mode=0o700, parents=True, exist_ok=True)
                return str(folder)
            if args.command == "record-squash":
                return self.record_squash(args.branch, args.head, args.squash)
            if args.command == "promote":
                return self.promote(args.branch, args.head)
            if args.command == "retire":
                return self.retire(args.branch)
            if args.command in ("cleanup", "prune"):
                return self.cleanup(args.branch, prune=args.command == "prune")


def main():
    if HERE.name == "pre-push":
        guard(Path.cwd(), sys.stdin)
        return
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for action in ("install", "install-hook"):
        commands.add_parser(action)
    catalog = commands.add_parser("list")
    catalog.add_argument("--inside", default="")
    catalog.add_argument("--fixes", default="")
    commands.add_parser("stamp").add_argument("output", type=Path)
    commands.add_parser("build-dev").add_argument("output", type=Path)
    for action in ("build", "fixtures", "record-squash", "promote", "retire", "cleanup", "prune"):
        command = commands.add_parser(action)
        command.add_argument("branch")
        if action in ("record-squash", "promote"):
            command.add_argument("head")
        if action == "record-squash":
            command.add_argument("squash")
        if action in ("cleanup", "prune"):
            command.add_argument("--approved", action="store_true", required=True)
    args = parser.parse_args()
    root = Path.home() / "Library/Application Support/White Noise Debug Notes"
    if args.command == "install":
        result = install(HERE.parents[2], root)
    elif args.command == "install-hook":
        install_hook(Path.cwd())
        return
    else:
        result = Versions(root, Path.home() / "Library/Caches/White Noise Debug Builds").run(args)
    print(json.dumps(result))


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
