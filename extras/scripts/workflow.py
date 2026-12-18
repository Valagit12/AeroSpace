#!/usr/bin/env python3
"""Named AeroSpace project/workflow layouts, and this machine's AeroSpace config.

Profiles are JSON files in ~/.config/aerospace-extras/workflows. The script
captures window identity and monitor names from AeroSpace, then restores the
saved setup on demand without running a persistent enforcer.

`monitor-layout` renders ~/.config/aerospace-extras/aerospace.toml from the
shared template in extras/config and this machine's settings.json, pointing each
workspace at a monitor of this machine. `settings` reads and writes
settings.json for the app's Settings window.
"""

from __future__ import annotations

import argparse
import contextlib
import copy
import fcntl
import functools
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import time
import traceback
from collections.abc import Iterable
from datetime import datetime, timezone
from pathlib import Path
from typing import Any
from urllib.parse import quote


# Everything the extras keep on this machine. A folder of their own, apart from
# AeroSpace's usual ~/.config/aerospace, so the extras can be installed next to
# an existing setup and switched to and from (see switch.sh).
# AEROSPACE_EXTRAS_DIR points every tool somewhere else, for testing.
CONFIG_DIR = Path(os.environ.get("AEROSPACE_EXTRAS_DIR") or Path.home() / ".config" / "aerospace-extras")
PROFILES_DIR = CONFIG_DIR / "workflows"
# The repo's extras/ folder; this file lives in extras/scripts.
EXTRAS_DIR = Path(__file__).resolve().parent.parent
# install.sh links this script into CONFIG_DIR. Launchers call it through that
# link, so they keep working if the repo is moved and installed again.
INSTALLED_SCRIPT_PATH = CONFIG_DIR / "workflow.py"
SCRIPT_PATH = INSTALLED_SCRIPT_PATH if INSTALLED_SCRIPT_PATH.exists() else Path(__file__).resolve()
LOG_PATH = CONFIG_DIR / "workflow.log"
RESTORE_LOCK_PATH = CONFIG_DIR / ".restore.lock"
# Which workspaces each profile was last put on, so reopening it finds its own set.
OPEN_SETS_PATH = CONFIG_DIR / "open-groups.json"
SCHEMA_VERSION = 1
LAUNCHER_PREFIX = "Workspace"
# The app (swift/app) that manages profiles and settings. Its names differ from
# any older Workspace.app so the two can be installed side by side.
APP_NAME = "AeroSpace Extras"
WORKSPACE_APP_BUNDLE_ID = "local.aerospace-extras.app"
# Profile launchers ask the app to restore instead of restoring themselves. See
# the comment on the executable they get written with.
WORKSPACE_APP_SCHEME = "aerospace-extras"
# The app and the profile launchers. Spotlight finds apps in subfolders too.
LAUNCHER_DIR = Path.home() / "Applications" / APP_NAME
APP_PATH = LAUNCHER_DIR / f"{APP_NAME}.app"
# Workspaces come in sets, one workspace per monitor that is plugged in, so a set
# is as wide as the number of monitors. The monitors take turns in this machine's
# monitor order (see monitor_order), skipping any that are not connected:
#   three monitors:  A gets 1, 4, 7 ...  B gets 2, 5, 8 ...  C gets 3, 6, 9 ...
#   two monitors:    A gets 1, 3, 5 ...  B gets 2, 4, 6 ...
# `workflow.py monitor-layout` writes this into aerospace.toml, and
# bin/monitor-watch (MonitorWatch.swift) runs it whenever a monitor comes or goes.
# A profile opens in the first set that is free.
MAX_WORKSPACE = 27
VALID_WORKSPACES = {str(number) for number in range(1, MAX_WORKSPACE + 1)}
# This machine's settings, kept out of the repo: its monitor order and any
# aerospace.toml options it changes. See extras/config/settings.example.json.
SETTINGS_PATH = CONFIG_DIR / "settings.json"
AEROSPACE_CONFIG_PATH = CONFIG_DIR / "aerospace.toml"
# The shared config that AEROSPACE_CONFIG_PATH is rendered from.
CONFIG_TEMPLATE_PATH = EXTRAS_DIR / "config" / "aerospace.toml"
# First lines of a rendered config. install.sh looks for the first line to tell a
# rendered config from a hand-written one it should back up before replacing.
RENDERED_HEADER = (
    "# Rendered by `workflow.py monitor-layout` from {template}\n"
    "# Edit that file, or settings.json for this machine only: this one is rewritten\n"
    "# whenever either of them changes or a monitor comes or goes.\n"
    "\n"
)
ASSIGNMENT_HEADER = "[workspace-to-monitor-force-assignment]"
TOOL_BUNDLE_IDS = {WORKSPACE_APP_BUNDLE_ID, "NULL-APP-BUNDLE-ID"}
TOOL_APP_NAMES = {"osascript", APP_NAME}
DEFAULT_PATH = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/local/sbin:/usr/bin:/bin:/usr/sbin:/sbin"
os.environ["PATH"] = f"{DEFAULT_PATH}:{os.environ.get('PATH', '')}"

def resolve_aerospace_bin() -> str:
    requested = os.environ.get("AEROSPACE_BIN")
    if requested:
        return requested
    found = shutil.which("aerospace")
    if found:
        return found
    for candidate in ("/opt/homebrew/bin/aerospace", "/usr/local/bin/aerospace"):
        if Path(candidate).exists():
            return candidate
    return "aerospace"


AEROSPACE = resolve_aerospace_bin()
VSCODE_BUNDLE_ID = "com.microsoft.VSCode"
BRAVE_BUNDLE_ID = "com.brave.Browser"
GHOSTTY_BUNDLE_ID = "com.mitchellh.ghostty"
TERMINAL_BUNDLE_IDS = {
    GHOSTTY_BUNDLE_ID,
    "com.apple.Terminal",
    "com.googlecode.iterm2",
}
# Terminals we know how to reopen in a given directory, by the marker that
# identifies their process in `ps`.
TERMINAL_APP_MARKERS = {GHOSTTY_BUNDLE_ID: "Ghostty.app"}
SHELL_NAMES = {"zsh", "bash", "fish", "sh", "nu", "dash", "ksh", "tcsh"}
# Browsers we know how to read a page out of and hand one back to.
BROWSER_APP_NAMES = {
    "com.apple.Safari": "Safari",
    BRAVE_BUNDLE_ID: "Brave Browser",
    "com.google.Chrome": "Google Chrome",
    "com.microsoft.edge": "Microsoft Edge",
    "com.vivaldi.Vivaldi": "Vivaldi",
}
# Safari names the front tab differently from every Chromium build, and it is
# the one browser that will not take a URL on the command line.
WEBKIT_BUNDLE_IDS = {"com.apple.Safari"}
# Field separator for AppleScript records. Not `tab`: `tab` is a class in the
# Ghostty and browser dictionaries, so inside a tell block the constant of that
# name resolves to the class and lands in the text as the word "tab".
AS_SEP = "\x1f"
# Second separator, for the list of tab URLs packed inside one window's record.
AS_TAB_SEP = "\x1e"
# The page a browser puts up on its own when it has nothing to show. A window
# holding one of these and nothing else is scratch the app opened at startup,
# not a window anyone asked for.
BLANK_URL_PREFIXES = (
    "about:blank",
    "chrome://newtab",
    "chrome://new-tab-page",
    "brave://newtab",
    "edge://newtab",
    "favorites://",
    "topsites://",
)
# How long to wait on an AppleScript before deciding a permission dialog is
# sitting in front of it and moving on.
AUTOMATION_TIMEOUT = 20.0

WINDOW_FORMAT = (
    "%{window-id}%{tab}%{app-bundle-id}%{tab}%{app-name}%{tab}"
    "%{window-title}%{tab}%{workspace}%{tab}%{monitor-name}%{tab}"
    "%{workspace-root-container-layout}%{tab}%{window-parent-container-layout}%{tab}"
    "%{window-is-fullscreen}"
)
WORKSPACE_FORMAT = (
    "%{workspace}%{tab}%{monitor-name}%{tab}%{workspace-root-container-layout}%{tab}"
    "%{workspace-is-visible}%{tab}%{workspace-is-focused}"
)
MONITOR_FORMAT = "%{monitor-id}%{tab}%{monitor-name}%{tab}%{monitor-is-main}"


class WorkflowError(RuntimeError):
    pass


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def fail(message: str) -> None:
    raise WorkflowError(message)


def log_message(message: str) -> None:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    with LOG_PATH.open("a") as log:
        log.write(f"[{now_iso()}] {message}\n")


def log_exception(exc: BaseException) -> None:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    with LOG_PATH.open("a") as log:
        log.write(f"[{now_iso()}] Unhandled exception: {exc}\n")
        traceback.print_exc(file=log)


@contextlib.contextmanager
def only_one_restore(name: str):
    """Hold the restore lock, or refuse to start a second restore.

    A launcher is an app icon, and a restore that is waiting on a permission
    dialog looks exactly like a launcher that did not register the click -- so
    it gets clicked again, and again. Each of those runs used to reopen the same
    windows on top of the ones already coming, which is how one profile with one
    terminal in it ends up with four.
    """
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    handle = RESTORE_LOCK_PATH.open("w")
    try:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        handle.close()
        log_message(f"Restore {name}: another restore is already running; this one was dropped")
        fail(f"Another restore is already running. If it looks stuck, check {LOG_PATH}.")
    try:
        yield
    finally:
        fcntl.flock(handle, fcntl.LOCK_UN)
        handle.close()


def run(
    argv: list[str], *, check: bool = True, timeout: float | None = None
) -> subprocess.CompletedProcess[str]:
    try:
        proc = subprocess.run(
            argv, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout
        )
    except subprocess.TimeoutExpired:
        # The only thing that stalls these commands this long is a permission
        # prompt nobody is answering, so treat the wait as the failure it is
        # rather than leaving a restore wedged behind a dialog.
        proc = subprocess.CompletedProcess(argv, 124, "", f"timed out after {timeout:g}s")
    if check and proc.returncode != 0:
        detail = proc.stderr.strip() or proc.stdout.strip() or "unknown error"
        if argv[0] == AEROSPACE and "Can't connect to AeroSpace server" in detail:
            fail("AeroSpace isn't running. Start it, or switch to the extras, then try again.")
        fail(f"Command failed: {' '.join(argv)}\n{detail}")
    return proc


def aerospace(*args: str, check: bool = True) -> str:
    return run([AEROSPACE, *args], check=check).stdout


def aerospace_json(*args: str) -> list[dict[str, Any]]:
    out = aerospace(*args)
    return json.loads(out or "[]")


def list_monitors() -> list[dict[str, Any]]:
    return aerospace_json("list-monitors", "--json", "--format", MONITOR_FORMAT)


def list_workspaces() -> list[dict[str, Any]]:
    return aerospace_json("list-workspaces", "--all", "--json", "--format", WORKSPACE_FORMAT)


def list_windows() -> list[dict[str, Any]]:
    return aerospace_json("list-windows", "--all", "--json", "--format", WINDOW_FORMAT)


def clean_name(name: str) -> str:
    name = name.strip()
    if not name or name in {".", ".."} or "/" in name or "\0" in name:
        fail("Profile names must be non-empty file-safe names")
    return name


def profile_path(name: str) -> Path:
    return PROFILES_DIR / f"{clean_name(name)}.json"


def load_profile(name: str) -> dict[str, Any]:
    path = profile_path(name)
    if not path.exists():
        fail(f"Profile not found: {name}")
    return json.loads(path.read_text())


def write_profile(profile: dict[str, Any]) -> Path:
    PROFILES_DIR.mkdir(parents=True, exist_ok=True)
    path = profile_path(profile["name"])
    path.write_text(json.dumps(profile, indent=2, sort_keys=True) + "\n")
    return path


def shell_quote(value: str) -> str:
    return "'" + value.replace("'", "'\\''") + "'"


def xml_escape(value: str) -> str:
    return (
        value.replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace('"', "&quot;")
        .replace("'", "&apos;")
    )


def bundle_component(value: str) -> str:
    value = re.sub(r"[^A-Za-z0-9.-]+", "-", value).strip(".-").lower()
    return value or "workflow"


def default_launcher_name(profile_name: str) -> str:
    return f"{LAUNCHER_PREFIX} {clean_name(profile_name)}"


def launcher_app_path(profile_name: str, output_dir: Path | None = None, app_name: str | None = None) -> Path:
    output_dir = output_dir or LAUNCHER_DIR
    app_name = app_name or default_launcher_name(profile_name)
    return output_dir.expanduser() / f"{app_name}.app"


def create_launcher(
    profile: dict[str, Any],
    output_dir: Path | None = None,
    app_name: str | None = None,
) -> Path:
    profile_name = clean_name(str(profile["name"]))
    display_name = app_name or default_launcher_name(profile_name)
    app_dir = launcher_app_path(profile_name, output_dir, display_name)
    macos_dir = app_dir / "Contents" / "MacOS"
    macos_dir.mkdir(parents=True, exist_ok=True)

    executable = macos_dir / "launcher"
    # This hands the restore to the app (APP_PATH) rather than running it here.
    #
    # A bundle whose executable is a shell script has no code identity of its
    # own, so macOS attributes the Apple Events that reopen terminals and tabs
    # to /bin/sh: the permission dialog asks to let "sh" control Ghostty, the
    # answer is recorded against a binary every script on the machine shares,
    # and the next profile's launcher asks all over again. The app is a
    # signed app that already needs those same permissions to save a profile,
    # so routing through it means one identity, one prompt per target app, and a
    # dialog that names something the person recognises.
    #
    # A URL rather than `open --args` because arguments are dropped when the app
    # is already running, and this app is the one you would have open while
    # clicking launchers. `open` returns before the restore finishes, so the
    # fallback below only fires when the scheme is unregistered -- that is,
    # when the app is missing and there is nothing to route through.
    restore_url = f"{WORKSPACE_APP_SCHEME}://restore/{quote(profile_name, safe='')}"
    executable.write_text(
        "#!/bin/sh\n"
        f"/usr/bin/open {shell_quote(restore_url)} && exit 0\n"
        f"exec /usr/bin/env python3 {shell_quote(str(SCRIPT_PATH))} restore {shell_quote(profile_name)}\n"
    )
    executable.chmod(0o755)

    bundle_id = f"local.aerospace-extras.launcher.{bundle_component(display_name)}"
    plist = app_dir / "Contents" / "Info.plist"
    plist.write_text(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" "
        "\"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
        "<plist version=\"1.0\">\n"
        "<dict>\n"
        f"  <key>CFBundleName</key><string>{xml_escape(display_name)}</string>\n"
        f"  <key>CFBundleDisplayName</key><string>{xml_escape(display_name)}</string>\n"
        f"  <key>CFBundleIdentifier</key><string>{xml_escape(bundle_id)}</string>\n"
        "  <key>CFBundleExecutable</key><string>launcher</string>\n"
        "  <key>CFBundlePackageType</key><string>APPL</string>\n"
        "  <key>LSUIElement</key><true/>\n"
        # Restoring reopens terminals and browser tabs through their own apps.
        # Without this key macOS denies the Apple Event instead of prompting.
        "  <key>NSAppleEventsUsageDescription</key>\n"
        "  <string>Reopens saved terminal directories and browser tabs.</string>\n"
        "</dict>\n"
        "</plist>\n"
    )
    run(["/usr/bin/mdimport", str(app_dir)], check=False)
    return app_dir


