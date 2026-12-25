# Self-caching Fish completions and inline command-tree autosuggestions for `omarchy`.
# Compiles `omarchy commands --json` and router group descriptions into a cached
# single-dispatch Fish completion script under `$XDG_CACHE_HOME/omarchy/`,
# refreshing automatically whenever the `omarchy` binary or its directory changes.

function __omarchy_compile_cache -a omarchy_bin resolved_omarchy cache_file stamp
    set -l py_compiler '
import collections
import json
import os
from pathlib import Path
import re
import subprocess
import sys

SQ = chr(39)
DQ = chr(34)
BS = chr(92)
TAB = chr(9)
NL = chr(10)
CR = chr(13)
US = chr(31)
RS = chr(30)

KNOWN_VALUE_FLAGS = {
    "--action": "none",
    "--after": "none",
    "--agent": "agents",
    "--app-id": "none",
    "--app-name": "none",
    "--channel": "choices:stable|rc|edge|dev",
    "--codepoint": "none",
    "--config": "files",
    "--dir": "dirs",
    "--directory": "dirs",
    "--dns": "none",
    "--except": "agents",
    "--exec": "none",
    "--font": "files",
    "--gateway": "none",
    "--image": "files",
    "--initramfs": "files",
    "--keys": "none",
    "--language": "languages",
    "--local-model": "none",
    "--monitor": "monitors",
    "--out": "files",
    "--prefer": "kernels",
    "--prompt": "none",
    "--prompt-file": "files",
    "--provider": "choices:fireworks|openrouter|deepseek|minimax|synthetic|zai",
    "--reauth": "none",
    "--session": "none",
    "--set": "none",
    "--size": "none",
    "--theme": "themes",
    "--timeout": "none",
    "-g": "none",
    "-i": "none",
    "-n": "none",
    "-r": "none",
    "-t": "none",
    "-u": "choices:low|normal|critical",
}

AGENT_HARNESS_CHOICES = [
    "agy", "amp", "claude", "codex", "copilot", "crush", "cursor",
    "cursor-agent", "deepseek", "devin", "dsh", "fireworks", "freebuff",
    "grok", "hermes", "kilo", "kimi", "local", "mcode", "minimax", "muse",
    "omp", "opencode", "openclaw", "openrouter", "ori", "pi", "qwen",
    "synthetic", "zai",
]


def load_group_descriptions(router_path):
    descs = {}
    if not router_path.is_file():
        return descs
    pat = re.compile(r"^GROUP_DESCRIPTIONS\[([a-zA-Z0-9_-]+)\]=\"([^\"]*)\"")
    for line in router_path.read_text(encoding="utf-8", errors="replace").splitlines():
        m = pat.match(line.strip())
        if m:
            descs[m.group(1)] = m.group(2)
    return descs


def load_omarchy_commands(omarchy_bin):
    out = subprocess.check_output([omarchy_bin, "commands", "--json"], text=True, timeout=3)
    data = json.loads(out)
    cmds = list(data.get("commands", []))
    cmds.append({
        "route": "omarchy commands",
        "routes": ["omarchy commands"],
        "group": "commands",
        "name": "commands",
        "summary": "List all Omarchy commands",
        "args": "[--all] [--json] [--markdown] [--check]",
        "aliases": [],
        "hidden": False,
    })
    return cmds


def split_top_level_pipes(text):
    parts = []
    cur = []
    depth_sq = 0
    depth_ang = 0
    in_quotes = False
    for ch in text:
        if ch == "\"":
            in_quotes = not in_quotes
            cur.append(ch)
        elif not in_quotes and ch == "[":
            depth_sq += 1
            cur.append(ch)
        elif not in_quotes and ch == "]":
            depth_sq = max(0, depth_sq - 1)
            cur.append(ch)
        elif not in_quotes and ch == "<":
            depth_ang += 1
            cur.append(ch)
        elif not in_quotes and ch == ">":
            depth_ang = max(0, depth_ang - 1)
            cur.append(ch)
        elif not in_quotes and depth_sq == 0 and depth_ang == 0 and ch == "|":
            parts.append("".join(cur).strip())
            cur = []
        else:
            cur.append(ch)
    tail = "".join(cur).strip()
    if tail:
        parts.append(tail)
    return parts


def unwrap_outer_branch_group(args):
    s = args.strip()
    if len(s) < 3:
        return s
    if (s[0] == "<" and s[-1] == ">") or (s[0] == "[" and s[-1] == "]"):
        open_ch, close_ch = s[0], s[-1]
        depth = 0
        for idx, ch in enumerate(s):
            if ch == open_ch:
                depth += 1
            elif ch == close_ch:
                depth -= 1
                if depth == 0 and idx != len(s) - 1:
                    return s
        inner = s[1:-1].strip()
        if "|" in inner and " " in inner:
            return inner
    return s


