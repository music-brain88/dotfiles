#!/usr/bin/env bash
# Tests for commander_rename.sh / 司令塔の名前の付け直し commander_rename.sh のテスト
#
# Every case runs the script in a temporary git repository named "proj" with a
# fake herdr (COMMANDER_RENAME_HERDR), so no real herdr pane is renamed.
# 各ケースは「proj」という名前の一時の git リポジトリで、偽の herdr
# (COMMANDER_RENAME_HERDR)を使ってスクリプトを走らせる。実物の herdr の pane の
# 名前は変えない。
#
# Usage / 使い方: bash .config/claude/skills/wt/tests/commander_rename_test.sh
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
rename="$script_dir/../commander_rename.sh"

root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT

# ---------------------------------------------------------------------------
# Fakes / 偽のコマンド
# FAKE_CURRENT : the name "agent get" reports for the own pane (empty = none)
#                自分の pane の今の名前(空なら名前なし)
# FAKE_TAKEN   : names that "agent rename" refuses with agent_name_taken
#                agent_name_taken で断る名前(空白区切り)
# FAKE_BROKEN  : when set, "agent rename" fails with another error
#                設定すると、agent rename がほかのエラーで失敗する
# FAKE_LOG     : file where the fake writes one line per call / 呼び出しを 1 行ずつ書く
# ---------------------------------------------------------------------------
cat >"$root/herdr" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$FAKE_LOG"
case "$1 $2" in
  'agent get')
    if [ -n "${FAKE_CURRENT:-}" ]; then
      printf '{"result":{"agent":{"agent":"claude","name":"%s","pane_id":"%s"}}}\n' "$FAKE_CURRENT" "$3"
    else
      printf '{"result":{"agent":{"agent":"claude","pane_id":"%s"}}}\n' "$3"
    fi
    ;;
  'agent rename')
    if [ -n "${FAKE_BROKEN:-}" ]; then
      echo '{"error":{"code":"server_error","message":"socket closed"}}' >&2
      exit 1
    fi
    for t in ${FAKE_TAKEN:-}; do
      if [ "$t" = "$4" ]; then
        echo '{"error":{"code":"agent_name_taken","message":"name is taken"}}' >&2
        exit 1
      fi
    done
    ;;
esac
EOF
chmod +x "$root/herdr"

repo="$root/proj"
mkdir -p "$repo"
git -C "$repo" init -q
export COMMANDER_RENAME_HERDR="$root/herdr"
export FAKE_LOG="$root/log"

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

# run_case <name> <expected exit> <expected stdout> <expected stderr substring> [args...]
run_case() {
  local name="$1" want_code="$2" want_out="$3" want_err="$4"
  shift 4
  local out err code=0
  out="$(cd "${CASE_DIR:-$repo}" && "$BASH" "$rename" "$@" 2>"$root/stderr")" || code=$?
  err="$(cat "$root/stderr")"
  local err_ok=0
  if [ -z "$want_err" ]; then
    [ -z "$err" ] && err_ok=1
  else
    [[ "$err" == *"$want_err"* ]] && err_ok=1
  fi
  local ok=0
  [ "$code" = "$want_code" ] && [ "$out" = "$want_out" ] && [ "$err_ok" = 1 ] && ok=1
  report "$name" "$ok" \
    "exit:   got $code, want $want_code" \
    "stdout: got '$out', want '$want_out'" \
    "stderr: got '$err', want '*$want_err*'"
}

# The rename calls the fake received, one per line / 偽が受けた rename の呼び出し
renames() {
  grep '^agent rename ' "$FAKE_LOG" 2>/dev/null || true
}

reset_env() {
  unset FAKE_CURRENT FAKE_TAKEN FAKE_BROKEN CASE_DIR COMMANDER_RENAME_MAX
  export HERDR_PANE_ID='w1:p1'
  rm -f "$FAKE_LOG"
}

reset_env
run_case "free base name is taken" 0 "commander-proj" ""
report "only the own pane is renamed" "$([ "$(renames)" = 'agent rename w1:p1 commander-proj' ] && echo 1 || echo 0)" \
  "renames: $(renames | tr '\n' '|')"

reset_env
export FAKE_TAKEN='commander-proj'
run_case "taken base gets -2" 0 "commander-proj-2" ""

reset_env
export FAKE_TAKEN='commander-proj commander-proj-2'
run_case "taken base and -2 get -3" 0 "commander-proj-3" ""
report "suffixes are tried in order" \
  "$([ "$(renames | tr '\n' '|')" = 'agent rename w1:p1 commander-proj|agent rename w1:p1 commander-proj-2|agent rename w1:p1 commander-proj-3|' ] && echo 1 || echo 0)" \
  "renames: $(renames | tr '\n' '|')"

