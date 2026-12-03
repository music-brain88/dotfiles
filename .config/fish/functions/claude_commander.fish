# /wt の司令塔を、自動の要約(auto-compact)の窓 1M で起動する(#865)。
# Launch the /wt commander with a 1M auto-compact window (#865).
#
# Claude Code 2.1.334 から、1M の窓のモデルでも既定(auto)の窓は 400k になり、約 367k で
# 自動の要約が走る。/autocompact と /config は、読み取り専用の ~/.claude/settings.json に
# 保存できない。このため司令塔は、起動のフラグで窓を渡す。
# Since Claude Code 2.1.334 the default (auto) window is 400k even on a 1M model, and
# /autocompact cannot save to the read-only ~/.claude/settings.json, so the commander
# gets its window from the launch flag.
#
# 素の claude は上書きしない。herdr agent start --kind claude は pane の fish に素の
# `claude …` を打ち込むので、claude という名前の関数にすると worker の起動まで 1M になる。
# worker の窓は /wt の SKILL.md が --autocompact 400k で渡す。
# Bare claude is not overridden: herdr agent start --kind claude types a bare `claude …`
# into the pane's fish, so a function named claude would give workers 1M too.
#
# 後に書いた --autocompact が勝つので、引数で別の値を渡せば上書きできる。
# The last --autocompact wins, so an argument can still override the window.
function claude_commander --wraps claude --description "Launch the /wt commander with a 1M auto-compact window / 司令塔を窓 1M で起動する"
  # 環境変数はフラグより優先される / the variable wins over the flag
  if set -q CLAUDE_CODE_AUTO_COMPACT_WINDOW
    echo "claude_commander: CLAUDE_CODE_AUTO_COMPACT_WINDOW=$CLAUDE_CODE_AUTO_COMPACT_WINDOW が --autocompact 1M より優先される" >&2
  end
  command claude --autocompact 1M $argv
end
