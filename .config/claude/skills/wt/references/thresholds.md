# /wt の閾値と worker の窓を変えるときにそろえるファイル

このファイルは、`/wt` の context の閾値か worker の自動の要約の窓を変えるときに、同じ PR でそろえるファイルの一覧である。司令塔は、閾値か窓を変えるときにこのファイルを Read し、一覧のファイルを同じ PR でそろえる。閾値と窓の値は、本体の手順4「worker の自動の要約の窓と context の閾値」に在る。下の決まりの中の「この節」は、本体のその節を指す。決まりの末尾の `[W-nnn]` は `references/constraints.md` の同じ番号の全文を指し、閾値の根拠は `references/rationale.md` の「worker の自動の要約の窓と context の閾値」に在る。このファイルの決まりを変えるときも、本体の手順7の最後の決まりのとおり、`references/constraints.md` の同じ番号の全文を同じ PR で直す。

## 一覧

- MUST: 閾値を変えるときは、この節・手順5(1)・手順9・`templates/worker-brief.md`・`references/` の `handoff.md`・`rationale.md`・`constraints.md`・`tools/herdr-ctx/` の `src/report.rs`(`WORKER_LIMIT_TOKENS`・`COMMANDER_LIMIT_TOKENS`・`COMMANDER_OVERDUE_TOKENS` と助言文)と `README.md`(「### self」「### watch」)を同じ PR でそろえる[W-069]
- MUST: worker の窓を変えるときは、`report.rs` の `WORKER_WINDOW_TOKENS` と README の「### self」を同じ PR でそろえる[W-070]