def create_command_launcher(
    display_name: str,
    command_args: list[str],
    output_dir: Path | None = None,
) -> Path:
    output_dir = output_dir or LAUNCHER_DIR
    app_dir = output_dir.expanduser() / f"{display_name}.app"
    if app_dir.exists():
        shutil.rmtree(app_dir)
    macos_dir = app_dir / "Contents" / "MacOS"
    macos_dir.mkdir(parents=True, exist_ok=True)

    executable = macos_dir / "launcher"
    quoted_args = " ".join(shell_quote(arg) for arg in command_args)
    executable.write_text(
        "#!/bin/sh\n"
        f"exec /usr/bin/env python3 {shell_quote(str(SCRIPT_PATH))} {quoted_args}\n"
    )
    executable.chmod(0o755)

    bundle_id = f"local.aerospace-extras.launcher.{bundle_component(display_name)}"
    plist = app_dir / "Contents" / "Info.plist"
    plist.write_text(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" "
        "\"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
        "<plist version=\"1.0\">\n"
        "<dict>\n"
        f"  <key>CFBundleName</key><string>{xml_escape(display_name)}</string>\n"
        f"  <key>CFBundleDisplayName</key><string>{xml_escape(display_name)}</string>\n"
        f"  <key>CFBundleIdentifier</key><string>{xml_escape(bundle_id)}</string>\n"
        "  <key>CFBundleExecutable</key><string>launcher</string>\n"
        "  <key>CFBundlePackageType</key><string>APPL</string>\n"
        "  <key>LSUIElement</key><true/>\n"
        # Restoring reopens terminals and browser tabs through their own apps.
        # Without this key macOS denies the Apple Event instead of prompting.
        "  <key>NSAppleEventsUsageDescription</key>\n"
        "  <string>Reopens saved terminal directories and browser tabs.</string>\n"
        "</dict>\n"
        "</plist>\n"
    )
    run(["/usr/bin/mdimport", str(app_dir)], check=False)
    return app_dir


def create_management_launchers() -> list[Path]:
    run([str(EXTRAS_DIR / "install.sh"), "app"], check=True)
    return [APP_PATH]


def remove_launcher(profile_name: str, output_dir: Path | None = None) -> Path | None:
    app_dir = launcher_app_path(profile_name, output_dir)
    if app_dir.exists():
        shutil.rmtree(app_dir)
        return app_dir
    return None


def validate_workspace_names(workspaces: set[str], context: str) -> None:
    invalid = sorted(workspaces - VALID_WORKSPACES, key=lambda value: (not value.isdigit(), value))
    if invalid:
        fail(
            f"{context} uses unsupported workspace(s): {', '.join(invalid)}. "
            f"Only workspaces 1 through {len(VALID_WORKSPACES)} are allowed."
        )


def profile_workspace_names(profile: dict[str, Any]) -> set[str]:
    names = {str(group.get("name") or "") for group in profile.get("workspaces", [])}
    for entry in profile.get("launch", []):
        workspace = str(entry.get("workspace") or "")
        if workspace:
            names.add(workspace)
    return names


@functools.lru_cache(maxsize=None)
def load_settings() -> dict[str, Any]:
    """settings.json, or nothing if this machine has none."""
    try:
        settings = json.loads(SETTINGS_PATH.read_text())
    except FileNotFoundError:
        return {}
    except (OSError, json.JSONDecodeError) as exc:
        fail(f"Could not read {SETTINGS_PATH}: {exc}")
    validate_settings(settings)
    return settings


def validate_settings(settings: Any) -> None:
    if not isinstance(settings, dict):
        fail(f"{SETTINGS_PATH} must hold a JSON object")
    order = settings.get("monitor_order", [])
    if not isinstance(order, list) or not all(isinstance(name, str) and name for name in order):
        fail(f'{SETTINGS_PATH}: "monitor_order" must be a list of monitor names')
    overrides = settings.get("aerospace", {})
    if not isinstance(overrides, dict):
        fail(f'{SETTINGS_PATH}: "aerospace" must be an object of "dotted.key": value')
    for key in overrides:
        if not all(part.strip() for part in key.split(".")):
            fail(f'{SETTINGS_PATH}: "{key}" is not an aerospace.toml key')


def monitor_order() -> tuple[str, ...]:
    """This machine's monitors, named as `aerospace list-monitors` prints them, in
    the order they take workspaces. Empty when unset, which leaves every monitor
    in AeroSpace's id order."""
    return tuple(load_settings().get("monitor_order", []))


def aerospace_overrides() -> dict[str, Any]:
    """The aerospace.toml options this machine sets differently from the shared
    template, by dotted key: {"gaps.outer.top": 8}. A null value removes the key."""
    return load_settings().get("aerospace", {})


def ordered_monitor_names(monitors: list[dict[str, Any]]) -> tuple[str, ...]:
    """Connected monitors in slot order: those in monitor_order() first, in that
    order, then any other monitor by AeroSpace's id. Slot 0 holds workspace 1."""
    by_id = sorted(monitors, key=lambda m: int(m.get("monitor-id", 0)))
    names = [str(monitor.get("monitor-name") or "") for monitor in by_id]
    known = [name for name in monitor_order() if name in names]
    return tuple(known + [name for name in names if name not in known])


@functools.lru_cache(maxsize=None)
def slot_monitors() -> tuple[str, ...]:
    return ordered_monitor_names(list_monitors())


def set_size() -> int:
    return max(1, len(slot_monitors()))


def max_sets() -> int:
    return MAX_WORKSPACE // set_size()


def set_of(workspace: str) -> int:
    """Which set a workspace is in, counting from 0. Three monitors: 1-3 -> 0,
    4-6 -> 1. Two monitors: 1-2 -> 0, 3-4 -> 1."""
    return (int(workspace) - 1) // set_size()


def column_of(workspace: str) -> int:
    """Which monitor slot a workspace is in. Three monitors: 1/4/7 -> 0,
    2/5/8 -> 1, 3/6/9 -> 2. Two monitors: 1/3/5 -> 0, 2/4/6 -> 1."""
    return (int(workspace) - 1) % set_size()


def set_workspaces(set_index: int) -> list[str]:
    return [str(set_index * set_size() + column + 1) for column in range(set_size())]


def slot_for_monitor(name: str) -> tuple[int, bool]:
    """The slot a workspace saved on monitor `name` goes in now, and whether
    that monitor is missing. A missing monitor's workspaces go to its nearest
    connected neighbour in monitor_order(), the next one first -- with monitors
    A, B, C, B's go to C, or to A if C is unplugged too -- and an unknown
    monitor's to the first slot."""
    slots = slot_monitors()
    if name in slots:
        return slots.index(name), False
    order = monitor_order()
    if name in order:
        here = order.index(name)
        for distance in range(1, len(order)):
            for neighbour in (here + distance, here - distance):
                if 0 <= neighbour < len(order) and order[neighbour] in slots:
                    return slots.index(order[neighbour]), True
    return 0, True


def saved_slot(profile: dict[str, Any], workspace: str) -> tuple[int, bool]:
    """Slot for one of the profile's workspaces, from the monitor it was saved
    on. The saved number alone says nothing once the monitor count differs:
    workspace 3 is monitor C's with three monitors and monitor A's with two."""
    for group in profile.get("workspaces", []):
        if str(group.get("name")) == workspace and group.get("preferred_monitor_name"):
            return slot_for_monitor(str(group["preferred_monitor_name"]))
    return column_of(workspace), False


def profile_set_layout(profile: dict[str, Any]) -> dict[str, tuple[int, int]]:
    """Where each of the profile's workspaces sits relative to the first set it is
    opened in, as (set offset, column).

    The column is the monitor the workspace was saved on -- with monitors A, B, C,
    workspace 5 was B's -- and the set it was saved in is forgotten, so {1, 5}
    becomes one set with the A and B slots filled. Only two workspaces in the
    same column need a second set: two saved on one monitor, or one whose monitor
    is unplugged sharing with its neighbour's. The neighbour's own workspace keeps
    the first set, so a profile saved on 1, 2, 3 across three monitors opens as
    1, 2 and 4 when only A and B are plugged in.
    """
    by_column: dict[int, list[tuple[bool, int, str]]] = {}
    for workspace in profile_workspace_names(profile):
        column, displaced = saved_slot(profile, workspace)
        by_column.setdefault(column, []).append((displaced, int(workspace), workspace))
    return {
        workspace: (offset, column)
        for column, entries in by_column.items()
        for offset, (_displaced, _number, workspace) in enumerate(sorted(entries))
    }


def remap_profile(profile: dict[str, Any], base_set: int) -> dict[str, Any]:
    """A copy of the profile with every workspace moved into the sets starting at
    `base_set`, so the rest of the restore can run on it unchanged."""
    mapping = {
        workspace: str((base_set + offset) * set_size() + column + 1)
        for workspace, (offset, column) in profile_set_layout(profile).items()
    }
    remapped = copy.deepcopy(profile)
    for group in remapped.get("workspaces", []):
        group["name"] = mapping[str(group["name"])]
        for saved in group.get("windows", []):
            saved["workspace"] = group["name"]
    for entry in remapped.get("launch", []):
        workspace = str(entry.get("workspace") or "")
        if workspace in mapping:
            entry["workspace"] = mapping[workspace]
    return remapped


def load_open_sets() -> dict[str, list[str]]:
    try:
        data = json.loads(OPEN_SETS_PATH.read_text())
    except (OSError, json.JSONDecodeError):
        return {}
    if not isinstance(data, dict):
        return {}
    return {str(name): [str(ws) for ws in workspaces] for name, workspaces in data.items()}


def write_open_sets(open_sets: dict[str, list[str]]) -> None:
    OPEN_SETS_PATH.write_text(json.dumps(open_sets, indent=2, sort_keys=True) + "\n")


def record_open_set(name: str, workspaces: Iterable[str]) -> None:
    """Remember where a profile now lives. Whatever another profile had recorded
    on those workspaces is stale -- they were free or this profile's -- so it is
    dropped, which keeps every workspace claimed by at most one profile."""
    taken = sorted(set(workspaces), key=int)
    open_sets = {}
    for other, recorded in load_open_sets().items():
        if other == name:
            continue
        kept = [ws for ws in recorded if ws not in taken]
        if kept:
            open_sets[other] = kept
    open_sets[name] = taken
    write_open_sets(open_sets)


def forget_open_set(name: str, new_name: str | None = None) -> None:
    open_sets = load_open_sets()
    recorded = open_sets.pop(clean_name(name), None)
    if recorded is not None and new_name:
        open_sets[clean_name(new_name)] = recorded
    write_open_sets(open_sets)


def choose_base_set(
    profile: dict[str, Any], windows: list[dict[str, Any]], own: set[str], before_ids: set[int]
) -> int:
    """The first set the profile can open in: its own set again if it is still
    open there, otherwise the lowest run of sets with no window in any of them.

    A set with a window in any one of its workspaces counts as taken.
    Windows on the profile's own recorded workspaces do not count against it,
    and neither do windows that were not there when the restore began: those
    came from starting a browser, and the restore either takes them, closes
    them or moves them aside. Counting them is how a Safari startup window on
    workspace 1 sent a profile to 4 with nothing open on 1-3.

    "Still open there" means a window was on its recorded workspaces before the
    restore. A record with nothing behind it is where the profile last was, not
    where it is, and following it kept a profile on 4-6 after 1-3 came free.
    """
    span = 1 + max((offset for offset, _column in profile_set_layout(profile).values()), default=0)
    present = [
        window
        for window in windows
        if int(window.get("window-id", 0)) in before_ids
        and str(window.get("workspace") or "") in VALID_WORKSPACES
        and not is_tool_window(window)
    ]
    busy = {set_of(str(window["workspace"])) for window in present if str(window["workspace"]) not in own}

    def fits(base: int) -> bool:
        return base + span <= max_sets() and all(base + offset not in busy for offset in range(span))

    recorded = [ws for ws in own if ws in VALID_WORKSPACES]
    still_open = any(str(window["workspace"]) in own for window in present)
    if recorded and still_open and fits(min(set_of(ws) for ws in recorded)):
        return min(set_of(ws) for ws in recorded)
    for base in range(max_sets()):
        if fits(base):
            return base
    fail(
        f"All workspace sets are in use (workspaces 1-{len(VALID_WORKSPACES)}). "
        "Close one, then open this again."
    )
    raise AssertionError("unreachable")


def monitor_roles(monitors: list[dict[str, Any]]) -> dict[str, dict[str, Any]]:
    ordered = sorted(monitors, key=lambda m: int(m.get("monitor-id", 0)))
    main_name = next((m.get("monitor-name") for m in ordered if m.get("monitor-is-main")), None)
    roles: dict[str, dict[str, Any]] = {}
    secondary_index = 0
    for order, monitor in enumerate(ordered):
        name = monitor.get("monitor-name", "")
        if name == main_name or (not main_name and order == 0):
            role = "primary"
            role_order = 0
        else:
            secondary_index += 1
            role = "secondary" if secondary_index == 1 else f"secondary-{secondary_index}"
            role_order = secondary_index
        roles[name] = {"fallback_role": role, "fallback_order": role_order}
    return roles


def osascript(script: str, *, timeout: float | None = AUTOMATION_TIMEOUT) -> str | None:
    """Run an AppleScript and hand back its output, or None when it fails.

    Automation is a permission the launcher app may never have been granted, so
    every caller needs a route that still works when this comes back empty. An
    ungranted permission does not fail fast either -- macOS puts up a dialog and
    the script sits there until it is answered -- so this gives up on its own.
    """
    proc = run(["osascript", "-e", script], check=False, timeout=timeout)
    if proc.returncode != 0:
        return None
    return proc.stdout or ""


def app_is_running(bundle_id: str) -> bool:
    # The one AppleScript query about an app that does not launch it.
    return (osascript(f'application id "{bundle_id}" is running') or "").strip() == "true"


def scripted_windows(bundle_id: str, body: str, fields: int) -> list[list[str]]:
    """Per-window records an app reports about itself, in the app's own order.

    `body` appends one line to `out` per window with its fields joined by `sep`.
    """
    if not app_is_running(bundle_id):
        return []
    script = (
        "set sep to character id 31\n"
        "set tsep to character id 30\n"
        'set out to ""\n'
        f'tell application id "{bundle_id}"\n'
        f"{body}\n"
        "end tell\n"
        "return out"
    )
    out = osascript(script)
    if out is None:
        return []
    records = []
    # Split on the linefeed the script actually wrote, not on `splitlines`:
    # `splitlines` also breaks on the record separator packing a window's tabs
    # into one field, which turned every multi-tab window into scraps.
    for line in out.split("\n"):
        parts = line.split(AS_SEP)
        if len(parts) == fields:
            records.append(parts)
    return records


