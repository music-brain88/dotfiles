#!/usr/bin/env bash
# Tests for close_gate.sh / 検問スクリプト close_gate.sh のテスト
#
# Every case builds its own fixtures (a git repository with worktrees, a fake
# vault and a fake gh) under a temporary directory. HOME is also pointed at the
# temporary directory, so the real vault ($HOME/Documents/Obsidian) is never
# read or written. No network access is needed.
# 各ケースは一時ディレクトリの下に fixture(worktree つきの git リポジトリ・
# 偽の vault・偽の gh)を作る。HOME も一時ディレクトリに向けるので、実物の
# vault には読みも書きもしない。ネットワークは使わない。
#
# Usage / 使い方: bash .config/claude/skills/wtclose/tests/close_gate_test.sh [name-filter]
#
# The expectations compare literal markdown that contains backticks.
# 期待値は、バッククォートを含む markdown を文字どおり比べる。
# shellcheck disable=SC2016
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
gate="$script_dir/../close_gate.sh"
filter="${1:-}"

root="$(mktemp -d)"
trap 'chmod -R u+w "$root" 2>/dev/null || true; rm -rf "$root"' EXIT

# Isolate from the user's environment / 利用者の環境から切り離す
export HOME="$root/home"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
mkdir -p "$HOME"

# ---------------------------------------------------------------------------
# Fake gh / 偽の gh
# FAKE_GH_MODE=ok   : print $FAKE_GH_PRS (lines of "number<TAB>branch")
# FAKE_GH_MODE=fail : exit 1 like a network error / 通信の失敗を真似る
# ---------------------------------------------------------------------------
mkdir -p "$root/bin"
cat >"$root/bin/fake_gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${FAKE_GH_MODE:-ok}" in
  ok) [ -z "${FAKE_GH_PRS:-}" ] || cat "$FAKE_GH_PRS" ;;
  fail) echo "error connecting to api.github.com" >&2; exit 1 ;;
  ansi) printf '\033[31merror\033[0m: bad \001 response\n' >&2; exit 1 ;;
esac
EOF
chmod +x "$root/bin/fake_gh"

# ---------------------------------------------------------------------------
# Fake claude_mail.sh / 偽の claude_mail.sh
# Exported for every case, so that no case ever reaches the real atuin (which
# would sync the user's own data). Silent by default.
# FAKE_MAIL_OUT / FAKE_MAIL_ERR : printed on stdout / stderr
# FAKE_MAIL_RC                  : exit code
# FAKE_MAIL_LOG                 : one line per call: "<cwd> <arguments>"
# すべてのケースに export し、実物の atuin(利用者のデータを同期してしまう)に
# 届かないようにする。既定では何も出さない。
# ---------------------------------------------------------------------------
cat >"$root/bin/fake_mail" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[ -z "${FAKE_MAIL_LOG:-}" ] || printf '%s %s\n' "$PWD" "$*" >>"$FAKE_MAIL_LOG"
[ -z "${FAKE_MAIL_OUT:-}" ] || printf '%s\n' "$FAKE_MAIL_OUT"
[ -z "${FAKE_MAIL_ERR:-}" ] || printf '%s\n' "$FAKE_MAIL_ERR" >&2
exit "${FAKE_MAIL_RC:-0}"
EOF
chmod +x "$root/bin/fake_mail"
export WTCLOSE_MAIL="$root/bin/fake_mail"

