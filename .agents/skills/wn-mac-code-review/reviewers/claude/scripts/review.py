#!/usr/bin/env python3
"""Prepare review inputs and run a tool-restricted Claude reviewer."""
import argparse
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile

MODEL = "claude-opus-5-5"
EFFORT = "high"


def git(repo, *args):
    return subprocess.check_output(
        ["git", "-C", str(repo), *args], env={**os.environ, "GIT_OPTIONAL_LOCKS": "0"})


def snapshot(repo, revision, target):
    target.mkdir()
    omitted = []
    with tarfile.open(fileobj=io.BytesIO(git(repo, "archive", "--format=tar", revision))) as archive:
        for item in archive:
            if item.isfile() or item.isdir():
                archive.extract(item, target, filter="data")
            else:
                omitted.append(item.name)
    for record in git(repo, "ls-tree", "-r", "-z", revision).split(b"\0"):
        if not record:
            continue
        metadata, name = record.split(b"\t", 1)
        path = os.fsdecode(name)
        if metadata.split()[1] == b"commit" or not (target / path).exists():
            omitted.append(path)
    return sorted(set(omitted))


def prepare(args):
    repo = Path(args.repo).resolve()
    repo = Path(os.fsdecode(git(repo, "rev-parse", "--show-toplevel")).strip())
    base = git(repo, "rev-parse", "--verify", "--end-of-options", args.base + "^{commit}").decode().strip()
    head = git(repo, "rev-parse", "--verify", "--end-of-options", args.head + "^{commit}").decode().strip()
    merge_bases = git(repo, "merge-base", "--all", base, head).decode().splitlines()
    if len(merge_bases) != 1:
        raise ValueError("Review requires one unambiguous merge base")
    merge_base = merge_bases[0]
    if args.worktree and head != git(repo, "rev-parse", "HEAD").decode().strip():
        raise ValueError("--worktree requires --head to be current HEAD")
    bundle = Path(tempfile.mkdtemp(prefix="claude-review-"))
    print(bundle, flush=True)
    omitted_base = snapshot(repo, merge_base, bundle / "base")
    omitted_head = snapshot(repo, head, bundle / "head")
    untracked = []
    if args.worktree:
        untracked = [os.fsdecode(p) for p in git(repo, "ls-files", "--others", "--exclude-standard", "-z").split(b"\0") if p]
        paths = {os.fsdecode(p) for p in git(repo, "ls-files", "-z").split(b"\0") if p}
        head_paths = {os.fsdecode(p) for p in git(repo, "ls-tree", "-r", "--name-only", "-z", head).split(b"\0") if p}
        # A path in HEAD that is no longer in the index (deleted, or `git rm --cached`) leaves the
        # snapshot; its local contents are never copied, since they are no longer tracked.
        for name in head_paths - paths:
            destination = bundle / "head" / name
            if destination.is_file():
                destination.unlink()
            if name in omitted_head:
                omitted_head.remove(name)
        for name in paths:
            source, destination = repo / name, bundle / "head" / name
            if destination.is_dir() and not destination.is_symlink():
                shutil.rmtree(destination)  # a tracked directory replaced by a file of the same name
            elif destination.is_file():
                destination.unlink()
            if source.is_symlink() or not source.resolve().is_relative_to(repo):
                omitted_head.append(name)
            elif source.is_file():
                head_root = bundle / "head"
                for parent in reversed(destination.relative_to(head_root).parents):
                    if (head_root / parent).is_file():  # a tracked file replaced by a directory
                        (head_root / parent).unlink()
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(source, destination)
                if name in omitted_head:
                    omitted_head.remove(name)
    end = [] if args.worktree else [head]
    diff_args = ["diff", "--no-ext-diff", "--no-textconv", "--no-color", merge_base, *end]
    (bundle / "diff.patch").write_bytes(git(repo, *diff_args, "--binary"))
    (bundle / "changed-files.txt").write_bytes(git(repo, *diff_args, "--name-status"))
    (bundle / "commits.txt").write_bytes(git(repo, "log", "--format=%h %s", merge_base + ".." + head))
    (bundle / "context.txt").write_text(Path(args.context).read_text() if args.context else "No additional context provided.\n")
    manifest = dict(repository=str(repo), base=base, head=head, merge_base=merge_base,
                    scope="tracked working tree" if args.worktree else "committed branch",
                    omitted_base=omitted_base, omitted_head=sorted(set(omitted_head)), excluded_untracked=untracked)
    (bundle / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")


def schema():
    fields = {key: {"type": "string"} for key in
              ("title", "path", "trigger", "consequence", "evidence", "suggested_fix")}
    fields.update(priority={"enum": ["P0", "P1", "P2", "P3"]}, side={"enum": ["head", "base"]},
                  line_start={"type": "integer", "minimum": 1}, line_end={"type": "integer", "minimum": 1})
    return {"type": "object", "additionalProperties": False,
            "properties": {"findings": {"type": "array", "items": {
                "type": "object", "properties": fields, "required": list(fields), "additionalProperties": False}},
                "coverage": {"type": "array", "items": {"type": "string"}},
                "limitations": {"type": "array", "items": {"type": "string"}}},
            "required": ["findings", "coverage", "limitations"]}


def run(args):
    bundle = Path(args.bundle).resolve()
    if not (bundle / "manifest.json").is_file():
        raise ValueError("Not a prepared review bundle")
    if (bundle / "response.json").exists():
        raise ValueError("This bundle has already run; prepare a fresh bundle for a new review")
    prompt = (Path(__file__).resolve().parent.parent / "references" / "reviewer.txt").read_text()
    command = ["claude", "--safe-mode", "--print", "--model", args.model,
               "--settings", json.dumps({"switchModelsOnFlag": False, "availableModels": [args.model]}),
               "--effort", args.effort, "--tools", "Read,Glob,Grep",
               "--allowedTools", "Read,Glob,Grep", "--permission-mode", "dontAsk",
               "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}',
               "--no-chrome", "--disable-slash-commands", "--no-session-persistence",
               "--output-format", "json", "--json-schema", json.dumps(schema())]
    (bundle / "invocation.json").write_text(json.dumps({"model": args.model, "effort": args.effort,
                                                        "command": command}, indent=2) + "\n")
    with (bundle / "response.json").open("w") as output, (bundle / "stderr.txt").open("w") as error:
        result = subprocess.run(command, input=prompt, text=True, cwd=bundle,
                                stdout=output, stderr=error, timeout=args.timeout)
    try:
        response = json.loads((bundle / "response.json").read_text())
    except json.JSONDecodeError:
        raise ValueError(f"No valid reviewer response; see {bundle / 'stderr.txt'}")
    if result.returncode or response.get("is_error") or response.get("subtype") != "success":
        raise ValueError(f"Review failed: {response.get('result', response.get('errors', 'unknown error'))}")
    findings = response.get("structured_output")
    if not isinstance(findings, dict) or not all(isinstance(findings.get(k), list) for k in ("findings", "coverage", "limitations")):
        raise ValueError("Review returned no valid structured findings; not a clean review")
    metadata = {key: response.get(key) for key in ("modelUsage", "permission_denials", "duration_ms", "num_turns", "total_cost_usd")}
    (bundle / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n")
    models = response.get("modelUsage", {})
    if args.model not in models or any(name != args.model and usage.get("outputTokens", 0) > 0
                                       for name, usage in models.items()):
        raise ValueError("Requested model was not verified or another model produced output; see response.json and metadata.json")
    (bundle / "findings.json").write_text(json.dumps(findings, indent=2) + "\n")
    print(json.dumps({"findings_file": str(bundle / "findings.json"), **metadata}, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    prep = commands.add_parser("prepare")
    for flag in ("repo", "base", "head"):
        prep.add_argument("--" + flag, required=True)
    prep.add_argument("--context")
    prep.add_argument("--worktree", action="store_true")
    review = commands.add_parser("run")
    review.add_argument("--bundle", required=True)
    review.add_argument("--model", default=MODEL)
    review.add_argument("--effort", choices=["low", "medium", "high", "xhigh", "max"], default=EFFORT)
    review.add_argument("--timeout", type=int, default=1200)
    args = parser.parse_args()
    try:
        (prepare if args.command == "prepare" else run)(args)
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
