#!/usr/bin/env bash
# Tests for quorum_review.sh / 合議の審査 quorum_review.sh のテスト
#
# The real copilot-quorum costs money on every call, so these tests must never
# reach it. Shadowing it with a fake first on PATH is not enough: one case
# takes the fake off PATH, and a real one further down PATH would then run.
# Every case therefore runs with a PATH that holds only the fakes and a fixed
# list of real tools, linked one by one into a directory of their own.
# 実物の copilot-quorum は呼ぶたびに利用料がかかるので、このテストは実物に決して
# 届いてはならない。偽物を PATH の先頭に置くだけでは足りない。偽物を PATH から
# 外す場面が在り、そのとき PATH の後ろの実物が動くためである。そこで、各場面は、
# 偽物と、1 つずつリンクした決まった実物の道具だけを持つ PATH で走らせる。
#
# The fake copilot-quorum and the fake gh answer from scenario files. git, jq,
# flock and timeout are the real ones; git works on repositories made here.
# 偽の copilot-quorum と偽の gh は、場面のファイルから答える。git・jq・flock・
# timeout は実物で、git はここで作ったリポジトリだけを触る。
#
# Usage / 使い方: bash .config/claude/skills/wt/tests/quorum_review_test.sh
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
review_sh="$script_dir/../quorum_review.sh"

# The physical path, since git prints repository roots that way
# git がリポジトリのルートを実体のパスで出すので、実体のパスにする
root="$(cd "$(mktemp -d)" && pwd -P)"
# holder: a process this test started and must stop / このテストが起こして、止めるプロセス
holder=''
trap '[ -z "$holder" ] || kill "$holder" 2>/dev/null || true; rm -rf "$root"' EXIT

