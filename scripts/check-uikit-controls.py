#!/usr/bin/env python3
"""Catch direct UIKit button construction outside the shared pointer policy."""
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1]
app = root / "ios-app"
factory = app / "Modules/SFUIKitDesign/Sources/SFControlStyles.swift"
sources = sorted((app / "App/Sources").rglob("*.swift")) + sorted((app / "Modules").glob("*/Sources/**/*.swift"))
direct = re.compile(r"\bUIButton(?:\.init)?\s*\(")
disabled = re.compile(r"\.isPointerInteractionEnabled\s*=\s*false\b")
failures = []
for path in sources:
    if path == factory:
        continue
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        code = line.split("//", 1)[0]
        if direct.search(code) or disabled.search(code):
            failures.append(f"{path.relative_to(root)}:{number}  {code.strip()}")
if failures:
    print("Use SFDesignTokens.button or compactButton to keep the shared pointer policy.")
    raise SystemExit("\n".join(failures))
print(f"UIKit button policy OK across {len(sources)} production Swift files.")
