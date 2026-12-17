# claude_mail.sh Reference / 司令塔の郵便受け claude_mail.sh の仕様

> 📖 **Reference** — `~/.claude/scripts/claude_mail.sh` のコマンド、値の形、一覧のコマンド `mailbox`、UserPromptSubmit の hook の事実を書いた参照用の文書です。別の機械に連絡を送る手順は [how-to/send-mail-across-machines.md](../how-to/send-mail-across-machines.md) にあります。

## 概要 / Overview

`claude_mail.sh` は、`/wt` の司令塔あての郵便を `atuin kv` の名前空間 `mail-<宛先>` に置き、読み、消すスクリプトです。宛先は `commander-<project>` で、`<project>` は `close_gate.sh --where project` が出す名前です。郵便には次の 2 種類があります。

| 郵便 | 種別 | 出す者 | 置くコマンド | 同期 |
|---|---|---|---|---|
| 呼び鈴 | 連絡(`notice`) | 別の機械の司令塔 | `send` | 置いた直後に `atuin sync` を実行する |
| 手紙 | 【相談】(`consult`)、【報告】(`report`) | 同じ機械の worker | `post` | 実行しない。別の機械へは atuin の自動の同期が運ぶ |

## コマンド / Commands

| コマンド | 振る舞い |
|---|---|
| `send <宛先> <文書のパス> <用件>` | 呼び鈴を置いて同期する。文書は vault の `AgentMemory/workbench/` の中の md に限る。値は v2 で書く |
| `post <consult\|report> <差出人> <用件>` | この場所の `commander-<project>` あてに手紙を置く。文書は付けず、同期もしない |
| `list [--to <宛先>] [--no-sync] [--kind <種別>] [--max <数>] [--session <id>]` | 1 つの宛先の郵便を 1 件 1 行で古い順に出す |
| `list --all [--no-sync]` | 全部の宛先の未読を 1 つの表で出す |
| `hook` | UserPromptSubmit の hook として、未読を司令塔に渡す |
| `ack <宛先> <キー>` | 呼び鈴か手紙を 1 件消して同期する |

### send

- `send` は、成功すると `sent <宛先> <キー>` の行を出し、その次の行で、この呼び鈴が同じ機械の `list` には出ないことを知らせます。同期に失敗したとき(終了コード 4)は、`sent` の行だけを出します。
- `send` が置いた呼び鈴は、同じ機械では、別のプロジェクトの司令塔の `list` と hook にも出ません。出すと、別の機械あての呼び鈴を、手元の司令塔が先に `ack` で消しうるためです。送った機械で見るときは `list --all` を使います。

### post

- `post` は、宛先を `close_gate.sh --where project` で求めます。linked worktree の中でも、元のリポジトリの `<project>` あてになります。
- `post` は、vault が無い機械でも、vault に `AgentMemory/<project>` が無いリポジトリでも動きます。
- 差出人は、英数字と `.`・`_`・`-` だけの 100 バイトまでの名前に限ります。ブランチ名の `/` は使えません。`post` は差出人を求めるために herdr を呼びません。
- 用件は 600 バイト(日本語で約 200 字)までの 1 行です。
- `post` は、【相談】を置いたときに `herdr notification show` で決定者に知らせます。手紙を置けなかったとき(終了コードが 0 以外のとき)も、理由を添えて知らせます。通知に失敗しても、`post` の終了コードは変わりません。
- herdr は、通知を出さなかったときも終了コード 0 で終わり、応答に `"shown":false` と理由(例: `rate_limited`)を入れます。このとき `post` は、理由を添えて stderr に 1 行出します。通知は再送しません。【相談】の手紙は郵便受けに残り、置けなかった手紙は `post` の終了コードで worker に伝わるためです。

### list のオプション

| オプション | 振る舞い |
|---|---|
| `--to <宛先>` | 読む宛先。省くと、この場所の `commander-<project>` を読む |
| `--no-sync` | `atuin sync` を実行しない |
| `--kind <種別>` | `notice`・`consult`・`report` を `,` でつないだ種別だけを出す。壊れた値と読めなかった値は、`notice` を含むときだけ出す |
| `--max <数>` | 読む値を `<数>` 件までにし、残りの件数を 1 行で出す |
| `--session <id>` | この id のセッションに出した郵便を覚え、次の呼び出しでは新しい郵便だけを全文で出す。既に出して未読のままの郵便は「既に渡した未読が n 通ある」の 1 行にまとめる。`--kind` と一緒には使えない |

