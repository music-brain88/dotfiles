# worker_wait.sh and the Stop hook Reference / worker の手紙の待ち受けと Stop hook の仕様

> 📖 **Reference** — `/wt` の司令塔が worker の手紙を待つスクリプト `~/.claude/skills/wt/worker_wait.sh` と、待ち受けの流し忘れを止める Stop hook `~/.claude/scripts/worker_wait_gate.sh` の事実を書いた参照用の文書です。手紙そのものの仕様は [claude-mail.md](./claude-mail.md) にあります。

## 概要 / Overview

worker は【相談】【報告】を郵便受けに置きますが、手紙が届いても司令塔のターンは始まりません。司令塔のターンを始めるのは、決定者の入力と、司令塔が裏(`run_in_background`)で流したコマンドの終了です。そのため、司令塔は worker に指示か回答を送った後、手紙が届くまで終わらないコマンドを裏で動かしておきます(#958)。同じ worker のものが既に動いていれば、それを使い続けます。

| 部品 | 役割 |
|---|---|
| `worker_wait.sh` | worker 1 つの手紙が届くまで待ち、結果を 1 行で出して終わる |
| `worker_wait_gate.sh` | ターンの終わりに走り、待ち受けの無い worker が在れば 1 回だけ止めて、流すコマンドを知らせる |

裏のコマンドが終わると司令塔の新しいターンが始まることは、Claude Code の hooks の文書に記載がありません。2026-12-17 の司令塔のセッションでは毎回始まりました。

## 待ち受けのスクリプト / worker_wait.sh

```bash
bash ~/.claude/skills/wt/worker_wait.sh <agent> [<差出人>]
```

- `<agent>` は worker の herdr の名前です。名前の無い worker では pane ID を渡し、`<差出人>` に作業指示へ埋めた名前を渡します。この差出人はブランチ名の `/` を `-` にした名前なので、`feat/a-b` と `feat/a/b` の名前の無い worker を同時に動かすと同じになり、待ち受けはどちらの手紙でも終わるため、用件の先頭のブランチ名で見分けます。
- 郵便受けは、worker の居るリポジトリの main のチェックアウトで読みます。居場所は、herdr の `cwd`(pane を開いた場所)を先に見て、git の中でなければ `foreground_cwd`(いま動いているコマンドの場所)を見ます。`/wt` は pane を worktree で開くので、worker が別のリポジトリでコマンドを動かしていても、郵便受けを取り違えません。別のリポジトリで開いた pane から worktree に移って起動した worker では、元のリポジトリの郵便受けを読みます。呼ぶ側の今のディレクトリは使いません。
- worker の居場所が 1 度も分からないまま worker が居なくなったときは、郵便受けを読まずに `gone` で終わります。居場所が分かった後に居なくなったときは、手紙を読んでから終わります。
- worker が休んでも(`idle`・`done`)、手紙が無ければ待ち続けます。worker は CI の結果を待つ間もターンを終えるためです。
- 呼んだ時点で既に手紙が在れば、すぐに終わります。扱い終えた手紙は、流し直す前に `ack` で消します。
- herdr の状態の変化は `herdr agent wait` で待ちます。手紙が届いても herdr の状態は変わらないので、1 回の待ちを `WORKER_WAIT_MAIL_INTERVAL` で区切って郵便受けを読み直します。worker が手紙を置いた後も働き続ける場合、気づくまでの時間は最大でこの値です。

stdout の最後の 1 行が結果です。その前に、手紙の行(`ack` のコマンド付き)か、次の一手の案内が出ます。

```
result=<結果> agent=<agent> status=<herdr の状態> letters=<手紙の数> waited=<秒数>
```

| 結果 | 終了コード | 意味 |
|---|---|---|
| `mail` | 0 | worker の手紙が郵便受けに在る |
| `blocked` | 1 | worker が承認か選択を待っている |
| (結果の行なし) | 2 | スクリプトが動けない(引数の誤り、コマンドが無い、worker の居場所が git の外か分からない)。理由は stderr に出る |
| `gone` | 3 | worker が herdr に居ない |
| `timeout` | 4 | 全体の時間切れ |
| `herdr_error` | 5 | herdr の誤りが続いた。worker の状態は分からない。`herdr agent get` で、herdr が答えることと、worker を待つ必要が在ることを確かめてから流し直す |
| `no_mail` | 6 | 手紙が無いまま休んだ状態が続いた。worker が手紙を置けなかった場合も、ここに入る |

| 環境変数 | 意味 | 既定(秒) |
|---|---|---|
| `WORKER_WAIT_TIMEOUT` | 待ち受け全体を打ち切るまで | 21600 |
| `WORKER_WAIT_MAIL_INTERVAL` | 郵便受けを読み直すまでの、1 回の待ちの上限 | 300 |
| `WORKER_WAIT_REST_GRACE` | 手紙が無いまま休んでいてよい時間。CI の待ち(このリポジトリでは 7〜13 分)より長くする | 1500 |
| `WORKER_WAIT_RETRY_INTERVAL` | herdr の誤りの後に空ける時間。全体の時間切れを越えては空けない | 30 |
| `WORKER_WAIT_RETRIES` | herdr の誤りが続いたときに取り直す回数(秒ではない) | 5 |

## Stop hook / worker_wait_gate.sh

hook は `.config/claude/settings.json` の `hooks.Stop` に登録してあり、全部のセッションのターンの終わりに走ります。

### 止まる条件 / When it stops

次の全部が成り立つとき、hook は終了コード 2 で 1 回止め、流すコマンドを stderr に出します。

1. このセッションが、その worker に `herdr agent start` か `herdr agent prompt` を打っている。
2. その worker の herdr の状態が `working` である。
3. hook 入力の `background_tasks` に、その worker の `worker_wait.sh` が無い。
4. 直前のターンの続行が Stop hook によるものでない(`stop_hook_active` が `true` でない)。
5. 最後の指示より後に、`/wtclose` が呼ばれていない。

待ち受けと数えるのは、終わっていない裏のタスクのうち、コマンドが `worker_wait.sh <名前>` の形でその worker を宛先にするものだけです。`herdr agent wait <名前>` と `herdr agent prompt <名前> … --wait` は数えません。どちらも herdr の状態だけを待つので、worker が CI を待って休むと手紙の前に終わり、`--until blocked` なら手紙が届いても終わらないためです。

宛先は、指示では `herdr agent start`・`herdr agent prompt` の次の語、待ち受けでは `worker_wait.sh` の次の語で見ます。語が `$n` のような変数かオプションのときは、同じコマンドのどこかにその名前が在るかで見ます。`claude-foo` と `claude-foo-2` のように、片方が他方の一部になる名前は取り違えません。hook はシェルの構文を読まず、コマンドを文字列として見るので、引用・コメント・ヒアドキュメントの中の例も、宛先が `working` の worker の名前と一致すれば数えます。
Claude Code は `background_tasks` のコマンドを 1000 字で切り、末尾に `… [+N chars]` を付けます。切られたコマンドは、見える部分で次のように扱います。

| 見える部分 | 扱い |
|---|---|
| `worker_wait.sh` の宛先が、この worker の名前である | 待ち受けと数える |
| `worker_wait.sh` の宛先が、別の worker の名前として読み切れる | 数えない |
| `worker_wait.sh` の宛先の語が、切れ目にかかっている | 待ち受けと数える(残りが分からないため) |
| `worker_wait.sh` の宛先が変数で、名前が見えない | 同上 |
| この worker の名前だけが見えて、`worker_wait.sh` が見えない | 同上 |
| 名前も `worker_wait.sh` も見えない | 数えない |

### 止まらない条件 / When it does not stop

| 場面 | 理由 |
|---|---|
| worker が `idle`・`done`・`blocked`・`unknown` である | 働いていない worker は、司令塔の回答か決定者の操作を待っている |
| このセッションが指示を送っていない worker である | 別の司令塔の worker か、前のセッションで指示を送った worker である。後者は `/wtload` の「待ち受け:」の行が受け持つ |
| 直前に、どれかの Stop hook がターンを続行させた | 続けて 2 回は止めない |
| `/wtclose` を呼んだ後で、その worker に新しい指示を送っていない | 締めの検問が待ち受けを受け持つ |
| herdr の外、`herdr`・`jq` が無い、herdr が失敗したか 2 秒で答えない | 調べられないときは止めない |
| 記録ファイルが無い・読めない・形が違う、`background_tasks` が無い | 同上 |

止まらなかったことは、待ち受けが在ることの証拠になりません。

### `/wtclose` の検問との関係 / Together with the close gate

締めの検問 `close_gate.sh` の P5 は、裏の待ち受けを止めるか、状態ファイルの `張り直し:` に書くことを求めます。この hook は待ち受けが在ることを求めるので、そのままでは求めが逆になります。司令塔が 2 つの hook の間を行き来しないように、`/wtclose` を呼んだ後の待ち受けは検問だけが受け持ちます。締めの途中で worker に新しい指示を送ったときは、この hook がもう一度 1 回だけ止めます。司令塔は、流した待ち受けを `張り直し:` に書けば締められます。

### 外し方 / Turning it off

| 範囲 | 方法 |
|---|---|
| 1 つのセッション | `WORKER_WAIT_GATE=off claude` で起動する |
| この機械の全部のセッション | `.config/claude/settings.json` の `hooks.Stop` から `worker_wait_gate.sh` の項目を消し、`mise run nix:switch` で配備する |

### 記録ファイルの形 / The transcript format

hook は、指示を送った worker を `transcript_path` の記録ファイルから拾います。記録ファイルの形は Claude Code の文書に無く、版が上がると変わりえます。hook が頼る形は次の 3 つです(2026-12-17 に Claude Code 2.1.348 と 2.1.349 で確かめた)。

| 拾うもの | 1 行 1 JSON の中の場所 |
|---|---|
| 指示のコマンド | `type` が `assistant` の行の、`.message.content[]` のうち `type` が `tool_use`・`name` が `Bash` の要素の `.input.command` |
| Skill ツールで呼んだ `/wtclose` | 同じ場所の `name` が `Skill` の要素の `.input.skill` |
| 入力欄で打った `/wtclose` | `type` が `user` の行の `.message.content` の `<command-name>/wtclose</command-name>` |

形が変わると、hook は何も拾えず、エラーを出さずに全部のターンを通します。worker に指示を送ったのに hook が止まらないときは、次のコマンドで確かめます。`--explain` は、通した理由を stderr に出します。

```bash
# 指示を送ったセッションの記録ファイルを渡す。worker が working の間に実行する
jq -cn --arg t ~/.claude/projects/<プロジェクト>/<session_id>.jsonl \
  '{session_id: "check", transcript_path: $t, stop_hook_active: false, background_tasks: []}' \
  | HERDR_PANE_ID=none bash ~/.claude/scripts/worker_wait_gate.sh --explain
```

指示を送ったセッションで「読めた Bash の命令 0 件」と出たら、形が変わっています。`.config/claude/scripts/tests/worker_wait_gate_test.sh` の `tool_use` が書く行を新しい形に合わせてから、hook を直します。

### 実行時間 / Run time

2026-12-17 に、実物の記録ファイルで測りました。登録の `timeout` は 10 秒です。

| 場面 | 1 回の時間 |
|---|---|
| herdr の外 | 1 ms |
| `working` の worker が居ない | 8 ms |
| 3.0 MB の記録ファイルを調べて止める | 17 ms |
| 23.8 MB の記録ファイルを調べて通す | 40 ms |
| 78.4 MB の記録ファイルを調べて通す | 101 ms |

## テスト / Tests

| コマンド | 確かめるもの |
|---|---|
| `mise run claude:wt-test` | `worker_wait.sh` と `worker_wait_gate.sh`。偽の `herdr` と偽の `claude_mail.sh` だけを使い、実物の worker・郵便受け・記録ファイルには触らない |
| `mise run claude:wtclose-test` | `worker_wait_gate.sh` と締めの検問を同じ入力で走らせ、ターンを終えられること |

## 🔗 Related Documentation

- [claude-mail.md](./claude-mail.md) - 司令塔の郵便受け `claude_mail.sh` の仕様
- [mise-tasks.md](./mise-tasks.md) - mise タスク一覧
