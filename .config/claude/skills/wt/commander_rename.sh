#!/usr/bin/env bash
# Name the /wt commander's own herdr pane / /wt の司令塔が自分の herdr の pane に名前を付ける
#
# Workers send their pushes (【報告】 and 【相談】) to the commander by its herdr
# agent name, so the commander names its own pane before anything else. Both
# step 3 of /wt and step 1 of /wtload call this script, so that the naming rule
# has one place to change (#842).
# worker は、司令塔の herdr の agent 名を宛先にして push(【報告】と【相談】)を
# 送る。そのため司令塔は、ほかの手順より先に自分の pane に名前を付ける。/wt の
# 手順 3 と /wtload の手順 1 がどちらもこのスクリプトを呼ぶので、名前の規則を
# 直す場所は 1 か所になる(#842)。
#
# Rule / 規則:
#   base = commander-<basename of "git rev-parse --show-toplevel">
#   1. When the own pane already has base, or a name that starts with "base-",
#      keep it and rename nothing. Workers of the previous session may still
#      push to that name.
#      自分の pane が既に base か「base-」で始まる名前を持っていれば、付け直さず
#      にその名前を使う。前のセッションの worker が、その名前あてに push を送って
#      くることがあるため。
#   2. Otherwise try base, base-2, base-3, ... in order, and take the first one
#      that herdr does not refuse with agent_name_taken.
#      そうでなければ base・base-2・base-3…の順に試し、herdr が agent_name_taken
#      で断らなかった最初の名前を採る。
#   With --suffix <word>, the candidates are base-<word>, base-<word>-2, ...
#   (a suffix that tells concurrent commanders of one repository apart).
#   --suffix <語> を付けると、候補は base-<語>・base-<語>-2…になる(同じリポジトリ
#   で並行して動く司令塔を見分けるためのサフィックス)。
#   The script renames only the own pane ($HERDR_PANE_ID), never another one.
#   名前を付けるのは自分の pane($HERDR_PANE_ID)だけで、ほかの pane には触らない。
#
# Usage / 使い方:
#   bash ~/.claude/skills/wt/commander_rename.sh [--suffix <word>]
#   bash ~/.claude/skills/wt/commander_rename.sh --base   # print base only / base だけを出す
#
# Output / 出力:
#   stdout: one line, the adopted name (--base: the base name)
#           採用した名前を 1 行(--base のときは base)
#   stderr: one line per problem, starting with "commander_rename.sh: "
#           問題 1 件を 1 行(行頭は「commander_rename.sh: 」)
#
# Exit codes / 終了コード:
#   0  a name was adopted (or --base printed) / 名前を採った(--base は base を出した)
#   1  no name was adopted: every candidate is taken, or herdr refused the
#      rename for another reason / 名前を採れなかった(候補が全部取られている、
#      または herdr がほかの理由で断った)
#   2  environment problem: outside a git repository, outside herdr (no
#      HERDR_PANE_ID), or no herdr command / 環境の問題(git リポジトリの外・
#      herdr の外(HERDR_PANE_ID が無い)・herdr のコマンドが無い)
#   64 wrong usage / 使い方の誤り
#
# Environment / 環境変数:
#   COMMANDER_RENAME_HERDR   herdr command (default: herdr), for tests
#                            herdr の代わりに呼ぶコマンド(テスト用)
#   COMMANDER_RENAME_MAX     the largest numeric suffix to try (default 20)
#                            試す数字のサフィックスの上限(既定 20)
#   COMMANDER_RENAME_TIMEOUT seconds for one herdr call (default 10)
#                            herdr の 1 回の呼び出しの秒数(既定 10)
set -euo pipefail

herdr_cmd="${COMMANDER_RENAME_HERDR:-herdr}"
max_suffix="${COMMANDER_RENAME_MAX:-20}"
call_timeout="${COMMANDER_RENAME_TIMEOUT:-10}"

die() {
  local code="$1"
  shift
  echo "commander_rename.sh: $*" >&2
  exit "$code"
}

mode='rename'
suffix=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --base) mode='base' ;;
    --suffix)
      [ "$#" -gt 1 ] || die 64 "--suffix needs a word"
      suffix="$2"
      shift
      ;;
    -h | --help) sed -n '2,58p' "$0"; exit 0 ;;
    *) die 64 "unknown argument: $1" ;;
  esac
  shift
done

if [ -n "$suffix" ] && ! [[ "$suffix" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
  die 64 "--suffix must be letters, digits, '.', '_' or '-': $suffix"
fi
if ! [[ "$max_suffix" =~ ^[0-9]+$ ]] || [ "$max_suffix" -lt 2 ]; then
  die 64 "COMMANDER_RENAME_MAX must be an integer of 2 or more: $max_suffix"
fi

top="$(git rev-parse --show-toplevel 2>/dev/null)" \
  || die 2 "not inside a git repository / git リポジトリの外で呼ばれた"
base="commander-$(basename "$top")"

if [ "$mode" = 'base' ]; then
  printf '%s\n' "$base"
  exit 0
fi

pane="${HERDR_PANE_ID:-}"
[ -n "$pane" ] || die 2 "HERDR_PANE_ID is not set (outside herdr) / herdr の外で動いている(HERDR_PANE_ID が無い)"
command -v "$herdr_cmd" >/dev/null 2>&1 || die 2 "herdr is not found: $herdr_cmd / herdr のコマンドが無い"

# Run one herdr call, bounded by timeout when it exists.
# herdr を 1 回呼ぶ。timeout があれば秒数で区切る。
run_herdr() {
  if command -v timeout >/dev/null 2>&1; then
    timeout "$call_timeout" "$herdr_cmd" "$@"
  else
    "$herdr_cmd" "$@"
  fi
}

# The current name of the own pane, or nothing when herdr does not tell it.
# 自分の pane の今の名前。herdr が答えないときは何も出さない。
current_name() {
  local json
  json="$(run_herdr agent get "$pane" 2>/dev/null)" || return 0
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$json" | jq -r '.result.agent.name // empty | strings' 2>/dev/null || true
  else
    printf '%s' "$json" | tr '\n' ' ' | sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p'
  fi
}

first="$base"
[ -z "$suffix" ] || first="$base-$suffix"

current="$(current_name)"
if [ -n "$current" ]; then
  if [ -z "$suffix" ] && { [ "$current" = "$base" ] || [ "${current#"$base"-}" != "$current" ]; }; then
    printf '%s\n' "$current"
    exit 0
  fi
  if [ -n "$suffix" ] && { [ "$current" = "$first" ] || [[ "$current" =~ ^"$first"-[0-9]+$ ]]; }; then
    printf '%s\n' "$current"
    exit 0
  fi
fi

candidates=("$first")
for ((n = 2; n <= max_suffix; n++)); do
  candidates+=("$first-$n")
done

for name in "${candidates[@]}"; do
  code=0
  out="$(run_herdr agent rename "$pane" "$name" 2>&1)" || code=$?
  if [ "$code" -eq 0 ]; then
    printf '%s\n' "$name"
    exit 0
  fi
  if [[ "$out" == *agent_name_taken* ]]; then
    continue
  fi
  reason="$(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200)"
  [ "$code" -ne 124 ] || reason="herdr did not answer within ${call_timeout}s"
  die 1 "herdr refused to rename to $name (exit $code): $reason / herdr が名前の付け直しを断った"
done

die 1 "every name from $first to $first-$max_suffix is taken / $first から $first-$max_suffix まで、全部の名前が取られている"