def tokenize_branch(branch):
    tokens = []
    cur = []
    depth_sq = 0
    depth_ang = 0
    in_quotes = False
    for ch in branch.strip():
        if ch == "\"":
            in_quotes = not in_quotes
            cur.append(ch)
        elif not in_quotes and ch == "[":
            depth_sq += 1
            cur.append(ch)
        elif not in_quotes and ch == "]":
            depth_sq = max(0, depth_sq - 1)
            cur.append(ch)
        elif not in_quotes and ch == "<":
            depth_ang += 1
            cur.append(ch)
        elif not in_quotes and ch == ">":
            depth_ang = max(0, depth_ang - 1)
            cur.append(ch)
        elif not in_quotes and depth_sq == 0 and depth_ang == 0 and ch.isspace():
            if cur:
                tokens.append("".join(cur))
                cur = []
        else:
            cur.append(ch)
    if cur:
        tokens.append("".join(cur))
    return tokens


def is_clean_choice_word(word):
    w = word.rstrip(".")
    if not w or ".." in word:
        return False
    return bool(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._+-]*", w))


def classify_placeholder(route, raw_token):
    t = raw_token.strip()
    variadic = "..." in t
    t_clean = t.rstrip(".")
    if (t_clean.startswith("[") and t_clean.endswith("]")) or (
        t_clean.startswith("<") and t_clean.endswith(">")
    ):
        inner = t_clean[1:-1].strip()
    else:
        inner = t_clean

    inner_no_dots = inner.rstrip(".")

    if "|" in inner_no_dots and "--" not in inner_no_dots:
        parts = [p.strip().rstrip(".") for p in inner_no_dots.split("|")]
        lower_parts = [p.lower() for p in parts]
        if any(k in p for p in lower_parts for k in ("file", "dir", "path", ".html", ".png", "uri")):
            if "theme" in route or "name" in lower_parts:
                return ([], "themes_or_dirs", True, variadic)
            return ([], None, True, variadic)
        special_nums = {"0", "90", "180", "270", "2.4", "5", "6", "75", "150", "DHCP", "Cloudflare", "Google", "AliDNS", "Custom"}
        choices = [
            p for p in parts
            if (is_clean_choice_word(p) and p.upper() != p) or p in special_nums
        ]
        filtered = [c for c in choices if c not in ("account", "recipe", "control", "NUMBER")]
        if filtered:
            return (filtered, None, False, variadic)

    low = inner_no_dots.lower()

    if "theme" in low and "dir" not in low:
        return ([], "themes", False, variadic)
    if low in ("font-name", "font"):
        return ([], "fonts", False, variadic)
    if "icon-set" in low:
        return ([], "icons", False, variadic)
    if low == "kernel":
        return ([], "kernels", False, variadic)
    if low == "monitor":
        return ([], "monitors", False, variadic)
    if low == "code" and ("language" in route or "region" in route):
        return ([], "languages", False, variadic)
    if low in ("source-id", "id") and (route.startswith("plugin") or route.startswith("bar")):
        return ([], "plugins", False, variadic)
    if low == "placement":
        return (["left", "center", "right"], None, False, variadic)
    if low in ("package", "packages"):
        if any(k in route for k in ("drop", "present", "remove")):
            return ([], "installed_pkgs", False, True)
        if "aur" in route:
            return ([], None, False, True)
        return ([], "repo_pkgs", False, True)
    if route == "hook install" and low == "type":
        return ([], "hook_types", False, False)
    if route == "hook" and low == "name":
        return ([], "hook_types", False, False)
    if route == "refresh config" and "config" in low:
        return ([], "refresh_configs", False, False)
    if low in ("agent", "harness"):
        return (AGENT_HARNESS_CHOICES, None, False, variadic)
    if low == "backend" and "dictation" in route:
        return (["superwhisper", "voxtype", "hex"], None, False, variadic)
    if any(k in low for k in ("file", "path", "folder", "dir", "media", "image", "svg")):
        return ([], None, True, variadic)

    return ([], None, False, variadic)


class NodeSpec:
    def __init__(self):
        self.subcommands = {}
        self.flags = {}
        self.positional = {}
        self.variadic_from = None

    def add_subcommand(self, word, desc, overwrite=False):
        if not word or word.startswith("-"):
            return
        if overwrite or word not in self.subcommands or not self.subcommands[word]:
            self.subcommands[word] = desc

    def add_flag(self, flag, desc=""):
        if not flag.startswith("-") or flag == "--":
            return
        if flag not in self.flags or (desc and not self.flags[flag]):
            self.flags[flag] = desc

    def add_positional(self, idx, choices, provider, allow_files, variadic):
        cur_choices, cur_provs, cur_files = self.positional.get(idx, ([], set(), False))
        for ch in choices:
            if ch not in cur_choices:
                cur_choices.append(ch)
        if provider:
            cur_provs.add(provider)
        cur_files = cur_files or allow_files
        self.positional[idx] = (cur_choices, cur_provs, cur_files)
        if variadic:
            if self.variadic_from is None or idx < self.variadic_from:
                self.variadic_from = idx


