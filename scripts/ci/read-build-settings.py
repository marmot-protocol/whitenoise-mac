#!/usr/bin/env python3
"""Resolve Xcode target build settings directly from project.pbxproj and Config/*.xcconfig.

Avoids spawning `xcodebuild -showBuildSettings` (which triggers SwiftPM package resolution
and DerivedData setup) during lightweight static sanity checks.
"""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys


def _strip_xcconfig_comment(line: str) -> str:
    """Strip an unquoted // comment while preserving URL schemes like https:// or https:/$()/."""
    i = 0
    n = len(line)
    while i < n - 1:
        if line[i] == "/" and line[i + 1] == "/":
            if i == 0 or line[i - 1].isspace():
                return line[:i].rstrip()
        i += 1
    return line


def _merge_value(existing: str | None, new_value: str) -> str:
    if "$(inherited)" in new_value:
        replacement = existing or ""
        merged = new_value.replace("$(inherited)", replacement)
        return " ".join(merged.split())
    return new_value


def parse_xcconfig(path: pathlib.Path, *, seen: set[pathlib.Path] | None = None) -> dict[str, str]:
    """Parse an .xcconfig file and its #include / #include? chain."""
    resolved = path.resolve()
    visited = set() if seen is None else set(seen)
    if resolved in visited:
        return {}
    if not resolved.exists():
        raise FileNotFoundError(f"xcconfig not found: {resolved}")
    visited.add(resolved)

    settings: dict[str, str] = {}
    for raw_line in resolved.read_text(encoding="utf-8").splitlines():
        line = _strip_xcconfig_comment(raw_line.strip())
        if not line:
            continue
        inc = re.match(r'^#include(\??)\s+"([^"]+)"\s*$', line)
        if inc:
            optional = inc.group(1) == "?"
            inc_path = (resolved.parent / inc.group(2)).resolve()
            if inc_path.exists():
                for k, v in parse_xcconfig(inc_path, seen=visited).items():
                    settings[k] = _merge_value(settings.get(k), v)
            elif not optional:
                raise FileNotFoundError(f"Missing required xcconfig include '{inc.group(2)}' in {resolved}")
            continue
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        value = value.strip().replace("/$()/", "//")
        if key:
            settings[key] = _merge_value(settings.get(key), value)
    return settings


def _parse_pbx_kv_block(block: str) -> dict[str, str]:
    settings: dict[str, str] = {}
    i = 0
    n = len(block)
    while i < n:
        m = re.search(r'("([^"]+)"|([A-Za-z0-9_.\[\]*=-]+))\s*=\s*', block[i:])
        if not m:
            break
        key = m.group(2) if m.group(2) is not None else m.group(3)
        pos = i + m.end()
        while pos < n and block[pos].isspace():
            pos += 1
        if pos >= n:
            break
        if block[pos] == "(":
            end = block.find(");", pos)
            if end == -1:
                raise ValueError(f"Unterminated list value for build setting '{key}'")
            raw_list = block[pos + 1 : end]
            items = [
                item[1:-1].replace('\\"', '"') if item.startswith('"') else item
                for item in re.findall(r'"(?:[^"\\]|\\.)*"|[^,\s]+', raw_list)
            ]
            settings[key] = " ".join(items)
            i = end + 2
        elif block[pos] == '"':
            j = pos + 1
            chars: list[str] = []
            while j < n:
                if block[j] == "\\" and j + 1 < n:
                    chars.append(block[j + 1])
                    j += 2
                    continue
                if block[j] == '"':
                    break
                chars.append(block[j])
                j += 1
            settings[key] = "".join(chars)
            end = block.find(";", j)
            i = (end + 1) if end != -1 else j + 1
        else:
            end = block.find(";", pos)
            if end == -1:
                raise ValueError(f"Unterminated scalar value for build setting '{key}'")
            settings[key] = block[pos:end].strip()
            i = end + 1
    return settings


def _expand_variables(settings: dict[str, str]) -> dict[str, str]:
    out = dict(settings)
    pattern = re.compile(r"\$\(([A-Za-z0-9_]+)\)")
    for _ in range(8):
        changed = False
        for key, value in list(out.items()):
            new_value = pattern.sub(lambda m: out.get(m.group(1), m.group(0)), value)
            if new_value != value:
                out[key] = new_value
                changed = True
        if not changed:
            break
    return out


