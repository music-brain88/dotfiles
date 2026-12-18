#!/usr/bin/env bash
# CI wait for /wt workers / /wt の worker の CI の待ち受け
#
# A worker starts this with run_in_background after a push and, when it ends,
# reads the last stdout line and the exit code. Workers used to write their
# own waits, which ended early with unfinished runs, read an API 5xx as a CI
# failure, or kept spinning on an empty answer (#876). This script is the one
# shared wait that avoids all three.
# worker が push の後に run_in_background で呼び、終わったら stdout の最後の
# 1 行と終了コードを読む。worker が自作していた待ち受けは、未完の run を残して
# 早く抜ける・API の 5xx を CI の失敗と読む・空の応答のまま回り続ける、の 3 つ
# の失敗に当たった(#876)。このスクリプトは、その 3 つを起こさない共通の形である。
#
# What is counted, on the PR's latest commit / 数えるもの(PR の最新のコミット):
#   check runs     repos/{owner}/{repo}/commits/<sha>/check-runs
#   statuses       repos/{owner}/{repo}/commits/<sha>/status, the statuses list.
#                  The combined "state" there is "pending" even when no status
#                  exists, so it is never read.
#                  statuses の一覧を数える。合成の state は status が 0 件でも
#                  "pending" なので読まない。
#   workflow runs  repos/{owner}/{repo}/actions/runs?head_sha=<sha>
#                  A job that waits on "needs" gets its check run only when the
#                  jobs before it finish, so for a moment every check run can be
#                  complete while the workflow is not. A workflow run that is not
#                  complete and has no unfinished check run counts as one
#                  pending check. A workflow run that failed without any failed
#                  check run (a broken workflow file) counts as one failed check.
#                  needs で待つジョブは前のジョブが終わったときに check run が
#                  作られるので、一瞬だけ全部の check run が完了に見える。未完の
#                  run で未完の check run を持たないものは未完の check 1 つと
#                  数え、失敗した check run を持たずに失敗した run(ワークフロー
#                  のファイルの誤り)は失敗の check 1 つと数える。
# The script judges one base commit: CI_WAIT_HEAD when it is set, or else the
# PR's latest commit at the first poll that succeeded. The PR's latest commit
# is read again on every poll. When it moves away from the base commit, the
# script does not follow the new push: it stops with result=head_changed
# (exit 6), so that no result speaks for a commit the caller did not ask
# about (#924). To wait for the new commit, call the script again.
# スクリプトは 1 つの基準のコミットを判定する。基準のコミットは、CI_WAIT_HEAD
# があればそれ、無ければ最初に成功した問い合わせでの PR の最新のコミットである。
# PR の最新のコミットは毎回読み直す。最新のコミットが基準のコミットから動いたら、
# スクリプトは新しい push に追従せず、result=head_changed(終了コード 6)で
# 止まる。呼んだ側が尋ねていないコミットの結果を返さないためである(#924)。
# 新しいコミットを待つときは、スクリプトを呼び直す。
#
# A check run or workflow run passes with success, neutral or skipped; every
# other conclusion (failure, cancelled, timed_out, action_required, ...) is a
# failure. A status passes with success and fails with failure or error.
# check run とワークフローの run は success・neutral・skipped で通り、それ以外の
# 結論(failure・cancelled・timed_out・action_required など)は失敗とする。
# status は success で通り、failure か error で失敗とする。
#
# CI results are read only from the response bodies. Every gh call that exits
# non-zero (an HTTP 5xx, a lost connection, a rate limit, ...) is an API error,
# never a CI failure: the script waits CI_WAIT_INTERVAL and polls again.
# CI の結果は応答の本文からだけ読む。0 以外で終わった gh の呼び出し(HTTP の
# 5xx、通信の失敗、回数の制限など)は、どれも CI の失敗ではなく API の誤りとして
# 扱い、CI_WAIT_INTERVAL だけ待ってから取り直す。
#
# Usage / 使い方:
#   CI_WAIT_HEAD="$(git rev-parse HEAD)" bash ~/.claude/skills/wt/ci_wait.sh <PR number>
#   Run it inside the repository, or set GH_REPO=<owner>/<repo>. Run it after
#   the push, with CI_WAIT_HEAD set to the pushed commit (see below).
#   リポジトリの中で呼ぶか、GH_REPO=<owner>/<repo> を設定する。push の後に、
#   CI_WAIT_HEAD に push したコミットを入れて呼ぶ(下の説明参照)。
#
# Environment / 環境変数 (whole numbers / 整数):
#   CI_WAIT_INTERVAL          seconds between polls, also before a retry
#                             (default 30, at least 1)
#                             問い合わせの間隔の秒数。取り直しの前の待ちも同じ
#   CI_WAIT_TIMEOUT           seconds before the whole wait gives up
#                             (default 3600, at least 1)
#                             待ち受け全体を打ち切るまでの秒数
#   CI_WAIT_REGISTER_TIMEOUT  seconds to wait for the first check to register;
#                             restarts when the PR's latest commit moves while
#                             CI_WAIT_HEAD is awaited, the move to CI_WAIT_HEAD
#                             included (default 300, at least 1)
#                             最初の check が登録されるまで待つ秒数。
#                             CI_WAIT_HEAD を待つ間に最新のコミットが変わると
#                             (CI_WAIT_HEAD に変わったときも)数え直す
#   CI_WAIT_API_RETRIES       retries in a row after API errors before giving
#                             up (default 5, at least 0)
#                             API の誤りが続いたときに取り直す回数の上限
#   CI_WAIT_CALL_TIMEOUT      seconds one gh api call may take before it is
#                             stopped and counted as an API error; a call is
#                             also stopped when CI_WAIT_TIMEOUT runs out
#                             (default 60, at least 1)
#                             gh api の 1 回の呼び出しを打ち切るまでの秒数。
#                             打ち切った呼び出しは API の誤りと数える。
#                             CI_WAIT_TIMEOUT の残りが尽きたときも打ち切る
#   CI_WAIT_HEAD              optional: the commit just pushed, 7 to 40 hex
#                             digits (git rev-parse HEAD). Right after a push
#                             GitHub may still show the PR's previous commit,
#                             whose checks are all complete; until the PR's
#                             latest commit starts with this value, the script
#                             counts it as "no check registered yet", under
#                             CI_WAIT_REGISTER_TIMEOUT. Once the latest commit
#                             has started with this value, that commit is the
#                             base commit, and a later push ends the wait with
#                             head_changed. Without CI_WAIT_HEAD the base
#                             commit is the PR's latest commit at the first
#                             poll, so a call made right after a push ends
#                             with head_changed when that poll still saw the
#                             previous commit. Pass CI_WAIT_HEAD to avoid it.
#                             任意。push したコミット(7〜40 桁の 16 進数、
#                             git rev-parse HEAD)。push の直後の GitHub は、
#                             check が全部終わった前のコミットを PR の最新と
#                             して返すことがある。PR の最新のコミットがこの値で
#                             始まるまでは「check が未登録」として待ち、
#                             CI_WAIT_REGISTER_TIMEOUT の対象にする。最新の
#                             コミットがこの値で始まるのを 1 度見たら、その
#                             コミットを基準のコミットにし、その後の push で
#                             は head_changed で止まる。CI_WAIT_HEAD が無い
#                             ときは、最初の問い合わせでの PR の最新のコミット
#                             を基準にする。そのため、push の直後に呼んで最初
#                             の問い合わせが前のコミットを返すと、待ち受けは
#                             head_changed で止まる。これを避けるには
#                             CI_WAIT_HEAD を渡す
#
# Output / 出力 (stdout):
#   While waiting, one line only when the state changes, for example
#   待つ間は、状態が変わったときだけ 1 行出す。例:
#     waiting: no checks registered yet on <sha>
#     waiting: the PR's latest commit is <sha>, not yet <CI_WAIT_HEAD>
#     waiting: passed=<n> failed=<n> pending=<n>
#     head moved: <old sha> -> <new sha>
#   At the end: the failed checks' names, when there are any; the pending
#   checks' names, on timeout; one meaning line; one checks line; and last, the
#   result line.
#   最後に、失敗した check があればその名前、時間切れなら未完の check の名前、
#   意味の行、数えた check の行、そして最後の行に結果の行を出す。
#     failed: <name>, <name>
#     pending: <name>, <name>
#     meaning: <what the result means / 結果の意味>
#     checks: <name>=<conclusion>, <name>=<conclusion>
#     result=<pass|fail|no_checks|timeout|api_error|head_changed> passed=<n> failed=<n> pending=<n> head=<sha>
#   meaning: and checks: are always written, just before the result line, so a
#   worker that reads only the end of the output sees what the result means
#   and which checks were counted (#963). meaning: is a fixed sentence for each
#   result (head_changed says it is not a CI failure; timeout, no_checks and
#   api_error say that pass or fail is not decided). checks: lists every
#   check counted in the counts of the result line, in name order, as
#   <name>=<conclusion> joined by ", ": the conclusion of a check run
#   (success, failure, skipped, ...), the state of a status, or "pending" for
#   a check that has not finished; a skipped check is listed as <name>=skipped.
#   When no check was counted (no poll succeeded, nothing was registered, or
#   the base commit's checks could not be read) the line is "checks: (none)",
#   not omitted, so a reader can tell "none" from "not written". The last line
#   and the exit code are the contract; the lines before them are for reading.
#   meaning: と checks: は、結果の行の直前に必ず出す。出力の終わりだけを読む
#   worker が、結果の意味と数えた check を読めるようにするためである(#963)。
#   meaning: は結果ごとに決まった文で、head_changed は CI の失敗でないことを、
#   timeout・no_checks・api_error は成否が決まっていないことを言う。checks: は
#   結果の行の数に数えた check をすべて、名前の順に <名前>=<結論> を ", " で
#   つないで並べる。結論は check run の conclusion(success・failure・skipped
#   など)、status の state、または未完の check の "pending" で、skipped の check
#   も <名前>=skipped で並べる。数えた check が 1 つも無いとき(問い合わせが
#   1 度も成功していない、何も登録されていない、基準のコミットの check を
#   読めなかった)は "checks: (none)" とし、行は省かない。読み手が「無い」と
#   「書かれなかった」を区別できるようにするためである。最後の 1 行と終了コード
#   が契約で、その前の行は読むためのものである。
#   head= is the first 7 digits of the commit the result is about, so a reader
#   can tell when an old commit was judged ("unknown" when no poll succeeded).
#   On api_error and timeout the counts and head are those of the last poll
#   that succeeded. On head_changed, head= is the PR's new latest commit, the
#   "head moved:" line just before the result names the base commit and the
#   new one, and the counts and the failed line are those of the last poll on
#   the base commit that succeeded; the new commit's checks are not read. When
#   no poll on the base commit succeeded (its checks could not be read), the
#   counts are all 0 and no failed line is written. Each API error is reported
#   on stderr in one line.
#   head= は判定したコミットの先頭 7 桁で、古いコミットを判定したときに読み手が
#   気づけるように出す(問い合わせが 1 度も成功しなければ "unknown")。
#   api_error と timeout の数と head は、最後に成功した問い合わせのもの。
#   head_changed のときの head= は PR の新しい最新のコミットで、結果の行の前の
#   "head moved:" の行が基準のコミットと新しいコミットを示す。数と failed: の行
#   は基準のコミットへの最後に成功した問い合わせのもので、新しいコミットの
#   check は読まない。基準のコミットへの問い合わせが 1 度も成功していない(その
#   check を読めなかった)ときは、数はすべて 0 で、failed: の行は出さない。
#   API の誤りは 1 回ごとに stderr に 1 行書く。
#
# Exit codes / 終了コード:
#   | code | result       | meaning / 意味                                          |
#   |------|--------------|---------------------------------------------------------|
#   | 0    | pass         | every check finished and none failed                    |
#   |      |              | 全部の check が終わり、失敗が無い                       |
#   | 1    | fail         | every check finished and at least one failed           |
#   |      |              | 全部の check が終わり、失敗が 1 つ以上ある              |
#   | 2    | (none)       | the script could not run: a bad argument or setting,   |
#   |      |              | or a missing command; the reason goes to stderr and    |
#   |      |              | no result line is written                              |
#   |      |              | 引数か設定の誤り、またはコマンドが無いので動けない。   |
#   |      |              | 理由は stderr に書き、結果の行は出さない               |
#   | 3    | no_checks    | no check registered within CI_WAIT_REGISTER_TIMEOUT     |
#   |      |              | CI_WAIT_REGISTER_TIMEOUT の間に check が登録されない   |
#   | 4    | timeout      | checks were still pending at CI_WAIT_TIMEOUT            |
#   |      |              | CI_WAIT_TIMEOUT の時点で未完の check が残っている      |
#   | 5    | api_error    | the API failed CI_WAIT_API_RETRIES + 1 times in a row  |
#   |      |              | API の誤りが CI_WAIT_API_RETRIES + 1 回続いた          |
#   | 6    | head_changed | the PR's latest commit moved away from the base commit |
#   |      |              | before a result; to wait for the new commit, call the  |
#   |      |              | script again                                           |
#   |      |              | 結果が出る前に PR の最新のコミットが基準のコミットから |
#   |      |              | 動いた。新しいコミットを待つときは呼び直す             |
set -euo pipefail

