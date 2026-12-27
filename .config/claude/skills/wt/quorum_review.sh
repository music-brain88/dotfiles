#!/usr/bin/env bash
# Quorum review for /wt / /wt の合議の審査
#
# Calls `copilot-quorum review`, in which several models review one input and
# vote, for a pull request or for a work plan, counts the votes in its JSON and
# prints the outcome as the last stdout line. The /wt commander calls it for a
# plan (the brief written for a worker) before it starts the worker, and the
# secretary calls it for a PR while it re-checks the merge gate.
# 複数のモデルが 1 つの入力を審査して投票する `copilot-quorum review` を、PR か
# 作業の計画について呼び、JSON の票を数えて、結果を stdout の最後の 1 行に出す。
# /wt の司令塔は、worker を起こす前に計画(worker に渡す指示書)について呼び、
# secretary は、マージの関所を取り直すときに PR について呼ぶ。
#
# The outcome is never a gate. Every outcome ends with exit 0, a rejection
# included: the commander only shows the votes to the decision maker when it
# asks whether to merge. The script decides the following five things by
# itself, so that they do not depend on a written procedure being followed.
# 結果は関門にしない。否認を含めて、どの結果も終了コード 0 で終わる。司令塔は、
# 決定者にマージの可否を聞くときに票の内訳を見せるだけである。次の 5 つは、
# 手順書が守られることに頼らないように、スクリプトが自分で決める。
#
# 1. Allowed repositories / 送ってよいリポジトリ
#    A review sends the diff or the plan to outside models, so the script
#    calls it only for a repository that is listed in the allow list: a file
#    outside every repository, one absolute repository root per line (lines
#    starting with "#" and empty lines are skipped). The root is the one of the
#    current directory; for a linked worktree it is the root of the main
#    checkout. A missing list, a repository that is not listed, a directory
#    outside git, and a set GH_REPO (gh would then read another repository
#    than the one that was checked) all end with result=not_allowed, and the
#    review is not called. The list itself is never printed.
#    審査は差分や計画を外のモデルに送るので、許可の一覧に在るリポジトリでだけ
#    呼ぶ。一覧はリポジトリの外のファイルで、1 行に 1 つ、リポジトリのルートの
#    絶対パスを書く("#" で始まる行と空の行は読み飛ばす)。ルートは今居る
#    ディレクトリのもので、linked worktree のときは本体のルートに直す。一覧が
#    無い・一覧に無い・git の外・GH_REPO が設定されている(gh が、確かめたのと
#    別のリポジトリを読む)ときは、どれも result=not_allowed で、審査を呼ばない。
#    一覧の中身は出力しない。
#
# 2. One review per head commit / 同じ先頭のコミットを 2 回審査しない
#    For a PR the JSON is saved as <directory>/quorum-pr<n>-<full sha>.json,
#    written to a temporary file first and then renamed. When that file is
#    already there and usable, the review is not called and the file is used
#    (cached=1), whatever its result is: a model that is down does not come
#    back in minutes, so calling again on every gate check would only cost
#    more. "Reviewed already" is read from the file itself, not from a ledger.
#    A file is usable when it is one JSON value, its type is "quorum_result",
#    votes is an array, approved is a boolean and, for a PR, target.pr is the
#    PR number. A file that is not usable is not reused, and a reason: line
#    says why. For a plan the same holds for the given JSON file: to review a
#    revised plan again, give another file name.
#    PR の JSON は <ディレクトリ>/quorum-pr<n>-<完全な sha>.json に、一時ファイル
#    に書いてから名前を変えて保存する。使えるファイルが既に在れば、結果が何で
#    あっても審査を呼ばずにそれを使う(cached=1)。使えないモデルは数分では戻ら
#    ないので、関所の取り直しのたびに呼ぶと費用だけが増えるためである。「審査が
#    済んだか」は、台帳ではなくファイルの現物から読む。使えるファイルとは、JSON
#    の値が 1 つで、type が "quorum_result"、votes が配列、approved が真偽値で、
#    PR のときは target.pr が PR 番号と合うものである。使えないファイルは再利用
#    せず、理由を reason: の行に出す。計画でも、渡された JSON のファイルについて
#    同じである。直した計画を審査し直すときは、別のファイル名を渡す。
#
# 3. A failed call is not repeated / 失敗した呼び出しを繰り返さない
#    When a review for a PR was started and left no usable JSON (a timeout,
#    exit code 2 or another unexpected exit code, stdout that is not a usable
#    result, a head that could not be read afterwards), the reason is written
#    as one line to <the JSON name>.failed. While that marker is there, the
#    review is not called and the result is unavailable with cached=1. Only
#    --retry removes the marker and calls again. Failures before the review
#    starts (a missing command, gh failing, the lock) leave no marker, because
#    calling again costs nothing. A plan has no marker: it is reviewed once.
#    PR の審査を始めたのに使える JSON が残らなかったとき(時間切れ、終了コード 2
#    やほかの想定外の終了コード、結果として読めない stdout、審査の後に先頭の
#    コミットを読めない)は、理由を 1 行、<JSON の名前>.failed に書く。この印が
#    在るあいだは審査を呼ばず、unavailable(cached=1)を返す。印を消して呼び直す
#    のは --retry を付けたときだけである。審査を始める前の失敗(コマンドが無い、
#    gh の失敗、排他)は、呼び直しても費用がかからないので印を残さない。計画は
#    1 回だけ審査するものなので、印を持たない。
#
# 4. The head must not move during the review / 審査の間に先頭が動いたら捨てる
#    For a PR the head commit is read before and after the review. When the
#    two differ, nothing is saved and the result is head_changed with the new
#    commit in head=: it would not be known which commit the review was about.
#    From the check for a usable file to the saving, the script holds a flock
#    on <directory>/quorum-pr<n>.lock, so two calls never review the same PR at
#    once; the second one waits and then reuses what the first one saved. The
#    lock file stays. A plan takes no lock: one commander reviews it once.
#    PR では、審査の前と後に先頭のコミットを読む。前後で違えば、何も保存せず、
#    head= に新しいコミットを入れて head_changed を返す。審査した差分がどの
#    コミットのものか決まらないためである。使えるファイルを確かめてから保存
#    するまでは、<ディレクトリ>/quorum-pr<n>.lock に flock を掛けるので、2 つの
#    呼び出しが同じ PR を同時に審査することは無い。後の呼び出しは待ってから、
#    先の呼び出しが保存したものを再利用する。lock のファイルは残る。計画は、
#    1 人の司令塔が 1 回審査するものなので、排他を掛けない。
#
# 5. Counting the votes / 票を数える
#    configured is the length of votes. approve and reject are the votes with
#    exactly that verdict, and cast is their sum. errors is configured - cast:
#    the "model_error" votes and every vote with another verdict, whose values
#    a reason: line lists. With cast < configured, or cast == 0, the result is
#    no_quorum; otherwise it follows the JSON's approved.
#    LIMIT: using the length of votes as "the configured number of votes" is a
#    provisional judgement. It rests on the observation that today's review
#    keeps the vote of a model that failed in votes, as "model_error". If a
#    vote is missing from votes altogether, this script cannot see it. Drop
#    the counting here once copilot-quorum reports a missing vote by itself.
#    configured は votes の長さ。approve と reject は verdict がちょうどその値の
#    票の数で、cast はその和。errors は configured - cast で、"model_error" の票
#    と、ほかの verdict の票(値は reason: の行に並べる)である。cast < configured
#    か cast == 0 なら no_quorum で、そうでなければ JSON の approved に従う。
#    限界: 「設定した票の数」を votes の長さで代用するのは仮の判定である。今の
#    review が、使えないモデルの票も "model_error" として votes に残す、という
#    観測に頼っている。票の項目そのものが votes から欠けると、このスクリプトは
#    検知できない。copilot-quorum が票の不足を自分で返すようになったら、ここで
#    数えるのをやめる。
#
# Usage / 使い方:
#   bash ~/.claude/skills/wt/quorum_review.sh [--retry] pr <PR number> <directory>
#   bash ~/.claude/skills/wt/quorum_review.sh plan <brief file> <JSON file>
#   Run it inside the repository. For a PR, `copilot-quorum review --pr <n>` is
#   called without --focus, so that the reviewers do not receive the author's
#   own view. For a plan, the brief goes to the review's stdin with one fixed
#   --focus sentence (review has no input made for plans, so this is a trial).
#   --retry only matters for a PR: it calls again after a failed call. A
#   usable JSON is reused with --retry too.
#   Without waiting for a lock, one call ends within QUORUM_REVIEW_TIMEOUT + 10
#   + 2 x QUORUM_REVIEW_GH_TIMEOUT seconds: 550 by default. Give the call at
#   least that long (the Bash tool: timeout 600000). A call that is stopped
#   from outside leaves neither a JSON nor a marker, so the next one pays again.
#   リポジトリの中で呼ぶ。PR では `copilot-quorum review --pr <n>` を --focus
#   なしで呼ぶ(実装した側の見立てを審査する側に渡さないため)。計画では、
#   指示書を review の標準入力に流し、決まった 1 文だけを --focus に渡す
#   (review には計画を渡す専用の口が無いので、これは試しである)。--retry は
#   PR のときだけ意味を持ち、失敗した呼び出しの後に呼び直す。使える JSON が
#   在れば、--retry を付けても再利用する。
#   排他を待たなければ、1 回の呼び出しは QUORUM_REVIEW_TIMEOUT + 10 +
#   2 x QUORUM_REVIEW_GH_TIMEOUT 秒(既定で 550 秒)の内に終わる。呼ぶ側は、
#   それより長く待つ(Bash ツールなら timeout 600000)。外から止められた
#   呼び出しは JSON も印も残さないので、次の呼び出しがもう一度費用を払う。
#
# Environment / 環境変数:
#   QUORUM_REVIEW_TIMEOUT       seconds one review may take before it is
#                               stopped (default 420, at least 1). The default
#                               keeps a whole call under the 600 seconds a
#                               foreground Bash tool call may take.
#                               審査を打ち切るまでの秒数。既定は、1 回の
#                               呼び出しの全体が、Bash ツールの前面の呼び出し
#                               の上限 600 秒に収まる値である
#   QUORUM_REVIEW_GH_TIMEOUT    seconds one gh call may take (default 60, at
#                               least 1)
#                               gh の 1 回の呼び出しを打ち切るまでの秒数
#   QUORUM_REVIEW_LOCK_TIMEOUT  seconds to wait for the lock of the PR
#                               (default QUORUM_REVIEW_TIMEOUT + 120, at
#                               least 0)
#                               PR の排他を待つ秒数
#   QUORUM_REVIEW_ALLOW         the allow list file
#                               (default ~/.claude/quorum_allow)
#                               許可の一覧のファイル
#
# Output / 出力 (stdout):
#   The end of stdout is always these lines, in this order:
#     reason: <text>      zero or more lines: why the result is what it is
#     meaning: <text>     what the result means, a fixed sentence per result
#     votes: <model>=<verdict> ...   the votes that were read, or "votes: -"
#     result=<result> configured=<n> cast=<n> approve=<n> reject=<n> errors=<n> exit=<code> cached=<0|1> head=<sha> json=<path>
#   exit= is the exit code of the review (0 approved, 1 rejected, 2 failed,
#   124 or 137 stopped by the timeout), or "-" when it was not called. head=
#   is the full head commit of the PR, or "-". json= is the saved or reused
#   file, or "-"; it is the last field, so it runs to the end of the line.
#   stdout の終わりは、いつも上の行がこの順で並ぶ。reason: は 0 行以上で、結果
#   の理由。meaning: は結果の意味で、結果ごとに決まった文。votes: は読めた票で、
#   無ければ "votes: -"。exit= は review の終了コード(0 が承認、1 が否認、2 が
#   実行の失敗、124 か 137 が時間切れ)で、呼ばなかったときは "-"。head= は PR の
#   先頭のコミットの完全な sha か "-"。json= は保存したか再利用したファイルか
#   "-" で、最後の欄なので行末までがパスである。
#
# Results / 結果:
#   | result       | meaning / 意味                                          |
#   |--------------|---------------------------------------------------------|
#   | approved     | every configured vote was cast; the JSON says approved  |
#   |              | 設定した票が全部数えられ、JSON が承認                   |
#   | rejected     | every configured vote was cast; the JSON says rejected  |
#   |              | 設定した票が全部数えられ、JSON が否認                   |
#   | no_quorum    | fewer votes were cast than configured, or none          |
#   |              | 数えられた票が設定した票の数より少ないか、0 である      |
#   | unavailable  | the review could not be called or left no usable JSON   |
#   |              | 審査を呼べなかったか、使える JSON が残らなかった        |
#   | not_allowed  | the repository is not allowed; the review was not called|
#   |              | 許可されていないリポジトリなので、審査を呼ばなかった    |
#   | head_changed | the PR's head moved during the review; nothing was saved|
#   |              | 審査の間に PR の先頭が動いたので、何も保存しなかった    |
#
# Exit codes / 終了コード:
#   0  a result line was printed, whatever the result is (never a gate)
#      結果の行を出した。結果が何であっても 0(関門にしない)
#   2  the script could not run: wrong arguments or settings (no result line)
#      スクリプトが動けない。引数か設定の誤り(結果の行なし)
set -euo pipefail

