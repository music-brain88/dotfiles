#!/usr/bin/env bash
# Tests for claude_mail.sh / 別の機械の司令塔への呼び鈴 claude_mail.sh のテスト
#
# The real atuin is never called: a fake one is placed first on PATH, and HOME
# points at a temporary directory, so the user's synced data and the real vault
# are never touched. claude_mail.sh and the real close_gate.sh are copied into a
# temporary ~/.claude, because the places always come from close_gate.sh --where.
# 実物の atuin は一度も呼ばない。偽の atuin を PATH の先頭に置き、HOME も一時
# ディレクトリに向けるので、利用者の同期データにも実物の vault にも触らない。
# 置き場は常に close_gate.sh --where で求めるので、claude_mail.sh と本物の
# close_gate.sh を、一時ディレクトリの ~/.claude に複製して使う。
#
# Usage / 使い方: bash .config/claude/scripts/tests/claude_mail_test.sh [name-filter]
#
# The test functions are called by name at the end of the file, and some
# expectations contain literal "$" and "~".
# テスト関数はファイルの末尾で名前から呼ぶ。期待値には文字どおりの「$」と「~」がある。
# shellcheck disable=SC2329,SC2016
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
config_dir="$(cd "$script_dir/../.." && pwd)"
filter="${1:-}"

root="$(mktemp -d)"
trap 'chmod -R u+w "$root" 2>/dev/null || true; rm -rf "$root"' EXIT
root="$(realpath "$root")"

# Isolate from the user's environment / 利用者の環境から切り離す
export HOME="$root/home"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
unset WTCLOSE_VAULT WTCLOSE_PROJECT WTCLOSE_GIT WTCLOSE_NOW
unset CLAUDE_MAIL_SYNC_TIMEOUT CLAUDE_MAIL_KV_TIMEOUT CLAUDE_MAIL_TOTAL_TIMEOUT CLAUDE_MAIL_MACHINE
# What a session has seen goes under $HOME/.local/state / セッションに出したものは $HOME/.local/state に置く
unset XDG_STATE_HOME

mkdir -p "$HOME/.claude/scripts" "$HOME/.claude/skills/wtclose" "$root/bin"
cp "$config_dir/scripts/claude_mail.sh" "$HOME/.claude/scripts/claude_mail.sh"
cp "$config_dir/skills/wtclose/close_gate.sh" "$HOME/.claude/skills/wtclose/close_gate.sh"
mail="$HOME/.claude/scripts/claude_mail.sh"
vault="$HOME/Documents/Obsidian"

# ---------------------------------------------------------------------------
# Fake atuin / 偽の atuin
# FAKE_LOCAL  : the data of one machine / 1 台の機械のデータ
# FAKE_REMOTE : the sync server shared by the machines / 機械どうしが共有するサーバー
# A value set on one machine is readable on another only after both have run
# "atuin sync", as observed with atuin 18.24.4 on 2026-11-24 (#826).
# 片方の機械で置いた値は、両方が atuin sync を実行した後にだけ、もう片方で読める
# (2026-11-24 に atuin 18.24.4 で観測。#826)。
# FAKE_SYNC   : ok | fail | hang | quiet (exit 0 without "Sync complete!")
# FAKE_KV_FAIL: the kv subcommand that fails / 失敗させる kv のサブコマンド
# FAKE_KV_HANG: the kv subcommand that hangs / 止まらせる kv のサブコマンド
# Every call appends its arguments to $FAKE_LOCAL/calls, and every kv call
# appends "<ATUIN_AUTO_SYNC> <arguments>" to $FAKE_LOCAL/kv_env.
# 呼ばれるたびに、引数を $FAKE_LOCAL/calls に足す。kv の呼び出しは、
# 「<ATUIN_AUTO_SYNC> <引数>」も $FAKE_LOCAL/kv_env に足す。
# "kv list -a" prints "<namespace>.<key>" per line, as atuin 18.24.8 does.
# 「kv list -a」は、atuin 18.24.8 と同じく 1 行に「<名前空間>.<キー>」を出す。
# ---------------------------------------------------------------------------
cat >"$root/bin/atuin" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
mkdir -p "$FAKE_LOCAL/state" "$FAKE_LOCAL/pending" "$FAKE_REMOTE"
printf '%s\n' "$*" >>"$FAKE_LOCAL/calls"
[ "$1" != kv ] || printf '%s %s\n' "${ATUIN_AUTO_SYNC-unset}" "$*" >>"$FAKE_LOCAL/kv_env"
apply() { # apply <op file>
  local op ns key
  { IFS= read -r op; IFS= read -r ns; IFS= read -r key; } <"$1"
  mkdir -p "$FAKE_LOCAL/state/$ns"
  if [ "$op" = set ]; then tail -n +4 "$1" >"$FAKE_LOCAL/state/$ns/$key"; else rm -f "$FAKE_LOCAL/state/$ns/$key"; fi
}
next() { printf '%s/%06d' "$1" "$(($(find "$1" -type f | wc -l) + 1))"; }
if [ "$1" = sync ]; then
  case "${FAKE_SYNC:-ok}" in
    ok) ;;
    fail) printf 'Error: could not connect to the server\nLocation: somewhere\n' >&2; exit 1 ;;
    hang) exec sleep 60 ;;
    quiet) echo 'Nothing was done'; exit 0 ;;
  esac
  for f in "$FAKE_LOCAL/pending"/*; do
    [ ! -f "$f" ] || mv "$f" "$(next "$FAKE_REMOTE")"
  done
  rm -rf "$FAKE_LOCAL/state"
  for f in "$FAKE_REMOTE"/*; do [ ! -f "$f" ] || apply "$f"; done
  echo '0/0 up/down to record store'
  echo 'Sync complete! 0 items in history database, force: false'
  exit 0
fi
[ "$1" = kv ] || exit 64
sub="$2"
shift 2
[ "${FAKE_KV_FAIL:-}" != "$sub" ] || { echo "Error: kv $sub is broken" >&2; exit 1; }
[ "${FAKE_KV_HANG:-}" != "$sub" ] || exec sleep 60
ns=default
key=''
all=''
pos=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    -n) ns="$2"; shift ;;
    -a) [ "$sub" = list ] || exit 2; all=1 ;;
    -k) [ "$sub" = set ] || exit 2; key="$2"; shift ;;
    *) pos+=("$1") ;;
  esac
  shift
done
case "$sub" in
  set)
    [ -n "$key" ] || exit 2
    op="$(next "$FAKE_LOCAL/pending")"
    printf 'set\n%s\n%s\n%s\n' "$ns" "$key" "${pos[0]}" >"$op"
    apply "$op"
    ;;
  get) [ ! -f "$FAKE_LOCAL/state/$ns/${pos[0]}" ] || cat "$FAKE_LOCAL/state/$ns/${pos[0]}" ;;
  delete)
    op="$(next "$FAKE_LOCAL/pending")"
    printf 'delete\n%s\n%s\n' "$ns" "${pos[0]}" >"$op"
    apply "$op"
    ;;
  list)
    if [ -n "$all" ]; then
      for d in "$FAKE_LOCAL/state"/*/; do
        [ -d "$d" ] || continue
        for f in "$d"*; do [ ! -f "$f" ] || printf '%s.%s\n' "$(basename "$d")" "$(basename "$f")"; done
      done
    else
      [ ! -d "$FAKE_LOCAL/state/$ns" ] || ls "$FAKE_LOCAL/state/$ns"
    fi
    ;;
  *) exit 64 ;;
esac
EOF
chmod +x "$root/bin/atuin"

# ---------------------------------------------------------------------------
# Fake herdr / 偽の herdr
# The real herdr is never called, so no notification reaches the user's screen.
# Every call appends its arguments to $FAKE_LOCAL/herdr.
# It parses the arguments as herdr 0.9.5 does (observed on 2026-12-16, #955):
# the first one is the title whatever it looks like, and each option takes the
# next argument as its value, even one that starts with "-". Anything else,
# "--body=value" included, exits 2 with "unknown option".
# FAKE_HERDR_FAIL=1 fails; FAKE_HERDR_NOT_SHOWN=1 exits 0 without showing.
# 実物の herdr は呼ばないので、利用者の画面に通知は出ない。呼ばれるたびに引数を
# $FAKE_LOCAL/herdr に足す。
# 引数は herdr 0.9.5 と同じ規則で読む(2026-12-16 に観測。#955)。最初の引数は、
# どんな形でも題として取る。オプションは次の引数を値に取り、「-」で始まる値も受ける。
# 「--body=値」を含むほかの形は、「unknown option」を出して終了コード 2 で終わる。
# FAKE_HERDR_FAIL=1 で失敗し、FAKE_HERDR_NOT_SHOWN=1 で、通知を出さずに 0 で終わる。
# ---------------------------------------------------------------------------
cat >"$root/bin/herdr" <<'EOF'
#!/usr/bin/env bash
mkdir -p "$FAKE_LOCAL"
printf '%s\n' "$*" >>"$FAKE_LOCAL/herdr"
[ "${1:-} ${2:-}" = 'notification show' ] || exit 2
shift 2
[ "$#" -gt 0 ] || { echo 'missing title' >&2; exit 2; }
shift
while [ "$#" -gt 0 ]; do
  case "$1" in
    --body | --sound)
      [ "$#" -ge 2 ] || { printf 'missing value for %s\n' "$1" >&2; exit 2; }
      shift 2
      ;;
    *) printf 'unknown option: %s\n' "$1" >&2; exit 2 ;;
  esac
done
[ -z "${FAKE_HERDR_FAIL:-}" ] || { echo 'Error: herdr is not running' >&2; exit 1; }
shown=true
reason=shown
[ -z "${FAKE_HERDR_NOT_SHOWN:-}" ] || { shown=false; reason=rate_limited; }
printf '{"id":"cli:notification:show","result":{"reason":"%s","shown":%s,"type":"notification_show"}}\n' "$reason" "$shown"
EOF
chmod +x "$root/bin/herdr"
export PATH="$root/bin:$PATH"
[ "$(command -v atuin)" = "$root/bin/atuin" ] || { echo 'the fake atuin is not first on PATH' >&2; exit 1; }