# Every external command is guarded explicitly, so that its failure never
# leaks out as exit 1 (which means fail).
# 外部コマンドの失敗が exit 1(fail の意味)として漏れないように、どの呼び出しも
# 明示的にガードする。
die() {
  echo "ci_wait.sh: $*" >&2
  exit 2
}

# 1. Arguments / 引数
pr=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h | --help)
      sed -n '2,/^set -euo pipefail$/p' "${BASH_SOURCE[0]}" | sed '$d'
      exit 0
      ;;
    -*)
      die "unknown option: $1"
      ;;
    *)
      [ -z "$pr" ] || die "unexpected argument: $1"
      pr="$1"
      ;;
  esac
  shift
done
[ -n "$pr" ] || die "usage: ci_wait.sh <PR number> (see --help)"
[[ "$pr" =~ ^[1-9][0-9]{0,8}$ ]] || die "the PR number must be a positive integer, got '$pr'"

# 2. Settings / 設定
# setting <variable> <environment name> <default> <minimum>
setting() {
  local value="${!2:-$3}"
  if ! [[ "$value" =~ ^[0-9]{1,9}$ ]] || [ "$((10#$value))" -lt "$4" ]; then
    die "$2 must be a whole number of at least $4, got '$value'"
  fi
  printf -v "$1" '%d' "$((10#$value))"
}
# Declared here, since setting assigns them by name / setting が名前で代入するので、ここで宣言する
interval='' total_timeout='' register_timeout='' retries='' call_timeout=''
setting interval CI_WAIT_INTERVAL 30 1
setting total_timeout CI_WAIT_TIMEOUT 3600 1
setting register_timeout CI_WAIT_REGISTER_TIMEOUT 300 1
setting retries CI_WAIT_API_RETRIES 5 0
setting call_timeout CI_WAIT_CALL_TIMEOUT 60 1
want="${CI_WAIT_HEAD:-}"
if [ -n "$want" ] && ! [[ "$want" =~ ^[0-9a-f]{7,40}$ ]]; then
  die "CI_WAIT_HEAD must be 7 to 40 lowercase hex digits, got '$want'"