def extract_flags_from_text(text, node):
    for m in re.finditer(r"(?<![a-zA-Z0-9])(--[a-zA-Z0-9][-a-zA-Z0-9]*|-[a-zA-Z0-9])\b", text):
        flag = m.group(1)
        if re.fullmatch(r"-[0-9]", flag):
            continue
        node.add_flag(flag)


def parse_single_command_tokens(route, tokens, node):
    pos_idx = 0
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        if tok == "--":
            node.add_positional(pos_idx, [], None, True, True)
            break
        is_bracketed = len(tok) >= 2 and tok[0] in "[<" and tok[-1] in "]>"
        inner = tok[1:-1].strip() if is_bracketed else tok
        if is_bracketed and re.match(r"^(--[a-zA-Z0-9]|-[a-zA-Z])", inner):
            extract_flags_from_text(inner, node)
            i += 1
            continue
        if re.match(r"^(--[a-zA-Z0-9]|-[a-zA-Z])", tok):
            extract_flags_from_text(tok, node)
            flag_name = tok.split("=", 1)[0]
            if flag_name in KNOWN_VALUE_FLAGS and "=" not in tok and i + 1 < len(tokens):
                i += 2
                continue
            i += 1
            continue
        choices, provider, allow_files, variadic = classify_placeholder(route, tok)
        node.add_positional(pos_idx, choices, provider, allow_files, variadic)
        pos_idx += 1
        i += 1


def parse_args_into_tree(base_route, args_str, nodes):
    node = nodes[base_route]
    node.add_flag("-h", "Show help")
    node.add_flag("--help", "Show help")
    if not args_str or not args_str.strip():
        return
    unwrapped = unwrap_outer_branch_group(args_str)
    for branch in split_top_level_pipes(unwrapped):
        if not branch:
            continue
        tokens = tokenize_branch(branch)
        if not tokens:
            continue
        first = tokens[0]
        if not first.startswith(("-", "[", "<", "\"")):
            kw_alts = [w.strip() for w in first.split("|") if re.fullmatch(r"[a-z][a-z0-9_-]*", w.strip())]
            if kw_alts and len(kw_alts) == len(first.split("|")):
                rest_str = " ".join(tokens[1:])
                for kw in kw_alts:
                    node.add_subcommand(kw, f"{base_route} {kw}".strip())
                    sub_route = f"{base_route} {kw}".strip() if base_route else kw
                    sub_node = nodes[sub_route]
                    sub_node.add_flag("-h", "Show help")
                    sub_node.add_flag("--help", "Show help")
                    parse_single_command_tokens(sub_route, tokens[1:], sub_node)
                    if rest_str:
                        extract_flags_from_text(rest_str, sub_node)
                continue
        extract_flags_from_text(branch, node)
        parse_single_command_tokens(base_route, tokens, node)


def fish_sq(text, keep_tab=False):
    clean = text.replace(NL, " ").replace(CR, " ")
    if not keep_tab:
        clean = clean.replace(TAB, " ")
    return SQ + clean.replace(BS, BS + BS).replace(SQ, BS + SQ) + SQ


def fish_comp_item(candidate, desc=""):
    cand_clean = candidate.replace(NL, " ").replace(CR, " ").replace(TAB, " ")
    desc_clean = desc.replace(NL, " ").replace(CR, " ").replace(TAB, " ")
    if desc_clean:
        return fish_sq(cand_clean + TAB + desc_clean, keep_tab=True)
    return fish_sq(cand_clean)


