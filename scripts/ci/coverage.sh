#!/usr/bin/env bash
#
# Report Swift line coverage for the app target from an .xcresult bundle.
#
# Xcode writes coverage into the result bundle but offers no threshold check of
# its own: `xcodebuild test -enableCodeCoverage YES` records the numbers and a
# green run says nothing about them. This script is that missing check -- the
# xccov counterpart of the sibling iOS repo's `scripts/check-coverage.sh` and,
# through it, of the Flutter repo's lcov-based script of the same name.
#
# What counts:
#   * only first-party source under the roots in SOURCE_ROOTS -- the generated
#     MarmotKit bindings and the test bundle are separate targets and drop out
#     on the target and path filters below;
#   * only files xccov actually reported. A first-party file it never mentions
#     is compiled into no instrumented target, which is a project problem
#     rather than a testing one, so it is warned about and left out of the
#     denominator instead of silently scoring 0%;
#   * everything except files whose first lines carry `// coverage:ignore-file`.
#
# Usage:
#   coverage.sh                             # print line coverage %, nothing else
#   coverage.sh --min 40                    # additionally exit 1 below 40%
#   coverage.sh --output coverage.txt       # also write the bare % to a file
#   coverage.sh --warnings-file out.txt     # list 0%-covered files to a file
#   coverage.sh path/to/Other.xcresult      # read a non-default result bundle

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

exec python3 -B - "$ROOT_DIR" "$@" <<'PYEOF'
from __future__ import annotations

import json
import os
import pathlib
import shutil
import subprocess
import sys

SOURCE_ROOTS = ("whitenoise-mac",)
IGNORE_MARKER = "// coverage:ignore-file"
MAX_LISTED = 20


def fail(msg: str) -> None:
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def warn(msg: str) -> None:
    print(f"warning: {msg}", file=sys.stderr)


def usage() -> None:
    print(
        """usage: coverage.sh [options] [result-bundle]

Print Swift line coverage for first-party source in an .xcresult bundle.
Defaults to ./TestResults.xcresult, the bundle `just test` produces.

options:
  --min PERCENT         exit 1 when coverage is below PERCENT
  --output FILE         write the bare percentage to FILE as well as stdout
  --warnings-file FILE  write the list of 0%-covered files to FILE
  -h, --help            show this message"""
    )


def has_ignore_marker(path: pathlib.Path) -> bool:
    try:
        with path.open("r", encoding="utf-8", errors="ignore") as f:
            for _ in range(20):
                line = f.readline()
                if not line:
                    break
                if IGNORE_MARKER in line:
                    return True
    except OSError:
        return False
    return False


def relativize(abs_path: str, root_prefix: str) -> str | None:
    if abs_path.startswith(root_prefix):
        return abs_path[len(root_prefix) :]
    for root in SOURCE_ROOTS:
        needle = f"/{root}/"
        idx = abs_path.rfind(needle)
        if idx != -1:
            candidate = f"{root}/{abs_path[idx + len(needle):]}"
            if os.path.isfile(candidate):
                return candidate
    return None


def main(argv: list[str]) -> int:
    root_dir = argv[0]
    args = argv[1:]
    root_prefix = root_dir.rstrip("/") + "/"

    xcresult = "TestResults.xcresult"
    min_coverage: float | None = None
    warnings_file: str | None = None
    output_file: str | None = None

    i = 0
    while i < len(args):
        arg = args[i]
        if arg == "--min":
            if i + 1 >= len(args):
                fail("--min needs a percentage")
            try:
                min_coverage = float(args[i + 1])
            except ValueError:
                fail(f"--min needs a numeric percentage, got: {args[i + 1]}")
            i += 2
        elif arg == "--output":
            if i + 1 >= len(args):
                fail("--output needs a path")
            output_file = args[i + 1]
            i += 2
        elif arg == "--warnings-file":
            if i + 1 >= len(args):
                fail("--warnings-file needs a path")
            warnings_file = args[i + 1]
            i += 2
        elif arg in ("-h", "--help"):
            usage()
            return 0
        elif arg.startswith("-"):
            fail(f"unknown option: {arg}")
        else:
            xcresult = arg
            i += 1

    if shutil.which("xcrun") is None:
        fail("xcrun not found; this script needs Xcode's command line tools")
    if not os.path.exists(xcresult):
        fail(f"{xcresult} not found; run 'just test' first")

    proc = subprocess.run(
        ["xcrun", "xccov", "view", "--report", "--json", xcresult],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
    )
    if proc.returncode != 0 or not proc.stdout:
        fail(f"no coverage data in {xcresult}; was it produced with -enableCodeCoverage YES?")

    report = json.loads(proc.stdout)

    reported: set[str] = set()
    uncovered: list[str] = []
    covered = 0
    executable = 0
    unrelocatable = 0

    root_markers = tuple(f"/{r}/" for r in SOURCE_ROOTS)

    for target in report.get("targets") or []:
        name = (target.get("name") or "").lower()
        if "test" in name:
            continue
        for entry in target.get("files") or []:
            abs_path = entry.get("path") or ""
            if not any(m in abs_path for m in root_markers) or ".xcassets/" in abs_path:
                continue
            rel = relativize(abs_path, root_prefix)
            if rel is None:
                unrelocatable += 1
                continue
            if has_ignore_marker(pathlib.Path(rel)):
                continue

            cov = int(entry.get("coveredLines") or 0)
            exe = int(entry.get("executableLines") or 0)
            reported.add(rel)
            covered += cov
            executable += exe
            if cov == 0 and exe > 0:
                uncovered.append(rel)

    if unrelocatable > 0:
        warn(f"{unrelocatable} covered file(s) in {xcresult} do not resolve to this checkout and were skipped")

    if executable <= 0:
        fail(f"no first-party coverage found in {xcresult} under: {' '.join(SOURCE_ROOTS)}")

    uninstrumented: list[str] = []
    for root in SOURCE_ROOTS:
        for dirpath, _, filenames in os.walk(root):
            if ".xcassets" in dirpath:
                continue
            for fname in filenames:
                if not fname.endswith(".swift"):
                    continue
                rel = os.path.join(dirpath, fname)
                if rel in reported or has_ignore_marker(pathlib.Path(rel)):
                    continue
                uninstrumented.append(rel)
    uninstrumented.sort()

    if uninstrumented:
        warn("first-party file(s) not instrumented -- not counted in the total:")
        for rel in uninstrumented[:MAX_LISTED]:
            warn(f"   {rel}")
        if len(uninstrumented) > MAX_LISTED:
            warn(f"   ... and {len(uninstrumented) - MAX_LISTED} more")

    coverage_value = covered / executable * 100.0
    coverage_str = f"{coverage_value:.2f}"

    if uncovered:
        warn(f"{len(uncovered)} instrumented file(s) with 0% coverage")

    if warnings_file:
        out_p = pathlib.Path(warnings_file)
        out_p.parent.mkdir(parents=True, exist_ok=True)
        out_p.write_text("".join(f"{p}\n" for p in sorted(uncovered)), encoding="utf-8")

    if output_file:
        out_p = pathlib.Path(output_file)
        out_p.parent.mkdir(parents=True, exist_ok=True)
        out_p.write_text(f"{coverage_str}\n", encoding="utf-8")

    print(coverage_str)

    if min_coverage is not None and coverage_value < min_coverage:
        print(f"error: coverage {coverage_str}% is below the required {min_coverage:g}%", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
PYEOF