# ---------------------------------------------------------------------------
# PATH without atuin / atuin の無い PATH
# Only the commands the scripts need are linked, so "atuin is missing" can be
# reproduced on a machine that has atuin.
# 必要なコマンドだけを置き、atuin がある機械でも「atuin が無い」を再現する。
# ---------------------------------------------------------------------------
mkdir -p "$root/noatuin-bin" "$root/notimeout-bin"
for c in bash env git sed sort date timeout realpath dirname basename mktemp rm cat grep awk tr head jq; do
  p="$(command -v "$c" 2>/dev/null || true)"
  case "$p" in
    /*)
      ln -s "$p" "$root/noatuin-bin/$c"
      [ "$c" = timeout ] || ln -s "$p" "$root/notimeout-bin/$c"
      ;;
  esac
done

# ---------------------------------------------------------------------------
# Fixtures / fixture
# ---------------------------------------------------------------------------
case_dir=''
alpha=''
beta=''
doc=''

# new_case: a vault, the repositories "alpha" (the sender's) and "beta" (the
# receiver's), one document, and two machines A and B around one server.
# vault と、送る側のリポジトリ alpha・受け取る側の beta・文書 1 枚と、1 つの
# サーバーにつながる 2 台の機械 A・B を作る。
new_case() {
  local r
  case_dir="$(mktemp -d "$root/case.XXXXXX")"
  rm -rf "$vault"
  chmod -R u+w "$HOME/.local/state" 2>/dev/null || true
  rm -rf "$HOME/.local/state/claude_mail"
  alpha="$case_dir/alpha"
  beta="$case_dir/beta"
  for r in alpha beta; do
    mkdir -p "$case_dir/$r" "$vault/AgentMemory/$r" "$vault/AgentMemory/workbench/$r"
    git -C "$case_dir/$r" init -q -b main
    git -C "$case_dir/$r" commit -q --allow-empty -m init
  done
  doc="$vault/AgentMemory/workbench/alpha/20261124-handoff-x.md"
  printf -- '---\ntype: agent-workbench\nkind: handoff\n---\n\n本文\n' >"$doc"
  export FAKE_REMOTE="$case_dir/server"
  on_machine A
}

# on_machine <A|B>: the data and the name of one machine / 1 台の機械のデータと名前
on_machine() {
  export FAKE_LOCAL="$case_dir/machine-$1"
  export CLAUDE_MAIL_MACHINE="host-$1"
}

out=''
err=''
rc=0

# run_in <dir> <command>... / run <dir> <arguments of claude_mail.sh>...
run_in() {
  local dir="$1"
  shift
  rc=0
  (cd "$dir" && "$@") >"$case_dir/out" 2>"$case_dir/err" </dev/null || rc=$?
  out="$(cat "$case_dir/out")"
  err="$(cat "$case_dir/err")"
}
run() {
  local dir="$1"
  shift
  run_in "$dir" bash "$mail" "$@"
}

# raw_set <namespace> <key> <value>: a value written by hand, already synced.
# 手で書かれて、同期も済んだ値。
raw_set() {
  atuin kv set -n "$1" -k "$2" "$3"
  atuin sync >/dev/null
}

sent_key() { sed -n 's/^sent [^ ]* //p' <<<"$1"; }
calls() { cat "$FAKE_LOCAL/calls" 2>/dev/null || true; }
lines() { grep -c '' <<<"$1" || true; }

current=''
failures=0
passed=0

flunk() {
  printf 'FAIL %s: %s\n' "$current" "$1"
  printf '  exit=%s\n  stdout:\n    %s\n  stderr:\n    %s\n' "$rc" "${out//$'\n'/$'\n'    }" "${err//$'\n'/$'\n'    }"
  exit 1
}
assert_exit() { [ "$rc" -eq "$1" ] || flunk "exit code: want $1, got $rc"; }
assert_out_has() { grep -qF -- "$1" <<<"$out" || flunk "stdout lacks: $1"; }
assert_out_lacks() { ! grep -qF -- "$1" <<<"$out" || flunk "stdout unexpectedly has: $1"; }
assert_err_has() { grep -qF -- "$1" <<<"$err" || flunk "stderr lacks: $1"; }
assert_no_out() { [ -z "$out" ] || flunk 'stdout must be empty'; }
assert_no_err() { [ -z "$err" ] || flunk 'stderr must be empty'; }
assert_one_err_line() { [ -n "$err" ] && [ "$(lines "$err")" -eq 1 ] || flunk 'stderr must be one line'; }
# Nothing was written or synced / 何も置かれず、同期もされていない
assert_untouched() {
  ! grep -qE '^(sync|kv (set|delete))' <<<"$(calls)" || flunk "atuin was called: $(calls)"
}

# ---------------------------------------------------------------------------
# send, list, ack / 送る・読む・消す
# ---------------------------------------------------------------------------
test_send_list_ack_across_two_machines() {
  new_case
  run "$alpha" send commander-beta "$doc" 'この文書を読んでほしい'
  assert_exit 0
  assert_no_err
  local key
  key="$(sent_key "$out")"
  [ "$out" = "sent commander-beta $key"$'\n''この呼び鈴は、同じ機械の list には出ない(見るときは list --all)' ] \
    || flunk 'unexpected stdout'
  [[ "$key" =~ ^[0-9]{8}-[0-9]{6}-commander-alpha-[0-9a-f]{8}$ ]] || flunk "unexpected key: $key"
  [ "$(calls | sed -n 1p)" = "$(calls | grep '^kv set -n mail-commander-beta -k ')" ] || flunk 'set must come first'
  [ "$(calls | sed -n 2p)" = 'sync' ] || flunk 'sync must follow set'
  [ "$(lines "$(calls)")" -eq 2 ] || flunk "unexpected calls: $(calls)"
  # The machine that sent it hides it from list, not from list --all.
  # 送った機械では、list には出ず、list --all には出る。
  run "$beta" list
  assert_exit 0
  assert_no_out
  assert_no_err
  run "$beta" list --all
  assert_out_has $'commander-beta\t連絡\tcommander-alpha\thost-A\t'

  on_machine B
  run "$beta" list
  assert_exit 0
  assert_no_err
  [ "$(lines "$out")" -eq 1 ] || flunk 'one bell must be one line'
  assert_out_has "呼び鈴 $key 宛先=commander-beta 差出人=commander-alpha 機械=host-A 時刻=20"
  assert_out_has "文書=$doc 用件=この文書を読んでほしい"
  assert_out_has "bash ~/.claude/scripts/claude_mail.sh ack commander-beta $key"
  run "$beta" list --all
  assert_exit 0
  [ "$(lines "$out")" -eq 2 ] || flunk '--all must show the header and the bell'
  assert_out_has $'commander-beta\t連絡\tcommander-alpha\thost-A\t'
  assert_out_has $'\tこの文書を読んでほしい'

  run "$beta" ack commander-beta "$key"
  assert_exit 0
  assert_no_err
  [ "$out" = "acked commander-beta $key" ] || flunk 'unexpected stdout'
  [ "$(calls | tail -n 1)" = 'sync' ] || flunk 'ack must sync at the end'
  run "$beta" list
  assert_exit 0
  assert_no_out
  [ -f "$doc" ] || flunk 'the document must stay'

  # --all, because list on A never shows it / A の list には元から出ないので、--all で見る
  on_machine A
  run "$alpha" list --all
  assert_exit 0
  assert_no_out
}

test_list_syncs_before_reading() {
  new_case
  run "$alpha" send commander-beta "$doc" '用件'
  on_machine B
  run "$beta" list
  assert_exit 0
  assert_out_has '用件=用件'
  [ "$(calls | sed -n 1p)" = 'sync' ] || flunk 'the first call must be sync'
  [ "$(calls | sed -n 2p)" = 'kv list -n mail-commander-beta' ] || flunk 'list must come after sync'
}

test_list_is_silent_without_bells() {
  new_case
  run "$beta" list
  assert_exit 0
  assert_no_out
  assert_no_err
}

test_list_reads_only_its_own_address() {
  new_case
  run "$beta" send commander-alpha "$doc" 'alpha あて'
  run "$alpha" send commander-beta "$doc" 'beta あて'
  on_machine B
  run "$beta" list
  assert_out_has 'beta あて'
  assert_out_lacks 'alpha あて'
  run "$beta" list --to commander-alpha
  assert_out_has 'alpha あて'
  assert_out_lacks 'beta あて'
}

test_list_prints_oldest_first() {
  new_case
  raw_set mail-commander-beta 20261124-090016-commander-alpha-00000002 $'v1\tcommander-alpha\t2026-11-24T09:00:16+0900\tAgentMemory/workbench/alpha/20261124-handoff-x.md\t後'
  raw_set mail-commander-beta 20261124-090015-commander-alpha-00000009 $'v1\tcommander-alpha\t2026-11-24T09:00:15+0900\tAgentMemory/workbench/alpha/20261124-handoff-x.md\t先'
  run "$beta" list
  assert_exit 0
  [[ "$(sed -n 1p <<<"$out")" == *'用件=先 '* ]] || flunk 'the older bell must come first'
  [[ "$(sed -n 2p <<<"$out")" == *'用件=後 '* ]] || flunk 'the newer bell must come second'
}

# fake_clock: a date in $case_dir/bin whose "now" is $FAKE_EPOCH.
# 現在時刻が $FAKE_EPOCH になる date を $case_dir/bin に置く。
fake_clock() {
  mkdir -p "$case_dir/bin"
  printf '#!/usr/bin/env bash\n[[ " $* " == *" -d "* ]] && exec %s "$@"\nexec %s -d "@$FAKE_EPOCH" "$@"\n' \
    "$(command -v date)" "$(command -v date)" >"$case_dir/bin/date"
  chmod +x "$case_dir/bin/date"
}

# Machines in different time zones: the order is the order of sending, and the
# time shown keeps the sender's own offset.
# タイムゾーンの違う機械から送っても、並びは送った順になり、表示する時刻は差出人の
# 時差のまま残る。
test_order_does_not_depend_on_the_time_zone() {
  new_case
  fake_clock
  FAKE_EPOCH=1795478415 run_in "$alpha" env TZ=JST-9 "PATH=$case_dir/bin:$PATH" bash "$mail" send commander-beta "$doc" '先'
  assert_exit 0
  FAKE_EPOCH=1795478425 run_in "$alpha" env TZ=UTC0 "PATH=$case_dir/bin:$PATH" bash "$mail" send commander-beta "$doc" '後'
  assert_exit 0
  on_machine B
  run "$beta" list
  assert_exit 0
  [[ "$(sed -n 1p <<<"$out")" == *'時刻=2026-11-24T09:00:15+0900 '*'用件=先 '* ]] || flunk 'the bell sent first must come first'
  [[ "$(sed -n 2p <<<"$out")" == *'時刻=2026-11-24T00:00:25+0000 '*'用件=後 '* ]] || flunk 'the bell sent later must come second'
}

test_two_sends_in_the_same_second_do_not_collide() {
  new_case
  fake_clock
  export FAKE_EPOCH=1795478415 # 2026-11-24T00:00:15Z
  local k1 k2
  run_in "$alpha" env "PATH=$case_dir/bin:$PATH" bash "$mail" send commander-beta "$doc" '1 通目'
  assert_exit 0
  k1="$(sent_key "$out")"
  run_in "$alpha" env "PATH=$case_dir/bin:$PATH" bash "$mail" send commander-beta "$doc" '2 通目'
  assert_exit 0
  k2="$(sent_key "$out")"
  [[ "$k1" == 20261124-000015-* && "$k2" == 20261124-000015-* ]] || flunk "the fake date did not take effect: $k1 $k2"
  [ "$k1" != "$k2" ] || flunk 'the keys collide'
  on_machine B
  run "$beta" list
  [ "$(lines "$out")" -eq 2 ] || flunk 'both bells must be there'
}

test_suffixed_commanders_read_the_plain_address() {
  new_case
  run "$alpha" send commander-beta-2 "$doc" '用件'
  assert_exit 1
  assert_err_has '宛先は herdr の名前ではなく、commander-<--where project> で書く'
  assert_untouched
}

# ---------------------------------------------------------------------------
# Values / 値
# ---------------------------------------------------------------------------
test_subject_round_trips_with_separators_and_japanese() {
  new_case
  local subject
  for subject in \
    'a|b,c;d:e=f' \
    '{"json": "風", "k": [1]}' \
    "シングル'とダブル\"と \`バッククォート\` と \$HOME と \\n" \
    '--先頭がハイフン' \
    '日本語と  二重の空白と末尾の空白 ' \
    '用件=を含む | 読んで対応したら: を含む'; do
    new_case
    run "$alpha" send commander-beta "$doc" "$subject"
    assert_exit 0
    on_machine B
    run "$beta" list
    assert_exit 0
    [ "$(lines "$out")" -eq 1 ] || flunk 'one bell must be one line'
    assert_out_has "用件=$subject | 読んで対応したら: bash"
  done
}

test_value_holds_no_body_and_a_vault_relative_path() {
  new_case
  run "$alpha" send commander-beta "$doc" '用件'
  local value
  value="$(cat "$FAKE_LOCAL/state/mail-commander-beta/$(sent_key "$out")")"
  [ "$(lines "$value")" -eq 1 ] || flunk 'the value must be one line'
  [[ "$value" == v2$'\t'commander-alpha$'\t'20*$'\t'host-A$'\t'notice$'\t'AgentMemory/workbench/alpha/20261124-handoff-x.md$'\t'用件 ]] || flunk "unexpected value: $value"
  [[ "$value" != *本文* && "$value" != *"$HOME"* ]] || flunk "the value leaks the body or a local path: $value"
}

test_subject_with_a_tab_written_by_hand_is_not_cut() {
  new_case
  raw_set mail-commander-beta 20261124-090015-commander-alpha-00000001 $'v1\tcommander-alpha\t2026-11-24T09:00:15+0900\tAgentMemory/workbench/alpha/20261124-handoff-x.md\t前\t\t後\033[31m'
  run "$beta" list
  assert_exit 0
  assert_out_has '用件=前  後 [31m'
}

test_subject_refusals() {
  new_case
  local bad
  for bad in '' '   ' $'改行\nあり' $'タブ\tあり' $'制御\033[31m文字' "$(printf 'あ%.0s' $(seq 1 201))"; do
    run "$alpha" send commander-beta "$doc" "$bad"
    assert_exit 1
    assert_one_err_line
    assert_err_has '用件を拒否した'
    assert_no_out
    assert_untouched
  done
  run "$alpha" send commander-beta "$doc" "$(printf 'あ%.0s' $(seq 1 200))"
  assert_exit 0
}

test_broken_values_are_shown_and_can_be_acked() {
  new_case
  local i=0 key value
  for value in \
    'plain text' \
    $'v2\tcommander-alpha\t2026-11-24T09:00:15+0900\tAgentMemory/workbench/a.md\t用件' \
    $'v1\tcommander-alpha\t2026-11-24T09:00:15+0900\tAgentMemory/workbench/a.md' \
    $'v1\tsomeone\t2026-11-24T09:00:15+0900\tAgentMemory/workbench/a.md\t用件' \
    $'v1\tcommander-alpha\tyesterday\tAgentMemory/workbench/a.md\t用件' \
    $'v1\tcommander-alpha\t2026-11-24T09:00:15+0900\tAgentMemory/workbench/../../x.md\t用件' \
    $'v1\tcommander-alpha\t2026-11-24T09:00:15+0900\t/etc/passwd\t用件' \
    $'v1\tcommander-alpha\t2026-11-24T09:00:15+0900\tAgentMemory/workbench/a.md\t用件\n2 行目'; do
    new_case
    i=$((i + 1))
    key="20261124-09001$i-commander-alpha-00000001"
    raw_set mail-commander-beta "$key" "$value"
    run "$beta" list
    assert_exit 0
    [ "$(lines "$out")" -eq 1 ] || flunk "value $i must be shown as one line"
    assert_out_has "呼び鈴 $key 宛先=commander-beta 値の形が合わない"
    assert_out_lacks 'passwd'
    run "$beta" ack commander-beta "$key"
    assert_exit 0
  done
}

test_malformed_key_is_reported_on_stderr_only() {
  new_case
  raw_set mail-commander-beta 'handmade' 'x'
  run "$beta" list
  assert_exit 0
  assert_no_out
  assert_one_err_line
  assert_err_has '形の合わないキーがある: handmade'
}

# ---------------------------------------------------------------------------
# Documents / 文書
# ---------------------------------------------------------------------------
test_missing_body_is_shown_and_the_bell_stays() {
  new_case
  run "$alpha" send commander-beta "$doc" '用件'
  local key
  key="$(sent_key "$out")"
  rm "$doc"
  on_machine B
  run "$beta" list
  assert_exit 0
  assert_out_has "文書=$doc (本文がまだ届いていない。届くまで ack しない) 用件=用件"
  assert_out_lacks 'claude_mail.sh ack'
  printf '本文\n' >"$doc"
  run "$beta" list
  assert_out_lacks 'まだ届いていない'
  assert_out_has "claude_mail.sh ack commander-beta $key"
}

# The receiver checks the real path too: a link in its own workbench may point
# anywhere. The bell stays, but neither the path nor the ack is offered.
# 受け取る側も実体のパスを確かめる。自分の作業記憶の中のリンクは、どこでも指せる
# ためである。呼び鈴は残すが、パスも ack の案内も出さない。
test_document_pointing_outside_is_not_offered_to_the_reader() {
  new_case
  run "$alpha" send commander-beta "$doc" '用件'
  local key target
  key="$(sent_key "$out")"
  printf 'x\n' >"$case_dir/outside.md"
  printf 'x\n' >"$vault/AgentMemory/alpha/memory.md"
  on_machine B
  for target in "$case_dir/outside.md" "$vault/AgentMemory/alpha/memory.md"; do
    ln -sfn "$target" "$doc"
    run "$beta" list
    assert_exit 0
    assert_no_err
    [ "$(lines "$out")" -eq 1 ] || flunk 'one bell must be one line'
    assert_out_has "呼び鈴 $key 宛先=commander-beta"
    assert_out_has '文書が作業記憶の外を指している。読まない'
    assert_out_lacks '文書='
    assert_out_lacks "$target"
    assert_out_lacks 'claude_mail.sh ack'
    assert_out_lacks 'まだ届いていない'
  done
  # A folder that is a link out of the workbench / 作業記憶の外を指すフォルダ
  mkdir -p "$case_dir/elsewhere"
  printf 'x\n' >"$case_dir/elsewhere/${doc##*/}"
  mv "${doc%/*}" "$case_dir/kept"
  ln -s "$case_dir/elsewhere" "${doc%/*}"
  run "$beta" list
  assert_exit 0
  assert_out_has '文書が作業記憶の外を指している。読まない'
  assert_out_lacks '文書='
  # The bell was kept all along / 呼び鈴は残っている
  rm "${doc%/*}"
  mv "$case_dir/kept" "${doc%/*}"
  ln -sfn ../beta/real.md "$doc"
  printf 'x\n' >"$vault/AgentMemory/workbench/beta/real.md"
  run "$beta" list
  assert_out_has "文書=$doc 用件=用件"
  assert_out_has "claude_mail.sh ack commander-beta $key"
}