# Only a mistake of the caller ends without a result line. Whatever goes wrong
# later becomes a result with a reason, so that it is reported and not lost.
# 結果の行なしで終わるのは、呼ぶ側の誤りだけ。その後の失敗は、黙って消えない
# ように、どれも理由つきの結果にする。
die() {
  echo "quorum_review.sh: $*" >&2
  exit 2
}

# The one sentence given to --focus for a plan / 計画のときに --focus に渡す決まった 1 文
readonly plan_focus='入力は差分ではなく、作業の計画(指示書)である。計画の抜け・矛盾・危険な手順を指摘する'

# 1. Arguments / 引数
readonly usage='usage: quorum_review.sh [--retry] pr <PR number> <directory> | plan <brief file> <JSON file> (see --help)'
retry=0
args=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h | --help)
      sed -n '2,/^set -euo pipefail$/p' "${BASH_SOURCE[0]}" | sed '$d'
      exit 0
      ;;
    --retry)
      retry=1
      ;;
    -*)
      die "unknown option: $1"
      ;;
    *)
      args+=("$1")
      ;;
  esac
  shift
done
[ "${#args[@]}" -eq 3 ] || die "$usage"
mode="${args[0]}"
pr='' plan='' out_dir='' target=''
case "$mode" in
  pr)
    pr="${args[1]}"
    [[ "$pr" =~ ^[1-9][0-9]{0,8}$ ]] || die "the PR number must be a positive integer, got '$pr'"
    out_dir="${args[2]}"
    [ -n "$out_dir" ] || die "the directory for the JSON must not be empty"
    ;;
  plan)
    plan="${args[1]}"
    { [ -f "$plan" ] && [ -r "$plan" ]; } || die "the brief file cannot be read: $plan"
    [ -s "$plan" ] || die "the brief file is empty: $plan"
    target="${args[2]}"
    [ -n "$target" ] || die "the JSON file must not be empty"
    [ ! -d "$target" ] || die "the JSON file is a directory: $target"
    out_dir="$(dirname -- "$target")"
    ;;
  *)
    die "$usage"
    ;;
