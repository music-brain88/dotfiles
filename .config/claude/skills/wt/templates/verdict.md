# /wt の差し戻しの判定表のテンプレート

このファイルは、`/wt` の司令塔が PR のレビュー指摘を worker に差し戻すときに作る判定表の雛形である。司令塔は、手順6「差し戻しの渡し方」で差し戻すときにこのファイルを Read し、下の「## 決まり」に従って各 thread の判定を決め、4 つのバッククォートで囲んだ範囲の中身のプレースホルダを埋めて(`<sender>` は作業指示と同じ差出人にする)、作業記憶に `<YYYYMMDD>-verdict-<branch-slug>.md` として置く。ファイルの先頭には、本体の手順4「作業物の置き場」の frontmatter を `kind: verdict` で付ける。決まりの末尾の `[W-nnn]` は、`references/constraints.md` の同じ番号の全文を指す。このファイルの決まりを変えるときも、本体の手順7の最後の決まりのとおり、`references/constraints.md` の同じ番号の全文を同じ PR で直す。

## 決まり

- MUST: レビュー指摘の各 thread を判定(直す・一部直す・直さない)し、作業記憶の `<YYYYMMDD>-verdict-<branch-slug>.md` に場所・thread id(`reviewThreads(first:100){nodes{id isResolved line}}`)・判定・やること(足すテスト込み)の表で書く[W-113]
- MUST: 判定表の手順に、返信と resolve(`gh api graphql` の `addPullRequestReviewThreadReply`・`resolveReviewThread`)、amend しないコミット、PR 本文の更新、`ci_wait.sh` の CI 待ち、郵便受けへの【報告】を書く[W-114]
- MUST: 差し戻しは手順5(1)で(W-089 の 300,000 の確認を含む)1 行で送り、起動プロンプトは「<判定表の絶対パス> をあなた自身が読み(サブエージェントに委任しない)、PR #<番号> のレビュー対応として忠実に実行してください。」にする[W-115]
- SHOULD: 「直さない」は理由を返信して resolve させ、仕様の読み違いの指摘は docstring や docs の明文化で応える[W-116]

囲みの「## 判定表」は W-113 の表の様式で、「## 手順」は W-114 の手順の様式である。郵便受けに【報告】を入れる手順は、囲みの「## 手順」の 5 にだけ書く。

````
PR #<番号>(ブランチ <branch-name>)のレビュー指摘を、下の判定表のとおりに直してください。

## 判定表

| 場所 | thread id | 判定 | やること |
|---|---|---|---|
| <file:line> | <thread id> | <直す・一部直す・直さない> | <直す中身と足すテスト。直さないなら返信する理由> |

## 手順

1. 判定が「直す」と「一部直す」の行を、「やること」のとおりに直し、テストを足す。
2. 新しいコミットを積んで push する(amend しない)。PR の本文を、直した後の中身に合わせて更新する。
3. 判定表の thread ごとに、返信してから resolve する:
   ```bash
   gh api graphql -f query='mutation($id: ID!, $body: String!) { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: $id, body: $body}) { comment { id } } }' -f id='<thread id>' -f body='<返信>'
   gh api graphql -f query='mutation($id: ID!) { resolveReviewThread(input: {threadId: $id}) { thread { isResolved } } }' -f id='<thread id>'
   ```
4. push した後に `CI_WAIT_HEAD="$(git rev-parse HEAD)" bash ~/.claude/skills/wt/ci_wait.sh <PR番号>` を run_in_background で呼び、stdout の最後の 1 行と終了コード(0 が pass)で成否を読む。読み方の全文は、作業指示の `## 制約` の CI 待ちの行に従う。
5. 終わったら、直したこと・PR の URL・確かめたことをこの会話に書き、司令塔の郵便受けに 1 行の【報告】を入れる(用件は 600 バイトまでの 1 行)。終了コードが 0 以外で手紙を置けなくても止まらず、会話内の報告に縮退する:
   ```bash
   bash ~/.claude/scripts/claude_mail.sh post report <sender> "<branch>: <一行サマリ>（<PR URL>）"
   ```
````
