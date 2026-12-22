#!/usr/bin/env bash
set -euo pipefail

# Optional helper to sync KaTeX fonts and offline GeoGebra assets from a sibling Android checkout.
ANDROID_REPO="${1:-../sampifolio-andriod}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_ASSETS="$ANDROID_REPO/native-app/app/src/main/assets"

if [[ ! -d "$SRC_ASSETS" ]]; then
  echo "Android assets directory not found: $SRC_ASSETS"
  exit 1
fi

mkdir -p "$ROOT_DIR/ios-app/App/Resources/Bundled/Fonts"
cp "$SRC_ASSETS"/fonts/KaTeX_*.ttf "$ROOT_DIR/ios-app/App/Resources/Bundled/Fonts/"
echo "Synced KaTeX fonts."

if [[ -d "$SRC_ASSETS/geogebra" ]]; then
  mkdir -p "$ROOT_DIR/ios-app/App/Resources/Bundled/geogebra"
  cp -R "$SRC_ASSETS/geogebra/." "$ROOT_DIR/ios-app/App/Resources/Bundled/geogebra/"
  echo "Synced offline GeoGebra assets."
fi
