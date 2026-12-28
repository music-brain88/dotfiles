#!/usr/bin/env bash
# Tests for worker_shelve.sh / 終わった担当を移す worker_shelve.sh のテスト
#
# Every case builds a small world of workspaces, tabs, panes and workers in
# files, and a fake herdr reads and changes it: a pane that moves next to
# another one takes half of its rectangle, and a tab that loses its last pane
# is gone, as measured with herdr 0.9.5. The real herdr is never called.
# 各ケースは、workspace・tab・pane・担当の小さな世界をファイルに作る。偽の herdr が
# それを読み、書き換える。ほかの pane の隣へ移った pane はその矩形の半分を取り、最後の
# pane を失った tab は消える(herdr 0.9.5 の実測のとおり)。実物の herdr は呼ばない。
#
# Usage / 使い方: bash .config/claude/skills/wt/tests/worker_shelve_test.sh [name-filter]
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
shelve_sh="$script_dir/../worker_shelve.sh"
filter="${1:-}"

root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/bin"

# ---------------------------------------------------------------------------
# Fakes / 偽のコマンド
# $FAKE_DIR/agents    "<name> <state> <pane>" lines; the state "none" answers
#                     without agent_status
#                     「<名前> <状態> <pane>」の行。状態 none は agent_status の無い応答
# $FAKE_DIR/panes     "<pane> <tab> <x> <y> <width> <height>" lines
# $FAKE_DIR/tabs      "<tab><TAB><label>" lines
# $FAKE_DIR/next_tab  the number of the tab made last / 最後に作った tab の番号
# $FAKE_DIR/calls     every call of herdr / 呼び出しの控え
# FAKE_FAIL           "<start of the arguments>=<error code>": the calls that
#                     start so fail with the code
#                     「<引数の先頭>=<誤りの種類>」。そう始まる呼び出しが、その誤りで失敗する
# FAKE_NO_PANE_COUNT  when set, `tab list` answers without pane_count
#                     在れば、tab list が pane_count の無い応答を返す
# A tab is 160 by 80. The workspace of a pane or a tab is the part of its ID
# before the colon. Arguments the script is not meant to send end with 99; so
# does a `pane move` without --no-focus. `--tab-label` ends with 2 and moves
# nothing, as the real `pane move --new-tab` does.
# tab の大きさは 160 × 80。pane と tab の workspace は、ID のコロンの前の部分である。
# スクリプトが送るはずのない引数は 99 で終わる。--no-focus の無い pane move も同じである。
# --tab-label は、実物の pane move --new-tab と同じく、2 で終わって何も動かさない。
# ---------------------------------------------------------------------------
cat >"$root/bin/herdr" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "herdr $*" >>"$FAKE_DIR/calls"
fail() { printf '{"error":{"code":"%s","message":"fake"},"id":"fake"}\n' "$1" >&2; exit 1; }
odd() { echo "fake herdr: unexpected arguments: $*" >&2; exit 99; }
all="$*"
if [ -n "${FAKE_FAIL:-}" ] && [[ "$all" == "${FAKE_FAIL%%=*}"* ]]; then fail "${FAKE_FAIL#*=}"; fi

panes() {
  jq -Rn '[inputs | split(" ")
    | {pane_id: .[0], tab_id: .[1], workspace_id: (.[0] | split(":")[0]),
       rect: {x: (.[2] | tonumber), y: (.[3] | tonumber), width: (.[4] | tonumber), height: (.[5] | tonumber)}}]' \
    "$FAKE_DIR/panes"
}
# rewrite <pane> <tab> <rectangle> / pane の行を書き換える
rewrite() {
  awk -v pane="$1" -v tab="$2" -v rect="$3" '$1 == pane { print $1, tab, rect; next } { print }' \
    "$FAKE_DIR/panes" >"$FAKE_DIR/panes.new"
  mv "$FAKE_DIR/panes.new" "$FAKE_DIR/panes"
}

