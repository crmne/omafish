# One set of steps for both Herdrs, so hdl, hdlm, hds, hsl and hdp work in either:
#
#   cli  the terminal app that comes with Omarchy, driven with `herdr`
#   app  the desktop app, driven with `herdr-app do` and `hc`, which runs its terminals
#
# A pane is a pane id in the terminal app, and <pane id>/<terminal> in the desktop app.
#
# Usage: __omafish_herdr <step> [args...]
#   here                             print the pane, tab and workspace we're in, or fail
#   split <pane> <right|down> <ratio> <dir>
#                                    print the new pane; the old one keeps <ratio> of the space
#   run <pane> <command>
#   focus <pane>
#   new-tab <workspace> <dir>        print its pane and tab
#   new-workspace <name> <dir>       print its pane, tab and workspace
#   find-workspace <name>            print its id
#   show-workspace <workspace>
#   rename-tab <tab> <name>
#   rename-workspace <workspace> <name>
#   panes <workspace>                print tab, shell pid and folder of each pane
#   start                            get Herdr ready to take these steps from outside of it
#   attach                           show Herdr when we aren't in it
function __omafish_herdr
    set -l herdr __omafish_herdr_(__omafish_herdr_which)
    $herdr $argv
end

# The Herdr we're in. Outside of both, the desktop app if it's installed.
function __omafish_herdr_which
    if test -z "$HERDR_PANE_ID"; and command -q herdr-app
        echo app
    else
        echo cli
    end
end

function __omafish_herdr_cli --argument-names step
    set -e argv[1]
    switch $step
        case here
            test -n "$HERDR_PANE_ID"; or return 1
            printf '%s\n' $HERDR_PANE_ID $HERDR_TAB_ID $HERDR_WORKSPACE_ID
        case split
            herdr pane split $argv[1] --direction $argv[2] --ratio $argv[3] --cwd $argv[4] --no-focus | jq -r '.result.pane.pane_id'
        case run
            herdr pane run $argv[1] $argv[2] >/dev/null
        case focus
            # Nothing here takes the focus away
        case new-tab
            herdr tab create --workspace $argv[1] --cwd $argv[2] --no-focus | jq -r '.result | .root_pane.pane_id, .tab.tab_id'
        case new-workspace
            herdr workspace create --cwd $argv[2] --label $argv[1] --focus | jq -r '.result | .root_pane.pane_id, .tab.tab_id, .workspace.workspace_id'
        case find-workspace
            herdr workspace list | jq -r --arg name $argv[1] '[.result.workspaces[] | select(.label == $name) | .workspace_id][0] // empty'
        case show-workspace
            herdr workspace focus $argv[1] >/dev/null
        case rename-tab
            herdr tab rename $argv[1] $argv[2] >/dev/null
        case rename-workspace
            herdr workspace rename $argv[1] $argv[2] >/dev/null
        case panes
            set -l panes (herdr pane list | jq -r --arg ws $argv[1] \
                '.result.panes[] | select(.workspace_id == $ws) | [.tab_id, .pane_id, .cwd] | @tsv')
            for tab in (herdr tab list | jq -r --arg ws $argv[1] \
                    '.result.tabs | map(select(.workspace_id == $ws)) | sort_by(.number) | .[].tab_id')
                for pane in (string match -- "$tab	*" $panes)
                    set -l parts (string split \t -- $pane)
                    set -l pid (herdr pane process-info --pane $parts[2] | jq -r '.result.process_info.shell_pid')
                    string join \t -- $tab $pid $parts[3]
                end
            end
        case start
            # Start a headless server when none is running, so the workspace is ready on attach
            herdr workspace list >/dev/null 2>&1; and return
            setsid -f herdr server >/dev/null 2>&1
            for i in (seq 50)
                herdr workspace list >/dev/null 2>&1; and return
                sleep 0.1
            end
            return 1
        case attach
            herdr
    end
end

