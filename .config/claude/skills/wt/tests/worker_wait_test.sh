#!/usr/bin/env bash
# Tests for worker_wait.sh / worker の手紙の待ち受け worker_wait.sh のテスト
#
# Every case plays a timetable: at which second the worker is in which state,
# and at which second a letter arrives. Fake herdr, claude_mail.sh, sleep and
# date read one fake clock, and waiting only moves that clock, so six hours of
# waiting take no time. The real herdr and the real mailbox are never called.
# The git repository is a fixture in a temporary directory.
# 各ケースは時間割を再生する。何秒目に worker がどの状態で、何秒目に手紙が届くかを
# 書く。偽の herdr・claude_mail.sh・sleep・date は 1 つの偽の時計を読み、待ちは時計を
# 進めるだけなので、6 時間の待ちも一瞬で終わる。実物の herdr と郵便受けは呼ばない。
# git のリポジトリは、一時ディレクトリの fixture である。
#
# Usage / 使い方: bash .config/claude/skills/wt/tests/worker_wait_test.sh [name-filter]
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
wait_sh="$script_dir/../worker_wait.sh"
filter="${1:-}"

root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
export HOME="$root/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
mkdir -p "$HOME" "$root/bin" "$root/outside"
git init -q -b main "$root/repo"
git -C "$root/repo" commit -q --allow-empty -m init
git -C "$root/repo" worktree add -q -b feat/x "$root/tree"
# Another project, whose mailbox must never be read / 別のプロジェクト。郵便受けを読んではいけない
git init -q -b main "$root/other"
git -C "$root/other" commit -q --allow-empty -m init

# ---------------------------------------------------------------------------
# Fakes / 偽のコマンド
# $FAKE_DIR/clock    the time in seconds / 時刻(秒)
# $FAKE_DIR/states   "<second> <state>" lines in order. Besides the states of
#                    herdr, "gone" answers agent_not_found, "ended" the same
#                    but agent_not_running to a wait, and "down" answers
#                    server_not_running.
#                    「<秒> <状態>」の行を順に書く。herdr の状態のほかに、gone は
#                    agent_not_found、ended は同じで wait にだけ agent_not_running、
#                    down は server_not_running を返す
# $FAKE_DIR/letters  "<second> <line of claude_mail.sh list>" lines
# $FAKE_DIR/calls    every call of herdr and claude_mail.sh / 呼び出しの控え
# FAKE_READ_COST     seconds one answer of herdr or of the mailbox takes
#                    herdr か郵便受けが 1 回答えるのにかかる秒数
# FAKE_CWD, FAKE_FOREGROUND  the two directories of the worker (the second
#                    defaults to the first) / worker の 2 つのディレクトリ
# FAKE_WAIT_FAIL     the error code `agent wait` gives, every time or only in the
#                    calls numbered in FAKE_WAIT_FAIL_AT (" 1 3 ")
#                    agent wait が返す誤り。毎回か、FAKE_WAIT_FAIL_AT の番号の回だけ
# ---------------------------------------------------------------------------
cat >"$root/bin/herdr" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "herdr $*" >>"$FAKE_DIR/calls"
clock="$(cat "$FAKE_DIR/clock")"
state_at() { awk -v t="$1" '$1 <= t { s = $2 } END { print s }' "$FAKE_DIR/states"; }
fail() { printf '{"error":{"code":"%s","message":"fake"},"id":"fake"}\n' "$1" >&2; exit 1; }
answer() {
  printf '{"result":{"agent":{"name":"claude-foo","agent_status":"%s","cwd":"%s","foreground_cwd":"%s"}}}\n' \
    "$1" "$FAKE_CWD" "${FAKE_FOREGROUND-$FAKE_CWD}"
}
[ "$1" = agent ] || exit 99
verb="$2"
shift 3
state="$(state_at "$clock")"
case "$verb" in
  get)
    echo $((clock + ${FAKE_READ_COST:-0})) >"$FAKE_DIR/clock"
    case "$state" in gone | ended) fail agent_not_found ;; down) fail server_not_running ;; esac
    answer "$state"
    ;;
  wait)
    if [ -n "${FAKE_WAIT_FAIL:-}" ]; then
      nth="$(grep -c '^herdr agent wait' "$FAKE_DIR/calls")"
      [[ "${FAKE_WAIT_FAIL_AT:- $nth }" != *" $nth "* ]] || fail "$FAKE_WAIT_FAIL"
    fi
    until=' '
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --until) until+="$2 " ;;
        --timeout) limit=$(($2 / 1000)) ;;
        *) echo "fake herdr: unexpected argument: $1" >&2; exit 99 ;;
      esac
      shift 2
    done
    [ "$until" != ' ' ] || until=' idle done blocked '
    # Every second in which the state can change, within the limit
    # 状態が変わりうる秒を、時間切れまで順に見る
    for t in "$clock" $(awk -v a="$clock" -v b="$((clock + limit))" '$1 > a && $1 <= b { print $1 }' "$FAKE_DIR/states"); do
      state="$(state_at "$t")"
      echo "$t" >"$FAKE_DIR/clock"
      case "$state" in
        gone) fail agent_not_found ;;
        ended) fail agent_not_running ;;
        down) fail server_not_running ;;
      esac
      if [[ "$until" == *" $state "* ]]; then
        echo $((t + ${FAKE_READ_COST:-0})) >"$FAKE_DIR/clock"
        answer "$state"
        exit 0
      fi
    done
    echo $((clock + limit)) >"$FAKE_DIR/clock"
    fail timeout
    ;;
  *) exit 99 ;;
