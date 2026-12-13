#!/usr/bin/env bash
# Name the /wt commander's own herdr pane / /wt の司令塔が自分の herdr の pane に名前を付ける
#
# The commander names its own pane before anything else. herdr-ctx gives its
# context advice and notices to agents whose name starts with "commander-",
# /wtload and /wtclean find another commander of the same project by the name,
# and the decision maker tells the commander's pane apart by it. Workers no
# longer push 【報告】 and 【相談】 to this name: they post them with
# claude_mail.sh to the mailbox commander-<project>, whose address comes from
# the repository, not from this name (#947). Workers started with an older
# brief may still push to this name. Both step 3 of /wt and step 1 of /wtload
# call this script, so that the naming rule has one place to change (#842).
# 司令塔は、ほかの手順より先に自分の pane に名前を付ける。herdr-ctx は、名前が
# 「commander-」で始まるエージェントに context の助言と通知を出す。/wtload と
# /wtclean は、同じプロジェクトの別の司令塔を名前で見つける。決定者は、名前で
# 司令塔の pane を見分ける。worker は【報告】と【相談】をこの名前あてに push
# せず、claude_mail.sh で郵便受け commander-<project> に入れる。郵便受けの宛先は
# リポジトリから決まり、この名前からは決まらない(#947)。切り替えの前の作業指示で
# 動いている worker は、まだこの名前あてに push を送ってくることがある。/wt の
# 手順 3 と /wtload の手順 1 がどちらもこのスクリプトを呼ぶので、名前の規則を
# 直す場所は 1 か所になる(#842)。
#
# Rule / 規則:
#   base = commander-<repo>, where <repo> is the basename of
#   "git rev-parse --show-toplevel" turned into a form herdr accepts. herdr
#   takes only names that start with a lowercase letter, consist of lowercase
#   letters, digits, '-' and '_', and are 1 to 32 characters long (#857).
#   base = commander-<repo>。<repo> は「git rev-parse --show-toplevel」の basename
#   を、herdr が受け付ける形に直したものである。herdr が受け付ける名前は、先頭が
#   英小文字で、英小文字・数字・「-」・「_」だけから成る 1〜32 文字である(#857)。
#   a. Upper-case ASCII letters become lower-case, and every other character
#      herdr refuses becomes '-'. '-' at both ends is dropped.
#      英大文字を小文字にし、herdr が断るほかの字を「-」に置き換える。両端の
#      「-」は落とす。
#   b. <repo> is at most 19 characters, so that base-20 still fits in 32. A
#      longer one is cut to 14 characters and gets '-' and 4 hex digits of the
#      checksum of the original basename, so that two long names that share
#      their head do not get the same base.
#      <repo> は 19 文字までにする(base-20 が 32 文字に収まる長さ)。それより
#      長いときは 14 文字で切り、「-」と、元の basename のチェックサムの 16 進
#      4 桁を付ける。頭が同じ長い名前の 2 つが、同じ base にならないためである。
#   1. When the own pane already has base, or a name that starts with "base-",
#      keep it and rename nothing. The decision maker already knows the pane
#      by that name, and workers of the previous session started with an
#      older brief may still push to it.
#      自分の pane が既に base か「base-」で始まる名前を持っていれば、付け直さず
#      にその名前を使う。決定者はその名前で pane を見分けており、前のセッションの
#      切り替えの前の作業指示で動いている worker が、その名前あてに push を送って
#      くることがあるため。
#      The same holds for the name before rule b: commander-<repo> with the
#      uncut <repo> of 20 to 22 characters was a name herdr accepted before
#      #857, and a pane may still have it.
#      規則 b で切る前の名前も、同じ扱いにする。切っていない 20〜22 文字の <repo>
#      を使った commander-<repo> は、#857 より前に herdr が受け付けていた名前で、
#      pane がまだその名前を持っていることがある。
#   2. Otherwise try base, base-2, base-3, ... in order, and take the first one
#      that herdr does not refuse with agent_name_taken.
#      そうでなければ base・base-2・base-3…の順に試し、herdr が agent_name_taken
#      で断らなかった最初の名前を採る。
#   With --suffix <word>, the candidates are base-<word>, base-<word>-2, ...
#   (a suffix that tells concurrent commanders of one repository apart). The
#   word follows the same character rule, and base-<word>-20 must fit in 32.
#   --suffix <語> を付けると、候補は base-<語>・base-<語>-2…になる(同じリポジトリ
#   で並行して動く司令塔を見分けるためのサフィックス)。語も同じ字の規則に従い、
#   base-<語>-20 が 32 文字に収まる長さにする。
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
    -h | --help) sed -n '2,83p' "$0"; exit 0 ;;
    *) die 64 "unknown argument: $1" ;;
  esac
  shift