GHOSTTY_WINDOW_SCRIPT = """\trepeat with w in windows
\t\tset d to ""
\t\ttry
\t\t\tset d to working directory of focused terminal of selected tab of w
\t\tend try
\t\tset out to out & (name of w) & sep & d & linefeed
\tend repeat"""


def terminal_windows(bundle_id: str) -> list[dict[str, Any]]:
    """Title and working directory of each open terminal window.

    Ghostty knows exactly where every one of its surfaces is sitting, so ask it
    rather than inferring the pairing from a process tree.
    """
    if bundle_id != GHOSTTY_BUNDLE_ID:
        return []
    return [
        {"id": 0, "title": title, "cwd": cwd}
        for title, cwd in scripted_windows(bundle_id, GHOSTTY_WINDOW_SCRIPT, 2)
        if cwd
    ]


def browser_windows(bundle_id: str) -> list[dict[str, Any]]:
    """Window id, title, every open tab's URL and the front tab's, per window.

    Every tab, because a window is its tabs. Saving only the tab that happened
    to be in front is what made a two-tab window come back as a one-tab window,
    and then as a second window the next time round when the saved page was not
    the page in front.

    Windows with no URL at all are kept rather than dropped: the blank window a
    browser opens for itself at startup is exactly that window, and a restore
    has to be able to see it to clear it away.
    """
    if bundle_id not in BROWSER_APP_NAMES:
        return []
    tab_ref = "current tab" if bundle_id in WEBKIT_BUNDLE_IDS else "active tab"
    body = (
        "\trepeat with w in windows\n"
        '\t\tset i to "0"\n'
        '\t\tset n to ""\n'
        '\t\tset u to ""\n'
        '\t\tset a to ""\n'
        "\t\ttry\n"
        "\t\t\tset i to (id of w) as text\n"
        "\t\t\tset n to name of w\n"
        "\t\tend try\n"
        "\t\ttry\n"
        f"\t\t\tset a to URL of {tab_ref} of w\n"
        "\t\tend try\n"
        "\t\ttry\n"
        "\t\t\trepeat with t in tabs of w\n"
        "\t\t\t\ttry\n"
        "\t\t\t\t\tset tu to URL of t\n"
        "\t\t\t\t\tif tu is not missing value then set u to u & tu & tsep\n"
        "\t\t\t\tend try\n"
        "\t\t\tend repeat\n"
        "\t\tend try\n"
        "\t\tset out to out & i & sep & n & sep & u & sep & a & linefeed\n"
        "\tend repeat"
    )
    found: list[dict[str, Any]] = []
    for raw_id, title, raw_urls, active in scripted_windows(bundle_id, body, 4):
        urls = [url for url in raw_urls.split(AS_TAB_SEP) if url]
        if not urls and active:
            urls = [active]
        try:
            window_id = int(raw_id)
        except ValueError:
            window_id = 0
        found.append(
            {
                "id": window_id,
                "title": title,
                "url": active or (urls[0] if urls else ""),
                "urls": urls,
            }
        )
    return found


def is_blank_url(url: str) -> bool:
    url = url.strip().lower()
    if not url:
        return True
    # Both spellings of each prefix: Safari says "favorites://" and Chromium
    # says "chrome://newtab/", and one browser's trailing slash is another's
    # missing one.
    return any(
        url.startswith(prefix) or url == prefix.rstrip("/") for prefix in BLANK_URL_PREFIXES
    )


def saved_urls(saved: dict[str, Any]) -> list[str]:
    """Every tab a saved browser window held.

    Profiles written before windows remembered their tabs only have the one
    front-tab `url`, so those keep restoring as the single-tab window they were
    saved as rather than failing to restore at all.
    """
    urls = [str(url) for url in saved.get("urls") or [] if url]
    if urls:
        return urls
    url = str(saved.get("url") or "")
    return [url] if url else []


def shell_cwd(pid: int) -> str:
    proc = run(["lsof", "-a", "-p", str(pid), "-d", "cwd", "-Fn"], check=False)
    for line in reversed((proc.stdout or "").splitlines()):
        if line.startswith("n"):
            return line[1:]
    return ""


def terminal_cwds(bundle_id: str) -> list[str]:
    """Working directories of a terminal's open sessions, oldest session first.

    One entry per terminal surface (window, tab or split), found by walking the
    app's process tree and keeping the shell that owns each tty. Shells without a
    tty are tooling the session spawned -- Claude Code's own helpers, for one --
    and are not sessions of their own. Nothing exposes which surface belongs to
    which window, so callers pair these with windows in creation order.
    """
    marker = TERMINAL_APP_MARKERS.get(bundle_id)
    if not marker:
        return []
    proc = run(["ps", "-axo", "pid=,ppid=,tty=,comm="], check=False)
    if proc.returncode != 0:
        return []
    parents: dict[int, int] = {}
    comms: dict[int, str] = {}
    ttys: dict[int, str] = {}
    for line in (proc.stdout or "").splitlines():
        parts = line.split(None, 3)
        if len(parts) < 4:
            continue
        try:
            pid, ppid = int(parts[0]), int(parts[1])
        except ValueError:
            continue
        parents[pid] = ppid
        ttys[pid] = parts[2]
        comms[pid] = parts[3]

    children: dict[int, list[int]] = {}
    for pid, ppid in parents.items():
        children.setdefault(ppid, []).append(pid)

    session_by_tty: dict[str, int] = {}
    queue = [pid for pid, comm in comms.items() if marker in comm]
    seen: set[int] = set()
    while queue:
        pid = queue.pop(0)
        if pid in seen:
            continue
        seen.add(pid)
        queue.extend(children.get(pid, []))
        tty = ttys.get(pid, "??")
        if tty == "??" or Path(comms.get(pid, "")).name.lstrip("-") not in SHELL_NAMES:
            continue
        # The lowest pid on a tty is that surface's login shell; subshells follow it.
        if pid < session_by_tty.get(tty, pid + 1):
            session_by_tty[tty] = pid

    cwds: list[str] = []
    for _tty, pid in sorted(session_by_tty.items(), key=lambda item: item[1]):
        cwd = shell_cwd(pid)
        if cwd:
            cwds.append(cwd)
    return cwds


def attach_terminal_cwds(terminal_saves: list[tuple[int, dict[str, Any]]]) -> None:
    """Last-resort cwd capture for when the terminal will not answer AppleScript.

    The process tree exposes one shell per surface but nothing that says which
    surface belongs to which window, so this pairs them in creation order. That
    is a guess, and it goes wrong whenever the app has a surface outside the
    saved scope; `attach_window_details` asks the app instead and is preferred.
    """
    by_bundle: dict[str, list[dict[str, Any]]] = {}
    for _window_id, saved in sorted(terminal_saves, key=lambda item: item[0]):
        by_bundle.setdefault(str(saved.get("app_bundle_id") or ""), []).append(saved)
    for bundle_id, saves in by_bundle.items():
        cwds = terminal_cwds(bundle_id)
        if not cwds:
            continue
        if len(set(cwds)) == 1:
            cwds = cwds[:1] * len(saves)
        for saved, cwd in zip(saves, cwds):
            saved["cwd"] = cwd


# Live status glyphs -- a spinner, a speaker, a playing dot -- turn over while a
# window just sits there, so they are never part of its name.
TITLE_EDGE_NOISE = re.compile(r"^[^\w(\[]+|[^\w)\]!?.]+$")
TITLE_TRAILERS = (" - Audio playing", " - Muted")


def normalized_title(title: str, app_name: str) -> str:
    """A window's name with everything that is not the name taken off.

    The two sides disagree about more than case. Brave appends " - Brave" to a
    title AeroSpace reports in full, macOS stacks " - Audio playing" on top of
    that, and the app's own copy may carry a speaker or spinner glyph instead.
    """
    text = title.strip()
    names = {app_name, app_name.split()[0] if app_name else ""} - {""}
    suffixes = [f" - {name}" for name in names] + list(TITLE_TRAILERS)
    trimmed = True
    while trimmed:
        trimmed = False
        for suffix in suffixes:
            if len(text) > len(suffix) and text.lower().endswith(suffix.lower()):
                text = text[: -len(suffix)]
                trimmed = True
    return TITLE_EDGE_NOISE.sub("", text).strip().lower()


def titles_match(left: str, right: str) -> bool:
    if not left or not right:
        return False
    if left == right:
        return True
    # Chromium elides the middle of a long window name, so compare the ends it kept.
    for short, full in ((left, right), (right, left)):
        head, ellipsis, tail = short.partition("\u2026")
        if ellipsis and "\u2026" not in full and len(head) >= 4:
            if full.startswith(head) and full.endswith(tail):
                return True
    return False


def pair_scripted_windows(
    saves: list[tuple[int, dict[str, Any]]], scripted: list[dict[str, Any]]
) -> list[tuple[dict[str, Any], dict[str, Any]]]:
    """Pair saved windows against what the app said about its own windows.

    Strongest evidence first: a window id the app shares with AeroSpace (WebKit
    hands back the same CGWindowID), then an equal title, then whatever is left
    over, in order. Order alone was the whole story once, and it mispaired
    silently as soon as the app had a window outside the saved scope.
    """
    remaining = list(scripted)
    pairs: list[tuple[dict[str, Any], dict[str, Any]]] = []

    pending: list[dict[str, Any]] = []
    for window_id, saved in saves:
        match = next((r for r in remaining if r.get("id") and r["id"] == window_id), None)
        if match is None:
            pending.append(saved)
            continue
        remaining.remove(match)
        pairs.append((saved, match))

    leftover: list[dict[str, Any]] = []
    for saved in pending:
        app_name = str(saved.get("app_name") or "")
        wanted = normalized_title(str(saved.get("title") or ""), app_name)
        match = next(
            (r for r in remaining if titles_match(wanted, normalized_title(str(r.get("title") or ""), app_name))),
            None,
        )
        if match is None:
            leftover.append(saved)
            continue
        remaining.remove(match)
        pairs.append((saved, match))

    pairs.extend(zip(leftover, remaining))
    return pairs


def attach_window_details(
    saves: list[tuple[int, dict[str, Any]]], project_dir: str | None = None
) -> None:
    """Record what only the app itself knows: a terminal's directory, a tab's URL.

    AeroSpace reports a window title from a cache that can lag what the window
    is actually showing, so a title the app hands back here replaces the saved
    one rather than sitting next to it.
    """
    by_bundle: dict[str, list[tuple[int, dict[str, Any]]]] = {}
    for window_id, saved in sorted(saves, key=lambda item: item[0]):
        by_bundle.setdefault(str(saved.get("app_bundle_id") or ""), []).append((window_id, saved))

    for bundle_id, bundle_saves in by_bundle.items():
        if bundle_id in BROWSER_APP_NAMES:
            scripted = browser_windows(bundle_id)
        elif bundle_id in TERMINAL_APP_MARKERS:
            scripted = terminal_windows(bundle_id)
        else:
            continue
        if not scripted:
            if bundle_id in TERMINAL_APP_MARKERS:
                attach_terminal_cwds(bundle_saves)
            continue
        for saved, record in pair_scripted_windows(bundle_saves, scripted):
            if record.get("cwd"):
                saved["cwd"] = str(record["cwd"])
            if record.get("urls"):
                saved["urls"] = [str(url) for url in record["urls"]]
            if record.get("url"):
                saved["url"] = str(record["url"])
            # AeroSpace's title can lag the window, but Chromium's own title
            # elides the middle of a long one. Take the app's only when it is
            # whole, so a refresh never trades a full title for a clipped one.
            title = str(record.get("title") or "")
            if title and "\u2026" not in title and title != saved.get("title"):
                saved["title"] = title
                saved["title_tokens"] = title_tokens(title, project_dir)


def title_tokens(title: str, project_dir: str | None = None) -> list[str]:
    tokens: list[str] = []
    if project_dir:
        tokens.append(Path(project_dir).name.lower())
    chunks = re.split(r"[\s\-_/|:()\[\]{}.,]+", title.lower())
    for chunk in chunks:
        if len(chunk) >= 4 and chunk not in tokens:
            tokens.append(chunk)
        if len(tokens) >= 8:
            break
    return tokens


def parse_weight_args(items: list[str]) -> dict[str, list[float]]:
    parsed: dict[str, list[float]] = {}
    for item in items:
        if "=" not in item:
            fail("Weights must use WORKSPACE=NUMBER,NUMBER format")
        workspace, raw_weights = item.split("=", 1)
        weights = [float(x) for x in raw_weights.split(",") if x.strip()]
        if len(weights) < 2 or any(w <= 0 for w in weights):
            fail("Weights must contain at least two positive numbers")
        parsed[workspace.strip()] = weights
    return parsed


def split_csv(items: list[str] | None) -> list[str]:
    values: list[str] = []
    for item in items or []:
        for value in item.split(","):
            value = value.strip()
            if value:
                values.append(value)
    return values


def visible_workspaces(workspaces: list[dict[str, Any]]) -> set[str]:
    return {str(ws["workspace"]) for ws in workspaces if ws.get("workspace-is-visible")}


def focused_workspaces(workspaces: list[dict[str, Any]]) -> set[str]:
    focused = {str(ws["workspace"]) for ws in workspaces if ws.get("workspace-is-focused")}
    if not focused:
        fail("No focused AeroSpace workspace found")
    return focused


def resolve_monitor_names(requested: list[str], monitors: list[dict[str, Any]]) -> set[str]:
    names = [str(monitor.get("monitor-name") or "") for monitor in monitors]
    resolved: set[str] = set()
    for raw_name in requested:
        needle = raw_name.casefold()
        exact = [name for name in names if name.casefold() == needle]
        if exact:
            resolved.add(exact[0])
            continue
        matches = [name for name in names if needle in name.casefold()]
        if len(matches) == 1:
            resolved.add(matches[0])
            continue
        if len(matches) > 1:
            fail(f"Monitor name is ambiguous: {raw_name}. Matches: {', '.join(matches)}")
        fail(f"Monitor not connected: {raw_name}")
    return resolved


def workspaces_on_visible_monitors(workspaces: list[dict[str, Any]], monitor_names: set[str]) -> set[str]:
    selected = {
        str(ws["workspace"])
        for ws in workspaces
        if ws.get("workspace-is-visible") and str(ws.get("monitor-name") or "") in monitor_names
    }
    if not selected:
        fail("No visible workspaces found on the selected monitor(s)")
    return selected