# ---------------------------------------------------------------------------
# PATH without jq / jq の無い PATH
# Only the commands close_gate.sh needs are linked, so "jq is missing" can be
# reproduced on a machine that has jq.
# close_gate.sh が使うコマンドだけを置き、jq がある機械でも「jq が無い」を再現する。
# ---------------------------------------------------------------------------
mkdir -p "$root/nojq-bin"
for c in bash git awk sed grep date mktemp rm cat tr head timeout dirname basename \
  find wc sort mkdir mv cp ls readlink realpath printf env chmod; do
  p="$(command -v "$c" 2>/dev/null || true)"
  case "$p" in
    /*) ln -s "$p" "$root/nojq-bin/$c" ;;
  esac
done

# ---------------------------------------------------------------------------
# Fixture builders / fixture を作る関数
# ---------------------------------------------------------------------------
session='11111111-2222-3333-4444-555555555555'
now='2026-10-04 18:30'
case_dir=''
repo=''
vault=''
mem=''
wb=''

# new_case: repository "proj" (origin o/proj) and a vault with memory and notes.
# new_case: リポジトリ proj(origin は o/proj)と、記憶とセッションノートを持つ vault。
new_case() {
  case_dir="$(mktemp -d "$root/case.XXXXXX")"
  repo="$case_dir/proj"
  vault="$case_dir/vault"
  mem="$vault/AgentMemory/proj"
  wb="$vault/AgentMemory/workbench/proj"
  mkdir -p "$repo" "$mem" "$vault/Zettelkasten/ResearchNotes"
  git -C "$repo" init -q -b main
  git -C "$repo" commit -q --allow-empty -m init
  git -C "$repo" remote add origin git@github.com:o/proj.git
  : >"$case_dir/prs"
  export FAKE_GH_MODE=ok FAKE_GH_PRS="$case_dir/prs"
}

# add_worktree <branch>: prints the worktree path / worktree を足してパスを出す
add_worktree() {
  local path="$case_dir/wt-${1//\//-}"
  git -C "$repo" worktree add -q -b "$1" "$path"
  printf '%s\n' "$path"
}

# add_pr <number> <branch>
add_pr() {
  printf '%s\t%s\n' "$1" "$2" >>"$case_dir/prs"
}

# write_state [file] [as_of] [session_id] < extra lines of the "remaining" section
# 状態ファイルを書く。stdin の行は「残っているもの」の節に入る。
write_state() {
  local file="${1:-state_commander-proj.md}" asof="${2:-2026-10-04 18:00}" sid="${3:-$session}"
  {
    printf -- '---\nname: state-commander-proj\ntype: agent-memory\nkind: state\nsession_id: %s\nas_of: %s\n---\n\n' "$sid" "$asof"
    printf '# 司令塔の状態\n\n## 稼働中の worker\n\nなし\n\n## 残っているもの\n\n'
    cat
    printf '\n## 次の入口\n\n- [ゴール無し] 新しいセッションで #700 を委任する\n'
  } >"$mem/$file"
}

# write_state_nested [file] [as_of] [session_id] [top-level lines] < extra lines
# The state file as Claude Code rewrites it after the Write tool (observed with
# Claude Code 2.1.289 on 2026-10-04, #668): session_id and as_of move under
# "metadata:". The optional 4th argument adds top-level lines before metadata.
# Claude Code が Write ツールの後に書き換えた形の状態ファイル(2026-10-04 に
# Claude Code 2.1.289 で観測。#668)。session_id と as_of は「metadata:」の下に移る。
# 4 番目の引数は、metadata の前に一番上の階層の行を足す。
write_state_nested() {
  local file="${1:-state_commander-proj.md}" asof="${2:-2026-10-04 18:00}" sid="${3:-$session}"
  {
    printf -- '---\nname: state-commander-proj\ndescription: commander-proj の状態(%s 時点)。\n%s' "$asof" "${4:-}"
    printf 'metadata:\n  node_type: memory\n  type: project\n  kind: state\n  session_id: %s\n  as_of: %s\n' "$sid" "$asof"
    printf '  originSessionId: 00000000-0000-0000-0000-000000000000\n  modified: 2026-10-04T11:12:36.839Z\n---\n\n'
    printf '# 司令塔の状態\n\n## 稼働中の worker\n\nなし\n\n## 残っているもの\n\n'
    cat
    printf '\n## 次の入口\n\n- [ゴール無し] 新しいセッションで #700 を委任する\n'
  } >"$mem/$file"
}

# write_workers <lines>: a state file with the lines in the "workers" section.
# 「稼働中の worker」の節に行を入れた状態ファイルを書く。
write_workers() {
  local f="$mem/state_commander-proj.md"
  write_state </dev/null
  BODY="$1" awk '$0 == "なし" { print ENVIRON["BODY"]; next } { print }' "$f" >"$case_dir/state.tmp"
  mv "$case_dir/state.tmp" "$f"
}

# wb_file <rel> <kind> <unit> <created> [body]: a work product / 作業物を作る
wb_file() {
  mkdir -p "$(dirname "$wb/$1")"
  printf -- '---\ntype: agent-workbench\nkind: %s\nunit: "%s"\ncreated: %s\n---\n\n%s\n' "$2" "$3" "$4" "${5:-}" >"$wb/$1"
}

# hook_input [background_tasks JSON] [session_crons JSON] [cwd]
hook_input() {
  printf '{"session_id":"%s","cwd":"%s","hook_event_name":"Stop","stop_hook_active":false,"background_tasks":%s,"session_crons":%s}' \
    "$session" "${3:-$repo}" "${1:-[]}" "${2:-[]}"
}

# ---------------------------------------------------------------------------
# Runner and assertions / 実行と検証
# Each test runs in a subshell, so an assertion failure exits that subshell.
# 各テストはサブシェルで走るので、検証の失敗はそのサブシェルを抜ける。
# ---------------------------------------------------------------------------
out=''
err=''
rc=0

# run_gate <stdin> [extra args...]; set NO_VAULT_OVERRIDE=1 to leave WTCLOSE_VAULT unset.
run_gate() {
  local input="$1"
  shift
  local -a envs=("WTCLOSE_NOW=$now" "WTCLOSE_GH=${GH_CMD:-$root/bin/fake_gh}")
  [ -n "${NO_VAULT_OVERRIDE:-}" ] || envs+=("WTCLOSE_VAULT=$vault")
  rc=0
  env "${envs[@]}" bash "$gate" "$@" <<<"$input" >"$case_dir/out" 2>"$case_dir/err" || rc=$?
  out="$(cat "$case_dir/out")"
  err="$(cat "$case_dir/err")"
}

# run_check: the commander's dry run / 司令塔の試し打ち
run_check() {
  rc=0
  (cd "$repo" && env "WTCLOSE_NOW=$now" "WTCLOSE_GH=$root/bin/fake_gh" "WTCLOSE_VAULT=$vault" \
    bash "$gate" --check --session "$session") >"$case_dir/out" 2>"$case_dir/err" </dev/null || rc=$?
  out="$(cat "$case_dir/out")"
  err="$(cat "$case_dir/err")"
}

current=''
failures=0
passed=0

flunk() {
  printf 'FAIL %s: %s\n' "$current" "$1"
  printf '  exit=%s\n  stdout:\n    %s\n  stderr:\n    %s\n' "$rc" "${out//$'\n'/$'\n'    }" "${err//$'\n'/$'\n'    }"
  exit 1
}

assert_exit() { [ "$rc" -eq "$1" ] || flunk "exit code: want $1, got $rc"; }
assert_err_has() { grep -qF -- "$1" <<<"$err" || flunk "stderr lacks: $1"; }
assert_err_lacks() { ! grep -qF -- "$1" <<<"$err" || flunk "stderr unexpectedly has: $1"; }
assert_out_has() { grep -qF -- "$1" <<<"$out" || flunk "stdout lacks: $1"; }
assert_file_has() { grep -qF -- "$2" "$1" || flunk "$1 lacks: $2"; }
assert_file_lacks() { ! grep -qF -- "$2" "$1" || flunk "$1 unexpectedly has: $2"; }

# row <rel> <column>: a column of the "## 一覧" table (2 = last_reached, 3 = state, 4 = note)
# row <相対パス> <列>: 一覧の表の列を出す(2 = 最後に辿れた日、3 = 状態、4 = 備考)
row() {
  awk -v rel="$1" -v col="$2" '
    /^## / { insec = ($0 == "## 一覧"); next }
    insec && index($0, "| `" rel "` |") == 1 { n = split($0, c, "|"); v = c[col + 1]; gsub(/^ +| +$/, "", v); print v; exit }' \
    "$wb/_reachability.md"
}
assert_state() {
  local got
  got="$(row "$1" 3)"
  [[ "$got" == "$2"* ]] || flunk "state of $1: want $2*, got '$got'"
}

# ---------------------------------------------------------------------------
# Cases: passing / 通過
# ---------------------------------------------------------------------------
test_pass_all_conditions() {
  new_case
  write_state </dev/null
  run_gate "$(hook_input)"
  assert_exit 0
  assert_out_has 'systemMessage'
  assert_out_has '検問を通過した'
  assert_out_has '新しいセッションで続けて'
}

test_first_run_creates_workbench_and_list() {
  new_case
  write_state </dev/null
  [ ! -e "$vault/AgentMemory/workbench" ] || flunk 'fixture already has a workbench'
  run_gate "$(hook_input)"
  assert_exit 0
  [ -f "$wb/_reachability.md" ] || flunk 'list was not written'
  [ -f "$wb/_gate_log.jsonl" ] || flunk 'log was not written'
  assert_file_has "$wb/_reachability.md" 'type: agent-workbench'
  assert_file_has "$wb/_reachability.md" 'kind: index'
}

# ---------------------------------------------------------------------------
# P1: the state file and its time / 状態ファイルと時点
# ---------------------------------------------------------------------------
test_p1_missing_state_blocks_with_template() {
  new_case
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '[P1]'
  assert_err_has "session_id: $session"
  assert_err_has 'as_of: 2026-10-04 18:30'
  assert_err_has '## 次の入口'
}

test_p1_old_as_of_blocks() {
  new_case
  write_state state_commander-proj.md '2026-10-03 23:50' </dev/null
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '[P1]'
  assert_err_has '今日(2026-10-04)の時点ではない'
}

test_p1_unreadable_as_of_blocks() {
  new_case
  write_state state_commander-proj.md 'yesterday' </dev/null
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has "as_of が読めない(値: 'yesterday')"
}

test_p1_other_sessions_state_is_not_mine() {
  new_case
  write_state state_commander-proj-2.md '2026-10-04 18:00' 'other-session' </dev/null
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '[P1]'
  assert_err_has '状態ファイルが'
}

test_p1_duplicate_session_blocks() {
  new_case
  write_state state_a.md </dev/null
  write_state state_b.md </dev/null
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '同じ session_id の状態ファイルが 2 枚ある'
}

test_p1_without_session_id_takes_todays_newest() {
  new_case
  # The newest is in the middle of the glob order, so the comparison must work
  # (the first or the last in the glob order would pass a broken comparison).
  # いちばん新しいファイルを glob 順の真ん中に置き、比較が効くことを確かめる
  # (先頭や末尾に置くと、壊れた比較でも通ってしまう)。
  write_state state_a.md '2026-10-04 09:00' 'x' </dev/null
  write_state state_b.md '2026-10-04 18:00' 'y' </dev/null
  write_state state_c.md '2026-10-04 12:00' 'z' </dev/null
  run_gate "$(printf '{"cwd":"%s","background_tasks":[]}' "$repo")"
  assert_exit 0
  assert_out_has 'state_b.md を自分のものとみなした'
}

test_p1_without_session_id_tie_keeps_first_in_glob_order() {
  new_case
  # Two files share the newest as_of: the first one in the glob order is kept.
  # いちばん新しい as_of が 2 枚で同じ: glob 順で先に出たほうを残す。
  write_state state_a.md '2026-10-04 09:00' 'x' </dev/null
  write_state state_b.md '2026-10-04 18:00' 'y' </dev/null
  write_state state_c.md '2026-10-04 18:00' 'z' </dev/null
  run_gate "$(printf '{"cwd":"%s","background_tasks":[]}' "$repo")"
  assert_exit 0
  assert_out_has 'state_b.md を自分のものとみなした'
}

# ---------------------------------------------------------------------------
# P1 with the frontmatter rewritten by Claude Code (#668)
# Claude Code が書き換えた frontmatter での P1(#668)
# ---------------------------------------------------------------------------
test_nested_fm_passes() {
  new_case
  write_state_nested </dev/null
  ! grep -qE '^(session_id|as_of):' "$mem/state_commander-proj.md" || flunk 'fixture has top-level keys'
  run_gate "$(hook_input)"
  assert_exit 0
  assert_out_has '検問を通過した'
}

test_nested_fm_old_as_of_blocks() {
  new_case
  write_state_nested state_commander-proj.md '2026-10-03 23:50' </dev/null
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '今日(2026-10-04)の時点ではない'
}

test_nested_fm_other_session_is_not_mine() {
  new_case
  write_state_nested state_commander-proj.md '2026-10-04 18:00' 'other-session' </dev/null
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has "このセッション(session_id: $session)の状態ファイルが"
}

test_nested_fm_top_level_wins() {
  new_case
  # metadata says another session and yesterday; the top level says this
  # session and today / metadata は別のセッションと昨日、一番上の階層はこのセッションと今日
  write_state_nested state_commander-proj.md '2026-10-03 10:00' 'other-session' \
    "session_id: $session"$'\n''as_of: 2026-10-04 18:00'$'\n' </dev/null
  run_gate "$(hook_input)"
  assert_exit 0
  # The reverse: another session at the top level hides this session in metadata
  # 逆向き: 一番上の階層の別のセッションが、metadata のこのセッションより優先される
  write_state_nested state_commander-proj.md '2026-10-04 18:00' "$session" \
    $'session_id: other-session\n' </dev/null
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has "このセッション(session_id: $session)の状態ファイルが"
}

test_nested_fm_reads_only_direct_children_of_metadata() {
  new_case
  # Under another parent, and one level too deep under metadata
  # ほかの親キーの下と、metadata の 1 段深すぎる下
  {
    printf -- '---\nname: state-commander-proj\nother:\n  session_id: %s\n  as_of: 2026-10-04 18:00\n' "$session"
    printf 'metadata:\n  deep:\n    session_id: %s\n    as_of: 2026-10-04 18:00\n---\n' "$session"
    printf '\n## 次の入口\n\n- [ゴール無し] 新しいセッションで #700 を委任する\n'
  } >"$mem/state_commander-proj.md"
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has "このセッション(session_id: $session)の状態ファイルが"
}

test_nested_fm_without_session_id_takes_todays_newest() {
  new_case
  # The newest is in the middle of the glob order, so the comparison must work
  # いちばん新しいファイルを glob 順の真ん中に置き、比較が効くことを確かめる
  write_state state_a.md '2026-10-04 09:00' 'x' </dev/null
  write_state_nested state_b.md '2026-10-04 18:00' 'y' </dev/null
  write_state_nested state_c.md '2026-10-04 12:00' 'z' </dev/null
  run_gate "$(printf '{"cwd":"%s","background_tasks":[]}' "$repo")"
  assert_exit 0
  assert_out_has 'state_b.md を自分のものとみなした'
}

# ---------------------------------------------------------------------------
# P2: size / 大きさ
# ---------------------------------------------------------------------------
test_p2_too_long_blocks() {
  new_case
  seq 1 200 | sed 's/^/- メモ /' | write_state
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '[P2]'
  assert_err_has '上限の 200 行を超えている'
}

test_p2_at_limit_passes() {
  new_case
  write_state </dev/null
  local lines
  lines="$(wc -l <"$mem/state_commander-proj.md")"
  seq 1 $((200 - lines)) | sed 's/^/x/' >>"$mem/state_commander-proj.md"
  run_gate "$(hook_input)"
  assert_err_lacks '[P2]'
}

# ---------------------------------------------------------------------------
# P3: next entry / 次の入口
# ---------------------------------------------------------------------------
test_p3_missing_section_blocks() {
  new_case
  write_state </dev/null
  sed -i '/^## 次の入口/,$d' "$mem/state_commander-proj.md"
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '[P3]'
  assert_err_has '「## 次の入口」の節が無い'
}

test_p3_empty_section_blocks() {
  new_case
  write_state </dev/null
  sed -i '/^- \[ゴール無し\] 新しいセッション/d' "$mem/state_commander-proj.md"
  printf '<!-- 空 -->\n\n' >>"$mem/state_commander-proj.md"
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '「## 次の入口」の節が空'
}

# ---------------------------------------------------------------------------
# Goal tags (#1023): items without a tag in "次の入口" and "ユーザー待ち" are
# noted per section and never block.
# ゴールの印(#1023): 「次の入口」と「ユーザー待ち」の、印の無い行は、節ごとに
# 注意に出るだけで、締めを止めない。
# ---------------------------------------------------------------------------
readonly tag_note='ゴールの印が無い行が'

# write_goal_state <next body> [waiting body]: a state file that meets P1-P8.
# The second argument, when given (also when empty), adds "## ユーザー待ち".
# GOALS adds the optional section "## 今やっているゴール" before the first one.
# write_goal_state <次の入口の本文> [ユーザー待ちの本文]: P1〜P8 を満たす状態ファイル。
# 2 番目の引数を渡すと(空でも)「## ユーザー待ち」の節を足す。GOALS を渡すと、任意の
# 節「## 今やっているゴール」を最初の節の前に足す。
write_goal_state() {
  {
    printf -- '---\nname: state-commander-proj\ntype: agent-memory\nkind: state\nsession_id: %s\nas_of: 2026-10-04 18:00\n---\n\n' "$session"
    printf '# 司令塔の状態\n\n'
    [ -z "${GOALS:-}" ] || printf '## 今やっているゴール\n\n%s\n\n' "$GOALS"
    printf '## 稼働中の worker\n\nなし\n\n'
    [ "$#" -lt 2 ] || printf '## ユーザー待ち\n\n%s\n\n' "$2"
    printf '## 残っているもの\n\n## 次の入口\n\n%s\n' "$1"
  } >"$mem/state_commander-proj.md"
}

# tag_note_of <section> <count>: the head of the note / 注意の文の頭
tag_note_of() { printf '「%s」に、ゴールの印が無い行が %s 行在る' "$1" "$2"; }

# assert_tag_notes <count>: the number of goal-tag notes in the last log line
# assert_tag_notes <件数>: 記録の最後の行に在る、ゴールの印の注意の件数
assert_tag_notes() {
  local got
  got="$(tail -n 1 "$wb/_gate_log.jsonl" | jq -r --arg t "$tag_note" '[.notes[] | select(contains($t))] | length')"
  [ "$got" -eq "$1" ] || flunk "goal-tag notes in the log: want $1, got $got"
}

test_goal_tags_all_tagged_is_silent() {
  new_case
  GOALS=$'- 表: [wtclose の印] 状態ファイルの行をゴールに結ぶ、次の区切りは検問の注意、次の一手は PR、2026-10-04 18:00\n- 裏: [herdr の移行] tmux から移す、次の区切りは keybind、次の一手は worker の報告を読む、2026-10-03 21:00' \
    write_goal_state \
    $'- [wtclose の印] 新しいセッションで PR #700 のレビューを読む\n- [ゴール無し] 10-04 の夜に見つけた lint の警告を直す' \
    $'- [herdr の移行] 古い設定を消してよいか\n- [ゴール無し] 忘れる候補 3 件を消してよいか'
  run_gate "$(hook_input)"
  assert_exit 0
  out="$(jq -r '.systemMessage' "$case_dir/out")"
  assert_out_has '検問を通過した'
  ! grep -qF -- "$tag_note" <<<"$out" || flunk 'a state file that follows the rule got a goal-tag note'
  ! grep -qF '記録した注意' <<<"$out" || flunk 'a state file that follows the rule got a note'
  assert_tag_notes 0
}

test_goal_tags_untagged_are_noted_per_section_and_do_not_block() {
  new_case
  write_goal_state \
    $'- [wtclose の印] PR #700 のレビューを読む\n- 12-28 の夜の件を確かめる\n- lint の警告を直す\n- docs を直す' \
    $'- 忘れる候補 3 件を消してよいか\n- [ゴール無し] 設定を消してよいか'
  run_gate "$(hook_input)"
  assert_exit 0
  jq -e . "$case_dir/out" >/dev/null || flunk 'stdout is not valid JSON'
  out="$(jq -r '.systemMessage' "$case_dir/out")"
  assert_out_has '検問を通過した'
  assert_out_has '記録した注意:'
  assert_out_has "$(tag_note_of '次の入口' 3)(行の頭に [ゴールの印] を書く。どのゴールにも入らない行は [ゴール無し])"
  assert_out_has "$(tag_note_of 'ユーザー待ち' 1)(行の頭に [ゴールの印] を書く。どのゴールにも入らない行は [ゴール無し])"
  [ "$(jq -r '.result' "$wb/_gate_log.jsonl")" = 'pass' ] || flunk 'the log must say pass'
  [ "$(jq -r '.failed | length' "$wb/_gate_log.jsonl")" -eq 0 ] || flunk 'no condition may fail'
  assert_tag_notes 2
  run_check
  assert_exit 0
  assert_out_has "$(tag_note_of '次の入口' 3)"
  assert_out_has "$(tag_note_of 'ユーザー待ち' 1)"
}

test_goal_tags_are_shown_when_the_gate_blocks_for_another_reason() {
  new_case
  add_pr 12 feat/x
  write_goal_state '- PR #12 を読む'
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has 'open の PR #12(feat/x)が'
  assert_err_has "$(tag_note_of '次の入口' 1)"
  [ "$(jq -r '.failed | join(",")' "$wb/_gate_log.jsonl")" = 'P4' ] || flunk 'only P4 may fail'
  ! jq -r '.reasons[]' "$wb/_gate_log.jsonl" | grep -qF -- "$tag_note" || flunk 'a goal-tag note must not be a reason to block'
}

test_goal_tags_untagged_in_one_section_only() {
  new_case
  write_goal_state '- [wtclose の印] PR #700 を読む' $'- 設定を消してよいか\n- 候補を消してよいか'
  run_gate "$(hook_input)"
  assert_exit 0
  out="$(jq -r '.systemMessage' "$case_dir/out")"
  assert_out_has "$(tag_note_of 'ユーザー待ち' 2)"
  ! grep -qF '「次の入口」に' <<<"$out" || flunk 'the section without an untagged item got a note'
  assert_tag_notes 1
  write_goal_state '- PR #700 を読む' '- [ゴール無し] 設定を消してよいか'
  run_gate "$(hook_input)"
  assert_exit 0
  out="$(jq -r '.systemMessage' "$case_dir/out")"
  assert_out_has "$(tag_note_of '次の入口' 1)"
  ! grep -qF '「ユーザー待ち」に' <<<"$out" || flunk 'the section without an untagged item got a note'
  assert_tag_notes 1
}

# Each form alone in "次の入口" must count as one untagged item.
# どの形も、「次の入口」に 1 行だけ書くと、印の無い行 1 行に数える。
test_goal_tags_forms_without_a_tag_are_counted() {
  new_case
  local form
  local -a forms=(
    '- 印の無い行'
    '- [] 中身が空の印'
    '- [ ] チェックボックス'
    '- [  ] 空白だけの印'
    '- [[20261004-note]] 記憶へのリンクで始まる行'
    '- [名前](docs/path.md) を読む [注記] 後ろの角括弧は見ない'
    '- [印]直後が空白でない'
    '- [閉じない印 の行'
    '- [ゴール無し]'
    '-  [ゴール無し] 「- 」の後ろに空白が 2 つ在る'
  )
  for form in "${forms[@]}"; do
    write_goal_state "$form"
    run_gate "$(hook_input)"
    assert_exit 0
    out="$(jq -r '.systemMessage' "$case_dir/out")"
    grep -qF -- "$(tag_note_of '次の入口' 1)" <<<"$out" || flunk "not counted as untagged: $form"
  done
  write_goal_state "$(printf '%s\n' "${forms[@]}" '- [wtclose の印] 印の在る行')"
  run_gate "$(hook_input)"
  assert_exit 0
  out="$(jq -r '.systemMessage' "$case_dir/out")"
  assert_out_has "$(tag_note_of '次の入口' "${#forms[@]}")"
}

# Each form alone in "次の入口" must count as a tagged item.
# どの形も、「次の入口」に 1 行だけ書くと、印の在る行に数える。
test_goal_tags_forms_with_a_tag_are_not_counted() {
  new_case
  local form
  local -a forms=(
    '- [ゴール無し] 1 回で終わる確かめ'
    '- [wtclose の印] 空白を含む印'
    $'- [goal-1]\tタブで区切る'
    '- [wtclose の印] 本文に [別の角括弧] と [名前](path) が在る'
    '- [wtclose の印] 本文の後ろに <!-- 1 行のコメント --> が在る'
  )
  for form in "${forms[@]}"; do
    write_goal_state "$form"
    run_gate "$(hook_input)"
    assert_exit 0
    ! grep -qF -- "$tag_note" "$case_dir/out" || flunk "counted as untagged: $form"
  done
}

# Continuation lines, sub-items, "### " headings, blank lines, HTML comments
# (also one that spans several lines) and "- 無し" / "- なし" are not items.
# 続きの行、字下げした箇条書き、「### 」の小見出し、空行、HTML のコメント(複数の
# 行にまたがる物を含む)、「- 無し」「- なし」は、行に数えない。
test_goal_tags_lines_that_are_not_items_are_not_counted() {
  new_case
  local next waiting
  next="$(printf '%s\n' \
    '### 先にやること' \
    '' \
    '- [wtclose の印] PR #700 を読む' \
    '  続きの行には印を書かない' \
    '  - 字下げした箇条書きにも印を書かない' \
    '' \
    '<!-- - 1 行のコメントの中の行 -->' \
    '<!-- この行より下は、前のセッションから写した行' \
    '- 複数の行にまたがるコメントの中の行' \
    '- [] コメントの中の、中身が空の印' \
    '-->- コメントの中で始まった行は、閉じた後ろも数えない' \
    '### 後でやること' \
    '印の無い、箇条書きでない行')"
  waiting="$(printf '%s\n' '- 無し' '- なし  ')"
  write_goal_state "$next" "$waiting"
  run_gate "$(hook_input)"
  assert_exit 0
  ! grep -qF -- "$tag_note" "$case_dir/out" || flunk 'a line that is not an item was counted'
  assert_tag_notes 0
}

# An inline comment that closes on the line is dropped, and the item is read
# from what is left: the text in front of the comment stays.
# その行の中で閉じるコメントは落とし、残った字で行を読む。コメントの前の本文は残る。
test_goal_tags_item_with_a_comment_at_the_end_is_counted() {
  new_case
  write_goal_state '- 印の無い行 <!-- 補足 -->'
  run_gate "$(hook_input)"
  assert_exit 0
  out="$(jq -r '.systemMessage' "$case_dir/out")"
  assert_out_has '検問を通過した'
  assert_out_has "$(tag_note_of '次の入口' 1)"
  [ "$(jq -r '.failed | length' "$wb/_gate_log.jsonl")" -eq 0 ] || flunk 'no condition may fail'
  # The same line with a tag: the exit code is the same, the note is gone.
  # 同じ行に印を付けると、終了コードは同じで、注意が消える。
  write_goal_state '- [ゴール無し] 印の在る行 <!-- 補足 -->'
  run_gate "$(hook_input)"
  assert_exit 0
  ! grep -qF -- "$tag_note" "$case_dir/out" || flunk 'a tagged item with a comment at the end was counted'
}

# Each form alone in "次の入口": the comments that close on the line are
# dropped before the tag is read, also two of them on one line.
# どの形も「次の入口」に 1 行だけ書く。その行の中で閉じるコメントは、1 行に 2 つ
# 在っても、印を読む前に落とす。
test_goal_tags_inline_comments_are_dropped_before_the_tag_is_read() {
  new_case
  local form
  local -a untagged=(
    '- 印の無い行 <!-- 1 つ目 --> の続き <!-- 2 つ目 -->'
    '- <!-- 先頭のコメント --> 印の無い行'
    '- <!-- 中身がコメントだけの行 -->'
    '- [印 <!-- 閉じる角括弧がコメントの中に在る ] 行 -->'
    '- [<!-- 印の中身がコメントだけ -->] 行'
    '- <!-- [コメントの中の印] --> 印の無い行'
  )
  local -a tagged=(
    '- [wtclose の印] 行 <!-- 1 つ目 --> の続き <!-- 2 つ目 -->'
    '- <!-- 先頭のコメント -->[wtclose の印] 行'
    '- [wtclose <!-- 印の中のコメント -->の印] 行'
    '- [wtclose の印]<!-- 印の直後のコメント --> 行'
  )
  for form in "${untagged[@]}"; do
    write_goal_state "$form"
    run_gate "$(hook_input)"
    assert_exit 0
    out="$(jq -r '.systemMessage' "$case_dir/out")"
    grep -qF -- "$(tag_note_of '次の入口' 1)" <<<"$out" || flunk "not counted as untagged: $form"
  done
  for form in "${tagged[@]}"; do
    write_goal_state "$form"
    run_gate "$(hook_input)"
    assert_exit 0
    ! grep -qF -- "$tag_note" "$case_dir/out" || flunk "counted as untagged: $form"
  done
  write_goal_state '- [ゴール無し] 印の在る行' $'- 無し <!-- 補足 -->\n- <!-- 補足 --> なし'
  run_gate "$(hook_input)"
  assert_exit 0
  ! grep -qF -- "$tag_note" "$case_dir/out" || flunk '"- 無し" with a comment was counted'
}

# "<!--" that does not close on the line of an item is plain text: it opens no
# comment, so the items after it are still counted (a "<!--" quoted in the
# text must not hide the rest of the file).
# 行の中で閉じない「<!--」は、ただの字である。コメントを開かないので、後ろの行は
# 数える(本文に書いた「<!--」が、ファイルの残りを隠してはならない)。
test_goal_tags_inline_comment_that_does_not_close_is_text() {
  new_case
  write_goal_state '- 後ろの節の、印の無い行' "$(printf '%s\n' \
    '- [wtclose の印] 本文に `<!--` と書いた行' \
    '- 印の無い行' \
    '- [印の中に <!-- が在る] 行' \
    '- 閉じない <!-- を持つ、印の無い行' \
    '- 次の行の --> の手前に在る、印の無い行' \
    '  続きの行に --> が在る' \
    '- [ゴール無し] 印の在る行')"
  run_gate "$(hook_input)"
  assert_exit 0
  out="$(jq -r '.systemMessage' "$case_dir/out")"
  assert_out_has "$(tag_note_of 'ユーザー待ち' 3)"
  assert_out_has "$(tag_note_of '次の入口' 1)"
}

# A heading inside a block comment does not end the section: the untagged item
# after the comment is counted, the items inside it are not (PR #1024 review).
# ブロックのコメントの中の見出しは、節を終わらせない。コメントの後ろの印の無い
# 行は数え、コメントの中の行は数えない(PR #1024 のレビュー)。
test_goal_tags_heading_inside_a_comment_does_not_end_the_section() {
  new_case
  write_goal_state "$(printf '%s\n' \
    '- [wtclose の印] コメントの前の、印の在る行' \
    '<!--' \
    '## 古い記録' \
    '- コメントの中の、印の無い行' \
    '# コメントの中の、1 段目の見出し' \
    '- [] コメントの中の、中身が空の印' \
    '-->' \
    '- コメントの後ろの、印の無い行' \
    '- [ゴール無し] コメントの後ろの、印の在る行')"
  run_gate "$(hook_input)"
  assert_exit 0
  out="$(jq -r '.systemMessage' "$case_dir/out")"
  assert_out_has "$(tag_note_of '次の入口' 1)"
  assert_tag_notes 1
}

# The heading of the section inside a block comment is not the section: the
# items under it are not counted, the real section below is read instead.
# ブロックのコメントの中に在る、対象の節の見出しは、節の始まりにならない。その下の
# 行は数えず、後ろに在る本物の節を読む。
test_goal_tags_section_heading_inside_a_comment_is_not_the_section() {
  new_case
  local commented
  commented="$(printf '%s\n' \
    '<!-- 前のセッションの写し' \
    '## 次の入口' \
    '' \
    '- コメントの中の、印の無い行' \
    '- コメントの中の、印の無い行の 2 行目' \
    '## ユーザー待ち' \
    '' \
    '- コメントの中の、印の無い行' \
    '-->')"
  GOALS="$commented" write_goal_state '- [ゴール無し] 本物の節の、印の在る行' '- [ゴール無し] 本物の節の、印の在る行'
  run_gate "$(hook_input)"
  assert_exit 0
  ! grep -qF -- "$tag_note" "$case_dir/out" || flunk 'the items under a commented heading were counted'
  assert_tag_notes 0
  GOALS="$commented" write_goal_state $'- [ゴール無し] 本物の節の、印の在る行\n- 本物の節の、印の無い行' '- [ゴール無し] 本物の節の、印の在る行'
  run_gate "$(hook_input)"
  assert_exit 0
  out="$(jq -r '.systemMessage' "$case_dir/out")"
  assert_out_has "$(tag_note_of '次の入口' 1)"
  ! grep -qF '「ユーザー待ち」に' <<<"$out" || flunk 'the items under a commented heading were counted'
}

# A comment that opens in one section and closes in a later one hides the
# headings between them, as a Markdown renderer does.
# 節をまたいで閉じるコメントは、間の見出しを隠す(Markdown の表示と同じである)。
test_goal_tags_comment_across_sections_hides_the_headings_in_it() {
  new_case
  write_goal_state "$(printf '%s\n' \
    '- コメントの中の、印の無い行' \
    '-->' \
    '- コメントの後ろの、印の無い行')" \
    "$(printf '%s\n' \
    '- コメントの前の、印の無い行' \
    '<!-- ここから、次の入口の途中まで')"
  run_gate "$(hook_input)"
  assert_exit 0
  out="$(jq -r '.systemMessage' "$case_dir/out")"
  assert_out_has "$(tag_note_of 'ユーザー待ち' 2)"
  ! grep -qF '「次の入口」に' <<<"$out" || flunk 'a heading inside a comment started a section'
}

# A block comment that never closes is plain text, so a forgotten "-->" does
# not hide the sections after it: their untagged items are still noted.
# 閉じないブロックのコメントは、ただの字として読む。「-->」を書き忘れても、後ろの
# 節は隠れず、印の無い行は注意に出る。
test_goal_tags_block_comment_that_never_closes_hides_nothing() {
  new_case
  write_goal_state $'- 後ろの節の、印の無い行\n- [ゴール無し] 印の在る行' \
    "$(printf '%s\n' \
    '- [ゴール無し] 印の在る行' \
    '<!-- 閉じ忘れたコメント' \
    '- 閉じないコメントの後ろの、印の無い行')"
  run_gate "$(hook_input)"
  assert_exit 0
  out="$(jq -r '.systemMessage' "$case_dir/out")"
  assert_out_has "$(tag_note_of 'ユーザー待ち' 1)"
  assert_out_has "$(tag_note_of '次の入口' 1)"
  # With a "-->" at the very end the same comment closes and hides both.
  # ファイルの最後に「-->」が在ると、同じコメントが閉じて、両方を隠す。
  printf '%s\n' '-->' >>"$mem/state_commander-proj.md"
  run_gate "$(hook_input)"
  assert_exit 0
  ! grep -qF -- "$tag_note" "$case_dir/out" || flunk 'the items inside a closed comment were counted'
}

# A line that begins with a comment is a comment line as a whole: what follows
# the "-->" on it is not an item.
# コメントで始まる行は、行の全体がコメントである。「-->」の後ろは、行に数えない。
test_goal_tags_line_that_begins_with_a_comment_is_not_an_item() {
  new_case
  write_goal_state "$(printf '%s\n' \
    '- [ゴール無し] 印の在る行' \
    '<!-- 1 行のコメント -->- コメントの後ろの字' \
    '  <!-- 字下げしたコメント -->' \
    '<!-- 1 つ目 --> <!-- 2 つ目が閉じない' \
    '<!-- 複数の行の' \
    'コメント -->- 閉じた行の後ろの字')"
  run_gate "$(hook_input)"
  assert_exit 0
  ! grep -qF -- "$tag_note" "$case_dir/out" || flunk 'a comment line was counted as an item'
  # A comment line that closes on itself opens nothing, also when a later
  # line holds "-->": the item after it is counted.
  # その行の中で閉じるコメントの行は、後ろの行に「-->」が在っても、何も開かない。
  # 後ろの行は数える。
  write_goal_state "$(printf '%s\n' \
    '<!-- 1 行のコメント -->' \
    '- 1 行のコメントの後ろの、印の無い行' \
    '<!-- 複数の行の' \
    'コメント -->')"
  run_gate "$(hook_input)"
  assert_exit 0
  out="$(jq -r '.systemMessage' "$case_dir/out")"
  assert_out_has "$(tag_note_of '次の入口' 1)"
}

# The example of references/goal_tags.md is read as the document says: one
# untagged item in "次の入口" (the example once closed its comment on the line
# that opened it, PR #1024 review).
# references/goal_tags.md の例は、文書の説明のとおりに読まれる。「次の入口」の
# 印の無い行は 1 行である(前は、コメントを開く行でコメントが閉じる例を書いていた。
# PR #1024 のレビュー)。
test_goal_tags_example_of_the_reference_is_read_as_it_says() {
  new_case
  local doc="$script_dir/../references/goal_tags.md" example
  example="$(awk '
    /^### HTML のコメントの読み方/ { on = 1 }
    on && /^```markdown/ { inblock = 1; next }
    on && inblock && /^```/ { exit }
    on && inblock && !/^## / && started { print }
    on && inblock && /^## 次の入口/ { started = 1 }' "$doc")"
  [ -n "$example" ] || flunk "no example under the heading of the comments in $doc"
  write_goal_state "$example"
  run_gate "$(hook_input)"
  assert_exit 0
  out="$(jq -r '.systemMessage' "$case_dir/out")"
  assert_out_has "$(tag_note_of '次の入口' 1)"
}

# The optional section "今やっているゴール" changes neither the verdict nor the
# notes, with tagged and with untagged items.
# 任意の節「今やっているゴール」は、行に印が在っても無くても、判定と注意を変えない。
test_goal_tags_current_goals_section_changes_nothing() {
  new_case
  local with without
  write_goal_state $'- [wtclose の印] PR #700 を読む\n- 印の無い行' '- 設定を消してよいか'
  run_gate "$(hook_input)"
  assert_exit 0
  without="$(jq -r '.systemMessage' "$case_dir/out")"
  GOALS=$'- 表: [wtclose の印] 行をゴールに結ぶ\n- 裏: [herdr の移行] tmux から移す\n- 印の無い行' \
    write_goal_state $'- [wtclose の印] PR #700 を読む\n- 印の無い行' '- 設定を消してよいか'
  run_gate "$(hook_input)"
  assert_exit 0
  with="$(jq -r '.systemMessage' "$case_dir/out")"
  [ "$with" = "$without" ] || flunk "the message differs with the section: $with"
  out="$with"
  assert_out_has "$(tag_note_of '次の入口' 1)"
  assert_out_has "$(tag_note_of 'ユーザー待ち' 1)"
  assert_tag_notes 2
}

test_goal_tags_without_waiting_section_is_silent() {
  new_case
  write_goal_state '- [ゴール無し] 新しいセッションで #700 を委任する'
  assert_file_lacks "$mem/state_commander-proj.md" '## ユーザー待ち'
  run_gate "$(hook_input)"
  assert_exit 0
  ! grep -qF -- "$tag_note" "$case_dir/out" || flunk 'a missing section got a goal-tag note'
  assert_tag_notes 0
  write_goal_state '- 印の無い行'
  run_gate "$(hook_input)"
  assert_exit 0
  out="$(jq -r '.systemMessage' "$case_dir/out")"
  assert_out_has "$(tag_note_of '次の入口' 1)"
  ! grep -qF '「ユーザー待ち」に' <<<"$out" || flunk 'a missing section got a goal-tag note'
  assert_tag_notes 1
}

# P3 keeps its three verdicts without "ユーザー待ち": pass on any non-empty
# section (tagged or not), block on a missing one and on an empty one.
# 「ユーザー待ち」の節が無くても、P3 の 3 つの判定は変わらない。空でない節は印の
# 有無によらず通し、節が無いときと空のときは止める。
test_goal_tags_leave_p3_as_it_was_without_waiting_section() {
  new_case
  write_goal_state '- 印の無い行'
  run_gate "$(hook_input)"
  assert_exit 0
  [ "$(jq -r '.failed | length' "$wb/_gate_log.jsonl")" -eq 0 ] || flunk 'P3 must pass on an untagged item'
  write_goal_state '- [ゴール無し] 印の在る行'
  run_gate "$(hook_input)"
  assert_exit 0
  write_goal_state '<!-- 空 -->'
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '[P3]'
  assert_err_has '「## 次の入口」の節が空'
  assert_err_lacks "$tag_note"
  sed -i '/^## 次の入口/,$d' "$mem/state_commander-proj.md"
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '[P3]'
  assert_err_has '「## 次の入口」の節が無い'
  assert_err_lacks "$tag_note"
  [ "$(tail -n 1 "$wb/_gate_log.jsonl" | jq -r '.failed | join(",")')" = 'P3' ] || flunk 'only P3 may fail'
}

# ---------------------------------------------------------------------------
# P4: open PRs and remaining worktrees / open の PR と残っている worktree
# ---------------------------------------------------------------------------
test_p4_unlisted_pr_and_worktree_block() {
  new_case
  local wt
  wt="$(add_worktree feat/x)"
  add_pr 12 feat/x
  write_state </dev/null
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has 'open の PR #12(feat/x)が'
  assert_err_has "残っている worktree $wt(feat/x)が"
}

test_p4_listed_with_kinds_passes() {
  new_case
  local wt
  wt="$(add_worktree feat/x)"
  add_pr 12 feat/x
  printf -- '- [マージ待ち] PR #12 CI 待ち\n- [worker 稼働中] worktree `%s` 実装中\n' "$wt" | write_state
  run_gate "$(hook_input)"
  assert_exit 0
}

test_p4_mixed_with_other_sessions_items() {
  # PRs and worktrees the commander did not create (another session, the flake.lock bot)
  # 司令塔が作っていない PR と worktree(別のセッション、flake.lock を更新する CI)
  new_case
  local mine others
  mine="$(add_worktree feat/mine)"
  others="$(add_worktree fix/other_session)"
  add_pr 20 feat/mine
  add_pr 21 update_flake_lock_action
  add_pr 22 fix/other_session
  {
    printf -- '- [レビュー待ち] PR #20\n- [worker 稼働中] worktree %s\n' "$mine"
    printf -- '- [別のセッションの管轄] PR #21 flake.lock の自動 PR\n'
    printf -- '- [別のセッションの管轄] PR #22\n- [別のセッションの管轄] worktree %s\n' "$others"
  } | write_state
  run_gate "$(hook_input)"
  assert_exit 0
}

test_p4_unknown_kind_blocks() {
  new_case
  add_pr 12 feat/x
  printf -- '- [あとで見る] PR #12\n' | write_state
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '4 つの種類のどれでもない: - [あとで見る] PR #12'
}

test_p4_written_but_not_real_is_recorded_not_blocked() {
  new_case
  printf -- '- [マージ待ち] PR #99\n- [worker 稼働中] worktree /nowhere/wt\n' | write_state
  run_gate "$(hook_input)"
  assert_exit 0
  assert_file_has "$wb/_gate_log.jsonl" 'PR #99 は、このリポジトリでは open ではない'
  assert_file_has "$wb/_gate_log.jsonl" 'worktree /nowhere/wt は、このリポジトリの git worktree list に無い'
}

test_p4_qualifier_omitted_and_own_qualifier_behave_the_same() {
  new_case
  add_pr 12 feat/x
  add_pr 13 feat/y
  printf -- '- [マージ待ち] PR #12\n- [マージ待ち] PR o/proj#13\n' | write_state
  run_gate "$(hook_input)"
  assert_exit 0
  # The own qualifier is matched case-insensitively and still checked against gh.
  # 自分のリポジトリの修飾子は大文字小文字を区別せず、gh の実物と照合される。
  printf -- '- [マージ待ち] PR O/Proj#12\n' | write_state
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has 'open の PR #13(feat/y)が'
  assert_err_lacks 'open の PR #12'
}

test_p4_other_repository_line_is_recorded_not_checked() {
  new_case
  printf -- '- [マージ待ち] PR other/infra#5 別のリポジトリ\n' | write_state
  run_gate "$(hook_input)"
  assert_exit 0
  assert_file_has "$wb/_gate_log.jsonl" '他のリポジトリ other/infra の PR #5 は、実物と照合していない'
}

test_p4_other_repository_line_still_needs_a_kind() {
  new_case
  printf -- '- [たぶん] PR other/infra#5\n' | write_state
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '[P4]'
}

# ---------------------------------------------------------------------------
# P8: gh failures / gh の失敗
# ---------------------------------------------------------------------------
test_p8_gh_failure_blocks_without_record() {
  new_case
  write_state </dev/null
  FAKE_GH_MODE=fail run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '[P8]'
  assert_err_has 'error connecting to api.github.com'
  assert_err_has '- [PR の状態は未確認] 2026-10-04 18:30'
}

test_p8_gh_failure_passes_with_todays_record() {
  new_case
  printf -- '- [PR の状態は未確認] 2026-10-04 18:25 gh が通らない\n' | write_state
  FAKE_GH_MODE=fail run_gate "$(hook_input)"
  assert_exit 0
  assert_out_has 'P8:'
}

test_p8_old_record_blocks() {
  new_case
  printf -- '- [PR の状態は未確認] 2026-10-01 10:00\n' | write_state
  FAKE_GH_MODE=fail run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '今日の日付ではない'
}

test_p8_gh_failure_still_checks_worktrees() {
  new_case
  add_worktree feat/x >/dev/null
  printf -- '- [PR の状態は未確認] 2026-10-04 18:25\n' | write_state
  FAKE_GH_MODE=fail run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '[P4] 残っている worktree'
  assert_err_lacks '[P8]'
}

test_p8_missing_gh_is_handled() {
  new_case
  write_state </dev/null
  GH_CMD="$root/no-such-gh" run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '[P8] gh で PR の状態を確かめられなかった: gh コマンドが見つからない'
}

# ---------------------------------------------------------------------------
# P5: background waits / 裏の待ち受け
# ---------------------------------------------------------------------------
test_p5_blocks_running_background_task() {
  new_case
  write_state </dev/null
  run_gate "$(hook_input '[{"id":"b1","type":"shell","status":"running","description":"wait worker","command":"herdr agent wait claude-x"}]')"
  assert_exit 2
  assert_err_has '[P5]'
  assert_err_has 'herdr agent wait claude-x'
}

test_p5_blocks_session_cron() {
  new_case
  write_state </dev/null
  run_gate "$(hook_input '[]' '[{"id":"c1","schedule":"*/5 * * * *","recurring":true,"prompt":"check CI"}]')"
  assert_exit 2
  assert_err_has '[P5]'
  assert_err_has 'check CI'
}

