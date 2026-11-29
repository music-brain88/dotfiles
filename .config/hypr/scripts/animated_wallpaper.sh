#!/bin/bash

# 動く壁紙 (#843)
# kitty の panel で背景の層 (layer-shell の background) に端末を全画面で貼り、その中で TUI の絵柄を流す。
# startup.lua は、機械の機能表 (machine.lua) で animated_wallpaper が有効な機械でだけ `start` を呼ぶ。
# hyprpaper の静止画は止めずに下に残し、動く壁紙はその上に重ねる。止めると下の静止画が見える。
# Animated wallpaper (#843)
# Draws a terminal full-screen on the background layer (layer-shell background) with kitty's panel kitten
# and runs a TUI scene in it. startup.lua calls `start` only on machines whose feature table (machine.lua)
# enables animated_wallpaper. hyprpaper's still image keeps running underneath and this sits on top of it,
# so stopping it reveals the still image.
#
# 使い方 / usage:
#   animated_wallpaper.sh start [絵柄]    起動する。動いていれば何もしない / start; a no-op when already running
#   animated_wallpaper.sh stop            止める / stop
#   animated_wallpaper.sh restart [絵柄]  止めて起動し直す。絵柄を省くと今の絵柄 / stop and start; keeps the current scene by default
#   animated_wallpaper.sh switch <絵柄>   絵柄を替える (restart と同じ) / change the scene (same as restart)
#   animated_wallpaper.sh toggle          動いていれば止め、止まっていれば起動する / stop if running, start otherwise
#   animated_wallpaper.sh status          動いているかと、その絵柄を表示する / print whether it runs and its scene
# 絵柄 / scenes: cava (音の波形 / audio spectrum), cmatrix (流れる文字 / falling characters)

set -euo pipefail

# 既定の絵柄。いつも流す絵柄を替えるときは、この 1 行だけを書き換える
# The default scene; to change the scene for good, edit this one line
default_scene="cava"

# hyprpaper の層が出るのを待つ上限 (秒) / how long to wait for hyprpaper's layer, in seconds
hyprpaper_wait_seconds=10
# panel の層が出るのを待つ上限 (秒) / how long to wait for the panel's own layer, in seconds
panel_wait_seconds=10

# kitty の panel の層の名前 (layer-shell の namespace)。`hyprctl layers` にこの名前で出る。
# pid ファイルの PID が自分の起動した panel かを見分ける目印にも使う
# Namespace of the panel's layer surface, as shown by `hyprctl layers`;
# also the marker that tells whether the PID in the pid file is the panel this script started
app_id="animated_wallpaper"

# 設定はこのスクリプトから見た ../animated_wallpaper/ にある (symlink はたどらず、置かれた場所から見る)
# Configs live in ../animated_wallpaper/ relative to this script (seen from where it is placed, not via symlinks)
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
config_dir="$script_dir/../animated_wallpaper"

runtime_dir="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
pid_file="$runtime_dir/animated_wallpaper.pid"
lock_file="$runtime_dir/animated_wallpaper.lock"
log_file="$runtime_dir/animated_wallpaper.log"

# 標準エラーとログファイルの両方に書く。startup.lua から呼ばれたときは標準エラーが見えないので、ログに残す
# Write to stderr and the log file; stderr is not visible when startup.lua runs this, so keep a log
log() {
  printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$log_file"
  printf 'animated_wallpaper: %s\n' "$*" >&2
}

# 絵柄の名前から、panel の中で流すコマンドを scene_cmd に入れる。知らない名前なら 1 を返す
# Puts the command to run in the panel for a scene into scene_cmd; returns 1 for an unknown scene
scene_command() {
  case "$1" in
    # 音の波形。色とフレームレートは animated_wallpaper/cava.conf にある
    # Audio spectrum; colors and frame rate are in animated_wallpaper/cava.conf
    cava)
      scene_cmd=(cava -p "$config_dir/cava.conf")
      ;;
    # 流れる文字。-C の色名は kitty.conf の 16 色 (Mocha) で描かれる。
    # -u は描き直しの間隔 (0〜10、既定 4、大きいほど遅く軽い)。-b は一部の文字を太字にする
    # Falling characters; the -C color name is drawn with kitty.conf's 16 colors (Mocha).
    # -u is the update delay (0-10, default 4; larger is slower and lighter); -b makes some characters bold
    cmatrix)
      scene_cmd=(cmatrix -b -u 6 -C green)
      ;;
    *)
      return 1
      ;;
  esac
}