esac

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
review_timeout='' gh_timeout='' lock_timeout=''
setting review_timeout QUORUM_REVIEW_TIMEOUT 420 1
setting gh_timeout QUORUM_REVIEW_GH_TIMEOUT 60 1
setting lock_timeout QUORUM_REVIEW_LOCK_TIMEOUT "$((review_timeout + 120))" 0
allow_file="${QUORUM_REVIEW_ALLOW:-${HOME:-}/.claude/quorum_allow}"

# 3. The result line / 結果の行
configured=0 cast=0 approve=0 reject=0 errors=0
review_exit='-' cached=0 head_sha='-' json_out='-'
votes_line='votes: -'
approved_flag=''
reasons=()
work='' tmp_json='' marker=''
trap '[ -z "$work" ] || rm -rf "$work"; [ -z "$tmp_json" ] || rm -f "$tmp_json"' EXIT

# reason <text>: one more reason: line, kept on one line / reason: の行を 1 つ足す
reason() {
  local text="$*"
  text="${text//$'\n'/ }"
  text="${text//$'\r'/ }"
  text="${text//$'\t'/ }"
  reasons+=("$text")
}

# The meaning of each result, a fixed sentence / 結果ごとの意味。決まった文
meaning() {
  case "$1" in
    approved) echo '合議は成立し、承認だった。関門には使わない' ;;
    rejected) echo '合議は成立し、否認だった。関門には使わない(関所も worker の起動も止めない)。票の内訳を決定者に見せる' ;;
    no_quorum) echo '合議は不成立。数えられた票が設定した票の数より少ない。関門には使わない' ;;
    unavailable) echo '合議を呼べなかった。理由は reason: の行に在る。関門には使わない' ;;
    not_allowed) echo '未許可。このリポジトリでは合議を呼ばなかった。理由は reason: の行に在る。関門には使わない' ;;
    head_changed) echo '審査の間に PR の先頭のコミットが動いたので、結果を捨てた。関門には使わない。新しいコミットについて呼び直せる' ;;
  esac
}