test_p5_ignores_finished_task() {
  new_case
  write_state </dev/null
  run_gate "$(hook_input '[{"id":"b1","type":"shell","status":"completed","description":"done","command":"true"}]')"
  assert_exit 0
}

test_p5_missing_field_is_recorded_not_blocked() {
  new_case
  write_state </dev/null
  run_gate "$(printf '{"session_id":"%s","cwd":"%s","hook_event_name":"Stop"}' "$session" "$repo")"
  assert_exit 0
  assert_out_has 'background_tasks が無い'
}

test_p5_without_jq_is_recorded_not_blocked() {
  new_case
  write_state </dev/null
  local input
  input="$(hook_input '[{"id":"b1","type":"shell","status":"running","description":"x","command":"sleep 9"}]')"
  rc=0
  PATH="$root/nojq-bin" WTCLOSE_VAULT="$vault" WTCLOSE_NOW="$now" WTCLOSE_GH="$root/bin/fake_gh" \
    "$root/nojq-bin/bash" "$gate" <<<"$input" >"$case_dir/out" 2>"$case_dir/err" || rc=$?
  out="$(cat "$case_dir/out")"
  err="$(cat "$case_dir/err")"
  assert_exit 0
  assert_err_lacks 'command not found'
  assert_out_has 'jq が無い'
}

