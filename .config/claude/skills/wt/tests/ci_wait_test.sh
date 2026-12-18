#!/usr/bin/env bash
# Tests for ci_wait.sh / CI の待ち受け ci_wait.sh のテスト
#
# Every case puts fake gh, sleep and date first on PATH. The fake gh answers
# from scenario files, so the real GitHub is never called. The fake sleep only
# moves a fake clock that the fake date reads, so an hour of waiting takes no
# time.
# 各ケースは偽の gh・sleep・date を PATH の先頭に置く。偽の gh は場面のファイル
# から答えるので、実物の GitHub は呼ばない。偽の sleep は偽の date が読む時計を
# 進めるだけなので、1 時間の待ちも一瞬で終わる。
#
# Usage / 使い方: bash .config/claude/skills/wt/tests/ci_wait_test.sh
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
wait_sh="$script_dir/../ci_wait.sh"

root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT

# ---------------------------------------------------------------------------
# Fakes / 偽のコマンド
# gh    answers `gh api [--paginate] <path>`. The kind of call comes from the
#       path: pull, check-runs, status or runs. The n-th call of a kind answers
#       $FAKE_SCENARIO/<kind>.<n> when that file exists, else
#       $FAKE_SCENARIO/<kind>. A file whose first line is "!err <message>"
#       writes a JSON body to stdout and the message to stderr and exits 1,
#       as the real gh does on an HTTP error. A file whose first line is
#       "!hang" never answers (the real sleep for 30 seconds). Every call is
#       logged to $FAKE_DIR/calls.
#       `gh api [--paginate] <path>` に答える。呼び出しの種類はパスから決める。
#       種類ごとの n 回目は、$FAKE_SCENARIO/<kind>.<n> があればそれを、無ければ
#       $FAKE_SCENARIO/<kind> を返す。1 行目が "!err <message>" のファイルは、
#       実物の gh の HTTP の誤りと同じく、JSON の本文を stdout に、message を
#       stderr に書いて終了コード 1 で終わる。1 行目が "!hang" のファイルは
#       応答しない(実物の sleep で 30 秒眠る)。
# sleep adds its argument to the clock in $FAKE_DIR/clock / 時計に足すだけ
# date  prints the clock for `date +%s` / `date +%s` に時計を返す
# ---------------------------------------------------------------------------
mkdir -p "$root/bin"
cat >"$root/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[ "${1:-}" = api ] || { echo "fake gh: unexpected command: $*" >&2; exit 99; }
path="${*: -1}"
case "$path" in
  */pulls/*) kind=pull ;;
  */check-runs*) kind=check-runs ;;
  */status*) kind=status ;;
  */actions/runs*) kind=runs ;;
  *) echo "fake gh: unexpected path: $path" >&2; exit 99 ;;
esac
echo "$*" >>"$FAKE_DIR/calls"
n=$(($(cat "$FAKE_DIR/count.$kind" 2>/dev/null || echo 0) + 1))
echo "$n" >"$FAKE_DIR/count.$kind"
file="$FAKE_SCENARIO/$kind.$n"
[ -e "$file" ] || file="$FAKE_SCENARIO/$kind"
[ -e "$file" ] || { echo "fake gh: no answer for $kind call $n" >&2; exit 99; }
first="$(head -n 1 "$file")"
if [[ "$first" == '!err '* ]]; then
  echo '{"message":"Server Error"}'
  echo "${first#!err }" >&2
  exit 1
fi
# exec, so that timeout stops the process that holds the pipes
# timeout がパイプを握っているプロセスそのものを止められるように exec する
[ "$first" != '!hang' ] || exec "$REAL_SLEEP" 30
cat "$file"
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

# The fake gh needs the real sleep to hang / 偽の gh が応答しないふりに実物の sleep を使う
REAL_SLEEP="$(command -v sleep)"
export REAL_SLEEP
export PATH="$root/bin:$PATH"

# The fake sleep takes no time, so a wait that never ends would spin forever.
# Every run is bounded by the real timeout and then fails with exit 124.
# 偽の sleep は時間を食わないので、終わらない待ちは無限に回る。各実行は実物の
# timeout で区切り、終了コード 124 で落とす。
limit=20
export FAKE_DIR="$root/state"
start_clock=1000000

# Two made-up commits / 架空のコミット 2 つ
sha_a="$(printf 'a%.0s' {1..40})"
sha_b="$(printf 'b%.0s' {1..40})"
sha_c="$(printf 'c%.0s' {1..40})"

