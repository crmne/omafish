# Self-caching Fish completions and inline command-tree autosuggestions for `omarchy`.
# Compiles `omarchy commands --json` and router group descriptions into a passive
# tab-delimited table under `$XDG_CACHE_HOME/omarchy/fish-completions-v2.tsv`,
# refreshing automatically whenever `omarchy` or any sibling `omarchy*` command changes.

if not set -q __omarchy_owned_completions
    set -g __omarchy_owned_completions
end
set -g __omarchy_comp_results
set -g __omarchy_flag_results
set -g __omarchy_allow_files 0
set -g __omarchy_static_active 0
set -g __omarchy_static_ctx ''
set -g __omarchy_cache_lines
set -g __omarchy_known_nodes

function __omarchy_compile_cache -a omarchy_bin resolved_omarchy cache_file stamp
    set -l py_compiler '
import collections
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile

US = "\x1f"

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


def clean_field(text):
    return (
        text.replace("\r", " ")
        .replace("\n", " ")
        .replace("\t", " ")
        .replace(US, " ")
    )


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

    if "|" in inner_no_dots:
        parts = [p.strip().rstrip(".") for p in inner_no_dots.split("|")]
        non_flag_parts = [p for p in parts if p and not p.startswith("-")]
        lower_parts = [p.lower() for p in non_flag_parts]
        if any(k in p for p in lower_parts for k in ("file", "dir", "path", ".html", ".png", "uri")):
            if "theme" in route or "name" in lower_parts:
                return ([], "themes_or_dirs", True, variadic)
            return ([], None, True, variadic)
        special_upper = {"DHCP"}
        choices = [
            p for p in non_flag_parts
            if is_clean_choice_word(p) and (not p.isupper() or p in special_upper)
        ]
        filtered = [c for c in choices if c not in ("account", "recipe", "control")]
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
        if is_bracketed and "|" in inner:
            inner_segs = [seg.strip() for seg in inner.split("|") if seg.strip()]
            if inner_segs and all(re.match(r"^(--[a-zA-Z0-9]|-[a-zA-Z])", seg) for seg in inner_segs):
                extract_flags_from_text(inner, node)
                i += 1
                continue
            extract_flags_from_text(inner, node)
        elif is_bracketed and re.match(r"^(--[a-zA-Z0-9]|-[a-zA-Z])", inner):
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


def build_tsv_payload(cmds, group_descs, stamp):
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

    clean_stamp = clean_field(stamp)
    non_empty_nodes = [clean_field(k) for k in sorted(nodes) if k]
    rows = [f"STAMP\t{clean_stamp}"]
    if non_empty_nodes:
        rows.append("NODES\t" + "\t".join(non_empty_nodes))
    else:
        rows.append("NODES")

    for route in sorted(nodes):
        r_clean = clean_field(route)
        spec = nodes[route]
        if spec.subcommands:
            items = []
            for w, desc in sorted(spec.subcommands.items()):
                wc = clean_field(w)
                dc = clean_field(desc)
                items.append(f"{wc}{US}{dc}" if dc else wc)
            rows.append(f"SUB\t{r_clean}\t" + "\t".join(items))
        if spec.flags:
            fl_items = []
            for f, desc in sorted(spec.flags.items()):
                fc = clean_field(f)
                dc = clean_field(desc)
                fl_items.append(f"{fc}{US}{dc}" if dc else fc)
            rows.append(f"FLG\t{r_clean}\t" + "\t".join(fl_items))
        if spec.variadic_from is not None:
            rows.append(f"VAR\t{r_clean}\t{spec.variadic_from}")
        for pos_idx in sorted(spec.positional):
            choices, providers, allow_files = spec.positional[pos_idx]
            if not choices and not providers and not allow_files:
                continue
            prov_csv = ",".join(clean_field(p) for p in sorted(providers))
            allow_str = "1" if allow_files else "0"
            choice_cols = "\t".join(clean_field(c) for c in choices)
            if choice_cols:
                rows.append(f"POS\t{r_clean}:{pos_idx}\t{allow_str}\t{prov_csv}\t{choice_cols}")
            else:
                rows.append(f"POS\t{r_clean}:{pos_idx}\t{allow_str}\t{prov_csv}")

    rows.append(f"END\t{clean_stamp}")
    return ("\n".join(rows) + "\n").encode("utf-8")