# p5_task <id> <command>: a running background task as JSON / 走っている裏タスクの JSON
p5_task() {
  jq -cn --arg id "$1" --arg command "$2" '{id: $id, type: "shell", status: "running", description: "wait", command: $command}'
}

# p5_line <rearm value>: a worker line / worker の行
p5_line() {
  printf -- '- claude-x(pane w1:p2、待っているもの: CI、張り直し: `%s`)' "$1"
}

p5_cmd='herdr agent wait claude-x --until working && herdr agent wait claude-x'
p5_multiline=$'# gotcha: 確かめてから仕掛ける\nAGENT_NAME=claude-x\nherdr agent get "$AGENT_NAME"\n\nherdr agent wait "$AGENT_NAME"'
p5_multiline_value='# gotcha: 確かめてから仕掛ける⏎AGENT_NAME=claude-x⏎herdr agent get "$AGENT_NAME"⏎⏎herdr agent wait "$AGENT_NAME"'

test_p5_exact_command_passes() {
  new_case
  write_workers "$(p5_line "$p5_cmd")"
  run_gate "$(hook_input "[$(p5_task b1 "$p5_cmd")]")"
  assert_exit 0
  assert_out_has 'P5: 待ち受け 1 件は張り直し方が書いてあるので通した'
}

test_p5_spaces_and_line_continuations_are_normalized() {
  local command
  for command in "herdr  agent   wait claude-x --until working && herdr agent wait claude-x" \
    $'  herdr agent wait claude-x --until working \\\n  && herdr agent wait claude-x  ' \
    $'herdr agent wait claude-x --until working\n&&\therdr agent wait claude-x'; do
    new_case
    write_workers "$(p5_line "$p5_cmd")"
    run_gate "$(hook_input "[$(p5_task b1 "$command")]")"
    assert_exit 0
    assert_out_has '待ち受け 1 件は張り直し方が書いてあるので通した'
  done
}

