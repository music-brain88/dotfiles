#!/usr/bin/env bash
# Move finished /wt workers to a "done" tab / 終わった /wt の担当を「終わった担当」用の tab へ移す
#
# The commander runs this when it splits the pane of the next worker in a
# worktree that already has workers (step 4 "pane の用意" and the handoff of
# step 8), after the split, and reads the last stdout line. When handoffs
# follow one another, the panes of the workers that are done pile up in the tab
# of the worker that works, and its pane shrinks to a few rows (#1010). This
# script moves each finished worker to a tab of the same workspace whose label
# starts with "done". The pane ID, the name and the conversation stay, so
# `herdr agent read <agent>` still reads it there.
# 司令塔が、担当の居る worktree で次の担当の pane を割るとき(手順 4 の「pane の用意」と
# 手順 8 の引き継ぎ)に、割った後で呼び、stdout の最後の 1 行を読む。引き継ぎが続くと、
# 終わった担当の pane が、動いている担当と同じ tab に積まれ、動いている担当の pane が
# 数行の高さにつぶれる(#1010)。このスクリプトは、終わった担当を、同じ workspace の、
# 名前が done で始まる tab へ移す。pane ID・名前・会話は変わらないので、移した先でも
# `herdr agent read <agent>` で読める。
#
# One worker / 担当 1 人の流れ:
#   1. read its herdr state, pane, tab and workspace
#      herdr の状態・pane・tab・workspace を読む
#   2. idle and done are moved; any other state is left where it is
#      idle と done だけを移す。ほかの状態は動かさない
#   3. a worker already in a "done" tab is counted as moved and not touched
#      既に done の tab に居る担当は、動かさずに、移せた担当として数える
#   4. the first "done" tab with fewer than 8 panes takes it; when there is
#      none, a new tab is made (labels: "done", "done 2", "done 3", ...)
#      pane が 8 個に満たない最初の done の tab へ移す。無ければ tab を作る
#      (名前は done、done 2、done 3、…)
# Every state is read from herdr again for every worker, and nothing is kept
# between them. So a call with several workers fills a tab and goes on in the
# next one, and a worker given twice is only counted twice.
# どの状態も、担当ごとに herdr から読み直し、担当の間で何も持ち越さない。そのため、
# 複数の担当を渡すと、tab が埋まった所で次の tab に進む。同じ担当を 2 回渡しても、
# 2 回数えるだけである。
#
# Where a pane lands in a "done" tab: right of the widest pane while the tab
# has fewer than 4 panes, below the tallest pane after that (ties: the leftmost,
# then the topmost). Each move halves the pane it lands next to, so 8 panes end
# as 4 columns by 2 rows of the same size. The rule reads the rectangles of
# `herdr pane layout` and not the order of the moves, so it also works after
# someone rearranged or closed panes by hand.
# done の tab の中の置き場: pane が 4 個に満たない間は、いちばん幅の広い pane の右。
# その後は、いちばん背の高い pane の下(並んだときは、左のもの、次に上のもの)。移すたびに
# 隣の pane が半分になるので、8 個は同じ大きさの 4 列 × 2 段になる。置き場は、移した順
# でなく `herdr pane layout` の矩形から決めるので、人が pane を並べ替えたり閉じたりした
# 後でも働く。
#
# Why a working worker is not moved: herdr moves it without harm (measured with
# herdr 0.9.5: the state stays "working", the command in it runs on). It stays
# because the tab it is in is the one the user reads.
# 動いている担当を移さない理由: herdr は害なく移せる(herdr 0.9.5 の実測。状態は working の
# ままで、中のコマンドも走り続けた)。移さないのは、その tab が、決定者が読む tab だから
# である。
#
# Every move carries --no-focus: neither the focused pane nor the tab shown in
# the workspace changes.
# 移すときは必ず --no-focus を付ける。フォーカスの在る pane も、workspace の表の tab も
# 変わらない。
#
# Usage / 使い方:
#   bash ~/.claude/skills/wt/worker_shelve.sh <agent>...
#   <agent>   the herdr name of a worker (or its pane ID when it has no name);
#             one or more, of any workspace
#             担当の herdr の名前(名前が無ければ pane ID)。1 つ以上。workspace は
#             混ざっていてよい
#
# Output / 出力:
#   stdout: one line for each <agent>, in the order given, and then the result
#           as the last line:
#           <agent> ごとに 1 行を渡した順に出し、最後の 1 行に結果を出す:
#     shelved: <agent> tab=<tab-id> moved=<yes|no>   in a "done" tab now; "no"
#                                                    means it was there already
#                                                    done の tab に居る。no は、
#                                                    前から居たことを表す
#     skipped: <agent> status=<herdr state>          not idle or done; not moved
#                                                    idle でも done でもない。
#                                                    動かしていない
#     missing: <agent>                               herdr lists no such agent
#                                                    herdr に居ない
#     result=<all|partial|none> shelved=<n> skipped=<n> missing=<n>
#   The counts are counts of arguments. / 数は、引数の数である。
#   stderr: why the script cannot run / スクリプトが動けない理由
#
# Exit codes / 終了コード:
#   0  all      every worker is in a "done" tab / 全部の担当が done の tab に居る
#   1  partial, none
#               at least one worker was skipped or is missing; the lines above
#               the result line tell which
#               移せなかった担当が 1 人以上居る。結果の行の前の行で、どの担当かが分かる
#   2  the script cannot run (wrong argument, missing command, herdr failed or
#      answered in an unknown shape); no result line. Workers moved before the
#      failure stay moved and have their "shelved:" line, so the same call can
#      be made again.
#      スクリプトが動けない(引数の誤り・コマンドが無い・herdr の失敗か、知らない形の
#      応答)。結果の行は出ない。失敗の前に移した担当は移ったままで、shelved: の行も
#      出ているので、同じ呼び出しをもう一度流せる
set -euo pipefail

