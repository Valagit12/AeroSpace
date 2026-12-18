"""Tests for workflow.py's config rendering and settings, against a fake AeroSpace.

Run with tests/run.sh, or: python3 -m unittest discover extras/tests
Nothing here touches a real AeroSpace or ~/.config: every test gets its own
extras folder and an `aerospace` stand-in that reports made-up monitors.
"""

from __future__ import annotations

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

EXTRAS = Path(__file__).resolve().parent.parent
WORKFLOW = EXTRAS / "scripts" / "workflow.py"
TEMPLATE = EXTRAS / "config" / "aerospace.toml"

FAKE_AEROSPACE = EXTRAS / "tests" / "fake-aerospace"


def load_workflow():
    spec = importlib.util.spec_from_file_location("workflow", WORKFLOW)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


workflow = load_workflow()


def flatten(table: dict, prefix: str = "") -> dict:
    """tomllib's nested tables as read_toml's dotted keys. A table with no keys,
    like the template's empty monitor section, holds no option, so it is left out."""
    out = {}
    for key, value in table.items():
        path = f"{prefix}.{key}" if prefix else key
        if isinstance(value, dict):
            out.update(flatten(value, path))
        else:
            out[path] = value
    return out


class ReadToml(unittest.TestCase):
    def test_template_reads_like_tomllib(self):
        try:
            import tomllib
        except ImportError:
            self.skipTest("needs Python 3.11+ to compare against tomllib")
        text = TEMPLATE.read_text()
        self.assertEqual(workflow.read_toml(text), flatten(tomllib.loads(text)))

    def test_values(self):
        values = workflow.read_toml(textwrap.dedent("""\
            a = "q\\"uote \\u00e9 # not a comment"  # a comment
            b = 'literal # too'
            c = [1, -2.5, 1_000, true,
              "x", # comment inside a list
              { k = 'v', n.m = 2 }, ]
            [t]
            d = false
        """))
        self.assertEqual(values["a"], 'q"uote é # not a comment')
        self.assertEqual(values["b"], "literal # too")
        self.assertEqual(values["c"], [1, -2.5, 1000, True, "x", {"k": "v", "n": {"m": 2}}])
        self.assertEqual(values["t.d"], False)

    def test_rejects_what_aerospace_would(self):
        for text in [
            "a = 1\na = 2\n",
            "[g]\n[g]\n",
            "g = 5\n[g]\nx = 1\n",
            "a = 'open\n",
            "a = [1, 2\nb = 3\n",
            "a = 1 2\n",
            "not toml\n",
        ]:
            with self.subTest(text=text), self.assertRaises(ValueError):
                workflow.read_toml(text)


class Overrides(unittest.TestCase):
    base = textwrap.dedent("""\
        accordion-padding = 30
        focus-follows-mouse.enabled = false
        on-window-detected = [
          { if = 'x', run = 'y' },
        ]

        [gaps]
        outer.top = 2

        [mode.main.binding]
        alt-1 = 'workspace 1'
        alt-2 = 'workspace 2'
    """)

    def apply(self, overrides: dict) -> dict:
        return workflow.read_toml(workflow.apply_overrides(self.base, overrides))

    def test_changes_existing_keys(self):
        values = self.apply({"accordion-padding": 50, "gaps.outer.top": 8, "focus-follows-mouse.enabled": True})
        self.assertEqual((values["accordion-padding"], values["gaps.outer.top"], values["focus-follows-mouse.enabled"]), (50, 8, True))

    def test_replaces_a_value_over_several_lines(self):
        values = self.apply({"on-window-detected": []})
        self.assertEqual(values["on-window-detected"], [])
        self.assertEqual(values["gaps.outer.top"], 2)

    def test_adds_keys_to_the_right_table(self):
        values = self.apply({"mode.main.binding.alt-3": ["workspace 3", "mode main"], "gaps.inner.vertical": 4})
        self.assertEqual(values["mode.main.binding.alt-3"], ["workspace 3", "mode main"])
        self.assertEqual(values["gaps.inner.vertical"], 4)

    def test_adds_new_tables(self):
        values = self.apply({"mode.resize.binding.esc": "mode main", "mode.resize.binding.h": "resize width -50"})
        self.assertEqual(values["mode.resize.binding.esc"], "mode main")
        self.assertEqual(values["mode.resize.binding.h"], "resize width -50")

    def test_null_removes(self):
        values = self.apply({"mode.main.binding.alt-2": None, "not.there": None})
        self.assertNotIn("mode.main.binding.alt-2", values)
        self.assertIn("mode.main.binding.alt-1", values)

    def test_strings_are_escaped(self):
        values = self.apply({"mode.main.binding.alt-4": 'exec-and-forget open -a "Some App" \\ é'})
        self.assertEqual(values["mode.main.binding.alt-4"], 'exec-and-forget open -a "Some App" \\ é')