# ---------------------------------------------------------------------------
# Answers / 応答の組み立て
# Each argument is one item, its fields separated by "|".
# 引数 1 つが 1 件で、欄は "|" で区切る。
# ---------------------------------------------------------------------------
pull() {
  jq -n --arg sha "$1" '{head: {sha: $sha}}'
}

# shellcheck disable=SC2016 # $ARGS is a jq variable / jq の変数
# check_runs "<name>|<status>|<conclusion>|<check suite id>" ...
check_runs() {
  jq -n '{total_count: ($ARGS.positional | length),
    check_runs: [$ARGS.positional[] | split("|")
      | {name: .[0], status: .[1],
         conclusion: (if .[2] == "" then null else .[2] end),
         check_suite: {id: (.[3] | tonumber)}}]}' --args "$@"
}

# The combined state is "pending" even with no status, as the real API answers
# 合成の state は、実物の API と同じく status が 0 件でも "pending" にする
# shellcheck disable=SC2016 # $ARGS is a jq variable / jq の変数
# statuses "<context>|<state>" ...
statuses() {
  jq -n '{state: "pending", total_count: ($ARGS.positional | length),
    statuses: [$ARGS.positional[] | split("|") | {context: .[0], state: .[1]}]}' --args "$@"
}

# shellcheck disable=SC2016 # $ARGS is a jq variable / jq の変数
# workflow_runs "<name>|<status>|<conclusion>|<check suite id>" ...
workflow_runs() {
  jq -n '{total_count: ($ARGS.positional | length),
    workflow_runs: [$ARGS.positional[] | split("|")
      | {name: .[0], status: .[1],
         conclusion: (if .[2] == "" then null else .[2] end),
         check_suite_id: (.[3] | tonumber)}]}' --args "$@"
}

# put <kind>[.<n>]: stores stdin as an answer / 標準入力を応答として置く
put() {
  cat >"$FAKE_SCENARIO/$1"
}

case_no=0
# new_case: a fresh scenario where the PR is at sha_a and nothing is registered
# new_case: PR が sha_a にあり、何も登録されていない新しい場面
new_case() {
  case_no=$((case_no + 1))
  export FAKE_SCENARIO="$root/scenario.$case_no"
  mkdir -p "$FAKE_SCENARIO"
  rm -rf "$FAKE_DIR"
  mkdir -p "$FAKE_DIR"
  echo "$start_clock" >"$FAKE_DIR/clock"
  unset CI_WAIT_INTERVAL CI_WAIT_TIMEOUT CI_WAIT_REGISTER_TIMEOUT CI_WAIT_API_RETRIES CI_WAIT_HEAD \
    CI_WAIT_CALL_TIMEOUT
  pull "$sha_a" | put pull
  check_runs | put check-runs
  statuses | put status
  workflow_runs | put runs
}

elapsed() {
  echo $(($(cat "$FAKE_DIR/clock") - start_clock))
}

calls() {
  cat "$FAKE_DIR/count.$1" 2>/dev/null || echo 0
}

# ---------------------------------------------------------------------------
# Runner / 実行と照合
# ---------------------------------------------------------------------------
pass=0
failed=0

report() {
  local name="$1" ok="$2"
  shift 2
  if [ "$ok" = 1 ]; then
    pass=$((pass + 1))
    echo "ok   $name"
  else
    failed=$((failed + 1))
    echo "FAIL $name"
    printf '     %s\n' "$@"
  fi
}

# check <name> <command...>: one more assertion on the last run
# check <name> <command...>: 直前の実行への追加の照合
check() {
  local name="$1"
  shift
  if "$@"; then
    report "$name" 1
  else
    report "$name" 0 "assertion: $*" "stdout: $(tr '\n' '|' <"$root/stdout")" \
      "stderr: $(tr '\n' '|' <"$root/stderr")" "elapsed: $(elapsed)s"
  fi
}

# run_wait <name> <expected exit> <expected last stdout line> <arguments...>
run_wait() {
  local name="$1" want_code="$2" want_last="$3"
  shift 3
  local code=0 last
  timeout "$limit" "$BASH" "$wait_sh" "$@" >"$root/stdout" 2>"$root/stderr" || code=$?
  last="$(tail -n 1 "$root/stdout")"
  local ok=0
  [ "$code" = "$want_code" ] && [ "$last" = "$want_last" ] && ok=1
  report "$name" "$ok" \
    "exit:      got $code, want $want_code" \
    "last line: got '$last'" \
    "           want '$want_last'" \
    "stdout: $(tr '\n' '|' <"$root/stdout")" \
    "stderr: $(tr '\n' '|' <"$root/stderr")"
}

