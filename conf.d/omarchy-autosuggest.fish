# Interactive inline autosuggestion sync for `omarchy`.
# Enables live gray command-tree predictions (`omarchy th[eme]`, `omarchy theme se[t]`, etc.)
# by syncing Fish's static completion table to the active `omarchy` command prefix.
# Set `set -g omarchy_fish_autosuggest 0` to disable keybinding sync.

if status is-interactive
    function __omarchy_ensure_completions_loaded
        if not functions -q __omarchy_sync_autosuggest; and test "$__omarchy_fallback_active" != 1
            for dir in $fish_complete_path
                if test -f "$dir/omarchy.fish"
                    source "$dir/omarchy.fish"
                    break
                end
            end
        end
    end

    function __omarchy_autosuggest_opted_out
        set -q omarchy_fish_autosuggest; and test "$omarchy_fish_autosuggest" = 0
    end

    function __omarchy_autosuggest_pre_insert
        if __omarchy_autosuggest_opted_out
            return
        end
        if commandline --paging-mode; or commandline --search-mode; or commandline --search-field >/dev/null 2>&1
            return
        end
        set -l proc (commandline -cp)
        if not string match -qr '^\s*omarchy\s' -- "$proc"
            if test "$__omarchy_static_active" = 1; and functions -q __omarchy_clear_static
                __omarchy_clear_static
            end
            return
        end
        __omarchy_ensure_completions_loaded
        if functions -q __omarchy_sync_autosuggest
            __omarchy_sync_autosuggest
        end
    end

    function __omarchy_autosuggest_pre_clear
        if __omarchy_autosuggest_opted_out
            return
        end
        if commandline --paging-mode; or commandline --search-mode; or commandline --search-field >/dev/null 2>&1
            return
        end
        if test "$__omarchy_static_active" = 1; and functions -q __omarchy_clear_static
            __omarchy_clear_static
        end
    end

    function __omarchy_autosuggest_post_edit
        if __omarchy_autosuggest_opted_out
            return
        end
        if commandline --paging-mode; or commandline --search-mode; or commandline --search-field >/dev/null 2>&1
            return
        end
        set -l proc (commandline -cp)
        if not string match -qr '^\s*omarchy\s' -- "$proc"
            if test "$__omarchy_static_active" = 1; and functions -q __omarchy_clear_static
                __omarchy_clear_static
            end
            return
        end
        set -l cur (commandline -ct)
        if test -z "$cur"
            if test "$__omarchy_static_active" = 1; and functions -q __omarchy_clear_static
                __omarchy_clear_static
            end
            return
        end
        __omarchy_ensure_completions_loaded
        if functions -q __omarchy_sync_autosuggest
            __omarchy_sync_autosuggest
        end
    end

    function __omarchy_rewrite_scope_bind -a scope mode placement pre_hook post_hook key
        set -l lines
        set -l scope_args
        if test "$scope" = --preset
            set scope_args --preset
        end
        if test -z "$key"
            set lines (bind -M "$mode" "$scope" '' 2>/dev/null)
        else
            set lines (bind -M "$mode" "$scope" "$key" 2>/dev/null)
        end
        if test (count $lines) -eq 0
            return
        end
        set -l raw_line "$lines[1]"

        set -l toks
        printf '%s\n' "$raw_line" | read -at toks
        if test (count $toks) -lt 3; or test "$toks[1]" != bind
            return
        end

        set -l idx 2
        set -l ntoks (count $toks)
        set -l bind_flags
        while test $idx -le $ntoks
            set -l t "$toks[$idx]"
            if test "$t" = --preset -o "$t" = --user
                set idx (math $idx + 1)
            else if test "$t" = -s -o "$t" = --silent
                set -a bind_flags "$t"
                set idx (math $idx + 1)
            else if test "$t" = -M -o "$t" = --mode
                set idx (math $idx + 2)
            else if test "$t" = -m -o "$t" = --sets-mode
                set -l next_idx (math $idx + 1)
                set -a bind_flags "$t" "$toks[$next_idx]"
                set idx (math $idx + 2)
            else
                break
            end
        end
        set idx (math $idx + 1)
        if test $idx -gt $ntoks
            return
        end

        set -l actions
        set -l had_hook 0
        for a in $toks[$idx..$ntoks]
            if contains -- "$a" __omarchy_autosuggest_pre_insert __omarchy_autosuggest_pre_clear __omarchy_autosuggest_post_edit
                set had_hook 1
            else
                set -a actions "$a"
            end
        end
        if test (count $actions) -eq 0
            return
        end

        if test "$placement" = unwrap
            if test $had_hook -eq 1
                bind $scope_args -M "$mode" $bind_flags "$key" $actions
            end
            return
        end

        if test "$placement" = pre
            bind $scope_args -M "$mode" $bind_flags "$key" "$pre_hook" $actions
        else if test "$placement" = around
            bind $scope_args -M "$mode" $bind_flags "$key" "$pre_hook" $actions "$post_hook"
        else
            bind $scope_args -M "$mode" $bind_flags "$key" $actions "$post_hook"
        end
    end

    function __omarchy_wrap_bind -a mode placement pre_hook post_hook key
        if test "$placement" = unwrap
            __omarchy_rewrite_scope_bind --user "$mode" unwrap '' '' "$key"
            __omarchy_rewrite_scope_bind --preset "$mode" unwrap '' '' "$key"
            return
        end
        set -l user_lines
        if test -z "$key"
            set user_lines (bind -M "$mode" --user '' 2>/dev/null)
        else
            set user_lines (bind -M "$mode" --user "$key" 2>/dev/null)
        end
        if test (count $user_lines) -gt 0
            __omarchy_rewrite_scope_bind --user "$mode" "$placement" "$pre_hook" "$post_hook" "$key"
        else
            __omarchy_rewrite_scope_bind --preset "$mode" "$placement" "$pre_hook" "$post_hook" "$key"
        end
    end

    function __omarchy_uninstall_autosuggest_bindings
        for mode in default insert
            __omarchy_wrap_bind "$mode" unwrap '' '' ''
            for k in space backspace shift-backspace ctrl-h delete \
                right ctrl-f end ctrl-e alt-right alt-f ctrl-right shift-right \
                ctrl-n ctrl-w alt-backspace ctrl-backspace ctrl-u ctrl-k ctrl-c enter
                __omarchy_wrap_bind "$mode" unwrap '' '' "$k"
            end
        end
        if test "$__omarchy_static_active" = 1; and functions -q __omarchy_clear_static
            __omarchy_clear_static
        end
    end

    function __omarchy_install_autosuggest_bindings
        if __omarchy_autosuggest_opted_out
            return
        end
        if not command -q omarchy
            return
        end
        set -l mode default
        if string match -q '*vi*' -- "$fish_key_bindings"
            set mode insert
        end
        set -g __omarchy_needs_rebind 0
        __omarchy_wrap_bind "$mode" pre __omarchy_autosuggest_pre_insert '' ''
        for k in space backspace shift-backspace ctrl-h delete \
            right ctrl-f end ctrl-e alt-right alt-f ctrl-right shift-right \
            ctrl-n ctrl-w alt-backspace ctrl-backspace ctrl-u ctrl-k ctrl-c enter
            __omarchy_wrap_bind "$mode" around __omarchy_autosuggest_pre_clear __omarchy_autosuggest_post_edit "$k"
        end
    end

    function __omarchy_on_autosuggest_toggle --on-variable omarchy_fish_autosuggest
        if not set -q __omarchy_autosuggest_ready
            return
        end
        if set -q omarchy_fish_autosuggest; and test "$omarchy_fish_autosuggest" = 0
            set -g __omarchy_needs_rebind 0
            __omarchy_uninstall_autosuggest_bindings
        else
            set -g __omarchy_needs_rebind 1
            __omarchy_install_autosuggest_bindings
        end
    end

    function __omarchy_on_key_bindings_change --on-variable fish_key_bindings --on-variable __fish_active_key_bindings
        if set -q __omarchy_autosuggest_ready
            set -g __omarchy_needs_rebind 1
        end
    end

    function __omarchy_autosuggest_on_prompt --on-event fish_prompt
        if not set -q __omarchy_autosuggest_ready
            set -g __omarchy_autosuggest_ready 1
            set -g __omarchy_needs_rebind 1
        end
        if test "$__omarchy_needs_rebind" = 1
            __omarchy_install_autosuggest_bindings
        end
    end
end
