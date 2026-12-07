#!/bin/bash
# Runs every test. None of them touch a real AeroSpace or ~/.config: they use
# tests/fake-aerospace and a throwaway extras folder.
#
#   tests/run.sh [IMAGE_DIR]
#
# The Settings window test also renders each tab and editor to PNGs in
# IMAGE_DIR (default: a folder in $TMPDIR, printed at the end) to look over.
set -euo pipefail

tests="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
extras="$(dirname "$tests")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
images="${1:-${TMPDIR:-/tmp}/aerospace-extras-test-images}"
mkdir -p "$images"

echo "== workflow.py"
for python in python3 /usr/bin/python3; do
  command -v "$python" >/dev/null || continue
  echo "-- $("$python" --version 2>&1)"
  "$python" -I -B -m unittest discover -s "$tests" -t "$tests"
done

sdk="$(/usr/bin/xcode-select -p)/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
[ -d "$sdk" ] || sdk="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
# build NAME ENTRY FILE...: ENTRY is compiled as main.swift, so it may run code at the top level.
build() {
  local name="$1" entry="$2"
  shift 2
  mkdir -p "$work/$name"
  cp "$entry" "$work/$name/main.swift"
  /usr/bin/xcrun swiftc -sdk "$sdk" -target "$(uname -m)-apple-macosx13.0" "$work/$name/main.swift" "$@" -o "$work/$name/test"
}
app="$extras/swift/app"

echo "== Swift builds (macOS 13+)"
for tool in "$extras"/swift/tools/*.swift; do
  /usr/bin/xcrun swiftc -sdk "$sdk" -target "$(uname -m)-apple-macosx13.0" "$tool" -o "$work/$(basename "$tool" .swift)"
done
/usr/bin/xcrun swiftc -sdk "$sdk" -target "$(uname -m)-apple-macosx13.0" "$app"/*.swift -o "$work/app"
echo "tools and app build"

echo "== Settings model"
build model "$tests/SettingsModelTests.swift" "$app/Kit.swift" "$app/SettingsModel.swift"
"$work/model/test"

echo "== Settings window"
build window "$tests/SettingsWindowTest.swift" "$app/Kit.swift" "$app/SettingsModel.swift" "$app/SettingsView.swift"
kit="$work/kit"
mkdir -p "$kit"
ln -s "$extras/scripts/workflow.py" "$kit/workflow.py"
AEROSPACE_EXTRAS_DIR="$kit" AEROSPACE_BIN="$tests/fake-aerospace" FAKE_MONITORS=$'Built-in Display\nDesk Monitor' \
  "$work/window/test" "$images"
echo "Pictures of the Settings window: $images"
