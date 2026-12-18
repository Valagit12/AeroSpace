#!/bin/bash
# Installs the extras on this Mac. Safe to run again, e.g. after a git pull.
#
#   ./install.sh            every step below, in order
#   ./install.sh STEP...    only the steps named
#
# Steps:
#   link    link workflow.py, ws-group.sh and switch.sh into ~/.config/aerospace-extras
#   config  render ~/.config/aerospace-extras/aerospace.toml from config/aerospace.toml
#           and this machine's settings
#   tools   build ffm-guard, monitor-watch and shortcuts into ~/.config/aerospace-extras/bin
#   app     build ~/Applications/AeroSpace Extras/AeroSpace Extras.app, for
#           workspace profiles and Settings
#   agents  set up the background tools and the agent that starts AeroSpace
#           with the extras; they only run once you switch to the extras
#
# A full install first installs AeroSpace with Homebrew if it is missing. On a
# Mac without Homebrew or the Command Line Tools, bootstrap.sh sets those up too.
#
# Everything goes in its own places, apart from AeroSpace's usual config, so an
# existing setup keeps working. Installing does not switch AeroSpace over: the
# first full install opens the setup window, which asks at the end. From a
# terminal, ~/.config/aerospace-extras/switch.sh on switches, and off goes back.
set -euo pipefail

extras_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
kit_dir="${AEROSPACE_EXTRAS_DIR:-$HOME/.config/aerospace-extras}"
bin_dir="$kit_dir/bin"
app_name="AeroSpace Extras"
app_dir="$HOME/Applications/$app_name/$app_name.app"
app_bundle_id="local.aerospace-extras.app"
url_scheme="aerospace-extras"
agents_dir="$HOME/Library/LaunchAgents"
domain="gui/$(id -u)"
# Oldest macOS everything is built for.
min_macos="13.0"
backup_dir="$kit_dir/backup/$(date +%Y%m%d-%H%M%S)"
rendered_marker='# Rendered by `workflow.py monitor-layout`'
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

say() { printf '==> %s\n' "$*"; }

aerospace_installed() { [ -d /Applications/AeroSpace.app ] || [ -d "$HOME/Applications/AeroSpace.app" ]; }

# The extras run on top of AeroSpace, so a full install gets it first.
ensure_aerospace() {
  aerospace_installed && return 0
  if command -v brew >/dev/null 2>&1; then
    say "installing AeroSpace with Homebrew"
    brew install --cask nikitabobko/tap/aerospace
  else
    say "AeroSpace is not installed, and there is no Homebrew to install it with."
    say "Run bootstrap.sh instead, or install AeroSpace (https://nikitabobko.github.io/AeroSpace/guide#installation) and then this again."
  fi
}

back_up() {
  mkdir -p "$backup_dir"
  mv "$1" "$backup_dir/"
  say "moved the old $(basename "$1") to $backup_dir"
}

step_link() {
  mkdir -p "$kit_dir"
  local name path
  for name in workflow.py ws-group.sh switch.sh; do
    path="$kit_dir/$name"
    # A link is from an earlier install (maybe of a copy elsewhere); a file is not ours.
    if [ -e "$path" ] && [ ! -L "$path" ]; then back_up "$path"; fi
    ln -sfn "$extras_dir/scripts/$name" "$path"
  done
  say "linked workflow.py, ws-group.sh and switch.sh into $kit_dir"
}

# Whether a file is ours to replace: rendered, or the template put in place as is.
is_rendered() {
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  head -n 1 "$1" | grep -qF "$rendered_marker" || cmp -s "$1" "$extras_dir/config/aerospace.toml"
}

step_config() {
  local live="$kit_dir/aerospace.toml"
  if [ ! -e "$kit_dir/workflow.py" ]; then step_link; fi
  if { [ -e "$live" ] || [ -L "$live" ]; } && ! is_rendered "$live"; then back_up "$live"; fi
  # Rendering asks AeroSpace which monitors are plugged in, but only reloads it
  # if it is running this config. Without AeroSpace running, put the template in
  # place as is: the monitors are filled in when it starts (after-startup-command).
  if aerospace list-monitors >/dev/null 2>&1; then
    "$kit_dir/workflow.py" monitor-layout --no-show
  elif [ ! -e "$live" ]; then
    cp "$extras_dir/config/aerospace.toml" "$live"
    say "AeroSpace is not running: installed the template; the monitors are filled in when it starts"
  fi
}

require_swift() {
  if ! /usr/bin/xcode-select -p >/dev/null 2>&1; then
    echo "install.sh: building needs the Xcode Command Line Tools: run xcode-select --install" >&2
    exit 1
  fi
}

sdk_path() {
  # xcrun can hand back the Command Line Tools SDK, which may be newer than the
  # swiftc that xcode-select points at; that mismatch fails the build outright.
  # Prefer the SDK shipped alongside the selected compiler.
  local xcode_sdk
  xcode_sdk="$(/usr/bin/xcode-select -p)/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
  if [ -d "$xcode_sdk" ]; then
    printf '%s\n' "$xcode_sdk"
  else
    /usr/bin/xcrun --sdk macosx --show-sdk-path
  fi
}

