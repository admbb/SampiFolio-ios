#!/bin/bash
set -eo pipefail
framework=ios-app/Frameworks/Python.xcframework
packages="$PROJECT_DIR/ios-app/Vendor/python_packages"
app="${CODESIGNING_FOLDER_PATH:?}"
test "$ARCHS" = arm64 || { echo "Python wheels require arm64"; exit 1; }
version=$(cat "$packages/version")
stdlib="python/lib/python$version"
source "$PROJECT_DIR/$framework/build/utils.sh"
# Unsigned CI still needs ad-hoc signatures for the converted extensions.
export EXPANDED_CODE_SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
install_stdlib "$framework"
mkdir -p "$app/app_packages"
rsync -a --delete --exclude .sf-generated "$packages/app_packages.$PLATFORM_NAME/" "$app/app_packages/"
test -f "$app/python_app/sf_runner.py"
test -f "$app/app_packages/matplotlib/__init__.py"
test -f "$app/app_packages/sympy/__init__.py"
test -d "$app/$stdlib/lib-dynload"
find "$app/python" "$app/app_packages" -type d \( -name tkinter -o -name test -o -name tests -o -name ensurepip -o -name idlelib -o -name turtledemo -o -name pip \) -prune -exec rm -rf {} +
find "$app/python" "$app/app_packages" -type f \( -name '*.a' -o -name '_tkinter*.so' \) -delete
if grep -i 'itms-services' "$app/$stdlib/urllib/parse.py"; then
    echo "Unsupported scheme in Python standard library"
    exit 1
fi
process_dylibs "$framework" "$stdlib/lib-dynload"
process_dylibs "$framework" app_packages
test -z "$(find "$app/python" "$app/app_packages" \( -name '*.a' -o -name '*.so' -o -name '*.dylib' \) -print -quit)"
