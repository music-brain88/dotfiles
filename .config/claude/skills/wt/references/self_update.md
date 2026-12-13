# /wt の自己更新(Self-update)

このファイルは、`/wt` の司令塔が SOP に還流する知見(作業者の気づき・`/wtclean` の供養・運用ミス)を Issue にするときの、置き場の順と Issue の書き方の決まりである。司令塔は、本体の手順7「自己更新(Self-update)」で知見を Issue にするときにこのファイルを Read して従う。自分でマージしない決まり(W-121)と、決まりを変えるときに `references/constraints.md` を同じ PR で直す決まりは、本体の手順7に残っている。決まりの末尾の `[W-nnn]` は、`references/constraints.md` の同じ番号の全文を指す。このファイルの決まりを変えるときも、本体の手順7の最後の決まりのとおり、`references/constraints.md` の同じ番号の全文を同じ PR で直す。

## 置き場の順と Issue の書き方

SOP に還流する知見(作業者の気づき・`/wtclean` の供養・運用ミス)の置き場は、機械強制層(`*.sh`・`*.py`・`tools/*`・hook)→ 実務代行層(`agents/secretary.md`)→ オンデマンド参照層(`references/`・`templates/`)→ 常駐判断層(毎回踏む判断分岐のみ。本体の 25,000 バイト・300 行以内)の順で決める。
- MUST: 「再発しうる」かつ「タスク横断的」な知見だけを、上の順で決めた置き場への diff 案として Issue 化する[W-117][W-118]
- MUST: Issue 本文に、llm/context/outcomes.md(未整備なら Issue #395)の外部アウトカム①-③のどれに効くか(無ければ『プロセス改善のみ』)を 1 行で書く[W-119]
- MUST: 実装は issue-first → 委任 → PR → 人間レビュー・マージの既存ゲートを通す[W-120]
