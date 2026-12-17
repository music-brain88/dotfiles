#!/usr/bin/env bash
# Tests for worker_wait_gate.sh / Stop hook の worker_wait_gate.sh のテスト
#
# Every case writes a transcript and the answer of a fake herdr under a
# temporary directory. The real herdr and the real transcripts are never read.
# The cases that run together with the close gate of wtclose are in
# .config/claude/skills/wtclose/tests/close_gate_test.sh.
# 各ケースは、一時ディレクトリに記録ファイルと偽の herdr の答えを書く。実物の herdr と
# 記録ファイルは読まない。wtclose の検問と一緒に動かすケースは
# .config/claude/skills/wtclose/tests/close_gate_test.sh に在る。
#
# A pass is checked by its reason (--explain), not only by exit code 0, so that
# a case cannot pass for a reason it does not test.
# 通ったことは、終了コード 0 だけでなく理由(--explain)で確かめる。試していない理由で
# たまたま通るケースを作らないためである。
#
# Usage / 使い方: bash .config/claude/scripts/tests/worker_wait_gate_test.sh [name-filter]
#
# The commands in the transcripts hold variables that must stay literal.
# 記録の中の命令は、変数を文字どおり含む。
# shellcheck disable=SC2016,SC2088
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
gate="$script_dir/../worker_wait_gate.sh"
settings="$script_dir/../../settings.json"
filter="${1:-}"

root="$(mktemp -d)"
trap 'chmod -R u+rw "$root" 2>/dev/null || true; rm -rf "$root"' EXIT
export HOME="$root/home"
mkdir -p "$HOME" "$root/bin"

# Fake herdr / 偽の herdr
# FAKE_HERDR=ok (print $FAKE_AGENTS) | fail | hang | garbage
cat >"$root/bin/herdr" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[ "$*" = 'agent list' ] || { echo "fake herdr: unexpected arguments: $*" >&2; exit 99; }
case "${FAKE_HERDR:-ok}" in
  ok) cat "$FAKE_AGENTS" ;;
  fail) echo '{"error":{"code":"server_not_running","message":"fake"}}' >&2; exit 1 ;;
  hang) exec sleep 30 ;;
  garbage) echo 'not json' ;;
esac
EOF
chmod +x "$root/bin/herdr"
# bin_without <command>: a PATH that has everything the hook calls but one
# hook が呼ぶコマンドのうち 1 つだけが無い PATH を作る
bin_without() {
  local dir="$root/without-$1" c
  mkdir -p "$dir"
  for c in bash cat grep timeout jq sleep; do
    [ "$c" = "$1" ] || ln -sf "$(command -v "$c")" "$dir/$c"
  done
  [ "$1" = herdr ] || ln -sf "$root/bin/herdr" "$dir/herdr"
  printf '%s' "$dir"
}
export PATH="$root/bin:$PATH"
export HERDR_ENV=1 HERDR_PANE_ID=w1:p1

# ---------------------------------------------------------------------------
# Fixture builders / fixture を作る関数
# ---------------------------------------------------------------------------
session='11111111-2222-3333-4444-555555555555'
case_dir='' transcript=''
new_case() {
  case_dir="$(mktemp -d "$root/case.XXXXXX")"
  transcript="$case_dir/$session.jsonl"
  export FAKE_AGENTS="$case_dir/agents.json"
  : >"$transcript"
  agents commander-proj w1:p1 working "$session"
}
# agents (<name> <pane> <status> <session>)...: name "-" means no name
# 名前の「-」は、名前が無いことを表す
agents() {
  jq -cn '{id: "cli:agent:list", result: {agents: [$ARGS.positional as $a | range(0; $a | length; 4)
    | {name: (if $a[.] == "-" then null else $a[.] end), pane_id: $a[. + 1], agent_status: $a[. + 2],
       cwd: "/w", agent_session: {value: $a[. + 3]}}]}}' --args "$@" >"$FAKE_AGENTS"
}
# worker <status>: the commander itself and claude-foo / 司令塔自身と claude-foo
worker() { agents commander-proj w1:p1 working "$session" claude-foo w2:p2 "$1" s-foo; }

