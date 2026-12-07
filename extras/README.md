# AeroSpace extras

Additions to [AeroSpace](../README.md), packaged so that one checkout of this
repo sets up the same window management on every Mac. Anything that differs
between machines, such as which monitors are plugged in or a gap you want
bigger on a laptop, lives in a small settings file on that machine, outside the
repo.

## What you get

- **Workspace sets across monitors.** Workspaces come in sets, one workspace
  per connected monitor. With three monitors, A gets 1, 4, 7…, B gets 2, 5, 8…
  and C gets 3, 6, 9…. Unplug one and the sets shrink to two wide on their own.
  <kbd>⌥⌘⌃</kbd> + <kbd>1</kbd>…<kbd>9</kbd> shows the whole set holding that
  workspace on every monitor at once.
- **Workspace profiles.** Save the windows on some workspaces as a named profile
  and reopen it later, including Ghostty windows in their working directories
  and browser tabs (Safari, Brave, Chrome, Edge, Vivaldi). Each profile gets a
  Spotlight launcher called `Workspace <name>`. `Workspace.app` creates, opens
  and removes profiles.
- **Shortcut cheat sheet.** <kbd>⌥⌘?</kbd> pops up every binding, read from the
  running config so it is never out of date.
- **Focus-follows-mouse guard.** If you turn focus-follows-mouse on, `ffm-guard`
  pauses it while a macOS permission dialog is up, so hovering does not bury the
  dialog behind a tiled window.

## Install

You need macOS 13 or later, [AeroSpace](https://nikitabobko.github.io/AeroSpace/guide#installation),
the Xcode Command Line Tools (`xcode-select --install`) and `python3` (the one
that comes with macOS is fine).

```sh
git clone <this repo>
cd AeroSpace/extras
./install.sh
```

Then, optionally, create this machine's settings (see below). To update a
machine later, run `git pull && ./install.sh`.

`install.sh` runs these steps; name any of them to run only those, e.g.
`./install.sh config`:

| Step     | What it does |
| -------- | ------------ |
| `link`   | Links `workflow.py` and `ws-group.sh` into `~/.config/aerospace` |
| `config` | Renders `~/.config/aerospace/aerospace.toml` from the shared template and this machine's settings |
| `tools`  | Builds `ffm-guard`, `monitor-watch` and `shortcuts` into `~/.config/aerospace/bin` |
| `app`    | Builds `~/Applications/Workspace.app` |
| `agents` | Starts `ffm-guard` and `monitor-watch` now and at every login |

It never deletes anything it did not make: an existing `workflow.py`,
`ws-group.sh` or hand-written `aerospace.toml` is moved to
`~/.config/aerospace/backup/<date-time>/` first.

## Settings for this machine

Each machine can have a `~/.config/aerospace/settings.json`. It is optional:
without it, monitors are ordered by AeroSpace's monitor id and the shared
config is used as is. [`config/settings.example.json`](config/settings.example.json)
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

Changes apply within two seconds: `monitor-watch` notices the edit,
re-renders `aerospace.toml` and AeroSpace reloads it. Overridden lines are
marked `# from settings.json` in the rendered file. To preview the result
without applying it, run:

```sh
~/.config/aerospace/workflow.py monitor-layout --dry-run
```

If a setting would make the config invalid, nothing is written and the reason
goes to `~/.config/aerospace/monitor-watch.log`. (That check needs Python 3.11
or later, such as Homebrew's `python3`. With the older Python that comes with
macOS, AeroSpace reports the error itself when it reloads.)

## Changing the shared config

Edit [`config/aerospace.toml`](config/aerospace.toml). It applies to every
machine on its next `git pull`, and on this one within two seconds. Do not
edit `~/.config/aerospace/aerospace.toml`: it is rendered from the template
and is overwritten whenever the template, `settings.json` or the monitors
change.

## Workspace profiles from the command line

`Workspace.app` covers the everyday cases. `workflow.py` does the same from a
terminal, and more:

```sh
~/.config/aerospace/workflow.py save NAME --visible   # save what is on screen now
~/.config/aerospace/workflow.py restore NAME
~/.config/aerospace/workflow.py list
~/.config/aerospace/workflow.py --help                # every command and option
```

Profiles are saved per machine in `~/.config/aerospace/workflows/` and are not
part of the repo, since they record window titles, folders and open tabs.

## Where things go

| Path | What it is | In the repo? |
| ---- | ---------- | ------------ |
| `extras/config/aerospace.toml` | Shared AeroSpace config (template) | yes |
| `extras/scripts/`, `extras/swift/` | Source of every tool | yes |
| `~/.config/aerospace/aerospace.toml` | Rendered config AeroSpace reads | no |
| `~/.config/aerospace/settings.json` | This machine's settings | no |
| `~/.config/aerospace/workflows/` | Saved profiles | no |
| `~/.config/aerospace/bin/` | Built `ffm-guard`, `monitor-watch`, `shortcuts` | no |
| `~/.config/aerospace/*.log` | Logs from each tool | no |
| `~/Applications/Workspace.app`, `~/Applications/Workspace *.app` | Profile manager and launchers | no |
| `~/Library/LaunchAgents/local.aerospace.*.plist` | Starts the background tools at login | no |

### Source

| File | Purpose |
| ---- | ------- |
| [`scripts/workflow.py`](scripts/workflow.py) | Saves and restores profiles; renders `aerospace.toml` (`monitor-layout`) |
| [`scripts/ws-group.sh`](scripts/ws-group.sh) | Shows a whole workspace set, one per monitor |
| [`swift/MonitorWatch.swift`](swift/MonitorWatch.swift) | Re-renders the config when monitors, the template or settings change |
| [`swift/FfmGuard.swift`](swift/FfmGuard.swift) | Pauses focus-follows-mouse during permission dialogs |
| [`swift/Shortcuts.swift`](swift/Shortcuts.swift) | The <kbd>⌥⌘?</kbd> shortcut popup |
| [`swift/WorkspaceApp.swift`](swift/WorkspaceApp.swift) | `Workspace.app`, the profile manager |