case "$1 ${2:-}" in
  'agent get')
    [ "$#" -eq 3 ] || odd "$@"
    row="$(awk -v name="$3" '$1 == name || $3 == name { print; exit }' "$FAKE_DIR/agents")"
    [ -n "$row" ] || fail agent_not_found
    read -r name state pane <<<"$row"
    panes | jq -c --arg name "$name" --arg state "$state" --arg pane "$pane" '
      (.[] | select(.pane_id == $pane)) as $at
      | {result: {agent: {name: $name, agent_status: (if $state == "none" then null else $state end),
                          pane_id: $pane, tab_id: $at.tab_id, workspace_id: $at.workspace_id}}}'
    ;;
  'tab list')
    [ "$#" -eq 4 ] && [ "$3" = --workspace ] || odd "$@"
    jq -Rn --arg ws "$4" --argjson panes "$(panes)" '
      {result: {tabs: [inputs | split("\t") | . as [$id, $label]
        | select(($id | split(":")[0]) == $ws)
        | {tab_id: $id, label: $label, workspace_id: $ws,
           pane_count: ([$panes[] | select(.tab_id == $id)] | length)}]}}
      | if $bare == "" then . else del(.result.tabs[].pane_count) end' \
      --arg bare "${FAKE_NO_PANE_COUNT:-}" "$FAKE_DIR/tabs"
    ;;
  'pane list')
    [ "$#" -eq 4 ] && [ "$3" = --workspace ] || odd "$@"
    panes | jq -c --arg ws "$4" '{result: {panes: [.[] | select(.workspace_id == $ws) | del(.rect)]}}'
    ;;
  'pane layout')
    [ "$#" -eq 4 ] && [ "$3" = --pane ] || odd "$@"
    panes | jq -ce --arg pane "$4" '
      ([.[] | select(.pane_id == $pane) | .tab_id][0]) as $tab
      | if $tab then {result: {layout: {tab_id: $tab, panes: [.[] | select(.tab_id == $tab) | {pane_id, rect}]}}}
        else null end' || fail pane_not_found
    ;;
  'pane move')
    [ "$#" -ge 3 ] || odd "$@"
    pane="$3"
    shift 3
    mode='' tab='' split='' beside='' ws='' label='' focus=''
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --new-tab) mode=new; shift ;;
        --tab) mode=tab tab="$2"; shift 2 ;;
        --split) split="$2"; shift 2 ;;
        --target-pane) beside="$2"; shift 2 ;;
        --workspace) ws="$2"; shift 2 ;;
        --label) label="$2"; shift 2 ;;
        --no-focus) focus=no; shift ;;
        --tab-label) echo 'usage: herdr pane move <pane_id> --new-tab [--workspace ID] [--label TEXT] [--focus|--no-focus]' >&2; exit 2 ;;
        *) odd "$all" ;;
      esac
    done
    [ "$focus" = no ] || odd "$all"
    from="$(awk -v pane="$pane" '$1 == pane { print $2 }' "$FAKE_DIR/panes")"
    [ -n "$from" ] || fail pane_not_found
    case "$mode" in
      new)
        [ -n "$label" ] && [ "$ws" = "${pane%%:*}" ] && [ -z "$split$beside" ] || odd "$all"
        number=$(($(cat "$FAKE_DIR/next_tab") + 1))
        echo "$number" >"$FAKE_DIR/next_tab"
        tab="$ws:t$number"
        printf '%s\t%s\n' "$tab" "$label" >>"$FAKE_DIR/tabs"
        rect='0 0 160 80'
        ;;
      tab)
        [ -n "$split" ] && [ -n "$beside" ] && [ -z "$ws$label" ] || odd "$all"
        at="$(awk -v pane="$beside" -v tab="$tab" '$1 == pane && $2 == tab { print $3, $4, $5, $6 }' "$FAKE_DIR/panes")"
        [ -n "$at" ] || fail pane_not_found
        read -r x y w h <<<"$at"
        # The pane that was there keeps the first half / 元から在る pane が、前の半分を保つ
        case "$split" in
          right) rewrite "$beside" "$tab" "$x $y $((w - w / 2)) $h"; rect="$((x + w - w / 2)) $y $((w / 2)) $h" ;;
          down) rewrite "$beside" "$tab" "$x $y $w $((h - h / 2))"; rect="$x $((y + h - h / 2)) $w $((h / 2))" ;;
          *) odd "$all" ;;
        esac
        ;;
      *) odd "$all" ;;
    esac
    rewrite "$pane" "$tab" "$rect"
    # A tab without a pane is gone / pane の無くなった tab は消える
    if ! awk -v tab="$from" '$2 == tab { found = 1 } END { exit !found }' "$FAKE_DIR/panes"; then
      awk -F '\t' -v tab="$from" '$1 != tab' "$FAKE_DIR/tabs" >"$FAKE_DIR/tabs.new"
      mv "$FAKE_DIR/tabs.new" "$FAKE_DIR/tabs"
    fi
    printf '{"result":{"move_result":{"changed":true,"pane":{"pane_id":"%s","tab_id":"%s"},"previous_tab_id":"%s"}}}\n' \
      "$pane" "$tab" "$from"
    ;;
  *) odd "$all" ;;
