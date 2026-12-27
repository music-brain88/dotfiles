# yazi を開き、終了したときに yazi で最後に居たディレクトリへ cd する。
# 素の yazi は子プロセスなので、中で移動しても親のシェルの場所は変わらない。
# Open yazi and, on exit, cd to the directory yazi was last in.
# Plain yazi is a child process, so moving around inside it never changes the parent shell's cwd.
function y --description 'yazi, then cd to where it exited'
    set -l tmp (mktemp -t "yazi-cwd.XXXXXX")
    command yazi $argv --cwd-file="$tmp"
    if read -z cwd <"$tmp"; and test -n "$cwd"; and test "$cwd" != "$PWD"
        builtin cd -- "$cwd"
    end
    rm -f -- "$tmp"
end
