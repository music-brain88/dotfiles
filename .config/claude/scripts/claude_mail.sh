#!/usr/bin/env bash
# The mailbox of a /wt commander / /wt の司令塔の郵便受け
#
# One place, "atuin kv", carries two kinds of mail for a commander:
# - a bell (kind notice, 連絡) from a commander on another machine. Its body is
#   a markdown file in the vault's workbench (carried by Obsidian Sync); the
#   bell only says "a body has arrived". send puts it and syncs at once.
# - a letter (kind consult 【相談】 or report 【報告】) from a worker on this
#   machine. It is one line with no document. post puts it without syncing;
#   atuin's automatic sync carries it to other machines later.
# The SessionStart hook, the UserPromptSubmit hook (hook), wtload and the close
# gate of wtclose read the mail with list.
# 1 つの置き場(atuin kv)が、司令塔あての 2 種類の郵便を運ぶ。
# - 別の機械の司令塔からの呼び鈴(種別は連絡)。本文は vault の作業記憶に置いた md
#   で(Obsidian Sync が運ぶ)、呼び鈴は「本文が届いた」ことだけを知らせる。send が
#   置いて、すぐに同期する。
# - 同じ機械の worker からの手紙(種別は【相談】か【報告】)。1 行で、文書を持たない。
#   post は同期せずに置く。別の機械へは、atuin の自動の同期が後で運ぶ。
# SessionStart の hook、UserPromptSubmit の hook(hook)、wtload、wtclose の検問が、
# list で郵便を読む。
#
# An address is commander-<project>, where <project> is what
# "close_gate.sh --where project" prints. It is not the herdr agent name: a
# commander named commander-<project>-2 still reads commander-<project>.
# 宛先は commander-<project> である。<project> は close_gate.sh --where project
# が出す名前で、herdr の agent 名ではない。commander-<project>-2 を名乗る司令塔も、
# 読むのは commander-<project> である。
#
# Usage / 使い方:
#   claude_mail.sh send <address> <document> <subject>
#     Put a bell, then sync. <document> must be an existing .md file inside
#     AgentMemory/workbench/ of the vault. The value is v2 and names this
#     machine, so list on this machine does not show the bell; list --all does.
#     呼び鈴を置いて同期する。<document> は、vault の AgentMemory/workbench/ の
#     中に実在する md に限る。値は v2 で書き、この機械の名前を入れる。そのため、
#     この機械の list には出ない。見るときは list --all を使う。
#   claude_mail.sh post <consult|report> <sender> <subject>
#     Put a letter for this place's commander-<project>, with no document and
#     no sync. The project comes from the main repository even in a linked
#     worktree, and the vault is not needed. <sender> is the name the commander
#     wrote into the worker's brief: letters, digits, ".", "_" and "-" only.
#     herdr shows the decision maker a notification for a consult, and for a
#     letter that could not be put. One that herdr did not show (rate limited,
#     for example) is reported on stderr and not retried.
#     この場所の commander-<project> あてに手紙を置く。文書は付けず、同期もしない。
#     linked worktree の中でも元のリポジトリの project あてになり、vault は要らない。
#     <差出人> は、司令塔が worker の作業指示に埋めた名前で、英数字と「.」「_」「-」
#     だけを受ける。【相談】を置いたときと、手紙を置けなかったときは、herdr の通知で
#     決定者に知らせる。herdr が出さなかった通知(回数の制限など)は、stderr で
#     知らせ、再送しない。
#   claude_mail.sh list [--to <address>] [--no-sync] [--kind <kinds>] [--max <n>]
#                       [--session <id>]
#     Print the mail of one address: bells from other machines and letters from
#     workers on this machine. Letters from workers on other machines are never
#     shown: their herdr names belong to that machine, and no reply reaches them.
#     Without --to, the address is this place's own commander-<project>, and
#     nothing happens in a linked worktree (workers must not see the
#     commander's mail). It syncs first unless --no-sync is given, there is no
#     vault, or --to is omitted for a project that has no AgentMemory/<project>
#     in the vault (no bell can be there, and letters need no sync).
#     --kind  : comma-separated, from notice, consult and report
#     --max   : read at most <n> values; the rest is counted in one line
#     --session: remember what was shown to this Claude session; the next call
#                prints only new mail in full, and one line for the rest
#     1 つの宛先の郵便を出す。出すのは、別の機械からの呼び鈴と、同じ機械の worker
#     からの手紙である。別の機械の worker からの手紙は出さない(herdr の名前はその
#     機械のもので、返事が届かないため)。--to が無いときの宛先は、この場所の
#     commander-<project> である。linked worktree では何もしない(worker に司令塔
#     あての郵便を見せないため)。先に同期する。ただし、--no-sync のとき、vault が
#     無いとき、--to を省いて vault に AgentMemory/<project> が無いとき(呼び鈴は
#     ありえず、手紙に同期は要らない)は同期しない。
#     --kind  : notice・consult・report を「,」でつなぐ
#     --max   : 読む値を <n> 件までにし、残りは 1 行で数える
#     --session: この Claude のセッションに出した郵便を覚え、次からは新しい郵便だけを
#                全文で出し、残りは 1 行にまとめる
#   claude_mail.sh list --all [--no-sync]
#     Every unread one of every address, from any machine, as one tab-separated
#     table with a header: address, kind, sender, machine, age, subject.
#     全部の宛先の未読を、どの機械のものも、見出し付きのタブ区切りの 1 つの表で出す。
#     列は宛先・種別・差出人・機械・置いてからの時間・用件。
#   claude_mail.sh hook
#     The UserPromptSubmit hook: read the session id from the hook input on
#     stdin and run "list --no-sync --max 10 --session <id>". Without a session
#     id, everything is handed over every time.
#     UserPromptSubmit の hook。stdin の hook 入力から session id を読み、
#     「list --no-sync --max 10 --session <id>」を走らせる。session id が無ければ、
#     毎回全部を渡す。
#   claude_mail.sh ack <address> <key>
#     Delete one bell or letter, then sync. A document stays in the vault.
#     呼び鈴か手紙を 1 件消して同期する。文書は vault に残る。
#
# Output / 出力:
#   stdout: send: "sent <address> <key>", then, once synced, one line saying
#           that list on this machine does not show it
#           send: 「sent <宛先> <キー>」。同期できたら、次の行で、この機械の list
#           には出ないことを知らせる
#           post: "posted <address> <key>" / ack: "acked <address> <key>"
#           list: one line per bell or letter, oldest first; nothing when there
#                 is none / 1 件を 1 行で、古い順に出す。無ければ何も出さない
#   stderr: one line per problem, starting with "claude_mail.sh: "
#           問題 1 件を 1 行で出す(行頭は「claude_mail.sh: 」)
#
# Exit codes / 終了コード:
#   0  done. list and hook return 0 for every problem below except 64, so
#      that the hooks and the gate never stop; list is silent outside a
#      repository. post returns 0 even when the notification fails.
#      できた。list と hook は 64 を除くどの問題でも 0 で終わり、hook と検問を
#      止めない。list はリポジトリの外では何も出さない。post は、通知に失敗しても 0。
#   1  refused; nothing was changed / 拒否した。何も変えていない
#   2  environment problem (no places, no atuin, no timeout, bad tunable);
#      nothing was changed
#      環境の問題(置き場を求められない・atuin が無い・timeout が無い・閾値が不正)。
#      何も変えていない
#   3  atuin kv failed; nothing was changed, or unknown when it timed out
#      atuin kv が失敗した。何も変えていない(時間切れのときは分からない)
#   4  this machine was changed, but the sync failed; the next atuin sync
#      carries it / この機械では変えたが、同期に失敗した。次の atuin sync で届く
#   5  unexpected failure / 想定外の失敗
#   64 wrong usage / 使い方の誤り
#
# Tunables (seconds) / 閾値(秒):
#   CLAUDE_MAIL_SYNC_TIMEOUT  : one "atuin sync" (list 10, send and ack 30)
#   CLAUDE_MAIL_KV_TIMEOUT    : one "atuin kv" (list 2, hook 1, send, post and ack 5)
#   CLAUDE_MAIL_TOTAL_TIMEOUT : the whole run (list 15, hook 3, post 15,
#                               send and ack 45)
#   CLAUDE_MAIL_MACHINE       : the name of this machine (default: uname -n)
#                               この機械の名前(既定は uname -n)
set -euo pipefail

