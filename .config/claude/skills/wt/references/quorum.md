# /wt の合議の審査(copilot-quorum review)

このファイルは、`/wt` の司令塔が、複数のモデルの合議による審査 `copilot-quorum review` を呼ぶときの決まりである。司令塔は、本体の手順4「計画の審査(合議)」で指示書を書いた後と、本体の手順6「PR のマージ世話」で関所の確認を secretary に委ねる前に、このファイルを Read して従う。決まりの末尾の `[W-nnn]` は、`references/constraints.md` の同じ番号の全文を指す。このファイルの決まりを変えるときも、本体の手順7の最後の決まりのとおり、`references/constraints.md` の同じ番号の全文を同じ PR で直す。決まりの理由・採らなかった案・見直すきっかけは `references/rationale.md` の「合議の審査(copilot-quorum review)」に在る。スクリプトの契約の全文は `~/.claude/skills/wt/quorum_review.sh` と `~/.claude/skills/wt/quorum_answer.sh` の先頭のコメント(どちらも `--help` で出る)に、secretary が差分の審査を呼ぶ手順は `~/.claude/agents/secretary.md` の定型 2 に在る。

## 合議を付けるかどうか

- MUST: 司令塔は合議を既定で付け、`/wt` の引数に `--no-quorum` が在る作業単位でだけ外す。合議の結果は、計画でも差分でも関門にしない。司令塔は、結果が否認でも不成立でも、worker の起動・関所・マージの可否の問いを止めない[W-133]
- MUST: 送ってよいリポジトリの確認は `quorum_review.sh` が行う。スクリプトは、許可の一覧 `~/.claude/quorum_allow`(1 行に 1 つ、リポジトリの本体のルートの絶対パス)に無いリポジトリでは、審査を呼ばずに `result=not_allowed` を返す。一覧の実体のパス(symlink を解いた先)が、審査するリポジトリの本体か worktree の中に在るときも、スクリプトは一覧を読まずに `result=not_allowed` を返す(環境変数 `QUORUM_REVIEW_ALLOW` で一覧を差し替えるときも、一覧はリポジトリの外に置く)。司令塔は、一覧を自分で書き足さず、合議を呼ばなかったことを決定者への報告に書く[W-134]

## 結果の読み方

`quorum_review.sh` は、stdout の最後の 1 行に `result=<結果> configured=<n> cast=<n> approve=<n> reject=<n> errors=<n> exit=<review の終了コード> cached=<0|1> head=<sha> json=<パス>` を出す。その前に、理由の `reason:` の行(0 行以上)、結果の意味の `meaning:` の行、モデルごとの票の `votes:` の行を出す。合議が成立したかどうかは、`copilot-quorum review` が JSON の `quorum_met` で返す。既定の定足数は、設定した審査のモデルの過半数である(3 モデルなら 2 票。1 つのモデルが票を入れなくても成立する)。スクリプトは、review の終了コードと `quorum_met` を組にして結果を決め、票の数からは決めない。`configured`・`cast`・`approve`・`reject`・`errors` は報告のための数で、`cast` は `approve` と `reject` の和、`errors` は `configured` から `cast` を引いた数である。`exit=2` は、`result=no_quorum`(定足数に満たず、`quorum_met` が `false` の JSON が残った)と、`result=unavailable`(review が動けなかった)の両方で出るので、成立したかどうかは `result=` で読む。スクリプトの終了コードは、結果の行を出せたら結果が何であっても 0 である。終了コード 2 は、引数か設定の誤りでスクリプトが動けなかったことを表し、結果の行は出ない。1 回の呼び出しは、排他の待ちを含めて 590 秒の内に終わるので、Bash の timeout は 600000 にする。

- MUST: 司令塔は、決定者への報告で次の状況を区別して書く。合議が成立しなかった作業単位を、合議を通ったものとして黙って進めない。`result=no_quorum` の作業単位では、どうするかを決定者に聞き、答えが出たら、その答えを `quorum_answer.sh` で記録に足す(下の表の `no_quorum` の行)[W-135]

