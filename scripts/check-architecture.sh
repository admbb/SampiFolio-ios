#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ERRORS=0

echo "==> 1. Checking AGENTS.md thin-entry line budget (<= 30 lines)"
LINES=$(wc -l < "$ROOT_DIR/AGENTS.md")
if (( LINES > 30 )); then
  echo "FAIL: AGENTS.md has $LINES lines (limit 30)"
  ERRORS=$((ERRORS + 1))
fi

echo "==> 2. Enforcing ZERO SwiftUI in main stage, renderer, design kit, and app entry"
SWIFTUI_DIRS=(
  "$ROOT_DIR/ios-app/Modules/SFInkCanvas"
  "$ROOT_DIR/ios-app/Modules/SFMetalRenderer"
  "$ROOT_DIR/ios-app/Modules/SFUIKitDesign"
  "$ROOT_DIR/ios-app/App/Sources"
)
for dir in "${SWIFTUI_DIRS[@]}"; do
  if [[ -d "$dir" ]]; then
    if grep -rnE "import[[:space:]]+SwiftUI|UIHostingController" "$dir"; then
      echo "FAIL: SwiftUI forbidden in $dir"
      ERRORS=$((ERRORS + 1))
    fi
  fi
done

echo "==> 3. Checking Metal 3 shaders forbid FP64 (double)"
if grep -rnE "\bdouble[0-9]?\b" "$ROOT_DIR/ios-app/Modules/SFMetalRenderer/Shaders"; then
  echo "FAIL: FP64 double is not supported in Metal shaders"
  ERRORS=$((ERRORS + 1))
fi

echo "==> 4. Checking local Markdown links in AGENTS.md, agent/, docs/"
python3 - "$ROOT_DIR" <<'PY'
import os, re, sys, urllib.parse
root = sys.argv[1]
docs = [os.path.join(root, "AGENTS.md")]
for sub in ("agent", "docs"):
    base = os.path.join(root, sub)
    if os.path.isdir(base):
        for r, _, files in os.walk(base):
            for f in files:
                if f.endswith(".md"):
                    docs.append(os.path.join(r, f))
missing = []
count = 0
for doc in docs:
    text = open(doc, encoding="utf-8").read()
    for m in re.finditer(r'(?<!\!)\[[^\]]+\]\(([^)]+)\)', text):
        target = m.group(1).strip()
        if re.match(r'^(https?://|mailto:|#)', target):
            continue
        rel = target.split('#', 1)[0].strip('<>')
        if not rel:
            continue
        count += 1
        resolved = os.path.normpath(os.path.join(os.path.dirname(doc), urllib.parse.unquote(rel)))
        if not os.path.exists(resolved):
            missing.append(f"{os.path.relpath(doc, root)} -> {target}")
if missing:
    for item in missing:
        print("MISSING LINK:", item)
    sys.exit(1)
print(f"OK: {len(docs)} markdown files, {count} local links verified.")
PY

if (( ERRORS > 0 )); then
  echo "Architecture check FAILED with $ERRORS error(s)."
  exit 1
fi
echo "Architecture check PASSED."
