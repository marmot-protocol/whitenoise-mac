#!/usr/bin/env bash
#
# Report untranslated strings in the project's Xcode String Catalogs.
#
# Xcode shows a per-language completion bar in the String Catalog editor, but
# ships no command-line equivalent: `xcrun xcstringstool` only knows print,
# compile, sync and generate-symbols, its `compile` accepts an incomplete
# catalog (and even a dangling `%#@token@`) without complaint, and a normal
# build never fails on an untranslated string. This script is that missing
# check -- the String Catalog counterpart of the sibling Flutter repo's
# `scripts/validate-locales-keys.sh`.
#
# For every key in every `*.xcstrings` file it verifies that each language the
# project declares (`knownRegions` in project.pbxproj) has a non-empty,
# `translated` value, including inside plural `substitutions`.
#
# Errors (exit code 1):
#   missing       language has no entry at all for the key
#   untranslated  entry exists but is `state: "new"` or has an empty value
#   stale         Xcode found no use of the key (`extractionState`). The app reads
#                 strings through `L10n.string`, which Xcode cannot see, so every
#                 key in use must be `manual`; delete the key only if nothing uses it
#   plural        a substitution or one of its plural categories is absent/empty
#   unknown-lang  catalog carries a language the project does not declare
#
# Warnings (exit code 0, or 1 with --strict):
#   needs-review  entry is `state: "needsReview"`
#
# Keys with `shouldTranslate: false` are skipped, as are keys with no
# translatable content -- ones that are only format specifiers, digits,
# punctuation or whitespace, such as "%lld / %lld" or "99+". Use --verbose to
# list what was skipped.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

exec python3 -B - "$@" <<'PYEOF'
from __future__ import annotations

import json
import os
import pathlib
import re
import sys
import unicodedata

PROJECT_FILE = pathlib.Path("whitenoise-mac.xcodeproj/project.pbxproj")
NON_LANGUAGE_REGION = "Base"
PRUNE_DIRS = {"trees", "Vendored", "build", ".build", "DerivedData", ".git"}

SUBST_RE = re.compile(r"%#@[^@]+@")
PRINTF_RE = re.compile(
    r"%([0-9]+\$)?[-+ #0']*[0-9*]*(\.[0-9]+)?(hh|h|ll|l|q|L|z|t|j)?[@dDiuUxXoOfFeEgGaAcCsSpn%]"
)


def fail(msg: str) -> None:
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def usage() -> None:
    print(
        """usage: check-localizations.sh [options] [catalog ...]

Check Xcode String Catalogs for untranslated strings. Without arguments every
*.xcstrings file in the repo is checked. Exits 1 when any language is incomplete.

options:
  --language CODE   check only this language (repeatable); default is knownRegions
  --strict          treat needsReview as an error
  --all             list every issue, not just the first few
  --max-issues N    issues listed per language before truncating (default: 15)
  --verbose         also list skipped keys
  -h, --help        show this help"""
    )


def has_words(text: str) -> bool:
    stripped = PRINTF_RE.sub("", SUBST_RE.sub("", text))
    return any(unicodedata.category(ch).startswith("L") for ch in stripped)


def unit_issue(unit: object) -> str:
    if not isinstance(unit, dict):
        return "missing"
    value = unit.get("value")
    if not isinstance(value, str) or not value.strip():
        return "untranslated"
    state = unit.get("state")
    if state == "new":
        return "untranslated"
    if state == "needsReview":
        return "needs-review"
    if state != "translated":
        return "untranslated"
    return ""


def project_languages(pbxproj_path: pathlib.Path) -> list[str]:
    langs: list[str] = []
    inside = False
    for raw in pbxproj_path.read_text(encoding="utf-8").splitlines():
        if not inside:
            if re.search(r"knownRegions\s*=", raw):
                inside = True
            continue
        if ");" in raw:
            break
        cleaned = raw.replace('"', "").replace(",", "").strip()
        if cleaned and cleaned != NON_LANGUAGE_REGION:
            langs.append(cleaned)
    return langs


def discover_catalogs() -> list[str]:
    found: list[str] = []
    for root, dirs, files in os.walk("."):
        dirs[:] = [d for d in dirs if d not in PRUNE_DIRS]
        for fname in files:
            if fname.endswith(".xcstrings"):
                rel = os.path.join(root, fname)
                if rel.startswith("./"):
                    rel = rel[2:]
                found.append(rel)
    return sorted(found)


