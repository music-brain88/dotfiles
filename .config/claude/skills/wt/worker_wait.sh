#!/usr/bin/env bash
# Wait for a letter from a /wt worker / /wt の worker の手紙の待ち受け
#
# The commander starts this with run_in_background after an instruction or an
# answer to a worker, unless one for that worker still runs, and reads the last
# stdout line when it ends. A plain
# `herdr agent wait` ends as soon as the worker rests, and a worker also rests
# while it waits for CI, so letters that came later went unnoticed (#958). This
# script keeps waiting across such rests until a letter is in the mailbox.
# 司令塔が、worker に指示か回答を送った後に run_in_background で呼び(その worker の
# ものが動いていれば使い続ける)、終わったら stdout の最後の 1 行を読む。
# `herdr agent wait` だけの待ち受けは worker が休むと
# 終わる。worker は CI を待つ間も休むので、その後に届く手紙に気づけなかった
# (#958)。このスクリプトは、その休みをまたいで、手紙が届くまで待つ。
#
# One round / 1 回の流れ:
#   1. read the worker's herdr state / worker の herdr の状態を読む
#   2. read the mailbox / 郵便受けを読む
#   3. end, or sleep in `herdr agent wait` until the state changes
#      終わるか、状態が変わるまで `herdr agent wait` で眠る
# The state is read before the mailbox on purpose. A worker posts its letter
# and then rests, so once a rest is seen, the letter is already there. In the
# other order, a letter posted between the two reads would be missed.
# 状態を郵便受けより先に読むのは、わざとである。worker は手紙を置いてから休むので、
# 休んだ状態を見た後なら、手紙はもう在る。逆の順では、2 つの読み取りの間に置かれた
# 手紙を見落とす。
#
# herdr reports no event for a letter, and a worker may keep working after it
# posted one. So one sleep lasts at most WORKER_WAIT_MAIL_INTERVAL, which is
# also the longest time a letter can go unnoticed.
# 手紙が届いても herdr の状態は変わらず、worker は手紙を置いた後も働き続けることが
# ある。そのため、1 回の眠りは WORKER_WAIT_MAIL_INTERVAL までにする。これが、手紙に
# 気づくまでの時間の上限になる。
#
# Usage / 使い方:
#   bash ~/.claude/skills/wt/worker_wait.sh <agent> [<sender>]
#   <agent>   the worker's herdr name (or its pane ID when it has no name)
#             worker の herdr の名前(名前が無ければ pane ID)
#   <sender>  the sender written into the worker's brief (W-128); needed only
#             when it differs from <agent>
#             作業指示に埋めた差出人(W-128)。<agent> と違うときだけ渡す
#   The mailbox is that of the main checkout of the repository the worker runs
#   in (herdr's cwd, or foreground_cwd when that is not in git); the current
#   directory of the caller is never used. A worker that is gone before its
#   directory was seen ends the wait without reading a mailbox.
#   郵便受けは、worker の居るリポジトリの main のチェックアウトのものを読む(herdr の
#   cwd。それが git の外なら foreground_cwd)。呼ぶ側の今のディレクトリは使わない。
#   居場所が分かる前に居なくなった worker では、郵便受けを
#   読まずに終わる。
#
# Environment / 環境変数 (whole numbers of seconds unless noted / 断りが無ければ整数の秒):
#   WORKER_WAIT_TIMEOUT         the whole wait (default 21600, at least 1)
#                               待ち受け全体を打ち切るまで
#   WORKER_WAIT_MAIL_INTERVAL   the longest sleep before the mailbox is read
#                               again (default 300, at least 1)
#                               郵便受けを読み直すまでの、1 回の眠りの上限
#   WORKER_WAIT_REST_GRACE      how long the worker may rest without a letter;
#                               keep it longer than a CI run (default 1500, at
#                               least 1)
#                               手紙が無いまま休んでいてよい時間。CI の待ちより
#                               長くする
#   WORKER_WAIT_RETRY_INTERVAL  the pause after a herdr error (default 30, at
#                               least 1) / herdr の誤りの後に空ける時間
#   WORKER_WAIT_RETRIES         herdr errors in a row before giving up, a
#                               number (default 5, at least 0)
#                               herdr の誤りが続いたときに取り直す回数の上限
#   WORKER_WAIT_MAIL            claude_mail.sh to call, mainly for tests
#                               代わりに呼ぶ claude_mail.sh(主にテスト用)
#
# Output / 出力:
#   stdout: the letters as claude_mail.sh printed them (with their ack
#           commands) or one line of advice, and then, as the last line:
#           手紙(claude_mail.sh の行のまま。ack のコマンド付き)か、次の一手の案内を
#           出し、最後の 1 行に結果を出す:
#     result=<mail|blocked|gone|timeout|herdr_error|no_mail> agent=<agent> status=<herdr state> letters=<n> waited=<seconds>
#   stderr: why the script cannot run / スクリプトが動けない理由
#
# Exit codes / 終了コード:
#   0  mail         a letter from the worker is in the mailbox / 手紙が在る
#   1  blocked      the worker waits for an approval or a choice
#                   worker が承認か選択を待っている
#   2  the script cannot run (wrong argument, missing command, a worker outside
#      a git repository); no result line
#      スクリプトが動けない(引数の誤り・コマンドが無い・worker の居場所が git の
#      外)。結果の行は出ない
#   3  gone         herdr no longer lists the worker / worker が herdr に居ない
#   4  timeout      WORKER_WAIT_TIMEOUT ran out / 全体の時間切れ
#   5  herdr_error  herdr kept failing / herdr の誤りが続いた
#   6  no_mail      the worker rested for WORKER_WAIT_REST_GRACE without a
#                   letter (its post may have failed)
#                   手紙が無いまま休み続けた(post に失敗したのかもしれない)
set -euo pipefail

