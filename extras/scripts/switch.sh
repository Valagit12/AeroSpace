#!/bin/bash
# Switches AeroSpace between the extras and its own config (~/.aerospace.toml or
# ~/.config/aerospace/aerospace.toml), now and for the next login. Only one
# AeroSpace runs at a time, so switching restarts it; windows stay open.
#
#   switch.sh on       run AeroSpace with the extras' config and background tools
#   switch.sh off      go back to AeroSpace's own config
#   switch.sh status   say which one is running
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

kit_dir="${AEROSPACE_EXTRAS_DIR:-$HOME/.config/aerospace-extras}"
config="$kit_dir/aerospace.toml"
agents_dir="$HOME/Library/LaunchAgents"
domain="gui/$(id -u)"
aerospace_id="bobko.aerospace"
# The first starts AeroSpace with the extras' config; the others run beside it.
labels=(local.aerospace-extras.start local.aerospace-extras.monitor-watch local.aerospace-extras.ffm-guard)

say() { printf '==> %s\n' "$*"; }
fail() { printf 'switch.sh: %s\n' "$*" >&2; exit 1; }

running_config() { aerospace config --config-path 2>/dev/null || true; }

# The extras are on while their background tools are loaded.
extras_on() { launchctl print "$domain/local.aerospace-extras.monitor-watch" >/dev/null 2>&1; }

quit_aerospace() {
  pgrep -xq AeroSpace || return 0
  osascript -e "quit app id \"$aerospace_id\"" >/dev/null 2>&1 || true
  for _ in {1..50}; do pgrep -xq AeroSpace || return 0; sleep 0.1; done
  pkill -x AeroSpace || true
  for _ in {1..30}; do pgrep -xq AeroSpace || return 0; sleep 0.1; done
  fail "AeroSpace did not quit"
}

wait_for_aerospace() {
  for _ in {1..150}; do [ -n "$(running_config)" ] && return 0; sleep 0.1; done
  fail "AeroSpace did not start"
}

switch_on() {
  local label
  for label in "${labels[@]}"; do
    [ -f "$agents_dir/$label.plist" ] || fail "the extras are not installed; run install.sh first"
  done
  [ -f "$config" ] || fail "$config is missing; run install.sh config"
  quit_aerospace
  for label in "${labels[@]}"; do
    launchctl enable "$domain/$label"
    launchctl bootout "$domain/$label" 2>/dev/null || true
    launchctl bootstrap "$domain" "$agents_dir/$label.plist"
  done
  wait_for_aerospace
  say "AeroSpace is running the extras, and will at login. Undo with: $0 off"
}

switch_off() {
  local label
  for label in "${labels[@]}"; do
    launchctl bootout "$domain/$label" 2>/dev/null || true
    launchctl disable "$domain/$label"
  done
  quit_aerospace
  open -b "$aerospace_id"
  wait_for_aerospace
  say "AeroSpace is running its own config again ($(running_config)), and will at login."
}

status() {
  local running
  running="$(running_config)"
  if [ -z "$running" ]; then
    echo "AeroSpace is not running."
  elif [ "$running" -ef "$config" ]; then
    echo "AeroSpace is running the extras ($config)."
  else
    echo "AeroSpace is running its own config ($running)."
  fi
  if extras_on; then echo "At login: the extras."; else echo "At login: AeroSpace's own config."; fi
}

case "${1:-status}" in
  on) switch_on ;;
  off) switch_off ;;
  status) status ;;
  *) echo "usage: switch.sh on|off|status" >&2; exit 2 ;;
esac