esac
EOF
chmod +x "$root/bin/herdr"
export PATH="$root/bin:$PATH"

# ---------------------------------------------------------------------------
# The world, runner and assertions / 世界の用意・実行・検証
# ---------------------------------------------------------------------------
# A new case has the workspace w1 with the tab w1:t1 and the root pane w1:p1
# 新しいケースには、workspace w1 と、その tab w1:t1・ルートの pane w1:p1 が在る
new_case() {
  FAKE_DIR="$(mktemp -d "$root/case.XXXXXX")"
  export FAKE_DIR
  unset FAKE_FAIL FAKE_NO_PANE_COUNT
  : >"$FAKE_DIR/agents"
  : >"$FAKE_DIR/panes"
  : >"$FAKE_DIR/tabs"
  : >"$FAKE_DIR/calls"
  echo 1 >"$FAKE_DIR/next_tab"
  fillers=0
  tab w1:t1 1
  pane w1:p1 w1:t1
}
# tab <tab> <label> / pane <pane> <tab> [<rectangle>]
tab() { printf '%s\t%s\n' "$1" "$2" >>"$FAKE_DIR/tabs"; }
pane() { printf '%s %s %s\n' "$1" "$2" "${3:-0 0 160 80}" >>"$FAKE_DIR/panes"; }
# worker <name> <state> <pane> [<tab>]: in the first tab of its workspace unless told
# 言われなければ、workspace の最初の tab に居る
worker() {
  echo "$1 $2 $3" >>"$FAKE_DIR/agents"
  pane "$3" "${4:-${3%%:*}:t1}"
}
# filled <tab> <label> <rectangle>...: a tab with one pane (<workspace>:f<n>) for
# each rectangle / 矩形ごとに pane を 1 つ持つ tab
fillers=0
filled() {
  local id="$1" rect
  tab "$id" "$2"
  shift 2
  for rect in "$@"; do
    fillers=$((fillers + 1))
    pane "${id%%:*}:f$fillers" "$id" "$rect"
  done
}
# Rectangles as the script lays 7 and 8 panes out: 4 columns, the last one
# still whole in the first / スクリプトが 7 個と 8 個を置いたときの矩形
readonly seven=('0 0 40 40' '0 40 40 40' '40 0 40 40' '40 40 40 40' '80 0 40 40' '80 40 40 40' '120 0 40 80')
readonly eight=('0 0 40 40' '0 40 40 40' '40 0 40 40' '40 40 40 40' '80 0 40 40' '80 40 40 40' '120 0 40 40' '120 40 40 40')

out='' err='' rc=0 last=''
run() {
  rc=0
  timeout 60 bash "$shelve_sh" "$@" >"$FAKE_DIR/out" 2>"$FAKE_DIR/err" || rc=$?
  out="$(cat "$FAKE_DIR/out")"
  err="$(cat "$FAKE_DIR/err")"
  last="${out##*$'\n'}"
}

