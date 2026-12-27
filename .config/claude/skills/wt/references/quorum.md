# /wt の合議の審査(copilot-quorum review)

このファイルは、`/wt` の司令塔が、複数のモデルの合議による審査 `copilot-quorum review` を呼ぶときの決まりである。司令塔は、本体の手順4「計画の審査(合議)」で指示書を書いた後と、本体の手順6「PR のマージ世話」で関所の確認を secretary に委ねる前に、このファイルを Read して従う。決まりの末尾の `[W-nnn]` は、`references/constraints.md` の同じ番号の全文を指す。このファイルの決まりを変えるときも、本体の手順7の最後の決まりのとおり、`references/constraints.md` の同じ番号の全文を同じ PR で直す。決まりの理由・採らなかった案・見直すきっかけは `references/rationale.md` の「合議の審査(copilot-quorum review)」に在る。スクリプトの契約の全文は `~/.claude/skills/wt/quorum_review.sh` の先頭のコメント(`--help` で出る)に、secretary が差分の審査を呼ぶ手順は `~/.claude/agents/secretary.md` の定型 2 に在る。

## 合議を付けるかどうか

- MUST: 司令塔は合議を既定で付け、`/wt` の引数に `--no-quorum` が在る作業単位でだけ外す。合議の結果は、計画でも差分でも関門にしない。司令塔は、結果が否認でも不成立でも、worker の起動・関所・マージの可否の問いを止めない[W-133]
- MUST: 送ってよいリポジトリの確認は `quorum_review.sh` が行う。スクリプトは、許可の一覧 `~/.claude/quorum_allow`(1 行に 1 つ、リポジトリの本体のルートの絶対パス)に無いリポジトリでは、審査を呼ばずに `result=not_allowed` を返す。司令塔は、一覧を自分で書き足さず、合議を呼ばなかったことを決定者への報告に書く[W-134]

## 結果の読み方

`quorum_review.sh` は、stdout の最後の 1 行に `result=<結果> configured=<n> cast=<n> approve=<n> reject=<n> errors=<n> exit=<review の終了コード> cached=<0|1> head=<sha> json=<パス>` を出す。その前に、理由の `reason:` の行(0 行以上)、結果の意味の `meaning:` の行、モデルごとの票の `votes:` の行を出す。スクリプトの終了コードは、結果の行を出せたら結果が何であっても 0 である。終了コード 2 は、引数か設定の誤りでスクリプトが動けなかったことを表し、結果の行は出ない。1 回の呼び出しは長いと 9 分かかるので、Bash の timeout は 600000 にする。

- MUST: 司令塔は、決定者への報告で次の状況を区別して書く。合議が成立しなかった作業単位を、合議を通ったものとして黙って進めない[W-135]

| 状況 | 決定者への報告に書くこと |
|---|---|
| `result=approved`・`result=rejected` | 合議は成立した。票の内訳を書く(下記「差分の審査」) |
| `result=no_quorum` | 「合議は不成立」。`reason:` の行(数えられた票と、設定した票の数)を添える |
| `result=unavailable`、または終了コード 2 | 「合議を呼べなかった」。`reason:` の行(終了コード 2 のときは stderr の行)を添える |
| `result=head_changed` | 「審査の間に先頭のコミットが動いたので、結果を捨てた」。関所を取り直すと、新しいコミットが審査される |
| `result=not_allowed` | 「未許可のリポジトリなので、合議を呼ばなかった」 |
| `--no-quorum` | 「`--no-quorum` で合議を外した」 |

## 計画の審査

- MUST: 司令塔は、指示書のファイルを書いた後、`herdr agent start` の前に、リポジトリの中で次のコマンドを呼ぶ。JSON は、作業記憶に `<YYYYMMDD>-quorum-<branch-slug>-plan.json` の名前で置く。`--focus` に渡す文はスクリプトが決めているので、司令塔は何も足さない[W-136]

  ```bash
  bash ~/.claude/skills/wt/quorum_review.sh plan "$wb/<YYYYMMDD>-brief-<branch-slug>.md" "$wb/<YYYYMMDD>-quorum-<branch-slug>-plan.json"
  ```

- MUST: 司令塔は、JSON の `votes[].reasoning` と `synthesis` を読み、指摘ごとに指示書を直すかどうかを決める。直さなかった指摘は、決定者への報告に書く。結果が否認でも、指示書を直すかどうかは司令塔が決める[W-137]
- MUST: 計画の審査は、1 つの指示書につき 1 回とする。指摘を受けて指示書を直した後に流し直すかどうかは司令塔が決め、流し直すのは 1 回までとする。流し直すときは、JSON の名前を `<YYYYMMDD>-quorum-<branch-slug>-plan-2.json` にする(同じ名前の使える JSON が在ると、スクリプトは審査を呼ばずにそれを再利用する)[W-138]

## 差分の審査

- MUST: 司令塔は、関所の確認を secretary に委ねるときに、PR ごとに「合議を呼ぶ」か「合議は呼ばない」(`--no-quorum` の作業単位)かと、合議の JSON を置くディレクトリ `${XDG_STATE_HOME:-$HOME/.local/state}/quorum_review` をプロンプトに書く。スクラッチパッドは渡さない(セッションが替わると、同じ先頭のコミットがもう一度審査される)。司令塔は、`--focus` に渡す文や自分の見立てを secretary に渡さない。「`--retry` を付ける」と渡すのは、失敗の印で `unavailable`(`cached=1`)が返った PR を呼び直すと決めたときだけにする[W-139]
- MUST: 司令塔は、決定者にマージの可否を聞くときに、投票の内訳を必ず添える。内訳は、`json=` の JSON から読んだ、モデルごとの票(`votes[].model` と `verdict`)・否認の票の理由(`reasoning`)・統合の結論(`synthesis.conclusion`)である。理由が審査の文になっていない票(前置きや道具の呼び出しの文だけの票)は、モデルを名指しし、その票が否認と数えられていることを書く。集計(`result=`)と統合の結論が食い違うときは、片方に寄せず、両方をそのまま見せる[W-140]
- MUST: 司令塔は、差分の JSON(`json=` のパス)を、作業記憶に `<YYYYMMDD>-quorum-<branch-slug>-diff.json` の名前で写す[W-141]
- MUST: `--no-quorum` で合議を外した作業単位が残ったままセッションを締めるときは、状態ファイルの「次の入口」に `- PR #<番号>(<ブランチ名>)は --no-quorum で合議を外した。関所を委ねるときは「合議は呼ばない」と渡す` の形で 1 行書く(`/wtload` が次の司令塔に写すのは「次の入口」だけである)[W-142]