def interactive_choose_workspaces(
    workspaces: list[dict[str, Any]], monitors: list[dict[str, Any]]
) -> set[str]:
    print("Connected monitors and visible workspaces:")
    for monitor in sorted(monitors, key=lambda m: int(m.get("monitor-id", 0))):
        name = str(monitor.get("monitor-name") or "")
        visible = [
            str(ws["workspace"])
            for ws in workspaces
            if ws.get("workspace-is-visible") and str(ws.get("monitor-name") or "") == name
        ]
        suffix = " main" if monitor.get("monitor-is-main") else ""
        print(f"  {name}{suffix}: {', '.join(visible) if visible else '(none visible)'}")
    print("Enter workspace names or monitor names separated by commas.")
    print("Special choices: visible, focused, all")
    answer = input("Save scope: ").strip()
    if not answer:
        fail("No save scope selected")

    all_workspaces = {str(ws["workspace"]) for ws in workspaces}
    monitor_names = {str(monitor.get("monitor-name") or "") for monitor in monitors}
    selected: set[str] = set()
    for token in split_csv([answer]):
        lower = token.casefold()
        if lower == "visible":
            selected.update(visible_workspaces(workspaces))
        elif lower == "focused":
            selected.update(focused_workspaces(workspaces))
        elif lower == "all":
            selected.update(all_workspaces)
        elif token in all_workspaces:
            selected.add(token)
        elif token in monitor_names or any(token.casefold() in name.casefold() for name in monitor_names):
            selected.update(workspaces_on_visible_monitors(workspaces, resolve_monitor_names([token], monitors)))
        else:
            fail(f"Unknown workspace or monitor: {token}")
    if not selected:
        fail("No workspaces selected")
    return selected


def select_capture_workspaces(
    args: argparse.Namespace,
    workspaces: list[dict[str, Any]],
    monitors: list[dict[str, Any]],
) -> tuple[set[str], str]:
    if args.choose:
        return interactive_choose_workspaces(workspaces, monitors), "choose"
    if args.workspace:
        return set(args.workspace), "workspace"
    if args.workspaces:
        return set(split_csv(args.workspaces)), "workspaces"
    if args.focused:
        return focused_workspaces(workspaces), "focused"
    if args.all:
        return {str(ws["workspace"]) for ws in workspaces}, "all"
    if args.monitor:
        monitor_names = resolve_monitor_names(args.monitor, monitors)
        return workspaces_on_visible_monitors(workspaces, monitor_names), "monitor"
    if args.monitors:
        monitor_names = resolve_monitor_names(split_csv(args.monitors), monitors)
        return workspaces_on_visible_monitors(workspaces, monitor_names), "monitors"
    return visible_workspaces(workspaces), "visible"


def is_tool_window(window: dict[str, Any]) -> bool:
    return (
        str(window.get("app-bundle-id") or "") in TOOL_BUNDLE_IDS
        or str(window.get("app-name") or "") in TOOL_APP_NAMES
    )


def captured_windows_by_workspace(
    windows: list[dict[str, Any]], selected_workspaces: set[str]
) -> dict[str, list[dict[str, Any]]]:
    grouped: dict[str, list[dict[str, Any]]] = {ws: [] for ws in selected_workspaces}
    for window in windows:
        if is_tool_window(window):
            continue
        workspace = str(window.get("workspace", ""))
        if workspace in selected_workspaces:
            grouped.setdefault(workspace, []).append(window)
    for workspace_windows in grouped.values():
        workspace_windows.sort(key=lambda w: int(w.get("window-id", 0)))
    return grouped


def build_launch_entries(
    args: argparse.Namespace,
    groups: list[dict[str, Any]],
    previous_profile: dict[str, Any] | None = None,
) -> list[dict[str, Any]]:
    has_launch_hints = bool(args.project_dir or args.with_vscode or args.with_claude or args.url)
    if previous_profile and not has_launch_hints:
        return previous_profile.get("launch", [])

    project_dir = str(Path(args.project_dir).expanduser().resolve()) if args.project_dir else None
    all_windows = [window for group in groups for window in group["windows"]]
    first_workspace = groups[0]["name"] if groups else "1"
    entries: list[dict[str, Any]] = []

    vscode_window = next((w for w in all_windows if w["app_bundle_id"] == VSCODE_BUNDLE_ID), None)
    if project_dir and not args.without_vscode and (args.with_vscode or vscode_window):
        entries.append(
            {
                "kind": "vscode",
                "workspace": vscode_window.get("workspace", first_workspace) if vscode_window else first_workspace,
                "app_bundle_id": VSCODE_BUNDLE_ID,
                "project_dir": project_dir,
            }
        )

    if project_dir and args.with_claude:
        terminal_window = next(
            (w for w in all_windows if w["app_bundle_id"] in TERMINAL_BUNDLE_IDS),
            None,
        )
        entries.append(
            {
                "kind": "claude",
                "workspace": terminal_window.get("workspace", first_workspace) if terminal_window else first_workspace,
                "app_bundle_id": GHOSTTY_BUNDLE_ID,
                "project_dir": project_dir,
            }
        )

    if args.url:
        browser_window = next((w for w in all_windows if w["app_bundle_id"] == args.browser_bundle_id), None)
        entries.append(
            {
                "kind": "browser",
                "workspace": browser_window.get("workspace", first_workspace) if browser_window else first_workspace,
                "app_bundle_id": args.browser_bundle_id,
                "app_name": args.browser_name,
                "urls": args.url,
            }
        )

    return entries


def build_profile(args: argparse.Namespace, previous_profile: dict[str, Any] | None = None) -> dict[str, Any]:
    name = clean_name(args.name)
    monitors = list_monitors()
    workspaces = list_workspaces()
    windows = list_windows()
    selected_workspaces, capture_scope = select_capture_workspaces(args, workspaces, monitors)
    validate_workspace_names(selected_workspaces, "Save scope")
    grouped_windows = captured_windows_by_workspace(windows, selected_workspaces)
    roles = monitor_roles(monitors)
    workspace_by_name = {str(ws["workspace"]): ws for ws in workspaces}
    project_dir = str(Path(args.project_dir).expanduser().resolve()) if args.project_dir else None
    weights_by_workspace = parse_weight_args(args.weight or [])

    groups: list[dict[str, Any]] = []
    detail_saves: list[tuple[int, dict[str, Any]]] = []
    for workspace in sorted(selected_workspaces, key=lambda value: (not value.isdigit(), value)):
        ws_info = workspace_by_name.get(workspace, {"workspace": workspace})
        workspace_windows = grouped_windows.get(workspace, [])
        if not workspace_windows and not args.include_empty:
            continue
        monitor_name = str(ws_info.get("monitor-name") or (workspace_windows[0].get("monitor-name") if workspace_windows else ""))
        role = roles.get(monitor_name, {"fallback_role": "primary", "fallback_order": 0})
        saved_windows = []
        for index, window in enumerate(workspace_windows):
            bundle_id = str(window.get("app-bundle-id") or "")
            title = str(window.get("window-title") or "")
            saved_windows.append(
                {
                    "index": index,
                    "workspace": workspace,
                    "app_bundle_id": bundle_id,
                    "app_name": str(window.get("app-name") or ""),
                    "title": title,
                    "title_tokens": title_tokens(title, project_dir),
                    "parent_layout": str(window.get("window-parent-container-layout") or ""),
                    "fullscreen": bool(window.get("window-is-fullscreen")),
                }
            )
            if bundle_id in TERMINAL_APP_MARKERS or bundle_id in BROWSER_APP_NAMES:
                detail_saves.append((int(window.get("window-id", 0)), saved_windows[-1]))
        group: dict[str, Any] = {
            "name": workspace,
            "preferred_monitor_name": monitor_name,
            "fallback_role": role["fallback_role"],
            "fallback_order": role["fallback_order"],
            "root_layout": str(ws_info.get("workspace-root-container-layout") or "h_tiles"),
            "windows": saved_windows,
        }
        if workspace in weights_by_workspace:
            group["weights"] = weights_by_workspace[workspace]
        elif previous_profile:
            previous_group = next(
                (g for g in previous_profile.get("workspaces", []) if g.get("name") == workspace),
                None,
            )
            if previous_group and previous_group.get("weights"):
                group["weights"] = previous_group["weights"]
        groups.append(group)

    attach_window_details(detail_saves, project_dir)

    profile = {
        "schema": SCHEMA_VERSION,
        "name": name,
        "created_at": previous_profile.get("created_at") if previous_profile else now_iso(),
        "updated_at": now_iso(),
        "capture_scope": capture_scope,
        "monitor_count_at_save": len(monitors),
        "monitors": [
            {
                "name": str(monitor.get("monitor-name") or ""),
                "id_at_save": int(monitor.get("monitor-id", 0)),
                "is_main_at_save": bool(monitor.get("monitor-is-main")),
                **roles.get(str(monitor.get("monitor-name") or ""), {}),
            }
            for monitor in monitors
        ],
        "workspaces": groups,
        "launch": build_launch_entries(args, groups, previous_profile),
    }
    return profile


def cmd_save(args: argparse.Namespace) -> None:
    path = profile_path(args.name)
    if path.exists() and not args.force:
        fail(f"Profile already exists: {args.name}. Use update or --force.")
    previous = load_profile(args.name) if path.exists() else None
    profile = build_profile(args, previous)
    written = write_profile(profile)
    record_open_set(profile["name"], profile_workspace_names(profile))
    print(f"Saved {profile['name']} -> {written}")
    if not args.no_launcher:
        validate_workspace_names(profile_workspace_names(profile), f"Profile {profile['name']}")
        app_dir = create_launcher(profile)
        print(f"Created launcher -> {app_dir}")


def cmd_update(args: argparse.Namespace) -> None:
    previous = load_profile(args.name)
    profile = build_profile(args, previous)
    written = write_profile(profile)
    record_open_set(profile["name"], profile_workspace_names(profile))
    print(f"Updated {profile['name']} -> {written}")
    if not args.no_launcher:
        validate_workspace_names(profile_workspace_names(profile), f"Profile {profile['name']}")
        app_dir = create_launcher(profile)
        print(f"Updated launcher -> {app_dir}")


def project_token(entry: dict[str, Any]) -> str:
    project_dir = entry.get("project_dir")
    return Path(project_dir).name.lower() if project_dir else ""


def launch_entry_exists(entry: dict[str, Any], windows: list[dict[str, Any]]) -> bool:
    # A launch that read its own window back has nothing left to wait for. Only
    # set once the launch has happened, so this never short-circuits the dedupe.
    if entry.get("window_id") is not None:
        return True
    # Terminal and browser entries are filtered against what is already open
    # before they ever reach here, and two windows may legitimately share one
    # directory or page, so never dedupe them a second time.
    if entry.get("kind") in {"terminal", "browser"}:
        return False
    bundle_id = entry.get("app_bundle_id")
    token = project_token(entry)
    for window in windows:
        if window.get("app-bundle-id") != bundle_id:
            continue
        if entry.get("kind") == "app":
            return True
        title = str(window.get("window-title") or "").lower()
        if token and token in title:
            return True
        if entry.get("kind") == "claude" and "claude" in title:
            return True
    return False


def applescript_text(value: str) -> str:
    """Escape a value for an AppleScript string literal, newlines included."""
    return value.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def ghostty_window_command(cwd: str, run_binary: str | None = None) -> list[str]:
    """Open a Ghostty window sitting in `cwd`, optionally running a binary there.

    Every more direct route fails. Ghostty's own `initial working directory`
    loses to `window-inherit-working-directory`, so a scripted window just
    reopens wherever the focused surface happened to be. Overriding the
    surface's `command` does hold the directory, but Ghostty only injects its
    shell integration into a shell it launched itself, so a window made that way
    never reports its title or directory again and the next save cannot see it.
    What is left is to let Ghostty start its own shell and type the cd into it.

    There is deliberately no `open -na Ghostty.app` fallback for when the script
    fails. A second copy of the app hides the first copy's windows from
    AppleScript, so the next restore cannot see the window it just opened and
    opens another one, and the one after that opens a third. A restore that
    cannot script the terminal says so in the log instead.
    """
    typed = f"cd {shlex.quote(cwd)}\n"
    if run_binary:
        typed += f"{shlex.quote(run_binary)}\n"
    script = (
        f'tell application id "{GHOSTTY_BUNDLE_ID}"\n'
        "\tactivate\n"
        "\tset c to new surface configuration\n"
        f'\tset initial input of c to "{applescript_text(typed)}"\n'
        "\tnew window with configuration c\n"
        "end tell"
    )
    return ["osascript", "-e", script]


def ghostty_cold_start_command(cwd: str, run_binary: str | None = None) -> list[str]:
    """Start Ghostty with its first window already sitting in `cwd`.

    A cold start opens a window of its own, so on the one launch that starts the
    app the window it makes is the window the profile wanted -- scripting a
    second one on top of it is how a one-terminal profile ends up with two. No
    `-n`: one copy of the app, always.
    """
    argv = ["open", "-b", GHOSTTY_BUNDLE_ID, "--args", f"--working-directory={cwd}"]
    if run_binary:
        argv += ["-e", run_binary]
    return argv


def command_for_launch(entry: dict[str, Any]) -> list[str]:
    """The fire-and-forget command for one launch entry.

    Terminals and browsers are not here: opening one has to be ordered against
    the app being up, has to notice when it failed, and has to read back the id
    of the window it made, so `launch_terminal_entry` and `launch_browser_entry`
    run those themselves.
    """
    kind = entry.get("kind")
    if kind == "vscode":
        code_bin = shutil.which("code") or "code"
        return [code_bin, "-n", str(entry["project_dir"])]
    if kind == "app":
        return ["open", "-b", str(entry["app_bundle_id"])]
    fail(f"Unsupported launch kind: {kind}")
    return []


def app_window_ids(bundle_id: str) -> set[int]:
    return {
        int(window.get("window-id", 0))
        for window in list_windows()
        if str(window.get("app-bundle-id") or "") == bundle_id
    }


def wait_for_new_window(bundle_id: str, before_ids: set[int], timeout: float = 8.0) -> int | None:
    """The AeroSpace id of the window an app grew that was not there before.

    A launch that reads its own window back can be moved to the workspace that
    asked for it. Without this the restore could only say "some new window of
    this app appeared" and hand them out in the order they turned up, which is
    how two browser windows for two workspaces ended up swapped, or both on one.
    """
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        appeared = app_window_ids(bundle_id) - before_ids
        if appeared:
            return min(appeared)
        time.sleep(0.2)
    return None


def browser_window_script(bundle_id: str, urls: list[str]) -> str:
    """AppleScript that opens exactly one window holding `urls` as its tabs.

    Scripted rather than `open --args --new-window`: the command line hands the
    URLs to whatever copy of the browser is already running, which is free to
    put them in an existing window, spread them over several, or drop all but
    the first. Making the window and filling its tabs says where each page goes.
    """
    first, rest = urls[0], urls[1:]
    if bundle_id in WEBKIT_BUNDLE_IDS:
        # Safari has no "new window" verb; a new document is a new window.
        lines = [f'\tmake new document with properties {{URL:"{applescript_text(first)}"}}']
        target = "window 1"
    else:
        lines = [
            "\tset w to make new window",
            f'\tset URL of active tab of w to "{applescript_text(first)}"',
        ]
        target = "w"
    lines += [
        f'\tmake new tab at end of tabs of {target} with properties {{URL:"{applescript_text(url)}"}}'
        for url in rest
    ]
    body = "\n".join(lines)
    return f'tell application id "{bundle_id}"\n\tactivate\n{body}\nend tell'