current='' failures=0 passed=0
flunk() {
  printf 'FAIL %s: %s\n  exit=%s\n  stdout: %s\n  stderr: %s\n  calls:\n%s\n' \
    "$current" "$1" "$rc" "$out" "$err" "$(sed 's/^/    /' "$FAKE_DIR/calls")"
  exit 1
}
# ends <result> <exit code> <shelved> <skipped> <missing>: the last line and the exit code agree
# 最後の 1 行と終了コードが合っている
ends() {
  [ "$rc" -eq "$2" ] || flunk "exit code: want $2, got $rc"
  [ "$last" = "result=$1 shelved=$3 skipped=$4 missing=$5" ] || flunk "last line: want result=$1 shelved=$3 skipped=$4 missing=$5, got '$last'"
}
# stops <text on stderr>: exit 2 without a result line / 結果の行なしの 2
stops() {
  [ "$rc" -eq 2 ] || flunk "exit code: want 2, got $rc"
  ! grep -q '^result=' <<<"$out" || flunk "a result line although the script could not run"
  grep -qF -- "$1" <<<"$err" || flunk "stderr lacks: $1"
}
out_is() { [ "$out" = "$1" ] || flunk "stdout: want '$1'"; }
out_has() { grep -qxF -- "$1" <<<"$out" || flunk "stdout lacks the line: $1"; }
count_calls() { grep -c -- "$1" "$FAKE_DIR/calls" || true; }
# at <pane> <tab> [<rectangle>]: where the pane is now / pane の今の居場所
at() {
  local now
  now="$(awk -v pane="$1" '$1 == pane { print $2 " " $3 " " $4 " " $5 " " $6 }' "$FAKE_DIR/panes")"
  [ "${now%% *}" = "$2" ] || flunk "$1: want tab $2, got '${now%% *}'"
  [ -z "${3:-}" ] || [ "${now#* }" = "$3" ] || flunk "$1: want the rectangle '$3', got '${now#* }'"
}
# label <tab> <label>, or `label <tab> ''` for a tab that is gone
# tab の名前。消えた tab には '' を渡す
label() {
  local now
  now="$(awk -F '\t' -v tab="$1" '$1 == tab { print $2 }' "$FAKE_DIR/tabs")"
  [ "$now" = "$2" ] || flunk "label of $1: want '$2', got '$now'"
}

# ---------------------------------------------------------------------------
# A finished worker / 終わった担当
# ---------------------------------------------------------------------------
test_no_done_tab_makes_one() {
  new_case
  worker claude-a idle w1:p2
  run claude-a
  ends all 0 1 0 0
  out_is $'shelved: claude-a tab=w1:t2 moved=yes\nresult=all shelved=1 skipped=0 missing=0'
  at w1:p2 w1:t2 '0 0 160 80'
  label w1:t2 'done'
  at w1:p1 w1:t1
  [ "$(count_calls '^herdr pane move w1:p2 --new-tab --workspace w1 --label done --no-focus$')" -eq 1 ] \
    || flunk 'the new tab was not made with --new-tab --workspace --label --no-focus'
}

test_state_done_is_moved_as_idle_is() {
  new_case
  worker claude-a 'done' w1:p2
  run claude-a
  ends all 0 1 0 0
  at w1:p2 w1:t2
}

test_done_tab_with_room_takes_the_worker() {
  new_case
  filled w1:t5 'done' '0 0 160 80'
  worker claude-a idle w1:p2
  run claude-a
  ends all 0 1 0 0
  out_has 'shelved: claude-a tab=w1:t5 moved=yes'
  at w1:f1 w1:t5 '0 0 80 80'
  at w1:p2 w1:t5 '80 0 80 80'
  [ "$(count_calls '^herdr pane move w1:p2 --tab w1:t5 --split right --target-pane w1:f1 --no-focus$')" -eq 1 ] \
    || flunk 'the worker was not put right of the pane in the tab'
  [ "$(count_calls '--new-tab')" -eq 0 ] || flunk 'a tab was made although one had room'
}

# A tab someone labelled by hand counts when its label starts with "done"
# 人が名前を付けた tab も、名前が done で始まれば数える
test_label_only_has_to_start_with_done() {
  new_case
  filled w1:t5 'done: first batch' '0 0 160 80'
  worker claude-a idle w1:p2
  run claude-a
  ends all 0 1 0 0
  at w1:p2 w1:t5
}

test_label_that_does_not_start_with_done_is_no_done_tab() {
  new_case
  filled w1:t5 'not done' '0 0 160 80'
  filled w1:t6 'Done' '0 0 160 80'
  worker claude-a idle w1:p2
  run claude-a
  ends all 0 1 0 0
  at w1:p2 w1:t2 '0 0 160 80'
  label w1:t2 'done'
}

test_full_done_tab_makes_the_next_one() {
  new_case
  filled w1:t5 'done' "${eight[@]}"
  worker claude-a idle w1:p2
  run claude-a
  ends all 0 1 0 0
  out_has 'shelved: claude-a tab=w1:t2 moved=yes'
  at w1:p2 w1:t2 '0 0 160 80'
  label w1:t2 'done 2'
  at w1:f8 w1:t5 '120 40 40 40'
}

test_first_done_tab_with_room_is_taken() {
  new_case
  filled w1:t5 'done' "${eight[@]}"
  filled w1:t6 'done 2' '0 0 160 80'
  filled w1:t7 'done 3' '0 0 160 80'
  worker claude-a idle w1:p2
  run claude-a
  ends all 0 1 0 0
  at w1:p2 w1:t6
}

