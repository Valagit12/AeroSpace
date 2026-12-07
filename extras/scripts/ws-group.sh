#!/bin/bash
# Show the whole set of workspaces that holds workspace N, one per monitor, and
# end focused on N. A set is as wide as the number of monitors plugged in:
#   three monitors: `ws-group.sh 5` shows 4, 5 and 6 and focuses 5
#   two monitors:   `ws-group.sh 5` shows 5 and 6 and focuses 5
#
# AeroSpace has no notion of a set, so this is one ordinary switch per monitor.
# N goes last so focus (and the mouse, via on-focused-monitor-changed) ends on
# its monitor, and so N is the one showing if two of the set share a screen.
set -u
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

ws="${1:?usage: ws-group.sh WORKSPACE}"
case "$ws" in
  '' | *[!0-9]* | 0) echo "ws-group.sh: not a workspace number: $ws" >&2; exit 2 ;;
esac

size=$(aerospace list-monitors --count 2>/dev/null)
case "$size" in
  '' | *[!0-9]* | 0) size=1 ;;
esac

base=$(( (ws - 1) / size * size ))
for (( n = 1; n <= size; n++ )); do
  other=$(( base + n ))
  [ "$other" -ne "$ws" ] && aerospace workspace "$other" >/dev/null 2>&1
done
aerospace workspace "$ws"