# The lines of a transcript, with the fields Claude Code 2.1.349 wrote on
# 2026-12-17. The hook depends on type, message.content[].type, .name and
# .input only. When Claude Code changes them, change these lines first.
# 記録ファイルの行。2026-12-17 の Claude Code 2.1.349 が書いた欄を持つ。hook が頼るのは
# type と message.content[] の type・name・input だけである。Claude Code が形を変えた
# ときは、先にここの行を実物に合わせる。
tool_use() {
  jq -cn --arg name "$1" --argjson input "$2" --arg s "$session" '{parentUuid: "p", isSidechain: false,
    message: {model: "m", id: "msg_1", type: "message", role: "assistant",
      content: [{type: "tool_use", id: "toolu_1", name: $name, input: $input, caller: {type: "direct"}}],
      stop_reason: "tool_use"},
    type: "assistant", uuid: "u", timestamp: "2026-12-17T00:00:00.000Z", sessionId: $s, version: "2.1.349"}' >>"$transcript"
}
ran() { tool_use Bash "$(jq -cn --arg c "$1" '{command: $c, description: "d", timeout: 90000}')"; }
user_said() { jq -cn --arg t "$1" '{type: "user", message: {role: "user", content: $t}}' >>"$transcript"; }
tool_said() {
  jq -cn --arg t "$1" '{type: "user", message: {role: "user", content: [{type: "tool_result", tool_use_id: "t", content: $t}]}}' >>"$transcript"
}
# task <command> [status] [type]: one entry of background_tasks
task() {
  jq -cn --arg c "$1" --arg s "${2:-running}" --arg t "${3:-shell}" '{id: "b1", type: $t, status: $s, description: "d", command: $c}'
}

# ---------------------------------------------------------------------------
# Runner and assertions / 実行と検証
# ---------------------------------------------------------------------------
out='' err='' rc=0
# hook_input [task]... / run_raw <stdin> / run [task]...
hook_input() {
  local tasks
  tasks="$(printf '%s\n' "$@" | jq -cs .)"
  jq -cn --arg s "$session" --arg t "$transcript" --argjson b "$tasks" --argjson a "${ACTIVE:-false}" \
    '{session_id: $s, transcript_path: $t, cwd: "/w", hook_event_name: "Stop", stop_hook_active: $a,
      last_assistant_message: "done", background_tasks: $b, session_crons: []}'
}
run_raw() {
  rc=0
  bash "$gate" --explain <<<"$1" >"$case_dir/out" 2>"$case_dir/err" || rc=$?
  out="$(cat "$case_dir/out")"
  err="$(cat "$case_dir/err")"
}
run() { run_raw "$(hook_input "$@")"; }

current='' failures=0 passed=0
flunk() {
  printf 'FAIL %s: %s\n  exit=%s\n  stdout: %s\n  stderr: %s\n' "$current" "$1" "$rc" "$out" "$err"
  exit 1
}
# stops_for <name>...: exit 2 with the command of every worker, and no other
stops_for() {
  local name want=''
  [ "$rc" -eq 2 ] || flunk "want a stop for $*, got exit $rc"
  [ -z "$out" ] || flunk 'a stop must not print on stdout'
  for name in "$@"; do want+="  bash ~/.claude/skills/wt/worker_wait.sh $name"$'\n'; done
  [ "$(grep 'worker_wait\.sh' <<<"$err")"$'\n' = "$want" ] || flunk "want the commands: $want"
}
# passes_because <reason>
passes_because() {
  [ "$rc" -eq 0 ] || flunk "want a pass, got exit $rc"
  [ -z "$out" ] || flunk 'a pass must not print on stdout'
  grep -qF -- "$1" <<<"$err" || flunk "want the reason: $1"
}

