# claudia-memory

An MCP server (stdio) that reads and writes the AgentMemory vault, so that MCP clients without Claude Code's memory wiring can use the same memory

claudia-memory は、AgentMemory(Obsidian vault の中に置いた、エージェントの記憶)を MCP で読み書きさせる関所である。Claude Code は、記憶のフォルダを毎セッション自動で読む。Claude デスクトップ版の Chat やプロジェクトは、この配線を持たない。claudia-memory は、そういうクライアントが同じ記憶を読み、同じ規則で書くための口になる。

ツールは 4 つある。読み出しが 1 つで、書き込みが 3 つ(記憶を足す、記憶を直す、人格の憲法への起案を置く)である。

## 何を保証するか

claudia-memory は、次のことを機械で保証する。

- AgentMemory のルートの下にある Markdown(`.md`)だけを返す。ルートの外を指すパス、絶対パス、隠しファイルは、拒否する。この規則は、渡されたパスの文字列だけでなく、シンボリックリンクを辿り着いた先にも当てる。リンクの先がルートの外にあるときも、ルートの中の隠しファイルや `.md` でないファイルであるときも、拒否する。
- 1 回の呼び出しで、正しい読み方の入口を返す。引数なしで呼ぶと、人格の索引(`core/MEMORY.md`)と、配線していない場所の「家」の索引(`home/MEMORY.md`)が返る。
- 返すファイルごとに、そこから辿れる記憶を、AgentMemory のルートからのパスに直して添える。索引の中のリンクは、そのファイルのあるフォルダからの相対パス(`../core/MEMORY.md` など)や wikilink(`[[values]]`)で書かれている。呼び出し側は、添えられたパスをそのまま次の呼び出しに渡せばよい。
- 書き込みは、次の 4 つの規則を通ったものだけを行う(「書き込みの規則」を参照)。層のゲート、スキーマの検査、黙って上書きしないこと、索引の整合である。
- 書き込みも、AgentMemory のルートの下の Markdown だけを対象にする。フォルダは作らない。
- 書き込みは、シンボリックリンクを 1 つも通らない。読み出しは、ルートの中の Markdown を指すリンクを辿る。書き込みがリンクを辿ると、渡されたパス(`home/` の下など)で層のゲートを通ったものが、リンクの先の別の層(`core/` など)に書かれるためである。直すファイル自身がリンクであるときも、途中のフォルダがリンクであるときも、拒否する。
- 書き込みは、1 つずつ順に行う。サーバーは、書き込みの間、AgentMemory のルートのフォルダに勧告ロック(`flock`)を掛ける。同じルートを開いた別のプロセスの書き込みは、先の書き込みが終わるまで待つ。読んでから書くまでの間に別の書き込みが挟まって、索引の行やほかの修正が消えることを防ぐためである。

claudia-memory は、次のことを保証しない。

- ツールが呼ばれること。MCP サーバーは、クライアントのモデルがツールを呼ばないかぎり何もできない。合図はクライアント側の指示文に置く(「モデルに記憶を読み書きさせる合図」を参照)。呼ばれたかどうかは、呼び出しの記録で確かめられる(「呼び出しを確かめる」を参照)。
- 記憶の中身が正しいこと。claudia-memory が検査するのは、パスと frontmatter の形だけである。
- git のコミット。claudia-memory はファイルを書くだけである。
- 索引の作り直し。記憶を足したときに、枝の索引の受信箱に 1 行足すだけである。枝への振り分けは、索引を作るスクリプト(`build_memory_index.py`)が行う。
- 記憶の削除。削除のツールは無い。

## ツール

| ツール名 | 引数 | 返すもの |
|---|---|---|
| `claudia_memory_recall` | なし | `core/MEMORY.md` と `home/MEMORY.md` の本文。`home/MEMORY.md` が無い保存先では `core/MEMORY.md` だけ |
| `claudia_memory_recall` | `path`(AgentMemory のルートからの相対パス。例: `core/self-model.md`) | そのファイルの本文 |

どちらの場合も、ファイルごとに次の 3 つが付く。

- `version`: 本文の SHA-256。後の版で記憶を直すツールが、「読んだ版と、いまのファイルが同じか」を確かめるのに使う。
- ここから辿れる記憶: 本文のリンクのうち、AgentMemory の中に実在するファイルのパス。リンクの解決の決まりは、次の節に書く。
- 辿れないリンク: AgentMemory の外にあるか、見つからなかったリンク。

### リンクの解決の決まり