# The own pane keeps a name it already has: workers of the previous session
# may still push to it.
# 自分の pane が既に持つ名前はそのまま使う(前のセッションの worker がその名前あてに送ってくる)。
for current in commander-proj commander-proj-2 commander-proj-dpp; do
  reset_env
  export FAKE_CURRENT="$current"
  run_case "keeps the current name $current" 0 "$current" ""
  report "no rename when the name is kept ($current)" "$([ -z "$(renames)" ] && echo 1 || echo 0)" \
    "renames: $(renames | tr '\n' '|')"
done

reset_env
export FAKE_CURRENT='claude-feat-x'
run_case "a worker-like name is replaced" 0 "commander-proj" ""

reset_env
run_case "--suffix gives a meaningful suffix" 0 "commander-proj-dpp" "" --suffix dpp

reset_env
export FAKE_TAKEN='commander-proj-dpp'
run_case "--suffix taken gets -2" 0 "commander-proj-dpp-2" "" --suffix dpp

reset_env
run_case "--suffix rejects odd words" 64 "" "--suffix must be" --suffix 'a b'

reset_env
export FAKE_TAKEN='commander-proj commander-proj-2 commander-proj-3' COMMANDER_RENAME_MAX=3
run_case "every candidate taken" 1 "" "every name from commander-proj to commander-proj-3 is taken"

reset_env
export FAKE_BROKEN=1
run_case "another herdr error stops at once" 1 "" "herdr refused to rename to commander-proj"
report "no retry after another error" "$([ "$(renames | wc -l)" -eq 1 ] && echo 1 || echo 0)" \
  "renames: $(renames | tr '\n' '|')"

reset_env
unset HERDR_PANE_ID
run_case "outside herdr" 2 "" "HERDR_PANE_ID is not set"
report "outside herdr calls no herdr" "$([ ! -e "$FAKE_LOG" ] && echo 1 || echo 0)" "log: $(cat "$FAKE_LOG" 2>/dev/null)"

reset_env
mkdir -p "$root/plain"
CASE_DIR="$root/plain"
run_case "outside a git repository" 2 "" "not inside a git repository"

reset_env
unset HERDR_PANE_ID
run_case "--base needs no herdr" 0 "commander-proj" "" --base

reset_env
COMMANDER_RENAME_HERDR="$root/missing-herdr" run_case "no herdr command" 2 "" "herdr is not found"

# ---------------------------------------------------------------------------
# Names herdr accepts (#857) / herdr が受け付ける名前(#857)
# herdr takes only names that start with a lowercase letter, consist of
# lowercase letters, digits, '-' and '_', and are 1 to 32 characters long.
# herdr が受け付ける名前は、先頭が英小文字で、英小文字・数字・「-」・「_」だけ
# から成る 1〜32 文字である。
# ---------------------------------------------------------------------------
# repo_named <directory name>: make a git repository of that name and print its path
# その名前の git リポジトリを作り、パスを出す
repo_named() {
  mkdir -p "$root/named/$1"
  git -C "$root/named/$1" init -q
  printf '%s\n' "$root/named/$1"
}

# The pattern of the names herdr accepts / herdr が受け付ける名前の形
herdr_ok() {
  [[ "$1" =~ ^[a-z][a-z0-9_-]{0,31}$ ]]
}

# base_case <directory name> <expected base>
base_case() {
  reset_env
  CASE_DIR="$(repo_named "$1")"
  run_case "base of '$1'" 0 "$2" "" --base
  report "base of '$1' is a name herdr accepts" "$(herdr_ok "$2" && echo 1 || echo 0)" "base: $2"
}

base_case 'My-Repo' 'commander-my-repo'
base_case 'foo.nvim' 'commander-foo-nvim'
base_case '.github' 'commander-github'
base_case 'snake_case_1' 'commander-snake_case_1'
base_case 'a b' 'commander-a-b'
base_case '日本語' 'commander-repo'
# 19 characters is the longest <repo> that is kept as it is.
# 19 文字が、そのまま使う <repo> のいちばん長い長さである。
base_case 'abcdefghij-12345678' 'commander-abcdefghij-12345678'

# A longer name is cut and gets 4 hex digits of the checksum of the original
# name. Two long names that share their head get different bases.
# それより長い名前は切って、元の名前のチェックサムの 16 進 4 桁を付ける。頭が同じ
# 長い名前の 2 つは、別の base になる。
long_base() {
  (cd "$(repo_named "$1")" && "$BASH" "$rename" --base)
}
long_a="$(long_base 'terraform-aws-modules-foo')"
long_b="$(long_base 'terraform-aws-modules-bar')"
long_upper="$(long_base 'Terraform-AWS-Modules-Foo')"
report "a long name is cut to head + checksum" \
  "$([[ "$long_a" =~ ^commander-terraform-aws-[0-9a-f]{4}$ ]] && echo 1 || echo 0)" "base: $long_a"