# build OUTPUT SOURCE...: builds next to OUTPUT and then moves it into place,
# so a copy that is running keeps its own file instead of crashing mid-rebuild.
build() {
  local output="$1"
  shift
  /usr/bin/xcrun swiftc -O \
    -sdk "$(sdk_path)" \
    -target "$(uname -m)-apple-macosx$min_macos" \
    "$@" \
    -o "$output.new"
  mv -f "$output.new" "$output"
}

step_tools() {
  require_swift
  mkdir -p "$bin_dir"
  build "$bin_dir/ffm-guard" "$extras_dir/swift/tools/FfmGuard.swift"
  build "$bin_dir/monitor-watch" "$extras_dir/swift/tools/MonitorWatch.swift"
  build "$bin_dir/shortcuts" "$extras_dir/swift/tools/Shortcuts.swift"
  say "built ffm-guard, monitor-watch and shortcuts into $bin_dir"
}

step_app() {
  require_swift
  local contents="$app_dir/Contents"
  mkdir -p "$contents/MacOS"
  # Anything left in MacOS/ from an older build is unsigned, and one unsigned
  # file in the bundle fails the whole signature.
  rm -rf "${contents:?}/MacOS/"*
  build "$contents/MacOS/$app_name" "$extras_dir"/swift/app/*.swift

  cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$app_name</string>
  <key>CFBundleDisplayName</key><string>$app_name</string>
  <key>CFBundleIdentifier</key><string>$app_bundle_id</string>
  <key>CFBundleExecutable</key><string>$app_name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>$min_macos</string>
  <key>NSHighResolutionCapable</key><true/>
  <!-- Saving a workspace asks Ghostty for each window's directory and each
       browser for its front tab; without this key macOS denies the Apple
       Event outright instead of offering the permission prompt. -->
  <key>NSAppleEventsUsageDescription</key>
  <string>AeroSpace Extras reads open terminal directories and browser tabs so it can reopen them later.</string>
  <!-- Profile launchers restore through this scheme instead of running
       workflow.py themselves, so every Apple Event is sent by this one app and
       each target app only has to be approved once. Unlike a command-line
       argument, a URL also reaches a copy of the app that is already open.
       aerospace-extras://settings opens the Settings window. -->
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>$app_bundle_id</string>
      <key>CFBundleURLSchemes</key>
      <array><string>$url_scheme</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

  # Sign after the plist is written so the signature seals it; without an
  # identifier the ad-hoc signature is not bound to the bundle id and macOS keeps
  # treating rebuilt copies as a different app for permissions.
  /usr/bin/codesign --force --sign - --identifier "$app_bundle_id" "$app_dir"
  # Registers the app, and with it the URL scheme the launchers use.
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
    -f "$app_dir" >/dev/null 2>&1 || true
  /usr/bin/mdimport "$app_dir" >/dev/null 2>&1 || true
  say "built $app_dir"
}

# write_agent LABEL KEEP_ALIVE PROGRAM [ARG...]
write_agent() {
  local label="$1" keep_alive="$2"
  shift 2
  local arguments="" argument
  for argument in "$@"; do arguments+="    <string>$argument</string>"$'\n'; done
  mkdir -p "$agents_dir"
  cat > "$agents_dir/$label.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key>
  <array>
$arguments  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><$keep_alive/>
  <key>ProcessType</key><string>Background</string>
</dict>
</plist>
PLIST
}

step_agents() {
  local tool
  for tool in ffm-guard monitor-watch; do
    if [ ! -x "$bin_dir/$tool" ]; then
      echo "install.sh: $bin_dir/$tool is missing; run ./install.sh tools first" >&2
      exit 1
    fi
  done
  write_agent local.aerospace-extras.start false \
    /usr/bin/open -b bobko.aerospace --args --config-path "$kit_dir/aerospace.toml"
  write_agent local.aerospace-extras.ffm-guard true "$bin_dir/ffm-guard"
  write_agent local.aerospace-extras.monitor-watch true "$bin_dir/monitor-watch"
  if launchctl print "$domain/local.aerospace-extras.monitor-watch" >/dev/null 2>&1; then
    # The extras are on: restart the tools so they run the new builds.
    for tool in ffm-guard monitor-watch; do
      launchctl bootout "$domain/local.aerospace-extras.$tool" 2>/dev/null || true
      launchctl bootstrap "$domain" "$agents_dir/local.aerospace-extras.$tool.plist"
    done
    say "restarted ffm-guard and monitor-watch"
  else
    # Off: keep all three from starting at login until switch.sh on.
    for tool in start ffm-guard monitor-watch; do launchctl disable "$domain/local.aerospace-extras.$tool"; done
    say "installed the background tools; they start once you switch to the extras"
  fi
}

full=0
if [ $# -eq 0 ]; then set -- link config tools app agents; full=1; fi
if [ "$full" = 1 ]; then ensure_aerospace; fi
for step in "$@"; do
  case "$step" in
    link | config | tools | app | agents) "step_$step" ;;
    -h | --help) sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "install.sh: unknown step '$step' (expected link, config, tools, app or agents)" >&2; exit 2 ;;
  esac
done

# The first time, the setup window takes it from here.
if [ "$full" = 1 ] && [ ! -e "$kit_dir/.setup-done" ]; then
  if open "$url_scheme://setup" >/dev/null 2>&1; then
    say "opened the setup window"
  else
    say "open $app_name to finish setting up"
  fi
fi