def ensure_trusted_cache_dir(cache_path):
    uid = os.geteuid()
    cache_dir = cache_path.parent
    cache_base = cache_dir.parent

    if cache_path.is_symlink():
        raise PermissionError("Refusing symlinked cache file")
    if cache_path.exists():
        cst = os.lstat(cache_path)
        if not stat.S_ISREG(cst.st_mode) or cst.st_uid != uid:
            raise PermissionError("Refusing non-regular or foreign cache file")

    for target in (cache_base, cache_dir):
        if target.exists() or target.is_symlink():
            st = os.lstat(target)
            if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
                raise PermissionError(f"Refusing non-directory cache path: {target}")
            if st.st_uid != uid or (st.st_mode & 0o022) != 0:
                raise PermissionError(f"Refusing untrusted cache directory: {target}")

    probe = cache_dir
    missing = []
    while not probe.exists() and not probe.is_symlink() and probe != probe.parent:
        missing.append(probe)
        probe = probe.parent

    for lex_anc in (probe, *probe.parents):
        lst = os.lstat(lex_anc)
        if stat.S_ISLNK(lst.st_mode):
            if lex_anc in (cache_base, cache_dir) or lst.st_uid not in (uid, 0):
                raise PermissionError(f"Refusing untrusted symlink ancestor: {lex_anc}")

    resolved_anc = probe.resolve()
    for anc in (resolved_anc, *resolved_anc.parents):
        ast = os.stat(anc)
        if ast.st_uid not in (uid, 0):
            raise PermissionError(f"Refusing foreign ancestor directory: {anc}")
        if (ast.st_mode & 0o022) != 0 and (ast.st_mode & stat.S_ISVTX) == 0:
            raise PermissionError(f"Refusing writable non-sticky ancestor: {anc}")

    for target in reversed(missing):
        os.mkdir(target, 0o700)
        tst = os.lstat(target)
        if stat.S_ISLNK(tst.st_mode) or not stat.S_ISDIR(tst.st_mode) or tst.st_uid != uid or (tst.st_mode & 0o022) != 0:
            raise PermissionError(f"Cache directory failed post-mkdir validation: {target}")

    for target in (cache_base, cache_dir):
        tst = os.lstat(target)
        if stat.S_ISLNK(tst.st_mode) or not stat.S_ISDIR(tst.st_mode) or tst.st_uid != uid or (tst.st_mode & 0o022) != 0:
            raise PermissionError(f"Cache directory failed validation: {target}")
    return cache_dir