test_document_that_is_not_a_regular_md_is_not_offered_to_the_reader() {
  new_case
  run "$alpha" send commander-beta "$doc" '用件'
  printf 'x\n' >"$vault/AgentMemory/workbench/alpha/note.txt"
  ln -sfn note.txt "$doc"
  on_machine B
  run "$beta" list
  assert_exit 0
  assert_out_has '文書が通常の md ファイルではない。読まない'
  assert_out_lacks '文書='
  assert_out_lacks 'claude_mail.sh ack'
  rm "$doc"
  mkdir "$doc"
  run "$beta" list
  assert_out_has '文書が通常の md ファイルではない。読まない'
  rmdir "$doc"
  ln -s nowhere.md "$doc"
  run "$beta" list
  assert_out_has '文書が実在しないファイルを指している。読まない'
  assert_out_lacks '文書='
  assert_out_lacks 'まだ届いていない'
}

test_document_refusals() {
  new_case
  printf 'x\n' >"$case_dir/outside.md"
  printf 'x\n' >"$vault/AgentMemory/alpha/memory.md"
  printf 'x\n' >"$vault/AgentMemory/workbench/alpha/note.txt"
  mkdir -p "$vault/AgentMemory/workbench/alpha/dir.md" "$vault/AgentMemory/workbench-evil"
  printf 'x\n' >"$vault/AgentMemory/workbench-evil/x.md"
  ln -s "$case_dir/outside.md" "$vault/AgentMemory/workbench/alpha/link.md"
  local bad
  for bad in "$case_dir/outside.md" "$vault/AgentMemory/alpha/memory.md" \
    "$vault/AgentMemory/workbench/alpha/note.txt" "$vault/AgentMemory/workbench/alpha/dir.md" \
    "$vault/AgentMemory/workbench-evil/x.md" "$vault/AgentMemory/workbench/alpha/link.md" \
    "$vault/AgentMemory/workbench/alpha/../../alpha/memory.md" \
    "$vault/AgentMemory/workbench/alpha/none.md" ''; do
    run "$alpha" send commander-beta "$bad" '用件'
    assert_exit 1
    assert_one_err_line
    assert_err_has '文書を拒否した'
    assert_no_out
    assert_untouched
  done
}

