#!/bin/bash
# Sets up AeroSpace Extras on a Mac from nothing, with one line in Terminal:
#
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/Valagit12/AeroSpace/extras/extras/bootstrap.sh)"
#
# It installs what is missing (the Xcode Command Line Tools, then Homebrew if
# AeroSpace is not installed yet), clones this repo to ~/AeroSpace or updates
# that clone, and runs extras/install.sh, which installs AeroSpace if needed and
# opens the setup window. Safe to run again: it skips whatever is already there.
#
# (bash -c "$(curl ...)" rather than curl | bash, so the password and Install
# prompts along the way can still read from the keyboard.)
#
#   AEROSPACE_EXTRAS_REPO      where the clone goes (default ~/AeroSpace)
#   AEROSPACE_EXTRAS_REPO_URL  what to clone (default this repo on GitHub)
#   Arguments are passed on to install.sh, e.g. `bootstrap.sh config tools`.
set -euo pipefail

repo_url="${AEROSPACE_EXTRAS_REPO_URL:-https://github.com/Valagit12/AeroSpace.git}"
branch="extras"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

say() { printf '==> %s\n' "$*"; }
fail() { printf 'bootstrap.sh: %s\n' "$*" >&2; exit 1; }

aerospace_installed() { [ -d /Applications/AeroSpace.app ] || [ -d "$HOME/Applications/AeroSpace.app" ]; }
# git and swiftc both come with the Command Line Tools; /usr/bin/git is only a
# stand-in that offers to install them until they are there.
has_tools() { xcode-select -p >/dev/null 2>&1 && /usr/bin/git --version >/dev/null 2>&1; }

version="$(sw_vers -productVersion)"
[ "${version%%.*}" -ge 13 ] || fail "AeroSpace Extras needs macOS 13 or later; this Mac has $version."

if ! has_tools; then
  say "Installing the Xcode Command Line Tools, which build the extras. Click Install in the window that opens."
  xcode-select --install >/dev/null 2>&1 || true
  until has_tools; do sleep 5; done
  say "The Command Line Tools are installed."
fi

if ! aerospace_installed && ! command -v brew >/dev/null 2>&1; then
  say "Installing Homebrew, which installs AeroSpace. It asks for your Mac's password."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  for brew in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [ -x "$brew" ]; then eval "$("$brew" shellenv)"; break; fi
  done
  command -v brew >/dev/null 2>&1 || fail "Homebrew did not install. See https://brew.sh, then run this again."
fi

# Run from inside a clone (bash extras/bootstrap.sh), install that clone as it
# is; otherwise clone, or update the clone an earlier run made.
script="${BASH_SOURCE[0]:-}"
if [ -n "$script" ] && [ -f "$(dirname "$script")/install.sh" ]; then
  repo="$(cd "$(dirname "$script")/.." && pwd)"
else
  repo="${AEROSPACE_EXTRAS_REPO:-$HOME/AeroSpace}"
  if [ -d "$repo/.git" ]; then
    say "Updating $repo"
    git -C "$repo" pull -q --ff-only origin "$branch" || say "Could not update $repo; installing it as it is."
  elif [ -e "$repo" ]; then
    fail "$repo is in the way and is not a clone. Move it, or set AEROSPACE_EXTRAS_REPO to another folder."
  else
    say "Downloading the extras into $repo"
    git clone -q -b "$branch" "$repo_url" "$repo"
  fi
fi

exec "$repo/extras/install.sh" "$@"