def close_browser_windows(bundle_id: str, window_ids: list[int]) -> None:
    """Close the named windows, by id.

    Each one addressed as `window id N` rather than as the loop variable of a
    `repeat with w in windows`: Chromium accepts `close w` on a loop reference,
    reports no error, and does not close the window.
    """
    if not window_ids:
        return
    lines = "\n".join(
        f"\ttry\n\t\tclose (window id {window_id})\n\tend try" for window_id in window_ids
    )
    osascript(f'tell application id "{bundle_id}"\n{lines}\nend tell')


def browser_bundle_ids(profile: dict[str, Any]) -> list[str]:
    """Every browser the profile needs, in the order it first asks for one."""
    found: list[str] = []
    for group in profile.get("workspaces", []):
        for saved in group.get("windows", []):
            bundle_id = str(saved.get("app_bundle_id") or "")
            if bundle_id in BROWSER_APP_NAMES and bundle_id not in found and saved_urls(saved):
                found.append(bundle_id)
    for entry in profile.get("launch", []):
        if entry.get("kind") != "browser":
            continue
        bundle_id = str(entry.get("app_bundle_id") or BRAVE_BUNDLE_ID)
        if bundle_id in BROWSER_APP_NAMES and bundle_id not in found:
            found.append(bundle_id)
    return found


def settle_browser_windows(bundle_id: str, timeout: float = 8.0) -> list[dict[str, Any]]:
    """Wait for a browser that just started to finish opening its own windows.

    Session restore does not happen at launch; it happens a moment later, one
    window at a time. Reading the windows before it has finished is reading half
    an answer.
    """
    deadline = time.monotonic() + timeout
    previous: list[int] | None = None
    while time.monotonic() < deadline:
        records = browser_windows(bundle_id)
        signature = sorted(int(record["id"]) for record in records)
        if signature and signature == previous:
            return records
        previous = signature
        time.sleep(0.5)
    return browser_windows(bundle_id)


def ensure_browsers_running(profile: dict[str, Any]) -> None:
    """Start every browser the profile needs, before deciding what to open.

    A browser that is not running yet has no windows to compare a profile
    against, so the restore plans to open all of them -- and then the browser
    starts, session restore puts the very same windows back, and everything is
    there twice. Starting it first means the plan is made against what is really
    on screen.

    The window a browser opens for itself when session restore has nothing to
    put back is closed here for the same reason it should never have been on
    screen: nobody asked for it.
    """
    for bundle_id in browser_bundle_ids(profile):
        if app_is_running(bundle_id):
            continue
        name = BROWSER_APP_NAMES.get(bundle_id, bundle_id)
        # -g, because which window ends up in front is the restore's call.
        run(["open", "-g", "-b", bundle_id], check=False)
        if not wait_for_app_running(bundle_id, timeout=15.0):
            log_message(f"{name} did not come up in time")
            continue
        blanks = [
            int(record["id"])
            for record in settle_browser_windows(bundle_id)
            if len(record.get("urls") or []) <= 1
            and all(is_blank_url(url) for url in record.get("urls") or [""])
        ]
        if blanks:
            close_browser_windows(bundle_id, blanks)
            log_message(f"Closed {len(blanks)} blank {name} window(s) opened at startup")


def launch_browser_entry(entry: dict[str, Any]) -> bool:
    """Open one saved browser window with all of its tabs, and note its id.

    Foreground and one window at a time, like the terminals, for the same
    reason: the window has to be read back before the next one is made.
    `ensure_browsers_running` has already started the app and cleared away
    whatever it opened for itself, so this only ever asks for a window.
    """
    bundle_id = str(entry.get("app_bundle_id") or BRAVE_BUNDLE_ID)
    urls = [str(url) for url in entry.get("urls", []) if url]
    if not urls:
        return False
    label = f"{BROWSER_APP_NAMES.get(bundle_id, bundle_id)} ({urls[0]})"
    before_ids = app_window_ids(bundle_id)
    proc = run(
        ["osascript", "-e", browser_window_script(bundle_id, urls)],
        check=False,
        timeout=AUTOMATION_TIMEOUT,
    )
    if proc.returncode != 0:
        detail = (proc.stderr or "").strip() or "no detail"
        log_message(
            f"Could not open a window for {label}: {detail}. "
            "Grant this launcher Automation access to the browser in "
            "System Settings > Privacy & Security > Automation."
        )
        return False
    window_id = wait_for_new_window(bundle_id, before_ids)
    if window_id is not None:
        entry["window_id"] = window_id
    return True


