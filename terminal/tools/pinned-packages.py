#!/usr/bin/env python3 -I
"""pinned-packages.py WORKSPACE_STATE_JSON : fails unless GRDB and Sparkle resolved to the commit project.yml pins
(V1.6 security audit). Change both places together, after reading the new commit upstream."""
import json
import sys

PINS = {
    "grdb.swift": ("7.11.1", "b83108d10f42680d78f23fe4d4d80fc88dab3212"),
    "sparkle": ("2.10.1", "ab7d71291238df6e0492143b120c9b696a35f603"),
}

found = {d["packageRef"]["identity"]: d["state"].get("checkoutState", {})
         for d in json.load(open(sys.argv[1]))["object"]["dependencies"]}
bad = []
for name, (version, revision) in PINS.items():
    got = found.get(name, {})
    # Pinned by commit, so SwiftPM records no version; the commit is what counts.
    if got.get("revision") != revision:
        bad.append(f"{name}: want {version} {revision}, got {got.get('version')} {got.get('revision')}")
print("\n".join(bad))
sys.exit(1 if bad else 0)