def build_fish_script(cmds, group_descs, stamp):
    nodes = collections.defaultdict(NodeSpec)
    nodes[""].add_flag("-h", "Show help")
    nodes[""].add_flag("--help", "Show help")
    nodes[""].add_flag("-v", "Show Omarchy version")
    nodes[""].add_flag("--version", "Show Omarchy version")

    direct_summaries = {}
    for cmd in cmds:
        if cmd.get("hidden"):
            continue
        summary = (cmd.get("summary") or "").strip()
        for r in cmd.get("routes") or [cmd["route"]]:
            parts = r.split()
            if not parts or parts[0] != "omarchy":
                continue
            rel = " ".join(parts[1:])
            if rel and summary:
                direct_summaries[rel] = summary

    for cmd in cmds:
        if cmd.get("hidden"):
            continue
        summary = (cmd.get("summary") or "").strip()
        args_str = (cmd.get("args") or "").strip()
        all_routes = list(cmd.get("routes") or [cmd["route"]])
        for alias in cmd.get("aliases") or []:
            if alias not in all_routes:
                all_routes.append(alias)
        for r in all_routes:
            parts = r.split()
            if not parts or parts[0] != "omarchy":
                continue
            words = parts[1:]
            for depth in range(len(words)):
                parent = " ".join(words[:depth])
                word = words[depth]
                child_path = " ".join(words[: depth + 1])
                is_leaf = depth == len(words) - 1
                if is_leaf and summary:
                    nodes[parent].add_subcommand(word, summary, overwrite=True)
                elif child_path in direct_summaries:
                    nodes[parent].add_subcommand(word, direct_summaries[child_path])
                elif depth == 0 and word in group_descs:
                    nodes[parent].add_subcommand(word, group_descs[word])
                else:
                    nodes[parent].add_subcommand(word, f"{child_path.title()} commands")
            parse_args_into_tree(" ".join(words), args_str, nodes)

    jq_plugins = ".[] | " + DQ + BS + "(.id)" + BS + "t" + BS + "(.name)" + DQ
    jq_monitors = ".[] | " + DQ + BS + "(.name)" + BS + "t" + BS + "(.description)" + DQ
    awk_langs = "NF>=2 {print $2 " + DQ + BS + "t" + DQ + " $1}"

    lines = [
        f"# omarchy-stamp: {stamp}",
        "set -g __omarchy_comp_results",
        "set -g __omarchy_flag_results",
        "set -g __omarchy_allow_files 0",
        "set -g __omarchy_static_active 0",
        f"set -g __omarchy_static_ctx {SQ}{SQ}",
        "",
        "function __omarchy_complete_themes",
        "    omarchy theme list 2>/dev/null",
        "end",
        "function __omarchy_complete_fonts",
        "    omarchy font list 2>/dev/null",
        "end",
        "function __omarchy_complete_icons",
        "    omarchy icons list 2>/dev/null",
        "end",
        "function __omarchy_complete_kernels",
        "    omarchy kernel list 2>/dev/null",
        "end",
        "function __omarchy_complete_plugins",
        "    if command -q jq",
        f"        omarchy plugin list --json 2>/dev/null | jq -r {fish_sq(jq_plugins)} 2>/dev/null",
        "    else",
        "        omarchy plugin list 2>/dev/null",
        "    end",
        "end",
        "function __omarchy_complete_languages",
        f"    omarchy language list 2>/dev/null | awk -F{fish_sq(BS + chr(116))} {fish_sq(awk_langs)}",
        "end",
        "function __omarchy_complete_monitors",
        "    if command -q hyprctl; and command -q jq",
        f"        hyprctl monitors -j 2>/dev/null | jq -r {fish_sq(jq_monitors)} 2>/dev/null",
        "    end",
        "end",
        "function __omarchy_complete_hook_types",
        f"    printf {fish_sq(chr(37) + chr(115) + BS + chr(116) + chr(37) + chr(115) + BS + chr(110))} "
        + " ".join([
            "battery-low", fish_sq("Low battery event"),
            "font-set", fish_sq("After font change"),
            "post-boot", fish_sq("After desktop startup"),
            "post-update", fish_sq("After omarchy update"),
            "pre-refresh-pacman", fish_sq("Before pacman refresh transaction"),
            "theme-set", fish_sq("After theme change"),
        ]),
        "    for d in ~/.config/omarchy/hooks/*.d",
        "        if test -d \"$d\"",
        f"            string replace -r {fish_sq(BS + chr(46) + chr(100) + chr(36))} {SQ}{SQ} -- (path basename \"$d\")",
        "        end",
        "    end",
        "end",
        "function __omarchy_complete_refresh_configs",
        "    set -l cfg_root /usr/share/omarchy/config",
        "    if set -q OMARCHY_PATH; and test -d \"$OMARCHY_PATH/config\"",
        "        set cfg_root \"$OMARCHY_PATH/config\"",
        "    end",
        "    if test -d \"$cfg_root\"",
        f"        find \"$cfg_root\" -mindepth 1 -type f -printf {fish_sq(chr(37) + chr(80) + BS + chr(110))} 2>/dev/null | sort",
        "    end",
        "end",
        "function __omarchy_complete_repo_pkgs",
        "    pacman -Slq 2>/dev/null",
        "end",
        "function __omarchy_complete_installed_pkgs",
        "    pacman -Qq 2>/dev/null",
        "end",
        "function __omarchy_run_provider -a provider mode",
        "    switch \"$provider\"",
        "        case themes",
        "            set -a __omarchy_comp_results (__omarchy_complete_themes)",
        "        case themes_or_dirs",
        "            set -a __omarchy_comp_results (__omarchy_complete_themes)",
        "            set -g __omarchy_allow_files 1",
        "        case fonts",
        "            set -a __omarchy_comp_results (__omarchy_complete_fonts)",
        "        case icons",
        "            set -a __omarchy_comp_results (__omarchy_complete_icons)",
        "        case kernels",
        "            set -a __omarchy_comp_results (__omarchy_complete_kernels)",
        "        case plugins",
        "            set -a __omarchy_comp_results (__omarchy_complete_plugins)",
        "        case languages",
        "            set -a __omarchy_comp_results (__omarchy_complete_languages)",
        "        case monitors",
        "            set -a __omarchy_comp_results (__omarchy_complete_monitors)",
        "        case hook_types",
        "            set -a __omarchy_comp_results (__omarchy_complete_hook_types)",
        "        case refresh_configs",
        "            set -a __omarchy_comp_results (__omarchy_complete_refresh_configs)",
        "        case repo_pkgs",
        "            if test \"$mode\" != autosuggest",
        "                set -a __omarchy_comp_results (__omarchy_complete_repo_pkgs)",
        "            end",
        "        case installed_pkgs",
        "            set -a __omarchy_comp_results (__omarchy_complete_installed_pkgs)",
        "        case agents",
        "            set -a __omarchy_comp_results " + " ".join(fish_sq(a) for a in AGENT_HARNESS_CHOICES),
        "        case dirs files",
        "            set -g __omarchy_allow_files 1",
        "    end",
        "end",
        "function __omarchy_flag_takes_value -a flag first_word",
        "    if test \"$flag\" = -i",
        "        test \"$first_word\" = notification -o \"$first_word\" = osd",
        "        return $status",
        "    end",
        "    switch \"$flag\"",
        "        case " + " ".join(fish_sq(k) for k in sorted(KNOWN_VALUE_FLAGS) if k != "-i"),
        "            return 0",
        f"        case {fish_sq(chr(42))}",
        "            return 1",
        "    end",
        "end",
        "function __omarchy_complete_flag_value -a flag mode",
        "    switch \"$flag\"",
    ]

    for flag, spec in sorted(KNOWN_VALUE_FLAGS.items()):
        if spec == "none":
            continue
        lines.append(f"        case {fish_sq(flag)}")
        if spec.startswith("choices:"):
            vals = spec.split(":", 1)[1].split("|")
            lines.append("            set -a __omarchy_comp_results " + " ".join(fish_sq(v) for v in vals))
        else:
            lines.append(f"            __omarchy_run_provider {fish_sq(spec)} \"$mode\"")

    lines += [
        "    end",
        "end",
        "function __omarchy_is_known_node -a route",
        "    switch \"$route\"",
    ]

    non_empty_nodes = sorted(k for k in nodes if k)
    for idx in range(0, len(non_empty_nodes), 12):
        chunk = non_empty_nodes[idx : idx + 12]
        lines.append("        case " + " ".join(fish_sq(k) for k in chunk))
        lines.append("            return 0")

    lines += [
        f"        case {fish_sq(chr(42))}",
        "            return 1",
        "    end",
        "end",
        "function __omarchy_emit_subcommands -a route",
        "    switch \"$route\"",
    ]

    for route in sorted(nodes):
        subs = nodes[route].subcommands
        if not subs:
            continue
        lines.append(f"        case {fish_sq(route)}")
        items = [fish_comp_item(w, desc) for w, desc in sorted(subs.items())]
        lines.append("            set -a __omarchy_comp_results " + " ".join(items))

    lines += [
        "    end",
        "end",
        "function __omarchy_emit_flags -a route",
        "    switch \"$route\"",
    ]

    for route in sorted(nodes):
        fl = nodes[route].flags
        if not fl:
            continue
        lines.append(f"        case {fish_sq(route)}")
        items = [fish_comp_item(f, desc) for f, desc in sorted(fl.items())]
        lines.append("            set -a __omarchy_flag_results " + " ".join(items))

    lines += [
        "    end",
        "end",
        "function __omarchy_emit_positional -a route idx mode",
        "    switch \"$route\"",
    ]

    for route in sorted(nodes):
        spec = nodes[route]
        if not spec.positional:
            continue
        lines.append(f"        case {fish_sq(route)}")
        if spec.variadic_from is not None:
            lines.append(f"            if test $idx -ge {spec.variadic_from}")
            lines.append(f"                set idx {spec.variadic_from}")
            lines.append("            end")
        lines.append("            switch $idx")
        for pos_idx in sorted(spec.positional):
            choices, providers, allow_files = spec.positional[pos_idx]
            if not choices and not providers and not allow_files:
                continue
            lines.append(f"                case {pos_idx}")
            if choices:
                lines.append("                    set -a __omarchy_comp_results " + " ".join(fish_sq(c) for c in choices))
            for prov in sorted(providers):
                lines.append(f"                    __omarchy_run_provider {fish_sq(prov)} \"$mode\"")
            if allow_files:
                lines.append("                    set -g __omarchy_allow_files 1")
        lines.append("            end")

    eq_re = "^(--[a-zA-Z0-9_-]+)="
    eq_rep_re = "^(--[a-zA-Z0-9_-]+=).*$"
    prep_fn_sq = fish_sq("__omarchy_prepare_completions")
    comp_var_sq = fish_sq("$__omarchy_comp_results")
    allow_files_cond_sq = fish_sq("test \"$__omarchy_allow_files\" = 1")
    short_flag_re_sq = fish_sq("^-[a-zA-Z0-9]$")

    lines += [
        "    end",
        "end",
        "function __omarchy_resolve_context -a mode",
        "    set -g __omarchy_comp_results",
        "    set -g __omarchy_flag_results",
        "    set -g __omarchy_allow_files 0",
        "    set -l tokens (commandline -opc)",
        "    set -l cur (commandline -ct)",
        "    set -e tokens[1]",
        "    set -l words",
        f"    set -l prev_flag {SQ}{SQ}",
        "    set -l skip_next 0",
        "    set -l seen_double_dash 0",
        "    for tok in $tokens",
        "        if test $seen_double_dash -eq 1",
        "            set -a words \"$tok\"",
        f"            set prev_flag {SQ}{SQ}",
        "            continue",
        "        end",
        f"        if test \"$tok\" = {fish_sq(chr(45) + chr(45))}",
        "            set seen_double_dash 1",
        f"            set prev_flag {SQ}{SQ}",
        "            continue",
        "        end",
        "        if test $skip_next -eq 1",
        "            set skip_next 0",
        f"            set prev_flag {SQ}{SQ}",
        "            continue",
        "        end",
        f"        if string match -q -- {fish_sq(chr(45) + chr(42))} \"$tok\"",
        f"            if string match -q -- {fish_sq(chr(42) + chr(61) + chr(42))} \"$tok\"",
        f"                set prev_flag {SQ}{SQ}",
        "            else if __omarchy_flag_takes_value \"$tok\" \"$words[1]\"",
        "                set skip_next 1",
        "                set prev_flag \"$tok\"",
        "            else",
        f"                set prev_flag {SQ}{SQ}",
        "            end",
        "        else",
        "            set -a words \"$tok\"",
        f"            set prev_flag {SQ}{SQ}",
        "        end",
        "    end",
        "    if test -n \"$prev_flag\"",
        "        __omarchy_complete_flag_value \"$prev_flag\" \"$mode\"",
        "        return 0",
        "    end",
        f"    set -l matched_route {SQ}{SQ}",
        "    set -l arg_idx 0",
        "    set -l nwords (count $words)",
        "    if test $nwords -gt 0",
        "        for len in (seq $nwords -1 1)",
        f"            set -l candidate (string join {fish_sq(chr(32))} $words[1..$len])",
        "            if __omarchy_is_known_node \"$candidate\"",
        "                set matched_route \"$candidate\"",
        "                set arg_idx (math $nwords - $len)",
        "                break",
        "            end",
        "        end",
        "        if test -z \"$matched_route\"",
        "            return 0",
        "        end",
        "    end",
        f"    if string match -qr -- {fish_sq(eq_re)} \"$cur\"",
        f"        set -l eq_parts (string split -m 1 {fish_sq(chr(61))} -- \"$cur\")",
        "        set -l f_name \"$eq_parts[1]\"",
        "        __omarchy_complete_flag_value \"$f_name\" \"$mode\"",
        "        if test (count $__omarchy_comp_results) -gt 0",
        "            set -l prefixed",
        "            for item in $__omarchy_comp_results",
        "                set -a prefixed \"$f_name=$item\"",
        "            end",
        "            set -g __omarchy_comp_results $prefixed",
        "        end",
        "        return 0",
        "    end",
        "    __omarchy_emit_flags \"$matched_route\"",
        "    if test $arg_idx -eq 0",
        "        __omarchy_emit_subcommands \"$matched_route\"",
        "    end",
        "    __omarchy_emit_positional \"$matched_route\" $arg_idx \"$mode\"",
        "    return 0",
        "end",
        "function __omarchy_clear_static",
        "    set -g __omarchy_static_active 0",
        f"    set -g __omarchy_static_ctx {SQ}{SQ}",
        "    complete -c omarchy -e",
        f"    complete -c omarchy -n {allow_files_cond_sq} -F",
        f"    complete -c omarchy -n {prep_fn_sq} -f -a {comp_var_sq}",
        "end",
        "function __omarchy_prepare_completions",
        "    if test \"$__omarchy_static_active\" = 1",
        "        __omarchy_clear_static",
        "    end",
        "    __omarchy_resolve_context tab",
        "    set -l cur (commandline -ct)",
        f"    if string match -q -- {fish_sq(chr(45) + chr(42))} \"$cur\"; and not string match -q -- {fish_sq(chr(45) + chr(45) + chr(42) + chr(61) + chr(42))} \"$cur\"",
        "        set -g __omarchy_comp_results $__omarchy_flag_results",
        "        return 0",
        "    end",
        "    if test (count $__omarchy_comp_results) -eq 0 -a $__omarchy_allow_files -eq 1",
        "        return 1",
        "    end",
        "    return 0",
        "end",
        "function __omarchy_sync_autosuggest",
        "    set -l tokens (commandline -opc)",
        "    if test (count $tokens) -eq 0; or test \"$tokens[1]\" != omarchy",
        "        if test \"$__omarchy_static_active\" = 1",
        "            __omarchy_clear_static",
        "        end",
        "        return",
        "    end",
        "    set -l cur (commandline -ct)",
        f"    set -l eq_prefix {SQ}{SQ}",
        f"    if string match -qr -- {fish_sq(eq_re)} \"$cur\"",
        f"        set eq_prefix (string replace -r {fish_sq(eq_rep_re)} {fish_sq(chr(36) + chr(49))} -- \"$cur\")",
        "    end",
        f"    set -l ctx_key (string join {BS}x1f -- $tokens)\"{BS}x1e$eq_prefix\"",
        "    if test \"$__omarchy_static_active\" = 1 -a \"$ctx_key\" = \"$__omarchy_static_ctx\"",
        "        return",
        "    end",
        "    __omarchy_clear_static",
        "    __omarchy_resolve_context autosuggest",
        "    set -g __omarchy_static_active 1",
        "    set -g __omarchy_static_ctx \"$ctx_key\"",
        "    if test (count $__omarchy_comp_results) -gt 0",
        "        set -l formatted",
        "        for item in $__omarchy_comp_results",
        f"            set -l parts (string split -m 1 {BS}t -- \"$item\")",
        "            set -l c (string escape -- \"$parts[1]\")",
        "            if set -q parts[2]; and test -n \"$parts[2]\"",
        "                set -l d (string escape -- \"$parts[2]\")",
        f"                set -a formatted \"$c{BS}{BS}t$d\"",
        "            else",
        "                set -a formatted \"$c\"",
        "            end",
        "        end",
        f"        set -l arg_str (string join {fish_sq(chr(32))} -- $formatted)",
        "        if test $__omarchy_allow_files -eq 1",
        "            complete -c omarchy -F -a \"$arg_str\"",
        "        else",
        "            complete -c omarchy -f -a \"$arg_str\"",
        "        end",
        "    else if test $__omarchy_allow_files -eq 1",
        "        complete -c omarchy -F",
        "    else",
        "        complete -c omarchy -f",
        "    end",
        "    for fitem in $__omarchy_flag_results",
        f"        set -l fparts (string split -m 1 {BS}t -- \"$fitem\")",
        "        set -l fname \"$fparts[1]\"",
        f"        set -l fdesc {SQ}{SQ}",
        "        if set -q fparts[2]",
        "            set fdesc \"$fparts[2]\"",
        "        end",
        f"        if string match -q -- {fish_sq(chr(45) + chr(45) + chr(42))} \"$fname\"",
        "            set -l lname (string sub -s 3 -- \"$fname\")",
        "            if test -n \"$lname\"",
        "                if test -n \"$fdesc\"",
        "                    complete -c omarchy -f -l \"$lname\" -d \"$fdesc\"",
        "                else",
        "                    complete -c omarchy -f -l \"$lname\"",
        "                end",
        "            end",
        f"        else if string match -qr -- {short_flag_re_sq} \"$fname\"",
        "            set -l sname (string sub -s 2 -- \"$fname\")",
        "            if test -n \"$fdesc\"",
        "                complete -c omarchy -f -s \"$sname\" -d \"$fdesc\"",
        "            else",
        "                complete -c omarchy -f -s \"$sname\"",
        "            end",
        "        end",
        "    end",
        "end",
        "__omarchy_clear_static",
        "",
    ]
    return NL.join(lines)