# The end of stdout is: <lines before>, meaning:, checks:, result= (#963).
# line_before_meaning is the line just before the meaning line, which is where
# failed:, pending: and head moved: lines are.
# stdout の終わりは <前の行>・meaning:・checks:・result= の順(#963)。
# line_before_meaning は meaning の行の直前の行で、failed:・pending:・
# head moved: の行はここに在る。
line_before_meaning() {
  grep -B1 '^meaning: ' "$root/stdout" | head -n 1
}

# meaning_line and checks_line are the 3rd and the 2nd line from the end
# meaning_line と checks_line は、終わりから 3 行目と 2 行目
meaning_line() {
  tail -n 3 "$root/stdout" | head -n 1
}

checks_line() {
  tail -n 2 "$root/stdout" | head -n 1
}

# The meaning of each result, as the contract fixes it (#963)
# 結果ごとの意味。契約が決めた文(#963)
meaning_pass="meaning: 基準のコミットの check が全部完了し、失敗は無い"
meaning_fail="meaning: 基準のコミットの check に失敗が在る。failed: の行を読む"
meaning_head_changed="meaning: CI の失敗ではない。PR の最新のコミットが基準のコミットから動いた。新しいコミットを待つなら呼び直す"
meaning_timeout="meaning: 成否は決まっていない。上限までに check が終わらなかった"
meaning_no_checks="meaning: 成否は決まっていない。check が 1 つも登録されなかった"
meaning_api_error="meaning: 成否は決まっていない。GitHub の API を読めなかった"

lines() {
  wc -l <"$root/stdout" | tr -d ' '
}

# absent <pattern> <file>: the file has no line matching the pattern
absent() {
  ! grep -q "$1" "$2"
}

# ---------------------------------------------------------------------------
# Cases / 場面
# ---------------------------------------------------------------------------

# 1. Everything passes at once. skipped counts as passing; a workflow run
#    adds no check of its own when its check runs are there.
#    全部が通る。skipped は通りと数え、check run がそろったワークフローの run は
#    check を足さない。
new_case
check_runs "Detect Changes|completed|success|1" "Nix Check & Format|completed|success|1" \
  "update_release_draft|completed|skipped|2" | put check-runs
statuses "ci/external|success" | put status
workflow_runs "Nix CI|completed|success|1" "Release Drafter|completed|success|2" | put runs
run_wait "all checks pass" 0 "result=pass passed=4 failed=0 pending=0 head=aaaaaaa" 7
check "all checks pass: the only stdout lines are meaning, checks and the result" [ "$(lines)" = 3 ]
check "all checks pass: says what pass means" [ "$(meaning_line)" = "$meaning_pass" ]
check "all checks pass: lists every check by name with its conclusion, skipped too" \
  [ "$(checks_line)" = "checks: Nix CI/Detect Changes=success, Nix CI/Nix Check & Format=success, Release Drafter/update_release_draft=skipped, ci/external=success" ]
check "all checks pass: no waiting" [ "$(elapsed)" = 0 ]
check "all checks pass: reads the checks of the PR's latest commit" \
  grep -q "commits/$sha_a/check-runs" "$FAKE_DIR/calls"
check "all checks pass: asks for pull request 7" grep -q "pulls/7\$" "$FAKE_DIR/calls"

# 2. One check fails: the failed check's name comes before the result line,
#    and the failed workflow run is not counted twice.
#    1 つ失敗する。失敗した check の名前を結果の行の前に出し、失敗した
#    ワークフローの run を二重に数えない。
new_case
check_runs "Detect Changes|completed|success|1" "Nix Check & Format|completed|failure|1" | put check-runs
workflow_runs "Nix CI|completed|failure|1" | put runs
run_wait "one check fails" 1 "result=fail passed=1 failed=1 pending=0 head=aaaaaaa" 7
check "one check fails: names it before the result line" \
  [ "$(line_before_meaning)" = "failed: Nix CI/Nix Check & Format" ]
check "one check fails: says what fail means" [ "$(meaning_line)" = "$meaning_fail" ]
check "one check fails: lists the failed check with its conclusion" \
  [ "$(checks_line)" = "checks: Nix CI/Detect Changes=success, Nix CI/Nix Check & Format=failure" ]

