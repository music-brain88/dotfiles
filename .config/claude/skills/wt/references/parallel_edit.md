# /wt の同一ファイルの並列編集(区画分け)

このファイルは、`/wt` の司令塔が同じファイルを区画に分けて複数の worker に並列で編集させるときの決まりである。司令塔は、本体の手順4「同一ファイルの並列編集(区画分け)」で区画に分けると決めたとき、各 worker の指示書を書く前と、両方の PR が出たときにこのファイルを Read して従う。決まりの末尾の `[W-nnn]` は、`references/constraints.md` の同じ番号の全文を指す。このファイルの決まりを変えるときも、本体の手順7の最後の決まりのとおり、`references/constraints.md` の同じ番号の全文を同じ PR で直す。区画分けの背景と割り当ての例は `references/rationale.md` の「同一ファイルの並列編集(区画分け)」に、実例は `references/troubleshooting.md` の「同一ファイルを 2 worker で区画分けして並列編集した(merge-tree で事前確認)」に在る。

## 指示書を書くとき

- MUST: 挿入位置は見出しの名前で示して 1 節以上離し、末尾への追記は 1 worker に限り、ほかの区画を「編集禁止区画」と書き、`git diff main -- <file>` で区画の外に差分が無いかを確かめて結果を最終報告に書くことを完了条件に入れる[W-071][W-072][W-073][W-074]

## 両 PR が出たとき

- MUST: 両 PR が出たら、`git fetch origin` のあと `git merge-tree --write-tree --merge-base <base> origin/<A> origin/<B>`(`<base>` は `git merge-base origin/<A> origin/<B>` で引く)の exit code 0 で clean merge を確かめる[W-075]
- SHOULD: 先着 PR のマージの後、後着 PR への main の取り込み(`gh pr update-branch`)は手順 6 のとおり secretary に委ね、区画をまたぐ追記は worker がその場で書かずに最終報告に書き、司令塔が別 Issue に回す[W-076][W-077]