| 状況 | 決定者への報告に書くこと |
|---|---|
| `result=approved`・`result=rejected` | 合議は成立した。票の内訳を書く(下記「差分の審査」)。`errors` が 1 以上の回は、票を入れなかったモデルが在る。`reason:` の行(数えなかった票の `verdict` と数)を添える |
| `result=no_quorum` | 「合議は不成立」。承認でも否認でもないので、どうするかを決定者に聞く。`reason:` の行(投じられた票・設定した票の数・数えなかった票の `verdict` と数)を添える。`reason:` の行の `id=nq-…` は、スクリプトが不成立を決定者に渡した記録に書いた行の ID である。決定者の答えが出たら、司令塔は、この ID を写して `bash ~/.claude/skills/wt/quorum_answer.sh nq-0123456789ab rework "直してから出し直す"` の形で答えを足す。2 つ目の引数は、決定者が取った行動で、`proceed`(そのまま進めた)・`rework`(直しに戻した)・`rereview`(審査し直した)のどれかにする。3 つ目の引数は自由な 1 行で、省ける |
| `result=unavailable`、またはスクリプトの終了コード 2 | 「合議を呼べなかった」。`reason:` の行(スクリプトの終了コード 2 のときは stderr の行)を添える。review の終了コードと `quorum_met` が合わない回と、`quorum_met` を返さない古い copilot-quorum の回も、ここに入る |
| `result=head_changed` | 「審査の間に先頭のコミットが動いたので、結果を捨てた」。関所を取り直すと、新しいコミットが審査される |
| `result=not_allowed` | 「未許可のリポジトリなので、合議を呼ばなかった」 |
| `--no-quorum` | 「`--no-quorum` で合議を外した」 |

不成立を決定者に渡した記録は、`${XDG_STATE_HOME:-$HOME/.local/state}/quorum_review/handoffs.jsonl` に在る、追記だけの JSON Lines のファイルである。スクリプトは、新しい審査が `no_quorum` で終わるときに「渡した」の 1 行を書き、司令塔が `quorum_answer.sh` で「答え」の 1 行を足す。状態ファイルには書かない。同じ ID に答えを 2 回足すと、後の行が効いている答えになり、前の行は履歴として残る。記録に無い ID には、`quorum_answer.sh` は行を足さずに終了コード 1 で終わる。記録を書けなかった回は、`reason:` の行にそのことが出て、結果の行は変わらない。

保存した `no_quorum` の JSON は、ほかの結果と同じように再利用される(`cached=1`)。再利用の回は記録に行を足さず、`reason:` の行に、前の回が書いた行の `id=` を出す(前の回が記録を書けていなかったときは、行が無いことを出す。その審査には答えを足せない)。`--retry` を付けても、スクリプトは不成立を審査し直さない(`--retry` が消すのは、失敗の印だけである)。決定者が審査し直すと決めたときは、差分では、司令塔が `json=` のファイルの名前を変えて(または消して)から、関所の確認を委ね直す。計画では、別の JSON の名前を渡す(名前の付け方は W-138 と同じ)。

## 計画の審査

- MUST: 司令塔は、指示書のファイルを書いた後、`herdr agent start` の前に、リポジトリの中で次のコマンドを呼ぶ。指示書のパスには、実際に書いた指示書のファイルを渡す(同じ日の 2 つ目の指示書で名前に `-2` が付いたなら、`-2` の付いたファイルを渡す)。JSON は、作業記憶に、指示書のファイル名の `-brief-` を `-quorum-` に替え、末尾の `.md` を `-plan.json` に替えた名前で置く(指示書が `<YYYYMMDD>-brief-<branch-slug>-2.md` なら、JSON は `<YYYYMMDD>-quorum-<branch-slug>-2-plan.json`)。`--focus` に渡す文はスクリプトが決めているので、司令塔は何も足さない[W-136]

  ```bash
  bash ~/.claude/skills/wt/quorum_review.sh plan "$wb/<実際に書いた指示書のファイル名>" "$wb/<指示書のファイル名から作った JSON の名前>"
  ```