def main():
    omarchy_bin = sys.argv[1]
    router_path = Path(sys.argv[2])
    cache_path = Path(sys.argv[3])
    stamp = sys.argv[4]

    group_descs = load_group_descriptions(router_path)
    cmds = load_omarchy_commands(omarchy_bin)
    script = build_fish_script(cmds, group_descs, stamp)

    cache_path.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
    try:
        os.chmod(cache_path.parent, 0o700)
    except OSError:
        pass
    tmp = cache_path.with_suffix(f".tmp.{os.getpid()}")
    try:
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.write(fd, script.encode("utf-8"))
        finally:
            os.close(fd)
        os.replace(tmp, cache_path)
    except Exception:
        try:
            tmp.unlink(missing_ok=True)
        except OSError:
            pass
        raise


if __name__ == "__main__":
    main()
'
    printf '%s\n' "$py_compiler" | python3 - "$omarchy_bin" "$resolved_omarchy" "$cache_file" "$stamp" 2>/dev/null
end

function __omarchy_fallback_complete
    set -l omarchy_path (command -s omarchy 2>/dev/null); or return
    set -l bin_dir (path dirname (path resolve "$omarchy_path"))
    set -l all_words (commandline -opc)[2..-1]
    set -l words (string match -v -- '-*' $all_words)

    set -l prefix (string join - omarchy $words)
    set -l candidates
    for file in $bin_dir/$prefix-*
        test -f "$file" -a -x "$file"; or continue
        if head -n 80 "$file" 2>/dev/null | string match -q '# omarchy:hidden=true'
            continue
        end
        set -l next (path basename "$file" | string replace -- "$prefix-" '' | string replace -r -- '-.*' '')
        if test -n "$next"; and not contains -- "$next" $candidates
            set -a candidates "$next"
        end
    end
    test (count $words) -eq 0; and set -a candidates commands
    if test "$words[1]" = commands
        set -a candidates --all --json --markdown --check
    end
    if test (count $candidates) -gt 0
        printf '%s\n' $candidates
        return
    end

    for n in (seq (count $words) -1 0)
        set -l command_path "$bin_dir/"(string join - omarchy $words[1..$n])
        test $n -eq 0; and set command_path "$bin_dir/omarchy"
        test -f "$command_path" -a -x "$command_path"; or continue

        set -l header (head -n 80 "$command_path" 2>/dev/null)
        set -l spec (printf '%s\n' $header | string match -rg '^# omarchy:args=(.*)' | head -n 1)
        if test -z "$spec"
            set -l subs (printf '%s\n' $header | string match -rg '^# omarchy:subcommand=([^ ]+)')
            if test (count $subs) -gt 0
                set spec (string join ' | ' -- $subs)
            end
        end
        test -n "$spec"; or return
        set -l given (math (count $words) - $n)

        for alt in (string split ' | ' -- "$spec")
            set -l tokens (string split -n ' ' -- "$alt")
            set -l idx 1
            set -l pos_seen 0
            set -l matched 1
            while test $idx -le (count $tokens)
                set -l tok "$tokens[$idx]"
                if test $pos_seen -lt $given
                    set -l given_word "$words[(math $n + $pos_seen + 1)]"
                    set -l trimmed (string trim -c '<>[]' -- "$tok")
                    if string match -q '*|*' -- "$trimmed"
                        set -l opts (string split '|' -- "$trimmed")
                        if not contains -- "$given_word" $opts
                            set matched 0
                            break
                        end
                    else if not string match -qr '^[<\[]' -- "$tok"
                        if test "$tok" != "$given_word"
                            set matched 0
                            break
                        end
                    end
                    set pos_seen (math $pos_seen + 1)
                    set idx (math $idx + 1)
                else
                    if test $matched -eq 1
                        set -l value (string trim -c '<>[]' -- "$tok")
                        if string match -q '*|*' -- "$value"
                            string split '|' -- "$value"
                        else if not string match -qr '^[<\[]' -- "$tok"
                            echo "$tok"
                        end
                    end
                    break
                end
            end
        end
        return
    end
