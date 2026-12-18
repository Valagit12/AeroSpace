# AeroSpace extras

Additions to [AeroSpace](../README.md), packaged so that one checkout of this
repo sets up the same window management on every Mac. Anything that differs
between machines, such as which monitors are plugged in or a gap you want
bigger on a laptop, is a setting on that machine, outside the repo, and has a
Settings window.

The extras install next to AeroSpace's usual config rather than over it, so an
existing setup keeps working and you can switch between the two.

## What you get

- **Workspace sets across monitors.** Workspaces come in sets, one workspace
  per connected monitor. With three monitors, A gets 1, 4, 7…, B gets 2, 5, 8…
  and C gets 3, 6, 9…. Unplug one and the sets shrink to two wide on their own.
  <kbd>⌥⌘⌃</kbd> + <kbd>1</kbd>…<kbd>9</kbd> shows the whole set holding that
  workspace on every monitor at once.
- **A setup window** that walks a new machine through the choices that matter:
  monitor order, gaps and layout, the shortcuts worth knowing, and switching over.
- **A Settings window** for everything that can differ per machine: monitor
  order, gaps and layout, every key binding, and any other AeroSpace option.
- **Workspace profiles.** Save the windows on some workspaces as a named profile
  and reopen it later, including Ghostty windows in their working directories
  and browser tabs (Safari, Brave, Chrome, Edge, Vivaldi). Each profile gets a
  Spotlight launcher called `Workspace <name>`.
- **Shortcut cheat sheet.** <kbd>⌥⌘?</kbd> pops up every binding, read from the
  running config so it is never out of date.
- **Focus-follows-mouse guard.** If you turn focus-follows-mouse on, `ffm-guard`
  pauses it while a macOS permission dialog is up, so hovering does not bury the
  dialog behind a tiled window.

## Install

On any Mac with macOS 13 or later, paste this into Terminal:

```sh
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Valagit12/AeroSpace/extras/extras/bootstrap.sh)"
```

It installs whatever the Mac is missing and skips what is already there:

| What | Why | What you do |
| ---- | --- | ----------- |
| Xcode Command Line Tools | Build the extras (and bring `git` and `python3`) | Click **Install** in the window that opens; 5–15 minutes |
| Homebrew, only if AeroSpace is missing | Installs AeroSpace | Type your Mac's password |
| AeroSpace | The window manager the extras run on | Nothing |
| This repo, cloned to `~/AeroSpace` | The extras themselves | Nothing |

Then it runs `install.sh`, which builds everything in under a minute and opens
the setup window. Running the line again later updates the Mac. To clone
somewhere else, put `AEROSPACE_EXTRAS_REPO=~/somewhere` in front of it.

Already have a clone? `cd AeroSpace/extras && ./install.sh` does the same,
installing AeroSpace with Homebrew if it is missing.

The first time AeroSpace starts, macOS asks you to allow it under
**Privacy & Security ▸ Accessibility**, since that is how it moves windows.

The install ends by opening the setup window:

| Step | What it covers |
| ---- | -------------- |
| Welcome | Checks AeroSpace is installed and which config it runs |
| Monitors | The order monitors take workspaces in, with a picture of who gets which |
| Preferences | Gaps (with a preview), the default layout, focus-follows-mouse, keyboard layout |
| Shortcuts | The ones worth knowing, read from the config so they match this machine |
| Profiles | What workspace profiles are, and the permission macOS asks for |
| Start | Saves the choices and, if you like, switches AeroSpace to the extras |

Nothing is saved until the last step, and AeroSpace keeps running its own
config unless you switch there. Reopen setup any time from the app menu
(**Set Up AeroSpace Extras…**). To update a machine later, run the line above
again, or `git pull && ./install.sh` in the clone.

`install.sh` runs these steps, after installing AeroSpace if it is missing.
Name any of them to run only those, e.g. `./install.sh config`:

| Step     | What it does |
| -------- | ------------ |
| `link`   | Links `workflow.py`, `ws-group.sh` and `switch.sh` into `~/.config/aerospace-extras` |
| `config` | Renders `~/.config/aerospace-extras/aerospace.toml` from the shared template and this machine's settings |
| `tools`  | Builds `ffm-guard`, `monitor-watch` and `shortcuts` into `~/.config/aerospace-extras/bin` |
| `app`    | Builds `~/Applications/AeroSpace Extras/AeroSpace Extras.app`, for profiles and Settings |
| `agents` | Sets up the background tools, and the agent that starts AeroSpace with the extras at login |