- MUST: 司令塔は、JSON の `votes[].reasoning` と `synthesis` を読み、指摘ごとに指示書を直すかどうかを決める。直さなかった指摘は、決定者への報告に書く。結果が否認でも、指示書を直すかどうかは司令塔が決める[W-137]
- MUST: 計画の審査は、1 つの指示書につき 1 回とする。指摘を受けて指示書を直した後に流し直すかどうかは司令塔が決め、流し直すのは 1 回までとする。流し直すときは、同じ指示書のパスを渡し、JSON の名前の末尾を `-plan-2.json` に替える(指示書が `<YYYYMMDD>-brief-<branch-slug>-2.md` なら、JSON は `<YYYYMMDD>-quorum-<branch-slug>-2-plan-2.json`。同じ名前の使える JSON が在ると、スクリプトは審査を呼ばずにそれを再利用する)[W-138]

## 差分の審査

- MUST: 司令塔は、関所の確認を secretary に委ねるときに、PR ごとに「合議を呼ぶ」か「合議は呼ばない」(`--no-quorum` の作業単位)かと、合議の JSON を置くディレクトリ `${XDG_STATE_HOME:-$HOME/.local/state}/quorum_review` をプロンプトに書く(スクリプトは、その下にリポジトリごとのディレクトリを作って JSON を置く)。マージを委ねるとき(secretary の定型 3)には、合議の指示を渡さない(secretary は、指示が無い PR では合議を呼ばず、関所の確認とマージを続ける)。スクラッチパッドは渡さない(セッションが替わると、同じ先頭のコミットがもう一度審査される)。司令塔は、`--focus` に渡す文や自分の見立てを secretary に渡さない。「`--retry` を付ける」と渡すのは、失敗の印で `unavailable`(`cached=1`)が返った PR を呼び直すと決めたときだけにする[W-139]
- MUST: 司令塔は、決定者にマージの可否を聞くときに、投票の内訳を必ず添える。内訳は、`json=` の JSON から読んだ、モデルごとの票(`votes[].model` と `verdict`)・否認の票の理由(`reasoning`)・統合の結論(`synthesis.conclusion`)である(合議が不成立の回の JSON には、統合の結論が無い)。投じられた票に数えられなかった票は、モデルを名指しし、`verdict` の値(`no_verdict` は判定行の無い応答、`model_error` は応答を得られなかったモデル、`abstain` は棄権)と、その票が承認にも否認にも数えられていないことを書く。合議が成立した回でも書く。集計(`result=`)と統合の結論が食い違うときは、片方に寄せず、両方をそのまま見せる[W-140]
- MUST: 司令塔は、差分の JSON(`json=` のパス)を、作業記憶に `<YYYYMMDD>-quorum-<branch-slug>-diff.json` の名前で写す[W-141]
- MUST: `--no-quorum` で合議を外した作業単位が残ったまま、セッションを締めるときと、途中の状態を書き出すとき(本体の手順9)は、状態ファイルの「次の入口」に `- <ブランチ名> は --no-quorum で合議を外した。関所を委ねるときは「合議は呼ばない」と渡す` の形で 1 行書く。PR が在る作業単位では、ブランチ名の後ろに `(PR #<番号>)` を足す。PR がまだ無い作業単位では、ブランチ名だけで書く(`/wtload` が次の司令塔に写すのは「次の入口」だけである)。`/wtload` は、「次の入口」の行のうち `--no-quorum` の字を持つ行を、作業単位のかたまりより先に `注意:` の行としても出すので、行の中の `--no-quorum` の字を書き換えない[W-142]