esac
EOF
cat >"$root/bin/sleep" <<'EOF'
#!/usr/bin/env bash
echo $(($(cat "$FAKE_DIR/clock") + $1)) >"$FAKE_DIR/clock"
EOF
cat >"$root/bin/date" <<'EOF'
#!/usr/bin/env bash
[ "$*" = "+%s" ] || { echo "fake date: unexpected arguments: $*" >&2; exit 99; }
cat "$FAKE_DIR/clock"
EOF
chmod +x "$root/bin/"*
cat >"$root/fake_mail.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "mail $PWD $*" >>"$FAKE_DIR/calls"
[ "$*" = 'list --no-sync --kind consult,report' ] || { echo "fake mail: unexpected arguments: $*" >&2; exit 64; }
if [ -n "${FAKE_MAIL_ERR:-}" ]; then echo "$FAKE_MAIL_ERR" >&2; exit 0; fi
clock="$(cat "$FAKE_DIR/clock")"
awk -v t="$clock" '$1 <= t { sub(/^[0-9]+ /, ""); print }' "$FAKE_DIR/letters"
echo $((clock + ${FAKE_READ_COST:-0})) >"$FAKE_DIR/clock"
EOF
export WORKER_WAIT_MAIL="$root/fake_mail.sh" FAKE_CWD="$root/tree"
export PATH="$root/bin:$PATH"

# ---------------------------------------------------------------------------
# Runner and assertions / 実行と検証
# ---------------------------------------------------------------------------
new_case() {
  FAKE_DIR="$(mktemp -d "$root/case.XXXXXX")"
  export FAKE_DIR
  echo 0 >"$FAKE_DIR/clock"
  : >"$FAKE_DIR/states"
  : >"$FAKE_DIR/letters"
  : >"$FAKE_DIR/calls"
}
# states <second> <state>... / letter <second> <sender> [subject]
states() { printf '%s %s\n' "$@" >>"$FAKE_DIR/states"; }
letter() {
  printf '%s 【報告】 20261217-000000-%s-ab12 宛先=commander-repo 差出人=%s 時刻=2026-12-17T14:46:00+0900 用件=%s | 扱い終えたら: bash ~/.claude/scripts/claude_mail.sh ack commander-repo 20261217-000000-%s-ab12\n' \
    "$1" "$2" "$2" "${3:-feat/x: 済}" "$2" >>"$FAKE_DIR/letters"
}