test_document_may_be_relative_and_of_another_project() {
  new_case
  printf 'x\n' >"$vault/AgentMemory/workbench/beta/日本語 の名前.md"
  (cd "$alpha" && ln -s "$vault/AgentMemory/workbench/beta" wb)
  run "$alpha" send commander-beta 'wb/日本語 の名前.md' '用件'
  assert_exit 0
  on_machine B
  run "$beta" list
  assert_out_has "文書=$vault/AgentMemory/workbench/beta/日本語 の名前.md 用件"
}

# ---------------------------------------------------------------------------
# Addresses and keys / 宛先とキー
# ---------------------------------------------------------------------------
test_address_refusals() {
  new_case
  local bad
  for bad in '' beta mail-commander-beta commander- commander-.. 'commander-../beta' 'commander-beta x' $'commander-beta\nx' '-n' commander-ベータ; do
    run "$alpha" send "$bad" "$doc" '用件'
    assert_exit 1
    assert_one_err_line
    assert_err_has '宛先を拒否した'
    assert_untouched
    run "$alpha" ack "$bad" 20261124-090015-commander-alpha-00000001
    assert_exit 1
    assert_untouched
  done
}

test_send_refuses_an_address_unknown_to_the_vault() {
  new_case
  local bad
  for bad in commander-gamma commander-Beta; do
    run "$alpha" send "$bad" "$doc" '用件'
    assert_exit 1
    assert_one_err_line
    assert_err_has "vault に AgentMemory/${bad#commander-} が無い"
    assert_err_has '宛先は herdr の名前ではなく、commander-<--where project> で書く'
    assert_untouched
  done
}

test_ack_refuses_bad_and_unknown_keys() {
  new_case
  run "$alpha" send commander-beta "$doc" '用件'
  local key bad
  key="$(sent_key "$out")"
  : >"$FAKE_LOCAL/calls"
  for bad in '' '*' "$key*" "${key%?}" "$key $key" '-n' --all 20261124-090015-commander-alpha-ffffffff; do
    run "$beta" ack commander-beta "$bad"
    assert_exit 1
    assert_one_err_line
    assert_err_has 'キーを拒否した'
    assert_untouched
  done
  # The key is in another namespace / キーが別の名前空間にある
  run "$beta" ack commander-alpha "$key"
  assert_exit 1
  assert_untouched
  on_machine B
  run "$beta" list
  assert_out_has "$key"
}

test_ack_deletes_only_one_bell() {
  new_case
  run "$alpha" send commander-beta "$doc" '1 通目'
  local key
  key="$(sent_key "$out")"
  run "$alpha" send commander-beta "$doc" '2 通目'
  run "$beta" ack commander-beta "$key"
  assert_exit 0
  on_machine B
  run "$beta" list
  assert_out_lacks '1 通目'
  assert_out_has '2 通目'
}

test_overrides_of_the_gate_are_ignored() {
  new_case
  mkdir -p "$case_dir/other/AgentMemory/workbench/alpha" "$case_dir/other/AgentMemory/beta"
  printf 'x\n' >"$case_dir/other/AgentMemory/workbench/alpha/x.md"
  run_in "$alpha" env "WTCLOSE_VAULT=$case_dir/other" bash "$mail" send commander-beta "$case_dir/other/AgentMemory/workbench/alpha/x.md" '用件'
  assert_exit 1
  assert_err_has '文書を拒否した'
  run_in "$alpha" env WTCLOSE_PROJECT=beta WTCLOSE_NOW=broken WTCLOSE_GIT=false bash "$mail" send commander-beta "$doc" '用件'
  assert_exit 0
  [[ "$(sent_key "$out")" == *-commander-alpha-* ]] || flunk 'the sender must not come from WTCLOSE_PROJECT'
}

# ---------------------------------------------------------------------------
# list never stops the hook or the gate / list は hook と検問を止めない
# ---------------------------------------------------------------------------
assert_list_gives_up() { # <reason>
  assert_exit 0
  assert_no_out
  assert_one_err_line
  assert_err_has "$1"
}

test_list_when_sync_fails() {
  new_case
  # A v1 bell is visible here, so no output means that list gave up.
  # v1 の呼び鈴はここで見えるので、何も出ないことは、list が諦めたことを表す。
  raw_set mail-commander-beta 20261124-090015-commander-alpha-00000001 "$(v1 '用件')"
  FAKE_SYNC=fail run "$beta" list
  assert_list_gives_up 'atuin sync が失敗した(終了コード 1: Error: could not connect to the server)'
}

test_list_when_sync_times_out() {
  new_case
  local before=$SECONDS
  CLAUDE_MAIL_SYNC_TIMEOUT=1 FAKE_SYNC=hang run "$beta" list
  assert_list_gives_up 'atuin sync が時間切れになった'
  [ $((SECONDS - before)) -lt 10 ] || flunk 'the timeout did not cut the sync'
}

test_list_when_sync_ends_without_the_completion_line() {
  new_case
  FAKE_SYNC=quiet run "$beta" list
  assert_list_gives_up 'atuin sync が「Sync complete!」を出さずに終わった(Nothing was done)'
}

test_list_without_atuin() {
  new_case
  run_in "$beta" env "PATH=$root/noatuin-bin" bash "$mail" list
  assert_list_gives_up 'atuin が無い'
}

test_list_without_timeout() {
  new_case
  run_in "$beta" env "PATH=$root/notimeout-bin:$root/bin" "$(command -v bash)" "$mail" list
  assert_list_gives_up 'timeout コマンドが無い'
  assert_untouched
}

test_list_when_kv_list_fails() {
  new_case
  FAKE_KV_FAIL='list' run "$beta" list
  assert_list_gives_up 'atuin kv list が失敗した(終了コード 1: Error: kv list is broken)'
}

test_list_when_kv_get_fails_still_shows_the_key() {
  new_case
  run "$alpha" send commander-beta "$doc" '用件'
  local key
  key="$(sent_key "$out")"
  FAKE_KV_FAIL='get' run "$beta" list
  assert_exit 0
  [ "$(lines "$out")" -eq 1 ] || flunk 'one bell must be one line'
  assert_out_has "呼び鈴 $key 宛先=commander-beta 値を読めなかった(atuin kv get が失敗した"
}

test_list_total_time_is_bounded() {
  new_case
  local i before
  for i in 1 2 3 4 5 6; do
    raw_set mail-commander-beta "20261124-09001$i-commander-alpha-00000001" $'v1\tcommander-alpha\t2026-11-24T09:00:15+0900\tAgentMemory/workbench/alpha/20261124-handoff-x.md\t用件'
  done
  before=$SECONDS
  CLAUDE_MAIL_TOTAL_TIMEOUT=3 FAKE_KV_HANG='get' run "$beta" list
  assert_exit 0
  [ $((SECONDS - before)) -lt 8 ] || flunk "took $((SECONDS - before)) s"
  [ "$(lines "$out")" -eq 6 ] || flunk 'every bell must be shown'
  assert_out_has '値を読めなかった(atuin kv get が時間切れになった)'
}

test_list_bad_tunable() {
  new_case
  CLAUDE_MAIL_TOTAL_TIMEOUT=abc run "$beta" list
  assert_list_gives_up 'CLAUDE_MAIL_TOTAL_TIMEOUT'
  CLAUDE_MAIL_TOTAL_TIMEOUT=0 run "$alpha" send commander-beta "$doc" '用件'
  assert_exit 2
  assert_untouched
}

test_list_when_the_gate_is_broken() {
  new_case
  mkdir -p "$case_dir/claude/scripts" "$case_dir/claude/skills/wtclose"
  cp "$mail" "$case_dir/claude/scripts/claude_mail.sh"
  printf 'exit 1\n' >"$case_dir/claude/skills/wtclose/close_gate.sh"
  run_in "$beta" bash "$case_dir/claude/scripts/claude_mail.sh" list
  assert_list_gives_up 'close_gate.sh --where が失敗した(終了コード 1)'
  assert_untouched
}

# An unexpected failure must not stop the hook either / 想定外の失敗でも hook を止めない
test_list_unexpected_failure_exits_0() {
  new_case
  mkdir -p "$case_dir/bin"
  printf '#!/usr/bin/env bash\nexit 7\n' >"$case_dir/bin/sort"
  chmod +x "$case_dir/bin/sort"
  run_in "$beta" env "PATH=$case_dir/bin:$PATH" bash "$mail" list
  assert_list_gives_up '想定外の失敗'
}

# ---------------------------------------------------------------------------
# Places where nothing can be read / 宛先を求められない場所
# ---------------------------------------------------------------------------
assert_silent() {
  assert_exit 0
  assert_no_out
  assert_no_err
  assert_untouched
}

test_list_is_silent_outside_a_repository() {
  new_case
  mkdir -p "$case_dir/plain"
  run "$case_dir/plain" list
  assert_silent
  run "$case_dir/plain" list --to commander-beta
  assert_silent
}