# 層の一覧に、namespace が $1 の面があるか。$2 を渡すと、その PID の面に限る
# Whether the layer list has a surface with namespace $1; restricted to PID $2 when given
layer_exists() {
  local namespace="$1" pid="${2:-}"
  hyprctl layers -j 2>/dev/null | jq -e --arg ns "$namespace" --arg pid "$pid" '
    [.[].levels[][] | select(.namespace == $ns and ($pid == "" or (.pid | tostring) == $pid))]
    | length > 0
  ' >/dev/null 2>&1
}

# PID $1 のプロセスが、この app_id で起動した kitty の panel かを /proc/<PID>/cmdline で確かめる。
# pid ファイルが古いと、PID が別のプロセスに再利用されていることがあるので、kill の前と二重起動の判定に必ず使う。
# Checks via /proc/<PID>/cmdline that PID $1 is the kitty panel started with this app_id.
# A stale pid file may name a PID reused by another process, so this guards every kill and the double-start check.
is_our_panel() {
  local pid="$1" cmdline
  # 自分のユーザーのプロセスに限る / only processes owned by this user
  [[ -O "/proc/$pid" ]] || return 1
  # cmdline は NUL 区切りなので、1 引数を 1 行にして完全一致で見る。
  # kitten は `kitty +kitten panel ... --app-id=<app_id> ...` を exec するので、PID は起動から変わらない
  # cmdline is NUL-separated, so match whole arguments one per line.
  # kitten execs `kitty +kitten panel ... --app-id=<app_id> ...`, so the PID stays the same from launch
  cmdline="$(tr '\0' '\n' <"/proc/$pid/cmdline" 2>/dev/null)" || return 1
  grep -qx -- 'panel' <<<"$cmdline" && grep -qx -- "--app-id=$app_id" <<<"$cmdline"
}

# pid ファイルを読み、状態を次のどれか 1 行で表示する。ファイルもプロセスも変えない (ロックの外から呼んでよい)。
#   running <PID> <絵柄>  pid ファイルの PID が自分の panel
#   stale <PID>           pid ファイルはあるが、PID が自分の panel ではない。古い pid ファイルか、
#                         start が pid ファイルを書いた直後で、まだ kitten panel に置き換わる前かのどちらか
#   none                  pid ファイルが無い
# Reads the pid file and prints one line, changing neither files nor processes (safe outside the lock):
#   running <PID> <scene>  the PID in the pid file is our panel
#   stale <PID>            a pid file exists but its PID is not our panel: either a stale file, or start has
#                          just written it and the child has not exec'd into kitten panel yet
#   none                   no pid file
panel_state() {
  local pid="" scene=""
  if [[ ! -f "$pid_file" ]]; then
    echo "none"
    return 0
  fi
  read -r pid scene <"$pid_file" || true
  if [[ "$pid" =~ ^[0-9]+$ ]] && is_our_panel "$pid"; then
    printf 'running %s %s\n' "$pid" "$scene"
  else
    printf 'stale %s\n' "${pid:-none}"
  fi
}