end

function __omarchy_is_trusted_cache -a cache_dir cache_file
    test -d "$cache_dir" -a ! -L "$cache_dir" -a -O "$cache_dir"; or return 1
    test -f "$cache_file" -a ! -L "$cache_file" -a -O "$cache_file"; or return 1
    return 0
end

function __omarchy_bootstrap_completions
    set -l omarchy_path (command -s omarchy 2>/dev/null); or return 0
    set -l resolved_omarchy (path resolve "$omarchy_path")
    set -l bin_dir (path dirname "$resolved_omarchy")
    set -l stamp "$resolved_omarchy:"(path mtime "$resolved_omarchy" 2>/dev/null)":"(path mtime "$bin_dir" 2>/dev/null)

    set -l cache_base "$XDG_CACHE_HOME"
    if test -z "$cache_base"
        set cache_base "$HOME/.cache"
    end
    set -l cache_dir "$cache_base/omarchy"
    set -l cache_file "$cache_dir/fish-completions-v1.fish"

    set -l first_line ''
    if __omarchy_is_trusted_cache "$cache_dir" "$cache_file"
        read first_line <"$cache_file"
    end

    if test "$first_line" != "# omarchy-stamp: $stamp"
        if command -q python3; and test ! -L "$cache_dir" -a ! -L "$cache_file"
            __omarchy_compile_cache "$omarchy_path" "$resolved_omarchy" "$cache_file" "$stamp"
        end
        set first_line ''
        if __omarchy_is_trusted_cache "$cache_dir" "$cache_file"
            read first_line <"$cache_file"
        end
    end

    if test "$first_line" = "# omarchy-stamp: $stamp"
        set -g __omarchy_fallback_active 0
        source "$cache_file"
    else
        set -g __omarchy_fallback_active 1
        set -g __omarchy_static_active 0
        set -g __omarchy_static_ctx ''
        functions -e __omarchy_sync_autosuggest __omarchy_clear_static __omarchy_prepare_completions
        complete -c omarchy -e
        complete -c omarchy -f -a '(__omarchy_fallback_complete)'
        complete -c omarchy -n 'test -z "$(__omarchy_fallback_complete)"' -F
    end
end

__omarchy_bootstrap_completions