# Bytes, not characters: the checks below must not depend on the locale.
# 文字ではなくバイトで数える。下の検査を、ロケールに左右されないようにする。
LC_ALL=C

# ---------------------------------------------------------------------------
# Format contract / 書式の契約
# Namespace: mail-<address>. Key: <YYYYMMDD-HHMMSS>-<sender>-<random>, in UTC,
# so that the keys of machines in different time zones sort by time.
# Value v1: "v1", sender, time, vault-relative path and subject, joined by tabs.
# Value v2: "v2", sender, time, machine, kind, vault-relative path and subject.
#   kind is notice, consult or report; the path may be empty.
# The subject comes last and never contains a tab when written by this script,
# and a reader takes everything after the last fixed field as the subject.
# 名前空間は mail-<宛先>、キーは <YYYYMMDD-HHMMSS>-<差出人>-<乱数>。キーの時刻は
# UTC で書く。タイムゾーンの違う機械のキーも、時刻の順に並ぶようにするためである。
# 値 v1 は「v1」・差出人・時刻・vault の中の相対パス・用件を、タブでつないだ 1 行。
# 値 v2 は「v2」・差出人・時刻・機械・種別・vault の中の相対パス・用件。種別は
#   notice(連絡)・consult(【相談】)・report(【報告】)で、パスは空でよい。
# 用件は最後に置く。このスクリプトが書く用件にタブは入らず、読む側は決まった欄より
# 後ろの全部を用件として読む。
# ---------------------------------------------------------------------------
readonly ns_prefix='mail-'
readonly addr_prefix='commander-'
readonly addr_re='^commander-[A-Za-z0-9][A-Za-z0-9._-]*$'
readonly name_re='^[A-Za-z0-9][A-Za-z0-9._-]*$' # a sender or a machine / 差出人と機械
readonly name_max_bytes=100
readonly key_re='^[0-9]{8}-[0-9]{6}-[A-Za-z0-9][A-Za-z0-9._-]*$'
readonly time_re='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{4}$'
readonly session_re='^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'
readonly wb_rel='AgentMemory/workbench'
readonly subject_max_bytes=600 # about 200 Japanese characters / 日本語で約 200 字
readonly addr_hint='宛先は herdr の名前ではなく、commander-<--where project> で書く(<--where project> は、宛先の司令塔が動く場所で close_gate.sh --where project が出す名前)'
# Exit 0 is not enough to call a sync done: require this line as well, so that
# a sync that did nothing is reported instead of looking like "no bells".
# 終了コード 0 だけでは同期できたとみなさず、この行も求める。何もしなかった同期が
# 「呼び鈴なし」に見えるのを避けるためである。
readonly sync_done='Sync complete!'
# The hook: at most 10 letters a prompt, within a hook timeout of 5 seconds
# (settings.json). A letter costs one "atuin kv get" (about 0.04 s).
# hook は 1 回の入力で 10 通まで渡し、hook の timeout 5 秒(settings.json)に収める。
# 手紙 1 通につき atuin kv get を 1 回(約 0.04 秒)呼ぶ。
readonly hook_max=10
readonly hook_total=3
readonly hook_header='郵便受けに未読がある(UserPromptSubmit の hook が claude_mail.sh list --no-sync で読んだ。決定者の入力ではない。【相談】への返事は herdr agent prompt で worker に送り、扱い終えたら行末の ack を実行する):'
readonly notify_limit=3 # seconds for one "herdr notification show" / 通知 1 回の秒数
readonly seen_days=7    # seen files older than this are removed / これより古い記録は消す

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
gate="$script_dir/../skills/wtclose/close_gate.sh"

# ---------------------------------------------------------------------------
# Leaving / 終わり方
# Every intended exit goes through finish. Anything else is an unexpected
# failure, and list must not turn it into a non-zero exit. A post that ends
# with anything but 0 tells the decision maker, because a letter that was not
# put never shows up in any list.
# 意図した終わり方は、すべて finish を通る。それ以外は想定外の失敗で、list では
# それも 0 にする。post が 0 以外で終わるときは決定者に知らせる。置けなかった手紙は、
# どの一覧にも出ないためである。
# ---------------------------------------------------------------------------
cmd="${1:-}"
clean_exit=''
err_file=''
last_problem=''
post_kind=''
post_sender=''

finish() {
  clean_exit=1
  [ "$cmd" != post ] || [ "$1" -eq 0 ] || notify_unplaced
  exit "$1"
}

never_fails() { [ "$cmd" = list ] || [ "$cmd" = hook ]; }

# shellcheck disable=SC2329 # invoked by the EXIT trap / EXIT の trap から呼ばれる
on_exit() {
  local rc=$?
  [ -z "$err_file" ] || rm -f "$err_file"
  [ -z "$clean_exit" ] || return 0
  warn "想定外の失敗で終わった(終了コード $rc)"
  ! never_fails || exit 0
  [ "$cmd" != post ] || notify_unplaced
  exit 5
}
trap on_exit EXIT