## list が出す郵便 / What list shows

`--all` を除く `list` は、次の規則で郵便を選びます。

| 郵便 | 出すか |
|---|---|
| 同じ機械の worker の【相談】【報告】 | 出す |
| 別の機械の worker の【相談】【報告】 | 出さない。herdr の worker の名前は機械ごとのもので、司令塔がその worker に返事を送れないため |
| 別の機械の司令塔からの連絡(v2) | 出す |
| 同じ機械から出した連絡(v2) | 出さない |
| v1 の呼び鈴 | 出す(v1 は機械を持たず、別の機械からのものとして扱う) |
| 形の合わない値、読めなかった値 | 出す(`ack` で消せる) |

`--to` を省いた `list` は、linked worktree の中では何も出しません。git リポジトリの外でも何も出しません。

`list` は、次の 3 つのどれかに当たるときは同期しません。

- `--no-sync` を付けたとき。
- この機械に vault が無いとき。
- `--to` を省き、vault に `AgentMemory/<project>` が無いとき。`send` はそのような宛先を拒否するので、呼び鈴はありえません。手紙には同期が要りません。

`list` は、同期に失敗すると理由を 1 行出して、郵便を読まずに終わります。

## list --all と mailbox / The table for people

`claude_mail.sh list --all` は、全部の宛先の未読を、どの機械のものも、見出し付きのタブ区切りの 1 つの表で出します。行は宛先、次にキーの順に並びます。git リポジトリの外でも動きます。宛先とキーの両方が「.」を含みうるので、`list --all` は「.」で切った候補のうち、名前空間が実際にそのキーを持つものを使います。

| 列 | 中身 |
|---|---|
| 宛先 | `commander-<project>` |
| 種別 | `連絡`・`【相談】`・`【報告】`。形の合わない値と読めなかった値は `?` |
| 差出人 | 司令塔の名前か worker の名前 |
| 機械 | 値を書いた機械の名前。v1 の値は `-` |
| 置いてから | キーの時刻から今までの時間(`n分`・`n時間`・`n日`) |
| 用件 | 1 行の用件 |

fish の関数 `mailbox` は、`list --all` の表を `column` で桁ぞろえして出します。決定者は、どのリポジトリからでも `mailbox` の 1 語で呼べます。`mailbox --no-sync` は、同期せずにこの機械にある分だけを出します。未読が無く、問題も無いときは「未読の郵便は無い」と出します。関数の定義は `.config/fish/functions/mailbox.fish` にあり、`nix/modules/shell.nix` が配備します。

## UserPromptSubmit の hook / The prompt hook

`settings.json` の UserPromptSubmit に、次の hook があります。`timeout` は 5 秒です。

```
bash $HOME/.claude/scripts/claude_mail.sh hook 2>/dev/null || true
```

- `hook` は、stdin の hook 入力から `session_id` を読み、`list --no-sync --max 10 --session <session_id>` を実行します。全体の上限は 3 秒、`atuin kv` 1 回の上限は 1 秒です。
- 未読が在れば、`hook` は見出しの 1 行に続けて郵便を出します。見出しは、その出力が決定者の入力ではないことを書いています。未読が無いとき、`hook` は何も出しません。
- 1 回の入力で全文を渡す郵便は 10 通までです。手紙 1 通ごとに `atuin kv get` を 1 回(約 0.04 秒)呼ぶので、10 通でも見積もりは約 0.55 秒です。
- セッションの記録は `${XDG_STATE_HOME:-~/.local/state}/claude_mail/seen-<session_id>` に置きます。記録は 7 日で消えます。
- 記録が無いとき、読めないとき、形の合わない行を 1 行でも含むとき、`session_id` が無いときは、`hook` は全部を渡します。
- 記録を書けないときは、`hook` はその呼び出しで渡した郵便を次も全文で渡し、前に記録できた郵便は 1 行のまま渡します。新しい郵便が隠れることはありません。
- `hook` は stderr を捨て、終了コード 0 で終わります。`claude_mail.sh` の失敗で決定者の入力は止まりません。環境の問題は、SessionStart の hook と `mailbox` が出します。