It never deletes anything it did not make: a file in its way is moved to
`~/.config/aerospace-extras/backup/<date-time>/` first.

## Switching between the extras and your own config

Only one AeroSpace runs at a time. Which config it runs, now and at every
login, is switched from the last step of setup, from the button at the top of
Settings, or from a terminal. Switching restarts AeroSpace; windows stay open.

```sh
~/.config/aerospace-extras/switch.sh on       # the extras
~/.config/aerospace-extras/switch.sh off      # AeroSpace's own config, as before
~/.config/aerospace-extras/switch.sh status
```

`off` leaves AeroSpace exactly as it was before the extras: its own config
(`~/.aerospace.toml` or `~/.config/aerospace/aerospace.toml`), started at login
by its own `start-at-login` setting, and none of the extras' background tools.

## Settings for this machine

Open **AeroSpace Extras** and choose **Settings…** (<kbd>⌘,</kbd>), or press
<kbd>s</kbd> in service mode (<kbd>⌥⌘⇧;</kbd>). Saving applies the settings
at once if AeroSpace is running the extras, and otherwise the next time it does.

| Tab | What it covers |
| --- | -------------- |
| Monitors | The order monitors take workspaces in, including ones that are not plugged in right now |
| Layout | Gaps, the default layout and orientation, normalization, focus-follows-mouse and the key-mapping preset |
| Shortcuts | Every key binding in every mode: change, add, remove, or reset one to the shared config |
| Advanced | Every other option, as JSON, with a link to what each one does |

Anything changed on this machine is marked **This Mac** and can be reset to
the shared value. If a change would make the config invalid, Save refuses it
and says why, and the working config stays as it was.

The settings live in `~/.config/aerospace-extras/settings.json`, which can
also be edited by hand. [`config/settings.example.json`](config/settings.example.json)
shows every kind of setting:

```json
{
  "monitor_order": ["DELL U2723QE", "LG HDR 4K", "Built-in Retina Display"],
  "aerospace": {
    "gaps.outer.top": 8,
    "focus-follows-mouse.enabled": true,
    "mode.main.binding.alt-cmd-enter": "exec-and-forget open -n -a Terminal",
    "mode.service.binding.backspace": null
  }
}
```

### `monitor_order`

The order in which monitors take workspaces. The first one listed gets
workspace 1. Use the names `aerospace list-monitors` prints. Monitors that are
not listed come after the listed ones, in AeroSpace's order. When a listed
monitor is unplugged, profiles saved on it open on its nearest neighbour in this
list.

### `aerospace`