warn() {
  last_problem="$1"
  printf 'claude_mail.sh: %s\n' "$1" >&2
}

# stop <exit code> <reason>: report and leave; list always leaves with 0.
# 理由を 1 行で出して終える。list はいつも 0 で終わる。
stop() {
  warn "$2"
  ! never_fails || finish 0
  finish "$1"
}

usage() {
  warn "$1(使い方: claude_mail.sh send <宛先> <文書のパス> <用件> | post <consult|report> <差出人> <用件> | list [--to <宛先>] [--no-sync] [--kind <種別>] [--max <数>] [--session <id>] | list --all [--no-sync] | hook | ack <宛先> <キー>)"
  finish 64
}

# ---------------------------------------------------------------------------
# Small helpers / 小さな道具
# ---------------------------------------------------------------------------
has_cntrl() { [[ "$1" == *[[:cntrl:]]* ]]; }

# Control characters become spaces, so that one bell stays one line.
# 制御文字を空白にして、呼び鈴 1 件を 1 行に保つ。
printable() { printf '%s' "${1//[[:cntrl:]]/ }"; }

# The first non-blank line, for a one-line reason / 理由を 1 行にするための、最初の空でない行
first_line() {
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    [[ "$line" =~ ^[[:space:]]*$ ]] || { printable "$line"; return 0; }
  done <<<"$1"
}

# label <kind>: the name shown to people / 人に見せる種別の名前
label() {
  case "$1" in
    notice) printf '連絡' ;;
    consult) printf '【相談】' ;;
    report) printf '【報告】' ;;
    *) printf '?' ;;
  esac
}

# bounded <seconds> <command>...: run within the step limit and within what is
# left of the whole run. Returns 124 when there is no time left.
# その段の上限と、全体の残り時間の、短いほうで区切って走らせる。残り時間が無ければ
# 124 を返す。
bounded() {
  local limit="$1" left
  shift
  left=$((total_limit - SECONDS))
  [ "$left" -gt 0 ] || return 124
  [ "$limit" -le "$left" ] || limit="$left"
  timeout -k 1 "$limit" "$@" </dev/null
}

timed_out() { [ "$1" -eq 124 ] || [ "$1" -eq 137 ]; }

# why <exit code> <output>: the tail of a one-line reason / 理由の後半
why() {
  local line
  if timed_out "$1"; then
    printf '時間切れになった'
    return 0
  fi
  line="$(first_line "$2")"
  printf '失敗した(終了コード %s%s)' "$1" "${line:+: $line}"
}

read_limit() {
  local name="$1" value="${!1:-$2}"
  [[ "$value" =~ ^[1-9][0-9]{0,3}$ ]] || stop 2 "$name が 1〜9999 の整数ではない: $(printable "$value")"
  limit_value="$value"
}

limit_value=''
sync_limit=''
kv_limit=''
total_limit=''
set_limits() {
  read_limit CLAUDE_MAIL_SYNC_TIMEOUT "$1"; sync_limit="$limit_value"
  read_limit CLAUDE_MAIL_KV_TIMEOUT "$2"; kv_limit="$limit_value"
  read_limit CLAUDE_MAIL_TOTAL_TIMEOUT "$3"; total_limit="$limit_value"
  SECONDS=0
  command -v timeout >/dev/null 2>&1 || stop 2 'timeout コマンドが無いので、時間を区切れない'
  err_file="$(mktemp)" || stop 2 '一時ファイルを作れない'
}

need_atuin() {
  command -v atuin >/dev/null 2>&1 || stop 2 'atuin が無いので、郵便受けを扱えない'
}

check_addr() {
  [[ "$1" =~ $addr_re ]] || stop 1 "宛先を拒否した($(printable "$1")): 形が commander-<project> ではない。$addr_hint"
}

# check_subject <subject> <where the details go>
check_subject() {
  ! [[ "$1" =~ ^[[:space:]]*$ ]] || stop 1 '用件を拒否した: 空である'
  ! has_cntrl "$1" || stop 1 '用件を拒否した: 改行・タブなどの制御文字を含む'
  [ "${#1}" -le "$subject_max_bytes" ] \
    || stop 1 "用件を拒否した: ${#1} バイトあり、上限の $subject_max_bytes バイトを超えている。$2"
}

# The name of this machine, written into v2 values. Two machines must not share
# it, or list mixes up whose workers wrote a letter.
# この機械の名前。v2 の値に書く。2 台の機械が同じ名前だと、list はどの機械の
# worker の手紙かを取り違える。
machine=''
find_machine() {
  machine="${CLAUDE_MAIL_MACHINE:-$(uname -n 2>/dev/null || true)}"
  [[ "$machine" =~ $name_re ]] && [ "${#machine}" -le "$name_max_bytes" ] \
    || stop 2 "この機械の名前を値に書けない($(printable "$machine")): 英数字と「.」「_」「-」だけの名前を CLAUDE_MAIL_MACHINE に入れる"
}

# ---------------------------------------------------------------------------
# Notifications / 通知
# They never fail: a notification that cannot be shown is reported on stderr.
# 通知は失敗しない。出せなかった通知は stderr で知らせる。
# ---------------------------------------------------------------------------
# notify <title> <body>
notify() {
  local out reason rc=0
  local not_shown_re='"shown"[[:space:]]*:[[:space:]]*false'
  local reason_re='"reason"[[:space:]]*:[[:space:]]*"([^"]+)"'
  if ! command -v herdr >/dev/null 2>&1; then
    printf 'claude_mail.sh: herdr が無いので、決定者に通知できなかった\n' >&2
    return 0
  fi
  if ! command -v timeout >/dev/null 2>&1; then
    printf 'claude_mail.sh: timeout コマンドが無いので、決定者に通知しなかった\n' >&2
    return 0
  fi
  # herdr 0.9.5 takes the title first and each value as a separate argument. A
  # body that starts with "-" is still read as the value (observed, #955).
  # herdr 0.9.5 は、題を最初に、オプションの値を別の引数で受ける。「-」で始まる
  # 本文も値として読む(実物で観測。#955)。
  out="$(timeout -k 1 "$notify_limit" herdr notification show "$1" --body "$2" --sound request 2>&1 </dev/null)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'claude_mail.sh: herdr notification show が%s。決定者に通知できなかった\n' "$(why "$rc" "$out")" >&2
    return 0
  fi
  # herdr exits 0 even when it shows nothing. No retry: a consult stays in the
  # mailbox, and the exit code of post tells the worker about an unplaced letter.
  # Read without jq, which this machine may lack.
  # herdr は、通知を出さなくても 0 で終わる。再送はしない。【相談】は郵便受けに残り、
  # 置けなかった手紙は post の終了コードで worker に伝わるためである。jq は無い機械が
  # あるので使わない。
  if [[ "$out" =~ $not_shown_re ]]; then
    reason='不明'
    ! [[ "$out" =~ $reason_re ]] || reason="$(printable "${BASH_REMATCH[1]}")"
    printf 'claude_mail.sh: herdr が通知を出さなかった(理由: %s)。決定者に通知できなかった\n' "$reason" >&2
  fi
}

