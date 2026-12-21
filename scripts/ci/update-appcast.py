#!/usr/bin/env python3
"""Create or update a Sparkle 2 appcast.xml for White Noise macOS Direct DMG releases."""

from __future__ import annotations

import argparse
import email.utils
import html
import pathlib
import re
import sys
import xml.etree.ElementTree as ET
from datetime import datetime, timezone

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
DC_NS = "http://purl.org/dc/elements/1.1/"

ET.register_namespace("sparkle", SPARKLE_NS)
ET.register_namespace("dc", DC_NS)


def _sp(tag: str) -> str:
    return f"{{{SPARKLE_NS}}}{tag}"


def markdown_notes_to_html(markdown: str) -> str:
    """Convert simple Markdown release notes (headings + bullets + inline code) to clean HTML."""
    lines = markdown.strip().splitlines()
    if not lines:
        return ""

    out: list[str] = []
    in_list = False

    def flush_list() -> None:
        nonlocal in_list
        if in_list:
            out.append("</ul>")
            in_list = False

    def format_inline(text: str) -> str:
        escaped = html.escape(text)
        escaped = re.sub(r"`([^`]+)`", r"<code>\1</code>", escaped)
        escaped = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", escaped)
        return escaped

    for raw in lines:
        line = raw.strip()
        if not line:
            flush_list()
            continue
        if line.startswith("### "):
            flush_list()
            out.append(f"<h3>{format_inline(line[4:].strip())}</h3>")
        elif line.startswith("## "):
            flush_list()
            out.append(f"<h2>{format_inline(line[3:].strip())}</h2>")
        elif line.startswith("- ") or line.startswith("* "):
            if not in_list:
                out.append("<ul>")
                in_list = True
            out.append(f"<li>{format_inline(line[2:].strip())}</li>")
        else:
            flush_list()
            out.append(f"<p>{format_inline(line)}</p>")

    flush_list()
    return "\n".join(out)


def _new_appcast_tree(channel_title: str, channel_link: str) -> ET.ElementTree:
    rss = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(rss, "channel")
    title = ET.SubElement(channel, "title")
    title.text = channel_title
    link = ET.SubElement(channel, "link")
    link.text = channel_link
    desc = ET.SubElement(channel, "description")
    desc.text = "Direct DMG updates for White Noise macOS."
    lang = ET.SubElement(channel, "language")
    lang.text = "en"
    return ET.ElementTree(rss)


def _item_sort_key(item: ET.Element) -> tuple[int, str]:
    ver_el = item.find(_sp("version"))
    raw = (ver_el.text or "").strip() if ver_el is not None else ""
    try:
        return (int(raw), raw)
    except ValueError:
        return (-1, raw)


def update_appcast(
    *,
    existing_xml: str | None,
    version: str,
    build_number: str,
    dmg_url: str,
    ed_signature: str,
    length: int,
    min_macos: str,
    release_notes_markdown: str = "",
    pub_date: str | None = None,
    channel_title: str = "White Noise macOS",
    channel_link: str = "https://github.com/marmot-protocol/whitenoise-mac/releases",
    max_items: int = 20,
) -> str:
    if length <= 0:
        raise ValueError(f"DMG byte length must be positive, got {length}")
    if not ed_signature.strip():
        raise ValueError("Sparkle EdDSA signature must be non-empty")
    if not dmg_url.startswith("https://"):
        raise ValueError(f"DMG download URL must use https://, got {dmg_url!r}")

    if existing_xml and existing_xml.strip():
        root = ET.fromstring(existing_xml)
        tree = ET.ElementTree(root)
    else:
        tree = _new_appcast_tree(channel_title, channel_link)
        root = tree.getroot()

    channel = root.find("channel")
    if channel is None:
        raise ValueError("Existing appcast.xml is missing <channel>")

    # Remove any existing item with the same sparkle:version (idempotent re-runs).
    existing_items: list[ET.Element] = []
    for item in list(channel.findall("item")):
        channel.remove(item)
        ver_el = item.find(_sp("version"))
        if ver_el is not None and (ver_el.text or "").strip() == str(build_number):
            continue
        existing_items.append(item)

    new_item = ET.Element("item")
    ET.SubElement(new_item, "title").text = f"Version {version}"
    ET.SubElement(new_item, "pubDate").text = pub_date or email.utils.format_datetime(
        datetime.now(timezone.utc)
    )
    ET.SubElement(new_item, _sp("version")).text = str(build_number)
    ET.SubElement(new_item, _sp("shortVersionString")).text = version
    ET.SubElement(new_item, _sp("minimumSystemVersion")).text = min_macos

    notes_html = markdown_notes_to_html(release_notes_markdown)
    if notes_html:
        ET.SubElement(new_item, "description").text = notes_html

    ET.SubElement(
        new_item,
        "enclosure",
        {
            "url": dmg_url,
            _sp("edSignature"): ed_signature.strip(),
            "length": str(length),
            "type": "application/octet-stream",
        },
    )

    all_items = [new_item, *existing_items]
    all_items.sort(key=_item_sort_key, reverse=True)
    for item in all_items[:max_items]:
        channel.append(item)

    ET.indent(tree, space="  ")
    xml_bytes = ET.tostring(root, encoding="utf-8", xml_declaration=True)
    result = xml_bytes.decode("utf-8") + "\n"
    # Validate round-trip parse before returning.
    ET.fromstring(result)
    return result


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", help="Optional path to existing appcast.xml")
    parser.add_argument("--output", required=True, help="Output path for updated appcast.xml")
    parser.add_argument("--version", required=True, help="Marketing version (e.g. 2026.12.18)")
    parser.add_argument("--build-number", required=True, help="CFBundleVersion integer (e.g. 33)")
    parser.add_argument("--dmg-url", required=True, help="HTTPS download URL for the notarized DMG")
    parser.add_argument("--ed-signature", required=True, help="Sparkle EdDSA signature")
    parser.add_argument("--length", type=int, required=True, help="DMG byte length")
    parser.add_argument("--min-macos", default="15.6", help="Minimum macOS version")
    parser.add_argument("--notes-file", help="Optional Markdown release notes file")
    parser.add_argument("--pub-date", help="Optional RFC 2822 publication date override")
    args = parser.parse_args(argv)

    existing_xml = None
    if args.input:
        in_path = pathlib.Path(args.input)
        if in_path.is_file():
            existing_xml = in_path.read_text(encoding="utf-8")

    notes = ""
    if args.notes_file:
        notes_path = pathlib.Path(args.notes_file)
        if notes_path.is_file():
            notes = notes_path.read_text(encoding="utf-8")

    try:
        updated = update_appcast(
            existing_xml=existing_xml,
            version=args.version,
            build_number=args.build_number,
            dmg_url=args.dmg_url,
            ed_signature=args.ed_signature,
            length=args.length,
            min_macos=args.min_macos,
            release_notes_markdown=notes,
            pub_date=args.pub_date,
        )
    except ValueError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    out_path = pathlib.Path(args.output)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(updated, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
