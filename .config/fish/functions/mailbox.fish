# List the unread mail of every /wt commander, from every machine (#946)
# 全部の /wt の司令塔あての未読を、どの機械のものも一覧する(#946)
#
# The decision maker runs it from anywhere to find mail that no commander has
# picked up yet: worker consults and reports, and bells from other machines.
# It aligns the table of "claude_mail.sh list --all"; --no-sync is passed on.
# 決定者がどこからでも呼び、司令塔がまだ拾っていない郵便(worker の【相談】【報告】と、
# 別の機械からの呼び鈴)を見つける。claude_mail.sh list --all の表を桁ぞろえして
# 出す。--no-sync はそのまま渡す。
function mailbox --description "List unread mail of every /wt commander / 全部の司令塔あての未読を一覧する"
  set -l mail $HOME/.claude/scripts/claude_mail.sh
  if not test -r $mail
    echo "mailbox: $mail が無い" >&2
    return 2
  end
  set -l err_file (mktemp)
  set -l table (bash $mail list --all $argv 2>$err_file)
  set -l rc $status
  set -l problems (cat $err_file)
  rm -f $err_file
  if test (count $problems) -gt 0
    printf '%s\n' $problems >&2
  end
  if test (count $table) -gt 0
    if command -q column
      printf '%s\n' $table | column -t -s \t
    else
      printf '%s\n' $table
    end
  else if test $rc -eq 0; and test (count $problems) -eq 0
    # Say so only when nothing went wrong / 何も問題が無いときだけ「無い」と言う
    echo '未読の郵便は無い'
  end
  return $rc
end
