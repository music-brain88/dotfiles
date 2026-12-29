#!/usr/bin/env bash
# The decision maker's answer to a no_quorum / 合議の不成立に、決定者の答えを足す
#
# quorum_review.sh appends one "handed" line to a ledger every time a new
# review ends with result=no_quorum. In such a review the models gave no
# verdict, so a person decides what happens to the PR or to the plan. This
# script appends what that person did to the same ledger, as one "answered"
# line. The /wt commander calls it once the decision maker has answered, so
# that it can be read later how often a no_quorum was handed over and what
# became of it.
# quorum_review.sh は、新しい審査が result=no_quorum で終わるたびに、記録の
# ファイルに「渡した」の 1 行を足す。不成立の審査にはモデルの結論が無いので、PR
# や計画をどうするかは人が決める。このスクリプトは、その人が取った行動を、同じ
# ファイルに「答え」の 1 行として足す。/wt の司令塔が、決定者が答えた後に呼ぶ。
# 不成立を何回渡して、それがどうなったかを、後から読めるようにするためである。
#
# Usage / 使い方:
#   bash ~/.claude/skills/wt/quorum_answer.sh <ID> <action> [<note>]
#   <ID>      the id= that quorum_review.sh printed in a reason: line, "nq-" and
#             12 hex digits
#             quorum_review.sh が reason: の行に id= で出した値("nq-" と 16 進の
#             12 桁)
#   <action>  what the decision maker did, one of:
#             決定者が取った行動。次のどれか:
#               proceed   went on as it was (merged the PR, started the worker)
#                         そのまま進めた(PR をマージした、worker を起こした)
#               rework    sent it back to be fixed
#                         直しに戻した
#               rereview  had the same thing reviewed again
#                         審査し直した
#             A no_quorum carries no proposal of the models, so the values name
#             what was done, not whether a proposal was followed.
#             不成立の回には機械の案が無いので、値は「案に従ったか」ではなく、
#             取った行動を表す。
#   <note>    one free line, optional. Line breaks and tabs become spaces.
#             自由な 1 行(無くてもよい)。改行とタブは空白にする。
#
# The ledger / 記録のファイル:
#   <state>/quorum_review/handoffs.jsonl, where <state> is $XDG_STATE_HOME when
#   that is an absolute path and ~/.local/state otherwise. It is JSON Lines and
#   append only: no line is ever changed or removed.
#     {"id":…,"kind":"handed",…}     written by quorum_review.sh
#     {"id":…,"kind":"answered","time":…,"action":…,"note":…}   written here
#   time is UTC. The script never makes the ledger: an answer needs a "handed"
#   line, and only quorum_review.sh writes those.
#   <state>/quorum_review/handoffs.jsonl。<state> は、$XDG_STATE_HOME が絶対パス
#   ならその値で、そうでなければ ~/.local/state である。JSON Lines の追記だけの
#   ファイルで、行を書き換えることも消すことも無い。time は UTC である。この
#   スクリプトは記録のファイルを作らない。答えには「渡した」の行が要り、その行を
#   書くのは quorum_review.sh だけである。
#
# Rules / 決まり:
#   - An ID without a "handed" line in the ledger gets no line: exit 1.
#     記録のファイルに「渡した」の行が無い ID には、行を足さない(終了コード 1)。
#   - A second answer to the same ID is appended like the first one. The last
#     "answered" line of an ID is the answer in effect, and the earlier ones
#     stay as its history: a decision maker may change the answer (rework
#     first, proceed later), and an append-only file cannot take a line back.
#     A note on stderr says how many answers were there before, so that a call
#     repeated by mistake is seen.
#     同じ ID への 2 つ目の答えも、1 つ目と同じように足す。ID の最後の「答え」の
#     行が効いている答えで、前の行は履歴として残る。決定者は答えを変えることが
#     在り(先に直しに戻し、後でそのまま進める)、追記だけのファイルでは行を取り
#     消せないためである。誤って 2 回呼んだことに気づけるように、前に在った答え
#     の数を stderr に出す。
#   - The ID is looked up and the line is added under one lock on the ledger,
#     and the line is one write: two calls at once never mix their lines.
#     ID を探すことと行を足すことは、記録のファイルの 1 つの排他の中で行い、行は
#     1 回の書き込みで足す。同時の 2 つの呼び出しの行が混ざることは無い。
#
# Output / 出力 (stdout): one line, only when the line was added
#   result=answered id=<ID> action=<action> answers=<n> ledger=<path>
#   answers= is the number of answers the ID has now. ledger= is the last
#   field, so it runs to the end of the line.
#   行を足せたときだけ、上の 1 行を出す。answers= は、その ID の今の答えの数。
#   ledger= は最後の欄なので、行末までがパスである。
#
# Exit codes / 終了コード:
#   0  the line was added / 行を足した
#   1  no line was added: the ID is not in the ledger, the ledger is missing or
#      cannot be written, a command is missing (the reason is on stderr)
#      行を足さなかった。ID が記録に無い、記録のファイルが無いか書けない、
#      コマンドが無い(理由は stderr に出す)
#   2  wrong arguments (nothing was read or written)
#      引数の誤り(何も読まず、何も書かない)
set -euo pipefail