# 3. A check is still running: no early exit; the waiting line is written once
#    while the counts stay the same.
#    未完の check が残る間は抜けない。数が変わらない間、待ちの行は 1 度だけ出す。
new_case
check_runs "Detect Changes|completed|success|1" "Nix Check & Format|in_progress||1" | put check-runs.1
check_runs "Detect Changes|completed|success|1" "Nix Check & Format|in_progress||1" | put check-runs.2
check_runs "Detect Changes|completed|success|1" "Nix Check & Format|completed|success|1" | put check-runs
workflow_runs "Nix CI|in_progress||1" | put runs.1
workflow_runs "Nix CI|in_progress||1" | put runs.2
workflow_runs "Nix CI|completed|success|1" | put runs
run_wait "unfinished check keeps the wait" 0 "result=pass passed=2 failed=0 pending=0 head=aaaaaaa" 7
check "unfinished check keeps the wait: polled 3 times" [ "$(calls check-runs)" = 3 ]
check "unfinished check keeps the wait: waited 2 intervals" [ "$(elapsed)" = 60 ]
check "unfinished check keeps the wait: one waiting line" \
  [ "$(head -n 1 "$root/stdout")" = "waiting: passed=1 failed=0 pending=1" ]
check "unfinished check keeps the wait: no repeated line" [ "$(lines)" = 4 ]

# 4. The gap of "needs": every check run is complete, but the next job has no
#    check run yet. The unfinished workflow run keeps the wait (#876 early exit).
#    needs の隙間: 全部の check run が完了しているが、次のジョブの check run が
#    まだ無い。未完のワークフローの run が待ちを続けさせる(#876 の早抜け)。
new_case
check_runs "Detect Changes|completed|success|1" "Nix Check & Format|completed|success|1" | put check-runs.1
workflow_runs "Nix CI|in_progress||1" | put runs.1
check_runs "Detect Changes|completed|success|1" "Nix Check & Format|completed|success|1" \
  "Build & Verify|queued||1" | put check-runs.2
workflow_runs "Nix CI|in_progress||1" | put runs.2
check_runs "Detect Changes|completed|success|1" "Nix Check & Format|completed|success|1" \
  "Build & Verify|completed|success|1" | put check-runs
workflow_runs "Nix CI|completed|success|1" | put runs
run_wait "needs gap does not end the wait" 0 "result=pass passed=3 failed=0 pending=0 head=aaaaaaa" 7
check "needs gap does not end the wait: polled 3 times" [ "$(calls check-runs)" = 3 ]
check "needs gap does not end the wait: the workflow run counts as pending" \
  [ "$(head -n 1 "$root/stdout")" = "waiting: passed=2 failed=0 pending=1" ]

# 5. Nothing is registered right after the push; the checks come later.
#    push の直後は何も登録されておらず、後から check が来る。
new_case
check_runs | put check-runs.1
check_runs | put check-runs.2
workflow_runs | put runs.1
workflow_runs | put runs.2
check_runs "Detect Changes|completed|success|1" | put check-runs
workflow_runs "Nix CI|completed|success|1" | put runs
run_wait "checks register late" 0 "result=pass passed=1 failed=0 pending=0 head=aaaaaaa" 7
check "checks register late: says so" \
  [ "$(head -n 1 "$root/stdout")" = "waiting: no checks registered yet on aaaaaaa" ]
check "checks register late: says so once" [ "$(lines)" = 4 ]

# 6. Nothing is ever registered: no_checks at CI_WAIT_REGISTER_TIMEOUT.
#    最後まで何も登録されない。CI_WAIT_REGISTER_TIMEOUT で no_checks。
new_case
export CI_WAIT_REGISTER_TIMEOUT=120
run_wait "checks never register" 3 "result=no_checks passed=0 failed=0 pending=0 head=aaaaaaa" 7
check "checks never register: gives up at the register timeout" [ "$(elapsed)" = 120 ]
check "checks never register: says what no_checks means" [ "$(meaning_line)" = "$meaning_no_checks" ]
check "checks never register: the checks line says none, it is not omitted" \
  [ "$(checks_line)" = "checks: (none)" ]

# 7. API errors (a 5xx and a lost connection) are retried, not read as CI
#    failures.
#    API の誤り(5xx と通信の失敗)は取り直し、CI の失敗とは読まない。
new_case
check_runs "Detect Changes|completed|success|1" | put check-runs
echo '!err gh: Server Error (HTTP 502)' | put check-runs.1
echo '!err error connecting to api.github.com' | put check-runs.2
echo '!err gh: Server Error (HTTP 503)' | put pull.3
run_wait "API errors are retried" 0 "result=pass passed=1 failed=0 pending=0 head=aaaaaaa" 7
check "API errors are retried: each error is one stderr line" \
  [ "$(grep -c 'API error' "$root/stderr")" = 3 ]
