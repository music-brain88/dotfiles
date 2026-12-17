#!/usr/bin/env bash
# Stop hook: no turn ends while a worker runs unwatched
# Stop hook: 働いている worker の待ち受けが無いまま、ターンを終えさせない
#
# A worker's letter does not start a turn of the commander; only a background
# wait does. When the commander sends an instruction and forgets the wait, the
# letter stays unread until the user types something (#958). This hook runs at
# the end of every turn of every session and stops it once, with the command to
# run, when a worker that this session instructed is working and no background
# worker_wait.sh for it exists. Only worker_wait.sh counts: `herdr agent wait`
# watches a state, not the mailbox, and ends when the worker rests for CI.
# worker の手紙は司令塔のターンを起こさない。起こすのは裏の待ち受けだけである。
# 司令塔が指示を送って待ち受けを忘れると、手紙は決定者が何か入力するまで読まれない
# (#958)。この hook は全部のセッションのターンの終わりに走り、そのセッションが指示を
# 送った worker が働いていて、裏の worker_wait.sh が無いときに、1 回だけ止めて、流す
# コマンドを知らせる。数えるのは worker_wait.sh だけである。`herdr agent wait` が見る
# のは郵便受けでなく状態で、worker が CI を待って休むと終わるためである。
#
# Usage / 使い方:
#   worker_wait_gate.sh            # as the Stop hook (stdin = hook input JSON)
#   worker_wait_gate.sh --explain  # the same, and say on stderr why it passed
#                                  # 同じ判定をして、通した理由も stderr に出す
#
# Environment / 環境変数:
#   WORKER_WAIT_GATE=off   pass every turn / 全部のターンを通す
#
# Exit codes / 終了コード:
#   0  pass. Everything this hook cannot find out is a pass, too: no herdr, no
#      jq, an unreadable transcript, an unexpected failure of the hook itself.
#      通す。確かめられないとき(herdr が無い・jq が無い・記録を読めない・この hook
#      自身の想定外の失敗)も通す
#   2  stop once; the reason is on stderr / 1 回止める。理由は stderr に出す
#
# The full rules and the format of the transcript are in
# docs/reference/worker-wait.md of the dotfiles repository.
# 規則の全体と記録の形は、dotfiles の docs/reference/worker-wait.md にある。
set -euo pipefail

# Only a deliberate stop may leave with 2 / 2 で終わってよいのは、意図して止めるときだけ
verdict=pass
# shellcheck disable=SC2329 # invoked by the trap below / 下の trap から呼ばれる
on_exit() {
  [ "$verdict" != stop ] || exit 2
  exit 0
}
trap on_exit EXIT

explain=''
[ "${1:-}" != --explain ] || explain=1
# pass <why> / 通して理由を言う
pass() {
  [ -z "$explain" ] || printf 'pass: %s\n' "$1" >&2
  exit 0
}

# ---------------------------------------------------------------------------
# Cheap checks first: most sessions have nothing to do with a worker
# 安い確かめから先に行う。ほとんどのセッションは worker と関わりが無い
# ---------------------------------------------------------------------------
[ "${WORKER_WAIT_GATE:-}" != off ] || pass 'WORKER_WAIT_GATE=off'
[ "${HERDR_ENV:-}" = 1 ] || pass 'herdr の外'
for cmd in herdr jq grep timeout; do
  command -v "$cmd" >/dev/null 2>&1 || pass "$cmd が無い"
done

input="$(cat)"
# \037 does not merge empty fields as a tab would / タブと違い、空の欄がつぶれない
fields="$(jq -r '[.stop_hook_active == true, (.background_tasks | type), (.session_id // ""), (.transcript_path // "")]
  | map(tostring) | join("\u001f")' <<<"$input" 2>/dev/null)" || pass 'hook 入力を読めない'
IFS=$'\037' read -r active tasks_type session_id transcript <<<"$fields"
# true after any Stop hook stopped the turn, wtclose's close gate included. All
# Stop hooks run at the same turn end, so this one has had its say by then.
# どの Stop hook が止めた後でも true になる(wtclose の検問も含む)。Stop hook は同じ
# ターンの終わりに全部走るので、この hook はそのときに判定を済ませている。
[ "$active" != true ] || pass 'Stop hook が続けて止めた後(stop_hook_active)'
[ "$tasks_type" = array ] || pass 'hook 入力に background_tasks が無い'

