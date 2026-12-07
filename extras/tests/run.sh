#!/bin/bash
# Runs every test. None of them touch a real AeroSpace or ~/.config: they use
# tests/fake-aerospace and a throwaway extras folder.
#
#   tests/run.sh [IMAGE_DIR]
#
# The window tests also render each tab, step and editor to PNGs in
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
target="$(uname -m)-apple-macosx13.0"
app="$extras/swift/app"
# The app's files but its entry point, for the tests to build on.
app_files=()
for file in "$app"/*.swift; do [ "$(basename "$file")" = main.swift ] || app_files+=("$file"); done

# build NAME ENTRY: ENTRY is compiled as main.swift, so it may run code at the top level.
build() {
  mkdir -p "$work/$1"
  cp "$2" "$work/$1/main.swift"
  /usr/bin/xcrun swiftc -sdk "$sdk" -target "$target" "$work/$1/main.swift" "$tests/TestSupport.swift" "${app_files[@]}" -o "$work/$1/test"
}

# new_kit NAME: an empty extras folder with workflow.py in it, as install.sh links it.
new_kit() {
  mkdir -p "$work/$1"
  ln -s "$extras/scripts/workflow.py" "$work/$1/workflow.py"
  printf '%s\n' "$work/$1"
}

echo "== Swift builds (macOS 13+)"
for tool in "$extras"/swift/tools/*.swift; do
  /usr/bin/xcrun swiftc -sdk "$sdk" -target "$target" "$tool" -o "$work/$(basename "$tool" .swift)"
done
/usr/bin/xcrun swiftc -sdk "$sdk" -target "$target" "$app"/*.swift -o "$work/app"
echo "tools and app build"

echo "== Models"
build models "$tests/ModelTests.swift"
"$work/models/test"

export AEROSPACE_BIN="$tests/fake-aerospace"
export FAKE_MONITORS=$'Built-in Display\nDesk Monitor'

echo "== Settings window"
build settings "$tests/SettingsWindowTest.swift"
AEROSPACE_EXTRAS_DIR="$(new_kit kit-settings)" "$work/settings/test" "$images"

echo "== Setup window"
build setup "$tests/SetupWindowTest.swift"
kit="$(new_kit kit-setup)"
ln -s "$tests/fake-switch" "$kit/switch.sh"
AEROSPACE_EXTRAS_DIR="$kit" FAKE_SWITCH_LOG="$work/switches" FAKE_CONFIG_FILE="$work/running-config" \
  "$work/setup/test" "$images"

echo "Pictures of the Settings and setup windows: $images"