die() {
  echo "worker_wait.sh: $*" >&2
  exit 2
}

# 1. Arguments and settings / 引数と設定
case "${1:-}" in
  -h | --help)
    sed -n '2,/^set -euo pipefail$/p' "${BASH_SOURCE[0]}" | sed '$d'
    exit 0
    ;;
esac
[ "$#" -ge 1 ] && [ "$#" -le 2 ] || die "usage: worker_wait.sh <agent> [<sender>] (see --help)"
agent="$1"
sender="${2:-$1}"
[[ "$agent" =~ ^[A-Za-z0-9][A-Za-z0-9._:-]*$ ]] || die "not a herdr name or pane ID: '$agent'"
# The same letters claude_mail.sh accepts in a sender, so a pane ID stops here
# claude_mail.sh が差出人に受ける文字と同じ。pane ID だけを渡した呼び出しはここで止まる
[[ "$sender" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] \
  || die "not a sender name: '$sender' (a worker without a herdr name needs <sender>, see --help)"

# setting <variable> <environment name> <default> <minimum>
setting() {
  local value="${!2:-$3}"
  if ! [[ "$value" =~ ^[0-9]{1,9}$ ]] || [ "$((10#$value))" -lt "$4" ]; then
    die "$2 must be a whole number of at least $4, got '$value'"
  fi
  printf -v "$1" '%d' "$((10#$value))"
}
# Declared here, since setting assigns them by name / setting が名前で代入するので、ここで宣言する
total_timeout='' mail_interval='' rest_grace='' retry_interval='' retries=''
setting total_timeout WORKER_WAIT_TIMEOUT 21600 1
setting mail_interval WORKER_WAIT_MAIL_INTERVAL 300 1
setting rest_grace WORKER_WAIT_REST_GRACE 1500 1
setting retry_interval WORKER_WAIT_RETRY_INTERVAL 30 1
setting retries WORKER_WAIT_RETRIES 5 0

for cmd in herdr jq git date sleep mktemp timeout; do
  command -v "$cmd" >/dev/null 2>&1 || die "$cmd is not found on PATH"
done
mail_sh="${WORKER_WAIT_MAIL:-$(dirname "${BASH_SOURCE[0]}")/../../scripts/claude_mail.sh}"
[ -r "$mail_sh" ] || die "cannot read $mail_sh"

work="$(mktemp -d)" || die "mktemp -d failed"
trap 'rm -rf "$work"' EXIT

# clock: the current time in seconds / 現在の時刻(秒)
tick() {
  clock="$(date +%s 2>/dev/null)" || clock=''
  [[ "$clock" =~ ^[0-9]+$ ]] || die "date +%s did not give the time"
}

# 2. herdr
# Seconds a herdr call may take beyond its own --timeout / herdr の呼び出しに、自身の --timeout の外側で許す秒数
readonly call_margin=15
herdr_problem=''

# herdr_call <seconds> <arguments...>: stdout goes to $work/herdr.out.
# Returns 0, or 1 with the error code in herdr_code. herdr exits 1 for a
# timeout and for a missing agent alike; only the code in its JSON tells.
# stdout は $work/herdr.out に入る。失敗したら 1 を返し、herdr_code に誤りの種類を
# 入れる。herdr は時間切れでも agent が居なくても 1 で終わり、JSON の code でしか
# 見分けられない。
herdr_call() {
  local limit="$1" rc=0
  shift
  herdr_code=''
  timeout "$limit" herdr "$@" >"$work/herdr.out" 2>"$work/herdr.err" </dev/null || rc=$?
  [ "$rc" -ne 0 ] || return 0
  herdr_code="$(jq -r '.error.code // empty' "$work/herdr.err" 2>/dev/null)" || herdr_code=''
  herdr_problem="${herdr_code:-exit $rc}"
  return 1
}

# read_agent: sets state to a herdr state, gone or error, and agent_dirs to the
# directories to look for the repository in: where its pane was opened, then
# where it runs now. /wt opens the pane in the worktree. The place it runs now
# comes second because it follows any command of the worker, and one in another
# repository would lead to the mailbox of that repository for good.
# state を herdr の状態か gone か error にし、agent_dirs に、リポジトリを探す場所を
# 入れる。pane を開いた場所、worker がいま居る場所の順である。/wt は pane を worktree で
# 開く。いま居る場所を後にするのは、worker が動かしているコマンドの場所が返るためである。
# それが別のリポジトリだと、その郵便受けを読み続けることになる。
state=''
agent_dirs=()
read_agent() {
  if herdr_call "$call_margin" agent get "$agent"; then
    state="$(jq -r '.result.agent.agent_status // empty' "$work/herdr.out" 2>/dev/null)" || state=''
    mapfile -t agent_dirs < <(jq -r '.result.agent | (.cwd, .foreground_cwd) | strings | select(. != "")' "$work/herdr.out" 2>/dev/null)
    if [ -z "$state" ]; then
      state=error
      herdr_problem='agent get gave no agent_status'
    fi
  elif [ "$herdr_code" = agent_not_found ]; then
    state=gone
  else
    state=error
  fi
}

# count_error: one more herdr error in a row; ends the wait when there are too
# many. The pause keeps a failing herdr from being called in a tight loop, and
# ends with the whole wait.
# herdr の誤りを 1 つ数え、続きすぎたら終わる。間を空けるのは、失敗し続ける herdr を
# 休みなく呼ばないためである。間は、待ち受け全体の期限で切る。
errors=0
count_error() {
  errors=$((errors + 1))
  if [ "$errors" -gt "$retries" ]; then
    echo "herdr の誤りが続いた: $herdr_problem。herdr agent get $agent で、herdr が答えることと、worker がまだ居て待つ必要が在ることを確かめてから、同じ待ち受けを流し直す"
    finish herdr_error 5
  fi
  tick
  [ "$clock" -ge "$deadline" ] || sleep "$(shortest "$retry_interval" "$((deadline - clock))")"
}

# sleep_until_change <seconds> [--until <state>...]
# Returns 0 when the worker reached a state, 1 otherwise.
# When herdr says that the worker is gone, the next round reads the state and the
# last letter at once. Should `agent get` still find it and the same answer come
# again, it is counted as an error, or the rounds would spin without a pause.
# worker が待っていた状態になれば 0、そうでなければ 1 を返す。worker が居ないと herdr が
# 返したら、すぐ次の周回で状態と最後の手紙を読む。agent get では見つかるのに同じ答えが
# 続くときは、誤りとして数える。数えないと、間を空けずに周回し続ける。
lost=''
sleep_until_change() {
  local seconds="$1"
  shift
  if herdr_call "$((seconds + call_margin))" agent wait "$agent" "$@" --timeout "$((seconds * 1000))"; then
    errors=0 lost=''
    return 0
  fi
  case "$herdr_code:$lost" in
    timeout:*) errors=0 lost='' ;;
    agent_not_found: | agent_not_running:) lost=1 ;;
    *) count_error ;;
  esac
  return 1
}