Any option from [`config/aerospace.toml`](config/aerospace.toml), changed for
this machine only. See the
[AeroSpace guide](https://nikitabobko.github.io/AeroSpace/guide) for what each
option does. Each key is the option's full dotted path, the table name followed
by the key:

| You want to change | Key |
| ------------------ | --- |
| `accordion-padding = 30` at the top | `"accordion-padding"` |
| `outer.top = 2` under `[gaps]` | `"gaps.outer.top"` |
| `alt-cmd-1 = 'workspace 1'` under `[mode.main.binding]` | `"mode.main.binding.alt-cmd-1"` |

- A key that is already in the config gets the new value.
- A key that is not there yet is added, so you can bind new shortcuts or
  define whole new modes (e.g. `"mode.resize.binding.esc": "mode main"`).
- `null` removes the key, e.g. to unbind a shortcut on one machine.
- Values are written as TOML: strings, numbers, booleans, lists and objects
  all work.

A hand edit applies within two seconds: `monitor-watch` notices it, re-renders
`aerospace.toml` and AeroSpace reloads it. Overridden lines are marked
`# from settings.json` in the rendered file. If a hand edit would make the
config invalid, nothing is written and the reason goes to
`~/.config/aerospace-extras/monitor-watch.log`. To preview the result without
applying it, run:

```sh
~/.config/aerospace-extras/workflow.py monitor-layout --dry-run
```

## Changing the shared config

Edit [`config/aerospace.toml`](config/aerospace.toml). It applies to every
machine on its next `git pull`, and on this one within two seconds. Do not
edit `~/.config/aerospace-extras/aerospace.toml`: it is rendered from the
template and is overwritten whenever the template, the settings or the monitors
change.

## Workspace profiles

**AeroSpace Extras** creates, opens and removes profiles. `workflow.py` does
the same from a terminal, and more:

```sh
~/.config/aerospace-extras/workflow.py save NAME --visible   # save what is on screen now
~/.config/aerospace-extras/workflow.py restore NAME
~/.config/aerospace-extras/workflow.py list
~/.config/aerospace-extras/workflow.py --help                # every command and option
```

Profiles are saved per machine in `~/.config/aerospace-extras/workflows/` and
are not part of the repo, since they record window titles, folders and open
tabs.

## Tests

```sh
tests/run.sh
```

None of the tests touch a running AeroSpace or `~/.config`: they use a stand-in
for the `aerospace` command ([`tests/fake-aerospace`](tests/fake-aerospace))
and a throwaway extras folder. They cover:

- `workflow.py`'s config rendering and `settings` commands, under both
  Homebrew's Python and the one that comes with macOS;
- that every Swift tool and the app build for macOS 13;
- what each Settings control does to the settings, and the setup window's
  shortcut list and gaps ([`tests/ModelTests.swift`](tests/ModelTests.swift));
- the Settings window end to end: open, edit, save, and a refused save
  ([`tests/SettingsWindowTest.swift`](tests/SettingsWindowTest.swift));
- the setup window end to end: every step, finishing by switching over, then
  switching back from Settings, against a stand-in for `switch.sh`
  ([`tests/SetupWindowTest.swift`](tests/SetupWindowTest.swift)).

The window tests also save a picture of every tab, step and editor along the
way, and print the folder they are in, so a change to either window can be
looked over without clicking through it.

## Where things go

| Path | What it is | In the repo? |
| ---- | ---------- | ------------ |
| `extras/config/aerospace.toml` | Shared AeroSpace config (template) | yes |
| `extras/scripts/`, `extras/swift/` | Source of every tool | yes |
| `~/.config/aerospace-extras/aerospace.toml` | Rendered config AeroSpace reads | no |
| `~/.config/aerospace-extras/settings.json` | This machine's settings | no |
| `~/.config/aerospace-extras/workflows/` | Saved profiles | no |
| `~/.config/aerospace-extras/bin/` | Built `ffm-guard`, `monitor-watch`, `shortcuts` | no |
| `~/.config/aerospace-extras/*.log` | Logs from each tool | no |
| `~/Applications/AeroSpace Extras/` | The app, and a `Workspace <name>` launcher per profile | no |
| `~/Library/LaunchAgents/local.aerospace-extras.*.plist` | Starts AeroSpace and the background tools at login, while switched on | no |

### Source

| File | Purpose |
| ---- | ------- |
| [`bootstrap.sh`](bootstrap.sh) | The one-line install: gets what a new Mac is missing, clones the repo, runs `install.sh` |
| [`install.sh`](install.sh) | Installs AeroSpace if needed, then builds and installs the extras |
| [`scripts/workflow.py`](scripts/workflow.py) | Saves and restores profiles; renders `aerospace.toml` (`monitor-layout`); reads and writes settings (`settings`) |
| [`scripts/ws-group.sh`](scripts/ws-group.sh) | Shows a whole workspace set, one per monitor |
| [`scripts/switch.sh`](scripts/switch.sh) | Switches AeroSpace between the extras and its own config |
| [`swift/app/`](swift/app) | **AeroSpace Extras**: the profile manager, the setup window and the Settings window |
| [`swift/tools/MonitorWatch.swift`](swift/tools/MonitorWatch.swift) | Re-renders the config when monitors, the template or settings change |
| [`swift/tools/FfmGuard.swift`](swift/tools/FfmGuard.swift) | Pauses focus-follows-mouse during permission dialogs |
| [`swift/tools/Shortcuts.swift`](swift/tools/Shortcuts.swift) | The <kbd>⌥⌘?</kbd> shortcut popup |