def resolve_all_build_settings(pbxproj_path: pathlib.Path) -> dict[tuple[str, str], dict[str, str]]:
    """Return {(target_name, configuration_name): resolved_settings} for all native targets."""
    pbxproj_path = pbxproj_path.resolve()
    root_dir = pbxproj_path.parent.parent
    text = pbxproj_path.read_text(encoding="utf-8")

    file_refs: dict[str, str] = {}
    for m in re.finditer(
        r"([A-F0-9]{24})\s*/\*[^*]*\*/\s*=\s*\{isa = PBXFileReference;(.*?)\};",
        text,
        re.S,
    ):
        pm = re.search(r'path = ("[^"]+"|[^;]+);', m.group(2))
        if pm:
            file_refs[m.group(1)] = pm.group(1).strip().strip('"')

    proj_m = re.search(r"isa = PBXProject;.*?buildConfigurationList = ([A-F0-9]{24})\b", text, re.S)
    if not proj_m:
        raise ValueError("PBXProject buildConfigurationList not found in pbxproj")
    proj_cfg_list = proj_m.group(1)

    target_cfg_lists: dict[str, str] = {}
    for m in re.finditer(
        r"/\*\s*([^*]+?)\s*\*/\s*=\s*\{\s*isa = PBXNativeTarget;(.*?)\n\t\t\};",
        text,
        re.S,
    ):
        cl = re.search(r"buildConfigurationList = ([A-F0-9]{24})\b", m.group(2))
        if cl:
            target_cfg_lists[m.group(1).strip()] = cl.group(1)

    cfg_lists: dict[str, list[str]] = {}
    for m in re.finditer(
        r"([A-F0-9]{24})\s*/\*[^*]*\*/\s*=\s*\{\s*isa = XCConfigurationList;.*?buildConfigurations = \((.*?)\);",
        text,
        re.S,
    ):
        cfg_lists[m.group(1)] = re.findall(r"([A-F0-9]{24})", m.group(2))

    configs: dict[str, tuple[str, str | None, dict[str, str]]] = {}
    for m in re.finditer(
        r"([A-F0-9]{24})\s*/\*[^*]*\*/\s*=\s*\{\s*isa = XCBuildConfiguration;(.*?)\n\t\t\};",
        text,
        re.S,
    ):
        cid, body = m.group(1), m.group(2)
        name_m = re.search(r'\bname = ("[^"]+"|[^;]+);', body)
        base_m = re.search(r"\bbaseConfigurationReference = ([A-F0-9]{24})\b", body)
        bs_m = re.search(r"buildSettings = \{(.*?)\n\t\t\t\};", body, re.S)
        if not name_m or not bs_m:
            continue
        cname = name_m.group(1).strip().strip('"')
        base_path = file_refs.get(base_m.group(1)) if base_m else None
        configs[cid] = (cname, base_path, _parse_pbx_kv_block(bs_m.group(1)))

    proj_by_name = {
        configs[cid][0]: configs[cid] for cid in cfg_lists.get(proj_cfg_list, []) if cid in configs
    }

    resolved: dict[tuple[str, str], dict[str, str]] = {}
    for target_name, clid in target_cfg_lists.items():
        for cid in cfg_lists.get(clid, []):
            if cid not in configs:
                continue
            cfg_name, target_base, target_settings = configs[cid]
            merged: dict[str, str] = {"CONFIGURATION": cfg_name, "TARGET_NAME": target_name}

            def apply(layer: dict[str, str]) -> None:
                for k, v in layer.items():
                    merged[k] = _merge_value(merged.get(k), v)

            # Xcode precedence: Project xcconfig < Project pbxproj < Target xcconfig < Target pbxproj
            if cfg_name in proj_by_name:
                _, proj_base, proj_settings = proj_by_name[cfg_name]
                if proj_base:
                    apply(parse_xcconfig(root_dir / proj_base))
                apply(proj_settings)
            if target_base:
                apply(parse_xcconfig(root_dir / target_base))
            apply(target_settings)
            resolved[(target_name, cfg_name)] = _expand_variables(merged)
    return resolved


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--pbxproj",
        default="whitenoise-mac.xcodeproj/project.pbxproj",
        help="Path to project.pbxproj",
    )
    parser.add_argument("--target", help="Native target name")
    parser.add_argument("--configuration", help="Build configuration name")
    parser.add_argument(
        "--format",
        choices=("xcodebuild", "json"),
        default="xcodebuild",
        help="Output format (xcodebuild prints '    KEY = VALUE' lines compatible with awk readers)",
    )
    parser.add_argument(
        "--write",
        action="append",
        default=[],
        metavar="TARGET:CONFIG=PATH",
        help="Write xcodebuild-formatted build settings for TARGET:CONFIG to PATH (repeatable)",
    )
    args = parser.parse_args(argv)

    all_settings = resolve_all_build_settings(pathlib.Path(args.pbxproj))

    if args.write:
        for spec in args.write:
            if "=" not in spec or ":" not in spec.split("=", 1)[0]:
                parser.error(f"invalid --write spec {spec!r}; expected TARGET:CONFIG=PATH")
            lhs, out_path = spec.split("=", 1)
            target_name, cfg_name = lhs.split(":", 1)
            key = (target_name, cfg_name)
            if key not in all_settings:
                print(
                    f"error: target '{target_name}' configuration '{cfg_name}' not found",
                    file=sys.stderr,
                )
                return 1
            lines = [f"    {k} = {v}\n" for k, v in sorted(all_settings[key].items())]
            pathlib.Path(out_path).write_text("".join(lines), encoding="utf-8")
        return 0

    if args.target and args.configuration:
        key = (args.target, args.configuration)
        if key not in all_settings:
            print(
                f"error: target '{args.target}' configuration '{args.configuration}' not found",
                file=sys.stderr,
            )
            return 1
        settings = all_settings[key]
        if args.format == "json":
            print(json.dumps(settings, indent=2, sort_keys=True))
        else:
            for k in sorted(settings):
                print(f"    {k} = {settings[k]}")
        return 0

    if args.format == "json":
        payload = {f"{t}:{c}": v for (t, c), v in sorted(all_settings.items())}
        print(json.dumps(payload, indent=2, sort_keys=True))
        return 0

    parser.error("--target and --configuration are required unless --format json is used")
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