fi
# base: the commit the script judges, set by the first poll that is not stale
# base: スクリプトが判定するコミット。stale でない最初の問い合わせで決める
base=''

for cmd in gh jq date sleep mktemp tail timeout; do
  command -v "$cmd" >/dev/null 2>&1 || die "$cmd is not found on PATH"
done

work="$(mktemp -d)" || die "mktemp -d failed"
trap 'rm -rf "$work"' EXIT

# clock: the current time in seconds / 現在の時刻(秒)
tick() {
  clock="$(date +%s 2>/dev/null)" || clock=''
  [[ "$clock" =~ ^[0-9]+$ ]] || die "date +%s did not give the time"
}

# 3. One poll / 1 回の問い合わせ
# Sorts every check of the PR's latest commit into pass / fail / pending and
# writes "<bucket>\t<name>\t<conclusion>" lines, ordered by name. The
# conclusion is the check run's conclusion, the status's state, or "pending"
# for a check that has not finished. Check runs are named "<workflow>/<job>"
# when they belong to a workflow run, as gh pr checks shows them.
# PR の最新のコミットの check を pass・fail・pending に分け、
# "<bucket>\t<name>\t<conclusion>" の行を名前の順に書く。conclusion は check run
# の結論か status の state で、未完の check は "pending" にする。ワークフローの
# run に属する check run は、gh pr checks の表示と同じ
# "<ワークフロー>/<ジョブ>" の名前にする。
# shellcheck disable=SC2016 # $cr, $st and $wr are jq variables / jq の変数
classify='
def passing: . == "success" or . == "neutral" or . == "skipped";
[$wr[].workflow_runs[]?] as $runs
| ([$runs[] | {key: (.check_suite_id | tostring), value: .name}] | from_entries) as $workflow
| [$cr[].check_runs[]?
    | (.check_suite.id | tostring) as $suite
    | {suite: $suite,
       name: ((if $workflow[$suite] then $workflow[$suite] + "/" else "" end) + .name),
       bucket: (if .status != "completed" then "pending"
                elif (.conclusion | passing) then "pass"
                else "fail" end),
       conclusion: (if .status != "completed" then "pending"
                    else (.conclusion // "unknown") end)}] as $checks
| [$checks[],
   ($st[].statuses[]?
    | {name: .context,
       bucket: (if .state == "success" then "pass"
                elif .state == "pending" then "pending"
                else "fail" end),
       conclusion: (.state // "unknown")}),
   ($runs[]
    | (.check_suite_id | tostring) as $suite
    | [$checks[] | select(.suite == $suite) | .bucket] as $mine
    | if .status != "completed" then
        (if ($mine | any(. == "pending")) then empty
         else {name, bucket: "pending", conclusion: "pending"} end)
      elif (.conclusion | passing) or ($mine | any(. == "fail")) then empty
      else {name, bucket: "fail", conclusion: (.conclusion // "unknown")} end)]
| sort_by(.name)[]
| [.bucket, .name, .conclusion] | @tsv
'

api_reason=''
head=''
stale=0

# gh_get <output file> <gh api arguments...>
# A call that does not answer would hold the wait past CI_WAIT_TIMEOUT, so
# each call is stopped after CI_WAIT_CALL_TIMEOUT or at the deadline, whichever
# comes first (at least 1 second), and counts as an API error.
# 応答しない呼び出しは待ちを CI_WAIT_TIMEOUT より先まで止めるので、
# CI_WAIT_CALL_TIMEOUT か全体の期限の早いほう(1 秒より短くしない)で打ち切り、
# API の誤りと数える。
gh_get() {
  local out="$1" limit code=0
  shift
  tick
  limit=$((deadline - clock))
  [ "$limit" -le "$call_timeout" ] || limit=$call_timeout
  [ "$limit" -ge 1 ] || limit=1
  timeout -k 5 "$limit" gh api "$@" >"$out" 2>"$work/stderr" || code=$?
  [ "$code" -ne 0 ] || return 0
  case "$code" in
    124 | 137)
      api_reason="no answer within ${limit}s"
      ;;
    *)
      api_reason="$(tail -n 1 "$work/stderr" 2>/dev/null)" || api_reason=''
      ;;
  esac
  api_reason="gh api ${*: -1}: ${api_reason:-exited non-zero}"
  return 1
}

# poll: on success sets head, stale and moved, and writes $work/items.tsv
# unless moved=1; on an API error sets api_reason and returns 1. stale=1 means
# the PR's latest commit is not CI_WAIT_HEAD yet; its checks are not read and
# items.tsv is left empty. The first commit that is not stale becomes base.
# moved=1 means the PR's latest commit is no longer base; its checks are not
# read and items.tsv keeps the last poll on base.
# poll: 成功したら head・stale・moved を設定し、moved=1 でなければ
# $work/items.tsv を書く。API の誤りなら api_reason を設定して 1 を返す。
# stale=1 は、PR の最新のコミットがまだ CI_WAIT_HEAD でないことを表す。その
# check は読まず、items.tsv は空にする。stale でない最初のコミットを base に
# する。moved=1 は、PR の最新のコミットが base でなくなったことを表す。その
# check は読まず、items.tsv は base への最後の問い合わせのまま残す。
poll() {
  gh_get "$work/pull.json" "repos/{owner}/{repo}/pulls/$pr" || return 1
  head="$(jq -r '.head.sha // empty' "$work/pull.json" 2>/dev/null)" || head=''
  if ! [[ "$head" =~ ^[0-9a-f]{40}$ ]]; then
    api_reason="the answer for pull request $pr has no head commit"
    return 1
  fi
  stale=0
  moved=0
  if [ -n "$base" ]; then
    if [ "$head" != "$base" ]; then
      moved=1
      return 0
    fi
  elif [ -n "$want" ] && [[ "$head" != "$want"* ]]; then
    stale=1
    : >"$work/items.tsv"
    return 0
  else
    base=$head
  fi
  gh_get "$work/check_runs.json" --paginate "repos/{owner}/{repo}/commits/$head/check-runs?per_page=100" || return 1
  gh_get "$work/status.json" --paginate "repos/{owner}/{repo}/commits/$head/status?per_page=100" || return 1
  gh_get "$work/runs.json" --paginate "repos/{owner}/{repo}/actions/runs?head_sha=$head&per_page=100" || return 1
  if ! jq -rn --slurpfile cr "$work/check_runs.json" --slurpfile st "$work/status.json" \
    --slurpfile wr "$work/runs.json" "$classify" >"$work/items.tsv" 2>"$work/stderr"; then
    api_reason="$(tail -n 1 "$work/stderr" 2>/dev/null)" || api_reason=''
    api_reason="could not read the checks of $head: ${api_reason:-jq exited non-zero}"
    return 1
  fi
}

passed=0
failed=0
pending=0
failed_names=''
pending_names=''
# checks_list: every counted check as "<name>=<conclusion>", in name order
# checks_list: 数えた check をすべて "<名前>=<結論>" で、名前の順に並べたもの
checks_list=''

# count: reads $work/items.tsv into the counts and checks_list
# count: $work/items.tsv を数えて、数と checks_list にする
count() {
  local bucket name conclusion
  passed=0 failed=0 pending=0 failed_names='' pending_names='' checks_list=''
  while IFS=$'\t' read -r bucket name conclusion; do
    checks_list+="${checks_list:+, }$name=$conclusion"
    case "$bucket" in
      pass)
        passed=$((passed + 1))
        ;;
      fail)
        failed=$((failed + 1))
        failed_names+="${failed_names:+, }$name"
        ;;
      pending)
        pending=$((pending + 1))
        pending_names+="${pending_names:+, }$name"
        ;;
    esac
  done <"$work/items.tsv"
}

# meaning <result>: what the result means, in one line, for a reader who has
# not read the contract at the top of this file (#963)
# meaning <result>: 結果の意味を 1 行で。先頭の契約を読んでいない読み手のため(#963)
meaning() {
  case "$1" in
    pass) echo "基準のコミットの check が全部完了し、失敗は無い" ;;
    fail) echo "基準のコミットの check に失敗が在る。failed: の行を読む" ;;
    head_changed) echo "CI の失敗ではない。PR の最新のコミットが基準のコミットから動いた。新しいコミットを待つなら呼び直す" ;;
    timeout) echo "成否は決まっていない。上限までに check が終わらなかった" ;;
    no_checks) echo "成否は決まっていない。check が 1 つも登録されなかった" ;;
    api_error) echo "成否は決まっていない。GitHub の API を読めなかった" ;;
  esac
}