# ---------------------------------------------------------------------------
# Stops / 止める
# ---------------------------------------------------------------------------
test_stops_when_the_instructed_worker_is_unwatched() {
  local command
  for command in 'herdr agent prompt claude-foo "【回答】A で進めて"' \
    'herdr agent prompt "claude-foo" "A"' \
    $'n=claude-foo\nherdr agent prompt $n "A"; herdr agent get $n' \
    'AGENT_NAME="claude-foo"; herdr agent prompt "$AGENT_NAME" "A"' \
    'n=claude-foo; herdr agent start ${n} --kind claude --pane w2:p2 | jq -c .' \
    'herdr agent prompt --wait claude-foo "A"' \
    $'herdr agent prompt \\\n  claude-foo "A"' \
    'for n in claude-foo claude-bar; do herdr agent prompt "$n" "A"; done' \
    'herdr agent prompt w2:p2 "A"'; do
    new_case
    worker working
    ran "$command"
    run
    stops_for claude-foo
    grep -qF '裏の待ち受けが無い: claude-foo' <<<"$err" || flunk "no reason for: $command"
  done
}

test_stops_for_every_unwatched_worker() {
  new_case
  agents claude-a w2:p2 working s-a claude-b w3:p3 working s-b claude-c w4:p4 working s-c
  ran 'herdr agent prompt claude-a "A"'
  ran 'herdr agent prompt claude-b "B"'
  ran 'herdr agent prompt claude-c "C"'
  run "$(task 'bash ~/.claude/skills/wt/worker_wait.sh claude-b')"
  stops_for claude-a claude-c
}

test_worker_without_a_name_is_named_by_its_pane() {
  new_case
  agents - w2:p2 working s-foo
  ran 'herdr agent prompt w2:p2 "A"'
  run
  stops_for 'w2:p2 <作業指示に埋めた差出人の名前>'
  run "$(task 'bash ~/.claude/skills/wt/worker_wait.sh w2:p2 feat-x')"
  passes_because 'w2:p2 の待ち受けは在る'
}

# One argument of a command may not exceed 128 KiB on Linux
# Linux では、命令の 1 つの引数が 128 KiB を超えられない
test_long_session_is_still_judged() {
  new_case
  worker working
  local i long
  long="$(printf 'あ%.0s' {1..2000})"
  for i in {1..40}; do ran "herdr agent prompt claude-foo \"$i $long\""; done
  [ "$(wc -c <"$transcript")" -gt 200000 ] || flunk 'the fixture is too small'
  run
  stops_for claude-foo
}

test_broken_line_does_not_hide_the_next() {
  new_case
  worker working
  printf '{"type":"assistant","message":{"content":[{"command":"herdr agent prompt\n' >>"$transcript"
  printf '"herdr agent prompt"\n{"type":"assistant","message":"herdr agent prompt"}\n' >>"$transcript"
  ran 'herdr agent prompt claude-foo "A"'
  run
  stops_for claude-foo
}

# ---------------------------------------------------------------------------
# A wait exists / 待ち受けが在る
# ---------------------------------------------------------------------------
test_passes_with_a_wait() {
  local command
  for command in 'bash ~/.claude/skills/wt/worker_wait.sh claude-foo' \
    'bash "$HOME/.claude/skills/wt/worker_wait.sh" "claude-foo"' \
    'n=claude-foo; bash ~/.claude/skills/wt/worker_wait.sh $n' \
    $'AGENT_NAME=claude-foo\nbash ~/.claude/skills/wt/worker_wait.sh "$AGENT_NAME"' \
    'bash ~/.claude/skills/wt/worker_wait.sh claude-foo > /s/wait-claude-foo.log'; do
    new_case
    worker working
    ran 'herdr agent prompt claude-foo "A"'
    run "$(task 'sleep 5')" "$(task "$command")"
    passes_because 'claude-foo の待ち受けは在る'
  done
}

# A wait for a state of herdr is not a wait for a letter: it ends when the worker
# rests for CI, or with --until blocked does not end when a letter comes.
# herdr の状態の待ちは、手紙の待ち受けではない。worker が CI を待って休むと終わり、
# --until blocked なら手紙が届いても終わらない。
test_waits_for_a_state_are_not_waits_for_a_letter() {
  local command
  for command in 'herdr agent wait claude-foo > /s/wait-claude-foo.json' \
    'herdr agent wait claude-foo --until blocked' \
    'n=claude-foo; S=/s; herdr agent wait $n --until working > $S/w.json && herdr agent wait $n > $S/x.json' \
    $'AGENT_NAME=claude-foo\nherdr agent wait "$AGENT_NAME"' \
    'herdr agent prompt claude-foo "A" --wait' \
    'herdr agent prompt claude-foo "A" --wait --until working --until blocked'; do
    new_case
    worker working
    ran 'herdr agent prompt claude-foo "A"'
    run "$(task "$command")"
    stops_for claude-foo
  done
}