check "API errors are retried: the reason is kept" grep -q 'API error (2 of 6): .*error connecting' "$root/stderr"
check "API errors are retried: stdout has only meaning, checks and the result" [ "$(lines)" = 3 ]

# 8. API errors that go on: api_error after CI_WAIT_API_RETRIES + 1 tries.
#    API の誤りが続く。CI_WAIT_API_RETRIES + 1 回で api_error。
new_case
export CI_WAIT_API_RETRIES=2
echo '!err gh: Server Error (HTTP 503)' | put check-runs
run_wait "API errors go on" 5 "result=api_error passed=0 failed=0 pending=0 head=unknown" 7
check "API errors go on: tried retries + 1 times" [ "$(calls check-runs)" = 3 ]
check "API errors go on: says what api_error means" [ "$(meaning_line)" = "$meaning_api_error" ]
check "API errors go on: no poll succeeded, so the checks line says none" \
  [ "$(checks_line)" = "checks: (none)" ]

# 9. API errors after a successful poll keep its counts and head.
#    成功した問い合わせの後の API の誤りは、その数と head を残す。
new_case
export CI_WAIT_API_RETRIES=1
check_runs "Detect Changes|completed|success|1" "Nix Check & Format|in_progress||1" | put check-runs.1
echo '!err gh: Server Error (HTTP 500)' | put check-runs
run_wait "API errors keep the last counts" 5 "result=api_error passed=1 failed=0 pending=1 head=aaaaaaa" 7
check "API errors keep the last counts: the checks line keeps the last poll's checks" \
  [ "$(checks_line)" = "checks: Detect Changes=success, Nix Check & Format=pending" ]

# 10. The whole wait times out with a check still running.
#     未完の check が残ったまま、全体が時間切れになる。
new_case
export CI_WAIT_TIMEOUT=100
check_runs "Detect Changes|completed|success|1" "Nix Check & Format|in_progress||1" | put check-runs
run_wait "whole wait times out" 4 "result=timeout passed=1 failed=0 pending=1 head=aaaaaaa" 7
check "whole wait times out: names the pending check" \
  [ "$(line_before_meaning)" = "pending: Nix Check & Format" ]
check "whole wait times out: stops at the timeout" [ "$(elapsed)" = 100 ]
check "whole wait times out: says what timeout means" [ "$(meaning_line)" = "$meaning_timeout" ]
check "whole wait times out: lists the pending check as pending" \
  [ "$(checks_line)" = "checks: Detect Changes=success, Nix Check & Format=pending" ]

# 11. Statuses: a pending status keeps the wait, and a failed one is a failure.
#     status: pending は待ちを続け、failure は失敗とする。
new_case
check_runs "Detect Changes|completed|success|1" | put check-runs
statuses "ci/external|pending" | put status.1
statuses "ci/external|failure" | put status
run_wait "a failed status fails" 1 "result=fail passed=1 failed=1 pending=0 head=aaaaaaa" 7
check "a failed status fails: waited for the pending status" [ "$(calls status)" = 2 ]
check "a failed status fails: names it" [ "$(line_before_meaning)" = "failed: ci/external" ]
check "a failed status fails: lists the status with its state" \
  [ "$(checks_line)" = "checks: Detect Changes=success, ci/external=failure" ]

# 12. A workflow run fails with no check run (a broken workflow file).
#     check run を持たずにワークフローの run が失敗する(ワークフローのファイルの誤り)。
new_case
check_runs "Detect Changes|completed|success|1" | put check-runs
workflow_runs "Nix CI|completed|success|1" "Broken|completed|failure|9" | put runs
run_wait "a broken workflow fails" 1 "result=fail passed=1 failed=1 pending=0 head=aaaaaaa" 7
check "a broken workflow fails: names it" [ "$(line_before_meaning)" = "failed: Broken" ]
check "a broken workflow fails: lists the workflow run with its conclusion" \
  [ "$(checks_line)" = "checks: Broken=failure, Nix CI/Detect Changes=success" ]

# 13. CI_WAIT_HEAD: the PR still shows the previous commit right after the
#     push. Its checks are not read, and the wait goes on to the pushed commit.
#     CI_WAIT_HEAD: push の直後の PR が前のコミットを返す。その check は読まず、
#     push したコミットまで待つ。
new_case
export CI_WAIT_HEAD="$sha_b"
pull "$sha_a" | put pull.1
pull "$sha_b" | put pull
check_runs "Detect Changes|completed|success|1" | put check-runs
run_wait "CI_WAIT_HEAD waits for the pushed commit" 0 \
  "result=pass passed=1 failed=0 pending=0 head=bbbbbbb" 7