out='' err='' rc=0 last='' waited=''
# A wait that never ends would spin forever on the fake clock, so each run is
# bounded by the real timeout and then fails with exit 124.
# 偽の時計の上で終わらない待ちは無限に回るので、実物の timeout で区切る。
run() {
  rc=0
  (cd "${RUN_IN:-$root/repo}" && timeout 60 bash "$wait_sh" "$@") >"$FAKE_DIR/out" 2>"$FAKE_DIR/err" || rc=$?
  out="$(cat "$FAKE_DIR/out")"
  err="$(cat "$FAKE_DIR/err")"
  last="${out##*$'\n'}"
  waited="${last##*waited=}"
}

current='' failures=0 passed=0
flunk() {
  printf 'FAIL %s: %s\n  exit=%s\n  stdout: %s\n  stderr: %s\n' "$current" "$1" "$rc" "$out" "$err"
  exit 1
}
# ends <result> <exit code>: the last line and the exit code agree
ends() {
  [ "$rc" -eq "$2" ] || flunk "exit code: want $2, got $rc"
  [[ "$last" =~ ^result=$1\ agent=[^\ ]+\ status=[a-z]+\ letters=[0-9]+\ waited=[0-9]+$ ]] || flunk "last line: want result=$1, got '$last'"
}
after() { [ "$waited" -eq "$1" ] || flunk "waited: want $1, got $waited"; }
out_has() { grep -qF -- "$1" <<<"$out" || flunk "stdout lacks: $1"; }
out_lacks() { ! grep -qF -- "$1" <<<"$out" || flunk "stdout unexpectedly has: $1"; }
count_calls() { grep -c -- "$1" "$FAKE_DIR/calls" || true; }

# ---------------------------------------------------------------------------
# A letter / 手紙が届く
# ---------------------------------------------------------------------------
test_letter_advice_covers_a_worker_that_goes_on() {
  new_case
  states 0 working
  letter 0 claude-foo
  run claude-foo
  ends mail 0
  out_has 'worker がまだ働いているか、後で動き出すなら、ack の後に同じ待ち受けを流し直す'
}

test_letter_already_there_ends_at_once() {
  new_case
  states 0 working
  letter 0 claude-foo 'feat/x: A か B か'
  run claude-foo
  ends mail 0
  after 0
  out_has '用件=feat/x: A か B か'
  out_has 'claude_mail.sh ack commander-repo 20261217-000000-claude-foo-ab12'
}

# The failure of #958: the worker rests for CI, resumes and then reports
# #958 で起きた形。worker は CI の待ちで休み、再開してから報告する
test_letter_after_a_rest_for_ci() {
  new_case
  states 0 working 600 'done' 1380 working 1500 'done'
  letter 1490 claude-foo
  run claude-foo
  ends mail 0
  after 1500
}

test_letter_while_the_worker_keeps_working_is_seen_within_the_interval() {
  new_case
  states 0 working
  letter 1000 claude-foo
  run claude-foo
  ends mail 0
  after 1200
  [[ "$last" == *' status=working '* ]] || flunk 'status is not working'
}

# The commander may start the wait before the worker picks the answer up
# 司令塔は、worker が回答を読み始める前に待ち受けを流すことがある
test_worker_still_idle_at_the_start() {
  new_case
  states 0 idle 5 working 100 idle
  letter 99 claude-foo
  run claude-foo
  ends mail 0
  after 100
}

# The letter and the rest both come in the second between the two reads. With
# the mailbox read first, the script would sleep on the rest for an interval.
# 手紙と休みが、2 つの読み取りの間に来る。郵便受けを先に読む順だと、休みの待ちに
# 入って 1 回の眠りの分だけ遅れる。
test_letter_between_the_two_reads_is_not_missed() {
  new_case
  states 0 working 1 'done'
  letter 1 claude-foo
  FAKE_READ_COST=1 run claude-foo
  ends mail 0
  [ "$waited" -le 5 ] || flunk "the letter was seen after $waited seconds"
}

