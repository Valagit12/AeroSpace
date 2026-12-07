#!/bin/bash
# Installs the extras on this Mac. Safe to run again, e.g. after a git pull.
#
#   ./install.sh            every step below, in order
#   ./install.sh STEP...    only the steps named
#
# Steps:
#   link    link workflow.py and ws-group.sh into ~/.config/aerospace
#   config  render ~/.config/aerospace/aerospace.toml from config/aerospace.toml
#           and this machine's ~/.config/aerospace/settings.json
#   tools   build ffm-guard, monitor-watch and shortcuts into ~/.config/aerospace/bin
#   app     build ~/Applications/Workspace.app, which saves and opens workspace profiles
#   agents  run ffm-guard and monitor-watch in the background, starting at login
#
# A file in the way that this script did not make is moved to
# ~/.config/aerospace/backup/<date-time>/ rather than overwritten.
set -euo pipefail

extras_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
config_dir="$HOME/.config/aerospace"
bin_dir="$config_dir/bin"
app_dir="$HOME/Applications/Workspace.app"
agents_dir="$HOME/Library/LaunchAgents"
app_bundle_id="local.aerospace.workflow.workspace"
# Oldest macOS everything is built for.
min_macos="13.0"
backup_dir="$config_dir/backup/$(date +%Y%m%d-%H%M%S)"
rendered_marker='# Rendered by `workflow.py monitor-layout`'

say() { printf '==> %s\n' "$*"; }

back_up() {
  mkdir -p "$backup_dir"
  mv "$1" "$backup_dir/"
  say "moved the old $(basename "$1") to $backup_dir"
}

step_link() {
  mkdir -p "$config_dir"
  local name path
  for name in workflow.py ws-group.sh; do
    path="$config_dir/$name"
    # A link is from an earlier install (maybe of a copy elsewhere); a file is not ours.
    if [ -e "$path" ] && [ ! -L "$path" ]; then back_up "$path"; fi
    ln -sfn "$extras_dir/scripts/$name" "$path"
  done
  say "linked workflow.py and ws-group.sh into $config_dir"
}

is_rendered() {
  [ -f "$1" ] && [ ! -L "$1" ] && head -n 1 "$1" | grep -qF "$rendered_marker"
}

step_config() {
  local live="$config_dir/aerospace.toml"
  if [ ! -e "$config_dir/workflow.py" ]; then step_link; fi
  if { [ -e "$live" ] || [ -L "$live" ]; } && ! is_rendered "$live"; then back_up "$live"; fi
  if [ -e "$HOME/.aerospace.toml" ]; then
    say "warning: ~/.aerospace.toml also exists. AeroSpace will not start with two configs; move that one away."
  fi
  # Rendering asks AeroSpace which monitors are plugged in. Without it running,
  # put the template in place as-is: AeroSpace renders the real config itself
  # when it starts (after-startup-command).
  if /usr/bin/env aerospace list-monitors >/dev/null 2>&1; then
    "$config_dir/workflow.py" monitor-layout --no-show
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

# build SOURCE OUTPUT. Builds next to OUTPUT and then moves it into place, so a
# copy that is running keeps its own file instead of crashing mid-rebuild.
build() {
  /usr/bin/xcrun swiftc -O \
    -sdk "$(sdk_path)" \
    -target "$(uname -m)-apple-macosx$min_macos" \
    "$extras_dir/swift/$1" \
    -o "$2.new"
  mv -f "$2.new" "$2"
}

step_tools() {
  require_swift
  mkdir -p "$bin_dir"
  build FfmGuard.swift "$bin_dir/ffm-guard"
  build MonitorWatch.swift "$bin_dir/monitor-watch"
  build Shortcuts.swift "$bin_dir/shortcuts"
  say "built ffm-guard, monitor-watch and shortcuts into $bin_dir"
}

step_app() {
  require_swift
  local contents="$app_dir/Contents"
  mkdir -p "$contents/MacOS"
  # Earlier versions of this app shipped a shell script here. Anything left over
  # is unsigned, and one unsigned file in the bundle fails the whole signature.
  rm -rf "${contents:?}/MacOS/"*
  build WorkspaceApp.swift "$contents/MacOS/Workspace"

  cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Workspace</string>
  <key>CFBundleDisplayName</key><string>Workspace</string>
  <key>CFBundleIdentifier</key><string>$app_bundle_id</string>
  <key>CFBundleExecutable</key><string>Workspace</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>$min_macos</string>
  <key>NSHighResolutionCapable</key><true/>
  <!-- Saving a workspace asks Ghostty for each window's directory and each
       browser for its front tab; without this key macOS denies the Apple
       Event outright instead of offering the permission prompt. -->
  <key>NSAppleEventsUsageDescription</key>
  <string>Workspace reads open terminal directories and browser tabs so it can reopen them later.</string>
  <!-- Profile launchers restore through this scheme instead of running
       workflow.py themselves, so every Apple Event is sent by this one app and
       each target app only has to be approved once. Unlike a command-line
       argument, a URL also reaches a copy of the app that is already open. -->
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>$app_bundle_id</string>
      <key>CFBundleURLSchemes</key>
      <array><string>aeroworkspace</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

  # Sign after the plist is written so the signature seals it; without an
  # identifier the ad-hoc signature is not bound to the bundle id and macOS keeps
  # treating rebuilt copies as a different app for permissions.
  /usr/bin/codesign --force --sign - --identifier "$app_bundle_id" "$app_dir"
  # Registers the app, and with it the aeroworkspace: scheme the launchers use.
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
    -f "$app_dir" >/dev/null 2>&1 || true
  /usr/bin/mdimport "$app_dir" >/dev/null 2>&1 || true
  say "built $app_dir"
}

# agent LABEL BINARY: (re)starts BINARY now and at every login.
agent() {
  local label="$1" binary="$2" plist="$agents_dir/$1.plist"
  if [ ! -x "$binary" ]; then
    echo "install.sh: $binary is missing; run ./install.sh tools first" >&2
    exit 1
  fi
  mkdir -p "$agents_dir"
  cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key>
  <array>
    <string>$binary</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Background</string>
</dict>
</plist>
PLIST
  /bin/launchctl bootout "gui/$UID/$label" 2>/dev/null || true
  /bin/launchctl bootstrap "gui/$UID" "$plist"
  /bin/launchctl kickstart -k "gui/$UID/$label"
}

step_agents() {
  agent local.aerospace.ffm-guard "$bin_dir/ffm-guard"
  agent local.aerospace.monitor-watch "$bin_dir/monitor-watch"
  say "ffm-guard and monitor-watch are running and start at login; their logs are in $config_dir"
}

if [ $# -eq 0 ]; then set -- link config tools app agents; fi
for step in "$@"; do
  case "$step" in
    link | config | tools | app | agents) "step_$step" ;;
    -h | --help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "install.sh: unknown step '$step' (expected link, config, tools, app or agents)" >&2; exit 2 ;;
  esac
done