# The label of a new tab is the first one no tab carries
# 新しい tab の名前は、どの tab も使っていない最初の名前である
test_new_label_skips_the_labels_in_use() {
  new_case
  filled w1:t5 'done 2' "${eight[@]}"
  filled w1:t6 'done' "${eight[@]}"
  worker claude-a idle w1:p2
  run claude-a
  ends all 0 1 0 0
  label w1:t2 'done 3'
}

# The tab of the worker loses its last pane and is gone; herdr does the same
# 担当の居た tab は最後の pane を失って消える。herdr も同じである
test_worker_alone_in_its_tab() {
  new_case
  tab w1:t4 work
  worker claude-a idle w1:p2 w1:t4
  run claude-a
  ends all 0 1 0 0
  at w1:p2 w1:t2
  label w1:t4 ''
}

test_pane_id_names_a_worker_without_a_name() {
  new_case
  worker - idle w1:p2
  run w1:p2
  ends all 0 1 0 0
  out_has 'shelved: w1:p2 tab=w1:t2 moved=yes'
}

# ---------------------------------------------------------------------------
# Already in a "done" tab / 既に done の tab に居る
# ---------------------------------------------------------------------------
test_worker_in_a_done_tab_is_counted_and_not_touched() {
  new_case
  tab w1:t5 'done'
  worker claude-a idle w1:p2 w1:t5
  run claude-a
  ends all 0 1 0 0
  out_has 'shelved: claude-a tab=w1:t5 moved=no'
  at w1:p2 w1:t5 '0 0 160 80'
  [ "$(count_calls '^herdr pane move')" -eq 0 ] || flunk 'a worker in a "done" tab was moved'
}

test_same_worker_twice() {
  new_case
  worker claude-a idle w1:p2
  run claude-a claude-a
  ends all 0 2 0 0
  out_is $'shelved: claude-a tab=w1:t2 moved=yes\nshelved: claude-a tab=w1:t2 moved=no\nresult=all shelved=2 skipped=0 missing=0'
  [ "$(count_calls '^herdr pane move')" -eq 1 ] || flunk 'the worker was moved twice'
}

test_second_call_changes_nothing() {
  new_case
  worker claude-a idle w1:p2
  worker claude-b 'done' w1:p3
  run claude-a claude-b
  ends all 0 2 0 0
  cp "$FAKE_DIR/panes" "$FAKE_DIR/panes.first"
  run claude-a claude-b
  ends all 0 2 0 0
  out_is $'shelved: claude-a tab=w1:t2 moved=no\nshelved: claude-b tab=w1:t2 moved=no\nresult=all shelved=2 skipped=0 missing=0'
  cmp -s "$FAKE_DIR/panes" "$FAKE_DIR/panes.first" || flunk 'the second call moved a pane'
}

# ---------------------------------------------------------------------------
# Workers that stay / 動かさない担当
# ---------------------------------------------------------------------------
test_working_worker_stays() {
  new_case
  worker claude-a working w1:p2
  run claude-a
  ends none 1 0 1 0
  out_has 'skipped: claude-a status=working'
  at w1:p2 w1:t1
  [ "$(count_calls '^herdr pane move')" -eq 0 ] || flunk 'a working worker was moved'
  [ "$(count_calls '^herdr tab list')" -eq 0 ] || flunk 'tabs were read for a worker that stays'
}

test_blocked_worker_stays() {
  new_case
  worker claude-a blocked w1:p2
  run claude-a
  ends none 1 0 1 0
  out_has 'skipped: claude-a status=blocked'
  at w1:p2 w1:t1
}

# Only idle and done are moved; a state the script does not know stays, too
# 移すのは idle と done だけ。スクリプトの知らない状態も動かさない
test_any_other_state_stays() {
  new_case
  worker claude-a unknown w1:p2
  worker claude-b starting w1:p3
  run claude-a claude-b
  ends none 1 0 2 0
  out_has 'skipped: claude-a status=unknown'
  out_has 'skipped: claude-b status=starting'
  [ "$(count_calls '^herdr pane move')" -eq 0 ] || flunk 'a worker in an unknown state was moved'
}

test_missing_worker() {
  new_case
  run claude-nobody
  ends none 1 0 0 1
  out_is $'missing: claude-nobody\nresult=none shelved=0 skipped=0 missing=1'
}

