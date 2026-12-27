function hdl --description 'create herdr dev layout with editor, AI, and terminal'
    if test (count $argv) -lt 1
        echo "Usage: hdl <c|cx|codex|other_ai> [<second_ai>]"
        return 1
    end

    set -l here (__omafish_herdr here); or begin
        echo "You must start herdr to use hdl."
        return 1
    end

    __omafish_herdr_dev_layout $here[1] $here[2] "$PWD" $argv[1..2]
end