check "CI_WAIT_HEAD waits for the pushed commit: the old commit's checks are not read" \
  [ "$(calls check-runs)" = 1 ]
check "CI_WAIT_HEAD waits for the pushed commit: reports the old commit" \
  grep -qx "waiting: the PR's latest commit is aaaaaaa, not yet bbbbbbb" "$root/stdout"
check "CI_WAIT_HEAD waits for the pushed commit: reports the move" \
  grep -qx "head moved: aaaaaaa -> bbbbbbb" "$root/stdout"

# 14. CI_WAIT_HEAD never shows up: no_checks, with head= naming the old commit.
#     CI_WAIT_HEAD のコミットが来ない。no_checks で、head= は古いコミットを示す。
new_case
export CI_WAIT_HEAD="${sha_b:0:7}" CI_WAIT_REGISTER_TIMEOUT=60
check_runs "Detect Changes|completed|success|1" | put check-runs
run_wait "CI_WAIT_HEAD never shows up" 3 "result=no_checks passed=0 failed=0 pending=0 head=aaaaaaa" 7

# 14b. After CI_WAIT_HEAD has been seen, a new push is not followed: the wait
#      stops with head_changed (exit 6), head= names the new commit, and the
#      counts are the base commit's. The new commit's checks would pass, so
#      following it would wrongly answer pass for the base commit (#924).
#      CI_WAIT_HEAD を 1 度見た後の新しい push には追従せず、head_changed
#      (終了コード 6)で止まる。head= は新しいコミットを示し、数は基準の
#      コミットのもの。新しいコミットの check は通る設定なので、追従すると
#      基準のコミットを pass と取り違える(#924)。
new_case
export CI_WAIT_HEAD="$sha_a"
pull "$sha_a" | put pull.1
pull "$sha_b" | put pull
check_runs "Detect Changes|in_progress||1" | put check-runs.1
check_runs "Detect Changes|completed|success|1" | put check-runs
run_wait "CI_WAIT_HEAD then a new push" 6 \
  "result=head_changed passed=0 failed=0 pending=1 head=bbbbbbb" 7
check "CI_WAIT_HEAD then a new push: does not read the new commit's checks" \
  absent "commits/$sha_b/" "$FAKE_DIR/calls"
check "CI_WAIT_HEAD then a new push: reports the move just before the result" \
  [ "$(line_before_meaning)" = "head moved: aaaaaaa -> bbbbbbb" ]
check "CI_WAIT_HEAD then a new push: says what head_changed means" \
  [ "$(meaning_line)" = "$meaning_head_changed" ]
check "CI_WAIT_HEAD then a new push: the checks line is the base commit's" \
  [ "$(checks_line)" = "checks: Detect Changes=pending" ]

# 14c. CI_WAIT_REGISTER_TIMEOUT shorter than CI_WAIT_INTERVAL: no_checks comes
#      at the register deadline, not one interval later, also while waiting
#      for CI_WAIT_HEAD (review of #898).
#      CI_WAIT_REGISTER_TIMEOUT が CI_WAIT_INTERVAL より短い。no_checks は
#      1 間隔後でなく登録の期限に出る。CI_WAIT_HEAD を待つ間も同じ(#898 の
#      レビュー)。
new_case
export CI_WAIT_REGISTER_TIMEOUT=5
run_wait "short register timeout" 3 "result=no_checks passed=0 failed=0 pending=0 head=aaaaaaa" 7
check "short register timeout: gives up at the register deadline" [ "$(elapsed)" = 5 ]
new_case
export CI_WAIT_REGISTER_TIMEOUT=5 CI_WAIT_HEAD="$sha_b"
run_wait "short register timeout with CI_WAIT_HEAD" 3 \
  "result=no_checks passed=0 failed=0 pending=0 head=aaaaaaa" 7
check "short register timeout with CI_WAIT_HEAD: gives up at the register deadline" [ "$(elapsed)" = 5 ]

# 14d. A gh call that never answers is stopped at the whole deadline, so the
#      wait ends near CI_WAIT_TIMEOUT in real time too (review of #898). The
#      fake clock does not move while gh hangs, so the real time is measured.
#      応答しない gh の呼び出しは全体の期限で打ち切るので、待ちは実時間でも
#      CI_WAIT_TIMEOUT の近くで終わる(#898 のレビュー)。gh が眠る間は偽の時計が
#      進まないので、実時間を測る。
new_case
export CI_WAIT_TIMEOUT=1
echo '!hang' | put check-runs
real_start=$SECONDS
run_wait "a hanging call is stopped at the deadline" 4 \
  "result=timeout passed=0 failed=0 pending=0 head=unknown" 7
