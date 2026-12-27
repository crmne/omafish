function hds --description 'create herdr dev square with editor, diff watch, terminal, and opencode'
    if test (count $argv) -gt 0
        echo "Usage: hds"
        return 1
    end

    set -l here (__omafish_herdr here); or begin
        echo "You must start herdr to use hds."
        return 1
    end

    set -l editor_pane $here[1]
    __omafish_herdr rename-tab $here[2] (basename "$PWD")

    set -l terminal_pane (__omafish_herdr split $editor_pane down 0.5 "$PWD")
    set -l diff_pane (__omafish_herdr split $editor_pane right 0.5 "$PWD")
    set -l opencode_pane (__omafish_herdr split $terminal_pane right 0.5 "$PWD")

    __omafish_herdr run $editor_pane "nvim ."
    __omafish_herdr run $diff_pane "hunk diff --watch"
    __omafish_herdr run $opencode_pane opencode
    __omafish_herdr focus $editor_pane
end