test_p5_rearm_value_is_normalized_too() {
  new_case
  write_workers "$(p5_line "  herdr  agent wait claude-x --until working  &&  herdr agent wait claude-x ")"
  run_gate "$(hook_input "[$(p5_task b1 "$p5_cmd")]")"
  assert_exit 0
}

test_p5_other_monitor_passes_when_the_same_text_is_written() {
  local command='herdr agent wait claude-x && gh pr checks 700 --watch'
  new_case
  write_workers "$(p5_line "$command")"
  run_gate "$(hook_input "[$(p5_task b1 "$command")]")"
  assert_exit 0
  assert_out_has '待ち受け 1 件は張り直し方が書いてあるので通した'
}

test_p5_one_different_character_blocks_with_the_original_form() {
  new_case
  write_workers "$(p5_line 'herdr agent wait claude-y')"
  run_gate "$(hook_input "[$(p5_task b1 $'herdr  agent wait \\\n  claude-x')]")"
  assert_exit 2
  assert_err_has '[P5] 裏タスクの command が「## 稼働中の worker」の 張り直し: の値と一致しない'
  assert_err_has '裏タスク b1'
  assert_err_has '- <worker の名前>(pane <pane_id>、worktree <path>、指示書 <path>、待っているもの: <何>、張り直し: `herdr  agent wait \⏎  claude-x`)'
}

test_p5_multiline_command_passes_with_newline_marks() {
  new_case
  write_workers "$(p5_line "$p5_multiline_value")"
  run_gate "$(hook_input "[$(p5_task b1 "$p5_multiline")]")"
  assert_exit 0
  assert_out_has '待ち受け 1 件は張り直し方が書いてあるので通した'
}

test_p5_multiline_command_is_shown_with_newline_marks() {
  new_case
  write_workers '- claude-y(pane w1:p3)'
  run_gate "$(hook_input "[$(p5_task b1 "$p5_multiline")]")"
  assert_exit 2
  assert_err_has "張り直し: \`$p5_multiline_value\`)"
}

test_p5_newline_marks_in_the_fail_message_restore_the_command() {
  local value
  new_case
  write_workers '- claude-y(pane w1:p3)'
  run_gate "$(hook_input "[$(p5_task b1 "$p5_multiline")]")"
  assert_exit 2
  value="$(grep -F '<worker の名前>' <<<"$err" | sed -e 's/^.*張り直し: `//' -e 's/`)$//')"
  [ "${value//⏎/$'\n'}" = "$p5_multiline" ] || flunk "not restored: $value"
}

test_p5_line_continuation_passes_when_copied_from_the_fail_message() {
  local command=$'herdr agent wait claude-x --until working \\\n  && herdr agent wait claude-x' line
  new_case
  write_workers '- claude-y(pane w1:p3)'
  run_gate "$(hook_input "[$(p5_task b1 "$command")]")"
  assert_exit 2
  assert_err_has 'working \⏎  && herdr'
  line="$(grep -F '<worker の名前>' <<<"$err" | sed 's/^ *//')"
  write_workers "$line"
  run_gate "$(hook_input "[$(p5_task b1 "$command")]")"
  assert_exit 0
}

test_p5_the_line_in_the_fail_message_passes_when_copied() {
  local command='herdr agent wait "$(pick)" > `date`.json && echo '"'"'# x'"'"' \ y' line
  new_case
  write_workers '- claude-y(pane w1:p3)'
  run_gate "$(hook_input "[$(p5_task b1 "$command")]")"
  assert_exit 2
  line="$(grep -F '<worker の名前>' <<<"$err" | sed 's/^ *//')"
  [ -n "$line" ] || flunk 'no line to copy'
  write_workers "$line"
  run_gate "$(hook_input "[$(p5_task b1 "$command")]")"
  assert_exit 0
}

test_p5_task_without_a_command_blocks() {
  local task
  for task in '{"id":"b1","status":"running","description":"herdr agent wait claude-x"}' \
    '{"id":"b1","status":"running","description":"herdr agent wait claude-x","command":""}' \
    '{"id":"b1","status":"running","description":"herdr agent wait claude-x","command":"  "}'; do
    new_case
    write_workers "$(p5_line 'herdr agent wait claude-x')"
    run_gate "$(hook_input "[$task]")"
    assert_exit 2
    assert_err_has '[P5] 張り直しの形が無い裏の待ち受けが残っている'
    assert_err_has '裏タスク b1'
    assert_err_lacks '通した'
  done
}

test_p5_rearm_value_needs_backticks() {
  local line
  for line in '- claude-x(pane w1:p2、張り直し: herdr agent wait claude-x)' \
    '- claude-x(pane w1:p2、張り直し: `herdr agent wait claude-x)' \
    '- claude-x(pane w1:p2、張り直し: ``)' \
    '- claude-x(pane w1:p2、張り直し: `⏎`)' \
    '- claude-x(pane w1:p2、`herdr agent wait claude-x`)'; do
    new_case
    write_workers "$line"
    run_gate "$(hook_input "[$(p5_task b1 'herdr agent wait claude-x')]")"
    assert_exit 2
    assert_err_has '[P5] 裏タスクの command が'
    assert_err_lacks '通した'
  done
}

test_p5_one_of_two_tasks_uncovered_blocks() {
  new_case
  write_workers "$(p5_line 'herdr agent wait claude-x')"
  run_gate "$(hook_input "[$(p5_task b1 'herdr agent wait claude-x'),$(p5_task b2 'herdr agent wait claude-y')]")"
  assert_exit 2
  assert_err_has '裏タスク b2'
  assert_err_lacks '裏タスク b1'
  assert_err_has '張り直し: `herdr agent wait claude-y`)'
  assert_err_lacks '通した'
}

test_p5_two_covered_tasks_pass_and_are_counted() {
  new_case
  write_workers "$(p5_line 'herdr agent wait claude-x')"$'\n'"$(p5_line 'gh pr checks 700 --watch')"
  run_gate "$(hook_input "[$(p5_task b1 'herdr agent wait claude-x'),$(p5_task b2 'gh pr checks 700 --watch')]")"
  assert_exit 0
  assert_out_has '待ち受け 2 件は張り直し方が書いてあるので通した'
}

test_p5_cron_blocks_even_with_a_rearm_line() {
  new_case
  write_workers "$(p5_line 'check CI')"
  run_gate "$(hook_input "[$(p5_task b1 'check CI')]" '[{"id":"c1","schedule":"*/5 * * * *","recurring":true,"prompt":"check CI"}]')"
  assert_exit 2
  assert_err_has '[P5] 張り直しの形が無い裏の待ち受けが残っている'
  assert_err_has '予約 c1'
  assert_err_lacks '通した'
}

test_p5_finished_task_needs_no_rearm() {
  new_case
  write_state </dev/null
  run_gate "$(hook_input '[{"id":"b1","status":"completed","command":"herdr agent wait claude-x"}]')"
  assert_exit 0
}

test_p5_check_notes_a_worker_line_without_a_rearm_value() {
  local line
  for line in '- claude-x(pane w1:p2、待っているもの: CI)' '- claude-x(pane w1:p2、張り直し: herdr agent wait claude-x)'; do
    new_case
    write_workers "$line"
    run_check
    assert_exit 0
    assert_out_has '稼働中の worker に張り直し方が無い行がある。待ち受けを残して締めるなら書く'
  done
}

test_p5_check_stays_quiet_when_every_worker_line_has_a_rearm_value() {
  new_case
  write_workers "$(p5_line "$p5_cmd")"
  run_check
  assert_exit 0
  ! grep -qF '張り直し方が無い行' <<<"$out" || flunk 'unexpected note about rearm'
}

test_p5_check_ignores_non_list_lines_of_workers() {
  new_case
  write_state </dev/null
  run_check
  assert_exit 0
  ! grep -qF '張り直し方が無い行' <<<"$out" || flunk 'unexpected note about rearm'
}

# ---------------------------------------------------------------------------
# P6 and P7: reachability / 到達の一覧
# ---------------------------------------------------------------------------
test_p6_reachability_by_every_link_kind() {
  new_case
  wb_file 20261001-brief-abs.md brief feat/a 2026-09-01
  wb_file 20261001-brief-wiki.md brief feat/b 2026-09-01
  printf -- '---\nname: verdict-by-name\ntype: agent-workbench\nkind: verdict\nunit: feat/c\ncreated: 2026-09-01\n---\n' >"$wb/named.md"
  wb_file 20261001-report-rel.md report feat/d 2026-09-01
  wb_file 20261001-memorial-note.md memorial feat/e 2026-09-01 'ログ: [待ち受け](logs/wait.log)'
  mkdir -p "$wb/logs" && echo '{}' >"$wb/logs/wait.log"
  wb_file 20261001-brief-orphan.md brief feat/f 2026-09-01
  printf -- '- [[verdict-by-name]] と [[20261001-brief-wiki|指示書]]\n- [報告](../workbench/proj/20261001-report-rel.md)\n' >"$mem/project_x.md"
  printf -- '供養: ~/Documents/x/AgentMemory/workbench/proj/20261001-memorial-note.md、以上\n' \
    >"$vault/Zettelkasten/ResearchNotes/ClaudeCodeSession-20261004-X.md"
  printf -- '- 指示書は %s\n' "$wb/20261001-brief-abs.md" | write_state
  run_gate "$(hook_input)"
  assert_exit 0
  assert_state 20261001-brief-abs.md reached
  assert_state 20261001-brief-wiki.md reached
  assert_state named.md reached
  assert_state 20261001-report-rel.md reached
  assert_state 20261001-memorial-note.md reached
  assert_state logs/wait.log reached
  assert_state 20261001-brief-orphan.md candidate
  assert_file_has "$wb/_reachability.md" '| `20261001-brief-orphan.md` | 2026-09-01 | 33 |'
}

test_p6_dormant_boundary_is_14_days() {
  new_case
  write_state </dev/null
  wb_file d14.md brief feat/a 2026-09-20
  wb_file d15.md brief feat/b 2026-09-19
  run_gate "$(hook_input)"
  assert_state d14.md 'dormant 14d'
  assert_state d15.md 'candidate 15d'
}

test_p6_last_reached_date_is_kept_between_runs() {
  new_case
  wb_file brief.md brief feat/a 2026-09-01
  now='2026-09-10 10:00'
  printf -- "- [[brief]]\n" | write_state state_commander-proj.md '2026-09-10 09:00'
  run_gate "$(hook_input)"
  assert_state brief.md reached
  now='2026-10-04 18:30'
  write_state </dev/null
  run_gate "$(hook_input)"
  [ "$(row brief.md 2)" = '2026-09-10' ] || flunk "last_reached: want 2026-09-10, got $(row brief.md 2)"
  assert_state brief.md 'candidate 24d'
}

test_p6_open_units_are_held() {
  new_case
  local wt
  wt="$(add_worktree feat/live)"
  add_pr 30 feat/pr_branch
  printf -- '- [マージ待ち] PR #30\n- [worker 稼働中] worktree %s\n' "$wt" | write_state
  wb_file by-branch.md brief feat/live 2026-08-01 '[ログ](by-branch.log)'
  echo x >"$wb/by-branch.log"
  wb_file by-pr.md verdict '#30' 2026-08-01
  wb_file by-pr-branch.md brief feat/pr_branch 2026-08-01
  wb_file by-own-qualifier.md verdict 'o/proj#30' 2026-08-01
  wb_file closed.md brief feat/gone 2026-08-01
  run_gate "$(hook_input)"
  assert_exit 0
  assert_state by-branch.md held
  assert_state by-branch.log held
  assert_state by-pr.md held
  assert_state by-pr-branch.md held
  assert_state by-own-qualifier.md held
  assert_state closed.md candidate
}

test_p6_other_repository_unit_is_not_held() {
  new_case
  write_state </dev/null
  wb_file other-pr.md verdict 'other/infra#30' 2026-08-01
  wb_file other-branch.md brief 'other/infra@feat/live' 2026-08-01
  run_gate "$(hook_input)"
  assert_state other-pr.md candidate
  assert_state other-branch.md candidate
  [[ "$(row other-pr.md 4)" == *'他のリポジトリ other/infra の単位で、open かどうかは確かめていない'* ]] \
    || flunk "note of other-pr.md: $(row other-pr.md 4)"
}

test_p6_gh_failure_holds_pr_units() {
  new_case
  printf -- '- [PR の状態は未確認] 2026-10-04 18:25\n' | write_state
  wb_file by-pr.md verdict '#30' 2026-08-01
  FAKE_GH_MODE=fail run_gate "$(hook_input)"
  assert_exit 0
  assert_state by-pr.md held
}