# die: a mistake of the caller / 呼ぶ側の誤り
die() {
  echo "quorum_answer.sh: $*" >&2
  exit 2
}

# fail: no line was added / 行を足さなかった
fail() {
  echo "quorum_answer.sh: $*" >&2
  exit 1
}

# 1. Arguments / 引数
readonly usage='usage: quorum_answer.sh <ID> <proceed|rework|rereview> [<note>] (see --help)'
case "${1:-}" in
  -h | --help)
    sed -n '2,/^set -euo pipefail$/p' "${BASH_SOURCE[0]}" | sed '$d'
    exit 0
    ;;
esac
{ [ "$#" -ge 2 ] && [ "$#" -le 3 ]; } || die "$usage"
id="$1"
action="$2"
note="${3:-}"
[[ "$id" =~ ^nq-[0-9a-f]{12}$ ]] || die "the ID must be nq- and 12 hex digits, got '$id'"
case "$action" in
  proceed | rework | rereview) ;;
  *) die "the action must be one of proceed, rework and rereview, got '$action'" ;;
esac
note="${note//$'\n'/ }"
note="${note//$'\r'/ }"
note="${note//$'\t'/ }"

# 2. The ledger / 記録のファイル
# The same place quorum_review.sh writes to / quorum_review.sh が書くのと同じ場所
state_home="${XDG_STATE_HOME:-}"
[[ "$state_home" == /* ]] || state_home="${HOME:-}/.local/state"
readonly ledger="$state_home/quorum_review/handoffs.jsonl"

for cmd in jq flock; do
  command -v "$cmd" >/dev/null 2>&1 || fail "${cmd} が PATH に無い。行は足さなかった"
done
if ! { [ -f "$ledger" ] && [ -r "$ledger" ] && [ -w "$ledger" ]; }; then
  fail "記録のファイル ${ledger} が無いか、読み書きできない。行は足さなかった(「渡した」の行は、quorum_review.sh が no_quorum を返すときに書く)"
fi
# The ledger holds the decision maker's words, so only its owner may read it.
# quorum_review.sh narrows it when it adds a "handed" line; an answer may come
# to a ledger that was made before that, so it is narrowed here too, and
# nothing is added to a ledger that cannot be narrowed.
# 記録は決定者の文を持つので、持ち主だけが読めるようにする。quorum_review.sh は
# 「渡した」の行を足すときに絞るが、答えは、それより前に作られた記録にも足され
# うる。ここでも絞り、絞れない記録には何も足さない。
chmod 600 -- "$ledger" 2>/dev/null \
  || fail "記録のファイル ${ledger} を、持ち主だけが読める権限(600)に絞れない。行は足さなかった"

# 3. Look up the ID and add the line, under one lock
#    1 つの排他の中で、ID を探して行を足す
exec {fd}>>"$ledger"
flock -w 10 "$fd" 2>/dev/null || fail "記録のファイル ${ledger} の排他(flock)を 10 秒待っても取れなかった。行は足さなかった"

# Every line is parsed by itself, so that a broken line hides only itself
# 1 行ずつ読むので、壊れた行が隠すのはその行だけである
counts="$(jq -r -n -R --arg id "$id" '
  [inputs | (fromjson? // empty) | select(type == "object" and .id == $id) | .kind]
  | "\(map(select(. == "handed")) | length) \(map(select(. == "answered")) | length)"' "$ledger" 2>/dev/null)" \
  || fail "記録のファイル ${ledger} を読めない。行は足さなかった"
handed="${counts%% *}"
answered="${counts##* }"
[[ "$handed" =~ ^[0-9]+$ && "$answered" =~ ^[0-9]+$ ]] || fail "記録のファイル ${ledger} を読めない。行は足さなかった"
if [ "$handed" -eq 0 ]; then
  fail "ID ${id} の「渡した」の行が、記録のファイル ${ledger} に無い。行は足さなかった(ID は、quorum_review.sh の reason: の行の id= から写す)"
fi

TZ=UTC printf -v now '%(%Y-%m-%dT%H:%M:%SZ)T' -1
row="$(jq -c -n --arg id "$id" --arg time "$now" --arg action "$action" --arg note "$note" \
  '{id: $id, kind: "answered", time: $time, action: $action, note: $note}' 2>/dev/null)" \
  || fail "答えの行を作れない(jq の失敗)。行は足さなかった"
printf '%s\n' "$row" 1>&"$fd" 2>/dev/null || fail "記録のファイル ${ledger} に書けない。行は足さなかった"
exec {fd}>&-

if [ "$answered" -gt 0 ]; then
  echo "quorum_answer.sh: ID ${id} には、前の答えが ${answered} 件在る。今足した行が効いている答えになり、前の行は履歴として残る" >&2
fi
printf 'result=answered id=%s action=%s answers=%d ledger=%s\n' "$id" "$action" "$((answered + 1))" "$ledger"