# 動いている panel の「PID 絵柄」を表示して 0 を返す。動いていなければ 1 を返す。
# pid ファイルが自分の panel 以外を指していたら、プロセスには触らず、pid ファイルだけを消す。
# pid ファイルを消すので、ロックの中 (start・stop・restart・switch・toggle) からだけ呼ぶ。
# ロックの外で消すと、別の start が書いた直後の pid ファイルを消してしまうことがある (#844 のレビュー)
# Prints "PID scene" of the running panel and returns 0, or returns 1 when none runs.
# When the pid file names anything but our panel, only the pid file is removed; the process is left alone.
# Because it removes the pid file, call it only under the lock (start, stop, restart, switch, toggle):
# removing it outside the lock could delete a file another start has just written (review on #844)
running_panel() {
  local state pid scene
  read -r state pid scene < <(panel_state)
  case "$state" in
    running)
      printf '%s %s\n' "$pid" "$scene"
      return 0
      ;;
    stale)
      log "pid ファイルが自分の panel を指していないので消す / removing a stale pid file (pid=$pid)"
      rm -f "$pid_file"
      return 1
      ;;
    *)
      return 1
      ;;
  esac
}

# hyprpaper の層が出るまで待つ。同じ背景の層では後から作った面が上に描かれるので、panel は hyprpaper より後に作る。
# hyprpaper_wait_seconds 秒たっても出なければ (hyprpaper が無い・落ちた)、待つのをやめて panel を起動する。
# そのあとで hyprpaper が起動すると静止画が上に来るので、`restart` で panel を作り直す
# Waits for hyprpaper's layer. On the same background layer the newer surface is drawn on top, so the panel is
# created after hyprpaper. If it does not show up within hyprpaper_wait_seconds (hyprpaper missing or crashed),
# stop waiting and start the panel anyway. A hyprpaper started after that covers the panel; `restart` fixes it
wait_for_hyprpaper() {
  local deadline=$((SECONDS + hyprpaper_wait_seconds))
  until layer_exists hyprpaper; do
    if ((SECONDS >= deadline)); then
      log "hyprpaper の層が ${hyprpaper_wait_seconds} 秒以内に出なかったので、待たずに起動する / hyprpaper's layer did not appear within ${hyprpaper_wait_seconds}s; starting anyway"
      return 0
    fi
    sleep 0.2
  done
}

start() {
  local scene="${1:-$default_scene}" running pid tool deadline

  if ! scene_command "$scene"; then
    log "知らない絵柄 / unknown scene: $scene (cava, cmatrix)"
    return 2
  fi

  # 二重起動を防ぐ。pid ファイルの PID が自分の panel のときだけ「動いている」とみなす
  # Prevent a double start; only a PID that is our panel counts as running
  if running="$(running_panel)"; then
    log "もう動いている / already running: $running"
    return 0
  fi

  # 道具が無い機械では静止画のままにする。0 を返し、呼んだ側 (Hyprland の起動) を止めない
  # Keep the still wallpaper on machines without the tools; return 0 so the caller (Hyprland startup) goes on
  for tool in kitten hyprctl jq "${scene_cmd[0]}"; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      log "$tool が無いので起動しない (静止画のまま) / $tool not found; keeping the still wallpaper"
      return 0
    fi
  done

  wait_for_hyprpaper

  # setsid で端末とセッションから切り離す (手で起動した端末を閉じても止まらない)。
  # 9>&- でロックのファイル記述子を panel に渡さない (渡すと panel が生きている間ロックが外れない)。
  # --focus-policy=not-allowed はキーボードの入力を受け取らない指定 (既定値だが、壁紙の前提なので明示する)
  # setsid detaches it from the terminal and session (closing a terminal it was started from does not stop it).
  # 9>&- keeps the lock's file descriptor out of the panel (otherwise the lock is held while the panel lives).
  # --focus-policy=not-allowed means no keyboard input (the default, spelled out because the wallpaper relies on it)
  setsid kitten panel \
    --edge=background \
    --focus-policy=not-allowed \
    --app-id="$app_id" \
    --config="$config_dir/kitty.conf" \
    "${scene_cmd[@]}" </dev/null >>"$log_file" 2>&1 9>&- &
  pid=$!
  printf '%s %s\n' "$pid" "$scene" >"$pid_file"

  # panel の層が出たことを確かめる。出なければ止めて失敗を返す
  # Confirm that the panel's layer appeared; otherwise stop it and fail
  deadline=$((SECONDS + panel_wait_seconds))
  until layer_exists "$app_id" "$pid"; do
    if ((SECONDS >= deadline)) || ! kill -0 "$pid" 2>/dev/null; then
      log "panel の層が出なかった。ログ: $log_file / the panel's layer did not appear; see $log_file"
      stop
      return 1
    fi
    sleep 0.2
  done
  log "起動した / started: pid=$pid scene=$scene"
}