# ---------------------------------------------------------------------------
# PATH / 道具
# ---------------------------------------------------------------------------
mkdir -p "$root/bin" "$root/qbin" "$root/tools" "$root/tools_nojq"
for tool in bash env git jq timeout flock mktemp sed grep tail head cut tr wc cat cp mv rm mkdir ln chmod \
  cmp sleep dirname basename ls sha256sum; do
  real="$(command -v "$tool")" || real=''
  if [[ "$real" != /* ]]; then
    echo "quorum_review_test.sh: $tool is not found on PATH" >&2
    exit 2
  fi
  ln -s "$real" "$root/tools/$tool"
  [ "$tool" = jq ] || ln -s "$real" "$root/tools_nojq/$tool"
done
with_quorum="$root/bin:$root/qbin:$root/tools"
without_quorum="$root/bin:$root/tools"
without_jq="$root/bin:$root/qbin:$root/tools_nojq"

# ---------------------------------------------------------------------------
# Fakes / 偽のコマンド
# copilot-quorum  logs its arguments to $FAKE_DIR/quorum.calls and its stdin to
#                 $FAKE_DIR/quorum.stdin.<n>. The n-th call answers
#                 $FAKE_SCENARIO/review.<n> when that file exists, else
#                 $FAKE_SCENARIO/review. The first line may be a directive:
#                   !exit <code>   print the rest, then exit with the code
#                   !hang          never answer (the real sleep for 30 seconds)
#                   !sleep <secs>  wait, then print the rest
#                   !linger        leave a process behind, then print the rest
#                 引数を $FAKE_DIR/quorum.calls に、標準入力を
#                 $FAKE_DIR/quorum.stdin.<n> に記録する。n 回目は
#                 $FAKE_SCENARIO/review.<n> があればそれを、無ければ
#                 $FAKE_SCENARIO/review を返す。1 行目は指図にできる。
#                 !exit は残りを出してその終了コードで終わり、!hang は応答せず、
#                 !sleep は待ってから残りを出し、!linger はプロセスを残してから
#                 残りを出す。
# gh              answers only `gh pr view 12 --json headRefOid --jq .headRefOid`
#                 from $FAKE_SCENARIO/head.<n> or $FAKE_SCENARIO/head. A first
#                 line "!err <message>" writes the message to stderr and exits 1.
#                 上の 1 つの呼び出しにだけ答える。1 行目が "!err <message>" なら、
#                 message を stderr に書いて終了コード 1 で終わる。
# ---------------------------------------------------------------------------
cat >"$root/qbin/copilot-quorum" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$FAKE_DIR/quorum.calls"
n="$(wc -l <"$FAKE_DIR/quorum.calls" | tr -d ' ')"
cat >"$FAKE_DIR/quorum.stdin.$n"
[ "${1:-}" = review ] || { echo "fake copilot-quorum: unexpected command: $*" >&2; exit 99; }
file="$FAKE_SCENARIO/review.$n"
[ -e "$file" ] || file="$FAKE_SCENARIO/review"
[ -e "$file" ] || { echo "fake copilot-quorum: no answer for call $n" >&2; exit 99; }
first="$(head -n 1 "$file")"
case "$first" in
  '!hang')
    # exec, so that timeout stops the process that holds the pipes
    # timeout がパイプを握っているプロセスそのものを止められるように exec する
    exec sleep 30
    ;;
  '!exit '*)
    tail -n +2 "$file"
    echo "fake copilot-quorum: exit ${first#!exit }" >&2
    exit "${first#!exit }"
    ;;
  '!sleep '*)
    sleep "${first#!sleep }"
    tail -n +2 "$file"
    ;;
  '!linger')
    sleep 5 </dev/null >/dev/null 2>&1 &
    echo "$!" >"$FAKE_DIR/linger.pid"
    tail -n +2 "$file"
    ;;
  *)
    cat "$file"
    ;;
esac
EOF
cat >"$root/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$FAKE_DIR/gh.calls"
n="$(wc -l <"$FAKE_DIR/gh.calls" | tr -d ' ')"
if [ "$*" != 'pr view 12 --json headRefOid --jq .headRefOid' ]; then
  echo "fake gh: unexpected arguments: $*" >&2
  exit 99
fi
file="$FAKE_SCENARIO/head.$n"
[ -e "$file" ] || file="$FAKE_SCENARIO/head"
[ -e "$file" ] || { echo "fake gh: no answer for call $n" >&2; exit 99; }
first="$(head -n 1 "$file")"
if [[ "$first" == '!err '* ]]; then
  echo "${first#!err }" >&2
  exit 1
fi
cat "$file"
EOF
chmod +x "$root/bin/gh" "$root/qbin/copilot-quorum"

export PATH="$with_quorum"
if [ "$(command -v copilot-quorum)" != "$root/qbin/copilot-quorum" ]; then
  echo "quorum_review_test.sh: the fake copilot-quorum is not the one on PATH" >&2
  exit 2
fi

# Every run is bounded by the real timeout / 各実行は実物の timeout で区切る
limit=20
export FAKE_DIR="$root/state"
# ls must sort the same way everywhere / ls の並びをどこでも同じにする
export LC_ALL=C

# Two made-up commits / 架空のコミット 2 つ
sha_a="$(printf 'a%.0s' {1..40})"
sha_b="$(printf 'b%.0s' {1..40})"

# ---------------------------------------------------------------------------
# Repositories / リポジトリ
# repo    listed in the allow list / 許可の一覧に在る
# linked  a linked worktree of repo / repo の linked worktree
# repo2   listed too, with the same base name as repo, as a fork has
#         これも一覧に在る。fork のように、basename が repo と同じ
# spaced  listed too, with a space in its base name
#         これも一覧に在る。basename に空白が在る
# other   a repository that is not listed / 一覧に無いリポジトリ
# plain   a directory outside git / git の外のディレクトリ
# ---------------------------------------------------------------------------
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
# git must not find a repository above the fixtures / fixture の上のリポジトリを見つけさせない
export GIT_CEILING_DIRECTORIES="$root"
repo="$root/repo"
linked="$root/linked"
repo2="$root/fork/repo"
spaced="$root/a b"
other="$root/other"
plain="$root/plain"
git init -q -b main "$repo"
git -C "$repo" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false \
  commit -q --allow-empty -m init
git -C "$repo" worktree add -q -b side "$linked"
git init -q -b main "$repo2"
git init -q -b main "$spaced"
git init -q -b main "$other"
mkdir -p "$plain"

# The allow list: a comment, an empty line, another repository, repo with
# spaces around it and a slash at its end, and the two other listed ones.
# 許可の一覧: コメント、空の行、別のリポジトリ、前後に空白が付き末尾にスラッシュが付いた repo、
# 一覧に在るほかの 2 つ。
printf '%s\n' '# a comment' '' "$root/elsewhere" "  $repo/  " "$repo2" "$spaced" >"$root/allow"
# A list that names repo only in a comment / repo をコメントの中でだけ名指す一覧
printf '%s\n' "#$repo" "# $repo" >"$root/allow_comment_only"

# The sentence quorum_review.sh gives to --focus for a plan
# quorum_review.sh が計画のときに --focus に渡す文
focus='入力は差分ではなく、作業の計画(指示書)である。計画の抜け・矛盾・危険な手順を指摘する'

# ---------------------------------------------------------------------------
# Answers / 応答の組み立て
# ---------------------------------------------------------------------------
# result_json <PR number or -> <approved> <model|verdict>...
result_json() {
  local pr="$1" approved="$2"
  shift 2
  printf '%s\n' "$@" | jq -R -s --arg pr "$pr" --argjson approved "$approved" '
    {type: "quorum_result", api_version: 1, topic: "pr_review",
     target: (if $pr == "-" then {diff: "stdin"} else {pr: ($pr | tonumber), title: "a title"} end),
     approved: $approved, rule: "majority",
     votes: [split("\n")[] | select(. != "") | split("|")
       | {model: .[0], verdict: .[1], reasoning: "a reason"}],
     synthesis: {moderator: "model-m", conclusion: "a conclusion", key_points: [], consensus: [],
       disagreements: []},
     timestamp: "2026-01-01T00:00:00Z"}'
}

all_approve() {
  result_json "$1" true 'model-a|approve' 'model-b|approve' 'model-c|approve'
}

put() {
  cat >"$FAKE_SCENARIO/$1"
}

# path_sum <path>: the first 12 hex digits of the SHA-256 of the path
# path_sum <path>: パスの SHA-256 の先頭 12 桁
path_sum() {
  local sum
  sum="$(printf '%s' "$1" | sha256sum)"
  printf '%s' "${sum:0:12}"
}

# The directory quorum_review.sh makes for a repository under the given one,
# as its contract fixes the name: the base name of the root, "-", path_sum.
# quorum_review.sh が、渡されたディレクトリの下にリポジトリごとに作るディレクトリ。
# 名前は契約が決めている。ルートの basename、"-"、path_sum をつなぐ。
repo_store="repo-$(path_sum "$repo")"
repo2_store="repo-$(path_sum "$repo2")"
spaced_store="a_b-$(path_sum "$spaced")"

case_no=0
out=''
store=''
json=''
# new_case: a fresh scenario where PR 12 is at sha_a and nothing is saved yet.
# out is the directory given to the script, store the directory of repo in it.
# new_case: PR 12 が sha_a にあり、まだ何も保存されていない新しい場面。out は
# スクリプトに渡すディレクトリで、store はその中の repo のディレクトリ。
new_case() {
  case_no=$((case_no + 1))
  export FAKE_SCENARIO="$root/scenario.$case_no"
  mkdir -p "$FAKE_SCENARIO"
  rm -rf "$FAKE_DIR"
  mkdir -p "$FAKE_DIR"
  out="$root/out.$case_no"
  store="$out/$repo_store"
  json="$store/quorum-pr12-$sha_a.json"
  unset QUORUM_REVIEW_TIMEOUT QUORUM_REVIEW_GH_TIMEOUT QUORUM_REVIEW_LOCK_TIMEOUT QUORUM_REVIEW_DEADLINE GH_REPO
  export QUORUM_REVIEW_ALLOW="$root/allow"
  export PATH="$with_quorum"
  echo "$sha_a" | put head
}

calls() {
  if [ -e "$FAKE_DIR/$1.calls" ]; then
    wc -l <"$FAKE_DIR/$1.calls" | tr -d ' '
  else
    echo 0
  fi
}

# line <result> <configured> <cast> <approve> <reject> <errors> <exit> <cached> <head> <json>
line() {
  echo "result=$1 configured=$2 cast=$3 approve=$4 reject=$5 errors=$6 exit=$7 cached=$8 head=$9 json=${10}"
}

# The line of a result that read no vote / 票を読まなかった結果の行
# empty_line <result> <exit> <cached> <head>
empty_line() {
  line "$1" 0 0 0 0 0 "$2" "$3" "$4" -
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
      "stderr: $(tr '\n' '|' <"$root/stderr")"
  fi
}

# run_review <name> <expected exit> <expected last stdout line> <directory> <arguments...>
run_review() {
  local name="$1" want_code="$2" want_last="$3" where="$4"
  shift 4
  local code=0 last
  (cd "$where" && timeout "$limit" "$BASH" "$review_sh" "$@") >"$root/stdout" 2>"$root/stderr" || code=$?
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

# bad_run <name> <arguments...>: the script cannot run: exit 2, no result line
# bad_run <name> <arguments...>: スクリプトが動けない。終了コード 2 で、結果の行なし
bad_run() {
  local name="$1"
  shift
  local code=0
  (cd "$repo" && timeout "$limit" "$BASH" "$review_sh" "$@") >"$root/stdout" 2>"$root/stderr" || code=$?
  local ok=0
  [ "$code" = 2 ] && [ ! -s "$root/stdout" ] && grep -q '^quorum_review.sh: ' "$root/stderr" && ok=1
  report "$name" "$ok" "exit: got $code, want 2" "stdout: $(tr '\n' '|' <"$root/stdout")" \
    "stderr: $(tr '\n' '|' <"$root/stderr")"
}

# The end of stdout is: reason: lines, meaning:, votes:, result=
# stdout の終わりは reason: の行・meaning:・votes:・result= の順
meaning_line() {
  tail -n 3 "$root/stdout" | head -n 1
}

votes_line() {
  tail -n 2 "$root/stdout" | head -n 1
}

# has_reason <text>: a reason: line holds the text / reason: の行にその文が在る
has_reason() {
  grep -F -- "$1" "$root/stdout" | grep -q '^reason: '
}

# absent <pattern> <file>: the file has no line matching the pattern
absent() {
  ! grep -q -- "$1" "$2"
}

# left_in <directory> <name...>: the directory holds exactly these entries
# left_in <directory> <name...>: ディレクトリに在るのは、ちょうどこの名前だけ
left_in() {
  local dir="$1"
  shift
  [ "$(ls -A "$dir")" = "$(printf '%s\n' "$@")" ]
}

empty_dir() {
  [ -z "$(ls -A "$1")" ]
}

# The meaning of each result, as the contract fixes it / 結果ごとの意味。契約が決めた文
meaning_approved='meaning: 合議は成立し、承認だった。関門には使わない'
meaning_rejected='meaning: 合議は成立し、否認だった。関門には使わない(関所も worker の起動も止めない)。票の内訳を決定者に見せる'
meaning_no_quorum='meaning: 合議は不成立。数えられた票が設定した票の数より少ない。関門には使わない'
meaning_unavailable='meaning: 合議を呼べなかった。理由は reason: の行に在る。関門には使わない'
meaning_not_allowed='meaning: 未許可。このリポジトリでは合議を呼ばなかった。理由は reason: の行に在る。関門には使わない'
meaning_head_changed='meaning: 審査の間に PR の先頭のコミットが動いたので、結果を捨てた。関門には使わない。新しいコミットについて呼び直せる'

# ---------------------------------------------------------------------------
# Cases / 場面
# ---------------------------------------------------------------------------

# 1. Every vote approves. The JSON is saved in the directory of the repository,
#    under the PR number and the full head commit, and the same head is not
#    reviewed again.
#    全部の票が承認。JSON は、リポジトリごとのディレクトリに、PR 番号と完全な sha
#    の名前で保存され、同じ先頭のコミットは 2 回審査されない。
new_case
all_approve 12 | put review
run_review "pr: every vote approves" 0 "$(line approved 3 3 3 0 0 0 0 "$sha_a" "$json")" "$repo" pr 12 "$out"
check "pr approved: the meaning line" [ "$(meaning_line)" = "$meaning_approved" ]
check "pr approved: the votes line names every model" \
  [ "$(votes_line)" = 'votes: model-a=approve model-b=approve model-c=approve' ]
check "pr approved: no reason line" absent '^reason: ' "$root/stdout"
check "pr approved: the JSON is saved as the review printed it" cmp -s "$FAKE_SCENARIO/review" "$json"
check "pr approved: only the JSON and the lock file are left" \
  left_in "$store" "quorum-pr12-$sha_a.json" quorum-pr12.lock
check "pr approved: the given directory holds only the directory of the repository" \
  left_in "$out" "$repo_store"
check "pr approved: the review is called once, without --focus" \
  [ "$(cat "$FAKE_DIR/quorum.calls")" = 'review --pr 12 --output json' ]
check "pr approved: the review gets no stdin" [ ! -s "$FAKE_DIR/quorum.stdin.1" ]
check "pr approved: the head is read before and after the review" [ "$(calls gh)" = 2 ]

run_review "pr: the same head is not reviewed twice" 0 "$(line approved 3 3 3 0 0 - 1 "$sha_a" "$json")" \
  "$repo" pr 12 "$out"
check "pr reuse: the review is not called again" [ "$(calls quorum)" = 1 ]
check "pr reuse: the head is read once more" [ "$(calls gh)" = 3 ]
check "pr reuse: the votes line comes from the saved JSON" \
  [ "$(votes_line)" = 'votes: model-a=approve model-b=approve model-c=approve' ]

run_review "pr: --retry reuses a usable JSON too" 0 "$(line approved 3 3 3 0 0 - 1 "$sha_a" "$json")" \
  "$repo" --retry pr 12 "$out"
check "pr reuse with --retry: the review is not called again" [ "$(calls quorum)" = 1 ]

# 2. A rejection is a result like any other: exit 0.
#    否認もほかと同じ結果で、終了コードは 0。
new_case
{
  echo '!exit 1'
  result_json 12 false 'model-a|reject' 'model-b|approve' 'model-c|reject'
} | put review
run_review "pr: a rejection exits 0" 0 "$(line rejected 3 3 1 2 0 1 0 "$sha_a" "$json")" "$repo" pr 12 "$out"
check "pr rejected: the meaning line" [ "$(meaning_line)" = "$meaning_rejected" ]
check "pr rejected: the votes line" [ "$(votes_line)" = 'votes: model-a=reject model-b=approve model-c=reject' ]
check "pr rejected: no reason line" absent '^reason: ' "$root/stdout"
check "pr rejected: the JSON is saved" [ -s "$json" ]

# 3. A model_error vote is configured but not cast: no quorum, whatever the
#    review's exit code says. The JSON is saved and reused.
#    model_error の票は、設定した票には入るが数えられた票には入らない。review の
#    終了コードが何であっても、合議は不成立。JSON は保存され、再利用される。
new_case
result_json 12 true 'model-a|approve' 'model-b|approve' 'model-c|model_error' | put review
run_review "pr: a model_error vote means no quorum" 0 "$(line no_quorum 3 2 2 0 1 0 0 "$sha_a" "$json")" \
  "$repo" pr 12 "$out"
check "no_quorum: the meaning line" [ "$(meaning_line)" = "$meaning_no_quorum" ]
check "no_quorum: the votes line shows the model_error" \
  [ "$(votes_line)" = 'votes: model-a=approve model-b=approve model-c=model_error' ]
check "no_quorum: the reason gives the two numbers" \
  has_reason '数えられた票は 2 で、設定した票の数 3 に足りない(数えられなかった票は 1)'
check "no_quorum: the JSON is saved" cmp -s "$FAKE_SCENARIO/review" "$json"

run_review "pr: a no_quorum JSON is reused" 0 "$(line no_quorum 3 2 2 0 1 - 1 "$sha_a" "$json")" \
  "$repo" pr 12 "$out"
check "no_quorum reuse: the review is not called again" [ "$(calls quorum)" = 1 ]

new_case
result_json 12 false 'model-a|model_error' 'model-b|model_error' | put review
run_review "pr: no vote cast at all" 0 "$(line no_quorum 2 0 0 0 2 0 0 "$sha_a" "$json")" "$repo" pr 12 "$out"

new_case
result_json 12 false | put review
run_review "pr: an empty votes array" 0 "$(line no_quorum 0 0 0 0 0 0 0 "$sha_a" "$json")" "$repo" pr 12 "$out"
check "empty votes: the votes line" [ "$(votes_line)" = 'votes: -' ]
check "empty votes: the reason" has_reason 'votes が空で、数えられた票が無い'

# 4. A verdict that is none of approve, reject and model_error is not cast. It
#    counts as an error, and a reason: line gives its value.
#    approve・reject・model_error のどれでもない verdict は、数えられた票に入れ
#    ない。errors に数え、値を reason: の行に出す。
new_case
result_json 12 true 'model-a|approve' 'model-b|abstain' 'model-c|approve' | put review
run_review "pr: an unknown verdict is not cast" 0 "$(line no_quorum 3 2 2 0 1 0 0 "$sha_a" "$json")" \
  "$repo" pr 12 "$out"
check "unknown verdict: the votes line shows it" \
  [ "$(votes_line)" = 'votes: model-a=approve model-b=abstain model-c=approve' ]
check "unknown verdict: a reason gives the value" has_reason 'errors に数えた: abstain'

new_case
all_approve 12 | jq '.votes[1] |= del(.verdict)' | put review
run_review "pr: a vote without a verdict is not cast" 0 "$(line no_quorum 3 2 2 0 1 0 0 "$sha_a" "$json")" \
  "$repo" pr 12 "$out"
check "missing verdict: the votes line marks it" \
  [ "$(votes_line)" = 'votes: model-a=approve model-b=? model-c=approve' ]
check "missing verdict: a reason gives null" has_reason 'errors に数えた: null'

# 5. The result follows the JSON's approved. When the exit code says otherwise,
#    a reason: line says so.
#    結果は JSON の approved に従う。終了コードが食い違うときは、reason: の行に出す。
new_case
{
  echo '!exit 1'
  all_approve 12
} | put review
run_review "pr: approved in the JSON, exit code 1" 0 "$(line approved 3 3 3 0 0 1 0 "$sha_a" "$json")" \
  "$repo" pr 12 "$out"
check "exit code against approved: a reason says so" \
  has_reason 'review の終了コード(1)と JSON の approved(true)が食い違う'

# 6. A file that is there but not usable is not reused: the review is called
#    and the file is replaced.
#    在っても使えないファイルは再利用しない。審査を呼び、ファイルを置き換える。
# unusable <name> <reason text>: the file at $json was written by the caller
unusable() {
  all_approve 12 | put review
  run_review "pr: $1 is not reused" 0 "$(line approved 3 3 3 0 0 0 0 "$sha_a" "$json")" "$repo" pr 12 "$out"
  check "$1: a reason says why" has_reason "は再利用しない: $2"
  check "$1: the review is called" [ "$(calls quorum)" = 1 ]
  check "$1: the file is replaced" cmp -s "$FAKE_SCENARIO/review" "$json"
}

new_case
mkdir -p "$store"
echo '{}' >"$json"
unusable "an empty object" 'type が quorum_result でない'

new_case
mkdir -p "$store"
all_approve 99 >"$json"
unusable "the result of another PR" 'target.pr が PR 番号 12 と合わない'

new_case
mkdir -p "$store"
echo 'not json' >"$json"
unusable "a file that is not JSON" 'JSON として読めない'

new_case
mkdir -p "$store"
: >"$json"
unusable "an empty file" 'JSON の値が 1 つでない(0 個)'

new_case
mkdir -p "$store"
all_approve 12 | jq '.votes = "none"' >"$json"
unusable "votes that is not an array" 'votes が配列でない'

new_case
mkdir -p "$store"
all_approve 12 | jq '.approved = "yes"' >"$json"
unusable "approved that is not a boolean" 'approved が真偽値でない'

# 7. A review that does not end is stopped. The failure leaves a marker, the
#    marker stops the next call, and only --retry calls again.
#    終わらない審査は打ち切る。失敗は印を残し、印は次の呼び出しを止め、呼び直す
#    のは --retry だけ。
new_case
echo '!hang' | put review.1
all_approve 12 | put review.2
export QUORUM_REVIEW_TIMEOUT=1
run_review "pr: a review that does not end is stopped" 0 "$(empty_line unavailable 124 0 "$sha_a")" \
  "$repo" pr 12 "$out"
check "timeout: the meaning line" [ "$(meaning_line)" = "$meaning_unavailable" ]
check "timeout: the votes line" [ "$(votes_line)" = 'votes: -' ]
check "timeout: the reason" has_reason 'copilot-quorum review が 1 秒で終わらなかった(時間切れ)'
check "timeout: the marker holds the reason" \
  grep -q -F 'copilot-quorum review が 1 秒で終わらなかった(時間切れ)' "$json.failed"
check "timeout: the marker is one line" [ "$(wc -l <"$json.failed" | tr -d ' ')" = 1 ]
check "timeout: no JSON is saved" [ ! -e "$json" ]
check "timeout: the head is not read again" [ "$(calls gh)" = 1 ]

run_review "pr: the marker stops the next call" 0 "$(empty_line unavailable - 1 "$sha_a")" "$repo" pr 12 "$out"
check "marker: the review is not called again" [ "$(calls quorum)" = 1 ]
check "marker: the reason repeats the failure" has_reason '前の呼び出しが失敗している: copilot-quorum review が 1 秒'
check "marker: the reason names --retry" has_reason '呼び直すときは --retry を付ける'

run_review "pr: --retry calls again" 0 "$(line approved 3 3 3 0 0 0 0 "$sha_a" "$json")" \
  "$repo" --retry pr 12 "$out"
check "--retry: the review is called again" [ "$(calls quorum)" = 2 ]
check "--retry: the marker is gone" [ ! -e "$json.failed" ]
check "--retry: only the JSON and the lock file are left" \
  left_in "$store" "quorum-pr12-$sha_a.json" quorum-pr12.lock

# 7b. A marker that --retry cannot remove (a directory here) is unavailable
#     with a reason and a result line. The review is not called.
#     --retry で消せない印(ここではディレクトリ)は、理由と結果の行を付けた
#     unavailable になる。審査は呼ばない。
new_case
all_approve 12 | put review.1
mkdir -p "$json.failed"
run_review "pr: a marker that cannot be removed is unavailable" 0 "$(empty_line unavailable - 0 "$sha_a")" \
  "$repo" --retry pr 12 "$out"
check "stuck marker: the review is not called" [ "$(calls quorum)" = 0 ]
check "stuck marker: the reason names the marker" has_reason '失敗の印'
check "stuck marker: the reason says how to go on" has_reason '印を手で消してから呼び直す'

# 8. A started review that leaves no usable JSON is unavailable, with a marker.
#    始めた審査から使える JSON が残らなければ unavailable で、印を残す。
# no_json <name> <review exit code> <reason text>: the scenario was put by the caller
no_json() {
  run_review "pr: $1" 0 "$(empty_line unavailable "$2" 0 "$sha_a")" "$repo" pr 12 "$out"
  check "$1: the reason" has_reason "$3"
  check "$1: a marker is left" [ -s "$json.failed" ]
  check "$1: no JSON is saved" [ ! -e "$json" ]
}

new_case
printf '%s\n' '!exit 2' 'half an answer' | put review
no_json "exit code 2" 2 'copilot-quorum review が実行の失敗(終了コード 2)で終わった: fake copilot-quorum: exit 2'

new_case
{
  echo '!exit 3'
  all_approve 12
} | put review
no_json "an unexpected exit code" 3 'copilot-quorum review が想定外の終了コード 3 で終わった'

new_case
echo 'Reviewing the diff...' | put review
no_json "stdout that is not JSON" 0 'stdout を結果として読めない: JSON として読めない'

new_case
: | put review
no_json "an empty stdout" 0 'stdout を結果として読めない: JSON の値が 1 つでない(0 個)'

new_case
echo '{"type":"other"}' | put review
no_json "a JSON of another type" 0 'stdout を結果として読めない: type が quorum_result でない'

new_case
all_approve 99 | put review
no_json "the answer for another PR" 0 'stdout を結果として読めない: target.pr が PR 番号 12 と合わない'

# 9. gh fails. Before the review nothing is called and no marker is left; after
#    the review the result is dropped, with a marker. The head is read under
#    the lock, so the lock file is there in both cases.
#    gh の失敗。審査の前なら何も呼ばず、印も残さない。審査の後なら結果を捨て、
#    印を残す。先頭のコミットは排他を取った後に読むので、どちらでも lock の
#    ファイルは残る。
new_case
echo '!err HTTP 502: Bad Gateway' | put head
all_approve 12 | put review
run_review "pr: gh fails before the review" 0 "$(empty_line unavailable - 0 -)" "$repo" pr 12 "$out"
check "gh before: the reason" has_reason 'gh pr view 12 が失敗した: HTTP 502: Bad Gateway'
check "gh before: the review is not called" [ "$(calls quorum)" = 0 ]
check "gh before: only the lock file is left" left_in "$store" quorum-pr12.lock

new_case
echo 'null' | put head
all_approve 12 | put review
run_review "pr: gh answers something that is no commit" 0 "$(empty_line unavailable - 0 -)" "$repo" pr 12 "$out"
check "no commit: the reason" has_reason 'headRefOid がコミットの形でない'
check "no commit: the review is not called" [ "$(calls quorum)" = 0 ]

new_case
echo '!err HTTP 502: Bad Gateway' | put head.2
all_approve 12 | put review
run_review "pr: gh fails after the review" 0 "$(empty_line unavailable 0 0 "$sha_a")" "$repo" pr 12 "$out"
check "gh after: the reason" has_reason '審査の後の gh pr view 12 が失敗した: HTTP 502: Bad Gateway'
check "gh after: no JSON is saved" [ ! -e "$json" ]
check "gh after: a marker is left" left_in "$store" "quorum-pr12-$sha_a.json.failed" quorum-pr12.lock

# 10. The head moves during the review: nothing is saved, for either commit.
#     審査の間に先頭が動く。どちらのコミットについても、何も保存しない。
new_case
echo "$sha_b" | put head.2
all_approve 12 | put review
run_review "pr: the head moves during the review" 0 "$(empty_line head_changed 0 0 "$sha_b")" "$repo" pr 12 "$out"
check "head_changed: the meaning line" [ "$(meaning_line)" = "$meaning_head_changed" ]
check "head_changed: the votes line" [ "$(votes_line)" = 'votes: -' ]
check "head_changed: the reason names both commits" \
  has_reason "PR の先頭のコミットが ${sha_a} から ${sha_b} に動いた"
check "head_changed: nothing is saved and no marker is left" left_in "$store" quorum-pr12.lock

# 11. Repositories that are not allowed: the review and gh are never called.
#     許可されていないリポジトリ。審査も gh も呼ばない。
# not_allowed <name> <directory> <reason text> <arguments...>
not_allowed() {
  local name="$1" where="$2" text="$3"
  shift 3
  run_review "$name" 0 "$(empty_line not_allowed - 0 -)" "$where" "$@"
  check "$name: the meaning line" [ "$(meaning_line)" = "$meaning_not_allowed" ]
  check "$name: the reason" has_reason "$text"
  check "$name: the review is not called" [ "$(calls quorum)" = 0 ]
  check "$name: gh is not called" [ "$(calls gh)" = 0 ]
  check "$name: the other lines of the list are not printed" absent 'elsewhere' "$root/stdout"
}

new_case
all_approve 12 | put review
not_allowed "pr: a repository that is not listed" "$other" "リポジトリ ${other} は、許可の一覧 ${root}/allow に無い" \
  pr 12 "$out"
check "not listed: the directory is not made" [ ! -e "$out" ]

new_case
all_approve 12 | put review
export QUORUM_REVIEW_ALLOW="$root/no_such_file"
not_allowed "pr: no allow list" "$repo" "許可の一覧のファイル ${root}/no_such_file が無いか、読めない" pr 12 "$out"

new_case
all_approve 12 | put review
export QUORUM_REVIEW_ALLOW="$root/allow_comment_only"
not_allowed "pr: a repository named only in a comment" "$repo" \
  "リポジトリ ${repo} は、許可の一覧 ${root}/allow_comment_only に無い" pr 12 "$out"

new_case
all_approve 12 | put review
not_allowed "pr: a directory outside git" "$plain" 'リポジトリのルートを求められない' pr 12 "$out"

new_case
all_approve 12 | put review
export GH_REPO=someone/elsewhere-repo
not_allowed "pr: GH_REPO is set" "$repo" 'GH_REPO が設定されているので' pr 12 "$out"

new_case
all_approve - | put review
echo 'a plan' >"$root/brief_not_allowed.md"
not_allowed "plan: a repository that is not listed" "$other" "リポジトリ ${other} は、許可の一覧" \
  plan "$root/brief_not_allowed.md" "$out/plan.json"

# A linked worktree is allowed through the root of its main checkout
# linked worktree は、本体のルートで許可される
new_case
all_approve 12 | put review
run_review "pr: a linked worktree of a listed repository" 0 "$(line approved 3 3 3 0 0 0 0 "$sha_a" "$json")" \
  "$linked" pr 12 "$out"

# A relative directory is printed as an absolute path / 相対のディレクトリは絶対パスで出す
new_case
all_approve 12 | put review
run_review "pr: a relative directory" 0 \
  "$(line approved 3 3 3 0 0 0 0 "$sha_a" "$repo/rel_out/$repo_store/quorum-pr12-$sha_a.json")" "$repo" pr 12 rel_out

# 12. A plan: the brief goes to stdin with the one fixed --focus sentence, gh
#     is never called, and no marker is ever left.
#     計画。指示書を標準入力に流し、決まった 1 文だけを --focus に渡す。gh は
#     呼ばず、印も残さない。
new_case
brief="$root/brief.md"
printf '%s\n' '# 作業の計画' '1. 最初の手順' '2. 次の手順' >"$brief"
plan_json="$out/20260101-quorum-feat-x-plan.json"
{
  echo '!exit 1'
  result_json - false 'model-a|reject' 'model-b|approve' 'model-c|reject'
} | put review
run_review "plan: a rejected plan exits 0" 0 "$(line rejected 3 3 1 2 0 1 0 - "$plan_json")" \
  "$repo" plan "$brief" "$plan_json"
check "plan: the one fixed focus sentence" \
  [ "$(cat "$FAKE_DIR/quorum.calls")" = "review --focus $focus --output json" ]
check "plan: the brief goes to stdin" cmp -s "$brief" "$FAKE_DIR/quorum.stdin.1"
check "plan: gh is never called" [ "$(calls gh)" = 0 ]
check "plan: only the JSON is left, without a lock file" left_in "$out" '20260101-quorum-feat-x-plan.json'

run_review "plan: the same JSON file is reused" 0 "$(line rejected 3 3 1 2 0 - 1 - "$plan_json")" \
  "$repo" plan "$brief" "$plan_json"
check "plan reuse: the review is not called again" [ "$(calls quorum)" = 1 ]

all_approve - | put review.2
run_review "plan: another file name reviews again" 0 \
  "$(line approved 3 3 3 0 0 0 0 - "$out/20260101-quorum-feat-x-plan-2.json")" \
  "$repo" plan "$brief" "$out/20260101-quorum-feat-x-plan-2.json"
check "plan again: the review is called" [ "$(calls quorum)" = 2 ]

new_case
printf '%s\n' '!exit 2' | put review
run_review "plan: a failed review" 0 "$(empty_line unavailable 2 0 -)" "$repo" plan "$brief" "$out/plan.json"
check "plan failed: no marker and no JSON are left" empty_dir "$out"

run_review "plan: a failed review is called again without --retry" 0 "$(empty_line unavailable 2 0 -)" \
  "$repo" plan "$brief" "$out/plan.json"
check "plan failed again: the review is called" [ "$(calls quorum)" = 2 ]

# 13. Missing commands are results, not crashes. No marker: calling again
#     costs nothing.
#     コマンドが無いことも、落ちずに結果として返す。呼び直しても費用がかから
#     ないので、印は残さない。
new_case
all_approve 12 | put review
export PATH="$without_quorum"
if command -v copilot-quorum >/dev/null 2>&1; then
  echo "quorum_review_test.sh: a copilot-quorum is still on PATH; this case would call it" >&2
  exit 2
fi
run_review "pr: copilot-quorum is not on PATH" 0 "$(empty_line unavailable - 0 "$sha_a")" "$repo" pr 12 "$out"
check "no copilot-quorum: the reason" has_reason 'copilot-quorum が PATH に無い'
check "no copilot-quorum: no marker is left" left_in "$store" quorum-pr12.lock

new_case
all_approve 12 | put review
export PATH="$without_jq"
run_review "pr: jq is not on PATH" 0 "$(empty_line unavailable - 0 -)" "$repo" pr 12 "$out"
check "no jq: the reason" has_reason 'jq が PATH に無い'
export PATH="$with_quorum"
check "no jq: the review is not called" [ "$(calls quorum)" = 0 ]

# 14. The lock. A call that cannot take the lock does not review; two calls at
#     once review once; a process the review leaves behind does not keep the
#     lock.
#     排他。排他を取れない呼び出しは審査しない。同時の 2 つの呼び出しは 1 回だけ
#     審査する。review が残したプロセスは、排他を握り続けない。
new_case
all_approve 12 | put review
# lock_state <file>: prints the exit code of an attempt to take the lock
# without waiting: 0 the lock is free, 1 another process holds it. The command
# flock runs must be one on the PATH of this test, which has no `true`: with a
# command it cannot start, flock fails although the lock is free. bash runs a
# builtin, and any other code than 0 and 1 is read as neither free nor held.
# lock_state <file>: 待たずに排他を取ろうとしたときの終了コードを出す。0 は排他
# が空いている、1 はほかのプロセスが握っている。flock に実行させるコマンドは、
# このテストの PATH に在るものにする。この PATH に `true` は無い。起動できない
# コマンドを渡すと、排他が空いていても flock は失敗する。bash に組み込みの
# コマンドを実行させ、0 と 1 のほかの終了コードは、空きとも取得済みとも読まない。
lock_state() {
  local code=0
  flock -n "$1" bash -c ':' 2>/dev/null || code=$?
  echo "$code"
}

lock_is_free() {
  [ "$(lock_state "$1")" = 0 ]
}

lock_is_held() {
  [ "$(lock_state "$1")" = 1 ]
}

# hold_lock <file>: a process of this test holds the lock until it is stopped
# hold_lock <file>: このテストのプロセスが、止められるまで排他を握る
hold_lock() {
  (
    exec 9>>"$1"
    flock 9
    exec sleep 20
  ) &
  holder=$!
  for _ in {1..50}; do
    if lock_is_held "$1"; then
      return 0
    fi
    sleep 0.1
  done
  echo "quorum_review_test.sh: the lock on $1 was never taken" >&2
  exit 2
}

drop_lock() {
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  holder=''
}

# The probe itself: a free lock must not read as held, or hold_lock would
# return before its process has the lock.
# 排他の確かめ方そのもの。空いている排他を取得済みと読むと、hold_lock は、
# プロセスが排他を取る前に戻ってしまう。
: >"$root/probe.lock"
check "lock probe: a free lock is free" lock_is_free "$root/probe.lock"
check "lock probe: a free lock is not held" [ "$(lock_state "$root/probe.lock")" != 1 ]
hold_lock "$root/probe.lock"
check "lock probe: a held lock is held" lock_is_held "$root/probe.lock"
drop_lock
check "lock probe: a dropped lock is free again" lock_is_free "$root/probe.lock"

mkdir -p "$store"
hold_lock "$store/quorum-pr12.lock"
export QUORUM_REVIEW_LOCK_TIMEOUT=1
run_review "pr: the PR is locked by another call" 0 "$(empty_line unavailable - 0 -)" \
  "$repo" pr 12 "$out"
check "locked: the reason" has_reason 'PR 12 の排他(flock)を 1 秒待っても取れなかった'
check "locked: the review is not called" [ "$(calls quorum)" = 0 ]
check "locked: the head is not read without the lock" [ "$(calls gh)" = 0 ]
check "locked: no JSON and no marker are left" left_in "$store" quorum-pr12.lock
drop_lock

new_case
all_approve 12 | put review
mkdir -p "$store"
hold_lock "$store/quorum-pr13.lock"
export QUORUM_REVIEW_LOCK_TIMEOUT=0
run_review "pr: the lock of another PR does not make this one wait" 0 \
  "$(line approved 3 3 3 0 0 0 0 "$sha_a" "$json")" "$repo" pr 12 "$out"
drop_lock

new_case
{
  echo '!sleep 1'
  all_approve 12
} | put review
(cd "$repo" && timeout "$limit" "$BASH" "$review_sh" pr 12 "$out") >"$root/stdout.a" 2>"$root/stderr.a" &
pid_a=$!
(cd "$repo" && timeout "$limit" "$BASH" "$review_sh" pr 12 "$out") >"$root/stdout.b" 2>"$root/stderr.b" &
pid_b=$!
wait "$pid_a" || true
wait "$pid_b" || true
cat "$root/stdout.a" "$root/stdout.b" >"$root/stdout"
cat "$root/stderr.a" "$root/stderr.b" >"$root/stderr"
check "two calls at once: the review is called once" [ "$(calls quorum)" = 1 ]
check "two calls at once: one of them reviewed" \
  [ "$(grep -c "^$(line approved 3 3 3 0 0 0 0 "$sha_a" "$json")\$" "$root/stdout")" = 1 ]
check "two calls at once: the other reused the JSON" \
  [ "$(grep -c "^$(line approved 3 3 3 0 0 - 1 "$sha_a" "$json")\$" "$root/stdout")" = 1 ]

new_case
{
  echo '!linger'
  all_approve 12
} | put review
run_review "pr: the review leaves a process behind" 0 "$(line approved 3 3 3 0 0 0 0 "$sha_a" "$json")" \
  "$repo" pr 12 "$out"
holder="$(cat "$FAKE_DIR/linger.pid")"
check "linger: the process is still there" kill -0 "$holder"
export QUORUM_REVIEW_LOCK_TIMEOUT=0
run_review "pr: the process left behind does not hold the lock" 0 \
  "$(line approved 3 3 3 0 0 - 1 "$sha_a" "$json")" "$repo" pr 12 "$out"
kill "$holder" 2>/dev/null || true
holder=''

# 15. Wrong arguments and settings: exit 2, no result line, nothing called.
#     引数と設定の誤り。終了コード 2 で、結果の行は無く、何も呼ばない。
new_case
all_approve 12 | put review
: >"$root/empty_brief.md"
bad_run "no arguments"
bad_run "a mode alone" pr
bad_run "pr without a directory" pr 12
bad_run "too many arguments" pr 12 "$out" extra
bad_run "a PR number that is not a number" pr abc "$out"
bad_run "PR number 0" pr 0 "$out"
bad_run "an unknown mode" review 12 "$out"
bad_run "an unknown option" --focus pr 12 "$out"
bad_run "plan: a brief that does not exist" plan "$root/no_such_brief.md" "$out/plan.json"
bad_run "plan: an empty brief" plan "$root/empty_brief.md" "$out/plan.json"
bad_run "plan: the JSON file is a directory" plan "$brief" "$root"
export QUORUM_REVIEW_TIMEOUT=abc
bad_run "QUORUM_REVIEW_TIMEOUT that is not a number" pr 12 "$out"
export QUORUM_REVIEW_TIMEOUT=0
bad_run "QUORUM_REVIEW_TIMEOUT below 1" pr 12 "$out"
# One review of a PR and what follows it need 1 + 10 + 1 + 5 + 5 = 22 seconds
# PR の審査 1 回とその後始末には 1 + 10 + 1 + 5 + 5 = 22 秒が要る
export QUORUM_REVIEW_TIMEOUT=1 QUORUM_REVIEW_GH_TIMEOUT=1 QUORUM_REVIEW_DEADLINE=21
bad_run "QUORUM_REVIEW_DEADLINE below the time one review of a PR needs" pr 12 "$out"
check "a deadline that is too short: the message names the least value" \
  grep -q 'QUORUM_REVIEW_DEADLINE must be at least 22' "$root/stderr"
export QUORUM_REVIEW_DEADLINE=abc
bad_run "QUORUM_REVIEW_DEADLINE that is not a number" pr 12 "$out"
unset QUORUM_REVIEW_TIMEOUT QUORUM_REVIEW_GH_TIMEOUT QUORUM_REVIEW_DEADLINE
check "wrong arguments: the review is never called" [ "$(calls quorum)" = 0 ]
check "wrong arguments: gh is never called" [ "$(calls gh)" = 0 ]

# 16. --help prints the contract and stops before the code.
#     --help は契約を出し、コードの手前で止まる。
code=0
(cd "$repo" && "$BASH" "$review_sh" --help) >"$root/stdout" 2>"$root/stderr" || code=$?
check "--help exits 0" [ "$code" = 0 ]
check "--help shows the result line" grep -q 'cached=<0|1> head=<sha> json=<path>' "$root/stdout"
check "--help shows every result" \
  [ "$(grep -c -E '^#   \| (approved|rejected|no_quorum|unavailable|not_allowed|head_changed) +\|' "$root/stdout")" = 6 ]
check "--help shows the limit of counting" grep -q 'LIMIT:' "$root/stdout"
check "--help shows QUORUM_REVIEW_ALLOW" grep -q 'QUORUM_REVIEW_ALLOW' "$root/stdout"
check "--help shows the default timeout" grep -q 'stopped (default 420, at least 1)' "$root/stdout"
check "--help shows the deadline and its default" grep -q 'the lock included (default 590)' "$root/stdout"
check "--help shows the sum behind the deadline" grep -q -F '420 + 10 + 60 + 5 + 5 = 500' "$root/stdout"
check "--help shows the directory of the repository" \
  grep -q -F '<directory>/<repository>/quorum-pr<n>-<full sha>.json' "$root/stdout"
check "--help shows the limit of the key of a saved JSON" grep -q 'LIMIT: the key of a saved JSON' "$root/stdout"
check "--help stops before the code" absent '^set -euo pipefail' "$root/stdout"

# 17. Each repository has a directory of its own under the given one. The JSON
#     and the marker of another repository are never reused, even for the same
#     PR number and the same head commit, as a fork has them.
#     リポジトリごとに、渡されたディレクトリの下に自分のディレクトリを持つ。fork
#     のように PR 番号と先頭のコミットが同じでも、別のリポジトリの JSON と印は
#     再利用しない。
new_case
json2="$out/$repo2_store/quorum-pr12-$sha_a.json"
all_approve 12 | put review.1
{
  echo '!exit 1'
  result_json 12 false 'model-a|reject' 'model-b|approve' 'model-c|reject'
} | put review.2
run_review "repositories: the first repository reviews" 0 "$(line approved 3 3 3 0 0 0 0 "$sha_a" "$json")" \
  "$repo" pr 12 "$out"
check "repositories: two roots with the same base name get two directories" [ "$repo_store" != "$repo2_store" ]
run_review "repositories: the same PR and head of another repository are reviewed" 0 \
  "$(line rejected 3 3 1 2 0 1 0 "$sha_a" "$json2")" "$repo2" pr 12 "$out"
check "repositories: the review is called once for each repository" [ "$(calls quorum)" = 2 ]
check "repositories: the JSON of the first repository is left as it was" cmp -s "$FAKE_SCENARIO/review.1" "$json"
check "repositories: the other repository has its own JSON and lock file" \
  left_in "$out/$repo2_store" "quorum-pr12-$sha_a.json" quorum-pr12.lock
run_review "repositories: each repository reuses its own JSON" 0 \
  "$(line rejected 3 3 1 2 0 - 1 "$sha_a" "$json2")" "$repo2" pr 12 "$out"
check "repositories: the review is not called again" [ "$(calls quorum)" = 2 ]

new_case
echo '!hang' | put review.1
all_approve 12 | put review.2
export QUORUM_REVIEW_TIMEOUT=1
run_review "repositories: a review fails in the first repository" 0 "$(empty_line unavailable 124 0 "$sha_a")" \
  "$repo" pr 12 "$out"
unset QUORUM_REVIEW_TIMEOUT
run_review "repositories: the marker of another repository does not stop the review" 0 \
  "$(line approved 3 3 3 0 0 0 0 "$sha_a" "$out/$repo2_store/quorum-pr12-$sha_a.json")" "$repo2" pr 12 "$out"
check "repositories: the marker of the first repository stays" [ -s "$json.failed" ]

new_case
all_approve 12 | put review
run_review "repositories: other characters in the base name become _" 0 \
  "$(line approved 3 3 3 0 0 0 0 "$sha_a" "$out/$spaced_store/quorum-pr12-$sha_a.json")" "$spaced" pr 12 "$out"

# 18. The head is read after the lock is taken. A push made while a call waits
#     for the lock is seen: the JSON of the commit before it is not reused, and
#     the new commit is reviewed and saved under its own name.
#     先頭のコミットは排他を取った後に読む。排他を待つあいだの push が見える。
#     前のコミットの JSON を再利用せず、新しいコミットを審査して、その名前で
#     保存する。
new_case
json_b="$store/quorum-pr12-$sha_b.json"
mkdir -p "$store"
# A usable JSON of sha_a, as an earlier call saved it / 前の呼び出しが保存した sha_a の使える JSON
all_approve 12 >"$json"
{
  echo '!exit 1'
  result_json 12 false 'model-a|reject' 'model-b|approve' 'model-c|reject'
} | put review
hold_lock "$store/quorum-pr12.lock"
(cd "$repo" && timeout "$limit" "$BASH" "$review_sh" pr 12 "$out") >"$root/stdout.w" 2>"$root/stderr.w" &
waiter=$!
sleep 1
gh_calls_while_waiting="$(calls gh)"
# The push: from here on gh answers sha_b / push。ここから gh は sha_b を返す
echo "$sha_b" | put head
drop_lock
code=0
wait "$waiter" || code=$?
cp "$root/stdout.w" "$root/stdout"
cp "$root/stderr.w" "$root/stderr"
check "head after lock: the head is not read while the call waits for the lock" [ "$gh_calls_while_waiting" = 0 ]
check "head after lock: the call exits 0" [ "$code" = 0 ]
check "head after lock: the commit pushed during the wait is reviewed and saved under its name" \
  [ "$(tail -n 1 "$root/stdout")" = "$(line rejected 3 3 1 2 0 1 0 "$sha_b" "$json_b")" ]
check "head after lock: the review is called once" [ "$(calls quorum)" = 1 ]
check "head after lock: the head is read before and after the review" [ "$(calls gh)" = 2 ]
check "head after lock: the JSON of the commit before is not touched" \
  left_in "$store" "quorum-pr12-$sha_a.json" "quorum-pr12-$sha_b.json" quorum-pr12.lock

# 19. A JSON that cannot be saved is unavailable, not a result: without the
#     JSON the reasons of the votes cannot be read. A marker is left when it
#     can be, so that the next gate check does not pay for the review again.
#     JSON を保存できなければ、結果ではなく unavailable を返す。JSON が無いと、
#     票の理由を読めないためである。印は、残せるなら残す。次の関所の取り直しが、
#     同じ審査の費用をもう一度払わないためである。
new_case
all_approve 12 | put review
# A directory at the name of the JSON: nothing can be renamed to it, while the
# marker next to it can be written.
# JSON の名前の所にディレクトリが在る。そこへは名前を変えられないが、隣の印は書ける。
mkdir -p "$json"
run_review "save: a JSON that cannot be saved is unavailable" 0 \
  "$(line unavailable 3 3 3 0 0 0 0 "$sha_a" -)" "$repo" pr 12 "$out"
check "save failed: the meaning line" [ "$(meaning_line)" = "$meaning_unavailable" ]
check "save failed: the reason" has_reason "結果を ${json} に保存できなかった"
check "save failed: the votes that were read are shown" \
  [ "$(votes_line)" = 'votes: model-a=approve model-b=approve model-c=approve' ]
check "save failed: the marker holds the reason" grep -q -F "結果を ${json} に保存できなかった" "$json.failed"
check "save failed: the marker is one line" [ "$(wc -l <"$json.failed" | tr -d ' ')" = 1 ]
check "save failed: nothing is moved into the directory" empty_dir "$json"
check "save failed: no temporary file is left" \
  left_in "$store" "quorum-pr12-$sha_a.json" "quorum-pr12-$sha_a.json.failed" quorum-pr12.lock

run_review "save: the marker stops the next call" 0 "$(empty_line unavailable - 1 "$sha_a")" "$repo" pr 12 "$out"
check "save failed, next call: the review is not called again" [ "$(calls quorum)" = 1 ]

# A directory that cannot be written: neither the JSON nor the marker can be
# left, and both are reasons. The lock file is made first, since the script
# could not make it there either. A user who can write anywhere (root) cannot
# make this case, so it is skipped then.
# 書けないディレクトリ。JSON も印も残せず、どちらも reason: の行に出る。lock の
# ファイルは、スクリプトもそこには作れないので、先に作っておく。どこにでも書ける
# 利用者(root)ではこの場面を作れないので、そのときは飛ばす。
new_case
all_approve 12 | put review
mkdir -p "$store"
: >"$store/quorum-pr12.lock"
chmod a-w "$store"
if [ -w "$store" ]; then
  echo "skip save: a directory that cannot be written (this user can write to it anyway)"
else
  run_review "save: a directory that cannot be written" 0 \
    "$(line unavailable 3 3 3 0 0 0 0 "$sha_a" -)" "$repo" pr 12 "$out"
  check "unwritable: the reason" has_reason "結果を ${json} に保存できなかった"
  check "unwritable: the marker that cannot be left is a reason too" \
    has_reason "失敗の印 ${json}.failed を書けなかった"
  check "unwritable: only the lock file is there" left_in "$store" quorum-pr12.lock
fi
# So that the trap can remove the directory / trap がディレクトリを消せるように戻す
chmod u+w "$store"

# 20. The deadline covers the wait for the lock too. When the time left after
#     the wait does not cover a review and what follows it, the review is not
#     started and no marker is left: stopped from outside, the review would
#     leave nothing, and the next call would pay for it again.
#     締切は、排他の待ちも含む。待った後の残り時間が、審査とその後始末に足りな
#     ければ、審査を始めず、印も残さない。外から止められた審査は何も残さず、
#     次の呼び出しがもう一度費用を払うためである。
new_case
all_approve 12 | put review
mkdir -p "$store"
# A review and what follows it need 1 + 10 + 1 + 5 + 5 = 22 seconds. With 24
# until the deadline, a wait of 3 seconds or more leaves too little.
# 審査とその後始末には 1 + 10 + 1 + 5 + 5 = 22 秒が要る。締切まで 24 秒なので、
# 3 秒以上待つと足りなくなる。
export QUORUM_REVIEW_TIMEOUT=1 QUORUM_REVIEW_GH_TIMEOUT=1 QUORUM_REVIEW_DEADLINE=24
hold_lock "$store/quorum-pr12.lock"
(cd "$repo" && timeout "$limit" "$BASH" "$review_sh" pr 12 "$out") >"$root/stdout.w" 2>"$root/stderr.w" &
waiter=$!
sleep 4
drop_lock
code=0
wait "$waiter" || code=$?
cp "$root/stdout.w" "$root/stdout"
cp "$root/stderr.w" "$root/stderr"
check "deadline: the call exits 0" [ "$code" = 0 ]
check "deadline: too little time is left after the wait for the lock" \
  [ "$(tail -n 1 "$root/stdout")" = "$(empty_line unavailable - 0 "$sha_a")" ]
check "deadline: the meaning line" [ "$(meaning_line)" = "$meaning_unavailable" ]
check "deadline: the reason names the time one review needs" \
  has_reason '審査とその後始末に要る 22 秒に足りないので、審査を始めなかった'
check "deadline: the review is not called" [ "$(calls quorum)" = 0 ]
check "deadline: no marker is left" left_in "$store" quorum-pr12.lock

run_review "deadline: without the wait, the same settings review" 0 \
  "$(line approved 3 3 3 0 0 0 0 "$sha_a" "$json")" "$repo" pr 12 "$out"
check "deadline: the review is called" [ "$(calls quorum)" = 1 ]

# A plan reads no head after the review, so it needs 1 + 10 + 5 = 16 seconds:
# a deadline that is too short for a PR is long enough for a plan.
# 計画は審査の後に先頭のコミットを読まないので、要るのは 1 + 10 + 5 = 16 秒で
# ある。PR には短すぎる締切でも、計画には足りる。
new_case
all_approve - | put review
export QUORUM_REVIEW_TIMEOUT=1 QUORUM_REVIEW_GH_TIMEOUT=1 QUORUM_REVIEW_DEADLINE=19
run_review "deadline: a plan needs no time for gh" 0 \
  "$(line approved 3 3 3 0 0 0 0 - "$out/plan.json")" "$repo" plan "$brief" "$out/plan.json"
bad_run "deadline: the same deadline is too short for a PR" pr 12 "$out"

echo "passed: $pass, failed: $failed"
[ "$failed" -eq 0 ]
