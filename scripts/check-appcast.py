#!/usr/bin/env python3
"""Validate a Sparkle appcast before it is published.

Checks that the generated item matches the release we just built: version,
build number, enclosure URL, file size, EdDSA signature shape, minimum macOS,
and (optionally) that the build number moved forward.
"""

import argparse
import base64
import binascii
import os
import sys
import xml.etree.ElementTree as ET
from email.utils import parsedate_to_datetime

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
SPARKLE = "{%s}" % SPARKLE_NS


def fail(message):
    print("error: %s" % message, file=sys.stderr)
    sys.exit(1)


def child_text(item, name):
    node = item.find(SPARKLE + name)
    return node.text.strip() if node is not None and node.text else None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--appcast", required=True)
    parser.add_argument("--version", required=True, help="CFBundleShortVersionString, e.g. 0.52.1")
    parser.add_argument("--build", required=True, help="CFBundleVersion, e.g. 0.52.1")
    parser.add_argument("--dmg", required=True)
    parser.add_argument("--download-prefix", required=True)
    parser.add_argument("--min-build", default=None, help="previous build; must sort before --build")
    parser.add_argument("--min-system", default=None, help="expected LSMinimumSystemVersion, e.g. 14.0")
    args = parser.parse_args()

    if not os.path.isfile(args.appcast):
        fail("appcast not found: %s" % args.appcast)
    if not os.path.isfile(args.dmg):
        fail("dmg not found: %s" % args.dmg)

    try:
        root = ET.parse(args.appcast).getroot()
    except ET.ParseError as error:
        fail("appcast is not valid XML: %s" % error)

    channel = root.find("channel")
    if channel is None:
        fail("appcast has no <channel>")

    items = channel.findall("item")
    if not items:
        fail("appcast has no <item>")

    matches = [item for item in items if child_text(item, "version") == args.build]
    if len(matches) != 1:
        found = [child_text(item, "version") for item in items]
        fail("expected exactly one item with sparkle:version=%s, found %s" % (args.build, found))
    item = matches[0]

    short_version = child_text(item, "shortVersionString")
    if short_version != args.version:
        fail("sparkle:shortVersionString is %r, expected %r" % (short_version, args.version))

    enclosure = item.find("enclosure")
    if enclosure is None:
        fail("item has no <enclosure>")

    dmg_name = os.path.basename(args.dmg)
    prefix = args.download_prefix if args.download_prefix.endswith("/") else args.download_prefix + "/"
    expected_url = prefix + dmg_name
    url = enclosure.get("url", "")
    if url != expected_url:
        fail("enclosure url is %r, expected %r" % (url, expected_url))

    length = enclosure.get("length", "")
    expected_length = os.path.getsize(args.dmg)
    if length != str(expected_length):
        fail("enclosure length is %r, expected %d" % (length, expected_length))

    signature = enclosure.get("{%s}edSignature" % SPARKLE_NS, "")
    if not signature:
        fail("enclosure has no sparkle:edSignature")
    try:
        decoded = base64.b64decode(signature, validate=True)
    except (binascii.Error, ValueError):
        fail("sparkle:edSignature is not valid base64")
    if len(decoded) != 64:
        fail("sparkle:edSignature decodes to %d bytes, expected 64" % len(decoded))

    if args.min_system is not None:
        minimum = child_text(item, "minimumSystemVersion")
        if minimum != args.min_system:
            fail("sparkle:minimumSystemVersion is %r, expected %r" % (minimum, args.min_system))

    if args.min_build is not None:
        # Versions are dotted triples (0.52.1). Compare numerically per part.
        def parts(v):
            try:
                return tuple(int(p) for p in v.split("."))
            except ValueError:
                fail("build is not a dotted numeric version: %r" % v)
        if parts(args.build) <= parts(args.min_build):
            fail("build %s is not greater than previous build %s" % (args.build, args.min_build))

    pub_date = item.findtext("pubDate")
    if pub_date:
        try:
            parsedate_to_datetime(pub_date.strip())
        except (TypeError, ValueError):
            fail("pubDate is not a valid RFC 822 date: %r" % pub_date)

    has_notes = item.find("description") is not None or item.find(SPARKLE + "releaseNotesLink") is not None
    if not has_notes:
        print("warning: item has no embedded release notes", file=sys.stderr)

    print(
        "appcast ok: version=%s build=%s url=%s size=%d signature=%dB"
        % (args.version, args.build, url, expected_length, len(decoded))
    )


if __name__ == "__main__":
    main()