real_took=$((SECONDS - real_start))
check "a hanging call is stopped at the deadline: says why" grep -q 'no answer within 1s' "$root/stderr"
check "a hanging call is stopped at the deadline: ends within seconds (took ${real_took}s)" \
  [ "$real_took" -le 5 ]

# 14e. A call that hangs once is stopped after CI_WAIT_CALL_TIMEOUT and retried.
#      1 回だけ応答しない呼び出しは CI_WAIT_CALL_TIMEOUT で打ち切って取り直す。
new_case
export CI_WAIT_CALL_TIMEOUT=1
echo '!hang' | put check-runs.1
check_runs "Detect Changes|completed|success|1" | put check-runs
run_wait "a hanging call is retried" 0 "result=pass passed=1 failed=0 pending=0 head=aaaaaaa" 7
check "a hanging call is retried: says why" grep -q 'API error (1 of 6): .*no answer within 1s' "$root/stderr"

# 14f. Without CI_WAIT_HEAD the first poll's commit is the base commit, and a
#      new push ends the wait the same way (#924).
#      CI_WAIT_HEAD が無いときは最初の問い合わせのコミットを基準にし、新しい
#      push で同じく止まる(#924)。
new_case
pull "$sha_a" | put pull.1
pull "$sha_b" | put pull
check_runs "Detect Changes|completed|success|1" "Nix Check & Format|in_progress||1" | put check-runs.1
check_runs "Detect Changes|completed|success|1" | put check-runs
run_wait "a new push without CI_WAIT_HEAD" 6 \
  "result=head_changed passed=1 failed=0 pending=1 head=bbbbbbb" 7
check "a new push without CI_WAIT_HEAD: does not read the new commit's checks" \
  absent "commits/$sha_b/" "$FAKE_DIR/calls"
check "a new push without CI_WAIT_HEAD: reports the move just before the result" \
  [ "$(line_before_meaning)" = "head moved: aaaaaaa -> bbbbbbb" ]
check "a new push without CI_WAIT_HEAD: stops at the next poll" [ "$(elapsed)" = 30 ]

# 14g. With CI_WAIT_HEAD, the move from the previous commit to CI_WAIT_HEAD
#      does not stop the wait, and a later push does: CI_WAIT_HEAD, not the
#      first poll's commit, is the base commit (#924).
#      CI_WAIT_HEAD があるとき、前のコミットから CI_WAIT_HEAD への移りでは止まら
#      ず、その後の push で止まる。基準は最初の問い合わせのコミットでなく
#      CI_WAIT_HEAD である(#924)。
new_case
export CI_WAIT_HEAD="$sha_b"
pull "$sha_a" | put pull.1
pull "$sha_b" | put pull.2
pull "$sha_c" | put pull
check_runs "Detect Changes|in_progress||1" | put check-runs.1
check_runs "Detect Changes|completed|success|1" | put check-runs
run_wait "previous commit, CI_WAIT_HEAD, then a new push" 6 \
  "result=head_changed passed=0 failed=0 pending=1 head=ccccccc" 7
check "previous commit, CI_WAIT_HEAD, then a new push: reads only CI_WAIT_HEAD's checks" \
  [ "$(grep -c 'check-runs' "$FAKE_DIR/calls")" = "$(grep -c "commits/$sha_b/check-runs" "$FAKE_DIR/calls")" ]
check "previous commit, CI_WAIT_HEAD, then a new push: reports both moves" \
  [ "$(grep -c '^head moved: ' "$root/stdout")" = 2 ]
check "previous commit, CI_WAIT_HEAD, then a new push: the last move is from CI_WAIT_HEAD" \
  [ "$(line_before_meaning)" = "head moved: bbbbbbb -> ccccccc" ]

# 14h. Without CI_WAIT_HEAD, the checks of the base commit cannot be read at
#      the first poll, and the head moves at the next one. The move is still
#      reported from the base commit, and the counts are all 0 (review of
#      #935).
#      CI_WAIT_HEAD が無く、最初の回で基準のコミットの check を読めず、次の回
#      で head が動く。移動は基準のコミットからとして示し、数はすべて 0 にする
#      (#935 のレビュー)。
new_case
pull "$sha_a" | put pull.1
pull "$sha_b" | put pull
echo '!err gh: Server Error (HTTP 502)' | put check-runs.1
check_runs "Detect Changes|completed|failure|1" | put check-runs
run_wait "base checks unread, then a new push" 6 \
  "result=head_changed passed=0 failed=0 pending=0 head=bbbbbbb" 7