# finish <result>: prints the end of stdout and exits 0
# finish <result>: stdout の終わりの行を出して、終了コード 0 で終わる
finish() {
  local line
  for line in ${reasons[@]+"${reasons[@]}"}; do
    printf 'reason: %s\n' "$line"
  done
  printf 'meaning: %s\n' "$(meaning "$1")"
  printf '%s\n' "$votes_line"
  printf 'result=%s configured=%d cast=%d approve=%d reject=%d errors=%d exit=%s cached=%d head=%s json=%s\n' \
    "$1" "$configured" "$cast" "$approve" "$reject" "$errors" "$review_exit" "$cached" "$head_sha" "$json_out"
  exit 0
}

# need <command...>: a missing command is a result, not a crash
# need <command...>: コマンドが無いことも、落ちずに結果として返す
need() {
  local cmd
  for cmd in "$@"; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      reason "${cmd} が PATH に無い"
      finish unavailable
    fi
  done
}

# last_line <file>: the last non-empty line, at most 200 characters
# last_line <file>: 空でない最後の行の、先頭 200 字
last_line() {
  local text
  text="$(grep -v '^[[:space:]]*$' "$1" 2>/dev/null | tail -n 1 | cut -c1-200)" || true
  printf '%s' "$text"
}

# 4. Allowed repositories / 送ってよいリポジトリ
need git
repo_root=''
if top="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$top" ]; then
  # A linked worktree is listed by the root of its main checkout, as
  # close_gate.sh resolves it. / linked worktree は本体のルートで照らす
  # (close_gate.sh と同じ求め方)。
  common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=''
  if [ "$(basename -- "$common")" = .git ]; then
    repo_root="$(dirname -- "$common")"
  else
    repo_root="$top"
  fi
