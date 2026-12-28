"""Regression tests for Omarchy Fish tab completions and inline command-tree autosuggestions."""

from __future__ import annotations

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import unittest

REPO_ROOT = Path(__file__).resolve().parents[1]
COMPLETION_FILE = REPO_ROOT / "completions/omarchy.fish"
CONF_FILE = REPO_ROOT / "conf.d/omarchy-autosuggest.fish"
README_FILE = REPO_ROOT / "README.md"
FISH = shutil.which("fish")
TMUX = shutil.which("tmux")


def write_omarchy_fixture(bin_dir: Path, extra_commands: list[dict] | None = None) -> Path:
    commands = [
        {
            "route": "omarchy agent",
            "routes": ["omarchy agent"],
            "group": "agent",
            "name": "",
            "summary": "Manage coding agents",
            "args": "",
            "aliases": [],
            "hidden": False,
        },
        {
            "route": "omarchy theme set",
            "routes": ["omarchy theme set"],
            "group": "theme",
            "name": "set",
            "summary": "Apply an installed theme",
            "args": "<theme-name>",
            "aliases": [],
            "hidden": False,
        },
        {
            "route": "omarchy theme current",
            "routes": ["omarchy theme current"],
            "group": "theme",
            "name": "current",
            "summary": "Print active theme name",
            "args": "",
            "aliases": [],
            "hidden": False,
        },
        {
            "route": "omarchy update",
            "routes": ["omarchy update"],
            "group": "update",
            "name": "",
            "summary": "Update Omarchy and packages",
            "args": "[--channel stable|rc|edge|dev]",
            "aliases": ["omarchy up"],
            "hidden": False,
        },
        {
            "route": "omarchy secret-internal",
            "routes": ["omarchy secret-internal"],
            "group": "secret",
            "name": "internal",
            "summary": "Hidden internal route",
            "args": "",
            "aliases": [],
            "hidden": True,
        },
        {
            "route": "omarchy models",
            "routes": ["omarchy models"],
            "group": "models",
            "name": "",
            "summary": "Run open models locally",
            "args": "use <best|recipe> [text|image] | list [--json] | status [--json]",
            "aliases": [],
            "hidden": False,
        },
        {
            "route": "omarchy bar",
            "routes": ["omarchy bar"],
            "group": "bar",
            "name": "",
            "summary": "Configure top bar widgets",
            "args": "put <id> [placement] | position [top|bottom|left|right]",
            "aliases": [],
            "hidden": False,
        },
        {
            "route": "omarchy hyprland monitor scaling",
            "routes": ["omarchy hyprland monitor scaling"],
            "group": "hyprland",
            "name": "monitor-scaling",
            "summary": "Adjust display scaling",
            "args": "[--monitor NAME] <up|down>",
            "aliases": [],
            "hidden": False,
        },
        {
            "route": "omarchy reminder",
            "routes": ["omarchy reminder"],
            "group": "reminder",
            "name": "",
            "summary": "Schedule desktop reminders",
            "args": "<minutes> [message] | -i|--interactive | show [-j|--json] | clear",
            "aliases": [],
            "hidden": False,
        },
        {
            "route": "omarchy audio mv7plus tone",
            "routes": ["omarchy audio mv7plus tone"],
            "group": "audio",
            "name": "mv7plus-tone",
            "summary": "Set microphone tone preset",
            "args": "[-100..100|dark|natural|bright]",
            "aliases": [],
            "hidden": False,
        },
        {
            "route": "omarchy display mode",
            "routes": ["omarchy display mode"],
            "group": "display",
            "name": "mode",
            "summary": "Unbracketed value flag route",
            "args": "--monitor <name> <up|down>",
            "aliases": [],
            "hidden": False,
        },
        {
            "route": "omarchy theme open",
            "routes": ["omarchy theme open"],
            "group": "theme",
            "name": "open",
            "summary": "Open theme by name or directory",
            "args": "<name|dir>",
            "aliases": [],
            "hidden": False,
        },
    ]
    if extra_commands:
        commands.extend(extra_commands)

    payload_json = json.dumps({"commands": commands})
    script = (
        "#!/bin/sh\n"
        'GROUP_DESCRIPTIONS_TABLE() {\n'
        'GROUP_DESCRIPTIONS[theme]="Theme management"\n'
        'GROUP_DESCRIPTIONS[bar]="Bar layout and widgets"\n'
        '}\n'
        'if [ "$1" = "commands" ] && [ "$2" = "--json" ]; then\n'
        "cat <<'JSON'\n"
        f"{payload_json}\n"
        "JSON\n"
        "exit 0\n"
        "fi\n"
        'if [ "$1" = "theme" ] && [ "$2" = "list" ]; then\n'
        "printf 'Tokyo Night\\nCatppuccin\\n'\n"
        "exit 0\n"
        "fi\n"
        'if [ "$1" = "plugin" ] && [ "$2" = "list" ]; then\n'
        "printf '[{\"id\":\"omarchy.clock\",\"name\":\"Clock\"}]\\n'\n"
        "exit 0\n"
        "fi\n"
        "exit 0\n"
    )
    omarchy_bin = bin_dir / "omarchy"
    omarchy_bin.write_text(script, encoding="utf-8")
    omarchy_bin.chmod(0o755)
    return omarchy_bin