notify_unplaced() {
  local what='手紙'
  case "$post_kind" in consult | report) what="$(label "$post_kind")" ;; esac
  notify 'claude_mail.sh: 手紙を置けなかった' \
    "$(printable "${post_sender:-差出人が不明}") の$what: ${last_problem:-理由が不明}"
}

# ---------------------------------------------------------------------------
# Places / 置き場
# The overrides of close_gate.sh are removed from its environment, as forget.sh
# does: a permission rule may allow this script without asking.
# close_gate.sh の差し替えは、forget.sh と同じく、呼ぶときの環境から外す。この
# スクリプトは、permission rule で確認なしに呼ばれうるためである。
# ---------------------------------------------------------------------------
project=''
vault=''
places_rc=0
gate_out=''

# where_gate [key]: close_gate.sh --where into gate_out; on failure leave the
# exit code in places_rc (3: no vault, or not in a repository).
# close_gate.sh --where の出力を gate_out に入れる。失敗したら、終了コードを
# places_rc に残す(3 は、vault が無いか、リポジトリの外)。
where_gate() {
  places_rc=0
  gate_out="$(bounded 5 env -u WTCLOSE_VAULT -u WTCLOSE_PROJECT -u WTCLOSE_GIT -u WTCLOSE_NOW \
    bash "$gate" --where "$@" 2>/dev/null)" || places_rc=$?
  [ "$places_rc" -eq 0 ]
}

# Resolve project and vault / project と vault を求める
resolve_places() {
  local line wb=''
  where_gate || return 1
  while IFS= read -r line; do
    case "$line" in
      project=*) project="${line#project=}" ;;
      workbench_dir=*) wb="${line#workbench_dir=}" ;;
    esac
  done <<<"$gate_out"
  # workbench_dir is <vault>/AgentMemory/workbench/<project>
  case "$wb" in
    */"$wb_rel"/*) vault="${wb%/"$wb_rel"/*}" ;;
    *) places_rc=1; return 1 ;;
  esac
}

# Resolve the project only; it needs no vault (#946).
# project だけを求める。vault は要らない(#946)。
resolve_project() {
  where_gate project || return 1
  project="$gate_out"
}

# find_place: project, and vault when there is one ('' when there is none).
# Leaves places_rc 3 outside a repository.
# project と、在れば vault を求める(無ければ '')。リポジトリの外では places_rc を
# 3 にして返す。
find_place() {
  vault=''
  ! resolve_places || return 0
  [ "$places_rc" -eq 3 ] || return 1
  vault=''
  resolve_project
}

# A linked worktree has its own git dir / linked worktree は自分の git dir を持つ
in_linked_worktree() {
  local dirs
  dirs="$(bounded 2 git rev-parse --path-format=absolute --git-dir --git-common-dir 2>/dev/null)" || return 1
  [ "${dirs%%$'\n'*}" != "${dirs##*$'\n'}" ]
}

# Compare names as strings: -d would accept "Obsidian" for "obsidian" on a
# case-insensitive file system, and such a bell would never be read.
# 名前を文字列で比べる。大文字小文字を区別しないファイルシステムでは、-d が
# 「obsidian」に対して「Obsidian」を通してしまい、その呼び鈴は誰にも読まれない。
has_project() {
  local dir
  for dir in "$vault/AgentMemory"/*/; do
    dir="${dir%/}"
    [ "${dir##*/}" != "$1" ] || return 0
  done
  return 1
}

# ---------------------------------------------------------------------------
# Documents / 文書
# The sender and the reader use the same check, on the real path: a link inside
# the workbench of either machine may point anywhere.
# 送る側も読む側も、同じ検査を実体のパスに対して行う。どちらの機械の作業記憶でも、
# 中に置かれたリンクはどこでも指せるためである。
# ---------------------------------------------------------------------------
doc_rel=''   # the real path, relative to the vault / 実体のパス(vault からの相対)
doc_error='' # never holds a path / パスを含まない

