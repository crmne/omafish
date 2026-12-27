# The desktop app's command is hc. The Herdr that comes with Omarchy has herdr.
if command -q herdr-core
    function h --wraps=hc --description 'alias h=hc'
        hc $argv
    end
else
    function h --wraps=herdr --description 'alias h=herdr'
        herdr $argv
    end
end