# Workers in "working", without this session itself. The commander may address a
# worker by name or, when it has no name, by pane ID.
# working の worker。このセッション自身は除く。宛先は名前か、名前が無ければ pane ID。
agents="$(timeout 2 herdr agent list 2>/dev/null </dev/null \
  | jq -c --arg session "$session_id" --arg pane "${HERDR_PANE_ID:-}" '
      [.result.agents[]
       | select(.agent_status == "working" and .pane_id != $pane and .agent_session.value != $session)
       | {name, pane: .pane_id, ids: ([.name, .pane_id] | map(strings))}]' 2>/dev/null)" \
  || pass 'herdr agent list を読めない'
[ "$agents" != '[]' ] || pass 'working の worker が居ない'

transcript="${transcript/#\~\//${HOME:-}/}"
{ [ -f "$transcript" ] && [ -r "$transcript" ]; } || pass '記録ファイルを読めない'

# ---------------------------------------------------------------------------
# The transcript / 記録ファイル
# One JSON a line. The lines that can matter are picked by text first, since a
# transcript can grow to tens of megabytes; jq then reads only those.
#   instruction: type "assistant", .message.content[] with type "tool_use", name
#                "Bash" and .input.command
#   /wtclose   : the same with name "Skill" and .input.skill "wtclose", or type
#                "user" with <command-name>/wtclose</command-name>
# The format is not documented by Claude Code. Tests pin it, and --explain
# prints how many Bash commands were understood: 0 in a session that did send
# instructions means that the format has changed.
# 1 行に 1 つの JSON である。数十 MB になりうるので、先に文字列で行を選び、残った行
# だけを jq で読む。形は Claude Code の文書に無い。テストが形を固定し、--explain は
# 読めた Bash の命令の数を出す。指示を送ったセッションで 0 なら、形が変わっている。
# ---------------------------------------------------------------------------
line_re='herdr +agent +(start|prompt)|"skill": ?"wtclose"|<command-name>/wtclose</command-name>'

# Does a command address this worker? The target is the word after the verb.
# When the word is a plain name, only that name counts, so that a worker
# mentioned in the text of a prompt to another worker is not taken. When it is
# a variable ($n), an option or a line break, the name must appear somewhere in
# the command. A name never matches inside a longer one (claude-foo and
# claude-foo-2).
# 命令の宛先がこの worker かを見る。宛先は動詞の次の語である。語が名前そのものなら、
# その名前だけを認める。別の worker への指示の本文に出てくる名前を取り違えないため
# である。語が変数($n)かオプションか改行なら、命令のどこかに名前が在るかを見る。長い
# 名前の一部には当てない(claude-foo と claude-foo-2)。
# shellcheck disable=SC2016 # jq variables / jq の変数
judge='
def word: "\\s+([^\\s;|&()<>]+)";
def escaped: gsub("(?<c>[^A-Za-z0-9_-])"; "\\\(.c)");
def mentions($id): test("(?<![A-Za-z0-9_.-])" + ($id | escaped) + "(?![A-Za-z0-9_-]|[.][A-Za-z0-9])");
def addresses($verb; $ids):
  . as $command
  | any(scan($verb + word) | .[0] | gsub("[\"\u0027\\\\]"; "");
      . as $target
      | if test("^([$-]|$)") then any($ids[]; . as $id | $command | mentions($id))
        else any($ids[]; . == $target) end);
def wait_verb: "worker_wait\\.sh[\"\u0027]?";
# Claude Code cuts a command at 1000 characters and ends it with "… [+N chars]".
# A cut command may be a wait for this worker when the target touches the cut,
# when the target is a variable, or when only the name is in sight. A target
# that can be read as another name is a wait for that worker.
# Claude Code は命令を 1000 字で切り、末尾に「… [+N chars]」を付ける。切られた命令が
# この worker の待ち受けかもしれないのは、宛先が切れ目にかかるとき、宛先が変数の
# とき、名前だけが見えるときである。別の名前と読み切れる宛先は、その worker の
# 待ち受けである。
def may_wait_for($ids):
  "…? ?\\[\\+[0-9]+ chars\\]$" as $cut
  | test($cut)
    and (sub($cut; "") | . as $seen
      | if test("worker_wait\\.sh") then
          test(wait_verb + "(\\s+[^\\s;|&()<>]*)?$")
          or any(scan(wait_verb + word) | .[0] | gsub("[\"\u0027\\\\]"; ""); test("^([$-]|$)"))
        else any($ids[]; . as $id | $seen | mentions($id)) end);