test_p6_stale_state_file_is_not_a_root() {
  new_case
  write_state </dev/null
  write_state state_commander-proj-2.md '2026-09-15 10:00' 'old-session' </dev/null
  printf -- '- [[from-stale]]\n' >>"$mem/state_commander-proj-2.md"
  write_state state_commander-proj-3.md 'いつか' 'odd-session' </dev/null
  printf -- '- [[from-unreadable]]\n' >>"$mem/state_commander-proj-3.md"
  wb_file from-stale.md brief feat/a 2026-08-01
  wb_file from-unreadable.md brief feat/b 2026-08-01
  run_gate "$(hook_input)"
  assert_exit 0
  assert_state from-stale.md candidate
  assert_state from-unreadable.md reached
  assert_file_has "$wb/_reachability.md" "| \`$mem/state_commander-proj-2.md\` | 2026-09-15 10:00 | 19 |"
  assert_file_has "$wb/_reachability.md" 'state_commander-proj-3.md` は as_of が読めないので'
  [ -f "$mem/state_commander-proj-2.md" ] || flunk 'the gate deleted a stale state file'
}

test_p6_nested_stale_state_file_is_not_a_root() {
  new_case
  write_state_nested </dev/null
  write_state_nested state_commander-proj-2.md '2026-09-15 10:00' 'old-session' </dev/null
  printf -- '- [[from-stale]]\n' >>"$mem/state_commander-proj-2.md"
  write_state_nested state_commander-proj-3.md 'いつか' 'odd-session' </dev/null
  printf -- '- [[from-unreadable]]\n' >>"$mem/state_commander-proj-3.md"
  wb_file from-stale.md brief feat/a 2026-08-01
  wb_file from-unreadable.md brief feat/b 2026-08-01
  run_gate "$(hook_input)"
  assert_exit 0
  assert_state from-stale.md candidate
  assert_state from-unreadable.md reached
  assert_file_has "$wb/_reachability.md" "| \`$mem/state_commander-proj-2.md\` | 2026-09-15 10:00 | 19 |"
  assert_file_has "$wb/_reachability.md" 'state_commander-proj-3.md` は as_of が読めないので'
}

test_p6_gate_never_deletes_work_products() {
  new_case
  write_state </dev/null
  wb_file old.md brief feat/a 2026-01-01
  local before after
  before="$(find "$vault" -type f ! -name '_reachability.md' ! -name '_gate_log.jsonl' | sort)"
  run_gate "$(hook_input)"
  after="$(find "$vault" -type f ! -name '_reachability.md' ! -name '_gate_log.jsonl' | sort)"
  [ "$before" = "$after" ] || flunk 'files changed under the vault'
  assert_state old.md candidate
}

test_p6_list_and_log_are_not_work_products() {
  new_case
  write_state </dev/null
  run_gate "$(hook_input)"
  run_gate "$(hook_input)"
  assert_file_lacks "$wb/_reachability.md" '| `_reachability.md`'
  assert_file_lacks "$wb/_reachability.md" '| `_gate_log.jsonl`'
}

test_p7_unwritable_workbench_blocks() {
  new_case
  write_state </dev/null
  mkdir -p "$wb"
  chmod 555 "$wb"
  run_gate "$(hook_input)"
  chmod 755 "$wb"
  if [ "$(id -u)" -eq 0 ]; then return 0; fi # root ignores permissions / root は権限を無視する
  assert_exit 2
  assert_err_has '[P7]'
  assert_err_has '[P6]'
}

# ---------------------------------------------------------------------------
# Unreadable files and unexpected failures / 読めないファイルと想定外の失敗
# exit 2 must only mean "conditions are unmet, here is how to pass".
# exit 2 は「条件がそろっていない。こう書けば通る」のときだけに使う。
# ---------------------------------------------------------------------------
is_root() { [ "$(id -u)" -eq 0 ]; } # root ignores permissions / root は権限を無視する

test_unreadable_own_state_blocks_with_reason() {
  new_case
  is_root && return 0
  write_state </dev/null
  chmod 000 "$mem/state_commander-proj.md"
  run_gate "$(hook_input)"
  chmod 644 "$mem/state_commander-proj.md"
  assert_exit 2
  assert_err_has "[P1] 状態ファイル $mem/state_commander-proj.md を読めない"
  assert_err_has "chmod u+r $mem/state_commander-proj.md"
  assert_err_lacks 'awk: fatal'
  [ "$(wc -l <"$wb/_gate_log.jsonl")" -eq 1 ] || flunk 'the block was not recorded'
}

test_unreadable_other_state_is_noted() {
  new_case
  is_root && return 0
  write_state </dev/null
  write_state state_other.md '2026-10-04 12:00' 'other-session' </dev/null
  chmod 000 "$mem/state_other.md"
  run_gate "$(hook_input)"
  chmod 644 "$mem/state_other.md"
  assert_exit 0
  assert_out_has 'state_other.md を読めないので、根として扱えなかった'
}

test_unreadable_workbench_dir_is_skipped() {
  new_case
  is_root && return 0
  write_state </dev/null
  mkdir -p "$wb/locked"
  wb_file ok.md brief feat/a 2026-10-01
  chmod 000 "$wb/locked"
  run_gate "$(hook_input)"
  chmod 755 "$wb/locked"
  assert_exit 0
  assert_out_has 'P7: 作業記憶の中の読めない場所を飛ばした'
  assert_state ok.md dormant
  [ "$(wc -l <"$wb/_gate_log.jsonl")" -eq 1 ] || flunk 'the run was not recorded'
}

test_unreadable_work_product_is_noted() {
  new_case
  is_root && return 0
  write_state </dev/null
  wb_file secret.md brief feat/a 2026-10-01
  chmod 000 "$wb/secret.md"
  run_gate "$(hook_input)"
  chmod 644 "$wb/secret.md"
  assert_exit 0
  [[ "$(row secret.md 4)" == *'読めないので frontmatter を確かめていない'* ]] || flunk "note: $(row secret.md 4)"
}

test_unexpected_failure_exits_1_and_is_recorded() {
  new_case
  write_state </dev/null
  WTCLOSE_FAULT=2 run_gate "$(hook_input)"
  assert_exit 1
  assert_err_has 'wtclose の検問は、条件を確かめられなかった'
  assert_err_has '終了コード 2'
  assert_err_has 'このターンは止めない'
  [ "$(jq -r '.result' "$wb/_gate_log.jsonl")" = 'error' ] || flunk 'error was not recorded'
}

test_failed_as_of_read_exits_1_and_is_recorded() {
  new_case
  write_state state_a.md '2026-10-04 09:00' 'x' </dev/null
  write_state state_b.md '2026-10-04 18:00' 'y' </dev/null
  write_state state_c.md '2026-10-04 12:00' 'z' </dev/null
  mkdir -p "$wb" "$case_dir/failawk-bin"
  # A fake awk that fails only the n-th read of as_of by fm_get (FAIL_AT = n).
  # Failing each read in turn shows that none of them is swallowed, e.g. by a
  # command substitution inside a condition.
  # fm_get が as_of を読む n 回目だけ失敗する偽の awk(FAIL_AT = n)。読む呼び出しを
  # 1 つずつ失敗させ、どれも握りつぶされない(条件式の中の置換など)ことを確かめる。
  cat >"$case_dir/failawk-bin/awk" <<EOF
#!/usr/bin/env bash
case " \$* " in
  *' key=as_of '*)
    n=\$((\$(cat "$case_dir/awk_count" 2>/dev/null || echo 0) + 1))
    echo "\$n" >"$case_dir/awk_count"
    if [ "\$n" -eq "\${FAIL_AT:-0}" ]; then : >"$case_dir/awk_failed"; exit 7; fi
    ;;
esac
exec "$(command -v awk)" "\$@"
EOF
  chmod +x "$case_dir/failawk-bin/awk"
  local n input name="$current" covered=''
  input="$(printf '{"cwd":"%s","background_tasks":[]}' "$repo")"
  for n in $(seq 1 20); do
    current="$name (read #$n of as_of failed)"
    rm -f "$case_dir/awk_count" "$case_dir/awk_failed" "$wb/_gate_log.jsonl"
    rc=0
    PATH="$case_dir/failawk-bin:$PATH" FAIL_AT="$n" WTCLOSE_VAULT="$vault" WTCLOSE_NOW="$now" \
      WTCLOSE_GH="$root/bin/fake_gh" bash "$gate" <<<"$input" >"$case_dir/out" 2>"$case_dir/err" || rc=$?
    out="$(cat "$case_dir/out")"
    err="$(cat "$case_dir/err")"
    # Every read has been failed once / すべての読み取りを 1 回ずつ失敗させ終えた
    [ -f "$case_dir/awk_failed" ] || { covered=1; break; }
    [ "$rc" -ne 2 ] || flunk 'the gate must not exit 2'
    assert_exit 1
    assert_err_has 'wtclose の検問は、条件を確かめられなかった'
    [[ "$err" =~ [0-9]+\ 行目、終了コード\ 7 ]] || flunk 'stderr lacks the line number and the exit code'
    [ "$(jq -r '.result' "$wb/_gate_log.jsonl")" = 'error' ] || flunk 'error was not recorded'
  done
  current="$name"
  [ "$n" -gt 3 ] || flunk "as_of was read only $((n - 1)) times; the fake awk did not take effect"
  [ -n "$covered" ] || flunk 'as_of was read 20 times or more'
}

test_unexpected_failure_before_places_exits_1() {
  new_case
  now='bogus'
  run_gate "$(hook_input)"
  assert_exit 1
  assert_err_has 'wtclose の検問は、条件を確かめられなかった'
}

test_log_escapes_control_characters() {
  new_case
  write_state </dev/null
  FAKE_GH_MODE=ansi run_gate "$(hook_input)"
  assert_exit 2
  jq -e . "$wb/_gate_log.jsonl" >/dev/null || flunk 'log line is not valid JSON'
  jq -r '.reasons[]' "$wb/_gate_log.jsonl" | grep -qF 'gh pr list が失敗した' || flunk 'reason is missing'
}

test_vault_below_a_dot_directory() {
  new_case
  mkdir -p "$case_dir/.hidden"
  mv "$vault" "$case_dir/.hidden/vault"
  vault="$case_dir/.hidden/vault"
  mem="$vault/AgentMemory/proj"
  wb="$vault/AgentMemory/workbench/proj"
  printf -- '- [[linked]]\n' | write_state
  wb_file linked.md brief feat/a 2026-09-01
  run_gate "$(hook_input)"
  assert_exit 0
  assert_state linked.md reached
}

# ---------------------------------------------------------------------------
# Temporary list file, impossible times, paths with spaces (review 2)
# 一覧の一時ファイル、存在しない日時、空白を含むパス(レビュー 2)
# ---------------------------------------------------------------------------
assert_no_temp_list() {
  local left
  left="$(find "$wb" -maxdepth 1 -name '._reachability.md.*' 2>/dev/null)"
  [ -z "$left" ] || flunk "temporary list left behind: $left"
}

test_temp_list_never_left_behind() {
  new_case
  run_gate "$(hook_input)"          # block / 停止
  assert_exit 2
  assert_no_temp_list
  write_state </dev/null
  run_gate "$(hook_input)"          # pass / 通過
  assert_exit 0
  assert_no_temp_list
  WTCLOSE_FAULT=2 run_gate "$(hook_input)" # unexpected exit / 想定外の終了
  assert_exit 1
  assert_no_temp_list
  rm -f "$wb/_reachability.md"
  mkdir -p "$wb/_reachability.md/x"  # the rename fails / 置き換えが失敗する
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '[P7] 一覧'
  assert_no_temp_list
}

test_concurrent_gates_both_write_a_whole_list() {
  new_case
  write_state </dev/null
  wb_file a.md brief feat/a 2026-10-01
  local i rc1 rc2
  for i in 1 2 3; do
    rc1=0
    rc2=0
    WTCLOSE_VAULT="$vault" WTCLOSE_NOW="$now" WTCLOSE_GH="$root/bin/fake_gh" \
      bash "$gate" <<<"$(hook_input)" >/dev/null 2>"$case_dir/e1" &
    local p1=$!
    WTCLOSE_VAULT="$vault" WTCLOSE_NOW="$now" WTCLOSE_GH="$root/bin/fake_gh" \
      bash "$gate" <<<"$(hook_input)" >/dev/null 2>"$case_dir/e2" &
    local p2=$!
    wait "$p1" || rc1=$?
    wait "$p2" || rc2=$?
    if [ "$rc1" -ne 0 ] || [ "$rc2" -ne 0 ]; then flunk "run $i: rc1=$rc1 rc2=$rc2 $(cat "$case_dir/e1" "$case_dir/e2")"; fi
    assert_file_has "$wb/_reachability.md" '| `a.md` |'
    assert_no_temp_list
  done
}

test_impossible_times_are_unreadable() {
  new_case
  write_state state_commander-proj.md '2026-10-04 99:99' </dev/null
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has "as_of が読めない(値: '2026-10-04 99:99')"
  write_state </dev/null
  write_state state_other.md '2026-02-30 10:00' 'other-session' </dev/null
  run_gate "$(hook_input)"
  assert_exit 0
  assert_file_has "$wb/_reachability.md" 'state_other.md` は as_of が読めないので'
}