fi

# listed: the repository root is a line of the allow list / ルートが一覧の行に在る
listed() {
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    case "$line" in
      '' | '#'*) continue ;;
    esac
    [ "$line" = / ] || line="${line%/}"
    if [ "$line" = "$repo_root" ]; then
      return 0
    fi
  done <"$allow_file"
  return 1
}

if [ -z "$repo_root" ]; then
  reason 'リポジトリのルートを求められない(git のリポジトリの中で呼ぶ)'
  finish not_allowed
fi
if ! { [ -f "$allow_file" ] && [ -r "$allow_file" ]; }; then
  reason "許可の一覧のファイル ${allow_file} が無いか、読めない"
  finish not_allowed
fi
if ! listed; then
  reason "リポジトリ ${repo_root} は、許可の一覧 ${allow_file} に無い"
  finish not_allowed
fi
if [ -n "${GH_REPO:-}" ]; then
  reason 'GH_REPO が設定されているので、gh が読むリポジトリが、許可を確かめたリポジトリと同じか決まらない'
  finish not_allowed
fi

# 5. Tools and places / 道具と置き場
need jq timeout flock mktemp
[ "$mode" != pr ] || need gh
if ! work="$(mktemp -d 2>/dev/null)"; then
  work=''
  reason '作業用のディレクトリを作れない(mktemp -d の失敗)'
  finish unavailable
fi
if ! { mkdir -p -- "$out_dir" 2>/dev/null && abs_dir="$(cd -- "$out_dir" 2>/dev/null && pwd)"; }; then
  reason "JSON を置くディレクトリ ${out_dir} を作れないか、入れない"
  finish unavailable
fi
out_dir="$abs_dir"
[ "$mode" != plan ] || target="$out_dir/$(basename -- "$target")"

# 6. Reading a result / 結果を読む
# Both filters read the file slurped, so that an empty file is "no value" and
# not "nothing wrong": jq prints nothing and exits 0 on empty input.
# どちらのフィルタも、ファイルを -s でまとめて読む。jq は空の入力に何も出さず
# 終了コード 0 で終わるので、空のファイルを「問題なし」と読まないためである。
# $pr is a jq variable (--arg pr), so it must stay unexpanded by the shell.
# $pr は jq の変数(--arg pr)なので、シェルに展開させない。
# shellcheck disable=SC2016
readonly shape_filter='
if length != 1 then "JSON の値が 1 つでない(\(length) 個)"
else .[0]
  | if type != "object" then "一番上の値がオブジェクトでない"
    elif .type != "quorum_result" then "type が quorum_result でない"
    elif (.votes | type) != "array" then "votes が配列でない"
    elif (.approved | type) != "boolean" then "approved が真偽値でない"
    elif $pr != "" and ((.target | type) != "object" or (.target.pr | tostring) != $pr)
      then "target.pr が PR 番号 \($pr) と合わない"
    else "" end