test_list_is_silent_without_a_vault() {
  new_case
  rm -rf "$vault"
  run "$beta" list
  assert_silent
}

# The SessionStart hook runs in every session: no sync for a repository that has
# no memory in the vault. It still reads this machine's letters without a sync
# (#946). An explicit --to (the gate) still reads.
# SessionStart の hook は全部のセッションで走る。vault に記憶を持たないリポジトリでは
# 同期しない。この機械の手紙は、同期せずに読む(#946)。--to を明示した形(検問)は、
# 今までどおり読む。
assert_no_sync() { ! grep -q '^sync' <<<"$(calls)" || flunk "atuin sync was called: $(calls)"; }

test_list_is_silent_for_a_project_without_memory() {
  new_case
  run "$alpha" send commander-beta "$doc" '用件'
  on_machine B
  mkdir -p "$case_dir/gamma"
  git -C "$case_dir/gamma" init -q -b main
  git -C "$case_dir/gamma" commit -q --allow-empty -m init
  run "$case_dir/gamma" list
  assert_silent
  assert_no_sync
  # A workbench alone is not a memory / 作業記憶だけでは、記憶があることにならない
  mkdir -p "$vault/AgentMemory/workbench/gamma"
  run "$case_dir/gamma" list
  assert_silent
  assert_no_sync
  run "$case_dir/gamma" list --to commander-beta
  assert_exit 0
  assert_out_has '用件=用件'
  mkdir -p "$vault/AgentMemory/gamma"
  : >"$FAKE_LOCAL/calls"
  run "$case_dir/gamma" list
  assert_exit 0
  [ "$(calls | sed -n 1p)" = 'sync' ] || flunk 'a project with memory must sync'
}

test_list_is_silent_in_a_linked_worktree() {
  new_case
  run "$alpha" send commander-beta "$doc" '用件'
  git -C "$beta" worktree add -q -b feat/x "$case_dir/beta-wt"
  on_machine B
  run "$case_dir/beta-wt" list
  assert_silent
  run "$case_dir/beta-wt" list --to commander-beta
  assert_exit 0
  assert_out_has '用件=用件'
}

test_send_outside_a_repository_is_an_environment_problem() {
  new_case
  mkdir -p "$case_dir/plain"
  run "$case_dir/plain" send commander-beta "$doc" '用件'
  assert_exit 2
  assert_one_err_line
  assert_untouched
}

# ---------------------------------------------------------------------------
# send and ack report failures / send と ack は失敗を返す
# ---------------------------------------------------------------------------
test_send_and_ack_without_atuin() {
  new_case
  run_in "$alpha" env "PATH=$root/noatuin-bin" bash "$mail" send commander-beta "$doc" '用件'
  assert_exit 2
  assert_one_err_line
  run_in "$alpha" env "PATH=$root/noatuin-bin" bash "$mail" ack commander-beta 20261124-090015-commander-alpha-00000001
  assert_exit 2
  assert_one_err_line
}

test_send_refuses_a_machine_name_that_breaks_the_value() {
  new_case
  CLAUDE_MAIL_MACHINE='bad name' run "$alpha" send commander-beta "$doc" '用件'
  assert_exit 2
  assert_no_out
  assert_one_err_line
  assert_err_has 'この機械の名前を値に書けない'
  assert_untouched
}

test_send_when_kv_set_fails() {
  new_case
  FAKE_KV_FAIL='set' run "$alpha" send commander-beta "$doc" '用件'
  assert_exit 3
  assert_no_out
  assert_one_err_line
  assert_err_has '呼び鈴は置いていない'
  [ "$(lines "$(calls)")" -eq 1 ] || flunk 'sync must not run'
}

test_send_when_kv_set_times_out() {
  new_case
  CLAUDE_MAIL_KV_TIMEOUT=1 FAKE_KV_HANG='set' run "$alpha" send commander-beta "$doc" '用件'
  assert_exit 3
  assert_err_has '置けたかどうかは分からない'
}

test_send_when_sync_fails_keeps_the_bell_for_the_next_sync() {
  new_case
  FAKE_SYNC=fail run "$alpha" send commander-beta "$doc" '用件'
  assert_exit 4
  assert_out_has 'sent commander-beta '
  [ "$(lines "$out")" -eq 1 ] || flunk 'only a synced send explains where it shows'
  assert_one_err_line
  assert_err_has '送り直さない'
  atuin sync >/dev/null
  on_machine B
  run "$beta" list
  assert_out_has '用件=用件'
}

test_send_when_sync_times_out() {
  new_case
  CLAUDE_MAIL_SYNC_TIMEOUT=1 FAKE_SYNC=hang run "$alpha" send commander-beta "$doc" '用件'
  assert_exit 4
  assert_err_has 'atuin sync が時間切れになった'
}

test_ack_failures() {
  new_case
  run "$alpha" send commander-beta "$doc" '用件'
  local key
  key="$(sent_key "$out")"
  FAKE_KV_FAIL='list' run "$beta" ack commander-beta "$key"
  assert_exit 3
  FAKE_KV_FAIL='delete' run "$beta" ack commander-beta "$key"
  assert_exit 3
  assert_err_has '呼び鈴は消していない'
  FAKE_SYNC=fail run "$beta" ack commander-beta "$key"
  assert_exit 4
  assert_out_has "acked commander-beta $key"
  assert_one_err_line
}

test_wrong_usage() {
  new_case
  run "$alpha"
  assert_exit 64
  run "$alpha" frobnicate
  assert_exit 64
  run "$alpha" send commander-beta "$doc"
  assert_exit 64
  run "$alpha" ack commander-beta
  assert_exit 64
  run "$alpha" list --to
  assert_exit 64
  run "$alpha" list extra
  assert_exit 64
  run "$alpha" --help
  assert_exit 0
  assert_out_has 'Exit codes / 終了コード'
  assert_untouched
}

# ---------------------------------------------------------------------------
# post: letters from workers on this machine (#946)
# post: 同じ機械の worker からの手紙(#946)
# ---------------------------------------------------------------------------
posted_key() { sed -n 's/^posted [^ ]* //p' <<<"$1"; }
# post_at <epoch> <arguments of post>: a post at a given time, from beta, so that
# the order of keys does not depend on the random part.
# 決まった時刻に beta から post する。キーの並びを乱数の部分に左右させないため。
post_at() {
  local at="$1"
  shift
  run_in "$beta" env "PATH=$case_dir/bin:$PATH" "FAKE_EPOCH=$at" bash "$mail" post "$@"
}
herdr_calls() { cat "$FAKE_LOCAL/herdr" 2>/dev/null || true; }
assert_kv_without_auto_sync() {
  [ -s "$FAKE_LOCAL/kv_env" ] || flunk 'atuin kv was not called'
  ! grep -qv '^false ' "$FAKE_LOCAL/kv_env" || flunk "atuin kv ran without ATUIN_AUTO_SYNC=false: $(cat "$FAKE_LOCAL/kv_env")"
}
new_repo() { # new_repo <name>: a repository with no memory in the vault / vault に記憶の無いリポジトリ
  mkdir -p "$case_dir/$1"
  git -C "$case_dir/$1" init -q -b main
  git -C "$case_dir/$1" commit -q --allow-empty -m init
}

test_post_puts_a_v2_letter_without_a_sync_or_a_document() {
  new_case
  run "$beta" post report claude-w1 '作業を終えた(PR #1)'
  assert_exit 0
  assert_no_err
  local key value
  key="$(posted_key "$out")"
  [[ "$key" =~ ^[0-9]{8}-[0-9]{6}-claude-w1-[0-9a-f]{8}$ ]] || flunk "unexpected key: $key"
  [ "$(calls)" = "$(calls | grep '^kv set -n mail-commander-beta -k ')" ] || flunk "post must only set: $(calls)"
  assert_kv_without_auto_sync
  value="$(cat "$FAKE_LOCAL/state/mail-commander-beta/$key")"
  [[ "$value" == v2$'\t'claude-w1$'\t'20*$'\t'host-A$'\t'report$'\t'$'\t''作業を終えた(PR #1)' ]] || flunk "unexpected value: $value"
  [ -z "$(herdr_calls)" ] || flunk "a report must not notify: $(herdr_calls)"

  run "$beta" list --no-sync
  assert_exit 0
  assert_no_err
  [ "$(lines "$out")" -eq 1 ] || flunk 'one letter must be one line'
  assert_out_has "【報告】 $key 宛先=commander-beta 差出人=claude-w1 時刻=20"
  assert_out_has "用件=作業を終えた(PR #1) | 扱い終えたら: bash ~/.claude/scripts/claude_mail.sh ack commander-beta $key"
  assert_no_sync
  run "$beta" ack commander-beta "$key"
  assert_exit 0
  run "$beta" list --no-sync
  assert_no_out
}

test_post_consult_notifies_the_decision_maker() {
  new_case
  run "$beta" post consult claude-w1 'A と B のどちらにするか。推奨は A'
  assert_exit 0
  assert_no_err
  local key
  key="$(posted_key "$out")"
  [ "$(lines "$(herdr_calls)")" -eq 1 ] || flunk "one notification: $(herdr_calls)"
  [ "$(herdr_calls)" = 'notification show 【相談】commander-beta あて --body claude-w1: A と B のどちらにするか。推奨は A --sound request' ] \
    || flunk "unexpected notification: $(herdr_calls)"
  run "$beta" list --no-sync
  assert_out_has "【相談】 $key 宛先=commander-beta 差出人=claude-w1"
}

test_post_goes_to_the_main_project_from_a_linked_worktree() {
  new_case
  git -C "$beta" worktree add -q -b feat/x "$case_dir/beta-wt"
  run "$case_dir/beta-wt" post report claude-w1 'worktree から'
  assert_exit 0
  assert_out_has 'posted commander-beta '
  run "$beta" list
  assert_out_has '用件=worktree から'
  : >"$FAKE_LOCAL/calls"
  run "$case_dir/beta-wt" list
  assert_silent
}