test_other_background_tasks_are_not_waits() {
  local command
  for command in 'bash ~/.claude/skills/wt/worker_wait.sh claude-foo-2' \
    'n=claude-foo-2; bash ~/.claude/skills/wt/worker_wait.sh $n' \
    'n=my-claude-foo; bash ~/.claude/skills/wt/worker_wait.sh $n' \
    'bash ~/.claude/skills/wt/worker_wait.sh claude-bar > /s/claude-foo.json' \
    'herdr agent prompt claude-foo "A"' \
    'CI_WAIT_HEAD=abc bash ~/.claude/skills/wt/ci_wait.sh 12 # claude-foo'; do
    new_case
    worker working
    ran 'herdr agent prompt claude-foo "A"'
    run "$(task "$command")" '{"id":"b2","type":"subagent","status":"running","description":"bash ~/.claude/skills/wt/worker_wait.sh claude-foo"}'
    stops_for claude-foo
  done
}

test_finished_waits_do_not_count() {
  local status
  for status in completed failed killed stopped 'done'; do
    new_case
    worker working
    ran 'herdr agent prompt claude-foo "A"'
    run "$(task 'bash ~/.claude/skills/wt/worker_wait.sh claude-foo' "$status")"
    stops_for claude-foo
  done
}

# Claude Code cuts a command at 1000 characters / 命令は 1000 字で切られる
test_clipped_command_counts_as_a_wait_when_it_may_be_one() {
  local command
  # In order: the target is cut (four forms), the target is a variable whose
  # name is out of sight, only the name is in sight.
  # 順に、宛先が切れ目にかかる(4 つの形)、宛先が変数で名前が見えない、名前だけが見える
  for command in 'sleep 1; bash ~/.claude/skills/wt/worker_wait.sh… [+200 chars]' \
    'sleep 1; bash ~/.claude/skills/wt/worker_wait.sh … [+200 chars]' \
    'sleep 1; bash ~/.claude/skills/wt/worker_wait.sh claude-… [+200 chars]' \
    'sleep 1; bash "$HOME/.claude/skills/wt/worker_wait.sh" "claude-fo… [+200 chars]' \
    '. /s/env; bash ~/.claude/skills/wt/worker_wait.sh "$n" > /s/log; … [+200 chars]' \
    'n=claude-foo; end=$((SECONDS+3600)); while … [+200 chars]'; do
    new_case
    worker working
    ran 'herdr agent prompt claude-foo "A"'
    run "$(task "$command")"
    passes_because 'claude-foo の待ち受けは在る'
  done
}

test_clipped_command_that_waits_for_another_worker_is_not_a_wait() {
  local command
  for command in 'while sleep 1; do date; done … [+200 chars]' \
    'bash ~/.claude/skills/wt/worker_wait.sh claude-bar > /s/log; echo … [+200 chars]' \
    'bash ~/.claude/skills/wt/worker_wait.sh claude-bar … [+200 chars]' \
    'bash ~/.claude/skills/wt/worker_wait.sh "claude-foo-2"; echo claude-foo… [+200 chars]' \
    '# after claude-foo
bash ~/.claude/skills/wt/worker_wait.sh claude-bar; gh pr … [+200 chars]' \
    'herdr agent wait claude-bar > /s/log; … [+200 chars]'; do
    new_case
    worker working
    ran 'herdr agent prompt claude-foo "A"'
    run "$(task "$command")"
    stops_for claude-foo
  done
}

# ---------------------------------------------------------------------------
# Nothing to watch / 待つ相手が居ない
# ---------------------------------------------------------------------------
test_passes_when_the_worker_is_not_working() {
  local status
  for status in idle 'done' blocked unknown; do
    new_case
    worker "$status"
    ran 'herdr agent prompt claude-foo "A"'
    run
    passes_because 'working の worker が居ない'
  done
}