test_letter_of_a_worker_that_is_gone() {
  new_case
  states 0 working 100 gone
  letter 90 claude-foo
  run claude-foo
  ends mail 0
}

test_letters_of_others_are_not_taken() {
  new_case
  states 0 'done'
  letter 0 claude-foo-2
  letter 0 my.claude-foo
  letter 0 claude-bar 'feat/y: 差出人=claude-foo 時刻=2026-12-17 を見て'
  run claude-foo
  ends no_mail 6
  out_lacks 'claude-bar'
}

test_sender_that_differs_from_the_agent() {
  new_case
  states 0 working
  letter 10 feat-x
  run w4D:p2 feat-x
  ends mail 0
  [ "$(count_calls '^herdr agent get w4D:p2')" -ge 1 ] || flunk 'herdr was not asked for the pane'
}

# ---------------------------------------------------------------------------
# No letter / 手紙が届かない
# ---------------------------------------------------------------------------
test_blocked() {
  new_case
  states 0 working 100 blocked
  run claude-foo
  ends blocked 1
  after 100
  new_case
  states 0 'done' 100 blocked
  run claude-foo
  ends blocked 1
  after 100
}

test_gone() {
  new_case
  states 0 working 100 gone
  WORKER_WAIT_RETRY_INTERVAL=1 run claude-foo
  ends gone 3
  new_case
  states 0 gone
  run claude-foo
  ends gone 3
  after 0
}

# Nobody ever saw where the worker ran, so no mailbox is known to be its own. The
# mailbox of the caller's project may hold a letter of the same sender.
# worker の居場所が 1 度も分からなければ、どの郵便受けがその worker のものかも分からない。
# 呼ぶ側のプロジェクトの郵便受けには、同じ差出人の手紙が在りうる。
test_gone_before_its_directory_was_seen_reads_no_mailbox() {
  local dir
  for dir in "$root/outside" "$root/other" "$root/repo"; do
    new_case
    states 0 gone
    letter 0 claude-foo
    RUN_IN="$dir" run claude-foo
    ends gone 3
    [ "$(count_calls '^mail ')" -eq 0 ] || flunk "a mailbox was read from $dir"
    out_has '郵便受けは読んでいない'
  done
  new_case
  states 0 down 40 gone
  letter 0 claude-foo
  RUN_IN="$root/other" run claude-foo
  ends gone 3
  [ "$(count_calls '^mail ')" -eq 0 ] || flunk 'a mailbox was read after herdr came back'
}

test_gone_after_its_directory_was_seen_reads_its_mailbox() {
  local dir
  for dir in "$root/outside" "$root/other"; do
    new_case
    states 0 working 100 gone
    RUN_IN="$dir" run claude-foo
    ends gone 3
    [ "$(count_calls "^mail $root/repo list")" -ge 2 ] || flunk "the mailbox was not read after the worker was gone, from $dir"
    [ "$(count_calls '^mail ')" -eq "$(count_calls "^mail $root/repo list")" ] || flunk "another mailbox was read from $dir"
    out_lacks '郵便受けは読んでいない'
  done
}

test_rest_without_a_letter() {
  new_case
  states 0 working 50 'done'
  run claude-foo
  ends no_mail 6
  after 1550
  out_has 'herdr agent read claude-foo --source recent --lines 50'
}

# CI of this repository took 7 to 13 minutes / このリポジトリの CI は 7〜13 分だった
test_grace_is_longer_than_ci_and_restarts_when_the_worker_moves() {
  new_case
  states 0 'done' 1400 working 1401 'done'
  run claude-foo
  ends no_mail 6
  after 2901
}