# ---------------------------------------------------------------------------
# Several workers / 複数の担当
# ---------------------------------------------------------------------------
# The 8th pane fills the tab and the 9th opens the next one
# 8 個目が tab を埋め、9 個目が次の tab を開く
test_seven_panes_then_two_workers() {
  new_case
  filled w1:t5 'done' "${seven[@]}"
  worker claude-a idle w1:p2
  worker claude-b idle w1:p3
  worker claude-c idle w1:p4
  run claude-a claude-b claude-c
  ends all 0 3 0 0
  out_is $'shelved: claude-a tab=w1:t5 moved=yes\nshelved: claude-b tab=w1:t2 moved=yes\nshelved: claude-c tab=w1:t2 moved=yes\nresult=all shelved=3 skipped=0 missing=0'
  # Below the only pane that was still whole / まだ割れていなかった pane の下
  at w1:f7 w1:t5 '120 0 40 40'
  at w1:p2 w1:t5 '120 40 40 40'
  label w1:t2 'done 2'
  at w1:p3 w1:t2 '0 0 80 80'
  at w1:p4 w1:t2 '80 0 80 80'
}

# 4 columns first, then each column in two / 先に 4 列、その後で列を 2 段にする
test_eight_workers_end_as_four_columns_by_two_rows() {
  new_case
  local n names=()
  for n in 1 2 3 4 5 6 7 8 9; do
    worker "claude-$n" idle "w1:q$n"
    names+=("claude-$n")
  done
  run "${names[@]}"
  ends all 0 9 0 0
  at w1:q1 w1:t2 '0 0 40 40'
  at w1:q3 w1:t2 '40 0 40 40'
  at w1:q2 w1:t2 '80 0 40 40'
  at w1:q4 w1:t2 '120 0 40 40'
  at w1:q5 w1:t2 '0 40 40 40'
  at w1:q6 w1:t2 '40 40 40 40'
  at w1:q7 w1:t2 '80 40 40 40'
  at w1:q8 w1:t2 '120 40 40 40'
  at w1:q9 w1:t3 '0 0 160 80'
  label w1:t2 'done'
  label w1:t3 'done 2'
}

# After 3 panes the widest one is split, not the one that came last
# 3 個の後は、最後に来た pane でなく、いちばん幅の広い pane を割る
test_fourth_pane_goes_right_of_the_widest() {
  new_case
  filled w1:t5 'done' '0 0 40 80' '40 0 40 80' '80 0 80 80'
  worker claude-a idle w1:p2
  run claude-a
  ends all 0 1 0 0
  at w1:f3 w1:t5 '80 0 40 80'
  at w1:p2 w1:t5 '120 0 40 80'
}

test_movable_working_and_missing_workers_mixed() {
  new_case
  worker claude-a idle w1:p2
  worker claude-b working w1:p3
  worker claude-d blocked w1:p4
  worker claude-e 'done' w1:p5
  run claude-a claude-b claude-c claude-d claude-e
  ends partial 1 2 2 1
  out_is $'shelved: claude-a tab=w1:t2 moved=yes\nskipped: claude-b status=working\nmissing: claude-c\nskipped: claude-d status=blocked\nshelved: claude-e tab=w1:t2 moved=yes\nresult=partial shelved=2 skipped=2 missing=1'
  at w1:p2 w1:t2
  at w1:p3 w1:t1
  at w1:p4 w1:t1
  at w1:p5 w1:t2
}

# Each worker goes to a tab of its own workspace / 担当は、自分の workspace の tab へ移る
test_workers_of_two_workspaces() {
  new_case
  tab w2:t1 1
  pane w2:p1 w2:t1
  filled w2:t9 'done' '0 0 160 80'
  worker claude-a idle w1:p2
  worker claude-b idle w2:p2
  run claude-a claude-b
  ends all 0 2 0 0
  out_has 'shelved: claude-a tab=w1:t2 moved=yes'
  out_has 'shelved: claude-b tab=w2:t9 moved=yes'
  at w1:p2 w1:t2
  at w2:p2 w2:t9
}