def main():
    omarchy_bin = sys.argv[1]
    router_path = Path(sys.argv[2])
    cache_path = Path(sys.argv[3])
    stamp = sys.argv[4]

    cache_dir = ensure_trusted_cache_dir(cache_path)
    group_descs = load_group_descriptions(router_path)
    cmds = load_omarchy_commands(omarchy_bin)
    payload = build_tsv_payload(cmds, group_descs, stamp)

    fd, tmp_name = tempfile.mkstemp(dir=str(cache_dir), prefix=".fish-completions-v2.")
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "wb") as fh:
            fh.write(payload)
            fh.flush()
        os.replace(tmp_name, cache_path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


if __name__ == "__main__":
    main()
'
    printf '%s\n' "$py_compiler" | python3 - "$omarchy_bin" "$resolved_omarchy" "$cache_file" "$stamp" 2>/dev/null
end

function __omarchy_run_bounded -a mode
    if test "$mode" = autosuggest; and command -q timeout
        command timeout 0.2s $argv[2..-1]
    else
        $argv[2..-1]
    end
end

function __omarchy_complete_themes -a mode
    __omarchy_run_bounded "$mode" omarchy theme list 2>/dev/null
end

function __omarchy_complete_fonts -a mode
    __omarchy_run_bounded "$mode" omarchy font list 2>/dev/null
end

function __omarchy_complete_icons -a mode
    __omarchy_run_bounded "$mode" omarchy icons list 2>/dev/null
end

function __omarchy_complete_kernels -a mode
    __omarchy_run_bounded "$mode" omarchy kernel list 2>/dev/null
end

function __omarchy_complete_plugins -a mode
    if command -q jq
        __omarchy_run_bounded "$mode" omarchy plugin list --json 2>/dev/null | jq -r '.[] | "\(.id)\t\(.name)"' 2>/dev/null
    else
        __omarchy_run_bounded "$mode" omarchy plugin list 2>/dev/null
    end
end

function __omarchy_complete_languages -a mode
    __omarchy_run_bounded "$mode" omarchy language list 2>/dev/null | awk -F'\t' 'NF>=2 {print $2 "\t" $1}'
end

function __omarchy_complete_monitors -a mode
    if command -q hyprctl; and command -q jq
        __omarchy_run_bounded "$mode" hyprctl monitors -j 2>/dev/null | jq -r '.[] | "\(.name)\t\(.description)"' 2>/dev/null
    end
end

function __omarchy_complete_hook_types
    printf '%s\t%s\n' \
        battery-low 'Low battery event' \
        font-set 'After font change' \
        post-boot 'After desktop startup' \
        post-update 'After omarchy update' \
        pre-refresh-pacman 'Before pacman refresh transaction' \
        theme-set 'After theme change'
    for d in ~/.config/omarchy/hooks/*.d
        if test -d "$d"
            string replace -r '\.d$' '' -- (path basename "$d")
        end
    end
end

function __omarchy_complete_refresh_configs
    set -l cfg_root /usr/share/omarchy/config
    if set -q OMARCHY_PATH; and test -d "$OMARCHY_PATH/config"
        set cfg_root "$OMARCHY_PATH/config"
    end
    if test -d "$cfg_root"
        find "$cfg_root" -mindepth 1 -type f -printf '%P\n' 2>/dev/null | sort
    end
end

function __omarchy_complete_repo_pkgs -a mode
    __omarchy_run_bounded "$mode" pacman -Slq 2>/dev/null
end

function __omarchy_complete_installed_pkgs -a mode
    __omarchy_run_bounded "$mode" pacman -Qq 2>/dev/null
end

function __omarchy_run_provider -a provider mode
    switch "$provider"
        case themes
            set -a __omarchy_comp_results (__omarchy_complete_themes "$mode")
        case themes_or_dirs
            set -a __omarchy_comp_results (__omarchy_complete_themes "$mode")
            set -g __omarchy_allow_files 1
        case fonts
            set -a __omarchy_comp_results (__omarchy_complete_fonts "$mode")
        case icons
            set -a __omarchy_comp_results (__omarchy_complete_icons "$mode")
        case kernels
            set -a __omarchy_comp_results (__omarchy_complete_kernels "$mode")
        case plugins
            set -a __omarchy_comp_results (__omarchy_complete_plugins "$mode")
        case languages
            set -a __omarchy_comp_results (__omarchy_complete_languages "$mode")
        case monitors
            set -a __omarchy_comp_results (__omarchy_complete_monitors "$mode")
        case hook_types
            set -a __omarchy_comp_results (__omarchy_complete_hook_types)
        case refresh_configs
            set -a __omarchy_comp_results (__omarchy_complete_refresh_configs)
        case repo_pkgs
            if test "$mode" != autosuggest
                set -a __omarchy_comp_results (__omarchy_complete_repo_pkgs "$mode")
            end
        case installed_pkgs
            set -a __omarchy_comp_results (__omarchy_complete_installed_pkgs "$mode")
        case agents
            set -a __omarchy_comp_results \
                agy amp claude codex copilot crush cursor cursor-agent deepseek devin \
                dsh fireworks freebuff grok hermes kilo kimi local mcode minimax \
                muse omp opencode openclaw openrouter ori pi qwen synthetic zai
        case dirs files
            set -g __omarchy_allow_files 1
    end
end

function __omarchy_flag_takes_value -a flag first_word
    if test "$flag" = -i
        test "$first_word" = notification -o "$first_word" = osd
        return $status
    end
    switch "$flag"
        case --action --after --agent --app-id --app-name --channel --codepoint --config \
            --dir --directory --dns --except --exec --font --gateway --image --initramfs \
            --keys --language --local-model --monitor --out --prefer --prompt --prompt-file \
            --provider --reauth --session --set --size --theme --timeout -g -n -r -t -u
            return 0
        case '*'
            return 1
    end
end

function __omarchy_complete_flag_value -a flag mode
    switch "$flag"
        case --agent --except
            __omarchy_run_provider agents "$mode"
        case --channel
            set -a __omarchy_comp_results stable rc edge dev
        case --config --font --image --initramfs --out --prompt-file
            __omarchy_run_provider files "$mode"
        case --dir --directory
            __omarchy_run_provider dirs "$mode"
        case --language
            __omarchy_run_provider languages "$mode"
        case --monitor
            __omarchy_run_provider monitors "$mode"
        case --prefer
            __omarchy_run_provider kernels "$mode"
        case --provider
            set -a __omarchy_comp_results fireworks openrouter deepseek minimax synthetic zai
        case --theme
            __omarchy_run_provider themes "$mode"
        case -u
            set -a __omarchy_comp_results low normal critical
    end
end

function __omarchy_is_known_node -a route
    contains -- "$route" $__omarchy_known_nodes
end

function __omarchy_emit_subcommands -a route
    set -l esc ''
    if test -n "$route"
        set esc (string escape --style=regex -- "$route")
    end
    set -l hit (string match -r -- "^SUB\\t$esc\\t.*" $__omarchy_cache_lines)
    if test (count $hit) -gt 0
        set -l cols (string split \t -- "$hit[1]")
        if test (count $cols) -ge 3
            set -a __omarchy_comp_results (string replace \x1f \t -- $cols[3..-1])
        end
    end
end

function __omarchy_emit_flags -a route
    set -l esc ''
    if test -n "$route"
        set esc (string escape --style=regex -- "$route")
    end
    set -l hit (string match -r -- "^FLG\\t$esc\\t.*" $__omarchy_cache_lines)
    if test (count $hit) -gt 0
        set -l cols (string split \t -- "$hit[1]")
        if test (count $cols) -ge 3
            set -a __omarchy_flag_results (string replace \x1f \t -- $cols[3..-1])
        end
    end
end

function __omarchy_emit_positional -a route idx mode
    set -l esc ''
    if test -n "$route"
        set esc (string escape --style=regex -- "$route")
    end
    set -l vhit (string match -r -- "^VAR\\t$esc\\t.*" $__omarchy_cache_lines)
    if test (count $vhit) -gt 0
        set -l vcols (string split \t -- "$vhit[1]")
        if test (count $vcols) -ge 3; and test $idx -ge $vcols[3]
            set idx $vcols[3]
        end
    end
    set -l phit (string match -r -- "^POS\\t$esc:$idx\\t.*" $__omarchy_cache_lines)
    if test (count $phit) -eq 0
        return
    end
    set -l pcols (string split \t -- "$phit[1]")
    if test (count $pcols) -ge 5
        set -a __omarchy_comp_results $pcols[5..-1]
    end
    if test (count $pcols) -ge 4; and test -n "$pcols[4]"
        for prov in (string split ',' -- "$pcols[4]")
            __omarchy_run_provider "$prov" "$mode"
        end
    end
    if test (count $pcols) -ge 3; and test "$pcols[3]" = 1
        set -g __omarchy_allow_files 1
    end
end

function __omarchy_resolve_context -a mode
    set -g __omarchy_comp_results
    set -g __omarchy_flag_results
    set -g __omarchy_allow_files 0
    set -l tokens (commandline -opc)
    set -l cur (commandline -ct)
    set -e tokens[1]
    set -l words
    set -l prev_flag ''
    set -l skip_next 0
    set -l seen_double_dash 0
    for tok in $tokens
        if test $seen_double_dash -eq 1
            set -a words "$tok"
            set prev_flag ''
            continue
        end
        if test "$tok" = --
            set seen_double_dash 1
            set prev_flag ''
            continue
        end
        if test $skip_next -eq 1
            set skip_next 0
            set prev_flag ''
            continue
        end
        if string match -q -- '-*' "$tok"
            if string match -q -- '*=*' "$tok"
                set prev_flag ''
            else if __omarchy_flag_takes_value "$tok" "$words[1]"
                set skip_next 1
                set prev_flag "$tok"
            else
                set prev_flag ''
            end
        else
            set -a words "$tok"
            set prev_flag ''
        end
    end
    if test -n "$prev_flag"
        __omarchy_complete_flag_value "$prev_flag" "$mode"
        return 0
    end
    set -l matched_route ''
    set -l arg_idx 0
    set -l nwords (count $words)
    if test $nwords -gt 0
        for len in (seq $nwords -1 1)
            set -l candidate (string join ' ' $words[1..$len])
            if __omarchy_is_known_node "$candidate"
                set matched_route "$candidate"
                set arg_idx (math $nwords - $len)
                break
            end
        end
        if test -z "$matched_route"
            return 0
        end
    end
    if string match -qr -- '^(--[a-zA-Z0-9_-]+)=' "$cur"
        set -l eq_parts (string split -m 1 '=' -- "$cur")
        set -l f_name "$eq_parts[1]"
        __omarchy_complete_flag_value "$f_name" "$mode"
        if test (count $__omarchy_comp_results) -gt 0
            set -l prefixed
            for item in $__omarchy_comp_results
                set -a prefixed "$f_name=$item"
            end
            set -g __omarchy_comp_results $prefixed
        end
        return 0
    end
    __omarchy_emit_flags "$matched_route"
    if test $arg_idx -eq 0
        __omarchy_emit_subcommands "$matched_route"
    end
    __omarchy_emit_positional "$matched_route" $arg_idx "$mode"
    return 0
end

function __omarchy_begin_completion_update
    set -l foreign
    for line in (builtin complete -c omarchy)
        if not contains -- "$line" $__omarchy_owned_completions
            set -a foreign "$line"
        end
    end
    builtin complete -c omarchy -e
    for line in $foreign
        set -l toks
        printf '%s\n' "$line" | read -at toks
        if test (count $toks) -ge 2; and test "$toks[1]" = complete
            builtin complete $toks[2..-1]
        end
    end
    set -g __omarchy_foreign_baseline (builtin complete -c omarchy)
end

function __omarchy_end_completion_update
    set -g __omarchy_owned_completions
    for line in (builtin complete -c omarchy)
        if not contains -- "$line" $__omarchy_foreign_baseline
            set -a __omarchy_owned_completions "$line"
        end
    end
    set -e __omarchy_foreign_baseline
end

function __omarchy_clear_static
    set -g __omarchy_static_active 0
    set -g __omarchy_static_ctx ''
    __omarchy_begin_completion_update
    builtin complete -c omarchy -n 'test "$__omarchy_allow_files" = 1' -F
    builtin complete -c omarchy -n '__omarchy_prepare_completions' -f -a '$__omarchy_comp_results'
    __omarchy_end_completion_update
end

function __omarchy_prepare_completions
    if test "$__omarchy_static_active" = 1
        __omarchy_clear_static
    end
    __omarchy_resolve_context tab
    set -l cur (commandline -ct)
    if string match -q -- '-*' "$cur"; and not string match -q -- '--*=*' "$cur"
        set -g __omarchy_comp_results $__omarchy_flag_results
        return 0
    end
    if test (count $__omarchy_comp_results) -eq 0 -a $__omarchy_allow_files -eq 1
        return 1
    end
    return 0
end

function __omarchy_define_autosuggest_sync
    function __omarchy_sync_autosuggest
        set -l tokens (commandline -opc)
        if test (count $tokens) -eq 0; or test "$tokens[1]" != omarchy
            if test "$__omarchy_static_active" = 1
                __omarchy_clear_static
            end
            return
        end
        set -l cur (commandline -ct)
        set -l eq_prefix ''
        if string match -qr -- '^(--[a-zA-Z0-9_-]+)=' "$cur"
            set eq_prefix (string replace -r '^(--[a-zA-Z0-9_-]+=).*$' '$1' -- "$cur")
        end
        set -l ctx_key (string join \x1f -- $tokens)"\x1e$eq_prefix"
        if test "$__omarchy_static_active" = 1 -a "$ctx_key" = "$__omarchy_static_ctx"
            return
        end
        __omarchy_resolve_context autosuggest
        set -g __omarchy_static_active 1
        set -g __omarchy_static_ctx "$ctx_key"
        __omarchy_begin_completion_update
        if test (count $__omarchy_comp_results) -gt 0
            set -l formatted
            for item in $__omarchy_comp_results
                set -l parts (string split -m 1 \t -- "$item")
                set -l c (string escape -- "$parts[1]")
                if set -q parts[2]; and test -n "$parts[2]"
                    set -l d (string escape -- "$parts[2]")
                    set -a formatted "$c\\t$d"
                else
                    set -a formatted "$c"
                end
            end
            set -l arg_str (string join ' ' -- $formatted)
            if test $__omarchy_allow_files -eq 1
                builtin complete -c omarchy -F -a "$arg_str"
            else
                builtin complete -c omarchy -f -a "$arg_str"
            end
        else if test $__omarchy_allow_files -eq 1
            builtin complete -c omarchy -F
        else
            builtin complete -c omarchy -f
        end
        for fitem in $__omarchy_flag_results
            set -l fparts (string split -m 1 \t -- "$fitem")
            set -l fname "$fparts[1]"
            set -l fdesc ''
            if set -q fparts[2]
                set fdesc "$fparts[2]"
            end
            if string match -q -- '--*' "$fname"
                set -l lname (string sub -s 3 -- "$fname")
                if test -n "$lname"
                    if test -n "$fdesc"
                        builtin complete -c omarchy -f -l "$lname" -d "$fdesc"
                    else
                        builtin complete -c omarchy -f -l "$lname"
                    end
                end
            else if string match -qr -- '^-[a-zA-Z0-9]$' "$fname"
                set -l sname (string sub -s 2 -- "$fname")
                if test -n "$fdesc"
                    builtin complete -c omarchy -f -s "$sname" -d "$fdesc"
                else
                    builtin complete -c omarchy -f -s "$sname"
                end
            end
        end
        __omarchy_end_completion_update
    end
end

function __omarchy_fallback_complete
    set -l omarchy_path (command -s omarchy 2>/dev/null); or return
    set -l bin_dir (path dirname (path resolve "$omarchy_path"))
    set -l cur (commandline -ct)
    set -l all_words (commandline -opc)[2..-1]
    set -l words (string match -v -- '-*' $all_words)

    if string match -q -- '-*' "$cur"
        set -l flag_cands -h --help
        if test (count $words) -eq 0
            set -a flag_cands -v --version
        else if test "$words[1]" = commands
            set -a flag_cands --all --json --markdown --check
        end
        for n in (seq (count $words) -1 0)
            set -l command_path "$bin_dir/"(string join - omarchy $words[1..$n])
            test $n -eq 0; and set command_path "$bin_dir/omarchy"
            test -f "$command_path" -a -x "$command_path"; or continue
            set -l header (head -n 80 "$command_path" 2>/dev/null)
            set -l spec (printf '%s\n' $header | string match -rg '^# omarchy:args=(.*)' | head -n 1)
            if test -n "$spec"
                for fl in (string match -ra -- '(?<![a-zA-Z0-9])(--[a-zA-Z0-9][-a-zA-Z0-9]*|-[a-zA-Z])\b' "$spec")
                    if not contains -- "$fl" $flag_cands
                        set -a flag_cands "$fl"
                    end
                end
            end
            break
        end
        printf '%s\n' $flag_cands
        return
    end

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
                set -l trimmed (string trim -c '<>[]' -- "$tok")
                set -l raw_opts (string split '|' -- "$trimmed")
                set -l clean_opts (string match -v -- '-*' $raw_opts)
                if test (count $clean_opts) -eq 0
                    set idx (math $idx + 1)
                    continue
                end
                if test $pos_seen -lt $given
                    set -l given_word "$words[(math $n + $pos_seen + 1)]"
                    if string match -q '*|*' -- "$trimmed"
                        if not contains -- "$given_word" $clean_opts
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
                        if string match -q '*|*' -- "$trimmed"
                            printf '%s\n' $clean_opts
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

function __omarchy_is_private_path -a target
    test -e "$target" -a ! -L "$target" -a -O "$target"; or return 1
    set -l ls_line (command ls -ld -- "$target" 2>/dev/null); or return 1
    not string match -qr '^.{5}w|^.{8}w' -- "$ls_line"
end

function __omarchy_is_trusted_cache_dir -a cache_base cache_dir
    if test -e "$cache_base" -o -L "$cache_base"
        test -d "$cache_base"; and __omarchy_is_private_path "$cache_base"; or return 1
    end
    if test -e "$cache_dir" -o -L "$cache_dir"
        test -d "$cache_dir"; and __omarchy_is_private_path "$cache_dir"; or return 1
    end
    set -l my_uid ''
    for ref in "$cache_base" "$HOME" .
        if test -n "$ref" -a -e "$ref" -a ! -L "$ref" -a -O "$ref"
            set -l ref_ls (command ls -ldn -- "$ref" 2>/dev/null)
            set -l ref_cols (string match -ra '\S+' -- "$ref_ls")
            if test (count $ref_cols) -ge 3
                set my_uid "$ref_cols[3]"
                break
            end
        end
    end
    set -l probe "$cache_base"
    while not test -e "$probe" -o -L "$probe"
        set -l parent (path dirname "$probe")
        if test "$parent" = "$probe"
            break
        end
        set probe "$parent"
    end
    set -l lex_cur "$probe"
    while true
        if test -L "$lex_cur"
            set -l l_ls (command ls -ldn -- "$lex_cur" 2>/dev/null); or return 1
            set -l l_cols (string match -ra '\S+' -- "$l_ls")
            test (count $l_cols) -ge 3; or return 1
            if test "$l_cols[3]" != 0 -a "$l_cols[3]" != "$my_uid"
                return 1
            end
        end
        set -l parent (path dirname "$lex_cur")
        if test "$parent" = "$lex_cur"
            break
        end
        set lex_cur "$parent"
    end
    set -l cur (path resolve "$probe" 2>/dev/null)
    test -n "$cur" -a -d "$cur"; or return 1
    while true
        set -l ls_line (command ls -ldn -- "$cur" 2>/dev/null); or return 1
        set -l cols (string match -ra '\S+' -- "$ls_line")
        test (count $cols) -ge 3; or return 1
        if test -n "$my_uid"
            if test "$cols[3]" != 0 -a "$cols[3]" != "$my_uid"
                return 1
            end
        else if test "$cols[3]" != 0; and not test -O "$cur"
            return 1
        end
        if string match -qr '^.{5}w|^.{8}w' -- "$cols[1]"; and not string match -qr '^.{9}[tT]' -- "$cols[1]"
            return 1
        end
        set -l parent (path dirname "$cur")
        if test "$parent" = "$cur"
            break
        end
        set cur "$parent"
    end
    return 0
end

function __omarchy_load_tsv_cache -a cache_file expected_stamp
    __omarchy_is_private_path "$cache_file"; or return 1
    test -f "$cache_file"; or return 1
    set -l raw ''
    read -z raw <"$cache_file"
    test -n "$raw"; or return 1
    set -l lines (string split \n -- "$raw")
    if test (count $lines) -gt 0; and test -z "$lines[-1]"
        set -e lines[-1]
    end
    if test (count $lines) -lt 2
        return 1
    end
    if test "$lines[1]" != "STAMP	$expected_stamp"
        return 1
    end
    if test "$lines[-1]" != "END	$expected_stamp"
        return 1
    end
    set -g __omarchy_known_nodes
    if test (count $lines) -ge 3; and string match -q 'NODES	*' -- "$lines[2]"
        set -l ncols (string split \t -- "$lines[2]")
        if test (count $ncols) -ge 2
            set -g __omarchy_known_nodes $ncols[2..-1]
        end
    end
    set -g __omarchy_cache_lines $lines
    return 0
end

function __omarchy_bootstrap_completions
    set -l omarchy_path (command -s omarchy 2>/dev/null); or return 0
    set -l resolved_omarchy (path resolve "$omarchy_path")
    set -l bin_dir (path dirname "$resolved_omarchy")
    set -l all_mtimes (path mtime "$resolved_omarchy" "$bin_dir" $bin_dir/omarchy* 2>/dev/null)
    set -l mtime_sum 0
    if test (count $all_mtimes) -gt 0
        set mtime_sum (math --scale=0 (string join + -- $all_mtimes))
    end
    set -l stamp "$resolved_omarchy:"(count $all_mtimes)":$mtime_sum"

    set -l cache_base "$XDG_CACHE_HOME"
    if test -z "$cache_base"
        set cache_base "$HOME/.cache"
    end
    set -l cache_dir "$cache_base/omarchy"
    set -l cache_file "$cache_dir/fish-completions-v2.tsv"

    set -l loaded 0
    if __omarchy_is_trusted_cache_dir "$cache_base" "$cache_dir"
        if __omarchy_load_tsv_cache "$cache_file" "$stamp"
            set loaded 1
        else if command -q python3; and test ! -L "$cache_file"
            __omarchy_compile_cache "$omarchy_path" "$resolved_omarchy" "$cache_file" "$stamp"
            if __omarchy_is_trusted_cache_dir "$cache_base" "$cache_dir"; and __omarchy_load_tsv_cache "$cache_file" "$stamp"
                set loaded 1
            end
        end
    end

    if test $loaded -eq 1
        set -g __omarchy_fallback_active 0
        __omarchy_define_autosuggest_sync
        __omarchy_clear_static
    else
        set -g __omarchy_fallback_active 1
        set -g __omarchy_static_active 0
        set -g __omarchy_static_ctx ''
        set -g __omarchy_cache_lines
        set -g __omarchy_known_nodes
        functions -e __omarchy_sync_autosuggest
        __omarchy_begin_completion_update
        builtin complete -c omarchy -f -a '(__omarchy_fallback_complete)'
        builtin complete -c omarchy -n 'test -z "$(__omarchy_fallback_complete)"' -F
        __omarchy_end_completion_update
    end
end

__omarchy_bootstrap_completions
