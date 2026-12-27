#!/bin/bash

set -euo pipefail

# 選択した領域のスクリーンショットをファイルに保存し、同じ画像をクリップボードにも入れる。
# 保存先は ~/Pictures/Screenshots/<年月日_時分秒>.png。
# 領域の選択を Esc で取り消したときは、何も保存せずに終わる。
# Save a screenshot of the selected region to a file and put the same image on the clipboard.
# The file goes to ~/Pictures/Screenshots/<YYYYmmdd_HHMMSS>.png.
# Cancelling the region selection with Esc ends without saving anything.

dir="${XDG_PICTURES_DIR:-$HOME/Pictures}/Screenshots"

# slurp は取り消されると 0 以外で終わる / slurp exits non-zero when cancelled
region="$(slurp)" || exit 0

mkdir -p "$dir"
file="$dir/$(date +'%Y%m%d_%H%M%S').png"

grim -g "$region" "$file"

# 型を付けて入れると、貼る側が画像として受け取れる
# An explicit type lets the receiving application take it as an image
wl-copy --type image/png < "$file"

notify-send "Screenshot" "保存してクリップボードに入れた: $file"