test_post_and_list_without_a_vault_or_a_memory() {
  new_case
  new_repo gamma
  run "$case_dir/gamma" post report claude-w1 'gamma の報告'
  assert_exit 0
  assert_out_has 'posted commander-gamma '
  run "$case_dir/gamma" list
  assert_exit 0
  assert_out_has '用件=gamma の報告'
  assert_no_sync
  rm -rf "$vault"
  run "$beta" post report claude-w1 'vault の無い機械から'
  assert_exit 0
  assert_out_has 'posted commander-beta '
  for args in list 'list --to commander-beta' 'list --no-sync'; do
    # shellcheck disable=SC2086 # split on purpose / わざと分ける
    run "$beta" $args
    assert_exit 0
    assert_no_err
    assert_out_has '用件=vault の無い機械から'
    assert_no_sync
  done
}

test_post_refusals_notify_the_decision_maker() {
  new_case
  local bad
  for bad in notice '相談' '' 'Consult'; do
    run "$beta" post "$bad" claude-w1 '用件'
    assert_exit 1
    assert_one_err_line
    assert_err_has '種別を拒否した'
  done
  for bad in feat/x -x '' 'with space' "w$(printf 'x%.0s' $(seq 1 100))" $'w\tx'; do
    run "$beta" post report "$bad" '用件'
    assert_exit 1
    assert_one_err_line
    assert_err_has '差出人を拒否した'
  done
  for bad in '' $'改行\nあり' "$(printf 'あ%.0s' $(seq 1 201))"; do
    run "$beta" post report claude-w1 "$bad"
    assert_exit 1
    assert_err_has '用件を拒否した'
  done
  run "$beta" post report claude-w1
  assert_exit 64
  assert_untouched
  [ -z "$(calls)" ] || flunk "atuin was called: $(calls)"
  [ "$(lines "$(herdr_calls)")" -eq 14 ] || flunk "every refusal must notify: $(herdr_calls)"
  ! grep -qv '^notification show claude_mail.sh: 手紙を置けなかった --body .* --sound request$' <<<"$(herdr_calls)" \
    || flunk "unexpected notification: $(herdr_calls)"
  grep -qF -- '--body feat/x の【報告】: 差出人を拒否した(feat/x)' <<<"$(herdr_calls)" || flunk "the reason is missing: $(herdr_calls)"
  # A body that starts with "-" is passed as it is; herdr takes it as the value.
  # 「-」で始まる本文も、そのまま渡す。herdr は値として受ける。
  grep -qF -- '--body -x の【報告】: 差出人を拒否した(-x)' <<<"$(herdr_calls)" || flunk "a body starting with - is missing: $(herdr_calls)"
}

test_post_failures_notify_the_decision_maker() {
  new_case
  FAKE_KV_FAIL='set' run "$beta" post report claude-w1 '用件'
  assert_exit 3
  assert_no_out
  assert_one_err_line
  assert_err_has '手紙は置いていない'
  grep -qF -- 'の【報告】: atuin kv set が失敗した' <<<"$(herdr_calls)" || flunk "no notification: $(herdr_calls)"
  CLAUDE_MAIL_KV_TIMEOUT=1 FAKE_KV_HANG='set' run "$beta" post consult claude-w1 '用件'
  assert_exit 3
  assert_err_has '手紙を置けたかどうかは分からない'
  mkdir -p "$case_dir/plain"
  run "$case_dir/plain" post report claude-w1 '用件'
  assert_exit 2
  assert_err_has 'git リポジトリの外'
  CLAUDE_MAIL_MACHINE='bad name' run "$beta" post report claude-w1 '用件'
  assert_exit 2
  assert_err_has 'この機械の名前を値に書けない'
  run_in "$beta" env "PATH=$root/noatuin-bin" bash "$mail" post report claude-w1 '用件'
  assert_exit 2
  assert_err_has 'atuin が無い'
  assert_err_has 'herdr が無いので、決定者に通知できなかった'
  [ "$(lines "$(herdr_calls)")" -eq 4 ] || flunk "every failure but the last must notify: $(herdr_calls)"
}

test_post_succeeds_when_the_notification_fails() {
  new_case
  FAKE_HERDR_FAIL=1 run "$beta" post consult claude-w1 '用件'
  assert_exit 0
  assert_out_has 'posted commander-beta '
  assert_one_err_line
  assert_err_has 'herdr notification show が失敗した(終了コード 1: Error: herdr is not running)。決定者に通知できなかった'
}

# herdr exits 0 even when it shows nothing / herdr は、通知を出さなくても 0 で終わる
test_post_reports_a_notification_that_was_not_shown() {
  new_case
  FAKE_HERDR_NOT_SHOWN=1 run "$beta" post consult claude-w1 '用件'
  assert_exit 0
  assert_out_has 'posted commander-beta '
  assert_one_err_line
  assert_err_has 'herdr が通知を出さなかった(理由: rate_limited)。決定者に通知できなかった'
  [ "$(lines "$(herdr_calls)")" -eq 1 ] || flunk "it must not retry: $(herdr_calls)"
  # A refused letter keeps its own exit code / 拒否した手紙の終了コードも変えない
  FAKE_HERDR_NOT_SHOWN=1 run "$beta" post report -x '用件'
  assert_exit 1
  assert_err_has '差出人を拒否した'
  assert_err_has '(理由: rate_limited)'
}

test_post_names_this_machine_by_uname() {
  new_case
  run_in "$beta" env -u CLAUDE_MAIL_MACHINE bash "$mail" post report claude-w1 '用件'
  assert_exit 0
  local value
  value="$(cat "$FAKE_LOCAL/state/mail-commander-beta/$(posted_key "$out")")"
  [[ "$value" == v2$'\t'claude-w1$'\t'*$'\t'"$(uname -n)"$'\t'report$'\t'* ]] || flunk "unexpected machine: $value"
}

# ---------------------------------------------------------------------------
# Which mail list shows / list が出す郵便
# ---------------------------------------------------------------------------
v1() { # v1 <subject>: a bell sent before send wrote v2 / send が v2 で書く前の呼び鈴
  printf 'v1\tcommander-alpha\t2026-11-24T09:00:15+0900\tAgentMemory/workbench/alpha/20261124-handoff-x.md\t%s' "$1"
}
v2() { # v2 <sender> <machine> <kind> <document> <subject>
  printf 'v2\t%s\t2026-11-24T09:00:15+0900\t%s\t%s\t%s\t%s' "$@"
}

test_list_shows_letters_of_this_machine_and_bells_of_others() {
  new_case
  run "$beta" post report w-a 'A の報告'
  raw_set mail-commander-beta 20261124-090000-commander-alpha-00000003 "$(v1 'v1 の連絡')"
  raw_set mail-commander-beta 20261124-090001-commander-alpha-00000001 "$(v2 commander-alpha host-A notice '' 'A からの連絡')"
  on_machine B
  run "$beta" post report w-b 'B の報告'
  raw_set mail-commander-beta 20261124-090002-commander-alpha-00000002 "$(v2 commander-alpha host-B notice '' 'B からの連絡')"

  on_machine A
  run "$beta" list
  assert_exit 0
  assert_no_err
  [ "$(lines "$out")" -eq 3 ] || flunk 'A must see three'
  assert_out_has '用件=A の報告'
  assert_out_has '用件=v1 の連絡'
  assert_out_has '機械=host-B 時刻=2026-11-24T09:00:15+0900 用件=B からの連絡 | 読んで対応したら: bash'
  assert_out_lacks 'B の報告'
  assert_out_lacks 'A からの連絡'

  on_machine B
  run "$beta" list
  [ "$(lines "$out")" -eq 3 ] || flunk 'B must see three'
  assert_out_has '用件=B の報告'
  assert_out_has '用件=v1 の連絡'
  assert_out_has '用件=A からの連絡'
  assert_out_lacks 'A の報告'
  assert_out_lacks 'B からの連絡'

  run "$beta" list --all
  assert_exit 0
  [ "$(lines "$out")" -eq 6 ] || flunk '--all must show the header and all five'
}

test_list_kind_filter() {
  new_case
  run "$beta" post consult w-1 '相談 1'
  run "$beta" post report w-1 '報告 1'
  raw_set mail-commander-beta 20261124-090001-commander-alpha-00000001 "$(v2 commander-alpha host-B notice '' '連絡 1')"
  raw_set mail-commander-beta 20261124-090002-commander-alpha-00000002 'broken'
  run "$beta" list --kind notice
  assert_exit 0
  assert_out_has '連絡 1'
  assert_out_has '値の形が合わない'
  assert_out_lacks '相談 1'
  assert_out_lacks '報告 1'
  run "$beta" list --kind notice,consult
  assert_out_has '連絡 1'
  assert_out_has '相談 1'
  assert_out_lacks '報告 1'
  run "$beta" list --kind consult,report
  assert_out_lacks '連絡 1'
  assert_out_lacks '値の形が合わない'
  assert_out_has '相談 1'
  assert_out_has '報告 1'
  local bad
  for bad in '' bell 'notice,' ',report' 'notice,,report'; do
    run "$beta" list --kind "$bad"
    assert_exit 64
  done
}

test_list_no_sync_reads_only_what_is_here() {
  new_case
  run "$alpha" send commander-beta "$doc" '用件'
  on_machine B
  run "$beta" list --no-sync
  assert_exit 0
  assert_no_out
  assert_no_sync
  assert_kv_without_auto_sync
  run "$beta" list --to commander-beta --no-sync
  assert_no_out
  assert_no_sync
  run "$beta" list
  assert_out_has '用件=用件'
  assert_kv_without_auto_sync
}

test_list_max_counts_the_rest_in_one_line() {
  new_case
  local i
  fake_clock
  for i in 1 2 3; do post_at "$((1795478415 + i))" report w-1 "報告 $i"; done
  : >"$FAKE_LOCAL/calls"
  run "$beta" list --no-sync --max 2
  assert_exit 0
  [ "$(lines "$out")" -eq 3 ] || flunk 'two letters and one line for the rest'
  assert_out_has '報告 1'
  assert_out_has '報告 2'
  assert_out_lacks '報告 3'
  assert_out_has 'ほかに 1 件の値を読んでいない(--max 2 で打ち切った。'
  [ "$(grep -c '^kv get' <<<"$(calls)")" -eq 2 ] || flunk "only two values must be read: $(calls)"
  run "$beta" list --max 0
  assert_exit 64
}