stop() {
  local pid scene i

  if ! read -r pid scene < <(running_panel); then
    log "動いていない / not running"
    return 0
  fi

  kill -TERM "$pid" 2>/dev/null || true
  # 止まるまで最大 5 秒待ち、残っていれば (自分の panel であることを確かめ直してから) KILL する
  # Wait up to 5 s; if it is still there (and still our panel), send KILL
  for ((i = 0; i < 25; i++)); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.2
  done
  if kill -0 "$pid" 2>/dev/null && is_our_panel "$pid"; then
    kill -KILL "$pid"
  fi
  rm -f "$pid_file"
  log "止めた / stopped: pid=$pid scene=$scene"
}

# 今の絵柄 (動いていなければ既定の絵柄) を表示する。読むだけで、pid ファイルは消さない
# Prints the current scene, or the default when stopped; read-only, never removes the pid file
current_scene() {
  local state scene
  read -r state _ scene < <(panel_state)
  if [[ "$state" == "running" && -n "$scene" ]]; then
    printf '%s\n' "$scene"
  else
    printf '%s\n' "$default_scene"
  fi
}

# 状態を表示する。読むだけで、pid ファイルもプロセスも変えない。ロックも取らない
# (start は panel の層を最大 panel_wait_seconds 秒待つあいだロックを持つので、取ると status がその間止まる)。
# pid ファイルが自分の panel を指していないときは、古いファイルか起動の途中かを区別できないので、断定せずに表示する
# Prints the state; read-only, it changes neither the pid file nor processes, and takes no lock
# (start holds the lock for up to panel_wait_seconds while it waits for the layer, so status would stall).
# A pid file not naming our panel may be stale or mid-start, which cannot be told apart, so it is reported as such
status() {
  local state pid scene
  read -r state pid scene < <(panel_state)
  case "$state" in
    running)
      printf 'running: %s %s\n' "$pid" "$scene"
      ;;
    stale)
      printf 'stale pid file (pid=%s): not our panel; a leftover file, or a start still in progress. The next start or stop removes a leftover file\n' "$pid"
      ;;
    *)
      printf 'stopped (default scene: %s)\n' "$default_scene"
      ;;
  esac
}

usage() {
  echo "usage: ${0##*/} {start [scene]|stop|restart [scene]|switch <scene>|toggle|status}  scenes: cava, cmatrix" >&2
}

main() {
  local command="${1:-}" scene
  mkdir -p "$runtime_dir"

  if [[ "$command" == "status" ]]; then
    status
    return 0
  fi

  # 起動と停止を同時に走らせない (起動時の hyprland.start と手で打った操作が重なっても、pid ファイルを壊さない)
  # Serialise start/stop, so a startup run and a manual command never race on the pid file
  exec 9>"$lock_file"
  if ! flock -w 30 9; then
    log "別の操作が終わらない / another run holds the lock"
    return 1
  fi

  case "$command" in
    start)
      start "${2:-}"
      ;;
    stop)
      stop
      ;;
    restart | switch)
      if [[ "$command" == "switch" && -z "${2:-}" ]]; then
        usage
        return 2
      fi
      scene="${2:-$(current_scene)}"
      # 知らない絵柄なら、今の壁紙を止める前に断る / refuse an unknown scene before stopping the current one
      if ! scene_command "$scene"; then
        log "知らない絵柄 / unknown scene: $scene (cava, cmatrix)"
        return 2
      fi
      stop
      start "$scene"
      ;;
    toggle)
      if running_panel >/dev/null; then
        stop
      else
        start
      fi
      ;;
    *)
      usage
      return 2
      ;;
  esac
}

main "$@"