check "base checks unread, then a new push: reports the move from the base commit" \
  [ "$(line_before_meaning)" = "head moved: aaaaaaa -> bbbbbbb" ]
check "base checks unread, then a new push: no failed line" absent '^failed:' "$root/stdout"
check "base checks unread, then a new push: the checks line says none" \
  [ "$(checks_line)" = "checks: (none)" ]
check "base checks unread, then a new push: does not read the new commit's checks" \
  absent "commits/$sha_b/" "$FAKE_DIR/calls"

# 14i. With CI_WAIT_HEAD, the PR shows the previous commit, then CI_WAIT_HEAD,
#      whose checks cannot be read, then another commit. The move is reported
#      from CI_WAIT_HEAD, not from the previous commit (review of #935).
#      CI_WAIT_HEAD があり、PR が前のコミット、CI_WAIT_HEAD(その check を読め
#      ない)、別のコミットの順に返す。移動元は前のコミットでなく CI_WAIT_HEAD
#      で示す(#935 のレビュー)。
new_case
export CI_WAIT_HEAD="$sha_b"
pull "$sha_a" | put pull.1
pull "$sha_b" | put pull.2
pull "$sha_c" | put pull
echo '!err gh: Server Error (HTTP 502)' | put check-runs.1
run_wait "CI_WAIT_HEAD checks unread, then a new push" 6 \
  "result=head_changed passed=0 failed=0 pending=0 head=ccccccc" 7
check "CI_WAIT_HEAD checks unread, then a new push: reports the move from CI_WAIT_HEAD" \
  [ "$(line_before_meaning)" = "head moved: bbbbbbb -> ccccccc" ]
check "CI_WAIT_HEAD checks unread, then a new push: one move line" \
  [ "$(grep -c '^head moved: ' "$root/stdout")" = 1 ]

# 15. Bad arguments and settings end with exit 2, no stdout and no gh call.
#     引数と設定の誤りは、stdout を出さず gh も呼ばずに終了コード 2 で終わる。
bad_run() {
  local name="$1"
  shift
  local code=0
  rm -f "$FAKE_DIR/calls"
  timeout "$limit" "$BASH" "$wait_sh" "$@" >"$root/stdout" 2>"$root/stderr" || code=$?
  local ok=0
  [ "$code" = 2 ] && [ ! -s "$root/stdout" ] && [ -s "$root/stderr" ] && [ ! -e "$FAKE_DIR/calls" ] && ok=1
  report "$name" "$ok" "exit: got $code, want 2" "stdout: $(tr '\n' '|' <"$root/stdout")" \
    "stderr: $(tr '\n' '|' <"$root/stderr")"
}
new_case
bad_run "no PR number"
bad_run "PR number is not a number" abc
bad_run "PR number is zero" 0
bad_run "two arguments" 7 8
bad_run "unknown option" --watch
for setting in CI_WAIT_INTERVAL=0 CI_WAIT_TIMEOUT=abc CI_WAIT_REGISTER_TIMEOUT=-1 \
  CI_WAIT_API_RETRIES=1.5 CI_WAIT_HEAD=XYZ CI_WAIT_HEAD=abc CI_WAIT_CALL_TIMEOUT=0; do
  new_case
  export "${setting?}"
  bad_run "bad setting $setting" 7
done

# 16. --help shows the exit codes, CI_WAIT_HEAD and the head= field.
#     --help は終了コード・CI_WAIT_HEAD・head= の欄を示す。
new_case
code=0
timeout "$limit" "$BASH" "$wait_sh" --help >"$root/stdout" 2>"$root/stderr" || code=$?
check "--help exits 0" [ "$code" = 0 ]
check "--help shows the exit code table" grep -q '| 5    | api_error    |' "$root/stdout"
check "--help shows head_changed" grep -q '| 6    | head_changed |' "$root/stdout"
check "--help shows CI_WAIT_HEAD" grep -q 'CI_WAIT_HEAD' "$root/stdout"
check "--help shows CI_WAIT_CALL_TIMEOUT" grep -q 'CI_WAIT_CALL_TIMEOUT' "$root/stdout"
check "--help shows the head= field" grep -q 'pending=<n> head=<sha>' "$root/stdout"
check "--help shows the meaning: and checks: lines" \
  grep -q '^#     checks: <name>=<conclusion>' "$root/stdout"
check "--help stops before the code" absent '^set -euo pipefail' "$root/stdout"

echo "passed: $pass, failed: $failed"
[ "$failed" -eq 0 ]