def wait_for_app_running(bundle_id: str, timeout: float = 10.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if app_is_running(bundle_id):
            # Being up is not the same as being ready to answer an Apple Event.
            time.sleep(0.5)
            return True
        time.sleep(0.25)
    return False


def launch_terminal_entry(entry: dict[str, Any]) -> bool:
    """Open one saved terminal window, and say whether it actually opened.

    Unlike every other launch this one runs in the foreground. A scripted window
    goes into the copy of the terminal that is already running, so it has to be
    ordered against the app being up, and its failure has to be noticed: firing
    it and forgetting it is how a missing automation permission turned into a
    silent restore that the next click quietly repeated.
    """
    cwd = str(entry.get("cwd") or entry.get("project_dir") or "")
    run_binary = shutil.which("claude") or "claude" if entry.get("kind") == "claude" else None
    label = f"{cwd or '?'}{' (claude)' if run_binary else ''}"
    before_ids = app_window_ids(GHOSTTY_BUNDLE_ID)
    if not app_is_running(GHOSTTY_BUNDLE_ID):
        if run(ghostty_cold_start_command(cwd, run_binary), check=False).returncode != 0:
            log_message(f"Could not start Ghostty for {label}")
            return False
        if not wait_for_app_running(GHOSTTY_BUNDLE_ID):
            log_message(f"Ghostty did not come up in time for {label}")
            return False
    else:
        proc = run(ghostty_window_command(cwd, run_binary), check=False, timeout=AUTOMATION_TIMEOUT)
        if proc.returncode != 0:
            detail = (proc.stderr or "").strip() or "no detail"
            log_message(
                f"Could not open a Ghostty window for {label}: {detail}. "
                "Grant this launcher Automation access to Ghostty in "
                "System Settings > Privacy & Security > Automation."
            )
            return False
    window_id = wait_for_new_window(GHOSTTY_BUNDLE_ID, before_ids)
    if window_id is not None:
        entry["window_id"] = window_id
    return True


def maybe_launch(profile: dict[str, Any], windows: list[dict[str, Any]], no_launch: bool) -> list[dict[str, Any]]:
    launched: list[dict[str, Any]] = []
    if no_launch:
        return launched
    for entry in profile.get("launch", []):
        if launch_entry_exists(entry, windows):
            continue
        if entry.get("kind") in {"terminal", "claude"}:
            if launch_terminal_entry(entry):
                launched.append(entry)
            continue
        if entry.get("kind") == "browser":
            if launch_browser_entry(entry):
                launched.append(entry)
            continue
        command = command_for_launch(entry)
        subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        launched.append(entry)
    return launched


def wait_for_launched_windows(
    launched: list[dict[str, Any]],
    before_windows: list[dict[str, Any]],
    timeout: float,
) -> list[dict[str, Any]]:
    """Poll until every launched app has a window, or timeout. No launches means no wait."""
    if not launched or timeout <= 0:
        return before_windows if not launched else list_windows()
    deadline = time.monotonic() + timeout
    windows = list_windows()
    while time.monotonic() < deadline:
        if all(launch_entry_exists(entry, windows) for entry in launched):
            return windows
        time.sleep(0.25)
        windows = list_windows()
    return windows


def terminal_launch_entries(
    profile: dict[str, Any], open_windows: list[dict[str, Any]]
) -> list[dict[str, Any]]:
    """One launch per saved terminal window whose directory is not already open.

    A terminal that is already sitting in the right directory is left alone, so
    reopening a workspace twice does not pile up duplicate windows. Only the
    windows this restore may take count: a terminal in the same directory that
    belongs to another open set stays there, and this set gets its own.
    """
    open_cwds: dict[str, list[str]] = {}
    for window in open_windows:
        if window.get("cwd"):
            open_cwds.setdefault(str(window.get("app-bundle-id") or ""), []).append(str(window["cwd"]))
    entries: list[dict[str, Any]] = []
    for group in profile.get("workspaces", []):
        for saved in group.get("windows", []):
            bundle_id = str(saved.get("app_bundle_id") or "")
            cwd = str(saved.get("cwd") or "")
            if bundle_id not in TERMINAL_APP_MARKERS or not cwd:
                continue
            open_cwds.setdefault(bundle_id, [])
            if cwd in open_cwds[bundle_id]:
                open_cwds[bundle_id].remove(cwd)
                continue
            entries.append(
                {
                    "kind": "terminal",
                    "workspace": str(group["name"]),
                    "saved_index": int(saved["index"]),
                    "app_bundle_id": bundle_id,
                    "app_name": saved.get("app_name"),
                    "cwd": cwd,
                }
            )
    return entries


def browser_launch_entries(
    profile: dict[str, Any], open_windows: list[dict[str, Any]]
) -> list[dict[str, Any]]:
    """One launch per saved browser window that is not already open as a window.

    Same bargain as the terminals -- a window that is already what was saved is
    left alone, so reopening a workspace twice does not pile up duplicates --
    but the comparison is the window's whole set of tabs. Comparing front tabs
    was what made a two-tab window reopen as an extra window: the saved page was
    not the page in front, so nothing matched and a duplicate came anyway.
    As with terminals, only the windows this restore may take count.
    """
    open_tabs: dict[str, list[list[str]]] = {}
    for window in open_windows:
        if window.get("tab-urls"):
            open_tabs.setdefault(str(window.get("app-bundle-id") or ""), []).append(
                [str(url) for url in window["tab-urls"]]
            )
    entries: list[dict[str, Any]] = []
    for group in profile.get("workspaces", []):
        for saved in group.get("windows", []):
            bundle_id = str(saved.get("app_bundle_id") or "")
            urls = saved_urls(saved)
            if bundle_id not in BROWSER_APP_NAMES or not urls:
                continue
            open_tabs.setdefault(bundle_id, [])
            already_open = next(
                (open_urls for open_urls in open_tabs[bundle_id] if set(open_urls) == set(urls)),
                None,
            )
            if already_open is not None:
                open_tabs[bundle_id].remove(already_open)
                continue
            entries.append(
                {
                    "kind": "browser",
                    "workspace": str(group["name"]),
                    "saved_index": int(saved["index"]),
                    "app_bundle_id": bundle_id,
                    "app_name": saved.get("app_name") or BROWSER_APP_NAMES[bundle_id],
                    "urls": urls,
                }
            )
    return entries


def implicit_app_launches(
    profile: dict[str, Any],
    windows: list[dict[str, Any]],
    covered_extra: Iterable[str] = (),
) -> list[dict[str, Any]]:
    """Reopen apps the profile captured that have no window open right now."""
    covered = {str(entry.get("app_bundle_id") or "") for entry in profile.get("launch", [])}
    covered.update(covered_extra)
    running = {str(window.get("app-bundle-id") or "") for window in windows}
    entries: list[dict[str, Any]] = []
    seen: set[str] = set()
    for group in profile.get("workspaces", []):
        for saved in group.get("windows", []):
            bundle_id = str(saved.get("app_bundle_id") or "")
            if not bundle_id or bundle_id in covered or bundle_id in running or bundle_id in seen:
                continue
            seen.add(bundle_id)
            entries.append(
                {
                    "kind": "app",
                    "workspace": str(group["name"]),
                    "app_bundle_id": bundle_id,
                    "app_name": saved.get("app_name"),
                }
            )
    return entries


def attach_live_window_details(windows: list[dict[str, Any]]) -> None:
    """Hang what only an app knows -- a browser window's tabs, a terminal's
    directory -- on the AeroSpace record for each of its windows.

    Names alone cannot tell two windows of one app apart: "Example Domain" is
    inside "Example Domains", and every browser window is called "New Tab" for
    the first second of its life. What a window is showing can, and it is the
    same evidence the profile was saved with.
    """
    by_bundle: dict[str, list[dict[str, Any]]] = {}
    for window in windows:
        bundle_id = str(window.get("app-bundle-id") or "")
        if bundle_id in BROWSER_APP_NAMES or bundle_id in TERMINAL_APP_MARKERS:
            by_bundle.setdefault(bundle_id, []).append(window)
    for bundle_id, bundle_windows in by_bundle.items():
        scripted = (
            browser_windows(bundle_id)
            if bundle_id in BROWSER_APP_NAMES
            else terminal_windows(bundle_id)
        )
        if not scripted:
            continue
        by_id = {int(w.get("window-id", 0)): w for w in bundle_windows}
        # `pair_scripted_windows` reads a saved window's shape, so hand it one.
        proxies = [
            (
                window_id,
                {
                    "window_id": window_id,
                    "app_name": str(window.get("app-name") or ""),
                    "title": str(window.get("window-title") or ""),
                },
            )
            for window_id, window in sorted(by_id.items())
        ]
        for proxy, record in pair_scripted_windows(proxies, scripted):
            target = by_id[int(proxy["window_id"])]
            if bundle_id in BROWSER_APP_NAMES:
                target["tab-urls"] = [str(url) for url in record.get("urls") or []]
            if record.get("cwd"):
                target["cwd"] = str(record["cwd"])


def score_window(saved: dict[str, Any], current: dict[str, Any]) -> int:
    if current.get("app-bundle-id") != saved.get("app_bundle_id"):
        return -1
    saved_title = str(saved.get("title") or "").lower()
    current_title = str(current.get("window-title") or "").lower()
    score = 0
    # Tabs outrank names wherever both are known: a name is what a page calls
    # itself today, a tab set is what the window is.
    saved_tabs = set(saved_urls(saved))
    current_tabs = set(current.get("tab-urls") or [])
    if saved_tabs and current_tabs:
        if saved_tabs == current_tabs:
            score += 200
        else:
            score += 30 * len(saved_tabs & current_tabs)
    saved_cwd = str(saved.get("cwd") or "")
    if saved_cwd and saved_cwd == str(current.get("cwd") or ""):
        score += 120
    if saved_title and current_title == saved_title:
        score += 100
    elif saved_title and (saved_title in current_title or current_title in saved_title):
        score += 60
    for token in saved.get("title_tokens", []):
        if token and token in current_title:
            score += 15
    return score


def restore_candidate_ids(
    profile: dict[str, Any],
    current_windows: list[dict[str, Any]],
    before_ids: set[int],
    own: set[str] = frozenset(),
    claimed: set[str] = frozenset(),
) -> set[int]:
    """Windows a restore may move: the ones already sitting in the profile's
    target workspaces or where it was last opened (`own`), anything that appeared
    after the restore started, and any window that *is* one of the saved windows
    -- same set of tabs, same directory -- wherever it has drifted to, unless it
    sits on a workspace another open profile holds (`claimed`). Anything else the
    user is working in elsewhere stays where it is.

    The drifted-window rule is what lets the profile be restored from anywhere.
    Without it a window that was already open somewhere else was skipped twice
    over: not reopened, because it is already open, and not moved, because it was
    not on one of these workspaces. The `claimed` exception is what keeps two
    open sets from taking each other's windows."""
    owned = profile_workspace_names(profile) | set(own)
    saved_tabs = set()
    saved_cwds = set()
    for group in profile.get("workspaces", []):
        for saved in group.get("windows", []):
            urls = saved_urls(saved)
            if urls:
                saved_tabs.add(frozenset(urls))
            if saved.get("cwd"):
                saved_cwds.add(str(saved["cwd"]))
    ids: set[int] = set()
    for window in current_windows:
        window_id = int(window.get("window-id", 0))
        tabs = frozenset(str(url) for url in window.get("tab-urls") or [])
        cwd = str(window.get("cwd") or "")
        workspace = str(window.get("workspace") or "")
        if (
            workspace in owned
            or window_id not in before_ids
            or (workspace not in claimed and tabs and tabs in saved_tabs)
            or (workspace not in claimed and cwd and cwd in saved_cwds)
        ):
            ids.add(window_id)
    return ids


def match_saved_windows(
    profile: dict[str, Any],
    current_windows: list[dict[str, Any]],
    eligible_ids: set[int] | None = None,
) -> dict[tuple[str, int], dict[str, Any]]:
    if eligible_ids is not None:
        current_windows = [
            w for w in current_windows if int(w.get("window-id", 0)) in eligible_ids
        ]
    matches: dict[tuple[str, int], dict[str, Any]] = {}
    used_ids: set[int] = set()
    for group in profile.get("workspaces", []):
        workspace = str(group["name"])
        for saved in group.get("windows", []):
            candidates = []
            for current in current_windows:
                window_id = int(current.get("window-id", 0))
                if window_id in used_ids:
                    continue
                score = score_window(saved, current)
                if score >= 45:
                    candidates.append((score, window_id, current))
            if not candidates:
                continue
            candidates.sort(reverse=True, key=lambda item: (item[0], item[1]))
            _, window_id, current = candidates[0]
            used_ids.add(window_id)
            matches[(workspace, int(saved["index"]))] = current

    # Titles drift (terminals and browsers retitle constantly), so any saved window
    # left over falls back to the first unclaimed window of the same app.
    remaining = [w for w in current_windows if int(w.get("window-id", 0)) not in used_ids]
    for group in profile.get("workspaces", []):
        workspace = str(group["name"])
        for saved in group.get("windows", []):
            key = (workspace, int(saved["index"]))
            if key in matches:
                continue
            bundle_id = saved.get("app_bundle_id")
            fallback = next((w for w in remaining if w.get("app-bundle-id") == bundle_id), None)
            if fallback is None:
                continue
            remaining.remove(fallback)
            used_ids.add(int(fallback.get("window-id", 0)))
            matches[key] = fallback
    return matches


def move_matched_windows(
    profile: dict[str, Any],
    matches: dict[tuple[str, int], dict[str, Any]],
    launched: list[dict[str, Any]],
    before_ids: set[int],
    current_windows: list[dict[str, Any]],
) -> dict[str, list[int]]:
    moved_by_workspace: dict[str, list[int]] = {}
    used_ids = {int(w.get("window-id", 0)) for w in matches.values()}
    for (workspace, _index), current in matches.items():
        window_id = int(current["window-id"])
        aerospace("move-node-to-workspace", "--window-id", str(window_id), workspace, check=False)
        moved_by_workspace.setdefault(workspace, []).append(window_id)

    for entry in launched:
        workspace = str(entry.get("workspace") or "")
        bundle_id = entry.get("app_bundle_id")
        if not workspace or not bundle_id:
            continue
        # A launch that read its own window back names it outright. Only the
        # ones that could not -- a plain app launch -- fall back to guessing at
        # whichever new window of that app turned up.
        claimed = entry.get("window_id")
        if claimed is not None:
            candidates = [int(claimed)] if int(claimed) not in used_ids else []
        else:
            candidates = [
                int(w["window-id"])
                for w in current_windows
                if w.get("app-bundle-id") == bundle_id
                and int(w.get("window-id", 0)) not in before_ids
                and int(w.get("window-id", 0)) not in used_ids
            ][:1]
        for window_id in candidates:
            aerospace("move-node-to-workspace", "--window-id", str(window_id), workspace, check=False)
            used_ids.add(window_id)
            moved_by_workspace.setdefault(workspace, []).append(window_id)
    return moved_by_workspace


def evict_foreign_windows(profile: dict[str, Any], keep_ids: set[int]) -> list[int]:
    """Clear the profile's workspaces of everything the profile did not put there.

    A restored workspace is meant to be the workspace that was saved, so
    whatever else happens to be parked on it is pushed into the first empty set,
    in the same column so it stays on the same monitor. Nothing is closed -- the
    window is still open and still findable, just out of the way -- and windows
    on workspaces the profile does not own are never touched. With no empty set
    left, they stay where they are.

    A profile opening in a free set has nothing to evict; this only matters when
    it reopens in its own set and something else has been put there since.
    """
    owned = profile_workspace_names(profile)
    windows = list_windows()
    foreign = [
        window
        for window in windows
        if int(window.get("window-id", 0)) not in keep_ids
        and not is_tool_window(window)
        and str(window.get("workspace") or "") in owned
    ]
    if not foreign:
        return []
    busy = {set_of(ws) for ws in owned} | {
        set_of(str(window.get("workspace")))
        for window in windows
        if str(window.get("workspace") or "") in VALID_WORKSPACES and not is_tool_window(window)
    }
    spare_set = next((index for index in range(max_sets()) if index not in busy), None)
    if spare_set is None:
        log_message(f"No empty set to move {len(foreign)} unrelated window(s) into; left them in place")
        return []
    evicted: list[int] = []
    for window in foreign:
        target = set_workspaces(spare_set)[column_of(str(window["workspace"]))]
        window_id = int(window.get("window-id", 0))
        aerospace("move-node-to-workspace", "--window-id", str(window_id), target, check=False)
        evicted.append(window_id)
    log_message(f"Moved {len(evicted)} unrelated window(s) to workspaces {', '.join(set_workspaces(spare_set))}")
    return evicted


def set_workspace_layouts(profile: dict[str, Any]) -> None:
    for group in profile.get("workspaces", []):
        layout = str(group.get("root_layout") or "")
        if layout in {"h_tiles", "v_tiles", "h_accordion", "v_accordion"}:
            aerospace("layout", "--workspace", str(group["name"]), "--root", layout, check=False)


def focus_restored_workspaces(profile: dict[str, Any]) -> None:
    """Show the whole set the profile opened in, ending focused on its first
    workspace.

    The set's unused workspaces go first, so every monitor switches over (a profile
    on 4 brings up 5 and 6 beside it), and the restored ones go last, so they are
    the ones showing when two share a screen. Focusing a workspace already pulls
    focus to whichever monitor holds it, so this needs no monitor names of its own.
    """
    groups = sorted(
        profile.get("workspaces", []),
        key=lambda group: int(group.get("fallback_order", 0)),
    )
    restored = [str(group["name"]) for group in groups]
    for set_index in sorted({set_of(name) for name in restored}, reverse=True):
        for workspace in set_workspaces(set_index):
            if workspace not in restored:
                aerospace("workspace", workspace, check=False)
    for workspace in reversed(restored):
        aerospace("workspace", workspace, check=False)


def screen_frames() -> dict[str, dict[str, float]]:
    script = (
        'ObjC.import("AppKit"); '
        "const out=[]; const screens=$.NSScreen.screens; "
        "for (let i=0;i<screens.count;i++){ "
        "const s=screens.objectAtIndex(i); const f=s.frame; "
        "out.push({name:ObjC.unwrap(s.localizedName), width:f.size.width, height:f.size.height}); } "
        "JSON.stringify(out);"
    )
    proc = run(["osascript", "-l", "JavaScript", "-e", script], check=False)
    if proc.returncode != 0:
        return {}
    try:
        return {item["name"]: item for item in json.loads(proc.stdout or "[]")}
    except json.JSONDecodeError:
        return {}


def workspace_monitors() -> dict[str, str]:
    return {str(ws["workspace"]): str(ws.get("monitor-name") or "") for ws in list_workspaces()}


def apply_weights(
    profile: dict[str, Any],
    moved_by_workspace: dict[str, list[int]],
) -> None:
    frames = screen_frames()
    monitors_now = workspace_monitors()
    for group in profile.get("workspaces", []):
        weights = group.get("weights")
        workspace = str(group["name"])
        window_ids = moved_by_workspace.get(workspace, [])
        if not weights or len(weights) != 2 or len(window_ids) < 2:
            continue
        frame = frames.get(monitors_now.get(workspace, ""), {})
        root_layout = str(group.get("root_layout") or "h_tiles")
        dimension_name = "width" if root_layout.startswith("h") else "height"
        dimension = float(frame.get(dimension_name) or 1600)
        target = float(weights[0]) / float(sum(weights))
        delta = round(dimension * (target - 0.5))
        if delta == 0:
            continue
        aerospace("balance-sizes", "--workspace", workspace, check=False)
        sign = "+" if delta > 0 else ""
        aerospace(
            "resize",
            "--window-id",
            str(window_ids[0]),
            dimension_name,
            f"{sign}{delta}",
            check=False,
        )


def profile_names() -> list[str]:
    if not PROFILES_DIR.exists():
        return []
    return sorted(path.stem for path in PROFILES_DIR.glob("*.json"))


def profile_details(name: str) -> dict[str, Any]:
    profile = load_profile(name)
    groups = profile.get("workspaces", [])
    apps: list[str] = []
    window_count = 0
    for group in groups:
        for window in group.get("windows", []):
            window_count += 1
            app = str(window.get("app_name") or "")
            if app and app not in TOOL_APP_NAMES and app not in apps:
                apps.append(app)
    return {
        "name": name,
        "workspaces": [str(group.get("name")) for group in groups],
        "apps": apps,
        "windows": window_count,
        "updated_at": str(profile.get("updated_at") or ""),
    }


def cmd_install_launchers(args: argparse.Namespace) -> None:
    paths = create_management_launchers()
    for path in paths:
        print(f"Created launcher -> {path}")


def app_state() -> dict[str, Any]:
    window_counts: dict[str, int] = {}
    for window in list_windows():
        if is_tool_window(window):
            continue
        workspace = str(window.get("workspace") or "")
        window_counts[workspace] = window_counts.get(workspace, 0) + 1
    workspaces = []
    for ws in list_workspaces():
        name = str(ws.get("workspace") or "")
        workspaces.append(
            {
                "name": name,
                "monitor": str(ws.get("monitor-name") or ""),
                "visible": bool(ws.get("workspace-is-visible")),
                "focused": bool(ws.get("workspace-is-focused")),
                "allowed": name in VALID_WORKSPACES,
                "windows": window_counts.get(name, 0),
            }
        )
    return {
        "ok": True,
        "profiles": [profile_details(name) for name in profile_names()],
        "workspaces": workspaces,
        "monitors": [str(monitor.get("monitor-name") or "") for monitor in list_monitors()],
    }


def cmd_app(_args: argparse.Namespace) -> None:
    if not APP_PATH.exists():
        fail(f"{APP_NAME} is not installed at {APP_PATH}. Run install-launchers first.")
    subprocess.Popen(["/usr/bin/open", str(APP_PATH)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def cmd_state(_args: argparse.Namespace) -> None:
    print(json.dumps(app_state()))


def cmd_defaults(_args: argparse.Namespace) -> None:
    script = CONFIG_DIR / "ws-group.sh"
    if not script.exists():
        fail(f"Missing workspace set script: {script}")
    run([str(script), "1"], check=True)
    shown = ", ".join(f"{slot + 1} ({name})" for slot, name in enumerate(slot_monitors()))
    print(f"Showing set 1: workspaces {shown}.")


def monitor_pattern(name: str) -> str:
    """AeroSpace reads a monitor name as a regex; keep it matching literally."""
    return re.sub(r"([.^$*+?()\[\]{}|\\])", r"\\\1", name)


def assignment_section(slots: tuple[str, ...]) -> str:
    lines = [
        ASSIGNMENT_HEADER,
        f"# Written by `workflow.py monitor-layout` for {len(slots)} monitor(s): {', '.join(slots)}.",
        "# It is rewritten whenever a monitor is plugged in or unplugged, so change",
        f"# monitor_order in {SETTINGS_PATH.name} rather than these lines.",
    ]
    for number in range(1, MAX_WORKSPACE + 1):
        pattern = monitor_pattern(slots[(number - 1) % len(slots)])
        # A TOML 'literal' string takes backslashes as-is but cannot hold a quote.
        quoted = f"'{pattern}'" if "'" not in pattern else json.dumps(pattern, ensure_ascii=False)
        lines.append(f"{number} = [{quoted}, 'main']")
    return "\n".join(lines) + "\n"


def replace_assignment_section(path: Path, section: str) -> str:
    """The text of the config at `path` with its monitor section swapped for
    `section`."""
    lines = path.read_text().splitlines(keepends=True)
    start = next((i for i, line in enumerate(lines) if line.strip() == ASSIGNMENT_HEADER), None)
    if start is None:
        fail(f"{path} has no {ASSIGNMENT_HEADER} section to rewrite")
    end = next(
        (i for i in range(start + 1, len(lines)) if lines[i].lstrip().startswith("[")),
        len(lines),
    )
    # Keep the blank lines that separate it from the next section.
    while end > start + 1 and not lines[end - 1].strip():
        end -= 1
    return "".join(lines[:start]) + section + "".join(lines[end:])


# Just enough TOML to find and replace one key in aerospace.toml without
# rewriting the rest of the file, so its comments and layout survive. Bare keys
# only, and no multi-line strings: aerospace.toml uses neither.
TOML_TABLE = re.compile(r"\[\s*([A-Za-z0-9_-]+(?:\s*\.\s*[A-Za-z0-9_-]+)*)\s*\]\s*(?:#.*)?")
TOML_KEY = re.compile(r"\s*([A-Za-z0-9_-]+(?:\s*\.\s*[A-Za-z0-9_-]+)*)\s*=")
TOML_BARE_KEY = re.compile(r"[A-Za-z0-9_-]+")


def dotted(key: str) -> str:
    return ".".join(part.strip() for part in key.split("."))


def toml_key(key: str) -> str:
    return ".".join(
        part if TOML_BARE_KEY.fullmatch(part) else json.dumps(part, ensure_ascii=False)
        for part in key.split(".")
    )


def toml_value(value: Any) -> str:
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return json.dumps(value)
    if isinstance(value, str):
        # JSON's string escapes are all valid in a TOML basic string.
        return json.dumps(value, ensure_ascii=False)
    if isinstance(value, list):
        return "[" + ", ".join(toml_value(item) for item in value) + "]"
    if isinstance(value, dict):
        pairs = ", ".join(f"{toml_key(key)} = {toml_value(item)}" for key, item in value.items())
        return "{ " + pairs + " }"
    fail(f"{SETTINGS_PATH}: cannot write {value!r} into aerospace.toml")
    return ""


def toml_value_end(lines: list[str], start: int, column: int) -> int:
    """The line after the value that begins at lines[start][column], following an
    array or inline table across lines and skipping strings and comments."""
    depth = 0
    for index in range(start, len(lines)):
        line = lines[index]
        position = column if index == start else 0
        quote = ""
        while position < len(line):
            char = line[position]
            if quote:
                if char == "\\" and quote == '"':
                    position += 1
                elif char == quote:
                    quote = ""
            elif char in "'\"":
                quote = char
            elif char == "#":
                break
            elif char in "[{":
                depth += 1
            elif char in "]}":
                depth -= 1
            position += 1
        if depth <= 0:
            return index + 1
    return len(lines)


def toml_entries(lines: list[str]) -> Iterable[tuple[str, str, int, int, int]]:
    """Every table header, key and unreadable line, in order, as (kind, full
    dotted path or line text, first line, line after it, column after the `=`).
    Kind is "table", "key" or "junk"."""
    table = ""
    index = 0
    while index < len(lines):
        stripped = lines[index].strip()
        header = TOML_TABLE.fullmatch(stripped)
        key = None if header or stripped.startswith("#") else TOML_KEY.match(lines[index])
        if header:
            table = dotted(header.group(1))
            yield "table", table, index, index + 1, 0
            index += 1
        elif key:
            end = toml_value_end(lines, index, key.end())
            name = dotted(key.group(1))
            yield "key", f"{table}.{name}" if table else name, index, end, key.end()
            index = end
        else:
            if stripped and not stripped.startswith("#"):
                yield "junk", stripped, index, index + 1, 0
            index += 1


def toml_layout(lines: list[str]) -> tuple[dict[str, tuple[int, int, int]], dict[str, int]]:
    """Where every key is, by full dotted path, as (first line, line after the
    value, column after the `=`), and the line each table's keys end before. The
    top level, before any [table], is the table named ""."""
    keys: dict[str, tuple[int, int, int]] = {}
    table_ends = {"": 0}
    table = ""
    for kind, path, start, end, column in toml_entries(lines):
        if kind == "table":
            table = path
            table_ends[table] = end
        elif kind == "key":
            keys[path] = (start, end, column)
            table_ends[table] = end
    return keys, table_ends


TOML_ESCAPES = {"b": "\b", "t": "\t", "n": "\n", "f": "\f", "r": "\r", '"': '"', "\\": "\\"}
TOML_NUMBER = re.compile(r"[+-]?\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?")


def toml_skip(text: str, at: int) -> int:
    """Past any spaces, line breaks and comments."""
    while at < len(text):
        if text[at] in " \t\r\n":
            at += 1
        elif text[at] == "#":
            end = text.find("\n", at)
            at = len(text) if end < 0 else end
        else:
            break
    return at


def parse_toml_key(text: str, at: int) -> tuple[list[str], int]:
    """A key inside an inline table, split at its dots."""
    parts: list[str] = []
    while True:
        at = toml_skip(text, at)
        if text.startswith(("'", '"'), at):
            part, at = parse_toml_value(text, at)
        else:
            bare = TOML_BARE_KEY.match(text, at)
            if not bare:
                raise ValueError(f"expected a key at {text[at:at + 20]!r}")
            part, at = bare.group(), bare.end()
        parts.append(part)
        at = toml_skip(text, at)
        if not text.startswith(".", at):
            return parts, at
        at += 1


def parse_toml_value(text: str, at: int = 0) -> tuple[Any, int]:
    """The TOML value that starts at text[at], and where it ends. Covers what
    aerospace.toml uses: strings, numbers, booleans, arrays and inline tables."""
    at = toml_skip(text, at)
    if text.startswith('"', at):
        chars: list[str] = []
        at += 1
        while True:
            if at >= len(text) or text[at] == "\n":
                raise ValueError("a string is missing its closing quote")
            char = text[at]
            if char == '"':
                return "".join(chars), at + 1
            if char != "\\":
                chars.append(char)
                at += 1
                continue
            code = text[at + 1:at + 2]
            if code in TOML_ESCAPES:
                chars.append(TOML_ESCAPES[code])
                at += 2
            elif code in ("u", "U"):
                width = 4 if code == "u" else 8
                chars.append(chr(int(text[at + 2:at + 2 + width], 16)))
                at += 2 + width
            else:
                raise ValueError(f"unknown escape \\{code} in a string")
    if text.startswith("'", at):
        end = text.find("'", at + 1)
        if end < 0 or "\n" in text[at:end]:
            raise ValueError("a string is missing its closing quote")
        return text[at + 1:end], end + 1
    if text.startswith("[", at):
        items: list[Any] = []
        at += 1
        while True:
            at = toml_skip(text, at)
            if text.startswith("]", at):
                return items, at + 1
            item, at = parse_toml_value(text, at)
            items.append(item)
            at = toml_skip(text, at)
            if text.startswith(",", at):
                at += 1
            elif not text.startswith("]", at):
                raise ValueError("expected , or ] in a list")
    if text.startswith("{", at):
        table: dict[str, Any] = {}
        at = toml_skip(text, at + 1)
        if text.startswith("}", at):
            return table, at + 1
        while True:
            parts, at = parse_toml_key(text, at)
            if not text.startswith("=", at):
                raise ValueError("expected = after a key in { }")
            value, at = parse_toml_value(text, at + 1)
            target = table
            for part in parts[:-1]:
                target = target.setdefault(part, {})
            target[parts[-1]] = value
            at = toml_skip(text, at)
            if text.startswith("}", at):
                return table, at + 1
            if not text.startswith(",", at):
                raise ValueError("expected , or } in { }")
            at += 1
    for word, value in (("true", True), ("false", False)):
        if text.startswith(word, at):
            return value, at + len(word)
    number = TOML_NUMBER.match(text, at)
    if number:
        raw = number.group().replace("_", "")
        return (float(raw) if any(char in raw for char in ".eE") else int(raw)), number.end()
    raise ValueError(f"cannot read a value at {text[at:at + 20].strip()!r}")


def read_toml(text: str) -> dict[str, Any]:
    """Every key in an aerospace.toml by full dotted path, with its value.

    Raises ValueError for what would make AeroSpace reject the file: a line or
    value it cannot read, a key set twice, a [table] opened twice, or a key that
    holds a value and is also used as a table."""
    lines = text.splitlines(keepends=True)
    values: dict[str, Any] = {}
    tables: set[str] = set()
    for kind, path, start, end, column in toml_entries(lines):
        where = f"line {start + 1}"
        if kind == "junk":
            raise ValueError(f"{where}: cannot read {path[:40]!r}")
        if kind == "table":
            if path in tables:
                raise ValueError(f"{where}: [{path}] appears twice")
            tables.add(path)
            continue
        if path in values:
            raise ValueError(f"{where}: {path} is set twice")
        source = "".join(lines[start:end])[column:]
        try:
            value, after = parse_toml_value(source)
        except (ValueError, IndexError) as exc:
            raise ValueError(f"{where}: {path}: {exc}") from None
        rest = toml_skip(source, after)
        if rest < len(source):
            raise ValueError(f"{where}: unexpected {source[rest:].strip()[:20]!r} after {path}")
        values[path] = value
    for name in set(values) | tables:
        parts = name.split(".")
        for cut in range(1, len(parts)):
            prefix = ".".join(parts[:cut])
            if prefix in values:
                raise ValueError(f"{prefix} holds a value, so it cannot also hold {name}")
    return values


def apply_overrides(text: str, overrides: dict[str, Any]) -> str:
    """`text` with each override applied: an existing key gets the new value, a
    missing one is added to the deepest table that holds it, and null removes it."""
    lines = text.splitlines(keepends=True)
    if lines and not lines[-1].endswith("\n"):
        lines[-1] += "\n"
    for raw_path, value in overrides.items():
        path = dotted(raw_path)
        if not all(path.split(".")):
            fail(f'{SETTINGS_PATH}: "{raw_path}" is not an aerospace.toml key')
        keys, table_ends = toml_layout(lines)
        if path in keys:
            start, end, column = keys[path]
            replacement = [] if value is None else [
                f"{lines[start][:column]} {toml_value(value)}  # from {SETTINGS_PATH.name}\n"
            ]
            lines[start:end] = replacement
            continue
        if value is None:
            continue
        table = max(
            (name for name in table_ends if name and path.startswith(name + ".")),
            key=len,
            default=None,
        )
        if table is not None:
            entry = f"{toml_key(path[len(table) + 1:])} = {toml_value(value)}  # from {SETTINGS_PATH.name}\n"
            lines.insert(table_ends[table], entry)
        elif "." in path:
            table, key = path.rsplit(".", 1)
            lines += ["\n", f"[{toml_key(table)}]\n", f"{toml_key(key)} = {toml_value(value)}  # from {SETTINGS_PATH.name}\n"]
        else:
            lines.insert(table_ends[""], f"{toml_key(path)} = {toml_value(value)}  # from {SETTINGS_PATH.name}\n")
    return "".join(lines)


def check_toml(text: str) -> None:
    """Refuse to write a config AeroSpace would reject, so a bad setting leaves the
    working config in place."""
    try:
        read_toml(text)
    except ValueError as exc:
        fail(f"These settings would break aerospace.toml: {exc}")
    try:
        import tomllib  # Python 3.11+, and stricter than read_toml
    except ImportError:
        return
    try:
        tomllib.loads(text)
    except tomllib.TOMLDecodeError as exc:
        fail(f"These settings would break aerospace.toml: {exc}")


def base_config_path() -> Path:
    """The config this machine's is rendered from: the shared template, or, for
    workflow.py copied out on its own, the live file, edited in place."""
    return CONFIG_TEMPLATE_PATH if CONFIG_TEMPLATE_PATH.exists() else AEROSPACE_CONFIG_PATH.resolve()


def render_config(section: str, overrides: dict[str, Any]) -> str:
    text = apply_overrides(replace_assignment_section(base_config_path(), section), overrides)
    if CONFIG_TEMPLATE_PATH.exists():
        text = RENDERED_HEADER.format(template=CONFIG_TEMPLATE_PATH) + text
    check_toml(text)
    return text


def running_this_config() -> bool:
    """Whether the AeroSpace that is running reads this machine's rendered config.
    It may be running another setup's config instead, or not be running at all."""
    path = aerospace("config", "--config-path", check=False).strip()
    return bool(path) and Path(path).resolve() == AEROSPACE_CONFIG_PATH.resolve()


def write_config(slots: tuple[str, ...], *, show: bool) -> str:
    """Render and write this machine's config for monitors `slots`. If AeroSpace is
    running it, reload it and, when the monitors changed and `show` is set, show
    the focused workspace's set. Returns what happened, for the log."""
    section = assignment_section(slots)
    updated = render_config(section, aerospace_overrides())
    # Written to AEROSPACE_CONFIG_PATH itself, replacing rather than writing
    # through any link there, so the template in the repo is never overwritten.
    config_path = AEROSPACE_CONFIG_PATH if CONFIG_TEMPLATE_PATH.exists() else AEROSPACE_CONFIG_PATH.resolve()
    current = config_path.read_text() if config_path.exists() else ""
    if updated == current:
        return f"aerospace.toml already matches {len(slots)} monitor(s): {', '.join(slots)}"
    config_path.parent.mkdir(parents=True, exist_ok=True)
    temporary = config_path.with_name(f".{config_path.name}.monitor-layout")
    temporary.write_text(updated)
    os.replace(temporary, config_path)
    monitors_changed = section not in current
    message = (
        f"Workspace sets are now {len(slots)} wide: {', '.join(slots)}"
        if monitors_changed
        else "Re-rendered aerospace.toml with the current template and settings"
    )
    log_message(message)
    if not running_this_config():
        return message
    aerospace("reload-config", "--no-gui", check=False)
    if show and monitors_changed:
        focused = aerospace("list-workspaces", "--focused", check=False).strip()
        script = CONFIG_DIR / "ws-group.sh"
        if focused.isdigit() and script.exists():
            run([str(script), focused], check=False)
    return message


def cmd_monitor_layout(args: argparse.Namespace) -> None:
    """Render aerospace.toml from the shared template and settings.json, pointing
    every workspace at the monitor whose turn it is for the monitors plugged in
    right now. Does nothing if aerospace.toml already matches."""
    slots = ordered_monitor_names(list_monitors())
    if not slots:
        fail("AeroSpace reports no monitors")
    if args.print:
        print(assignment_section(slots), end="")
    elif args.dry_run:
        print(render_config(assignment_section(slots), aerospace_overrides()), end="")
    else:
        print(write_config(slots, show=not args.no_show))


def connected_monitors() -> list[str] | None:
    """Monitor names in AeroSpace's order, or None if AeroSpace is not running."""
    try:
        monitors = list_monitors()
    except WorkflowError:
        return None
    by_id = sorted(monitors, key=lambda m: int(m.get("monitor-id", 0)))
    return [str(monitor.get("monitor-name") or "") for monitor in by_id]


def cmd_settings_show(_args: argparse.Namespace) -> None:
    """Everything the Settings window needs, as JSON."""
    try:
        shared = read_toml(base_config_path().read_text())
    except (OSError, ValueError) as exc:
        fail(f"Could not read {base_config_path()}: {exc}")
    monitors = connected_monitors()
    print(json.dumps({
        "settings_path": str(SETTINGS_PATH),
        "template_path": str(base_config_path()),
        "settings": load_settings(),
        "shared": {key: value for key, value in shared.items() if not key.startswith("workspace-to-monitor-force-assignment.")},
        "connected_monitors": monitors or [],
        "aerospace_running": monitors is not None,
        "active": monitors is not None and running_this_config(),
    }, ensure_ascii=False))


def cmd_settings_set(_args: argparse.Namespace) -> None:
    """Replace monitor_order and aerospace in settings.json with the JSON object
    on stdin, after checking the config they make, then apply them."""
    try:
        new = json.loads(sys.stdin.read())
    except json.JSONDecodeError as exc:
        fail(f"Settings are not valid JSON: {exc}")
    if not isinstance(new, dict):
        fail("Settings must be a JSON object")
    settings = dict(load_settings())
    for key in ("monitor_order", "aerospace"):
        if new.get(key):
            settings[key] = new[key]
        else:
            settings.pop(key, None)
    validate_settings(settings)
    # The monitor section does not affect whether overrides are valid, so the
    # check works the same with AeroSpace not running.
    check_toml(apply_overrides(base_config_path().read_text(), settings.get("aerospace", {})))
    SETTINGS_PATH.parent.mkdir(parents=True, exist_ok=True)
    temporary = SETTINGS_PATH.with_name(f".{SETTINGS_PATH.name}.new")
    temporary.write_text(json.dumps(settings, indent=2, ensure_ascii=False, sort_keys=True) + "\n")
    os.replace(temporary, SETTINGS_PATH)
    load_settings.cache_clear()
    slot_monitors.cache_clear()
    log_message(f"Saved {SETTINGS_PATH}")
    monitors = connected_monitors()
    if monitors is None:
        message = "Saved. AeroSpace is not running, so they apply when it starts."
    else:
        write_config(ordered_monitor_names(list_monitors()), show=False)
        message = "Saved and applied." if running_this_config() else (
            "Saved. AeroSpace is running another config right now; these apply when you switch to this one."
        )
    print(json.dumps({"ok": True, "message": message}))


def cmd_restore(args: argparse.Namespace) -> None:
    with only_one_restore(clean_name(args.name)):
        restore_profile(args)


def restore_profile(args: argparse.Namespace) -> None:
    saved_profile = load_profile(args.name)
    validate_workspace_names(profile_workspace_names(saved_profile), f"Profile {saved_profile['name']}")
    log_message(f"Restoring {saved_profile['name']}")
    # Snapshot first: a window session restore puts back a moment from now is
    # one this restore may claim, and it can only tell it apart from a window
    # the person already had open by having looked before.
    before_ids = {int(window.get("window-id", 0)) for window in list_windows()}
    ensure_browsers_running(saved_profile)
    # Read the room again: starting a browser can put a dozen windows back, and
    # every decision from here -- which set is free, what still needs opening,
    # which app already has a window -- has to be made against that, not
    # against the snapshot.
    staged_windows = list_windows()
    attach_live_window_details(staged_windows)

    # The profile opens in the first free set of three, not on the numbers it
    # was saved with, so something already open there is never displaced. Where
    # it was last opened is its own; every other profile's set is off limits.
    open_sets = load_open_sets()
    own = set(open_sets.get(saved_profile["name"], []))
    claimed = {
        workspace
        for name, workspaces in open_sets.items()
        if name != saved_profile["name"]
        for workspace in workspaces
    }
    base_set = choose_base_set(saved_profile, staged_windows, own, before_ids)
    profile = remap_profile(saved_profile, base_set)
    targets = sorted(profile_workspace_names(profile), key=int)
    log_message(f"Opening {profile['name']} on workspace(s) {', '.join(targets)}")

    staged_ids = (
        {int(w.get("window-id", 0)) for w in staged_windows}
        if args.adopt_any
        else restore_candidate_ids(profile, staged_windows, before_ids, own, claimed)
    )
    takeable = [w for w in staged_windows if int(w.get("window-id", 0)) in staged_ids]
    terminals = terminal_launch_entries(profile, takeable)
    browsers = browser_launch_entries(profile, takeable)
    launch_plan = (
        list(profile.get("launch", []))
        + terminals
        + browsers
        + implicit_app_launches(
            profile,
            staged_windows,
            covered_extra=(
                {str(entry["app_bundle_id"]) for entry in terminals + browsers}
                | set(browser_bundle_ids(profile))
            ),
        )
    )
    launched = maybe_launch({"launch": launch_plan}, staged_windows, args.no_launch)
    current_windows = wait_for_launched_windows(launched, staged_windows, args.wait)
    attach_live_window_details(current_windows)

    # A window opened for one particular saved window belongs to that saved
    # window, full stop. Title matching cannot tell two fresh browser windows
    # apart -- both are still called "New Tab" when the restore looks -- so it
    # used to hand them out in whatever order they appeared, which is how two
    # workspaces ended up with each other's windows.
    pinned = {
        (str(entry["workspace"]), int(entry["saved_index"])): int(entry["window_id"])
        for entry in launched
        if entry.get("window_id") is not None and entry.get("saved_index") is not None
    }
    eligible_ids = (
        {int(w.get("window-id", 0)) for w in current_windows}
        if args.adopt_any
        else restore_candidate_ids(profile, current_windows, before_ids, own, claimed)
    )
    matches = match_saved_windows(profile, current_windows, eligible_ids - set(pinned.values()))
    window_by_id = {int(w.get("window-id", 0)): w for w in current_windows}
    for key, window_id in pinned.items():
        if window_id in window_by_id:
            matches[key] = window_by_id[window_id]

    moved_by_workspace = move_matched_windows(profile, matches, launched, before_ids, current_windows)
    if not args.no_evict:
        evict_foreign_windows(
            profile, {window_id for ids in moved_by_workspace.values() for window_id in ids}
        )
    set_workspace_layouts(profile)
    if not args.no_weights:
        apply_weights(profile, moved_by_workspace)
    if not args.no_focus:
        focus_restored_workspaces(profile)
    record_open_set(profile["name"], targets)

    restored = sum(len(ids) for ids in moved_by_workspace.values())
    saved_count = sum(len(group.get("windows", [])) for group in profile.get("workspaces", []))
    groups = profile.get("workspaces", [])
    log_message(
        f"Restored {profile['name']}: {restored}/{saved_count} window(s), "
        f"{len(launched)} launch(es): {', '.join(sorted({str(e.get('kind')) for e in launched})) or 'none'}"
    )
    print(f"Restored {profile['name']}: {restored} window(s), {len(groups)} workspace(s)")
    if restored < saved_count:
        missing = saved_count - restored
        print(f"  {missing} saved window(s) had no match here and were left alone")
    # Where a workspace lives is ambient state, so report where it actually is
    # rather than where the profile was saved.
    monitors_now = workspace_monitors()
    for group in groups:
        workspace = str(group["name"])
        print(f"  workspace {workspace} -> {monitors_now.get(workspace, '(unknown)')}")


def cmd_list(_args: argparse.Namespace) -> None:
    if not PROFILES_DIR.exists():
        return
    for path in sorted(PROFILES_DIR.glob("*.json")):
        print(path.stem)


def cmd_show(args: argparse.Namespace) -> None:
    print(json.dumps(load_profile(args.name), indent=2, sort_keys=True))


def cmd_rename(args: argparse.Namespace) -> None:
    old_path = profile_path(args.old_name)
    if not old_path.exists():
        fail(f"Profile not found: {args.old_name}")
    new_path = profile_path(args.new_name)
    if new_path.exists() and not args.force:
        fail(f"Profile already exists: {args.new_name}. Use --force.")
    profile = load_profile(args.old_name)
    profile["name"] = clean_name(args.new_name)
    profile["updated_at"] = now_iso()
    PROFILES_DIR.mkdir(parents=True, exist_ok=True)
    if new_path.exists():
        new_path.unlink()
    old_path.rename(new_path)
    new_path.write_text(json.dumps(profile, indent=2, sort_keys=True) + "\n")
    forget_open_set(args.old_name, new_name=args.new_name)
    print(f"Renamed {args.old_name} -> {args.new_name}")
    if not args.no_launcher:
        validate_workspace_names(profile_workspace_names(profile), f"Profile {profile['name']}")
        removed = remove_launcher(args.old_name)
        app_dir = create_launcher(profile)
        if removed:
            print(f"Removed launcher -> {removed}")
        print(f"Created launcher -> {app_dir}")


def cmd_delete(args: argparse.Namespace) -> None:
    path = profile_path(args.name)
    if not path.exists():
        fail(f"Profile not found: {args.name}")
    if not args.yes:
        answer = input(f"Delete {args.name}? [y/N] ").strip().lower()
        if answer not in {"y", "yes"}:
            print("Cancelled")
            return
    path.unlink()
    forget_open_set(args.name)
    print(f"Deleted {args.name}")
    if not args.keep_launcher:
        removed = remove_launcher(args.name)
        if removed:
            print(f"Removed launcher -> {removed}")


def cmd_weights(args: argparse.Namespace) -> None:
    validate_workspace_names({args.workspace}, "Weights command")
    profile = load_profile(args.name)
    validate_workspace_names(profile_workspace_names(profile), f"Profile {profile['name']}")
    weights = [float(item) for item in args.weights]
    if len(weights) < 2 or any(weight <= 0 for weight in weights):
        fail("Weights must contain at least two positive numbers")
    for group in profile.get("workspaces", []):
        if str(group.get("name")) == args.workspace:
            group["weights"] = weights
            group["updated_at"] = now_iso()
            profile["updated_at"] = now_iso()
            write_profile(profile)
            print(f"Set weights for {args.name} workspace {args.workspace}: {weights}")
            return
    fail(f"Workspace not found in profile: {args.workspace}")


def cmd_launcher(args: argparse.Namespace) -> None:
    profile = load_profile(args.name)
    validate_workspace_names(profile_workspace_names(profile), f"Profile {profile['name']}")
    app_dir = create_launcher(profile, Path(args.output_dir), args.app_name)
    print(f"Created launcher: {app_dir}")


def add_capture_args(parser: argparse.ArgumentParser) -> None:
    scope = parser.add_mutually_exclusive_group()
    scope.add_argument("--choose", action="store_true", help="interactively choose workspaces/monitors to capture")
    scope.add_argument("--visible", action="store_true", help="capture visible workspaces across connected monitors")
    scope.add_argument("--focused", action="store_true", help="capture only the focused workspace")
    scope.add_argument("--all", action="store_true", help="capture all AeroSpace workspaces")
    scope.add_argument("--workspace", action="append", help="capture a specific workspace; repeatable")
    scope.add_argument("--workspaces", action="append", help="capture comma-separated workspaces, e.g. 2,9,10")
    scope.add_argument("--monitor", action="append", help="capture the visible workspace on a named monitor; repeatable")
    scope.add_argument("--monitors", action="append", help="capture visible workspaces on comma-separated monitor names")
    parser.add_argument("--include-empty", action="store_true", help="store selected empty workspaces")
    parser.add_argument("--project-dir", help="project directory used by launch hints and title matching")
    parser.add_argument("--with-vscode", action="store_true", help="add a VS Code launch entry")
    parser.add_argument("--without-vscode", action="store_true", help="do not infer VS Code launch entry")
    parser.add_argument("--with-claude", action="store_true", help="add a Claude Code launch entry in Ghostty")
    parser.add_argument("--url", action="append", default=[], help="browser URL to open; repeatable")
    parser.add_argument("--browser-name", default="Brave Browser", help="browser app name for URL launch")
    parser.add_argument("--browser-bundle-id", default=BRAVE_BUNDLE_ID, help="browser bundle id")
    parser.add_argument("--weight", action="append", help="store restore weights as WORKSPACE=75,25")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Save and restore named AeroSpace workflow layouts")
    sub = parser.add_subparsers(dest="command", required=True)

    save = sub.add_parser("save", help="save a new workflow from current AeroSpace state")
    save.add_argument("name")
    save.add_argument("--force", action="store_true", help="overwrite an existing profile")
    save.add_argument("--no-launcher", action="store_true", help="do not create/update the Spotlight launcher")
    add_capture_args(save)
    save.set_defaults(func=cmd_save)

    update = sub.add_parser("update", help="replace an existing workflow with current AeroSpace state")
    update.add_argument("name")
    update.add_argument("--no-launcher", action="store_true", help="do not create/update the Spotlight launcher")
    add_capture_args(update)
    update.set_defaults(func=cmd_update)

    restore = sub.add_parser("restore", help="launch and restore a saved workflow")
    restore.add_argument("name")
    restore.add_argument("--no-launch", action="store_true", help="only move already-open matching windows")
    restore.add_argument("--no-weights", action="store_true", help="skip saved size weights")
    restore.add_argument("--no-focus", action="store_true", help="restore without switching to the workspaces")
    restore.add_argument(
        "--no-evict",
        action="store_true",
        help="leave unrelated windows sitting in the profile's workspaces",
    )
    restore.add_argument(
        "--adopt-any",
        action="store_true",
        help="also pull in matching windows from workspaces the profile does not own",
    )
    restore.add_argument("--wait", type=float, default=3.0, help="seconds to wait after launching apps")
    restore.set_defaults(func=cmd_restore)

    list_cmd = sub.add_parser("list", help="list saved workflows")
    list_cmd.set_defaults(func=cmd_list)

    show = sub.add_parser("show", help="print a workflow profile JSON")
    show.add_argument("name")
    show.set_defaults(func=cmd_show)

    rename = sub.add_parser("rename", help="rename a workflow")
    rename.add_argument("old_name")
    rename.add_argument("new_name")
    rename.add_argument("--force", action="store_true", help="overwrite the target name")
    rename.add_argument("--no-launcher", action="store_true", help="do not rename/create the Spotlight launcher")
    rename.set_defaults(func=cmd_rename)

    delete = sub.add_parser("delete", help="delete a workflow")
    delete.add_argument("name")
    delete.add_argument("--yes", action="store_true", help="do not prompt")
    delete.add_argument("--keep-launcher", action="store_true", help="leave the Spotlight launcher in place")
    delete.set_defaults(func=cmd_delete)

    weights = sub.add_parser("weights", help="set restore weights for a profile workspace")
    weights.add_argument("name")
    weights.add_argument("workspace")
    weights.add_argument("weights", nargs="+")
    weights.set_defaults(func=cmd_weights)

    launcher = sub.add_parser("launcher", help="create a Spotlight-visible .app launcher")
    launcher.add_argument("name")
    launcher.add_argument("--app-name", help="custom launcher app name; default is 'Workspace NAME'")
    launcher.add_argument("--output-dir", default=str(LAUNCHER_DIR))
    launcher.set_defaults(func=cmd_launcher)

    install = sub.add_parser("install-launchers", help="build and register the AeroSpace Extras app")
    install.set_defaults(func=cmd_install_launchers)

    app = sub.add_parser("app", help="open the AeroSpace Extras app")
    app.set_defaults(func=cmd_app)

    state = sub.add_parser("state", help="print the app's workspace state as JSON")
    state.set_defaults(func=cmd_state)

    defaults = sub.add_parser("defaults", help="reset monitor workspace defaults")
    defaults.set_defaults(func=cmd_defaults)

    layout = sub.add_parser(
        "monitor-layout",
        help="render aerospace.toml from the shared template and settings.json for the monitors plugged in",
    )
    layout.add_argument("--print", action="store_true", help="print the section instead of writing it")
    layout.add_argument(
        "--dry-run",
        action="store_true",
        help="print the whole aerospace.toml, with settings.json applied, instead of writing it",
    )
    layout.add_argument("--no-show", action="store_true", help="after a change, do not switch to the focused set")
    layout.set_defaults(func=cmd_monitor_layout)

    settings = sub.add_parser("settings", help="read or write this machine's settings.json (for the Settings window)")
    settings_sub = settings.add_subparsers(dest="settings_command", required=True)
    settings_sub.add_parser(
        "show", help="print the settings, the shared config's values and the connected monitors as JSON"
    ).set_defaults(func=cmd_settings_show)
    settings_sub.add_parser(
        "set", help="save monitor_order and aerospace from a JSON object on stdin, then apply them"
    ).set_defaults(func=cmd_settings_set)

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        args.func(args)
    except WorkflowError as exc:
        log_message(f"WorkflowError: {exc}")
        print(f"workflow.py: {exc}", file=sys.stderr)
        return 1
    except Exception as exc:
        log_exception(exc)
        print(f"workflow.py: unexpected error: {exc}", file=sys.stderr)
        print(f"Details were written to {LOG_PATH}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