def check_catalog(
    catalog_path: str,
    requested_langs: list[str] | None,
    exhaustive: bool,
    *,
    strict: bool,
    show_all: bool,
    verbose: bool,
    max_issues: int,
) -> tuple[bool, int]:
    p = pathlib.Path(catalog_path)
    if not p.is_file():
        fail(f"no such catalog: {catalog_path}")
    try:
        doc = json.loads(p.read_text(encoding="utf-8"))
    except Exception:
        fail(f"{catalog_path} is not a readable String Catalog")

    source_language = doc.get("sourceLanguage") or "en"
    strings = doc.get("strings") or {}

    present_set: set[str] = set()
    for entry in strings.values():
        if isinstance(entry, dict):
            locs = entry.get("localizations")
            if isinstance(locs, dict):
                present_set.update(locs.keys())
    present = sorted(present_set - {source_language})

    if requested_langs is None:
        langs = present
    else:
        langs = [lang for lang in requested_langs if lang != source_language]

    checked: list[tuple[str, dict]] = []
    skipped_keys: list[str] = []
    opted_out = 0

    for key, entry in strings.items():
        if not isinstance(entry, dict):
            continue
        if entry.get("shouldTranslate") is False:
            opted_out += 1
            continue
        src_val = ""
        locs = entry.get("localizations")
        if isinstance(locs, dict):
            src_loc = locs.get(source_language)
            if isinstance(src_loc, dict):
                su = src_loc.get("stringUnit")
                if isinstance(su, dict) and isinstance(su.get("value"), str):
                    src_val = su["value"]
        if has_words(key) or has_words(src_val):
            checked.append((key, entry))
        else:
            skipped_keys.append(key)

    skipped_keys.sort()

    # Collect issues: (severity_order, kind, lang, key, detail)
    issues: list[tuple[int, str, str, str, str]] = []
    if exhaustive:
        lang_set = set(langs)
        for extra in present:
            if extra not in lang_set:
                issues.append((0, "unknown-lang", extra, "", "not listed in knownRegions"))

    for key, entry in checked:
        if entry.get("extractionState") == "stale":
            issues.append(
                (
                    0,
                    "stale",
                    "-",
                    key,
                    "Xcode sees no use of it -- if the app still looks it up (L10n lookups or a key built at runtime), set extractionState to manual; delete it only if nothing uses it",
                )
            )
        locs = entry.get("localizations") if isinstance(entry.get("localizations"), dict) else {}
        src_loc = locs.get(source_language) if isinstance(locs.get(source_language), dict) else {}
        src_subs = sorted((src_loc.get("substitutions") or {}).keys()) if isinstance(src_loc.get("substitutions"), dict) else []

        for lang in langs:
            loc = locs.get(lang)
            if not isinstance(loc, dict):
                issues.append((0, "missing", lang, key, ""))
                continue
            su_kind = unit_issue(loc.get("stringUnit"))
            if su_kind:
                issues.append((1 if su_kind == "needs-review" else 0, su_kind, lang, key, ""))

            subs = loc.get("substitutions") if isinstance(loc.get("substitutions"), dict) else {}
            for missing_sub in src_subs:
                if missing_sub not in subs:
                    issues.append((0, "plural", lang, key, f"substitution %#@{missing_sub}@ is missing"))

            leaves: list[tuple[str, object]] = []
            for sub_name, sub_val in subs.items():
                if not isinstance(sub_val, dict):
                    continue
                variations = sub_val.get("variations")
                if not isinstance(variations, dict):
                    continue
                for var_name, var_val in variations.items():
                    if not isinstance(var_val, dict):
                        continue
                    for cat_name, cat_val in var_val.items():
                        su = cat_val.get("stringUnit") if isinstance(cat_val, dict) else None
                        leaves.append((f"{sub_name}.{var_name}.{cat_name}", su))
            leaves.sort(key=lambda item: item[0])
            for path_str, su in leaves:
                kind = unit_issue(su)
                if kind:
                    issues.append((0, "plural", lang, key, f"{path_str} is {kind}"))

            for sub_name, sub_val in subs.items():
                if not isinstance(sub_val, dict):
                    continue
                variations = sub_val.get("variations")
                if isinstance(variations, dict):
                    plural = variations.get("plural")
                    if isinstance(plural, dict) and "other" not in plural:
                        issues.append((0, "plural", lang, key, f"{sub_name}.plural has no 'other' category"))

    issues.sort(key=lambda item: (item[0], item[2], item[3], item[4]))

    errors = 0
    warnings = 0
    broken: set[tuple[str, str]] = set()
    incomplete: dict[str, int] = {}
    group_sizes: dict[tuple[str, str], int] = {}

    for _, kind, lang, key, _ in issues:
        label = "warning" if kind == "needs-review" else "error"
        grp = (label, lang)
        group_sizes[grp] = group_sizes.get(grp, 0) + 1
        if label == "warning":
            warnings += 1
        else:
            errors += 1
            if (lang, key) not in broken:
                broken.add((lang, key))
                incomplete[lang] = incomplete.get(lang, 0) + 1

    print(f"=== {catalog_path} ===")
    print(f"Source language: {source_language}")
    print(
        f"Keys: {len(strings)} total, {len(checked)} translatable "
        f"({len(skipped_keys)} format-only, {opted_out} marked do-not-translate)\n"
    )

    width = max((len(lang) for lang in langs), default=0)
    total_checked = len(checked)
    for lang in langs:
        gap = incomplete.get(lang, 0)
        done = total_checked - gap
        pct = 100.0 if total_checked == 0 else (done * 100.0 / total_checked)
        mark = "❌" if gap else "✅"
        suffix = f"  -- {gap} missing" if gap else ""
        print(f"  {mark} {lang.ljust(width)}  {done}/{total_checked} ({pct:5.1f}%){suffix}")

    if skipped_keys and verbose:
        print("\n  Skipped as not translatable:")
        for sk in skipped_keys:
            print(f'    - "{sk}"')

    prev_group: tuple[str, str] | None = None
    prev_label: str | None = None
    shown = 0
    noted: set[tuple[str, str]] = set()
    for _, kind, lang, key, detail in issues:
        label = "warning" if kind == "needs-review" else "error"
        grp = (label, lang)
        if grp != prev_group:
            if label != prev_label:
                print()
            print(f"  {label}: {lang}: {group_sizes[grp]} issue(s)")
            shown = 0
            prev_group = grp
            prev_label = label
        if show_all or shown < max_issues:
            text = "" if key == "" else f'"{key}"'
            if detail:
                text = detail if not text else f"{text} -- {detail}"
            print(f"    [{kind}] {text}")
            shown += 1
        elif grp not in noted:
            noted.add(grp)
            print(f"    ... and {group_sizes[grp] - max_issues} more (pass --all to list them)")

    print()
    ok = not (errors > 0 or (strict and warnings > 0))
    return ok, warnings