class Cli(unittest.TestCase):
    """workflow.py run as the app and monitor-watch run it."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        root = Path(self.temp.name)
        self.kit = root / "kit"
        self.kit.mkdir()
        self.reloads = root / "reloads"
        self.env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": str(root),
            "AEROSPACE_EXTRAS_DIR": str(self.kit),
            "AEROSPACE_BIN": str(FAKE_AEROSPACE),
            "FAKE_MONITORS": "Laptop\nLeft\nRight",
            "FAKE_LOG": str(self.reloads),
        }

    def tearDown(self):
        self.temp.cleanup()

    def run_workflow(self, *args: str, stdin: str | None = None, check: bool = True, **env: str | None):
        environment = {**self.env, **{k: v for k, v in env.items() if v is not None}}
        for name, value in env.items():
            if value is None:
                environment.pop(name, None)
        result = subprocess.run(
            [sys.executable, "-I", str(WORKFLOW), *args],
            input=stdin, text=True, capture_output=True, env=environment,
        )
        if check and result.returncode != 0:
            self.fail(f"workflow.py {' '.join(args)} failed: {result.stderr}")
        return result

    def settings_set(self, settings: dict, **env):
        return self.run_workflow("settings", "set", stdin=json.dumps(settings), **env)

    def rendered(self) -> dict:
        return workflow.read_toml((self.kit / "aerospace.toml").read_text())

    def test_monitor_order_decides_the_sets(self):
        self.settings_set({"monitor_order": ["Right", "Left"]})
        values = self.rendered()
        # Listed monitors first, in order, then the rest in AeroSpace's order.
        self.assertEqual([values[f"workspace-to-monitor-force-assignment.{n}"][0] for n in "1234"], ["Right", "Left", "Laptop", "Right"])

    def test_settings_show(self):
        self.settings_set({"aerospace": {"gaps.outer.top": 9}})
        shown = json.loads(self.run_workflow("settings", "show").stdout)
        self.assertEqual(shown["settings"], {"aerospace": {"gaps.outer.top": 9}})
        self.assertEqual(shown["shared"]["gaps.outer.top"], 2)
        self.assertEqual(shown["connected_monitors"], ["Laptop", "Left", "Right"])
        self.assertTrue(shown["aerospace_running"])
        self.assertFalse(shown["active"])

    def test_bad_settings_are_refused_and_nothing_changes(self):
        self.settings_set({"aerospace": {"gaps.outer.top": 9}})
        before = (self.kit / "settings.json").read_text(), (self.kit / "aerospace.toml").read_text()
        result = self.run_workflow("settings", "set", stdin=json.dumps({"aerospace": {"gaps": 5}}), check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("would break aerospace.toml", result.stderr)
        self.assertEqual(before, ((self.kit / "settings.json").read_text(), (self.kit / "aerospace.toml").read_text()))

    def test_other_keys_in_settings_json_survive(self):
        (self.kit / "settings.json").write_text('{"note": "mine", "monitor_order": ["Left"]}')
        self.settings_set({"monitor_order": [], "aerospace": {"accordion-padding": 40}})
        self.assertEqual(json.loads((self.kit / "settings.json").read_text()), {"note": "mine", "aerospace": {"accordion-padding": 40}})

    def test_says_plainly_that_aerospace_is_not_running(self):
        result = self.run_workflow("state", check=False, FAKE_MONITORS=None)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("AeroSpace isn't running", result.stderr)
        self.assertNotIn("Command failed", result.stderr)

    def test_saves_without_aerospace_running(self):
        reply = json.loads(self.settings_set({"aerospace": {"accordion-padding": 40}}, FAKE_MONITORS=None).stdout)
        self.assertIn("apply when it starts", reply["message"])
        self.assertTrue((self.kit / "settings.json").exists())

    def test_reloads_only_an_aerospace_running_this_config(self):
        self.settings_set({"aerospace": {"accordion-padding": 40}})
        self.assertFalse(self.reloads.exists(), "reloaded an AeroSpace running another config")
        reply = json.loads(self.settings_set(
            {"aerospace": {"accordion-padding": 41}}, FAKE_CONFIG_PATH=str(self.kit / "aerospace.toml")
        ).stdout)
        self.assertEqual(reply["message"], "Saved and applied.")
        self.assertTrue(self.reloads.exists())

    def test_render_is_idempotent(self):
        first = self.run_workflow("monitor-layout", "--no-show").stdout
        second = self.run_workflow("monitor-layout", "--no-show").stdout
        self.assertIn("Workspace sets are now 3 wide", first)
        self.assertIn("already matches", second)

    def test_never_writes_into_the_template(self):
        (self.kit / "aerospace.toml").symlink_to(TEMPLATE)
        before = TEMPLATE.read_text()
        self.run_workflow("monitor-layout", "--no-show")
        self.assertFalse((self.kit / "aerospace.toml").is_symlink())
        self.assertEqual(TEMPLATE.read_text(), before)


if __name__ == "__main__":
    unittest.main()