test_p8_impossible_time_blocks() {
  new_case
  printf -- '- [PR の状態は未確認] 2026-10-04 99:99\n' | write_state
  FAKE_GH_MODE=fail run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '[P8]'
}

test_p4_worktree_path_with_spaces() {
  new_case
  local wt="$case_dir/My Repo/wt x"
  mkdir -p "$case_dir/My Repo"
  git -C "$repo" worktree add -q -b feat/space "$wt"
  printf -- '- [worker 稼働中] worktree `%s` 実装中\n' "$wt" | write_state
  run_gate "$(hook_input)"
  assert_exit 0
  printf -- '- [worker 稼働中] worktree %s\n' "$wt" | write_state
  run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has "残っている worktree $wt(feat/space)が"
  assert_err_has "worktree \`$wt\` <補足>"
}

# ---------------------------------------------------------------------------
# Record / 記録
# ---------------------------------------------------------------------------
test_log_records_blocks_and_passes() {
  new_case
  run_gate "$(hook_input)"
  write_state </dev/null
  run_gate "$(hook_input)"
  [ "$(wc -l <"$wb/_gate_log.jsonl")" -eq 2 ] || flunk 'want 2 log lines'
  jq -e . "$wb/_gate_log.jsonl" >/dev/null || flunk 'log is not valid JSON lines'
  [ "$(jq -r '.result' "$wb/_gate_log.jsonl" | paste -sd, -)" = 'block,pass' ] || flunk 'results'
  # Without a state file both P1 and P3 are unmet / 状態ファイルが無いと P1 と P3 がそろわない
  [ "$(head -n 1 "$wb/_gate_log.jsonl" | jq -r '.failed | join(",")')" = 'P1,P3' ] || flunk 'failed ids'
  [ "$(head -n 1 "$wb/_gate_log.jsonl" | jq -r '.session_id')" = "$session" ] || flunk 'session_id'
}

# ---------------------------------------------------------------------------
# Record of what P5 looked at (p5_items) / P5 が見た物の記録(p5_items)
# ---------------------------------------------------------------------------
# assert_last_log <jq filter> [jq args...]: the filter holds on the last log line.
# 記録の最後の行が jq のフィルタを満たすことを確かめる。
assert_last_log() {
  local filter="$1"
  shift
  tail -n 1 "$wb/_gate_log.jsonl" | jq -e "$@" "$filter" >/dev/null ||
    flunk "last log line fails: $filter"$'\n'"  line: $(tail -n 1 "$wb/_gate_log.jsonl")"
}

test_log_p5_items_task_without_command_is_stop() {
  new_case
  write_state </dev/null
  run_gate "$(hook_input '[{"id":"t1","type":"teammate","status":"running","description":"review"}]')"
  assert_exit 2
  assert_last_log '.result == "block" and .p5_items == [{"id":"t1","kind":"task","type":"teammate","has_command":false,"status":"running","verdict":"stop"}]'
  assert_last_log '.p5_items[0].has_command | type == "boolean"'
}

test_log_p5_items_cron_is_stop() {
  new_case
  write_state </dev/null
  run_gate "$(hook_input '[]' '[{"id":"c1","schedule":"*/5 * * * *","recurring":true,"prompt":"check CI"}]')"
  assert_exit 2
  assert_last_log '.result == "block" and .p5_items == [{"id":"c1","kind":"cron","type":"cron","has_command":false,"status":"scheduled","verdict":"stop"}]'
}

test_log_p5_items_covered_and_bare() {
  new_case
  write_workers "$(p5_line 'herdr agent wait claude-x')"
  run_gate "$(hook_input "[$(p5_task b1 'herdr agent wait claude-x'),$(p5_task b2 'herdr agent wait claude-y')]")"
  assert_exit 2
  assert_last_log '.result == "block" and (.p5_items | map([.id, .kind, .type, .has_command, .status, .verdict]) == [["b1","task","shell",true,"running","covered"],["b2","task","shell",true,"running","bare"]])'
}

test_log_p5_items_are_written_on_a_pass() {
  new_case
  write_workers "$(p5_line "$p5_cmd")"
  run_gate "$(hook_input "[$(p5_task b1 "$p5_cmd")]")"
  assert_exit 0
  assert_last_log '.result == "pass" and .p5_items == [{"id":"b1","kind":"task","type":"shell","has_command":true,"status":"running","verdict":"covered"}]'
}

test_log_p5_items_finished_task_is_done() {
  new_case
  write_state </dev/null
  run_gate "$(hook_input '[{"id":"b1","type":"teammate","status":"completed","description":"review"}]')"
  assert_exit 0
  assert_last_log '.result == "pass" and .p5_items == [{"id":"b1","kind":"task","type":"teammate","has_command":false,"status":"completed","verdict":"done"}]'
}

# A finished task is "done" whatever its command is: it is decided before the others.
# 終わった裏タスクは、command が何であっても "done" にする。ほかの 3 つより先に決める。
test_log_p5_items_finished_task_with_uncovered_command_is_done() {
  new_case
  write_workers "$(p5_line 'herdr agent wait claude-x')"
  local status
  for status in completed failed killed stopped 'done'; do
    run_gate "$(hook_input "[$(p5_task b1 'herdr agent wait claude-y' | jq -c --arg s "$status" '.status = $s')]")"
    assert_exit 0
    assert_last_log '.result == "pass" and .p5_items == [{"id":"b1","kind":"task","type":"shell","has_command":true,"status":$s,"verdict":"done"}]' --arg s "$status"
  done
}

test_log_p5_items_empty_without_tasks_and_crons() {
  new_case
  write_state </dev/null
  run_gate "$(hook_input '[]' '[]')"
  assert_exit 0
  assert_last_log '.result == "pass" and has("p5_items") and .p5_items == []'
}

test_log_p5_items_empty_in_check_mode() {
  new_case
  write_workers "$(p5_line 'herdr agent wait claude-x')"
  run_check
  assert_last_log '.mode == "check" and has("p5_items") and .p5_items == []'
}

# Without the background_tasks key the gate does not look at the crons either.
# background_tasks のキーが無いと、検問は予約も見ない。
test_log_p5_items_empty_without_background_tasks_key() {
  new_case
  write_state </dev/null
  run_gate "$(printf '{"session_id":"%s","cwd":"%s","hook_event_name":"Stop","session_crons":[{"id":"c1","schedule":"* * * * *","prompt":"p"}]}' "$session" "$repo")"
  assert_exit 0
  assert_out_has 'background_tasks が無い'
  assert_last_log '.result == "pass" and has("p5_items") and .p5_items == []'
}

test_log_p5_items_empty_when_the_tasks_cannot_be_read() {
  new_case
  write_state </dev/null
  run_gate "$(hook_input '[{"id":"b1","type":"shell","status":7,"command":"sleep 9"}]')"
  assert_exit 0
  assert_out_has 'background_tasks を読めなかった'
  assert_last_log '.result == "pass" and has("p5_items") and .p5_items == []'
}

test_log_p5_items_empty_without_jq() {
  new_case
  write_state </dev/null
  local input
  input="$(hook_input '[{"id":"b1","type":"shell","status":"running","description":"x","command":"sleep 9"}]')"
  rc=0
  PATH="$root/nojq-bin" WTCLOSE_VAULT="$vault" WTCLOSE_NOW="$now" WTCLOSE_GH="$root/bin/fake_gh" \
    "$root/nojq-bin/bash" "$gate" <<<"$input" >"$case_dir/out" 2>"$case_dir/err" || rc=$?
  out="$(cat "$case_dir/out")"
  err="$(cat "$case_dir/err")"
  assert_exit 0
  assert_out_has 'jq が無い'
  assert_last_log '.result == "pass" and has("p5_items") and .p5_items == []'
}

test_log_p5_items_empty_on_the_error_line() {
  new_case
  write_state </dev/null
  WTCLOSE_FAULT=2 run_gate "$(hook_input '[{"id":"t1","type":"teammate","status":"running","description":"review"}]')"
  assert_exit 1
  assert_last_log '.result == "error" and has("p5_items") and .p5_items == []'
}

# The bodies of the instructions must not reach the log / 指示文の本文を記録に残さない
test_log_p5_items_leave_the_bodies_out() {
  new_case
  write_workers "$(p5_line 'body-covered-command')"
  local tasks crons word
  tasks='[{"id":"t1","type":"teammate","status":"running","description":"body-stop-description"},
    {"id":"b1","type":"shell","status":"running","description":"body-covered-description","command":"body-covered-command"},
    {"id":"b2","type":"shell","status":"running","description":"body-bare-description","command":"body-bare-command"},
    {"id":"b3","type":"shell","status":"completed","description":"body-done-description","command":"body-done-command"}]'
  crons='[{"id":"c1","schedule":"body-schedule 5 * * *","recurring":true,"prompt":"body-prompt"}]'
  run_gate "$(hook_input "$tasks" "$crons")"
  assert_exit 2
  assert_err_has 'body-stop-description'
  assert_err_has 'body-bare-command'
  assert_err_has 'body-prompt'
  assert_last_log '.p5_items | map(.verdict) == ["stop","covered","bare","done","stop"]'
  assert_last_log '.p5_items | all(keys == ["has_command","id","kind","status","type","verdict"])'
  for word in body-stop-description body-covered-description body-covered-command body-bare-description \
    body-bare-command body-done-description body-done-command body-schedule body-prompt; do
    assert_file_lacks "$wb/_gate_log.jsonl" "$word"
  done
}

# Read the values back, because "valid JSON" alone does not show a changed value.
# 値を読み戻して比べる。「JSON として読める」だけでは、値が変わっても見つけられない。
test_log_p5_items_keep_control_characters_and_quotes() {
  new_case
  write_state </dev/null
  local id type status
  id=$'i\td"1\nx\\y\r\037z\036'
  type=$'ty\t"pe\n\'q\'\\'
  status=$'run\t"ning\n2'
  run_gate "$(hook_input "[$(jq -cn --arg id "$id" --arg type "$type" --arg status "$status" \
    '{id: $id, type: $type, status: $status, description: "d"}')]" \
    "[$(jq -cn --arg id "$id" '{id: $id, schedule: "* * * * *", prompt: "p"}')]")"
  assert_exit 2
  jq -e . "$wb/_gate_log.jsonl" >/dev/null || flunk 'log line is not valid JSON'
  [ "$(wc -l <"$wb/_gate_log.jsonl")" -eq 1 ] || flunk 'want 1 log line'
  assert_last_log '.p5_items == [{"id":$id,"kind":"task","type":$type,"has_command":false,"status":$status,"verdict":"stop"},
    {"id":$id,"kind":"cron","type":"cron","has_command":false,"status":"scheduled","verdict":"stop"}]' \
    --arg id "$id" --arg type "$type" --arg status "$status"
}

# Only null and a missing key take the default; other values become strings.
# 既定の値にするのは null とキーが無いときだけ。ほかの値は文字列にする。
test_log_p5_items_defaults_and_non_string_values() {
  new_case
  write_state </dev/null
  run_gate "$(hook_input '[{"description":"no keys"},{"id":null,"type":null,"status":null},{"id":"","type":"","status":""},{"id":7,"type":true,"status":false}]' \
    '[{"prompt":"p"},{"id":8,"prompt":"p"}]')"
  assert_exit 2
  assert_last_log '.p5_items | map([.id, .type, .status]) == [["?","?","running"],["?","?","running"],["","",""],["7","true","false"],["?","cron","scheduled"],["8","cron","scheduled"]]'
  assert_last_log '.p5_items | all(.verdict == "stop" and .has_command == false)'
}

# A command of spaces only is empty after the normalization / 空白だけの command は、正規化の後は空である
test_log_p5_items_has_command_follows_the_normalized_command() {
  new_case
  write_state </dev/null
  run_gate "$(hook_input "[$(p5_task b1 $' \n\t ')]")"
  assert_exit 2
  assert_last_log '.p5_items | map([.has_command, .verdict]) == [[false,"stop"]]'
}

# p5_items is added at the end: the names and the order of the other keys stay.
# p5_items は最後に足す。ほかのキーの名前と順は変えない。
test_log_keys_keep_their_order() {
  new_case
  run_gate "$(hook_input)"                  # block / 停止
  write_state </dev/null
  run_gate "$(hook_input)"                  # pass / 通過
  WTCLOSE_FAULT=2 run_gate "$(hook_input)"  # error / 想定外の失敗
  [ "$(jq -r '.result' "$wb/_gate_log.jsonl" | paste -sd, -)" = 'block,pass,error' ] || flunk 'results'
  [ "$(jq -c 'keys_unsorted' "$wb/_gate_log.jsonl" | sort -u)" = '["ts","project","session_id","mode","result","failed","reasons","notes","stop_hook_active","candidates","elapsed_ms","p5_items"]' ] ||
    flunk "keys: $(jq -c 'keys_unsorted' "$wb/_gate_log.jsonl" | sort -u)"
}

# ---------------------------------------------------------------------------
# Places / 置き場
# ---------------------------------------------------------------------------
test_places_from_linked_worktree_use_main_name() {
  new_case
  local wt
  wt="$(add_worktree feat/x)"
  run_gate '' --where --cwd "$wt"
  assert_exit 0
  assert_out_has 'project=proj'
  assert_out_has "workbench_dir=$wb"
}

