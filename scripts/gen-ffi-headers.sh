#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HEADER="$ROOT_DIR/rust-core/crates/sf-ffi/include/sampifolio_core.h"

if ! command -v cbindgen >/dev/null 2>&1; then
  echo "cbindgen not installed; skipping automatic regeneration. Current header: $HEADER"
  exit 0
fi

TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT
cbindgen --config "$ROOT_DIR/rust-core/cbindgen.toml" --crate sf-ffi --output "$TMP" "$ROOT_DIR/rust-core/crates/sf-ffi"

if [[ "${1:-}" == "--check" ]]; then
  echo "cbindgen ran successfully (verify manual sync against $HEADER)."
else
  cp "$TMP" "$HEADER"
  echo "Updated $HEADER"
fi