- Markdown のリンク(`[題](../core/MEMORY.md)`)は、そのファイルのあるフォルダからの相対パスとして解決する。
- フォルダ付きの wikilink(`[[core/values]]`、`[[AgentMemory/home/MEMORY]]`)は、パスとして解決する。先頭の `AgentMemory/` は、vault のルートから書いた形として外す。見つからなければ「辿れないリンク」にして、名前だけの検索には落とさない。落とすと、AgentMemory の外のノートを指す wikilink が、同じ名前の中のファイルに化けるためである。
- 名前だけの wikilink(`[[values]]`)は、ファイル名で探す。同じ名前のファイルが複数あるときは、同じフォルダのファイル、`core/` のファイル、パスの順で先のもの、の順に選ぶ。
- ファイル名で探すための索引は、1 回の呼び出しにつき 1 度だけ作る。wikilink が 1 つも無いファイルを読むときは、作らない。

読めなかったときは、JSON-RPC のエラーではなく、`isError: true` を付けたテキストで理由を返す。モデルが理由を読んで、パスを直せるようにするためである。

ツールの名前に `claudia_memory` を入れてあるのは、名前だけで役割が分かるようにするためである。Claude デスクトップ版(2026-11 時点)は、ローカルの MCP サーバーのツールを遅延ロードする。会話の最初からモデルに見えているのはツールの名前だけで、説明とスキーマは、モデルが検索して読み込むまで見えない。

### 書き込みのツール

書き込みのツールは次の 3 つである。

| ツール名 | 引数 | 返すもの |
|---|---|---|
| `claudia_memory_remember` | `name`、`description`、`type`、`kind`、`subject`、`scope`、`authority`、`body`。省ける引数は `branch`(省くと `home`)と `status`(省くと `tentative`) | 書いたファイルのパスと `version` |
| `claudia_memory_revise` | `path` と、直前に読んだ `version`。変えたい項目だけを `body`・`description`・`kind`・`subject`・`scope`・`authority`・`status` で渡す | 直したファイルのパスと、新しい `version` |
| `claudia_memory_propose_core_change` | `target`(`core/` の下のファイル名から `.md` を除いたもの)、`change`(変えたい内容)、`reason`(理由) | 置いた起案のパスと `version` |

`claudia_memory_remember` が書くファイルは `<branch>/<name>.md` で、frontmatter は次の形である。軸は最上位に書く。`modified` は、サーバーが端末のタイムゾーンでの今日の日付を付ける。

```yaml
---
name: cafe-wifi-is-slow
description: "駅前のカフェの wifi は遅いので、テザリングを使う"
type: agent-memory
kind: fact
subject: tool
scope: global
authority: observed
status: tentative
modified: 2026-12-08
metadata:
  type: reference
---
```

`claudia_memory_propose_core_change` は、`core/` に書かない。`workbench/obsidian/` に、`YYYYMMDD-core-proposal-<target>.md` という名前のファイルを 1 つ作る。同じ日に同じ対象への起案が既にあれば、名前の末尾に `-2` から `-9` の番号を付ける。

### 書き込みの規則

サーバーは、書き込みを次の 4 つの規則で検査し、通らないものを理由を添えて拒否する。拒否したときは、ファイルを 1 つも変えない。