test_places_from_auto_memory_directory() {
  new_case
  mkdir -p "$repo/.claude" "$vault/AgentMemory/renamed"
  printf '{"autoMemoryDirectory": "~/Documents/Obsidian/AgentMemory/renamed/"}\n' >"$repo/.claude/settings.local.json"
  run_gate '' --where --cwd "$repo"
  assert_out_has 'project=renamed'
  assert_out_has "memory_dir=$vault/AgentMemory/renamed"
  assert_out_has "workbench_dir=$vault/AgentMemory/workbench/renamed"
}

test_places_auto_memory_directory_without_vault_override() {
  new_case
  mkdir -p "$repo/.claude" "$HOME/Documents/Obsidian/AgentMemory/renamed"
  printf '{"autoMemoryDirectory": "~/Documents/Obsidian/AgentMemory/renamed"}\n' >"$repo/.claude/settings.local.json"
  NO_VAULT_OVERRIDE=1 run_gate '' --where --cwd "$repo"
  assert_out_has "memory_dir=$HOME/Documents/Obsidian/AgentMemory/renamed"
  assert_out_has "workbench_dir=$HOME/Documents/Obsidian/AgentMemory/workbench/renamed"
}

test_places_project_override_wins() {
  new_case
  mkdir -p "$repo/.claude"
  printf '{"autoMemoryDirectory": "~/Documents/Obsidian/AgentMemory/renamed"}\n' >"$repo/.claude/settings.local.json"
  WTCLOSE_PROJECT=forced run_gate '' --where project --cwd "$repo"
  [ "$out" = 'forced' ] || flunk "project: $out"
}

test_skip_without_vault() {
  new_case
  rm -rf "$vault/AgentMemory"
  run_gate "$(hook_input)"
  assert_exit 0
  assert_out_has 'vault('
  assert_out_has 'が無い'
  run_gate '' --where --cwd "$repo"
  assert_exit 3
  run_gate '' --where memory_dir --cwd "$repo"
  assert_exit 3
}

# claude_mail.sh asks for the address on a machine without a vault (#946): the
# project still comes from the main repository, even in a linked worktree.
# claude_mail.sh は vault の無い機械でも宛先を求める(#946)。linked worktree の中でも、
# project は元のリポジトリの名前になる。
test_where_project_without_vault() {
  new_case
  local wt
  wt="$(add_worktree feat/x)"
  rm -rf "$vault/AgentMemory"
  run_gate '' --where project --cwd "$repo"
  assert_exit 0
  [ "$out" = 'proj' ] || flunk "project: $out"
  run_gate '' --where project --cwd "$wt"
  assert_exit 0
  [ "$out" = 'proj' ] || flunk "project from a linked worktree: $out"
  rm -rf "$vault"
  run_gate '' --where project --cwd "$repo"
  assert_exit 0
  [ "$out" = 'proj' ] || flunk "project without the vault directory itself: $out"
  run_gate '' --where workbench_dir --cwd "$repo"
  assert_exit 3
  mkdir -p "$case_dir/plain"
  run_gate '' --where project --cwd "$case_dir/plain"
  assert_exit 3
}

test_skip_outside_git_repository() {
  new_case
  mkdir -p "$case_dir/plain"
  run_gate "$(hook_input '[]' '[]' "$case_dir/plain")"
  assert_exit 0
  assert_out_has 'systemMessage'
  assert_out_has 'git リポジトリの中ではない'
}

# ---------------------------------------------------------------------------
# Unread bells from other machines / 別の機械からの未読の呼び鈴
# ---------------------------------------------------------------------------
readonly bell_1='呼び鈴 20261124-090015-commander-x-00000001 宛先=commander-proj 用件=「"引用"」と \ を含む用件'
readonly bell_2='呼び鈴 20261124-090016-commander-x-00000002 宛先=commander-proj 用件=2 通目'

test_mail_is_noted_and_does_not_block() {
  new_case
  write_state </dev/null
  export FAKE_MAIL_LOG="$case_dir/mail_log"
  FAKE_MAIL_OUT="$bell_1"$'\n'"$bell_2" run_gate "$(hook_input)"
  assert_exit 0
  jq -e . "$case_dir/out" >/dev/null || flunk 'stdout is not valid JSON'
  out="$(jq -r '.systemMessage' "$case_dir/out")"
  assert_out_has '検問を通過した'
  assert_out_has "$bell_1"
  assert_out_has "$bell_2"
  [ "$(cat "$case_dir/mail_log")" = "$repo list --to commander-proj --kind notice,consult" ] \
    || flunk "claude_mail.sh was called with: $(cat "$case_dir/mail_log")"
  [ "$(jq -r '.result' "$wb/_gate_log.jsonl")" = 'pass' ] || flunk 'the log must say pass'
  [ "$(jq -r '.notes | length' "$wb/_gate_log.jsonl")" -eq 2 ] || flunk 'one note per bell'
}

test_mail_is_shown_when_the_gate_blocks_for_another_reason() {
  new_case
  mkdir -p "$wb"
  FAKE_MAIL_OUT="$bell_1" run_gate "$(hook_input)"
  assert_exit 2
  assert_err_has '[P1]'
  assert_err_has "$bell_1"
  ! jq -r '.reasons[]' "$wb/_gate_log.jsonl" | grep -qF '呼び鈴' || flunk 'a bell must not be a reason to block'
}

test_mail_is_shown_by_check() {
  new_case
  write_state </dev/null
  FAKE_MAIL_OUT="$bell_1" run_check
  assert_exit 0
  assert_out_has "$bell_1"
}

test_mail_failure_is_noted_and_does_not_block() {
  new_case
  write_state </dev/null
  FAKE_MAIL_ERR='claude_mail.sh: atuin が無いので、呼び鈴を扱えない' run_gate "$(hook_input)"
  assert_exit 0
  assert_out_has '呼び鈴を確かめられなかった: atuin が無いので、呼び鈴を扱えない'
  FAKE_MAIL_RC=5 run_gate "$(hook_input)"
  assert_exit 0
  assert_out_has '呼び鈴を確かめられなかった: claude_mail.sh list が終了コード 5 で終わった'
  WTCLOSE_MAIL="$case_dir/no_such_mail.sh" run_gate "$(hook_input)"
  assert_exit 0
  assert_out_has 'no_such_mail.sh が無い'
}

test_mail_silent_when_there_is_none() {
  new_case
  write_state </dev/null
  run_gate "$(hook_input)"
  assert_exit 0
  ! grep -qF '呼び鈴' <<<"$out" || flunk 'stdout mentions a bell'
}

test_mail_is_not_read_by_where() {
  new_case
  export FAKE_MAIL_LOG="$case_dir/mail_log"
  run_gate '' --where --cwd "$repo"
  assert_exit 0
  [ ! -e "$case_dir/mail_log" ] || flunk '--where must not call claude_mail.sh'
}

# ---------------------------------------------------------------------------
# Together with worker_wait_gate.sh, the Stop hook of every session (#958)
# 全部のセッションの Stop hook worker_wait_gate.sh と一緒に動かす(#958)
#
# P5 asks to stop a background wait or to write it down; the other hook asks
# for a wait. Claude Code runs both at every turn end. These cases play the
# turn ends of a commander who does what the hooks ask, and check that the turn
# can end.
# P5 は裏の待ち受けを止めるか書き残すことを求め、もう 1 つの hook は待ち受けを求める。
# Claude Code は、ターンの終わりのたびに両方を走らせる。ここでは、hook の求めに従う
# 司令塔のターンの終わりを順に再生し、ターンを終えられることを確かめる。
# ---------------------------------------------------------------------------
wait_gate="$script_dir/../../../scripts/worker_wait_gate.sh"
wait_cmd='bash ~/.claude/skills/wt/worker_wait.sh claude-x'

# A commander with claude-x in "working" / working の claude-x を持つ司令塔
new_commander() {
  new_case
  mkdir -p "$case_dir/bin"
  printf '#!/usr/bin/env bash\ncat "%s"\n' "$case_dir/agents.json" >"$case_dir/bin/herdr"
  chmod +x "$case_dir/bin/herdr"
  jq -cn '{result: {agents: [{name: "claude-x", pane_id: "w1:p2", agent_status: "working", agent_session: {value: "x"}}]}}' \
    >"$case_dir/agents.json"
  transcript="$case_dir/transcript.jsonl"
  : >"$transcript"
}
# did <tool> <input JSON>: a tool call in the transcript / 記録に残るツールの呼び出し
did() {
  jq -cn --arg name "$1" --argjson input "$2" \
    '{type: "assistant", message: {content: [{type: "tool_use", name: $name, input: $input}]}}' >>"$transcript"
}
instruct() { did Bash '{"command":"n=claude-x; herdr agent prompt $n \"A\""}'; }

# turn_end <stop_hook_active> [background_tasks JSON]: run both hooks on the same
# input. Sets closing_rc and waiting_rc.
# 2 つの hook を同じ入力で走らせる
closing_rc='' waiting_rc=''
turn_end() {
  local input
  input="$(hook_input "${2:-[]}" | jq -c --arg t "$transcript" --argjson a "$1" '.transcript_path = $t | .stop_hook_active = $a')"
  run_gate "$input"
  closing_rc="$rc"
  rc=0
  HERDR_ENV=1 HERDR_PANE_ID=w1:p1 PATH="$case_dir/bin:$PATH" \
    bash "$wait_gate" --explain <<<"$input" >"$case_dir/out" 2>"$case_dir/err" || rc=$?
  waiting_rc="$rc"
  out="closing=$closing_rc waiting=$waiting_rc"
  err+=$'\n'"$(cat "$case_dir/err")"
}
# answers <closing> <waiting>: the exit codes of the two hooks
answers() { [ "$closing_rc $waiting_rc" = "$1 $2" ] || flunk "want closing=$1 waiting=$2"; }

test_wait_gate_lets_the_commander_stop_the_wait_while_closing() {
  new_commander
  write_state </dev/null
  instruct
  did Skill '{"skill":"wtclose"}'
  turn_end false "[$(p5_task b1 "$wait_cmd")]"
  answers 2 0
  # The commander stops the wait, as P5 asks / P5 の求めのとおり、待ち受けを止める
  turn_end true
  answers 0 0
}

test_wait_gate_lets_the_commander_write_the_wait_down() {
  new_commander
  write_state </dev/null
  instruct
  did Skill '{"skill":"wtclose"}'
  turn_end false "[$(p5_task b1 "$wait_cmd")]"
  answers 2 0
  write_workers "$(p5_line "$wait_cmd")"
  turn_end true "[$(p5_task b1 "$wait_cmd")]"
  answers 0 0
}

# The wait was stopped before /wtclose: nothing has stopped the turn yet, so
# stop_hook_active is false and only the order in the transcript tells.
# /wtclose の前に待ち受けを止めていた場合。まだどの hook も止めていないので
# stop_hook_active は false で、記録の中の順だけが手がかりになる。
test_wait_gate_is_quiet_when_closing_without_a_wait() {
  new_commander
  write_state </dev/null
  instruct
  did Skill '{"skill":"wtclose"}'
  turn_end false
  answers 0 0
  grep -qF 'claude-x は締めの検問が受け持つ' <<<"$err" || flunk 'passed for another reason'
}

# An instruction sent while closing needs a wait again, and P5 wants it written
# down. Each hook stops the turn once, and then the turn ends.
# 締めの途中で指示を送ると、また待ち受けが要り、P5 はそれを書き残すことを求める。
# 2 つの hook は 1 回ずつ止め、その後でターンを終えられる。
test_wait_gate_and_p5_settle_after_an_instruction_while_closing() {
  new_commander
  write_state </dev/null
  instruct
  did Skill '{"skill":"wtclose"}'
  instruct
  turn_end false
  answers 0 2
  turn_end true "[$(p5_task b1 "$wait_cmd")]"
  answers 2 0
  write_workers "$(p5_line "$wait_cmd")"
  turn_end true "[$(p5_task b1 "$wait_cmd")]"
  answers 0 0
}

# However the commander answers, the wait gate never stops a continued turn
# 司令塔がどう動いても、続行したターンを待ち受けの hook が止めることはない
test_wait_gate_never_stops_a_turn_the_close_gate_continued() {
  new_commander
  instruct
  turn_end false
  answers 2 2
  instruct
  turn_end true
  answers 2 0
}

# ---------------------------------------------------------------------------
# --check: the commander's dry run / 司令塔の試し打ち
# ---------------------------------------------------------------------------
test_check_mode_reports_on_stdout() {
  new_case
  run_check
  assert_exit 2
  assert_out_has '[P1]'
  assert_out_has 'P5: --check では確かめない'
  write_state </dev/null
  run_check
  assert_exit 0
  assert_out_has '検問を通過した'
  [ "$(jq -r '.mode' "$wb/_gate_log.jsonl" | sort -u)" = 'check' ] || flunk 'log mode'
}

# ---------------------------------------------------------------------------
# Main / 実行
# ---------------------------------------------------------------------------
for t in $(declare -F | awk '{print $3}' | grep '^test_' || true); do
  [ -z "$filter" ] || [[ "$t" == *"$filter"* ]] || continue
  current="$t"
  if ("$t"); then
    passed=$((passed + 1))
    printf 'ok   %s\n' "$t"
  else
    failures=$((failures + 1))
  fi
done

printf '\n%d passed, %d failed\n' "$passed" "$failures"
[ "$failures" -eq 0 ]