end'
# The last line is a sentinel, so that empty fields before it survive $(...)
# 最後の行は番兵。その前の空の欄が $(...) で消えないようにする
readonly tally_filter='
def verdict: if type == "object" then .verdict else null end;
def word: if type == "string" then gsub("\\s+"; "_") else tojson end;
.[0]
| (.votes | length),
  ([.votes[] | select(verdict == "approve")] | length),
  ([.votes[] | select(verdict == "reject")] | length),
  .approved,
  ([.votes[] | verdict | select(. != "approve" and . != "reject" and . != "model_error") | word]
    | unique | join(" ")),
  ([.votes[] | if type == "object" then "\(.model // "?" | word)=\(.verdict // "?" | word)" else "?=?" end]
    | join(" ")),
  "end"'

# shape_problem <file>: prints why the file is not a usable result, or nothing
# shape_problem <file>: 使える結果でない理由を出す。使えるなら何も出さない
shape_problem() {
  jq -r -s --arg pr "$pr" "$shape_filter" "$1" 2>/dev/null || echo 'JSON として読めない'
}

# tally <file>: sets the counts and the votes line from a usable file
# tally <file>: 使えるファイルから、票の数と votes: の行を決める
tally() {
  local out unknown
  local -a field
  out="$(jq -r -s "$tally_filter" "$1" 2>/dev/null)" || return 1
  mapfile -t field <<<"$out"
  [ "${#field[@]}" -eq 7 ] || return 1
  [[ "${field[0]}" =~ ^[0-9]+$ && "${field[1]}" =~ ^[0-9]+$ && "${field[2]}" =~ ^[0-9]+$ ]] || return 1
  configured="${field[0]}"
  approve="${field[1]}"
  reject="${field[2]}"
  approved_flag="${field[3]}"
  unknown="${field[4]}"
  [ -z "${field[5]}" ] || votes_line="votes: ${field[5]}"
  cast=$((approve + reject))
  errors=$((configured - cast))
  if [ -n "$unknown" ]; then
    reason "approve・reject・model_error のどれでもない verdict の票は、数えられた票に入れず errors に数えた: ${unknown}"
  fi
}

# judge: finishes with the result that the counts give
# judge: 票の数から結果を決めて終わる
judge() {
  if [ "$configured" -eq 0 ]; then
    reason 'votes が空で、数えられた票が無い'
    finish no_quorum
  fi
  if [ "$cast" -lt "$configured" ]; then
    reason "数えられた票は ${cast} で、設定した票の数 ${configured} に足りない(数えられなかった票は ${errors})"
    finish no_quorum
  fi
  if [ "$approved_flag" = true ]; then
    finish approved
  fi
  finish rejected
}

# 7. The head commit of the PR / PR の先頭のコミット
# head_of_pr: prints the head commit, or leaves the reason in $work/gh.err
# head_of_pr: 先頭のコミットを出す。失敗の理由は $work/gh.err に残す
head_of_pr() {
  local out
  out="$(timeout -k 5 "$gh_timeout" gh pr view "$pr" --json headRefOid --jq .headRefOid 2>"$work/gh.err")" || return 1
  if ! [[ "$out" =~ ^[0-9a-f]{40,64}$ ]]; then
    echo 'headRefOid がコミットの形でない' >"$work/gh.err"
    return 1
  fi
  printf '%s' "$out"
}

before=''
if [ "$mode" = pr ]; then
  if ! before="$(head_of_pr)"; then
    reason "gh pr view ${pr} が失敗した: $(last_line "$work/gh.err")"
    finish unavailable
  fi
  head_sha="$before"
  target="$out_dir/quorum-pr${pr}-${before}.json"
  marker="$target.failed"
fi