test_v2_values_that_break_the_contract_are_shown_as_broken() {
  new_case
  local i=0 key value
  for value in \
    "$(v2 commander-alpha host-B other '' '種別が違う')" \
    "$(v2 commander-alpha 'host B' notice '' '機械に空白')" \
    "$(v2 '' host-A report '' '差出人が空')" \
    "$(v2 w/1 host-A report '' '差出人に /')" \
    "$(v2 commander-alpha host-B notice AgentMemory/workbench/../../x.md '外を指す')" \
    "$(v2 commander-alpha host-B notice /etc/passwd '絶対パス')" \
    $'v2\tcommander-alpha\t2026-11-24T09:00:15+0900\thost-B\tnotice\t用件だけで欄が足りない' \
    $'v3\tcommander-alpha\t2026-11-24T09:00:15+0900\thost-B\tnotice\t\t版が違う'; do
    new_case
    i=$((i + 1))
    key="20261124-09001$i-commander-alpha-00000001"
    raw_set mail-commander-beta "$key" "$value"
    run "$beta" list
    assert_exit 0
    [ "$(lines "$out")" -eq 1 ] || flunk "value $i must be shown as one line"
    assert_out_has "呼び鈴 $key 宛先=commander-beta 値の形が合わない"
    assert_out_lacks 'passwd'
  done
}

test_v2_bell_with_a_document_and_a_bell_without_the_vault() {
  new_case
  local rel='AgentMemory/workbench/alpha/20261124-handoff-x.md'
  raw_set mail-commander-beta 20261124-090001-commander-alpha-00000001 "$(v2 commander-alpha host-B notice "$rel" '文書つき')"
  run "$beta" list
  assert_exit 0
  assert_out_has "差出人=commander-alpha 機械=host-B 時刻=2026-11-24T09:00:15+0900 文書=$doc 用件=文書つき | 読んで対応したら: bash"
  rm -rf "$vault"
  run "$beta" list --no-sync
  assert_exit 0
  assert_out_has "文書=$rel (この機械に vault が無いので読めない) 用件=文書つき"
  assert_out_lacks 'ack'
}

# ---------------------------------------------------------------------------
# list --all: one table for people / 人が見る 1 つの表
# ---------------------------------------------------------------------------
test_list_all_is_one_table_of_every_address() {
  new_case
  fake_clock
  export FAKE_EPOCH=1795485615 # 2026-11-24T02:00:15Z
  raw_set mail-commander-beta 20261124-020000-w-1-00000001 "$(v2 w-1 host-B consult '' '相談の用件')"
  raw_set mail-commander-beta 20261123-020015-commander-alpha-00000002 $'v1\tcommander-alpha\t2026-11-23T11:00:15+0900\tAgentMemory/workbench/alpha/20261124-handoff-x.md\t一日前の連絡'
  raw_set mail-commander-alpha 20261124-000015-w-2-00000003 "$(v2 w-2 host-A report '' '報告の用件')"
  raw_set mail-commander-a.b 20261124-015915-w-3-00000004 'broken'
  raw_set mail-other 20261124-000000-x-1 'not mail'
  raw_set other.ns 'a.b' 'not mail'
  mkdir -p "$case_dir/plain"
  : >"$FAKE_LOCAL/calls"
  run_in "$case_dir/plain" env "PATH=$case_dir/bin:$PATH" bash "$mail" list --all
  assert_exit 0
  assert_no_err
  local want
  want="$(printf '%s\n' \
    $'宛先\t種別\t差出人\t機械\t置いてから\t用件' \
    $'commander-a.b\t?\t-\t-\t1分\t(値の形が合わない。キー 20261124-015915-w-3-00000004)' \
    $'commander-alpha\t【報告】\tw-2\thost-A\t2時間\t報告の用件' \
    $'commander-beta\t連絡\tcommander-alpha\t-\t1日\t一日前の連絡' \
    $'commander-beta\t【相談】\tw-1\thost-B\t0分\t相談の用件')"
  [ "$out" = "$want" ] || flunk "unexpected table"
  [ "$(calls | sed -n 1p)" = sync ] || flunk '--all must sync first'
  : >"$FAKE_LOCAL/calls"
  : >"$FAKE_LOCAL/kv_env"
  run_in "$case_dir/plain" env "PATH=$case_dir/bin:$PATH" bash "$mail" list --all --no-sync
  [ "$out" = "$want" ] || flunk "unexpected table without a sync"
  assert_no_sync
  assert_kv_without_auto_sync
}

# An address may contain ".<time>-", and a key may contain "." as well
# 宛先は「.<時刻>-」を含みえ、キーも「.」を含みうる
test_list_all_splits_names_that_contain_a_time() {
  new_case
  raw_set mail-commander-foo.20261213-100000-x 20261124-000015-w-2-00000003 "$(v2 w-2 host-A report '' 'foo の報告')"
  raw_set mail-commander-foo 20261213-100000-x.20261124-000016-w-3-00000004 "$(v2 w-3 host-A report '' 'キーに点')"
  run "$beta" list --all --no-sync
  assert_exit 0
  assert_no_err
  assert_out_has $'commander-foo.20261213-100000-x\t【報告】\tw-2\thost-A\t'
  assert_out_has $'\tfoo の報告'
  assert_out_has $'commander-foo\t【報告】\tw-3\thost-A\t'
  assert_out_has $'\tキーに点'
  assert_out_lacks '値を読めなかった'
  assert_out_lacks '値の形が合わない'
}

test_list_all_is_silent_without_mail_and_refuses_other_options() {
  new_case
  run "$beta" list --all
  assert_exit 0
  assert_no_out
  assert_no_err
  local bad
  for bad in '--to commander-beta' '--kind notice' '--max 3' '--session s1'; do
    # shellcheck disable=SC2086 # split on purpose / わざと分ける
    run "$beta" list --all $bad
    assert_exit 64
  done
  FAKE_SYNC=fail run "$beta" list --all
  assert_exit 0
  assert_no_out
  assert_err_has '--no-sync を付けると'
}

# ---------------------------------------------------------------------------
# --session: hand new mail in full, the rest in one line
# --session: 新しい郵便は全文で、残りは 1 行で渡す
# ---------------------------------------------------------------------------
seen_file() { printf '%s/.local/state/claude_mail/seen-%s' "$HOME" "$1"; }

test_session_hands_new_mail_in_full_and_the_rest_in_one_line() {
  new_case
  rm -rf "$HOME/.local/state/claude_mail"
  run "$beta" post report w-1 '1 通目'
  local k1
  k1="$(posted_key "$out")"
  run "$beta" list --no-sync --session s1
  assert_exit 0
  assert_no_err
  [ "$(lines "$out")" -eq 1 ] || flunk 'the first call hands the letter in full'
  assert_out_has '用件=1 通目'
  run "$beta" list --no-sync --session s1
  [ "$out" = '既に渡した未読が 1 通ある(読み直すときは bash ~/.claude/scripts/claude_mail.sh list --no-sync --to commander-beta)' ] \
    || flunk 'the second call must be one line'
  run "$beta" post report w-1 '2 通目'
  run "$beta" list --no-sync --session s1
  [ "$(lines "$out")" -eq 2 ] || flunk 'the new letter in full and one line'
  assert_out_has '用件=2 通目'
  assert_out_lacks '1 通目'
  assert_out_has '既に渡した未読が 1 通ある'
  run "$beta" ack commander-beta "$k1"
  run "$beta" list --no-sync --session s1
  assert_out_has '既に渡した未読が 1 通ある'
  ! grep -qF "$k1" "$(seen_file s1)" || flunk 'an acked key must be forgotten'
  # Another session sees everything / 別のセッションには全部を出す
  run "$beta" list --no-sync --session s2
  assert_out_has '用件=2 通目'
  # A list without --session is not changed / --session の無い list は変わらない
  run "$beta" list --no-sync
  assert_out_has '用件=2 通目'
}

# A broken record hands over everything / 記録が壊れたら全部を渡す
test_session_record_that_is_gone_or_broken_hands_over_everything() {
  new_case
  run "$beta" post report w-1 '用件 1'
  run "$beta" list --no-sync --session s1
  rm -f "$(seen_file s1)"
  run "$beta" list --no-sync --session s1
  assert_out_has '用件=用件 1'
  printf 'garbage\nshown not-a-key\n' >"$(seen_file s1)"
  run "$beta" list --no-sync --session s1
  assert_out_has '用件=用件 1'
  # Permissions do not stop root / root は権限で止まらない
  [ "$(id -u)" -ne 0 ] || return 0
  chmod 000 "$(seen_file s1)"
  run "$beta" list --no-sync --session s1
  assert_out_has '用件=用件 1'
  chmod 600 "$(seen_file s1)"
  chmod 500 "$HOME/.local/state/claude_mail"
  run "$beta" list --no-sync --session s3
  assert_exit 0
  assert_out_has '用件=用件 1'
  assert_err_has '記録できなかった。今出した郵便は次も全文で渡す'
  chmod 700 "$HOME/.local/state/claude_mail"
}

# A record broken in part is dropped as a whole / 一部だけ壊れた記録も、丸ごと捨てる
test_session_record_broken_in_part_hands_over_everything() {
  new_case
  run "$beta" post report w-1 '用件 1'
  local key
  key="$(posted_key "$out")"
  run "$beta" list --no-sync --session s1
  printf 'shown %s\nbroken line\n' "$key" >"$(seen_file s1)"
  run "$beta" list --no-sync --session s1
  assert_exit 0
  assert_out_has '用件=用件 1'
  assert_out_lacks '既に渡した未読'
}