test_passes_for_workers_of_others() {
  new_case
  worker working
  ran 'herdr agent list; herdr agent get claude-foo; herdr agent read claude-foo'
  ran 'herdr agent prompt claude-bar "claude-foo が同じファイルを直している"'
  ran $'cat <<EOF\nherdr agent prompt <agent-name> "claude-foo"\nEOF'
  user_said 'herdr agent prompt claude-foo "A"'
  tool_said 'herdr agent prompt claude-foo "A"'
  run
  passes_because '止める worker が居ない(読めた Bash の命令 2 件)'
}

test_names_are_not_matched_by_prefix() {
  local pair sent working
  for pair in 'claude-foo-2 claude-foo' 'claude-foo claude-foo-2' 'claude-foo.2 claude-foo' 'my.claude-foo claude-foo' \
    'claudexfoo claude.foo'; do
    read -r sent working <<<"$pair"
    new_case
    agents "$working" w2:p2 working s-w
    ran "herdr agent prompt $sent 'A'"
    ran "n=$sent; herdr agent prompt \$n 'A'"
    run
    passes_because '止める worker が居ない(読めた Bash の命令 2 件)'
  done
}

test_this_session_itself_is_not_a_worker() {
  new_case
  agents claude-foo w1:p1 working other
  ran 'herdr agent prompt claude-foo "A"'
  run
  passes_because 'working の worker が居ない'
  agents claude-foo w9:p9 working "$session"
  run
  passes_because 'working の worker が居ない'
}

# ---------------------------------------------------------------------------
# Not twice, and not while closing / 続けて止めない、締めの間は止めない
# ---------------------------------------------------------------------------
test_does_not_stop_twice_in_a_row() {
  new_case
  worker working
  ran 'herdr agent prompt claude-foo "A"'
  run
  stops_for claude-foo
  ACTIVE=true run
  passes_because 'stop_hook_active'
}

test_passes_after_wtclose_until_the_next_instruction() {
  local how
  for how in skill skill_args slash slash_array; do
    new_case
    worker working
    ran 'herdr agent prompt claude-foo "A"'
    case "$how" in
      skill) tool_use Skill '{"skill":"wtclose"}' ;;
      skill_args) tool_use Skill '{"skill":"wtclose","args":"セッションの締め"}' ;;
      slash) user_said $'<command-message>wtclose</command-message>\n<command-name>/wtclose</command-name>' ;;
      slash_array)
        jq -cn '{type: "user", message: {role: "user", content: [{type: "text", text: "<command-name>/wtclose</command-name>"}]}}' >>"$transcript"
        ;;
    esac
    run
    passes_because 'claude-foo は締めの検問が受け持つ'
    ran 'herdr agent prompt claude-foo "B"'
    run
    stops_for claude-foo
  done
}

test_talk_about_wtclose_is_not_closing() {
  new_case
  worker working
  ran 'herdr agent prompt claude-foo "A"'
  user_said '次は <command-name>/wtclose</command-name> の話をしよう'
  tool_said '"skill":"wtclose" <command-name>/wtclose</command-name>'
  tool_said '<command-name>/wtclose</command-name>'
  tool_use Skill '{"skill":"wtload"}'
  ran 'echo "\"skill\":\"wtclose\"" # <command-name>/wtclose</command-name>'
  run
  stops_for claude-foo
}

# ---------------------------------------------------------------------------
# What cannot be found out passes / 確かめられないときは通す
# ---------------------------------------------------------------------------
test_passes_without_herdr() {
  new_case
  worker working
  ran 'herdr agent prompt claude-foo "A"'
  HERDR_ENV='' run
  passes_because 'herdr の外'
  PATH="$(bin_without herdr)" run
  passes_because 'herdr が無い'
  FAKE_HERDR=fail run
  passes_because 'herdr agent list を読めない'
  FAKE_HERDR=garbage run
  passes_because 'herdr agent list を読めない'
  local from=$SECONDS
  FAKE_HERDR=hang run
  passes_because 'herdr agent list を読めない'
  [ $((SECONDS - from)) -le 5 ] || flunk 'a herdr that hangs held the turn'
}

