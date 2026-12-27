# Turn a Herdr tab with one pane into the layout of hdl
# Usage: __omafish_herdr_dev_layout <pane> <tab> <dir> <ai> [<second_ai>]
function __omafish_herdr_dev_layout --argument-names editor_pane tab dir ai ai2
    __omafish_herdr rename-tab $tab (basename "$dir")
    __omafish_herdr split $editor_pane down 0.85 "$dir" >/dev/null
    set -l ai_pane (__omafish_herdr split $editor_pane right 0.7 "$dir")

    if test -n "$ai2"
        set -l ai2_pane (__omafish_herdr split $ai_pane down 0.5 "$dir")
        __omafish_herdr run $ai2_pane "$ai2"
    end

    __omafish_herdr run $ai_pane "$ai"
    __omafish_herdr run $editor_pane "$EDITOR ."
    __omafish_herdr focus $editor_pane
end