done

if [ -n "$suffix" ] && ! [[ "$suffix" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
  die 64 "--suffix must be lowercase letters, digits, '_' or '-' (herdr refuses other characters): $suffix / --suffix に使える字は英小文字・数字・「_」・「-」だけである"
fi
if ! [[ "$max_suffix" =~ ^[0-9]+$ ]] || [ "$max_suffix" -lt 2 ]; then
  die 64 "COMMANDER_RENAME_MAX must be an integer of 2 or more: $max_suffix"
fi

top="$(git rev-parse --show-toplevel 2>/dev/null)" \
  || die 2 "not inside a git repository / git リポジトリの外で呼ばれた"

# The limits of a herdr agent name, and the room kept for "-20".
# herdr の agent 名の上限と、「-20」のために空けておく長さ。
readonly name_max=32
readonly number_room=3
readonly prefix='commander-'
readonly repo_max=$((name_max - number_room - ${#prefix}))
readonly hash_len=4

# Turn a directory name into characters herdr accepts (rule a).
# ディレクトリ名を、herdr が受け付ける字に直す(規則の a)。
repo_clean() {
  local slug
  slug="$(printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -c 'a-z0-9_-' '-')"
  while [ "${slug#-}" != "$slug" ]; do slug="${slug#-}"; done
  while [ "${slug%-}" != "$slug" ]; do slug="${slug%-}"; done
  [ -n "$slug" ] || slug='repo'
  printf '%s' "$slug"
}

# Cut a cleaned name that is too long (rule b). $1 is the original directory
# name, the source of the checksum; $2 is the cleaned name.
# 長すぎる名前を切る(規則の b)。$1 は元のディレクトリ名(チェックサムの元)で、
# $2 は字を直した後の名前。
repo_short() {
  local raw="$1" slug="$2" sum
  if [ "${#slug}" -gt "$repo_max" ]; then
    sum="$(printf '%s' "$raw" | cksum)"
    sum="$(printf '%08x' "${sum%% *}")"
    slug="${slug:0:$((repo_max - hash_len - 1))}"
    while [ "${slug%[-_]}" != "$slug" ]; do slug="${slug%[-_]}"; done
    slug="$slug-${sum:0:$hash_len}"
  fi
  printf '%s' "$slug"
}

repo_raw="$(basename "$top")"
repo_cleaned="$(repo_clean "$repo_raw")"
base="$prefix$(repo_short "$repo_raw" "$repo_cleaned")"

# The name before rule b, when it differs from base and herdr accepts it.
# 規則 b で切る前の名前。base と違い、herdr が受け付ける長さのときだけ持つ。
uncut=''
if [ "$prefix$repo_cleaned" != "$base" ] && [ "$((${#prefix} + ${#repo_cleaned}))" -le "$name_max" ]; then
  uncut="$prefix$repo_cleaned"
fi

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
if [ -n "$suffix" ]; then
  first="$base-$suffix"
  room=$((name_max - number_room - ${#base} - 1))
  if [ "${#first}" -gt $((name_max - number_room)) ]; then
    [ "$room" -ge 1 ] || die 64 "--suffix does not fit: $base leaves no room in $name_max characters / $base が長く、--suffix を付ける余地が無い"
    die 64 "--suffix is too long: at most $room characters fit after $base / --suffix が長すぎる($base の後に付けられるのは $room 文字まで)"
  fi
fi

current="$(current_name)"
if [ -n "$current" ]; then
  if [ -z "$suffix" ] && { [ "$current" = "$base" ] || [ "${current#"$base"-}" != "$current" ]; }; then
    printf '%s\n' "$current"
    exit 0
  fi
  if [ -z "$suffix" ] && [ -n "$uncut" ] && { [ "$current" = "$uncut" ] || [ "${current#"$uncut"-}" != "$current" ]; }; then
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