def main(argv: list[str]) -> int:
    strict = False
    show_all = False
    verbose = False
    max_issues = 15
    languages: list[str] = []
    catalogs: list[str] = []

    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg == "--language":
            if i + 1 >= len(argv):
                fail("--language needs a language code")
            languages.append(argv[i + 1])
            i += 2
        elif arg == "--strict":
            strict = True
            i += 1
        elif arg == "--all":
            show_all = True
            i += 1
        elif arg == "--verbose":
            verbose = True
            i += 1
        elif arg == "--max-issues":
            if i + 1 >= len(argv) or not argv[i + 1].isdigit():
                fail("--max-issues needs a number")
            max_issues = int(argv[i + 1])
            i += 2
        elif arg in ("-h", "--help"):
            usage()
            return 0
        elif arg.startswith("-"):
            fail(f"unknown option: {arg} (try --help)")
        else:
            catalogs.append(arg)
            i += 1

    if not catalogs:
        catalogs = discover_catalogs()
        if not catalogs:
            fail("no .xcstrings catalogs found")

    exhaustive = True
    requested_langs: list[str] | None
    if not languages:
        if PROJECT_FILE.is_file():
            languages = project_languages(PROJECT_FILE)
        if not languages:
            print(
                f"warning: could not read knownRegions from {PROJECT_FILE}; "
                "falling back to the languages present in each catalog",
                file=sys.stderr,
            )
            exhaustive = False
            requested_langs = None
        else:
            requested_langs = languages
    else:
        exhaustive = False
        requested_langs = languages

    passed = True
    total_warnings = 0
    for catalog in catalogs:
        ok, warnings = check_catalog(
            catalog,
            requested_langs,
            exhaustive,
            strict=strict,
            show_all=show_all,
            verbose=verbose,
            max_issues=max_issues,
        )
        total_warnings += warnings
        if not ok:
            passed = False

    if passed:
        if total_warnings > 0:
            print(f"✅ All languages are fully translated ({total_warnings} needs-review warning(s)).")
        else:
            print("✅ All languages are fully translated.")
        return 0

    print("❌ Localization check failed. Open the catalog in Xcode to fill the gaps.")
    return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
PYEOF