test_passes_without_jq() {
  new_case
  worker working
  ran 'herdr agent prompt claude-foo "A"'
  local input
  input="$(hook_input)"
  PATH="$(bin_without jq)" run_raw "$input"
  passes_because 'jq が無い'
}

test_passes_without_a_readable_transcript() {
  new_case
  worker working
  local kept="$transcript"
  ran 'herdr agent prompt claude-foo "A"'
  transcript="$case_dir/none.jsonl" run
  passes_because '記録ファイルを読めない'
  transcript='' run
  passes_because '記録ファイルを読めない'
  transcript="$case_dir" run
  passes_because '記録ファイルを読めない'
  if [ "$(id -u)" -ne 0 ]; then
    chmod 000 "$kept"
    run
    passes_because '記録ファイルを読めない'
  fi
}

test_passes_when_the_transcript_has_another_format() {
  new_case
  worker working
  printf '%s\n' '{"kind":"tool","tool":"Bash","command":"herdr agent prompt claude-foo A"}' \
    'herdr agent prompt claude-foo' '[1,2]' '{"type":"assistant","message":{"content":[7,{"type":"tool_use","name":"Bash"}]}}' \
    '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":"herdr agent prompt claude-foo"}]}}' >"$transcript"
  run
  # The count 0 is the sign of a changed format / 0 件が、形が変わったことの手がかり
  passes_because '読めた Bash の命令 0 件'
}

test_passes_without_background_tasks() {
  new_case
  worker working
  ran 'herdr agent prompt claude-foo "A"'
  run_raw "$(hook_input | jq -c 'del(.background_tasks)')"
  passes_because 'background_tasks が無い'
  run_raw "$(hook_input | jq -c '.background_tasks = null')"
  passes_because 'background_tasks が無い'
  local input
  for input in '' 'not json' '[]' '"x"'; do
    run_raw "$input"
    [ "$rc" -eq 0 ] || flunk "want a pass for the input '$input'"
  done
}

# Nothing in the hook catches a missing cat, so it fails in the middle
# cat が無いことは、hook のどこでも受けていない。そのため途中で失敗する
test_unexpected_failure_passes() {
  new_case
  worker working
  ran 'herdr agent prompt claude-foo "A"'
  local input
  input="$(hook_input)"
  rc=0
  PATH="$(bin_without cat)" bash "$gate" <<<"$input" >/dev/null 2>"$case_dir/err" || rc=$?
  err="$(<"$case_dir/err")"
  [[ "$err" == *'cat: '* ]] || flunk 'the hook did not fail'
  [ "$rc" -eq 0 ] || flunk "want a pass, got exit $rc"
}

test_home_is_expanded_in_the_transcript_path() {
  new_case
  worker working
  ran 'herdr agent prompt claude-foo "A"'
  mv "$transcript" "$HOME/t.jsonl"
  transcript='~/t.jsonl' run
  stops_for claude-foo
}

test_can_be_turned_off() {
  new_case
  worker working
  ran 'herdr agent prompt claude-foo "A"'
  WORKER_WAIT_GATE=off run
  passes_because 'WORKER_WAIT_GATE=off'
}

test_silent_without_explain() {
  new_case
  worker idle
  ran 'herdr agent prompt claude-foo "A"'
  rc=0
  out="$(hook_input | bash "$gate" 2>&1)" || rc=$?
  [ "$rc" -eq 0 ] && [ -z "$out" ] || flunk 'a pass must be silent'
}

# The longest inner limits are 2 + 3 + 3 seconds / 内側の時間切れは、合わせて 2 + 3 + 3 秒
test_registered_as_a_stop_hook() {
  new_case
  jq -e '[.hooks.Stop[].hooks[] | select(.command == "bash $HOME/.claude/scripts/worker_wait_gate.sh" and .timeout >= 9)] | length == 1' \
    "$settings" >/dev/null || flunk 'settings.json does not run the hook'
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