die() {
  echo "worker_shelve.sh: $*" >&2
  exit 2
}

# 1. Arguments / 引数
case "${1:-}" in
  -h | --help)
    sed -n '2,/^set -euo pipefail$/p' "${BASH_SOURCE[0]}" | sed '$d'
    exit 0
    ;;
esac
[ "$#" -ge 1 ] || die "usage: worker_shelve.sh <agent>... (see --help)"
for agent in "$@"; do
  [[ "$agent" =~ ^[A-Za-z0-9][A-Za-z0-9._:-]*$ ]] || die "not a herdr name or pane ID: '$agent'"
done
for cmd in herdr jq mktemp timeout; do
  command -v "$cmd" >/dev/null 2>&1 || die "$cmd is not found on PATH"
done

# Panes one "done" tab takes, and the columns they are laid out in
# done の tab 1 つに入れる pane の数と、並べる列の数
readonly tab_max=8 columns=4
# The start of the label of a "done" tab / done の tab の名前の先頭
readonly done_prefix='done'
# Seconds one herdr call may take / herdr の呼び出し 1 回に許す秒数
readonly call_limit=15

work="$(mktemp -d)" || die "mktemp -d failed"
trap 'rm -rf "$work"' EXIT

# 2. herdr
herdr_code=''
herdr_problem=''

# herdr_call <arguments...>: stdout goes to $work/herdr.out. Returns 0, or 1
# with the error code in herdr_code. herdr exits 1 for every kind of error;
# only the code in its JSON on stderr tells them apart.
# stdout は $work/herdr.out に入る。失敗したら 1 を返し、herdr_code に誤りの種類を
# 入れる。herdr はどの誤りでも 1 で終わり、stderr の JSON の code でしか見分けられない。
herdr_call() {
  local rc=0
  herdr_code=''
  timeout "$call_limit" herdr "$@" >"$work/herdr.out" 2>"$work/herdr.err" </dev/null || rc=$?
  [ "$rc" -ne 0 ] || return 0
  herdr_code="$(jq -r '.error.code // empty' "$work/herdr.err" 2>/dev/null)" || herdr_code=''
  herdr_problem="${herdr_code:-exit $rc}"
  return 1
}

# must <what> <arguments...>: a herdr call whose failure stops the script
# 失敗したらスクリプトを止める herdr の呼び出し
must() {
  local what="$1"
  shift
  herdr_call "$@" || die "herdr $what failed: $herdr_problem"
}

# answer <what> <jq filter> [<jq arguments...>]: sets reply to one line out of
# the last answer of herdr; an answer the filter cannot read stops the script.
# It sets a variable and prints nothing, so that it never runs in a subshell,
# where its stop would not stop the script.
# herdr の直前の応答から 1 行を取り出して reply に入れる。フィルターが読めない応答なら、
# スクリプトを止める。出力せずに変数に入れるのは、サブシェルの中で呼ばれると、止めても
# スクリプトが止まらないためである。
reply=''
answer() {
  local what="$1" filter="$2"
  shift 2
  reply="$(jq -r "$@" "$filter" "$work/herdr.out" 2>/dev/null)" && [ -n "$reply" ] \
    || die "herdr $what answered in an unknown shape"
}

# 3. One worker / 担当 1 人
shelved=0 skipped=0 missing=0