# resolve_doc <path>: sets doc_rel and returns 0, or sets doc_error and returns
# 1 (refused) or 2 (no workbench).
# doc_rel を決めて 0 を返す。だめなら doc_error を決めて、1(拒否)か 2(作業記憶が
# 無い)を返す。
resolve_doc() {
  local real wb_real
  doc_rel=''
  doc_error='実在しないファイルを指している'
  real="$(realpath -e -- "$1" 2>/dev/null)" || return 1
  doc_error="指す作業記憶($wb_rel/)が vault に無い"
  wb_real="$(realpath -e -- "$vault/$wb_rel" 2>/dev/null)" || return 2
  doc_error='制御文字を含むパスを指している'
  ! has_cntrl "$real" || return 1
  doc_error='作業記憶の外を指している'
  [[ "$real" == "$wb_real"/* ]] || return 1
  doc_error='通常の md ファイルではない'
  [[ -f "$real" && "$real" == *.md ]] || return 1
  doc_error=''
  doc_rel="$wb_rel/${real#"$wb_real"/}"
}

# ---------------------------------------------------------------------------
# atuin
# ---------------------------------------------------------------------------
sync_error=''
sync_now() {
  local out rc=0
  out="$(bounded "$sync_limit" atuin sync 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    sync_error="atuin sync が$(why "$rc" "$out")"
    return 1
  fi
  if [[ "$out" != *"$sync_done"* ]]; then
    sync_error="atuin sync が「$sync_done」を出さずに終わった($(first_line "$out"))"
    return 1
  fi
}

# kv <args>...: stdout in kv_out, exit code as is, stderr in err_file.
# ATUIN_AUTO_SYNC=false: depending on the settings, an atuin subcommand may sync
# by itself. This script syncs only where it says so.
# 標準出力を kv_out に、標準エラーを err_file に入れ、終了コードはそのまま返す。
# ATUIN_AUTO_SYNC=false を付ける。atuin の設定によっては、サブコマンドの実行で自動の
# 同期が走るためである。このスクリプトは、明示した場所でだけ同期する。
kv_out=''
kv() {
  local rc=0
  kv_out="$(bounded "$kv_limit" env ATUIN_AUTO_SYNC=false atuin kv "$@" 2>"$err_file")" || rc=$?
  return "$rc"
}

# new_key <sender>: the key and the local time of a value written now, in key
# and time / 今書く値のキーと現地の時刻を、key と time に入れる
key=''
time=''
new_key() {
  local epoch
  epoch="$(date +%s)"
  # The random part keeps two values put in the same second apart.
  # 同じ秒に置いた 2 通は、乱数の部分で分かれる。
  key="$(date -u -d "@$epoch" '+%Y%m%d-%H%M%S')-$1-$(printf '%04x%04x' "$RANDOM" "$RANDOM")"
  time="$(date -d "@$epoch" '+%Y-%m-%dT%H:%M:%S%z')"
}

# ---------------------------------------------------------------------------
# send
# ---------------------------------------------------------------------------
cmd_send() {
  [ "$#" -eq 3 ] || usage 'send の引数は 3 つ'
  local addr="$1" doc="$2" subject="$3"
  local from value rc=0
  set_limits 30 5 45
  check_addr "$addr"
  check_subject "$subject" '詳しい内容は文書に書く'
  resolve_places || stop 2 'vault とプロジェクトを求められない(close_gate.sh --where が失敗した)'
  has_project "${addr#"$addr_prefix"}" \
    || stop 1 "宛先を拒否した($addr): vault に AgentMemory/${addr#"$addr_prefix"} が無いので、誰も読まない。$addr_hint"

  resolve_doc "$doc" || stop "$?" "文書を拒否した($(printable "$doc")): $doc_error"

  from="$addr_prefix$project"
  [[ "$from" =~ $addr_re ]] || stop 2 "差出人の名前を作れない($(printable "$from"))"
  find_machine
  need_atuin
  new_key "$from"
  value="v2"$'\t'"$from"$'\t'"$time"$'\t'"$machine"$'\t'notice$'\t'"$doc_rel"$'\t'"$subject"
  kv set -n "$ns_prefix$addr" -k "$key" "$value" || rc=$?
  [ "$rc" -eq 0 ] || stop 3 "atuin kv set が$(why "$rc" "$(cat "$err_file")")。$(timed_out "$rc" && printf '呼び鈴を置けたかどうかは分からない' || printf '呼び鈴は置いていない')"
  printf 'sent %s %s\n' "$addr" "$key"
  sync_now || stop 4 "$sync_error。呼び鈴はこの機械に置いた。次の atuin sync で相手に届くので、送り直さない(送り直すと 2 通になる)"
  # visible_here hides it here, even from a commander of another project on this
  # machine: that commander could ack a bell meant for another machine.
  # visible_here は、この機械の別のプロジェクトの司令塔にも出さない。出すと、別の
  # 機械あての呼び鈴を、その司令塔が先に ack で消しうるためである。
  printf 'この呼び鈴は、同じ機械の list には出ない(見るときは list --all)\n'
  finish 0
}

# ---------------------------------------------------------------------------
# post
# ---------------------------------------------------------------------------
cmd_post() {
  [ "$#" -eq 3 ] || usage 'post の引数は 3 つ'
  local kind="$1" from="$2" subject="$3"
  local addr value rc=0
  post_kind="$kind"
  post_sender="$from"
  set_limits 10 5 15
  case "$kind" in
    consult | report) ;;
    *) stop 1 "種別を拒否した($(printable "$kind")): consult(【相談】)か report(【報告】)で書く" ;;
  esac
  [[ "$from" =~ $name_re ]] && [ "${#from}" -le "$name_max_bytes" ] \
    || stop 1 "差出人を拒否した($(printable "$from")): 英数字と「.」「_」「-」だけの、$name_max_bytes バイトまでの名前で書く(ブランチ名の「/」は使えない)"
  check_subject "$subject" '詳しい内容は会話に書く'
  if ! resolve_project; then
    [ "$places_rc" -ne 3 ] || stop 2 'git リポジトリの外なので、宛先の commander-<project> を求められない'
    stop 2 "close_gate.sh --where project が$(why "$places_rc" '')。宛先を求められない"
  fi
  addr="$addr_prefix$project"
  [[ "$addr" =~ $addr_re ]] || stop 2 "宛先を作れない($(printable "$addr")): プロジェクトの名前が英数字と「.」「_」「-」だけではない"
  find_machine
  need_atuin
  new_key "$from"
  value="v2"$'\t'"$from"$'\t'"$time"$'\t'"$machine"$'\t'"$kind"$'\t'$'\t'"$subject"
  kv set -n "$ns_prefix$addr" -k "$key" "$value" || rc=$?
  [ "$rc" -eq 0 ] || stop 3 "atuin kv set が$(why "$rc" "$(cat "$err_file")")。$(timed_out "$rc" && printf '手紙を置けたかどうかは分からない' || printf '手紙は置いていない')"
  printf 'posted %s %s\n' "$addr" "$key"
  [ "$kind" != consult ] || notify "【相談】$addr あて" "$from: $subject"
  finish 0
}

# ---------------------------------------------------------------------------
# Reading values / 値を読む
# ---------------------------------------------------------------------------
v_from=''
v_time=''
v_machine=''
v_kind=''
v_doc=''
v_subject=''

# parse_value <value>: split a v1 or v2 value into the v_* variables. Returns 1
# when the value breaks the format contract.
# v1 か v2 の値を v_* に分ける。書式の契約に合わなければ 1 を返す。
parse_value() {
  local rest="$1"
  v_from='' v_time='' v_machine='' v_kind='' v_doc='' v_subject=''
  [[ "$rest" != *$'\n'* ]] || return 1
  case "$rest" in
    v1$'\t'*$'\t'*$'\t'*$'\t'*)
      rest="${rest#*$'\t'}"
      v_from="${rest%%$'\t'*}"; rest="${rest#*$'\t'}"
      v_time="${rest%%$'\t'*}"; rest="${rest#*$'\t'}"
      v_doc="${rest%%$'\t'*}"; rest="${rest#*$'\t'}"
      v_kind=notice
      [[ "$v_from" =~ $addr_re && -n "$v_doc" ]] || return 1
      ;;
    v2$'\t'*$'\t'*$'\t'*$'\t'*$'\t'*$'\t'*)
      rest="${rest#*$'\t'}"
      v_from="${rest%%$'\t'*}"; rest="${rest#*$'\t'}"
      v_time="${rest%%$'\t'*}"; rest="${rest#*$'\t'}"
      v_machine="${rest%%$'\t'*}"; rest="${rest#*$'\t'}"
      v_kind="${rest%%$'\t'*}"; rest="${rest#*$'\t'}"
      v_doc="${rest%%$'\t'*}"; rest="${rest#*$'\t'}"
      [[ "$v_from" =~ $name_re && "$v_machine" =~ $name_re ]] || return 1
      case "$v_kind" in notice | consult | report) ;; *) return 1 ;; esac
      ;;
    *) return 1 ;;
  esac
  v_subject="$rest"
  [[ "$v_time" =~ $time_re ]] || return 1
  # The path must stay inside the workbench even in a value written by hand.
  # 手で書かれた値でも、パスは作業記憶の中に限る。
  [ -z "$v_doc" ] && return 0
  ! has_cntrl "$v_doc" && [[ "$v_doc" == "$wb_rel"/*.md && "/$v_doc/" != */../* ]]
}

# ---------------------------------------------------------------------------
# list
# ---------------------------------------------------------------------------
kind_filter='' # empty: every kind / 空なら全部の種別

want_kind() { [ -z "$kind_filter" ] || [[ ",$kind_filter," == *",$1,"* ]]; }

# Bells from other machines and letters from workers on this machine. A v1 bell
# has no machine and comes from another machine, as before v2.
# 別の機械からの呼び鈴と、同じ機械の worker からの手紙を出す。v1 の呼び鈴は機械を
# 持たず、v2 より前と同じく別の機械からのものとして扱う。
visible_here() {
  case "$v_kind" in
    notice) [ "$v_machine" != "$machine" ] ;;
    *) [ "$v_machine" = "$machine" ] ;;
  esac
}

# show_rest <head> <ack hint>: one line, from the document onward
# 1 行を、文書の欄から後ろまで出す
show_rest() {
  local head="$1" hint="$2" subject
  subject="$(printable "$v_subject")"
  if [ -z "$v_doc" ]; then
    printf '%s 用件=%s %s\n' "$head" "$subject" "$hint"
  elif [ -z "$vault" ]; then
    # Neither the path nor the ack: the document cannot be read here.
    # パスも ack の案内も出さない。ここでは文書を読めない。
    printf '%s 文書=%s (この機械に vault が無いので読めない) 用件=%s\n' "$head" "$v_doc" "$subject"
  elif [ ! -e "$vault/$v_doc" ] && [ ! -L "$vault/$v_doc" ]; then
    printf '%s 文書=%s (本文がまだ届いていない。届くまで ack しない) 用件=%s\n' "$head" "$vault/$v_doc" "$subject"
  elif resolve_doc "$vault/$v_doc"; then
    printf '%s 文書=%s 用件=%s %s\n' "$head" "$vault/$v_doc" "$subject" "$hint"
  else
    # Neither the path nor the ack: the reader must not open it, and the bell stays.
    # パスも ack の案内も出さない。読ませず、呼び鈴は残す。
    printf '%s 文書が%s。読まない 用件=%s\n' "$head" "$doc_error" "$subject"
  fi
}

# show_mail <address> <key>: print one bell or letter as one line, or nothing
# when this place does not show it. Sets shown_as: shown | hidden | retry.
# 呼び鈴か手紙 1 件を 1 行で出す。この場所で出さないものは何も出さない。shown_as を
# shown(出した)・hidden(出さない)・retry(読めなかった)のどれかにする。
shown_as=''
show_mail() {
  local addr="$1" key="$2" head rc=0
  local ack="bash ~/.claude/scripts/claude_mail.sh ack $addr $key"
  shown_as=hidden
  kv get -n "$ns_prefix$addr" "$key" || rc=$?
  if [ "$rc" -ne 0 ]; then
    want_kind notice || return 0
    shown_as=retry
    printf '呼び鈴 %s 宛先=%s 値を読めなかった(atuin kv get が%s)\n' "$key" "$addr" "$(why "$rc" "$(cat "$err_file")")"
    return 0
  fi
  if ! parse_value "$kv_out"; then
    want_kind notice || return 0
    shown_as=shown
    printf '呼び鈴 %s 宛先=%s 値の形が合わない | 読んで対応したら: %s\n' "$key" "$addr" "$ack"
    return 0
  fi
  want_kind "$v_kind" && visible_here || return 0
  shown_as=shown
  if [ "$v_kind" = notice ]; then
    head="呼び鈴 $key 宛先=$addr 差出人=$v_from"
    [ -z "$v_machine" ] || head+=" 機械=$v_machine"
    show_rest "$head 時刻=$v_time" "| 読んで対応したら: $ack"
  else
    show_rest "$(label "$v_kind") $key 宛先=$addr 差出人=$v_from 時刻=$v_time" "| 扱い終えたら: $ack"
  fi
}

# ---------------------------------------------------------------------------
# What a session has seen (--session) / セッションに出したもの(--session)
# One file per session: "shown <key>" or "hidden <key>" per line. A key that is
# missing, or a file that is gone or unreadable, means "not seen yet", so a
# broken record hands over everything instead of hiding anything.
# セッションごとに 1 つのファイルを置き、1 行に「shown <キー>」か「hidden <キー>」を
# 書く。記録に無いキーも、消えたり読めなかったりするファイルも「まだ出していない」と
# 読むので、記録が壊れたときは、何も隠さずに全部を渡す。
# ---------------------------------------------------------------------------
seen_dir="${XDG_STATE_HOME:-$HOME/.local/state}/claude_mail"
seen_file=''
declare -A seen=()
seen_next=''

# One line that breaks the format, or a read that fails, drops every mark of
# the file: a record broken in part hands over everything, too.
# 形の合わない行が 1 行でも在るか、読む途中で失敗したら、そのファイルの印を全部
# 捨てる。一部だけ壊れた記録でも、全部を渡す。
load_seen() {
  local line mark key ok=1
  seen_file="$seen_dir/seen-$1"
  [ -r "$seen_file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    mark=''
    key=''
    if [[ "$line" =~ ^(shown|hidden)\ (.+)$ ]]; then
      mark="${BASH_REMATCH[1]}"
      key="${BASH_REMATCH[2]}"
    fi
    if [ -z "$mark" ] || ! [[ "$key" =~ $key_re ]]; then
      ok=''
      break
    fi
    seen["$key"]="$mark"
  done <"$seen_file" 2>/dev/null || ok=''
  [ -n "$ok" ] || seen=()
}

# Keep only keys that are still in the mailbox, and forget old sessions. When
# the record cannot be written, the old record stays as it was: mail it already
# holds stays one line, and mail shown now is shown in full again next time.
# 郵便受けに残っているキーだけを残し、古いセッションの記録は消す。記録を書けない
# ときは、前の記録がそのまま残る。前に記録できた郵便は 1 行のままで、今出した郵便は
# 次も全文で出す。
readonly seen_warning='セッションに出した郵便を記録できなかった。今出した郵便は次も全文で渡す(前に記録できた郵便は 1 行のまま)'
save_seen() {
  local tmp
  { mkdir -p "$seen_dir" && tmp="$(mktemp "$seen_dir/.seen.XXXXXX")"; } 2>/dev/null \
    || { warn "$seen_warning"; return 0; }
  if printf '%s' "$seen_next" >"$tmp" 2>/dev/null && mv -f "$tmp" "$seen_file" 2>/dev/null; then
    find "$seen_dir" -maxdepth 1 -type f -name 'seen-*' -mtime "+$seen_days" -delete 2>/dev/null || true
  else
    rm -f "$tmp"
    warn "$seen_warning"
  fi
}

cmd_list() {
  local addr='' all='' no_sync='' max='' session='' sync=1
  local key keys rc=0 read_count=0 left=0 again=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --to)
        [ "$#" -ge 2 ] || usage '--to に宛先が無い'
        addr="$2"
        shift 2
        ;;
      --kind)
        [ "$#" -ge 2 ] || usage '--kind に種別が無い'
        [[ ",$2," =~ ^(,(notice|consult|report))+,$ ]] || usage "--kind は notice・consult・report を「,」でつなぐ: $(printable "$2")"
        kind_filter="$2"
        shift 2
        ;;
      --max)
        [ "$#" -ge 2 ] || usage '--max に数が無い'
        [[ "$2" =~ ^[1-9][0-9]{0,3}$ ]] || usage "--max は 1〜9999 の整数: $(printable "$2")"
        max="$2"
        shift 2
        ;;
      --session)
        [ "$#" -ge 2 ] || usage '--session に id が無い'
        [[ "$2" =~ $session_re ]] || usage "--session の id は英数字と「.」「_」「-」だけ: $(printable "$2")"
        session="$2"
        shift 2
        ;;
      --no-sync) no_sync=1; shift ;;
      --all) all=1; shift ;;
      *) usage "list が知らない引数: $(printable "$1")" ;;
    esac
  done
  [ -z "$all" ] || [ -z "$addr$kind_filter$max$session" ] || usage '--all は --to・--kind・--max・--session と一緒に使えない'
  # What a session has seen depends on the kinds shown / セッションに出したものは、出す種別で変わる
  [ -z "$session" ] || [ -z "$kind_filter" ] || usage '--session は --kind と一緒に使えない'
  [ -z "$no_sync" ] || sync=''
  set_limits 10 2 15
  [ -z "$all" ] || list_all "$sync"
  if ! find_place; then
    # 3 = not in a repository: nothing to read here.
    # 3 はリポジトリの外。ここで読むものは無い。
    [ "$places_rc" -ne 3 ] || finish 0
    stop 2 "close_gate.sh --where が$(why "$places_rc" '')。郵便受けを確かめていない"
  fi
  if [ -z "$addr" ]; then
    ! in_linked_worktree || finish 0
    addr="$addr_prefix$project"
    # The hook runs in every session, so do not sync where no bell can be:
    # send refuses a project that has no folder in the vault, and letters from
    # workers on this machine need no sync.
    # hook は全部のセッションで走るので、呼び鈴がありえない場所では同期しない。send は
    # vault にフォルダの無いプロジェクトを拒否し、同じ機械の worker の手紙に同期は要らない。
    if [ -z "$vault" ] || ! has_project "$project"; then
      sync=''
    fi
  fi
  [ -n "$vault" ] || sync=''
  check_addr "$addr"
  need_atuin
  find_machine
  [ -z "$session" ] || load_seen "$session"
  # The receiver cannot read a bell before it syncs / 受け取る側は、同期の前には呼び鈴を読めない
  if [ -n "$sync" ]; then
    sync_now || stop 3 "$sync_error。郵便受けを確かめていない"
  fi
  kv list -n "$ns_prefix$addr" || rc=$?
  [ "$rc" -eq 0 ] || stop 3 "atuin kv list が$(why "$rc" "$(cat "$err_file")")。郵便受けを確かめていない"
  keys="$(sort <<<"$kv_out")"
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    if ! [[ "$key" =~ $key_re ]]; then
      warn "$ns_prefix$addr に、形の合わないキーがある: $(printable "$key")"
      continue
    fi
    if [ -n "${seen[$key]:-}" ]; then
      seen_next+="${seen[$key]} $key"$'\n'
      [ "${seen[$key]}" != shown ] || again=$((again + 1))
      continue
    fi
    if [ -n "$max" ] && [ "$read_count" -ge "$max" ]; then
      left=$((left + 1))
      continue
    fi
    read_count=$((read_count + 1))
    show_mail "$addr" "$key"
    [ "$shown_as" = retry ] || seen_next+="$shown_as $key"$'\n'
  done <<<"$keys"
  [ "$left" -eq 0 ] \
    || printf 'ほかに %s 件の値を読んでいない(--max %s で打ち切った。全部は bash ~/.claude/scripts/claude_mail.sh list --no-sync --to %s で見る)\n' "$left" "$max" "$addr"
  [ "$again" -eq 0 ] \
    || printf '既に渡した未読が %s 通ある(読み直すときは bash ~/.claude/scripts/claude_mail.sh list --no-sync --to %s)\n' "$again" "$addr"
  [ -z "$session" ] || save_seen
  finish 0
}

# age <key> <now>: how long ago a key was written / キーを書いてからの時間
age() {
  local k="$1" t d
  t="$(date -u -d "${k:0:4}-${k:4:2}-${k:6:2} ${k:9:2}:${k:11:2}:${k:13:2}" +%s 2>/dev/null)" || { printf '?'; return 0; }
  d=$(($2 - t))
  [ "$d" -ge 0 ] || d=0
  if [ "$d" -lt 3600 ]; then
    printf '%d分' $((d / 60))
  elif [ "$d" -lt 86400 ]; then
    printf '%d時間' $((d / 3600))
  else
    printf '%d日' $((d / 86400))
  fi
}

# split_ns_key <line>: split one "<namespace>.<key>" line of "kv list -a" into
# split_ns and split_key. Both a namespace and a key may contain ".", even
# ".<time>-", so every "." that leaves a valid address and a valid key is a
# candidate. One candidate is taken as it is; among more, the one whose
# namespace really holds the key is taken.
# 「kv list -a」の 1 行「<名前空間>.<キー>」を split_ns と split_key に分ける。
# 名前空間もキーも「.」を含みえ、「.<時刻>-」を含むこともある。そこで、正しい宛先と
# 正しいキーが残る「.」を全部候補にする。候補が 1 つならそれを使い、2 つ以上なら、
# 名前空間が実際にそのキーを持つ候補を使う。
split_ns=''
split_key=''
declare -A ns_listing=()
split_ns_key() {
  local line="$1" i ns key
  local -a cand_ns=() cand_key=()
  split_ns=''
  split_key=''
  for ((i = 0; i < ${#line}; i++)); do
    [ "${line:i:1}" = . ] || continue
    ns="${line:0:i}"
    key="${line:i+1}"
    [[ "${ns#"$ns_prefix"}" =~ $addr_re && "$key" =~ $key_re ]] || continue
    cand_ns+=("$ns")
    cand_key+=("$key")
  done
  [ "${#cand_ns[@]}" -gt 0 ] || return 1
  for ((i = 0; i < ${#cand_ns[@]}; i++)); do
    if [ "${#cand_ns[@]}" -eq 1 ] || ns_holds "${cand_ns[i]}" "${cand_key[i]}"; then
      split_ns="${cand_ns[i]}"
      split_key="${cand_key[i]}"
      return 0
    fi
  done
  return 1
}

# ns_holds <namespace> <key>: whether "kv list -n" of the namespace has the key
# 名前空間の「kv list -n」がそのキーを持つか
ns_holds() {
  if [ -z "${ns_listing[$1]+set}" ]; then
    kv list -n "$1" || return 1
    ns_listing["$1"]="$kv_out"
  fi
  grep -qxF -- "$2" <<<"${ns_listing[$1]}"
}

# list --all: one table for people / 人が見る 1 つの表
list_all() {
  local sync="$1" line key addr all_out pairs='' sorted now rc=0 header=1
  need_atuin
  if [ -n "$sync" ]; then
    sync_now || stop 3 "$sync_error。郵便受けを確かめていない(--no-sync を付けると、この機械に在る分だけを読む)"
  fi
  kv list -a || rc=$?
  [ "$rc" -eq 0 ] || stop 3 "atuin kv list が$(why "$rc" "$(cat "$err_file")")。郵便受けを確かめていない"
  all_out="$kv_out"
  while IFS= read -r line; do
    [[ "$line" == "$ns_prefix$addr_prefix"* ]] || continue
    if ! split_ns_key "$line"; then
      warn "形の合わないキーがある: $(printable "$line")"
      continue
    fi
    pairs+="${split_ns#"$ns_prefix"}"$'\t'"$split_key"$'\n'
  done <<<"$all_out"
  sorted="$(sort <<<"$pairs")"
  now="$(date +%s)"
  while IFS=$'\t' read -r addr key; do
    [ -n "$key" ] || continue
    if [ -n "$header" ]; then
      printf '宛先\t種別\t差出人\t機械\t置いてから\t用件\n'
      header=''
    fi
    rc=0
    kv get -n "$ns_prefix$addr" "$key" || rc=$?
    if [ "$rc" -ne 0 ]; then
      printf '%s\t?\t-\t-\t%s\t(値を読めなかった: atuin kv get が%s)\n' "$addr" "$(age "$key" "$now")" "$(why "$rc" "$(cat "$err_file")")"
    elif parse_value "$kv_out"; then
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$addr" "$(label "$v_kind")" "$v_from" "${v_machine:--}" \
        "$(age "$key" "$now")" "$(printable "$v_subject")"
    else
      printf '%s\t?\t-\t-\t%s\t(値の形が合わない。キー %s)\n' "$addr" "$(age "$key" "$now")" "$key"
    fi
  done <<<"$sorted"
  finish 0
}

# ---------------------------------------------------------------------------
# hook
# The output of a UserPromptSubmit hook reaches the commander in its own frame,
# apart from what the decision maker typed. stderr is dropped: the same problem
# would be repeated at every prompt, and SessionStart already reports it.
# UserPromptSubmit の hook の出力は、決定者の入力とは別の枠で司令塔に届く。stderr は
# 捨てる。同じ問題を入力のたびに繰り返すことになり、SessionStart が既に知らせるため。
# ---------------------------------------------------------------------------
cmd_hook() {
  [ "$#" -eq 0 ] || usage 'hook は引数を取らない'
  local input sid='' out=''
  local -a args=(list --no-sync --max "$hook_max")
  input="$(cat 2>/dev/null || true)"
  if command -v jq >/dev/null 2>&1; then
    sid="$(jq -r '.session_id // empty | strings' <<<"$input" 2>/dev/null || true)"
  fi
  ! [[ "$sid" =~ $session_re ]] || args+=(--session "$sid")
  out="$(CLAUDE_MAIL_TOTAL_TIMEOUT="${CLAUDE_MAIL_TOTAL_TIMEOUT:-$hook_total}" \
    CLAUDE_MAIL_KV_TIMEOUT="${CLAUDE_MAIL_KV_TIMEOUT:-1}" \
    bash "${BASH_SOURCE[0]}" "${args[@]}" 2>/dev/null </dev/null)" || true
  [ -z "$out" ] || printf '%s\n%s\n' "$hook_header" "$out"
  finish 0
}

# ---------------------------------------------------------------------------
# ack
# ---------------------------------------------------------------------------
cmd_ack() {
  [ "$#" -eq 2 ] || usage 'ack の引数は 2 つ'
  local addr="$1" key="$2" rc=0
  set_limits 30 5 45
  check_addr "$addr"
  [[ "$key" =~ $key_re ]] || stop 1 "キーを拒否した($(printable "$key")): 形が合わない。list が出すキーをそのまま渡す"
  need_atuin
  kv list -n "$ns_prefix$addr" || rc=$?
  [ "$rc" -eq 0 ] || stop 3 "atuin kv list が$(why "$rc" "$(cat "$err_file")")。呼び鈴は消していない"
  grep -qxF -- "$key" <<<"$kv_out" \
    || stop 1 "キーを拒否した($key): $addr あての郵便に無い(既に消したか、まだ同期していない)"
  kv delete -n "$ns_prefix$addr" "$key" || rc=$?
  [ "$rc" -eq 0 ] || stop 3 "atuin kv delete が$(why "$rc" "$(cat "$err_file")")。$(timed_out "$rc" && printf '呼び鈴を消せたかどうかは分からない' || printf '呼び鈴は消していない')"
  printf 'acked %s %s\n' "$addr" "$key"
  sync_now || stop 4 "$sync_error。呼び鈴はこの機械では消した。次の atuin sync でほかの機械からも消える"
  finish 0
}

# ---------------------------------------------------------------------------
# Main / 本体
# ---------------------------------------------------------------------------
case "$cmd" in
  send) shift; cmd_send "$@" ;;
  post) shift; cmd_post "$@" ;;
  list) shift; cmd_list "$@" ;;
  hook) shift; cmd_hook "$@" ;;
  ack) shift; cmd_ack "$@" ;;
  -h | --help) sed -n '2,/^set -euo/{/^#/p}' "$0"; finish 0 ;;
  '') usage 'サブコマンドが無い' ;;
  *) usage "知らないサブコマンド: $(printable "$cmd")" ;;
esac