# It worked for one second and rests again before the state is read
# 1 秒だけ働き、状態を読む前にまた休む
test_grace_restarts_after_a_move_too_short_to_be_read() {
  new_case
  states 0 'done' 1400 working 1401 'done'
  FAKE_READ_COST=1 run claude-foo
  ends no_mail 6
  [ "$waited" -ge 2900 ] || flunk "the grace did not restart: waited $waited"
}

test_whole_wait_times_out() {
  new_case
  states 0 working
  run claude-foo
  ends timeout 4
  after 21600
  # W-096: no short polling / 短い間隔のポーリングをしない
  [ "$(count_calls '^herdr agent wait')" -le 72 ] || flunk 'too many waits'
}

test_whole_wait_times_out_while_the_worker_rests() {
  new_case
  states 0 idle
  WORKER_WAIT_TIMEOUT=400 run claude-foo
  ends timeout 4
  after 400
}

# ---------------------------------------------------------------------------
# Failures around it / まわりの失敗
# ---------------------------------------------------------------------------
test_herdr_keeps_failing() {
  new_case
  states 0 down
  run claude-foo
  ends herdr_error 5
  after 150
  out_has 'server_not_running'
  # Starting again right away would fail the same way / すぐに流し直しても、同じ誤りになる
  out_has 'herdr agent get claude-foo'
  out_has 'worker がまだ居て待つ必要が在ることを確かめてから'
}

# The pause after an error stops at the end of the whole wait
# 誤りの後の間は、待ち受け全体の期限で切れる
test_pause_after_an_error_ends_with_the_whole_wait() {
  new_case
  states 0 down
  WORKER_WAIT_TIMEOUT=5 run claude-foo
  ends timeout 4
  after 5
  new_case
  states 0 working 20 down
  WORKER_WAIT_TIMEOUT=45 run claude-foo
  ends timeout 4
  after 45
}

# The worker ends while the script sleeps: no error of herdr, so the next round
# reads the state and the last letter at once.
# 眠っている間に worker が居なくなるのは herdr の誤りではない。すぐ次の周回で、状態と
# 最後の手紙を読む。
test_worker_that_ends_during_a_sleep_is_not_an_error() {
  local state
  for state in gone ended; do
    new_case
    states 0 working 100 "$state"
    letter 90 claude-foo
    WORKER_WAIT_RETRIES=0 run claude-foo
    ends mail 0
    after 100
    new_case
    states 0 'done' 100 "$state"
    WORKER_WAIT_RETRIES=0 run claude-foo
    ends gone 3
    after 100
  done
}

# `agent get` answers but `agent wait` keeps saying the worker is gone: without a
# pause this would spin, so from the second time on it counts as an error.
# agent get は通るのに agent wait だけが「居ない」と返し続ける場合。間を空けないと
# 空回りするので、2 回目からは誤りとして数える。
test_wait_that_keeps_losing_the_worker_is_an_error() {
  local code
  for code in agent_not_found agent_not_running; do
    new_case
    states 0 working
    FAKE_WAIT_FAIL="$code" run claude-foo
    ends herdr_error 5
    after 150
    out_has "$code"
    [ "$(count_calls '^herdr agent wait')" -eq 7 ] || flunk "waits: $(count_calls '^herdr agent wait')"
  done
}

# A wait that worked in between, by time or by a move, starts the count again
# 間に通った待ちが在れば(時間切れでも、状態の変化でも)、数え直す
test_losing_the_worker_now_and_then_is_not_an_error() {
  new_case
  states 0 working
  letter 500 claude-foo
  FAKE_WAIT_FAIL=agent_not_running FAKE_WAIT_FAIL_AT=' 1 3 ' WORKER_WAIT_RETRIES=0 run claude-foo
  ends mail 0
  new_case
  states 0 working 50 'done'
  letter 200 claude-foo
  FAKE_WAIT_FAIL=agent_not_running FAKE_WAIT_FAIL_AT=' 1 3 ' WORKER_WAIT_RETRIES=0 run claude-foo
  ends mail 0
}

