function hdlm --description 'create one hdl herdr tab per subdirectory'
    if test (count $argv) -lt 1
        echo "Usage: hdlm <c|cx|codex|other_ai> [<second_ai>]"
        return 1
    end

    set -l here (__omafish_herdr here); or begin
        echo "You must start herdr to use hdlm."
        return 1
    end

    set -l dirs
    for dir in "$PWD"/*/
        test -d "$dir"; and set -a dirs (string replace -r '/$' '' -- "$dir")
    end

    __omafish_herdr rename-workspace $here[3] (basename "$PWD")
    test (count $dirs) -gt 0; or return 0

    for dir in $dirs[2..]
        set -l tab (__omafish_herdr new-tab $here[3] "$dir")
        __omafish_herdr_dev_layout $tab[1] $tab[2] "$dir" $argv[1..2]
    end

    # Reuse the current tab for the first project
    __omafish_herdr focus $here[1]
    __omafish_herdr run $here[1] "cd "(string escape -- $dirs[1])"; and hdl "(string escape -- $argv[1..2] | string join ' ')
end