function __omafish_herdr_app --argument-names step
    set -e argv[1]
    switch $step
        case here
            test -n "$HC_TERMINAL_ID"; or return 1
            set -l here (herdr-app ls 2>/dev/null | jq -r --arg terminal $HC_TERMINAL_ID '
                .spaces[] | . as $space | .tabs[] | . as $tab | .terminals[] | select(.terminal == $terminal)
                | "\(.pane)/\(.terminal)", $tab.id, $space.id')
            test (count $here) -eq 3; or return 1
            printf '%s\n' $here
        case split
            set -l old (string split / -- $argv[1])
            set -l size cols
            test $argv[2] = down; and set size rows
            set -l before (hc get $old[2] | jq .$size)
            # A split takes no folder, and starts where Herdr last saw the old pane
            set -l shell (status fish-path) -C "builtin cd "(string escape -- $argv[4])
            set -l new (herdr-app do pane.split --direction $argv[2] --pane $old[1] \
                --argv (jq -cn '$ARGS.positional' --args -- $shell) | jq -r '.pane // empty, .terminal // empty')
            test (count $new) -eq 2; or return 1
            __omafish_herdr_app_resize $old $new $argv[2] $argv[3] $before
            string join / -- $new
        case run
            hc send (string split -f2 / -- $argv[1]) $argv[2] >/dev/null
        case focus
            herdr-app do pane.focus --pane (string split -f1 / -- $argv[1]) >/dev/null
        case new-tab
            # Shown while it's being built, because Herdr can't resize the panes of a hidden tab
            set -l made (herdr-app do tab.new --space $argv[1] --folder $argv[2] | jq -r '.terminal // empty')
            HC_TERMINAL_ID=$made __omafish_herdr_app here | head -2
        case new-workspace
            set -l made (herdr-app do space.new --name $argv[1] --folder $argv[2] | jq -r '.terminal // empty')
            HC_TERMINAL_ID=$made __omafish_herdr_app here
        case find-workspace
            herdr-app ls | jq -r --arg name $argv[1] '[.spaces[] | select(.name == $name and .machine == null) | .id][0] // empty'
        case show-workspace
            herdr-app do space.select --id $argv[1] >/dev/null
        case rename-tab
            herdr-app do tab.rename --id $argv[1] --name $argv[2] >/dev/null
        case rename-workspace
            herdr-app do space.rename --id $argv[1] --name $argv[2] >/dev/null
        case panes
            for pane in (herdr-app ls | jq -r --arg space $argv[1] \
                    '.spaces[] | select(.id == $space) | .tabs[] | .id as $tab | .terminals[] | [$tab, .terminal] | @tsv')
                set -l parts (string split \t -- $pane)
                hc get $parts[2] | jq -r --arg tab $parts[1] '[$tab, .pid, .foreground.cwd // .cwd] | @tsv'
            end
        case start
            herdr-app ls >/dev/null 2>&1; and return
            setsid -f herdr-app >/dev/null 2>&1
            for i in (seq 100)
                herdr-app ls >/dev/null 2>&1; and return
                sleep 0.1
            end
            return 1
        case attach
            # The window is there already
    end
end

# The desktop app splits in halves and then moves the border by pixels. A cell of
# a terminal is about 0.57 times as wide and 1.3 times as high as its font size.
#
# Usage: __omafish_herdr_app_resize <old pane> <old terminal> <new pane> <new terminal> <right|down> <ratio> <size before>
function __omafish_herdr_app_resize --argument-names old old_terminal new new_terminal direction ratio before
    set -l size cols
    set -l cell 0.57
    set -l smaller left
    if test $direction = down
        set size rows
        set cell 1.3
        set smaller up
    end

    # The terminals hear about their new size a moment after the split
    set -l old_size
    set -l new_size
    for i in (seq 50)
        set old_size (hc get $old_terminal | jq .$size)
        set new_size (hc get $new_terminal | jq .$size)
        test $old_size -ne $before; and test (math "abs($old_size - $new_size)") -le 1; and break
        sleep 0.02
    end

    set -l font (herdr-app status | jq '.font_size * .zoom')
    set -l px (math "round(($ratio * ($old_size + $new_size) - $old_size) * $cell * $font)")

    # Less than a cell isn't worth a line that moves
    test (math "abs($px)") -ge (math "$cell * $font"); or return 0

    if test $px -gt 0
        herdr-app do pane.resize --direction $direction --pane $old --px $px >/dev/null
    else
        herdr-app do pane.resize --direction $smaller --pane $new --px (math "abs($px)") >/dev/null
    end
end