# 3. The mailbox / 郵便受け
# `claude_mail.sh list` without --to reads the project of its directory and
# prints nothing in a linked worktree, so it must run in the main checkout.
# `claude_mail.sh list` は、--to が無ければ今のディレクトリのプロジェクトを読み、
# linked worktree の中では何も出さない。そのため main のチェックアウトで動かす。
main_checkout() {
  local list
  list="$(git -C "$1" worktree list --porcelain 2>/dev/null)" || return 1
  list="${list%%$'\n'*}"
  [ -d "${list#worktree }" ] || return 1
  printf '%s' "${list#worktree }"
}

main_root=''
mail_problem=''
letters=()
read_mail() {
  local line head dir rc=0
  letters=()
  mail_problem=''
  if [ -z "$main_root" ]; then
    # Only a worker herdr lists has a directory. While herdr fails, try the next
    # round; when the worker is gone, there is no mailbox to read. The caller's
    # directory is no substitute: its project may hold a letter of the same sender.
    # 居場所が分かるのは、herdr に居る worker だけである。herdr が失敗している間は次の
    # 回に回し、worker が居なければ、読む郵便受けは無い。呼ぶ側のディレクトリで代えない。
    # 別のプロジェクトに、同じ差出人の手紙が在りうる。
    case "$state" in error | gone) return 0 ;; esac
    [ "${#agent_dirs[@]}" -gt 0 ] || die "herdr gave no directory for $agent, so its mailbox is unknown"
    for dir in "${agent_dirs[@]}"; do
      ! main_root="$(main_checkout "$dir")" || break
    done
    [ -n "$main_root" ] || die "the directory of $agent is not in a git repository: ${agent_dirs[*]}"
  fi
  # list ends with 0 even when it could not read; the reason is on stderr
  # list は読めなかったときも 0 で終わる。理由は stderr に出る
  (cd "$main_root" && timeout 30 bash "$mail_sh" list --no-sync --kind consult,report) \
    >"$work/mail.out" 2>"$work/mail.err" </dev/null || rc=$?
  IFS= read -r mail_problem <"$work/mail.err" || true
  [ "$rc" -eq 0 ] || [ -n "$mail_problem" ] || mail_problem="claude_mail.sh list が終了コード $rc で終わった"
  while IFS= read -r line; do
    # Only the fixed fields before the subject: a subject may quote anything
    # 用件より前の決まった欄だけを見る。用件には何でも書ける
    head="${line%% 用件=*} "
    [[ "$head" != *" 差出人=$sender "* ]] || letters+=("$line")
  done <"$work/mail.out"
}