# 8. Lock, then reuse / 排他してから、再利用を確かめる
# One lock per PR, so that calls for other PRs in the same directory do not
# wait for each other. A plan takes no lock, which also keeps lock files out of
# the directory the plan's JSON goes to.
# 排他は PR ごとに 1 つ。同じディレクトリのほかの PR の呼び出しを待たせない。
# 計画は排他を掛けない。計画の JSON を置くディレクトリに lock のファイルを
# 残さないためでもある。
lock_fd=''
if [ "$mode" = pr ]; then
  lock="$out_dir/quorum-pr${pr}.lock"
  if ! : 2>/dev/null >>"$lock"; then
    reason "排他のファイル ${lock} を作れない"
    finish unavailable
  fi
  exec {lock_fd}>>"$lock"
  if ! flock -w "$lock_timeout" "$lock_fd"; then
    reason "PR ${pr} の排他(flock)を ${lock_timeout} 秒待っても取れなかった"
    finish unavailable
  fi
fi

if [ -e "$target" ]; then
  why="$(shape_problem "$target")"
  if [ -z "$why" ] && ! tally "$target"; then
    why='票を数えられない'
  fi
  if [ -z "$why" ]; then
    cached=1
    json_out="$target"
    judge
  fi
  reason "在ったファイル ${target} は再利用しない: ${why}"
fi

if [ -n "$marker" ] && [ -e "$marker" ]; then
  if [ "$retry" = 1 ]; then
    rm -f -- "$marker"
  else
    cached=1
    reason "前の呼び出しが失敗している: $(last_line "$marker")"
    reason '呼び直すときは --retry を付ける'
    finish unavailable
  fi
fi

# 9. The review / 審査
need copilot-quorum

# failed <text>: a started review left no usable JSON
# failed <text>: 始めた審査から、使える JSON が残らなかった
failed() {
  reason "$1"
  if [ -n "$marker" ]; then
    printf '%s\n' "${reasons[-1]}" >"$marker" 2>/dev/null || reason "失敗の印 ${marker} を書けなかった"
  fi
  finish unavailable
}

# The review does not inherit the lock: a process it leaves behind must not
# keep the PR locked.
# review には排他を渡さない。review が残したプロセスが、PR の排他を握り続け
# ないようにする。
code=0
if [ "$mode" = pr ]; then
  timeout -k 10 "$review_timeout" copilot-quorum review --pr "$pr" --output json \
    </dev/null >"$work/out" 2>"$work/err" {lock_fd}>&- || code=$?
else
  timeout -k 10 "$review_timeout" copilot-quorum review --focus "$plan_focus" --output json \
    <"$plan" >"$work/out" 2>"$work/err" || code=$?
fi
review_exit="$code"

case "$code" in
  0 | 1) ;;
  124 | 137)
    failed "copilot-quorum review が ${review_timeout} 秒で終わらなかった(時間切れ)"
    ;;
  2)
    failed "copilot-quorum review が実行の失敗(終了コード 2)で終わった: $(last_line "$work/err")"
    ;;
  *)
    failed "copilot-quorum review が想定外の終了コード ${code} で終わった: $(last_line "$work/err")"
    ;;
esac

why="$(shape_problem "$work/out")"
[ -z "$why" ] || failed "copilot-quorum review の stdout を結果として読めない: ${why}"

if [ "$mode" = pr ]; then
  if ! after="$(head_of_pr)"; then
    failed "審査の後の gh pr view ${pr} が失敗した: $(last_line "$work/gh.err")"
  fi
  if [ "$after" != "$before" ]; then
    head_sha="$after"
    reason "審査の間に、PR の先頭のコミットが ${before} から ${after} に動いた"
    finish head_changed
  fi
fi

tally "$work/out" || failed 'copilot-quorum review の結果から票を数えられない'
if { [ "$code" = 0 ] && [ "$approved_flag" != true ]; } || { [ "$code" = 1 ] && [ "$approved_flag" != false ]; }; then
  reason "review の終了コード(${code})と JSON の approved(${approved_flag})が食い違う。結果は JSON の approved に従った"
fi

# 10. Save / 保存
# Written next to the final name first, then renamed, so that a reader never
# sees a half-written file. / 最後の名前の隣に書いてから名前を変えるので、
# 読む側が書きかけのファイルを見ることは無い。
if tmp_json="$(mktemp "$out_dir/.quorum_review.XXXXXX" 2>/dev/null)" \
  && cp -- "$work/out" "$tmp_json" 2>/dev/null \
  && mv -f -- "$tmp_json" "$target" 2>/dev/null; then
  tmp_json=''
  json_out="$target"
  [ -z "$marker" ] || rm -f -- "$marker"
else
  reason "結果を ${target} に保存できなかった(次の呼び出しは、審査を呼び直す)"
fi
judge