test_herdr_comes_back() {
  new_case
  states 0 working 100 down 170 working 400 'done'
  letter 399 claude-foo
  run claude-foo
  ends mail 0
}

test_mailbox_cannot_be_read() {
  new_case
  states 0 'done'
  letter 0 claude-foo
  FAKE_MAIL_ERR='claude_mail.sh: atuin が無い' run claude-foo
  ends no_mail 6
  out_has '郵便受けを読めなかった: claude_mail.sh: atuin が無い'
}

# list prints nothing in a linked worktree / list は linked worktree の中では何も出さない
test_mailbox_is_read_in_the_main_checkout() {
  local dir
  for dir in "$root/tree" "$root/outside" "$root/repo" "$root/other"; do
    new_case
    states 0 working
    letter 0 claude-foo
    RUN_IN="$dir" run claude-foo
    ends mail 0
    [ "$(count_calls "^mail $root/repo list")" -eq 1 ] || flunk "the mailbox was not read in the main checkout from $dir"
  done
}

# Where the pane was opened comes before where the worker runs now, which may be
# another repository for a moment. A pane opened outside git falls back to the
# latter.
# pane を開いた場所を、worker がいま居る場所より先に見る。後者は、一時的に別の
# リポジトリのことがある。pane を開いた場所が git の外なら、後者を見る。
test_directory_of_the_pane_comes_first() {
  local foreground cwd
  while read -r foreground cwd; do
    [ "$foreground" != - ] || foreground=''
    new_case
    states 0 working
    letter 0 claude-foo
    FAKE_FOREGROUND="$foreground" FAKE_CWD="$cwd" RUN_IN="$root/outside" run claude-foo
    ends mail 0
    [ "$(count_calls "^mail $root/repo list")" -eq 1 ] || flunk "wrong mailbox for foreground '$foreground', cwd '$cwd'"
  done <<EOF
$root/other $root/tree
$root/tree $root/outside
$root/outside $root/tree
$root/tree $root/none
- $root/tree
EOF
}

test_cannot_run() {
  new_case
  states 0 working
  local -a args
  local line
  for line in '' 'claude-foo a b' '--bad' 'w4D:p2' 'claude-foo a/b'; do
    read -r -a args <<<"$line"
    run "${args[@]}"
    [ "$rc" -eq 2 ] || flunk "exit code for '$line': want 2, got $rc"
    [ -z "$out" ] || flunk "a result line for '$line'"
    [ -n "$err" ] || flunk "no reason for '$line'"
  done
  WORKER_WAIT_MAIL_INTERVAL=0 run claude-foo
  [ "$rc" -eq 2 ] || flunk 'a zero interval was accepted'
  WORKER_WAIT_MAIL="$root/none.sh" run claude-foo
  [ "$rc" -eq 2 ] || flunk 'a missing claude_mail.sh was accepted'
}

# The worker runs outside git: no mailbox is its own, whatever the caller's
# directory is / worker の居場所が git の外。呼ぶ側がどこに居ても、読む郵便受けは無い
test_worker_outside_git_cannot_be_waited_for() {
  local dir cwd
  for cwd in "$root/outside" "$root/none" ''; do
    for dir in "$root/outside" "$root/other" "$root/repo"; do
      new_case
      states 0 working
      letter 0 claude-foo
      FAKE_CWD="$cwd" RUN_IN="$dir" run claude-foo
      [ "$rc" -eq 2 ] || flunk "want exit 2 for the worker in '$cwd', called from $dir"
      [ -z "$out" ] || flunk "a result line for the worker in '$cwd'"
      grep -qF "claude-foo" <<<"$err" || flunk "no reason for the worker in '$cwd'"
      [ "$(count_calls '^mail ')" -eq 0 ] || flunk "a mailbox was read for the worker in '$cwd'"
    done
  done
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