# 4. The wait / 待ち受け
finish() {
  tick
  [ -z "$mail_problem" ] || echo "郵便受けを読めなかった: $mail_problem"
  echo "result=$1 agent=$agent status=$state letters=${#letters[@]} waited=$((clock - started))"
  exit "$2"
}

# shortest <a> <b>...: the smallest of them, at least 1 / いちばん小さい値(1 より小さくしない)
shortest() {
  local value least="$1"
  for value in "$@"; do
    [ "$value" -ge "$least" ] || least="$value"
  done
  [ "$least" -ge 1 ] || least=1
  printf '%d' "$least"
}

tick
started=$clock
deadline=$((clock + total_timeout))
# rest_from: when the rest that still lasts began / いま続いている休みの始まり
rest_from=''
read_hint="herdr agent read $agent --source recent --lines 50"
while :; do
  read_agent
  read_mail
  tick
  if [ "${#letters[@]}" -gt 0 ]; then
    printf '%s\n' "${letters[@]}"
    echo "手紙は要約なので、$read_hint で会話の全文を読む。手紙は、扱い終えたら行末の ack で消す。worker がまだ働いているか、後で動き出すなら、ack の後に同じ待ち受けを流し直す(消さないと、同じ手紙ですぐに終わる)"
    finish mail 0
  fi
  case "$state" in
    gone)
      echo "herdr に $agent が居ない。pane が閉じたのか、名前が違うのかを herdr agent list で確かめる"
      [ -n "$main_root" ] || echo "worker の居場所が 1 度も分からなかったので、郵便受けは読んでいない。手紙が残っているかは、worker のリポジトリの main のチェックアウトで bash ~/.claude/scripts/claude_mail.sh list --no-sync --kind consult,report を実行して確かめる"
      finish gone 3
      ;;
    blocked)
      echo "worker が承認か選択を待っている。代わりに承認せず、決定者に知らせる。解けたら、同じ待ち受けを流し直す"
      finish blocked 1
      ;;
  esac
  if [ "$clock" -ge "$deadline" ]; then
    echo "全体の時間切れになった。worker がまだ働いているなら、同じ待ち受けを流し直す"
    finish timeout 4
  fi
  case "$state" in
    error)
      count_error
      ;;
    working)
      rest_from=''
      sleep_until_change "$(shortest "$mail_interval" "$((deadline - clock))")" || true
      ;;
    *)
      # idle, done or unknown: waiting for CI, for an answer, or finished with a
      # failed post. Only the length of the rest tells them apart.
      # idle・done・unknown。CI の待ち、回答の待ち、post に失敗した完了のどれかで、
      # 休みの長さでしか見分けられない。
      rest_from="${rest_from:-$clock}"
      if [ "$((clock - rest_from))" -ge "$rest_grace" ]; then
        echo "手紙が無いまま $((clock - rest_from)) 秒休んでいる。手紙を置けなかったのかもしれないので、$read_hint で会話を読む"
        finish no_mail 6
      fi
      if sleep_until_change "$(shortest "$mail_interval" "$((rest_from + rest_grace - clock))" "$((deadline - clock))")" \
        --until working --until blocked; then
        # It moved, even if it rests again before the next read / 次に読む前にまた休んでも、動いたことに変わりはない
        rest_from=''
      fi
      ;;
  esac
done