report "long names that share their head differ" "$([ "$long_a" != "$long_b" ] && echo 1 || echo 0)" \
  "a: $long_a" "b: $long_b"
report "the checksum is of the original name" "$([ "$long_a" != "$long_upper" ] && echo 1 || echo 0)" \
  "lower: $long_a" "upper: $long_upper"
report "the same long name gives the same base" \
  "$([ "$long_a" = "$(long_base 'terraform-aws-modules-foo')" ] && echo 1 || echo 0)" "base: $long_a"
for name in "$long_a" "$long_b" "$long_a-20"; do
  report "a long base leaves room for -20 ($name)" "$(herdr_ok "$name" && echo 1 || echo 0)" "length: ${#name}"
done

reset_env
CASE_DIR="$(repo_named 'My-Repo')"
run_case "a repository with upper-case letters is named" 0 "commander-my-repo" ""
report "the rename uses the lower-case name" \
  "$([ "$(renames)" = 'agent rename w1:p1 commander-my-repo' ] && echo 1 || echo 0)" "renames: $(renames | tr '\n' '|')"

# A name given by hand before #857 is kept. / #857 より前に手で付けた名前はそのまま使う。
reset_env
CASE_DIR="$(repo_named 'My-Repo')"
export FAKE_CURRENT='commander-my-repo'
run_case "keeps a lower-case name given by hand" 0 "commander-my-repo" ""

# A name of 20 to 22 lower-case characters gave a base herdr accepted before
# #857. A pane that still has it keeps it; a pane without a name gets the cut one.
# 英小文字 20〜22 文字の名前は、#857 より前に herdr が受け付ける base になっていた。
# その名前をまだ持つ pane はそのまま使い、名前の無い pane には切った名前を付ける。
for old_repo in 'abcdefghij-123456789' 'abcdefghij-12345678901'; do
  reset_env
  CASE_DIR="$(repo_named "$old_repo")"
  export FAKE_CURRENT="commander-$old_repo"
  run_case "keeps the uncut name of before #857 (${#old_repo} characters)" 0 "commander-$old_repo" ""
  report "no rename when the uncut name is kept (${#old_repo} characters)" "$([ -z "$(renames)" ] && echo 1 || echo 0)" \
    "renames: $(renames | tr '\n' '|')"
done

# commander-<20 characters>-2 is 32 characters long, so it was accepted too.
# commander-<20 文字>-2 は 32 文字で、これも受け付けられていた。
reset_env
CASE_DIR="$(repo_named 'abcdefghij-123456789')"
export FAKE_CURRENT='commander-abcdefghij-123456789-2'
run_case "keeps the uncut name with a number" 0 "commander-abcdefghij-123456789-2" ""

reset_env
CASE_DIR="$(repo_named 'abcdefghij-12345678901')"
new_name="$(cd "$CASE_DIR" && "$BASH" "$rename")"
report "a pane without a name gets the cut name" \
  "$([[ "$new_name" =~ ^commander-abcdefghij-123-[0-9a-f]{4}$ ]] && echo 1 || echo 0)" "name: $new_name"

# The uncut name of 23 characters or more was never a name herdr accepted.
# 23 文字以上の切る前の名前は、herdr が受け付けたことのない名前である。
reset_env
CASE_DIR="$(repo_named 'abcdefghij-123456789012')"
export FAKE_CURRENT='commander-abcdefghij-123456789012'
new_name="$(cd "$CASE_DIR" && "$BASH" "$rename")"
report "an uncut name over 32 characters is not kept" \
  "$([[ "$new_name" =~ ^commander-abcdefghij-123-[0-9a-f]{4}$ ]] && echo 1 || echo 0)" "name: $new_name"

reset_env
run_case "--suffix rejects upper-case letters" 64 "" "--suffix must be lowercase" --suffix Dpp

reset_env
run_case "--suffix rejects a dot" 64 "" "--suffix must be lowercase" --suffix a.b

# commander-proj-<14 characters>-20 is 32 characters long; one more does not fit.
# commander-proj-<14 文字>-20 が 32 文字で、1 文字増やすと収まらない。
reset_env
run_case "--suffix of the longest length fits" 0 "commander-proj-abcdefghijklmn" "" --suffix abcdefghijklmn
report "the longest --suffix leaves room for -20" "$(herdr_ok 'commander-proj-abcdefghijklmn-20' && echo 1 || echo 0)" ""

reset_env
run_case "--suffix too long is refused" 64 "" "at most 14 characters" --suffix abcdefghijklmno
report "no rename when --suffix is too long" "$([ -z "$(renames)" ] && echo 1 || echo 0)" "renames: $(renames | tr '\n' '|')"

reset_env
CASE_DIR="$(repo_named 'terraform-aws-modules-foo')"
run_case "--suffix has no room after a long base" 64 "" "leaves no room" --suffix x

echo "passed: $pass, failed: $failed"
[ "$failed" -eq 0 ]