# When the record cannot be written, new mail is shown in full again, and mail
# recorded before stays one line.
# 記録を書けないときは、新しい郵便は次も全文で出し、前に記録できた郵便は 1 行のまま。
test_session_record_that_cannot_be_written_never_hides_new_mail() {
  new_case
  [ "$(id -u)" -ne 0 ] || return 0
  run "$beta" post report w-1 '古い用件'
  run "$beta" list --no-sync --session s1
  chmod 500 "$HOME/.local/state/claude_mail"
  run "$beta" post report w-1 '新しい用件'
  local i
  for i in 1 2; do
    run "$beta" list --no-sync --session s1
    assert_exit 0
    assert_out_has '用件=新しい用件'
    assert_out_lacks '古い用件'
    assert_out_has '既に渡した未読が 1 通ある'
    assert_err_has '今出した郵便は次も全文で渡す(前に記録できた郵便は 1 行のまま)'
  done
  chmod 700 "$HOME/.local/state/claude_mail"
}

test_session_does_not_count_hidden_mail_and_retries_unread_values() {
  new_case
  on_machine B
  run "$beta" post report w-b 'B の報告'
  atuin sync >/dev/null
  on_machine A
  atuin sync >/dev/null
  run "$beta" list --no-sync --session s1
  assert_no_out
  run "$beta" list --no-sync --session s1
  assert_no_out
  grep -q '^hidden ' "$(seen_file s1)" || flunk 'the letter of another machine must be remembered as hidden'
  : >"$FAKE_LOCAL/calls"
  run "$beta" list --no-sync --session s1
  ! grep -q '^kv get' <<<"$(calls)" || flunk 'a hidden key must not be read again'
  run "$beta" post report w-a 'A の報告'
  FAKE_KV_FAIL='get' run "$beta" list --no-sync --session s1
  assert_out_has '値を読めなかった'
  run "$beta" list --no-sync --session s1
  assert_out_has '用件=A の報告'
}

test_session_forgets_old_sessions() {
  new_case
  mkdir -p "$HOME/.local/state/claude_mail"
  : >"$(seen_file old)"
  touch -d '10 days ago' "$(seen_file old)"
  : >"$(seen_file recent)"
  run "$beta" post report w-1 '用件'
  run "$beta" list --no-sync --session s1
  [ ! -e "$(seen_file old)" ] || flunk 'an old record must be removed'
  [ -e "$(seen_file recent)" ] || flunk 'a recent record must stay'
}

test_session_refusals() {
  new_case
  local bad
  for bad in '' '../x' 'a/b' '-x' 'with space'; do
    run "$beta" list --session "$bad"
    assert_exit 64
  done
  run "$beta" list --session s1 --kind notice
  assert_exit 64
}

# ---------------------------------------------------------------------------
# The UserPromptSubmit hook / UserPromptSubmit の hook
# ---------------------------------------------------------------------------
prompt_hook_field() {
  jq -r "[.hooks.UserPromptSubmit[] | select(.hooks[].command | test(\"claude_mail\"))] | if length == 1 then .[0]$1 else error(\"want one entry\") end" \
    "$config_dir/settings.json"
}

# run_hook <dir> <stdin> / settings.json の command を、hook 入力を stdin に渡して走らせる
run_hook() {
  local dir="$1" input="$2" command
  command="$(prompt_hook_field '.hooks[0].command')"
  rc=0
  (cd "$dir" && sh -c "$command") <<<"$input" >"$case_dir/out" 2>"$case_dir/err" || rc=$?
  out="$(cat "$case_dir/out")"
  err="$(cat "$case_dir/err")"
}

test_prompt_hook_hands_unread_mail_to_the_commander() {
  new_case
  local input='{"session_id":"sess-1","hook_event_name":"UserPromptSubmit","prompt":"続けて"}'
  [ "$(prompt_hook_field '.hooks[0].timeout')" -eq 5 ] || flunk 'the hook timeout must be 5 seconds'
  run_hook "$beta" "$input"
  assert_exit 0
  assert_no_out
  assert_no_err
  run "$beta" post consult w-1 '相談の用件'
  run_hook "$beta" "$input"
  assert_exit 0
  assert_no_err
  [ "$(lines "$out")" -eq 2 ] || flunk 'a header and one letter'
  [[ "$(sed -n 1p <<<"$out")" == 郵便受けに未読がある*'決定者の入力ではない'* ]] || flunk 'unexpected header'
  assert_out_has '【相談】 '
  assert_out_has '用件=相談の用件'
  run_hook "$beta" "$input"
  [ "$(lines "$out")" -eq 2 ] || flunk 'a header and one line for what was handed'
  assert_out_has '既に渡した未読が 1 通ある'
  assert_no_sync
  # Without a session id, everything every time / session id が無ければ毎回全部
  run_hook "$beta" '{}'
  assert_out_has '用件=相談の用件'
  run_hook "$beta" 'not json'
  assert_exit 0
  assert_out_has '用件=相談の用件'
  # Workers in a linked worktree get nothing / linked worktree の worker には何も渡さない
  git -C "$beta" worktree add -q -b feat/x "$case_dir/beta-wt"
  run_hook "$case_dir/beta-wt" "$input"
  assert_exit 0
  assert_no_out
}

test_prompt_hook_hands_at_most_ten_letters() {
  new_case
  local i
  fake_clock
  for i in $(seq 1 12); do post_at "$((1795478415 + i))" report w-1 "報告 $i"; done
  run_hook "$beta" '{"session_id":"sess-1"}'
  assert_exit 0
  [ "$(lines "$out")" -eq 12 ] || flunk 'a header, ten letters and one line for the rest'
  assert_out_has '用件=報告 10 '
  assert_out_lacks '用件=報告 11 '
  assert_out_has 'ほかに 2 件の値を読んでいない'
  run_hook "$beta" '{"session_id":"sess-1"}'
  assert_out_has '用件=報告 11 '
  assert_out_has '用件=報告 12 '
  assert_out_has '既に渡した未読が 10 通ある'
}

# A failure never stops the decision maker's prompt / 失敗しても決定者の入力を止めない
test_prompt_hook_never_fails() {
  new_case
  run "$beta" post report w-1 '用件'
  local fault
  for fault in 'FAKE_KV_FAIL=list' 'FAKE_KV_HANG=list' 'CLAUDE_MAIL_TOTAL_TIMEOUT=abc'; do
    # shellcheck disable=SC2163 # the name and the value together / 名前と値をまとめて
    (export "$fault"; run_hook "$beta" '{"session_id":"sess-1"}'; assert_exit 0; assert_no_out; assert_no_err) || exit 1
  done
  mkdir -p "$case_dir/plain"
  run_hook "$case_dir/plain" '{"session_id":"sess-1"}'
  assert_exit 0
  assert_no_out
  assert_no_err
}

# The real gate counts a consult, but not a report (#946)
# 本物の検問は【相談】を数え、【報告】は数えない(#946)
test_gate_notes_consults_but_not_reports() {
  new_case
  run "$beta" post consult w-1 '検問で見る相談'
  run "$beta" post report w-1 '検問で見ない報告'
  printf '#!/usr/bin/env bash\nexit 0\n' >"$case_dir/fake_gh"
  chmod +x "$case_dir/fake_gh"
  mkdir -p "$vault/Zettelkasten/ResearchNotes"
  printf -- '---\nsession_id: s1\nas_of: 2026-11-24 18:00\n---\n\n## 稼働中の worker\n\nなし\n\n## 残っているもの\n\nなし\n\n## 次の入口\n\n- 次\n' \
    >"$vault/AgentMemory/beta/state_commander-beta.md"
  run_in "$beta" env 'WTCLOSE_NOW=2026-11-24 18:30' "WTCLOSE_GH=$case_dir/fake_gh" \
    bash "$HOME/.claude/skills/wtclose/close_gate.sh" --check --session s1
  assert_exit 0
  assert_out_has '検問を通過した'
  assert_out_has '検問で見る相談'
  assert_out_lacks '検問で見ない報告'
}

# ---------------------------------------------------------------------------
# The hook entry and the gate / hook のエントリと検問
# ---------------------------------------------------------------------------
hook_field() {
  jq -r "[.hooks.SessionStart[] | select(.hooks[].command | test(\"claude_mail\"))] | if length == 1 then .[0]$1 else error(\"want one entry\") end" \
    "$config_dir/settings.json"
}

test_hook_entry_shows_bells_and_reasons_on_stdout() {
  new_case
  local command
  command="$(hook_field '.hooks[0].command')"
  [ "$(hook_field '.matcher')" = '^(startup|resume|clear)$' ] || flunk 'unexpected matcher'
  # Longer than the 15 s that list allows itself, plus the kill grace of 1 s.
  # list が自分に許す 15 秒と、kill までの猶予 1 秒より長い。
  [ "$(hook_field '.hooks[0].timeout')" -gt 16 ] || flunk 'the hook timeout is too short'
  run_in "$beta" sh -c "$command"
  assert_exit 0
  assert_no_out
  run "$alpha" send commander-beta "$doc" '用件'
  on_machine B
  run_in "$beta" sh -c "$command"
  assert_exit 0
  assert_out_has '用件=用件'
  FAKE_SYNC=fail run_in "$beta" sh -c "$command"
  assert_exit 0
  assert_out_has 'claude_mail.sh: atuin sync が失敗した'
  assert_no_err
}

# The real gate calls the real claude_mail.sh next to it, with the fake atuin.
# 本物の検問が、隣の本物の claude_mail.sh を、偽の atuin で呼ぶ。
test_gate_shows_the_bell_as_a_note() {
  new_case
  run "$alpha" send commander-beta "$doc" '検問で見る用件'
  local key
  key="$(sent_key "$out")"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$case_dir/fake_gh"
  chmod +x "$case_dir/fake_gh"
  mkdir -p "$vault/Zettelkasten/ResearchNotes"
  printf -- '---\nsession_id: s1\nas_of: 2026-11-24 18:00\n---\n\n## 稼働中の worker\n\nなし\n\n## 残っているもの\n\nなし\n\n## 次の入口\n\n- 次\n' \
    >"$vault/AgentMemory/beta/state_commander-beta.md"
  on_machine B
  run_in "$beta" env 'WTCLOSE_NOW=2026-11-24 18:30' "WTCLOSE_GH=$case_dir/fake_gh" \
    bash "$HOME/.claude/skills/wtclose/close_gate.sh" --check --session s1
  assert_exit 0
  assert_out_has '検問を通過した'
  assert_out_has "呼び鈴 $key 宛先=commander-beta"
  assert_out_has '検問で見る用件'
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