# shelve <agent>: prints the line of the worker and counts it
# 担当の行を出して数える
# shellcheck disable=SC2016 # the $names in the filters are jq's, not the shell's / フィルターの中の $名前 は jq の変数で、シェルの変数ではない
shelve() {
  local agent="$1" status pane tab workspace place target label side beside

  if ! herdr_call agent get "$agent"; then
    [ "$herdr_code" = agent_not_found ] || die "herdr agent get $agent failed: $herdr_problem"
    echo "missing: $agent"
    missing=$((missing + 1))
    return 0
  fi
  # \037 does not merge empty fields as a tab would / タブと違い、空の欄がつぶれない
  answer "agent get $agent" \
    '.result.agent | [.agent_status, .pane_id, .tab_id, .workspace_id] | map(. // "") | join("\u001f")'
  IFS=$'\037' read -r status pane tab workspace <<<"$reply"
  [ -n "$status" ] && [ -n "$pane" ] && [ -n "$tab" ] && [ -n "$workspace" ] \
    || die "herdr agent get $agent gave no agent_status, pane_id, tab_id or workspace_id"

  case "$status" in
    idle | done) ;;
    *)
      echo "skipped: $agent status=$status"
      skipped=$((skipped + 1))
      return 0
      ;;
  esac

  # here: the worker is in a "done" tab. tab: a "done" tab has room. new: none
  # has. The label is the first of "done", "done 2", ... that no tab carries.
  # here: 担当は done の tab に居る。tab: 空きの在る done の tab が在る。new: 無い。
  # label は、done、done 2、… のうち、どの tab も使っていない最初の名前である。
  # A "done" tab whose pane_count is not a number stops the script: in jq
  # null < 8 is true, so such a tab would count as one with room.
  # pane_count が数でない done の tab が在れば、スクリプトは止まる。jq では null < 8 が
  # 真になるので、止めないと、その tab を空きの在る tab と数えてしまう。
  must "tab list --workspace $workspace" tab list --workspace "$workspace"
  answer "tab list --workspace $workspace" '
    [.result.tabs[] | select((.label // "") | startswith($prefix))] as $done
    | (if all($done[]; (.pane_count | type) == "number") then . else error("pane_count") end)
    | [.result.tabs[] | .label // ""] as $labels
    | first(range(1; 100000) | (if . == 1 then $prefix else "\($prefix) \(.)" end)
            | select(. as $label | any($labels[]; . == $label) | not)) as $free
    | (if any($done[]; .tab_id == $tab) then ["here", $tab]
       else ([$done[] | select(.pane_count < $max)][0].tab_id // null) as $room
         | if $room then ["tab", $room] else ["new", "-"] end
       end) + [$free]
    | join("\u001f")' \
    --arg prefix "$done_prefix" --arg tab "$tab" --argjson max "$tab_max"
  IFS=$'\037' read -r place target label <<<"$reply"

  case "$place" in
    here)
      echo "shelved: $agent tab=$tab moved=no"
      shelved=$((shelved + 1))
      return 0
      ;;
    new)
      must "pane move $pane --new-tab" \
        pane move "$pane" --new-tab --workspace "$workspace" --label "$label" --no-focus
      ;;
    tab)
      # The rectangles come from any pane of the tab / 矩形は、その tab のどの pane からでも読める
      must "pane list --workspace $workspace" pane list --workspace "$workspace"
      answer "pane list --workspace $workspace (no pane of tab $target in it)" \
        '[.result.panes[] | select(.tab_id == $tab) | .pane_id][0] // empty' --arg tab "$target"
      beside="$reply"
      must "pane layout --pane $beside" pane layout --pane "$beside"
      answer "pane layout --pane $beside" '
        .result.layout.panes as $panes
        | (if ($panes | length) < $columns
           then ["right", ($panes | sort_by([-.rect.width, .rect.x, .rect.y]))]
           else ["down", ($panes | sort_by([-.rect.height, .rect.x, .rect.y]))] end) as [$side, $sorted]
        | [$side, $sorted[0].pane_id] | join("\u001f")' \
        --argjson columns "$columns"
      IFS=$'\037' read -r side beside <<<"$reply"
      [ -n "$side" ] && [ -n "$beside" ] || die "herdr pane layout --pane gave no pane of tab $target"
      must "pane move $pane --tab $target" \
        pane move "$pane" --tab "$target" --split "$side" --target-pane "$beside" --no-focus
      ;;
    *) die "herdr tab list --workspace $workspace answered in an unknown shape" ;;
  esac

  answer "pane move $pane" '.result.move_result.pane.tab_id // empty'
  echo "shelved: $agent tab=$reply moved=yes"
  shelved=$((shelved + 1))
}

# 4. All workers / 全部の担当
for agent in "$@"; do
  shelve "$agent"
done

if [ "$shelved" -eq "$#" ]; then
  result=all
elif [ "$shelved" -eq 0 ]; then
  result=none
else
  result=partial
fi
echo "result=$result shelved=$shelved skipped=$skipped missing=$missing"
[ "$result" = all ]