## 郵便を読む場所 / Readers

| 読む場所 | 呼び方 | 出す郵便 |
|---|---|---|
| SessionStart の hook | `claude_mail.sh list`(同期あり) | 連絡と、同じ機械の worker の手紙 |
| UserPromptSubmit の hook | `claude_mail.sh hook` | 連絡と、同じ機械の worker の手紙(新しいものは全文、渡し済みは 1 行) |
| `/wtload` の手順 6 | `claude_mail.sh list --kind notice` | 連絡だけ。worker の手紙は手順 4(作業単位)が受け持つ |
| `/wtclose` の検問 | `claude_mail.sh list --to commander-<project> --kind notice,consult` | 連絡と【相談】。【報告】は数えない。【報告】の結果(PR・worktree)は締めの条件が確かめるため |

## 値の形 / Value format

キーは `<YYYYMMDD-HHMMSS>-<差出人>-<乱数>` で、時刻は UTC です。値はタブでつないだ 1 行で、用件を最後に置きます。

| 版 | 欄 |
|---|---|
| v1 | `v1`・差出人・時刻・vault の中の相対パス・用件 |
| v2 | `v2`・差出人・時刻・機械・種別・vault の中の相対パス・用件。種別は `notice`・`consult`・`report`。パスは空でよい |

`claude_mail.sh` は v1 と v2 の両方を読みます。`post` と `send` は v2 で書きます。`send` は、種別を `notice` とし、パスに文書の相対パスを入れます。v1 の値を書くコマンドはもうありませんが、切り替え(#950)の前に送られて `ack` されていない呼び鈴が残りうるので、v1 の読み取りは残しています。v2 を読めない古い `claude_mail.sh`(#946 より前)は、v2 の値を「値の形が合わない」と出します。

## 終了コードと閾値 / Exit codes and tunables

| 終了コード | 意味 |
|---|---|
| 0 | できた。`list` と `hook` は、64 を除くどの問題でも 0 で終わる |
| 1 | 拒否した。何も変えていない |
| 2 | 環境の問題(置き場を求められない・atuin が無い・timeout が無い・閾値が不正) |
| 3 | `atuin kv` が失敗した |
| 4 | この機械では変えたが、同期に失敗した(`send` と `ack`) |
| 5 | 想定外の失敗 |
| 64 | 使い方の誤り |

| 環境変数 | 意味 | 既定 |
|---|---|---|
| `CLAUDE_MAIL_SYNC_TIMEOUT` | `atuin sync` 1 回の秒数 | `list` 10、`send` と `ack` 30 |
| `CLAUDE_MAIL_KV_TIMEOUT` | `atuin kv` 1 回の秒数 | `list` 2、`hook` 1、`send`・`post`・`ack` 5 |
| `CLAUDE_MAIL_TOTAL_TIMEOUT` | 全体の秒数 | `list` 15、`hook` 3、`post` 15、`send` と `ack` 45 |
| `CLAUDE_MAIL_MACHINE` | この機械の名前 | `uname -n` |

`claude_mail.sh` は、`atuin kv` を必ず `ATUIN_AUTO_SYNC=false` を付けて呼びます。atuin の設定によっては、サブコマンドの実行で自動の同期が走るためです。同期は `send`・`ack` と、同期ありの `list` だけが実行します。

2 台の機械が同じ名前(`uname -n`)を持つと、`list` はどの機械の worker の手紙かを取り違えます。そのときは、片方の機械で `CLAUDE_MAIL_MACHINE` に別の名前を入れます。

## テスト / Tests

テストは `mise run claude:mail-test` で走ります。テストは偽の `atuin` と偽の `herdr` だけを使い、実物の同期データにも決定者の画面にも触りません。

## 🔗 Related Documentation

- [worker-wait.md](./worker-wait.md) - 手紙が届くまで司令塔が裏で待つスクリプトと、待ち受けの流し忘れを止める Stop hook
- [how-to/send-mail-across-machines.md](../how-to/send-mail-across-machines.md) - 別の機械の司令塔に連絡する手順
- [explanation/architecture.md](../explanation/architecture.md) - dotfiles の設計