# The fake ends with 99 for a `pane move` without --no-focus, so a pass of the
# cases above already shows it; this one names the promise.
# 偽の herdr は --no-focus の無い pane move を 99 で落とすので、上のケースが通れば
# 守られている。このケースは、約束に名前を付ける。
test_focus_is_never_moved() {
  new_case
  filled w1:t5 'done' "${seven[@]}"
  worker claude-a idle w1:p2
  worker claude-b idle w1:p3
  run claude-a claude-b
  ends all 0 2 0 0
  [ "$(count_calls '^herdr pane move')" -eq 2 ] || flunk 'want 2 moves'
  [ "$(grep -- '^herdr pane move' "$FAKE_DIR/calls" | grep -c -- ' --no-focus$')" -eq 2 ] \
    || flunk 'a move without --no-focus'
  [ "$(count_calls ' --focus')" -eq 0 ] || flunk 'a call with --focus'
}

# ---------------------------------------------------------------------------
# The script cannot run / スクリプトが動けない
# ---------------------------------------------------------------------------
test_herdr_failure_on_the_move_stops_without_a_result() {
  new_case
  worker claude-a idle w1:p2
  export FAKE_FAIL='pane move=server_not_running'
  run claude-a
  stops 'herdr pane move w1:p2 --new-tab failed: server_not_running'
  [ -z "$out" ] || flunk 'stdout is not empty'
  at w1:p2 w1:t1
}

# Only agent_not_found means that the worker is missing
# 担当が居ないと読むのは、agent_not_found のときだけである
test_herdr_failure_on_the_worker_is_not_a_missing_worker() {
  new_case
  worker claude-a idle w1:p2
  export FAKE_FAIL='agent get=server_not_running'
  run claude-a
  stops 'herdr agent get claude-a failed: server_not_running'
  [ -z "$out" ] || flunk 'stdout is not empty'
}

test_herdr_failure_on_each_read_stops() {
  local call
  for call in 'tab list' 'pane list' 'pane layout'; do
    new_case
    filled w1:t5 'done' '0 0 160 80'
    worker claude-a idle w1:p2
    export FAKE_FAIL="$call=timeout"
    run claude-a
    stops "herdr $call"
    stops 'failed: timeout'
    at w1:p2 w1:t1
  done
}

# The lines of the workers moved before the failure are out, and the same call
# goes on from there / 失敗の前に移した担当の行は出ていて、同じ呼び出しで続きから進む
test_herdr_failure_in_the_middle_keeps_the_lines_so_far() {
  new_case
  worker claude-a idle w1:p2
  worker claude-b idle w1:p3
  export FAKE_FAIL='agent get claude-b=server_not_running'
  run claude-a claude-b
  stops 'herdr agent get claude-b failed: server_not_running'
  out_is 'shelved: claude-a tab=w1:t2 moved=yes'
  unset FAKE_FAIL
  run claude-a claude-b
  ends all 0 2 0 0
  out_is $'shelved: claude-a tab=w1:t2 moved=no\nshelved: claude-b tab=w1:t2 moved=yes\nresult=all shelved=2 skipped=0 missing=0'
}

test_answer_without_a_state_stops() {
  new_case
  worker claude-a none w1:p2
  run claude-a
  stops 'herdr agent get claude-a gave no agent_status'
  at w1:p2 w1:t1
}

# A "done" tab without a numeric pane_count is not read as a tab with room
# pane_count が数でない done の tab を、空きの在る tab と読まない
test_done_tab_without_a_pane_count_stops() {
  new_case
  worker claude-a idle w1:p2
  filled w1:t2 'done' "${eight[@]}"
  export FAKE_NO_PANE_COUNT=1
  run claude-a
  stops 'herdr tab list --workspace w1 answered in an unknown shape'
  [ -z "$out" ] || flunk 'stdout is not empty'
  at w1:p2 w1:t1
}

test_wrong_arguments_stop_before_herdr_is_called() {
  local args
  for args in '' '--focus' 'claude-a --force' 'claude-a;x'; do
    new_case
    worker claude-a idle w1:p2
    # shellcheck disable=SC2086 # the words are the arguments / 語が引数である
    run $args
    stops 'worker_shelve.sh: '
    [ ! -s "$FAKE_DIR/calls" ] || flunk "herdr was called for the arguments '$args'"
  done
}

test_help_prints_the_contract() {
  new_case
  run --help
  [ "$rc" -eq 0 ] || flunk "exit code: want 0, got $rc"
  grep -qF 'result=<all|partial|none> shelved=<n> skipped=<n> missing=<n>' <<<"$out" || flunk 'the help lacks the result line'
  [ ! -s "$FAKE_DIR/calls" ] || flunk 'herdr was called for --help'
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
