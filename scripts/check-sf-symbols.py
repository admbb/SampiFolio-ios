#!/usr/bin/env python3
"""Check that symbol names used by the UIKit source are covered by the runtime inventory.

The inventory is checked against the SF Symbols name reference noted in its metadata.
Actual UIImage resolution must additionally be tested on the target iPadOS version.
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
inventory = json.loads((ROOT / "scripts/sf-symbols-inventory.json").read_text(encoding="utf-8"))
known = {entry["name"] for entry in inventory["symbols"]}
references = {}
patterns = [
    r'(?:symbol|icon):\s*"([a-z][a-z0-9.]*)"',
    r'\bicon\s*=\s*"([a-z][a-z0-9.]*)"',
    r'\b(?:makeIconBtn|configure)\([^\n]*?"([a-z][a-z0-9.]*)"',
    r'^\s*\("([a-z][a-z0-9.]*)",\s*"',
]

for directory in (ROOT / "ios-app/App/Sources", ROOT / "ios-app/Modules"):
    for path in directory.rglob("*.swift"):
        source = path.read_text(encoding="utf-8")
        for number, line in enumerate(source.splitlines(), 1):
            names = []
            match = re.search(r"systemName:\s*([^\n]+)", line)
            if match:
                names.extend(re.findall(r'"([a-z][a-z0-9.]*)"', match.group(1)))
            for pattern in patterns:
                names.extend(re.findall(pattern, line))
            for name in names:
                references.setdefault(name, []).append(f"{path.relative_to(ROOT)}:{number}")
        if path.name == "SFModelTypes.swift":
            marker = "public var sfSymbolName: String {"
            if marker not in source or "public var isGeometry:" not in source:
                raise SystemExit("Cannot locate SFToolType.sfSymbolName for inventory verification")
            section = source.split(marker, 1)[1].split("public var isGeometry:", 1)[0]
            for name in re.findall(r'return\s+"([a-z][a-z0-9.]*)"', section):
                references.setdefault(name, []).append(f"{path.relative_to(ROOT)}:sfSymbolName")

missing = sorted(set(references) - known)
unused = sorted(known - set(references))
test_source = (ROOT / "ios-app/App/Tests/SFSymbolInventoryTests.swift").read_text(encoding="utf-8")
test_names = set(re.findall(r'"([a-z][a-z0-9.]*)"', test_source))
missing_tests = sorted(known - test_names)
for name in missing:
    print(f"MISSING from inventory: {name} ({references[name][0]})")
for name in unused:
    print(f"STALE inventory entry: {name}")
for name in missing_tests:
    print(f"MISSING runtime test: {name}")
if missing or unused or missing_tests:
    sys.exit(1)
print(f"SF Symbols inventory matches {len(known)} names in source; runtime resolution requires XCTest.")