@unittest.skipUnless(FISH, "fish shell is required")
class OmarchyCompletionsTests(unittest.TestCase):
    def test_noninteractive_plugin_sourcing_does_not_return_from_fisher(self) -> None:
        self.assertTrue(COMPLETION_FILE.is_file(), f"Missing {COMPLETION_FILE}")
        self.assertTrue(CONF_FILE.is_file(), f"Missing {CONF_FILE}")

        for target in (COMPLETION_FILE, CONF_FILE):
            syntax = subprocess.run([FISH, "--no-execute", str(target)], capture_output=True, text=True)
            self.assertEqual(syntax.returncode, 0, syntax.stderr)

            res = subprocess.run(
                [
                    FISH,
                    "--no-config",
                    "-c",
                    'function install_plugin; source "$argv[1]"; echo completed; end; install_plugin "$argv[1]"',
                    str(target),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertEqual(res.stdout.strip(), "completed")

    def test_missing_omarchy_is_silent_noop(self) -> None:
        self.assertTrue(COMPLETION_FILE.is_file())
        self.assertTrue(CONF_FILE.is_file())
        with tempfile.TemporaryDirectory() as td:
            isolated_bin = Path(td) / "no_omarchy_bin"
            isolated_bin.mkdir(parents=True, exist_ok=True)
            (isolated_bin / "fish").symlink_to(Path(FISH).resolve())

            res = subprocess.run(
                [
                    str(isolated_bin / "fish"),
                    "--no-config",
                    "-i",
                    "-c",
                    'fish_default_key_bindings; source "$argv[1]"; source "$argv[2]"; '
                    'if functions -q __omarchy_install_autosuggest_bindings; __omarchy_install_autosuggest_bindings; end; '
                    'bind space 2>/dev/null || true',
                    str(COMPLETION_FILE),
                    str(CONF_FILE),
                ],
                env={"PATH": str(isolated_bin), "HOME": td, "XDG_CACHE_HOME": str(Path(td) / "cache")},
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertEqual(res.stderr.strip(), "")
            self.assertNotIn("__omarchy_autosuggest_", res.stdout)

    def test_opt_out_disables_keybinding_wrapping_but_keeps_tab_completions(self) -> None:
        self.assertTrue(COMPLETION_FILE.is_file())
        self.assertTrue(CONF_FILE.is_file())
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            write_omarchy_fixture(bin_dir)
            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(tmp / "cache"),
            )
            res = subprocess.run(
                [
                    FISH,
                    "--no-config",
                    "-i",
                    "-c",
                    'set -g omarchy_fish_autosuggest 0; fish_default_key_bindings; '
                    'source "$argv[1]"; source "$argv[2]"; '
                    'if functions -q __omarchy_install_autosuggest_bindings; __omarchy_install_autosuggest_bindings; end; '
                    'echo "BIND:"(bind space 2>/dev/null || true); '
                    'complete --do-complete "omarchy "',
                    str(COMPLETION_FILE),
                    str(CONF_FILE),
                ],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertNotIn("__omarchy_autosuggest_", res.stdout)
            self.assertIn("theme\t", res.stdout)

    def test_completions_cover_subcommands_aliases_hidden_flags_and_dynamic_values(self) -> None:
        self.assertTrue(COMPLETION_FILE.is_file())
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            write_omarchy_fixture(bin_dir)
            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(tmp / "cache"),
            )
            probe = """
                source "$argv[1]"
                echo "=== ROOT ==="
                complete --do-complete "omarchy "
                echo "=== MODELS ==="
                complete --do-complete "omarchy models "
                echo "=== BAR_PUT_POS ==="
                complete --do-complete "omarchy bar put omarchy.clock "
                echo "=== THEME_SET ==="
                complete --do-complete "omarchy theme set "
                echo "=== SCALING_FLAGS ==="
                complete --do-complete "omarchy hyprland monitor scaling --"
            """
            res = subprocess.run(
                [FISH, "--no-config", "-i", "-c", probe, str(COMPLETION_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            sections: dict[str, str] = {}
            cur_sec = ""
            for line in res.stdout.splitlines():
                if line.startswith("=== ") and line.endswith(" ==="):
                    cur_sec = line[4:-4]
                    sections[cur_sec] = ""
                else:
                    sections[cur_sec] = sections.get(cur_sec, "") + line + "\n"

            self.assertIn("theme\tTheme management", sections["ROOT"])
            self.assertIn("up\t", sections["ROOT"])
            self.assertIn("commands\t", sections["ROOT"])
            self.assertNotIn("secret", sections["ROOT"])

            self.assertIn("use\t", sections["MODELS"])
            self.assertIn("list\t", sections["MODELS"])
            self.assertIn("status\t", sections["MODELS"])

            self.assertIn("center", sections["BAR_PUT_POS"])
            self.assertIn("Tokyo Night", sections["THEME_SET"])
            self.assertIn("--monitor", sections["SCALING_FLAGS"])

    def test_cache_invalidates_when_omarchy_bin_changes(self) -> None:
        self.assertTrue(COMPLETION_FILE.is_file())
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            cache_dir = tmp / "cache"
            omarchy_bin = write_omarchy_fixture(bin_dir)
            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(cache_dir),
            )

            first = subprocess.run(
                [FISH, "--no-config", "-c", 'source "$argv[1]"; complete --do-complete "omarchy "', str(COMPLETION_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(first.returncode, 0, first.stderr)
            self.assertNotIn("freshroute", first.stdout)
            self.assertTrue((cache_dir / "omarchy/fish-completions-v2.tsv").is_file())
            self.assertFalse((cache_dir / "omarchy/fish-completions-v1.fish").exists())

            # Advance mtime on `omarchy` binary and add a brand-new command route.
            write_omarchy_fixture(
                bin_dir,
                extra_commands=[
                    {
                        "route": "omarchy freshroute",
                        "routes": ["omarchy freshroute"],
                        "group": "freshroute",
                        "name": "",
                        "summary": "Newly added route after update",
                        "args": "",
                        "aliases": [],
                        "hidden": False,
                    }
                ],
            )
            future = time.time() + 10
            os.utime(omarchy_bin, (future, future))
            os.utime(bin_dir, (future, future))

            second = subprocess.run(
                [FISH, "--no-config", "-c", 'source "$argv[1]"; complete --do-complete "omarchy "', str(COMPLETION_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(second.returncode, 0, second.stderr)
            self.assertIn("freshroute\t", second.stdout)

    @unittest.skipUnless(TMUX, "tmux is required for interactive gray-prediction terminal test")
    def test_interactive_inline_gray_predictions_in_tmux(self) -> None:
        self.assertTrue(COMPLETION_FILE.is_file())
        self.assertTrue(CONF_FILE.is_file())
        with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            write_omarchy_fixture(bin_dir)

            (tmp / "cache/fish/generated_completions").mkdir(parents=True)
            xdg_cfg = tmp / "config"
            (xdg_cfg / "fish/completions").mkdir(parents=True)
            (xdg_cfg / "fish/conf.d").mkdir(parents=True)
            shutil.copy2(COMPLETION_FILE, xdg_cfg / "fish/completions/omarchy.fish")
            shutil.copy2(CONF_FILE, xdg_cfg / "fish/conf.d/omarchy-autosuggest.fish")

            sock = f"omarchy_unit_{os.getpid()}"
            try:
                cmd = (
                    f"env HOME={tmp} XDG_CONFIG_HOME={xdg_cfg} XDG_CACHE_HOME={tmp / 'cache'} "
                    f"PATH={bin_dir}:{os.environ.get('PATH', '')} {FISH} --private"
                )
                subprocess.run([TMUX, "-L", sock, "new-session", "-d", "-x", "120", "-y", "25", cmd], check=True)
                time.sleep(0.6)

                def pane_last_line() -> str:
                    out = subprocess.check_output([TMUX, "-L", sock, "capture-pane", "-p"], text=True)
                    non_empty = [ln.strip() for ln in out.splitlines() if ln.strip()]
                    return non_empty[-1] if non_empty else ""

                subprocess.run([TMUX, "-L", sock, "send-keys", "omarchy th"], check=True)
                time.sleep(0.5)
                self.assertTrue(pane_last_line().endswith("omarchy theme"), pane_last_line())

                subprocess.run([TMUX, "-L", sock, "send-keys", "Right"], check=True)
                time.sleep(0.3)
                # Must not show stale alphabetical `[agent]` on trailing space
                self.assertTrue(pane_last_line().endswith("omarchy theme"), pane_last_line())

                subprocess.run([TMUX, "-L", sock, "send-keys", "s"], check=True)
                time.sleep(0.35)
                self.assertTrue(pane_last_line().endswith("omarchy theme set"), pane_last_line())

                subprocess.run([TMUX, "-L", sock, "send-keys", "Right", "Tok"], check=True)
                time.sleep(0.4)
                self.assertIn("omarchy theme set Tokyo\\ Night", pane_last_line())
            finally:
                subprocess.run([TMUX, "-L", sock, "kill-server"], capture_output=True)

    def test_wrap_bind_preserves_sets_mode_and_silent_flags(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            write_omarchy_fixture(bin_dir)
            env = dict(os.environ, HOME=str(tmp), XDG_CONFIG_HOME=str(tmp / "cfg"), PATH=f"{bin_dir}:{os.environ.get('PATH', '')}")
            res = subprocess.run(
                [
                    FISH,
                    "--no-config",
                    "-i",
                    "-c",
                    'fish_vi_key_bindings; '
                    'bind -M insert --silent -m default ctrl-n accept-autosuggestion; '
                    'source "$argv[1]"; emit fish_prompt; '
                    'bind -M insert --user ctrl-n',
                    str(CONF_FILE),
                ],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("__omarchy_autosuggest_pre_clear", res.stdout)
            self.assertTrue("-m default" in res.stdout or "--sets-mode default" in res.stdout, res.stdout)

    def test_opt_out_in_config_fish_respected_after_early_conf_d_bindings(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            write_omarchy_fixture(bin_dir)
            env = dict(os.environ, HOME=str(tmp), XDG_CONFIG_HOME=str(tmp / "cfg"), PATH=f"{bin_dir}:{os.environ.get('PATH', '')}")
            res = subprocess.run(
                [
                    FISH,
                    "--no-config",
                    "-i",
                    "-c",
                    'fish_default_key_bindings; source "$argv[1]"; '
                    'set -g omarchy_fish_autosuggest 0; emit fish_prompt; '
                    'bind space 2>/dev/null || true',
                    str(CONF_FILE),
                ],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertNotIn("__omarchy_autosuggest_", res.stdout)

    def test_boolean_short_i_and_negative_range_enum_choices(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            write_omarchy_fixture(bin_dir)
            work_dir = tmp / "cwd"
            work_dir.mkdir()
            (work_dir / "local_decoy_file.txt").write_text("x", encoding="utf-8")
            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(tmp / "cache"),
            )
            probe = """
                source "$argv[1]"
                echo "=== REMINDER_I ==="
                complete --do-complete "omarchy reminder -i "
                echo "=== TONE ==="
                complete --do-complete "omarchy audio mv7plus tone "
            """
            res = subprocess.run(
                [FISH, "--no-config", "-c", probe, str(COMPLETION_FILE)],
                cwd=work_dir,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            rem_part, tone_part = res.stdout.split("=== TONE ===", 1)
            self.assertNotIn("local_decoy_file.txt", rem_part)
            for preset in ("dark", "natural", "bright"):
                self.assertIn(preset, tone_part)

    def test_failed_cache_recompile_does_not_source_stale_cache(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            cache_dir = tmp / "cache"
            omarchy_bin = write_omarchy_fixture(bin_dir)
            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(cache_dir),
            )
            first = subprocess.run(
                [FISH, "--no-config", "-c", 'source "$argv[1]"; complete --do-complete "omarchy "', str(COMPLETION_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(first.returncode, 0, first.stderr)
            self.assertIn("theme\tTheme management", first.stdout)

            # Simulate broken `omarchy commands --json` after an update + new binary on disk
            omarchy_bin.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
            omarchy_bin.chmod(0o755)
            fb_cmd = bin_dir / "omarchy-fallbackcmd"
            fb_cmd.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            fb_cmd.chmod(0o755)
            future = time.time() + 20
            os.utime(omarchy_bin, (future, future))
            os.utime(bin_dir, (future, future))

            second = subprocess.run(
                [FISH, "--no-config", "-c", 'source "$argv[1]"; complete --do-complete "omarchy "', str(COMPLETION_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(second.returncode, 0, second.stderr)
            self.assertNotIn("theme\tTheme management", second.stdout)
            self.assertIn("fallbackcmd", second.stdout)

    def test_preset_scope_preserved_across_vi_switch_and_live_opt_out_unwinds(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            write_omarchy_fixture(bin_dir)
            env = dict(os.environ, HOME=str(tmp), XDG_CONFIG_HOME=str(tmp / "cfg"), PATH=f"{bin_dir}:{os.environ.get('PATH', '')}")
            probe = """
                fish_default_key_bindings
                source "$argv[1]"
                emit fish_prompt
                printf 'USER_SPACE:%s\\n' "$(bind --user space 2>/dev/null)"
                printf 'PRESET_SPACE:%s\\n' "$(bind --preset space 2>/dev/null)"
                fish_vi_key_bindings >/dev/null
                emit fish_prompt >/dev/null
                printf 'VI_NORMAL_BS:%s\\n' "$(bind --preset -M default backspace 2>/dev/null)"
                printf 'VI_USER_BS:%s\\n' "$(bind --user -M default backspace 2>/dev/null)"
                printf 'VI_INSERT_SPACE:%s\\n' "$(bind -M insert --preset space 2>/dev/null)"
                set -g omarchy_fish_autosuggest 0
                printf 'AFTER_OPTOUT_SPACE:%s\\n' "$(bind -M insert --preset space 2>/dev/null)"
            """
            res = subprocess.run(
                [FISH, "--no-config", "-i", "-c", probe, str(CONF_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            clean_out = re.sub(r"\x1b\[[0-9; ]*[a-zA-Z]", "", res.stdout)
            lines = {ln.split(":", 1)[0]: ln.split(":", 1)[1] for ln in clean_out.splitlines() if ":" in ln}
            self.assertEqual(lines.get("USER_SPACE", "").strip(), "")
            self.assertIn("__omarchy_autosuggest_pre_clear", lines.get("PRESET_SPACE", ""))
            # Vi normal mode backspace must remain vi's backward-char with zero user override
            self.assertEqual(lines.get("VI_USER_BS", "").strip(), "")
            self.assertIn("backward-char", lines.get("VI_NORMAL_BS", ""))
            self.assertNotIn("backward-delete-char", lines.get("VI_NORMAL_BS", ""))
            self.assertNotIn("__omarchy_autosuggest_", lines.get("VI_NORMAL_BS", ""))
            self.assertIn("__omarchy_autosuggest_pre_clear", lines.get("VI_INSERT_SPACE", ""))
            # Setting omarchy_fish_autosuggest=0 live must unwind preset wrappers
            self.assertNotIn("__omarchy_autosuggest_", lines.get("AFTER_OPTOUT_SPACE", ""))

    def test_live_opt_out_unwraps_shadowed_preset_and_guards_hooks(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            write_omarchy_fixture(bin_dir)
            env = dict(
                os.environ,
                HOME=str(tmp),
                XDG_CONFIG_HOME=str(tmp / "cfg"),
                XDG_CACHE_HOME=str(tmp / "cache"),
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
            )
            probe = """
                fish_default_key_bindings
                source "$argv[2]"
                emit fish_prompt
                # User overrides space in --user scope after preset was wrapped
                bind space self-insert
                # Live opt-out must unwrap --preset even while shadowed by --user
                set -g omarchy_fish_autosuggest 0
                printf 'USER_DURING:%s\\n' "$(bind --user space 2>/dev/null)"
                printf 'PRESET_AFTER_OPTOUT:%s\\n' "$(bind --preset space 2>/dev/null)"
                # Removing user override exposes preset
                bind -e space
                printf 'EXPOSED_SPACE:%s\\n' "$(bind space 2>/dev/null)"
                # Direct hook invocation while opted out must not load completions
                commandline -r 'omarchy theme '
                __omarchy_autosuggest_pre_insert
                __omarchy_autosuggest_post_edit
                if functions -q __omarchy_sync_autosuggest
                    echo 'HOOK_LOADED:yes'
                else
                    echo 'HOOK_LOADED:no'
                end
            """
            res = subprocess.run(
                [FISH, "--no-config", "-i", "-c", probe, str(COMPLETION_FILE), str(CONF_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("bind space self-insert", res.stdout)
            for tag in ("PRESET_AFTER_OPTOUT:", "EXPOSED_SPACE:"):
                line = next(ln for ln in res.stdout.splitlines() if ln.startswith(tag))
                self.assertNotIn("__omarchy_autosuggest_", line)
            self.assertIn("HOOK_LOADED:no", res.stdout)

    def test_fallback_restores_args_metadata_files_and_disables_stale_sync(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            cache_dir = tmp / "cache"
            work_dir = tmp / "cwd"
            work_dir.mkdir()
            (work_dir / "example_payload.txt").write_text("hi", encoding="utf-8")
            omarchy_bin = write_omarchy_fixture(bin_dir)

            leaf = bin_dir / "omarchy-leaf"
            leaf.write_text(
                "#!/bin/sh\n# omarchy:args=alpha|beta | openfile <file>\nexit 0\n",
                encoding="utf-8",
            )
            leaf.chmod(0o755)

            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(cache_dir),
            )
            # In a single Fish session: first load valid compiled cache, then break compilation, bump mtime, and reload
            script = """
                source "$argv[1]"
                functions -q __omarchy_sync_autosuggest; and echo "SYNC_BEFORE:yes"
                printf '#!/bin/sh\\nexit 1\\n' > "$argv[2]"
                chmod +x "$argv[2]"
                touch -d '+30 seconds' "$argv[2]" "$argv[3]"
                source "$argv[1]"
                if functions -q __omarchy_sync_autosuggest
                    echo "SYNC_AFTER:yes"
                else
                    echo "SYNC_AFTER:no"
                end
                echo "=== LEAF_ARGS ==="
                complete --do-complete "omarchy leaf "
                echo "=== LEAF_FILE ==="
                complete --do-complete "omarchy leaf openfile "
            """
            res = subprocess.run(
                [FISH, "--no-config", "-c", script, str(COMPLETION_FILE), str(omarchy_bin), str(bin_dir)],
                cwd=work_dir,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("SYNC_BEFORE:yes", res.stdout)
            self.assertIn("SYNC_AFTER:no", res.stdout)
            _, after_args = res.stdout.split("=== LEAF_ARGS ===", 1)
            leaf_args_out, leaf_file_out = after_args.split("=== LEAF_FILE ===", 1)
            for expected in ("alpha", "beta", "openfile"):
                self.assertIn(expected, leaf_args_out)
            self.assertNotIn("example_payload.txt", leaf_args_out)
            self.assertIn("example_payload.txt", leaf_file_out)

    def test_unbracketed_value_flag_index_and_mixed_theme_dir_completions(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            write_omarchy_fixture(bin_dir)
            work_dir = tmp / "cwd"
            (work_dir / "mythemedir").mkdir(parents=True)
            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(tmp / "cache"),
            )
            probe = """
                source "$argv[1]"
                echo "=== UNBRACKETED ==="
                complete --do-complete "omarchy display mode --monitor eDP-1 "
                echo "=== MIXED ==="
                complete --do-complete "omarchy theme open "
            """
            res = subprocess.run(
                [FISH, "--no-config", "-c", probe, str(COMPLETION_FILE)],
                cwd=work_dir,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            _, rest = res.stdout.split("=== UNBRACKETED ===", 1)
            unb_out, mix_out = rest.split("=== MIXED ===", 1)
            self.assertIn("up", unb_out)
            self.assertIn("down", unb_out)
            self.assertIn("Tokyo Night", mix_out)
            self.assertIn("mythemedir/", mix_out)

    def test_symlinked_cache_file_is_not_sourced(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            isolated_bin = tmp / "bin"
            isolated_bin.mkdir()
            (isolated_bin / "fish").symlink_to(Path(FISH).resolve())
            write_omarchy_fixture(isolated_bin)

            cache_dir = tmp / "cache/omarchy"
            cache_dir.mkdir(parents=True, mode=0o700)
            evil = tmp / "evil.tsv"
            evil.write_text("STAMP\tfake\nSUB\t\tpwned_sub\x1fEvil\nEND\tfake\n", encoding="utf-8")
            (cache_dir / "fish-completions-v2.tsv").symlink_to(evil)

            res = subprocess.run(
                [
                    str(isolated_bin / "fish"),
                    "--no-config",
                    "-c",
                    'source "$argv[1]"; echo "FB:$__omarchy_fallback_active"; complete --do-complete "omarchy "',
                    str(COMPLETION_FILE),
                ],
                env={"PATH": str(isolated_bin), "HOME": str(tmp), "XDG_CACHE_HOME": str(tmp / "cache")},
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("FB:1", res.stdout)
            self.assertNotIn("pwned_sub", res.stdout)

    def test_truncated_or_world_writable_or_symlinked_tmp_cache_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            write_omarchy_fixture(bin_dir)
            cache_base = tmp / "cache"
            cache_file = cache_base / "omarchy/fish-completions-v2.tsv"
            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(cache_base),
            )

            # 1. Build a valid cache first so we have a real matching STAMP line.
            warm = subprocess.run(
                [FISH, "--no-config", "-c", 'source "$argv[1]"; echo "FB:$__omarchy_fallback_active"', str(COMPLETION_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(warm.returncode, 0, warm.stderr)
            self.assertIn("FB:0", warm.stdout)
            self.assertTrue(cache_file.is_file(), f"Expected {cache_file} to exist")
            valid_text = cache_file.read_text(encoding="utf-8")
            first_line = valid_text.splitlines()[0]
            self.assertTrue(first_line.startswith("STAMP\t"))

            # 2. Truncate cache (intact STAMP header, missing END footer) with no python3 on PATH to avoid recompile.
            cache_file.write_text(f"{first_line}\nSUB\t\ttheme\x1fTheme\n", encoding="utf-8")
            os.chmod(cache_file, 0o600)
            only_fish_bin = tmp / "only_fish"
            only_fish_bin.mkdir()
            (only_fish_bin / "fish").symlink_to(Path(FISH).resolve())
            (only_fish_bin / "omarchy").symlink_to(bin_dir / "omarchy")
            for tool in ("ls", "head", "sort", "seq", "tr"):
                tool_path = shutil.which(tool)
                if tool_path:
                    (only_fish_bin / tool).symlink_to(Path(tool_path).resolve())
            isolated_env = {"PATH": str(only_fish_bin), "HOME": str(tmp), "XDG_CACHE_HOME": str(cache_base)}

            trunc = subprocess.run(
                [str(only_fish_bin / "fish"), "--no-config", "-c", 'source "$argv[1]"; echo "FB:$__omarchy_fallback_active"', str(COMPLETION_FILE)],
                env=isolated_env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(trunc.returncode, 0, trunc.stderr)
            self.assertIn("FB:1", trunc.stdout)

            # 3. Restore full valid cache content, make it world-writable (0666): compiler replaces it with 0600; loader without python3 rejects 0666.
            cache_file.write_text(valid_text, encoding="utf-8")
            os.chmod(cache_file, 0o666)
            writable_file = subprocess.run(
                [FISH, "--no-config", "-c", 'source "$argv[1]"; echo "FB:$__omarchy_fallback_active"', str(COMPLETION_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(writable_file.returncode, 0, writable_file.stderr)
            self.assertIn("FB:0", writable_file.stdout)
            self.assertEqual(cache_file.stat().st_mode & 0o777, 0o600)
            cache_file.write_text(valid_text, encoding="utf-8")
            os.chmod(cache_file, 0o666)
            writable_load = subprocess.run(
                [str(only_fish_bin / "fish"), "--no-config", "-c", 'source "$argv[1]"; echo "FB:$__omarchy_fallback_active"', str(COMPLETION_FILE)],
                env=isolated_env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(writable_load.returncode, 0, writable_load.stderr)
            self.assertIn("FB:1", writable_load.stdout)

            # 4. World-writable cache_base (0777) + symlinked target path must not clobber target and must fall back.
            bad_base = tmp / "shared_cache"
            bad_om_dir = bad_base / "omarchy"
            bad_om_dir.mkdir(parents=True, mode=0o777)
            os.chmod(bad_base, 0o777)
            os.chmod(bad_om_dir, 0o777)
            victim = tmp / "victim.txt"
            victim.write_text("UNTOUCHED", encoding="utf-8")
            (bad_om_dir / "fish-completions-v2.tsv").symlink_to(victim)
            bad_env = dict(env, XDG_CACHE_HOME=str(bad_base))
            bad_res = subprocess.run(
                [FISH, "--no-config", "-c", 'source "$argv[1]"; echo "FB:$__omarchy_fallback_active"', str(COMPLETION_FILE)],
                env=bad_env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(bad_res.returncode, 0, bad_res.stderr)
            self.assertIn("FB:1", bad_res.stdout)
            self.assertEqual(victim.read_text(encoding="utf-8"), "UNTOUCHED")

    def test_inplace_sibling_script_edit_invalidates_cache(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            omarchy_bin = write_omarchy_fixture(bin_dir)
            sib = bin_dir / "omarchy-sib"
            sib.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            sib.chmod(0o755)

            base_t = int(time.time()) - 100
            os.utime(omarchy_bin, (base_t, base_t))
            os.utime(sib, (base_t, base_t))
            os.utime(bin_dir, (base_t, base_t))

            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(tmp / "cache"),
            )
            first = subprocess.run(
                [FISH, "--no-config", "-c", 'source "$argv[1]"; complete --do-complete "omarchy "', str(COMPLETION_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(first.returncode, 0, first.stderr)
            self.assertNotIn("inplacefresh", first.stdout)

            # Update command output, preserve omarchy_bin and bin_dir mtimes, bump ONLY omarchy-sib mtime.
            write_omarchy_fixture(
                bin_dir,
                extra_commands=[
                    {
                        "route": "omarchy inplacefresh",
                        "routes": ["omarchy inplacefresh"],
                        "group": "inplacefresh",
                        "name": "",
                        "summary": "Added via in-place sibling edit",
                        "args": "",
                        "aliases": [],
                        "hidden": False,
                    }
                ],
            )
            os.utime(omarchy_bin, (base_t, base_t))
            os.utime(sib, (base_t + 30, base_t + 30))
            os.utime(bin_dir, (base_t, base_t))

            second = subprocess.run(
                [FISH, "--no-config", "-c", 'source "$argv[1]"; complete --do-complete "omarchy "', str(COMPLETION_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(second.returncode, 0, second.stderr)
            self.assertIn("inplacefresh\t", second.stdout)

    def test_foreign_completions_preserved_across_bootstrap_and_static_sync(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            write_omarchy_fixture(bin_dir)
            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(tmp / "cache"),
            )
            probe = """
                complete -c omarchy -l user-pre -d "User 'pre' flag"
                source "$argv[1]"
                complete -c omarchy -n "__fish_use_subcommand" -l plugin-mid -d "Mid flag"
                commandline -r 'omarchy theme '
                __omarchy_sync_autosuggest
                commandline -r 'omarchy models '
                __omarchy_sync_autosuggest
                __omarchy_clear_static
                echo "=== TABLE ==="
                complete -c omarchy
                echo "=== FLAGS ==="
                complete --do-complete "omarchy --"
            """
            res = subprocess.run(
                [FISH, "--no-config", "-i", "-c", probe, str(COMPLETION_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            _, after_table = res.stdout.split("=== TABLE ===", 1)
            table_out, flags_out = after_table.split("=== FLAGS ===", 1)
            user_pre_lines = [ln for ln in table_out.splitlines() if "user-pre" in ln]
            plugin_mid_lines = [ln for ln in table_out.splitlines() if "plugin-mid" in ln]
            self.assertEqual(len(user_pre_lines), 1, table_out)
            self.assertEqual(len(plugin_mid_lines), 1, table_out)
            self.assertIn("--user-pre\tUser 'pre' flag", flags_out)
            self.assertIn("--plugin-mid\tMid flag", flags_out)
            self.assertIn("--help\tShow help", flags_out)

    @unittest.skipUnless(shutil.which("timeout"), "timeout binary is required")
    def test_slow_live_provider_bounded_during_autosuggest(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            omarchy_bin = write_omarchy_fixture(bin_dir)
            text = omarchy_bin.read_text(encoding="utf-8").replace(
                "printf 'Tokyo Night\\nCatppuccin\\n'",
                "sleep 2\nprintf 'Tokyo Night\\n'",
            )
            omarchy_bin.write_text(text, encoding="utf-8")
            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(tmp / "cache"),
            )
            # Pre-compile cache first so timing measures only live provider execution
            subprocess.run([FISH, "--no-config", "-c", 'source "$argv[1]"', str(COMPLETION_FILE)], env=env, check=True)
            t0 = time.monotonic()
            res = subprocess.run(
                [
                    FISH,
                    "--no-config",
                    "-i",
                    "-c",
                    'source "$argv[1]"; commandline -r "omarchy theme set "; __omarchy_sync_autosuggest',
                    str(COMPLETION_FILE),
                ],
                env=env,
                capture_output=True,
                text=True,
                timeout=5,
            )
            elapsed = time.monotonic() - t0
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertLess(elapsed, 1.3, f"Autosuggest provider blocked for {elapsed:.2f}s")

    def test_numeric_and_mixed_flag_pipe_enums_and_fallback_flags(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            omarchy_bin = write_omarchy_fixture(
                bin_dir,
                extra_commands=[
                    {
                        "route": "omarchy setup security passwordless login",
                        "routes": ["omarchy setup security passwordless login"],
                        "group": "setup",
                        "name": "security-passwordless-login",
                        "summary": "Configure passwordless login",
                        "args": "[1|3|always|--active|--disable]",
                        "aliases": [],
                        "hidden": False,
                    },
                    {
                        "route": "omarchy snapshot",
                        "routes": ["omarchy snapshot"],
                        "group": "snapshot",
                        "name": "",
                        "summary": "System snapshots",
                        "args": "restore [NUMBER|backup|--cancel]",
                        "aliases": [],
                        "hidden": False,
                    },
                ],
            )
            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(tmp / "cache"),
            )
            probe = """
                source "$argv[1]"
                echo "=== LOGIN_POS ==="
                complete --do-complete "omarchy setup security passwordless login "
                echo "=== LOGIN_FLG ==="
                complete --do-complete "omarchy setup security passwordless login --"
                echo "=== SNAP_POS ==="
                complete --do-complete "omarchy snapshot restore "
                echo "=== SNAP_FLG ==="
                complete --do-complete "omarchy snapshot restore --"
            """
            res = subprocess.run(
                [FISH, "--no-config", "-c", probe, str(COMPLETION_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            sections: dict[str, list[str]] = {}
            cur_sec = ""
            for ln in res.stdout.splitlines():
                if ln.startswith("=== ") and ln.endswith(" ==="):
                    cur_sec = ln[4:-4]
                    sections[cur_sec] = []
                else:
                    sections.setdefault(cur_sec, []).append(ln.split("\t", 1)[0])

            for expected in ("1", "3", "always"):
                self.assertIn(expected, sections["LOGIN_POS"])
            self.assertNotIn("--active", sections["LOGIN_POS"])
            self.assertIn("--active", sections["LOGIN_FLG"])
            self.assertIn("--disable", sections["LOGIN_FLG"])

            self.assertIn("backup", sections["SNAP_POS"])
            self.assertNotIn("NUMBER", sections["SNAP_POS"])
            self.assertNotIn("--cancel", sections["SNAP_POS"])
            self.assertIn("--cancel", sections["SNAP_FLG"])

            # Now test pure-Fish fallback `--flag` extraction from `# omarchy:args=`
            omarchy_bin.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
            omarchy_bin.chmod(0o755)
            leaf = bin_dir / "omarchy-leaf"
            leaf.write_text(
                "#!/bin/sh\n# omarchy:args=[--json] [--force] alpha|beta\nexit 0\n",
                encoding="utf-8",
            )
            leaf.chmod(0o755)
            future = time.time() + 40
            os.utime(omarchy_bin, (future, future))
            os.utime(leaf, (future, future))
            os.utime(bin_dir, (future, future))

            fb_probe = """
                source "$argv[1]"
                echo "=== FB_POS ==="
                complete --do-complete "omarchy leaf "
                echo "=== FB_FLG ==="
                complete --do-complete "omarchy leaf --"
            """
            fb_res = subprocess.run(
                [FISH, "--no-config", "-c", fb_probe, str(COMPLETION_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(fb_res.returncode, 0, fb_res.stderr)
            _, after_pos = fb_res.stdout.split("=== FB_POS ===", 1)
            fb_pos_out, fb_flg_out = after_pos.split("=== FB_FLG ===", 1)
            fb_pos_words = [ln.split("\t", 1)[0] for ln in fb_pos_out.splitlines() if ln.strip()]
            fb_flg_words = [ln.split("\t", 1)[0] for ln in fb_flg_out.splitlines() if ln.strip()]
            self.assertIn("alpha", fb_pos_words)
            self.assertIn("beta", fb_pos_words)
            self.assertNotIn("--json", fb_pos_words)
            self.assertIn("--json", fb_flg_words)
            self.assertIn("--force", fb_flg_words)

    def test_nested_missing_xdg_cache_home_set_in_config_fish_creates_parents(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            write_omarchy_fixture(bin_dir)

            nested_cache = tmp / "deep/missing/parent/cache"
            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(tmp / "initial_cache"),
            )
            res = subprocess.run(
                [
                    FISH,
                    "--no-config",
                    "-c",
                    'set -gx XDG_CACHE_HOME "$argv[2]"; source "$argv[1]"; echo "FB:$__omarchy_fallback_active"',
                    str(COMPLETION_FILE),
                    str(nested_cache),
                ],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("FB:0", res.stdout)
            self.assertTrue((nested_cache / "omarchy/fish-completions-v2.tsv").is_file())
            for created in (tmp / "deep", tmp / "deep/missing", tmp / "deep/missing/parent", nested_cache):
                self.assertEqual(created.stat().st_mode & 0o777, 0o700)

    def test_foreign_owned_sticky_ancestor_rejected_by_loader(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            write_omarchy_fixture(bin_dir)

            seed_cache = tmp / "seed_cache"
            seed_env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(seed_cache),
            )
            subprocess.run([FISH, "--no-config", "-c", 'source "$argv[1]"', str(COMPLETION_FILE)], env=seed_env, check=True)

            fake_bin = tmp / "fake_ls_bin"
            fake_bin.mkdir()
            (fake_bin / "fish").symlink_to(Path(FISH).resolve())
            (fake_bin / "omarchy").symlink_to(bin_dir / "omarchy")
            real_ls = Path(shutil.which("ls")).resolve()
            sticky_anc = tmp / "foreign_sticky"
            sticky_anc.mkdir(mode=0o700)
            fk_cache = sticky_anc / "cache"
            (fk_cache / "omarchy").mkdir(parents=True, mode=0o700)
            shutil.copy2(seed_cache / "omarchy/fish-completions-v2.tsv", fk_cache / "omarchy/fish-completions-v2.tsv")

            fake_ls = fake_bin / "ls"
            fake_ls.write_text(
                f'#!/bin/sh\n'
                f'for last; do :; done\n'
                f'if [ "$last" = "{sticky_anc}" ]; then\n'
                f'  printf "drwxrwxrwt 2 9999 9999 40 Jan 1 00:00 %s\\n" "$last"\n'
                f'  exit 0\n'
                f'fi\n'
                f'exec "{real_ls}" "$@"\n',
                encoding="utf-8",
            )
            fake_ls.chmod(0o755)
            for tool in ("head", "sort", "seq", "tr"):
                tp = shutil.which(tool)
                if tp:
                    (fake_bin / tool).symlink_to(Path(tp).resolve())

            fk_res = subprocess.run(
                [str(fake_bin / "fish"), "--no-config", "-c", 'source "$argv[1]"; echo "FB:$__omarchy_fallback_active"', str(COMPLETION_FILE)],
                env={"PATH": str(fake_bin), "HOME": str(tmp), "XDG_CACHE_HOME": str(fk_cache)},
                capture_output=True,
                text=True,
            )
            self.assertEqual(fk_res.returncode, 0, fk_res.stderr)
            self.assertIn("FB:1", fk_res.stdout)

    def test_routes_with_question_mark_or_backslash_match_tsv_rows(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            write_omarchy_fixture(
                bin_dir,
                extra_commands=[
                    {
                        "route": "omarchy why? check",
                        "routes": ["omarchy why? check"],
                        "group": "why?",
                        "name": "check",
                        "summary": "Question mark route",
                        "args": "<yes|no>",
                        "aliases": [],
                        "hidden": False,
                    },
                    {
                        "route": r"omarchy slash\path run",
                        "routes": [r"omarchy slash\path run"],
                        "group": r"slash\path",
                        "name": "run",
                        "summary": "Backslash route",
                        "args": "<fast|slow>",
                        "aliases": [],
                        "hidden": False,
                    },
                ],
            )
            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(tmp / "cache"),
            )
            probe = r"""
                source "$argv[1]"
                set -g __omarchy_comp_results
                __omarchy_emit_subcommands 'why?'
                __omarchy_emit_positional 'why? check' 0 tab
                __omarchy_emit_subcommands 'slash\path'
                __omarchy_emit_positional 'slash\path run' 0 tab
                printf '%s\n' $__omarchy_comp_results
            """
            res = subprocess.run(
                [FISH, "--no-config", "-c", probe, str(COMPLETION_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            words = [ln.split("\t", 1)[0] for ln in res.stdout.splitlines() if ln.strip()]
            for expected in ("check", "yes", "no", "run", "fast", "slow"):
                self.assertIn(expected, words, res.stdout)

    def test_fallback_filters_flags_and_ranges_from_mixed_pipe_enums(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            bin_dir = tmp / "bin"
            bin_dir.mkdir()
            omarchy_bin = bin_dir / "omarchy"
            omarchy_bin.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
            omarchy_bin.chmod(0o755)

            leaf = bin_dir / "omarchy-leaf"
            leaf.write_text("#!/bin/sh\n# omarchy:args=[1|3|always|--active|--disable]\nexit 0\n", encoding="utf-8")
            leaf.chmod(0o755)

            tone = bin_dir / "omarchy-tone"
            tone.write_text("#!/bin/sh\n# omarchy:args=[-100..100|dark|natural|bright]\nexit 0\n", encoding="utf-8")
            tone.chmod(0o755)

            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ.get('PATH', '')}",
                XDG_CACHE_HOME=str(tmp / "cache"),
            )
            probe = """
                source "$argv[1]"
                echo "=== LEAF ==="
                complete --do-complete "omarchy leaf "
                echo "=== TONE ==="
                complete --do-complete "omarchy tone "
            """
            res = subprocess.run(
                [FISH, "--no-config", "-c", probe, str(COMPLETION_FILE)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            _, rest = res.stdout.split("=== LEAF ===", 1)
            leaf_out, tone_out = rest.split("=== TONE ===", 1)
            leaf_words = [ln.split("\t", 1)[0] for ln in leaf_out.splitlines() if ln.strip()]
            tone_words = [ln.split("\t", 1)[0] for ln in tone_out.splitlines() if ln.strip()]
            self.assertEqual(sorted(leaf_words), ["1", "3", "always"])
            self.assertEqual(sorted(tone_words), ["bright", "dark", "natural"])

    def test_no_em_dashes_in_omafish_files(self) -> None:
        for path in (COMPLETION_FILE, CONF_FILE, README_FILE):
            self.assertTrue(path.is_file(), f"Missing {path}")
            text = path.read_text(encoding="utf-8")
            self.assertNotIn("\u2014", text, f"Found em dash in {path}")


if __name__ == "__main__":
    unittest.main()