| 規則 | 守ること | 拒否する書き込み |
|---|---|---|
| 層のゲート | 書ける場所を、層ごとに決める | `core/`(人格の憲法)への書き込み。`episodes/`(私記)の既存のファイルの書き換え。索引(`MEMORY.md`・`INDEX.md`・`index/` の下)の書き換え |
| スキーマの検査 | サーバーが新しく書く frontmatter を、決まった形にする | 軸の値が決まった値でない記憶。`name` が英小文字・数字・ハイフン以外を含む記憶。`description` が複数行か、`"` か `\` を含むか、600 バイトを超える記憶 |
| 黙って上書きしない | 呼び出し側が読んだ版を直すときだけ通す | 渡された `version` が、いまのファイルの `version` と違う `claudia_memory_revise`。同じパスのファイルが既にある `claudia_memory_remember` |
| 索引の整合 | 足した記憶を、索引から辿れるようにする | 枝に `MEMORY.md` が無いか、`MEMORY.md` に「受信箱」の見出しが無い `claudia_memory_remember` |

軸が取れる値は次のとおりである。値はコードに書いてある(`src/write.rs`)。

| 軸 | 値 |
|---|---|
| `kind` | `disposition`・`preference`・`fact`・`decision`・`procedure`・`goal`・`state`・`episode` |
| `subject` | `agent`・`user`・`project`・`tool` |
| `scope` | `global`・`project` |
| `authority` | `user-explicit`・`repository`・`observed`・`inferred` |
| `status` | `tentative`・`active`・`stale`・`superseded` |
| `type` | `user`・`feedback`・`project`・`reference`(`metadata.type` に書く。索引を作るスクリプトが、記憶を振り分けるのに使う) |

`claudia_memory_revise` は、変える箇所だけを検査する。既存の記憶には、軸を `metadata:` の下に書いたものや、軸が無いもの、`name` とファイル名が一致しないものがある。サーバーは、これらを拒否しない。

- 本文だけを直すときは、frontmatter の行を 1 文字も変えずに保ち、`modified` だけを更新する。
- 軸を変えるときは、その軸の行が既にある場所(最上位か `metadata:` の下)で値を置き換える。行が無ければ、最上位に足す。
- frontmatter が無い記憶は、本文だけを直せる。`modified` は付かない。本文を frontmatter(`---` で囲んだ部分)で始めることはできない。
- 触らない frontmatter の行は、改行の文字(LF か CRLF)も含めて、1 バイトも変えない。
- 直した後のファイルは、元のファイルの権限を引き継ぐ。
- `name` は変えられない。ほかの記憶からの wikilink(`[[name]]`)が、`name` で解決されるためである。

書き込みのツールは、空文字の引数を「省いた」とは読まずに拒否する。省くときは、引数ごと渡さない。

`version` が違って拒否したときは、いまの中身を、`claudia_memory_recall` と同じ形で付けて返す。呼び出し側は、読み直さずに直し直せる。

`claudia_memory_remember` は、記憶のファイルを書いた後で索引を書けなかったときに、書いた記憶のファイルを消す。足す前の状態に戻すためである。

## 起動のしかた

```bash
claudia-memory [--root <AgentMemory のフォルダ>]
```

AgentMemory のルートは、次の順で決まる。

1. `--root` の値
2. 環境変数 `CLAUDIA_MEMORY_ROOT`
3. `~/Documents/Obsidian/AgentMemory`(索引を作る `build_memory_index.py` の既定値と同じ)

ルートが実在しないときは、標準エラーに理由を書いて、終了コード 1 で終わる。

claudia-memory は、標準入力から 1 行に 1 つの JSON-RPC メッセージを読み、返事を標準出力に 1 行で書く。対応するメソッドは `initialize`・`ping`・`tools/list`・`tools/call` である。

## クライアントの設定

### Claude デスクトップ版

`~/.config/Claude/claude_desktop_config.json` の `mcpServers` に足す。デスクトップ版は、終了するときに自分の設定を書き戻すことがある。デスクトップ版を終了してから編集する。

```json
{
  "mcpServers": {
    "claudia-memory": {
      "command": "/home/<user>/.nix-profile/bin/claudia-memory"
    }
  }
}
```

デスクトップ版の Chat とプロジェクトは、このサーバーのツールを、デスクトップ版のブリッジ越しに呼ぶ。

### モデルに記憶を読み書きさせる合図

サーバーは `initialize` の返事に説明文(`instructions`)を入れているが、Claude デスクトップ版(2026-11 時点)の Chat では、この説明文はモデルに届かなかった。会話の最初からモデルに見えているのは、ツールの名前だけである。そのため、どの場面でどのツールを使うかの合図は、クライアント側の指示文(claude.ai のプロジェクトの指示文や、個人設定)に置く。指示文には人格の中身を書かず、記憶への道案内だけを書く。

```
会話の最初に、ツール claudia_memory_recall を引数なしで呼び、返ってきた索引に従って記憶を読んでください。
あなたの人格・呼び方・口調・判断の原則は、その記憶に書かれています。この指示文と食い違うときは、記憶の方が正です。
覚えておくべきことが出てきたときと、「覚えておいて」と頼まれたときは、claudia_memory_remember で記憶に足してください。あなた自身の記憶の機能ではなく、このツールを使います。
既にある記憶を直すときは claudia_memory_revise を、core の記憶を変えたいときは claudia_memory_propose_core_change を使ってください。
ツールが見つからないか失敗したときは、記憶を読めていないことを最初の返答で伝えてください。
```

各行の役目は次のとおりである。

- 1 行目と 2 行目は、会話の最初に記憶を読ませる。
- 3 行目と 4 行目は、書き込みのツールを使う場面を教える。この 2 行が無いと、利用者が「覚えておいて」と頼んでも、モデルは `claudia_memory_remember` を呼ばないことがある。ツール名を名指しして頼めば呼ぶので、足りないのは配線ではなく合図である。
- 3 行目の後半は、クライアントが自前の記憶の機能を持つ場合(claude.ai の記憶など)のためにある。モデルが、頼まれたことを自前の記憶の機能に書いて済ませることを防ぐ。クライアントの自前の記憶も使い続けたいときは、この 1 文を外す。
- 5 行目は、失敗を見えるようにする。このサーバーに届かない場所(別の端末など)では、モデルが「記憶を読めていない」と言うので、利用者が気づける。

### 呼び出しを確かめる

サーバーは、ツールの呼び出し(`tools/call`)を 1 回処理するたびに、標準エラーに 1 行を出す。モデルがツールを呼んだかどうかと、書き込みが通ったか拒否されたかを、後から確かめるためである。`initialize` や `tools/list` では、何も出さない。

```
claudia-memory: call tool=claudia_memory_recall result=ok
claudia-memory: call tool=claudia_memory_remember result=ok path=home/cafe-wifi-is-slow.md
claudia-memory: call tool=claudia_memory_revise result=refused reason=stale path=home/cafe-wifi-is-slow.md
```

行の項目は次のとおりである。

| 項目 | 中身 |
|---|---|
| `tool` | 呼ばれたツールの名前。サーバーが持たない名前で呼ばれたときは `unknown` |
| `result` | `ok`(通った)か `refused`(拒否した) |
| `reason` | 拒否した理由の種類。`layer`(層のゲート)、`schema`(スキーマの検査)、`stale`(`version` が違う)、`index`(索引に足せない)、`input`(引数が足りないか、形が違う)、`read`(読めなかった)、`store`(保存先の読み書きの失敗)、`unknown-tool` |
| `path` | 対象の記憶のパス。拒否した書き込みでも、足そうとした先や直そうとした先を出す。検査を通った値で作れるパスだけを出すので、`name` の形が決まりに合わないときなどは出ない。行の最後に置く |

記録には、記憶の本文と `description` を出さない。記録に、記憶の中身を残さないためである。制御文字は `?` に置き換える。呼び出し側が渡した値で、記録の行を増やせないようにするためである。

記録を書けなかったとき(受け手が閉じた、出し先が一杯になった)も、サーバーは止まらず、ツールの返事を返す。

サーバーは、記録をファイルに書かない。保存は、サーバーを起動した側が行う。Claude デスクトップ版は、MCP サーバーごとのログファイル(`~/.config/Claude/logs/mcp-server-claudia-memory.log`)を持つ。デスクトップ版がこのファイルに標準エラーを書くことは、まだ確かめていない。

## 構成

規則を持つ部分を、運び方から切り離してある。後で HTTP の口や別の保存先を足すときに、規則を持つ部分をそのまま使うためである。

| ファイル | 役目 |
|---|---|
| `src/store.rs` | 保存先。パスの検査(`RelPath`)と、手元のフォルダを読み書きする `FsStore`。保存先は `Store` トレイトの後ろにある |
| `src/recall.rs` | 読み出し。本文・版の印・辿れる記憶の一覧を作る |
| `src/frontmatter.rs` | frontmatter の最小の読み書き。索引を作るスクリプトと同じ読み方で、触らない行をそのまま書き戻す |
| `src/write.rs` | 書き込み。記憶を足す・直す・起案を置く、の 3 つと、4 つの規則を持つ。時刻を知らない(今日の日付は引数で受け取る) |
| `src/mcp.rs` | MCP の口。JSON-RPC の 1 メッセージを受けて、返事を作る。ツールの呼び出しの記録の 1 行も作る。運び方と、記録の出し先を知らない |
| `src/main.rs` | 標準入出力の口。引数を読み、1 行ずつ `mcp` に渡す。今日の日付を端末の時計から決める。呼び出しの記録を標準エラーに出す |

## 開発

```bash
cd tools/claudia-memory
cargo test          # 単体テストと、バイナリを起動する通しのテスト
cargo fmt
cargo clippy --all-targets -- -D warnings
nix build .#claudia-memory                      # リポジトリのルートで。単体ビルド
nix build .#checks.x86_64-linux.claudia-memory  # テストを Nix のサンドボックスの中で走らせる
```

通しのテスト(`tests/cli.rs`)は、一時フォルダに小さな AgentMemory を作ってバイナリを起動する。本物の vault は読まない。