def waits_for($ids): addresses(wait_verb; $ids) or may_wait_for($ids);
def finished: (.status // "running") | test("^(completed|failed|killed|stopped|done)$");

[$input[0].background_tasks[] | objects | select(finished | not) | .command | strings] as $running
| [inputs | fromjson? | objects
   | if .type == "assistant" then
       (.message.content? | arrays | .[] | objects | select(.type == "tool_use")
        | if .name == "Bash" then {command: (.input.command? | strings)}
          elif .name == "Skill" and .input.skill? == "wtclose" then {closing: true}
          else empty end)
     elif .type == "user" then
       (.message.content? | if type == "array" then (.[] | objects | select(.type == "text") | .text) else . end
        | strings | select(test("^\\s*<command-") and contains("<command-name>/wtclose</command-name>"))
        | {closing: true})
     else empty end] as $events
| ([$events | to_entries[] | select(.value.closing) | .key] | last // -1) as $closing
| ([$events[] | select(.command)] | length),
  ($agents[]
   | .ids as $ids
   | ([$events | to_entries[] | select(.value.command // "" | addresses("herdr\\s+agent\\s+(?:start|prompt)"; $ids)) | .key] | last) as $sent
   | select($sent != null)
   # From /wtclose on, the close gate looks after the waits: it asks the
   # commander to stop them or to write them down. Asking for a new one here
   # would send the commander back and forth.
   # /wtclose より後の待ち受けは、締めの検問が受け持つ。検問は、待ち受けを止めるか
   # 書き残すことを求める。ここで新しい待ち受けを求めると、司令塔が行き来する。
   | (if $sent < $closing then "closing"
      elif any($running[]; waits_for($ids)) then "watched"
      else "unwatched" end) + "\t" + (.name // .pane) + "\t" + (if .name then "named" else "" end))
'
# The input goes through a file descriptor, not an argument: one argument may
# not exceed 128 KiB on Linux.
# 入力は引数でなくファイル記述子で渡す。Linux では 1 つの引数が 128 KiB を超えられない。
found="$({ LC_ALL=C timeout 3 grep -aE "$line_re" -- "$transcript" || [ "$?" -eq 1 ]; } \
  | timeout 3 jq -nRr --argjson agents "$agents" --slurpfile input <(printf '%s' "$input") "$judge" 2>/dev/null)" \
  || pass '記録ファイルを調べられない'

commands=0
commands_text=''
names=''
reasons=''
while IFS=$'\t' read -r kind name named; do
  case "$kind" in
    unwatched)
      names+="${names:+、}$name"
      commands_text+="  bash ~/.claude/skills/wt/worker_wait.sh $name"
      # A letter from a worker without a name is signed with its branch (W-128)
      # 名前の無い worker の手紙は、ブランチから作った名前で届く(W-128)
      [ -n "$named" ] || commands_text+=' <作業指示に埋めた差出人の名前>'
      commands_text+=$'\n'
      ;;
    closing) reasons+="、$name は締めの検問が受け持つ" ;;
    watched) reasons+="、$name の待ち受けは在る" ;;
    *) commands="$kind" ;;
  esac
done <<<"$found"
[ -n "$names" ] || pass "止める worker が居ない(読めた Bash の命令 ${commands} 件${reasons})"

cat >&2 <<EOF
worker が働いているのに、このセッションに裏の待ち受けが無い: $names
このままターンを終えると、worker の【相談】【報告】が届いても、決定者が何か入力するまで気づけない(#958)。herdr agent wait は、worker が CI を待って休むと終わるので、待ち受けに数えない。
次のコマンドを、1 行ずつ Bash の run_in_background: true で流してから、ターンを終える。終わったら、出力の最後の行(result=…)と、その前の案内を読む。
${commands_text}待たなくてよい worker なら、何もせずにターンを終えてよい。この検問は、続けて 2 回は止めない。
EOF
verdict=stop
exit 2