# finish <result> <exit code>
# The last stdout line and the exit code are the contract; the lines before
# them (failed:, pending:, meaning:, checks:) are for the reader.
# stdout の最後の 1 行と終了コードが契約で、その前の行(failed:・pending:・
# meaning:・checks:)は読み手のためにある。
finish() {
  [ "$failed" -eq 0 ] || echo "failed: $failed_names"
  [ "$1" != timeout ] || [ "$pending" -eq 0 ] || echo "pending: $pending_names"
  echo "meaning: $(meaning "$1")"
  echo "checks: ${checks_list:-(none)}"
  echo "result=$1 passed=$passed failed=$failed pending=$pending head=${sha:0:7}"
  exit "$2"
}

# 4. The wait / 待ち受け
tick
deadline=$((clock + total_timeout))
register_from=$clock
# sha is the commit of the last poll that succeeded / 最後に成功した問い合わせのコミット
sha='unknown'
errors=0
shown=''
# empty=1 while the last poll that succeeded saw no check / 最後に成功した問い合わせで check が 0 件なら 1
empty=0
while :; do
  if poll; then
    tick
    errors=0
    # The PR's latest commit left base: stop instead of following it (#924).
    # The move is reported from base, not from sha: when the checks of base
    # could not be read, sha is still unknown or the stale commit before it.
    # The counts are those of the last count, which is on base, or all 0 when
    # no poll on base succeeded (only the empty stale items were counted).
    # PR の最新のコミットが base から動いたら、追従せずに止まる(#924)。
    # 移動元は sha でなく base で示す。base の check を読めなかった回の後は、
    # sha が unknown か、その前の stale のコミットのままだからである。数は最後
    # の count のもので、base への問い合わせが 1 度も成功していなければ 0 に
    # なる(それまでに数えたのは stale の空の items だけ)。
    if [ "$moved" = 1 ]; then
      echo "head moved: ${base:0:7} -> ${head:0:7}"
      sha=$head
      finish head_changed 6
    fi
    if [ "$head" != "$sha" ]; then
      if [ "$sha" != unknown ]; then
        echo "head moved: ${sha:0:7} -> ${head:0:7}"
        register_from=$clock
        shown=''
      fi
      sha=$head
    fi
    count
    empty=0
    if [ $((passed + failed + pending)) -eq 0 ]; then
      empty=1
      # Right after a push no check is registered yet, or the PR still shows
      # the previous commit: keep waiting.
      # push の直後は check がまだ登録されていないか、PR がまだ前のコミットを
      # 返しているので、待ち続ける。
      [ $((clock - register_from)) -lt "$register_timeout" ] || finish no_checks 3
      if [ "$stale" = 1 ]; then
        line="waiting: the PR's latest commit is ${sha:0:7}, not yet ${want:0:7}"
      else
        line="waiting: no checks registered yet on ${sha:0:7}"
      fi
    elif [ "$pending" -eq 0 ]; then
      [ "$failed" -eq 0 ] || finish fail 1
      finish pass 0
    else
      line="waiting: passed=$passed failed=$failed pending=$pending"
    fi
    if [ "$line" != "$shown" ]; then
      echo "$line"
      shown=$line
    fi
  else
    tick
    errors=$((errors + 1))
    echo "ci_wait.sh: API error ($errors of $((retries + 1))): $api_reason" >&2
    [ "$errors" -le "$retries" ] || finish api_error 5
  fi
  [ "$clock" -lt "$deadline" ] || finish timeout 4
  pause=$((deadline - clock))
  [ "$pause" -le "$interval" ] || pause=$interval
  # While no check is registered, wake up at the register deadline too, so
  # that no_checks is not later than CI_WAIT_REGISTER_TIMEOUT.
  # check が 0 件の間は登録の期限にも起き、no_checks を
  # CI_WAIT_REGISTER_TIMEOUT より遅らせない。
  if [ "$empty" = 1 ]; then
    left=$((register_from + register_timeout - clock))
    [ "$left" -ge 1 ] || left=1
    [ "$pause" -le "$left" ] || pause=$left
  fi
  sleep "$pause" || die "sleep $pause failed"
done
