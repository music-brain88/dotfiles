# claudia-memory

An MCP server (stdio, and HTTP on 127.0.0.1) that reads and writes the AgentMemory vault, so that MCP clients without Claude Code's memory wiring can use the same memory

claudia-memory は、AgentMemory(Obsidian vault の中に置いた、エージェントの記憶)を MCP で読み書きさせる関所である。Claude Code は、記憶のフォルダを毎セッション自動で読む。Claude デスクトップ版の Chat やプロジェクトは、この配線を持たない。claudia-memory は、そういうクライアントが同じ記憶を読み、同じ規則で書くための口になる。

ツールは 5 つある。読み出しが 1 つで、書き込みが 4 つ(記憶を足す、記憶を直す、人格の憲法への起案を置く、知識の蒸留の下書きを置く)である。下書きを置くツールは、下書きの置き場を起動の引数で渡したときだけ使える。読み出しのツールは、起動の引数で決めたフォルダを渡すと、AgentMemory の外の vault のノートも読める(「AgentMemory の外のノートを読む」を参照)。

## 何を保証するか

claudia-memory は、次のことを機械で保証する。

- AgentMemory のルートの下にある Markdown(`.md`)だけを返す。ルートの外を指すパス、絶対パス、隠しファイルは、拒否する。この規則は、渡されたパスの文字列だけでなく、シンボリックリンクを辿り着いた先にも当てる。リンクの先がルートの外にあるときも、ルートの中の隠しファイルや `.md` でないファイルであるときも、拒否する。
- 1 回の呼び出しで、正しい読み方の入口を返す。引数なしで呼ぶと、人格の索引(`core/MEMORY.md`)と、配線していない場所の「家」の索引(`home/MEMORY.md`)が返る。
- 返すファイルごとに、そこから辿れる記憶を、AgentMemory のルートからのパスに直して添える。索引の中のリンクは、そのファイルのあるフォルダからの相対パス(`../core/MEMORY.md` など)や wikilink(`[[values]]`)で書かれている。呼び出し側は、添えられたパスをそのまま次の呼び出しに渡せばよい。
- 書き込みは、次の 4 つの規則を通ったものだけを行う(「書き込みの規則」を参照)。層のゲート、スキーマの検査、黙って上書きしないこと、索引の整合である。
- 書き込みも、AgentMemory のルートの下の Markdown だけを対象にする。フォルダは作らない。
- 書き込みは、シンボリックリンクを 1 つも通らない。読み出しは、ルートの中の Markdown を指すリンクを辿る。書き込みがリンクを辿ると、渡されたパス(`home/` の下など)で層のゲートを通ったものが、リンクの先の別の層(`core/` など)に書かれるためである。直すファイル自身がリンクであるときも、途中のフォルダがリンクであるときも、拒否する。
- 書き込みは、1 つずつ順に行う。サーバーは、書き込みの間、AgentMemory のルートのフォルダに勧告ロック(`flock`)を掛ける。同じルートを開いた別のプロセスの書き込みは、先の書き込みが終わるまで待つ。読んでから書くまでの間に別の書き込みが挟まって、索引の行やほかの修正が消えることを防ぐためである。
- AgentMemory の外のノートは、起動の引数で渡したフォルダの直下にある `.md` だけを読む。サーバーは、受け取った名前からファイルのパスを組み立てない。フォルダの直下を列挙し、列挙で得た名前と受け取った名前が完全に一致したものだけを読む。読ませないノートには、無いノートと同じ返事を返し、同じ記録を出す。在ることを、返事と記録の違いで知らせないためである。
- 下書きのツールは、下書きの置き場に新しいファイルを 1 つ作るだけで、既に在るファイルを変えない。置き場自身とファイルの名前がシンボリックリンクのときは、リンクの先へ書かない。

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
| `claudia_memory_recall` | `path` に `[[ノート名]]` か `[[フォルダ名/ノート名]]`(ノートの置き場を渡したときだけ) | そのノートか記憶の本文。同じ名前のノートが 2 つ以上のフォルダに在るときは、候補 |
| `claudia_memory_recall` | `path` に、読ませるフォルダの名前(ノートの置き場を渡したときだけ。例: `ResearchNotes`) | そのフォルダのノートの一覧 |

AgentMemory の記憶を読んだときは、ファイルごとに次の 3 つが付く。ノートを読んだときは、`version` が付かない(「AgentMemory の外のノートを読む」を参照)。

- `version`: 本文の SHA-256。後の版で記憶を直すツールが、「読んだ版と、いまのファイルが同じか」を確かめるのに使う。
- ここから辿れる記憶: 本文のリンクのうち、AgentMemory の中に実在するファイルのパス。リンクの解決の決まりは、次の節に書く。
- ここから辿れるノート: 本文の wikilink のうち、読ませてよいノートに解決できたもの。`[[ノート名]]` の形で、そのまま `path` に渡せる。ノートの置き場を渡したときだけ出る。
- 辿れないリンク: AgentMemory の外にあるか、見つからなかったリンク。読ませないノートへのリンクも、ここに出る。

### リンクの解決の決まり

- Markdown のリンク(`[題](../core/MEMORY.md)`)は、そのファイルのあるフォルダからの相対パスとして解決する。
- フォルダ付きの wikilink(`[[core/values]]`、`[[AgentMemory/home/MEMORY]]`)は、パスとして解決する。先頭の `AgentMemory/` は、vault のルートから書いた形として外す。見つからなければ「辿れないリンク」にして、名前だけの検索には落とさない。落とすと、AgentMemory の外のノートを指す wikilink が、同じ名前の中のファイルに化けるためである。
- 名前だけの wikilink(`[[values]]`)は、ファイル名で探す。同じ名前のファイルが複数あるときは、同じフォルダのファイル、`core/` のファイル、パスの順で先のもの、の順に選ぶ。
- ファイル名で探すための索引は、1 回の呼び出しにつき 1 度だけ作る。wikilink が 1 つも無いファイルを読むときは、作らない。
- AgentMemory の中で見つからない wikilink は、ノートの置き場を渡したときは、読ませるフォルダを探す。探し方は「AgentMemory の外のノートを読む」に書く。
- インラインのコード(`` ` `` で囲んだ所)とコードブロック(```` ``` ```` か `~~~` で囲んだ所)の中のリンクは、拾わない。索引の説明文にある見本(`` `- [名前](file.md)` ``)を、本物のリンクとして「辿れないリンク」に出さないためである。開きの囲みは、行の頭の空白・引用の `>`・リストの印(`-`・`*`・`+`・`1.`・`1)`)の後ろに在っても見る。閉じの囲みは、開きと同じ数の `>` の後ろで、開きと同じリストの項目の中に在る行だけを見る(ふつうのコードブロックの中の `> ~~~` や `- ~~~` は、閉じでなく中身である)。開きの引用かリストの項目の外の行が来たときは、コードブロックはそこで終わる。複数の行にまたがるインラインのコードと、字下げだけのコードブロックは見分けない。その中のリンクは「辿れないリンク」に出ることがあるが、読ませないものが外へ出ることはない。

### AgentMemory の外のノートを読む

起動の引数で、ノートの親フォルダ(`--notes-root`)と、その直下の読ませるフォルダの名前(`--notes-folder`、繰り返して渡せる)を渡すと、`claudia_memory_recall` が、それらのフォルダの直下のノートも読む。引数を渡さなければ、ノートは 1 つも読めず、`path` は今までどおり AgentMemory のルートからの相対パスとしてだけ読む。

`path` に `[[ノート名]]` か `[[フォルダ名/ノート名]]` を渡すと、サーバーは次の順に探す。

1. AgentMemory の中を、「リンクの解決の決まり」のとおりに探す。見つかれば、その記憶を返す。
2. 読ませるフォルダを、引数で渡した順に探す。`[[フォルダ名/ノート名]]` の形なら、そのフォルダだけを探す。フォルダ名が読ませるフォルダでなければ、見つからない。vault のルートから書いた `[[親フォルダの名前/フォルダ名/ノート名]]` の形は、先頭の名前が `--notes-root` で渡したフォルダの最後の名前と一致するときだけ、先頭を外して `[[フォルダ名/ノート名]]` として探す。それ以外の 3 段の形は、見つからない。
3. 同じ名前の読ませるノートが 2 つ以上のフォルダに在るときは、どれも読まずに、`[[フォルダ名/ノート名]]` の形の候補を返す。読ませないノートは数えない。

`[[ノート名|別名]]` と `[[ノート名#見出し]]` は、別名と見出しを外して読む。末尾の `.md` も外す。名前に制御文字・`[[`・`]]` を含むものは、見つからないものとして答える。ノートの名前には日本語と空白が使えるので、使える文字では絞らない。`Guide.md.md` のように名前が `.md` で終わるノートは、サーバーが `[[Guide.md.md]]` の形のリンクを出す。読むときに末尾の `.md` が 1 つ外されるためである。

次のものは、読ませない。サーバーは、どれにも「見つからない」と同じ返事を返し、呼び出しの記録にも同じ行を出す。

- 読ませるフォルダでないフォルダのノート
- frontmatter の中に `remote_read` の字(大文字小文字を問わない)を含む行が在り、その行がちょうど `remote_read: true` の形でないノート(`remote_read: false`、値が空の `remote_read:`、`{remote_read: false}` など)
- フォルダの直下に無いファイル(サブフォルダの中のファイル)
- シンボリックリンク。ファイル自身がリンクのときも、読ませるフォルダ自身がリンクのときも、読まない。`--notes-root` までの途中のリンクは、起動の時点で実体のパスに直して受け入れる(vault の手前にリンクを置く構成のため)。起動の後に、読ませるフォルダか途中のフォルダがリンクに替わったときは、読まない
- `.md` でないファイル、`.` で始まる名前、制御文字を含む名前
- `#`・`|`・`[`・`]` を含む名前と、前後に空白の在る名前のノートは、サーバーが出す `[[...]]` のままでは同じノートに戻れない(読むときに別名・見出し・リンクの区切りとして切られるか、空白が外される)ので、一覧・辿れるノート・候補のどれにも出さず、名前で引かれても見つからないと答える
- 512 KiB を超えるファイルと、UTF-8 でないファイル

読ませたくないノートには、frontmatter の最上位に `remote_read: false` の形で書く。サーバーは、読み落とさない側に倒して読む。frontmatter の中に `remote_read` の字を含む行が 1 つでも在れば、その行を YAML として読み解かずに、行がちょうど `remote_read: true` の形(前後の空白と、キーと値を囲む引用符の違いは許す)でない限り読ませない。フロー形式(`{remote_read: false}`)、明示のキー(`? remote_read`)、大文字のキー(`Remote_Read: false`)も、これで読ませない側に入る。`remote_read: true` の行でも、空の行とコメントだけの行を飛ばした次の行が字下げされていれば、値が次の行へ続いているとみなして読ませない(YAML では、`true` の次の行に字下げして `false` と書くと、値は `true false` になる)。先頭の BOM と空の行を飛ばし、閉じの `---` が無いときは残りの全部の行を frontmatter とみなす。行の区切りには、CR だけの改行も数える。ただし、エスケープで書いたキー(`"remote\u005fread": false`)は、字が `remote_read` にならないので拾えない。印は、エスケープを使わずに `remote_read: false` の形で書く。

```yaml
---
date: 2026-12-18
remote_read: false
---
```

ノートを読んだときの返事は、`===== [[フォルダ名/ノート名]] =====` の見出しで始まり、本文と、辿れるリンクの一覧が続く。ノートは `claudia_memory_revise` で直せないので、`version` は付けない。ノートの中の wikilink は、`path` に渡したときと同じ順(AgentMemory の中、読ませるフォルダ)で解決する。ノートの中の Markdown のリンク(`[題](file.md)`)は辿らず、「辿れないリンク」に出す。

`path` に、読ませるフォルダの名前だけ(例: `ResearchNotes`)を渡すと、そのフォルダのノートの一覧を返す。1 行に、`[[フォルダ名/ノート名]]`、frontmatter の `date` と `triage` の値、`distilled_to` が空か値が在るか、を出す。読ませないノートは出さない。並びは `date` の新しい順で、`date` の無いノートは後ろに置き、同じ `date` は名前の順にする。出すのは先頭の 100 件までで、残りの件数を最後に書く。返事が大きくなりすぎないようにするためである。値は 40 文字で切る。

```
- [[ResearchNotes/ClaudeCodeSession-20261218-Example]] date=2026-12-18 triage=done distilled_to=空
```

読めなかったときは、JSON-RPC のエラーではなく、`isError: true` を付けたテキストで理由を返す。モデルが理由を読んで、パスを直せるようにするためである。

ツールの名前に `claudia_memory` を入れてあるのは、名前だけで役割が分かるようにするためである。Claude デスクトップ版(2026-11 時点)は、ローカルの MCP サーバーのツールを遅延ロードする。会話の最初からモデルに見えているのはツールの名前だけで、説明とスキーマは、モデルが検索して読み込むまで見えない。

#### 分かっている制限

AgentMemory の中に、読ませるフォルダと同じ名前のフォルダが在り、その中にノートと同じ名前の記憶が在るときは、一覧や候補に出した `[[フォルダ名/ノート名]]` を `path` に渡しても、サーバーは AgentMemory の中を先に探すので、ノートでなくその記憶を返す。

### 書き込みのツール

書き込みのツールは次の 4 つである。

| ツール名 | 引数 | 返すもの |
|---|---|---|
| `claudia_memory_remember` | `name`、`description`、`type`、`kind`、`subject`、`scope`、`authority`、`body`。省ける引数は `branch`(省くと `home`)と `status`(省くと `tentative`) | 書いたファイルのパスと `version` |
| `claudia_memory_revise` | `path` と、直前に読んだ `version`。変えたい項目だけを `body`・`description`・`kind`・`subject`・`scope`・`authority`・`status` で渡す | 直したファイルのパスと、新しい `version` |
| `claudia_memory_propose_core_change` | `target`(`core/` の下のファイル名から `.md` を除いたもの)、`change`(変えたい内容)、`reason`(理由) | 置いた起案のパスと `version` |
| `claudia_memory_draft` | `title`(題名)、`body`(本文)。省ける引数は `sources`(元にしたノートの名前の並び。省くと空) | 置いたファイルの名前 |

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

### 下書きのツール

`claudia_memory_draft` は、知識の蒸留の下書きを 1 件、下書きの置き場に新しいファイルとして置く。置き場は、起動の引数 `--drafts-dir` で渡す。渡さなければ、このツールは使えず、`tools/list` にも出ない。置き場は AgentMemory の外に置く。AgentMemory の中を渡すと、サーバーは終了コード 2 で終わる。記憶の書き込みの規則を通らない書き込みになるためである。

ファイルの名前は、サーバーが `Draft-YYYYMMDD-<題名>.md` の形で決める。日付は、端末のタイムゾーンでの今日の日付である。同じ名前のファイルが既に在れば、上書きせずに、名前の末尾に `-2`・`-3` と番号を足す。ファイルは `create_new` で作るので、同じ名前のものが在れば、切れたシンボリックリンクでも、その先へは書かない。置き場自身がシンボリックリンクのときは、拒否する。置き場の親のフォルダまでの途中のリンクは、起動の時点で実体のパスに直して受け入れる(vault の手前にリンクを置く構成のため)。起動の後に、置き場か途中のフォルダがシンボリックリンクに替わったときは、拒否する。

題名は、前後の空白を外してから検査する。次の題名は、文字を除かずに拒否する。除いて置くと、呼び出し側が思ったのと違う名前のファイルができるためである。日本語と空白は使える。

- 空の題名と、60 文字か 180 バイトを超える題名
- `.` で始まる題名と、`.` で終わる題名
- 制御文字(改行と NUL を含む)、幅の無い文字、文字の向きを変える文字を含む題名
- `/ \ : * ? " < > | [ ] # ^` を含む題名。パスの区切りのほかに、Obsidian のリンクを壊す文字と、Windows のファイルの名前に使えない文字も拒否する。vault を別の OS の端末と同期しても、名前が化けたりリンクが切れたりしないようにするためである

frontmatter は、サーバーが付ける。本文の先頭に frontmatter(`---` の行)を書いたときは、拒否する。`sources` は、渡した名前を wikilink にして並べる。名前には `[[ ]]` を付けても付けなくてもよい。空の名前と、制御文字・`[ ] | " \`・幅の無い文字・文字の向きを変える文字を含む名前は、拒否する。本文に NUL を含むときも、拒否する。

```yaml
---
type: draft
date: 2026-12-18
created: 2026-12-18
origin: remote
sources:
  - "[[ClaudeCodeSession-20261218-Example]]"
promoted_to:
---
```

上限は次のとおりである。

| 項目 | 上限 |
|---|---|
| 本文 | 64 KiB |
| `sources` | 20 件。1 つの名前は 200 文字まで |
| 1 日に置ける件数 | 20 件 |

1 日の件数は、置き場に在る、その日の `Draft-YYYYMMDD-` で始まるファイルを数えて決める。プロセスの中で数えると、起動し直したときに数が戻るためである。利用者が下書きを消せば、その日に置ける件数は戻る。数えてから作るまでの間は、置き場のフォルダに勧告ロック(`flock`)を掛けて、別のプロセスの下書きが挟まらないようにする。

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
claudia-memory [--root <AgentMemory のフォルダ>] [--notes-root <フォルダ> --notes-folder <名前>...] [--drafts-dir <フォルダ>]
```

AgentMemory のルートは、次の順で決まる。

1. `--root` の値
2. 環境変数 `CLAUDIA_MEMORY_ROOT`
3. `~/Documents/Obsidian/AgentMemory`(索引を作る `build_memory_index.py` の既定値と同じ)

ルートが実在しないときは、標準エラーに理由を書いて、終了コード 1 で終わる。

ノートと下書きの引数は、標準入出力の口と HTTP の口の両方で使える。

| 引数 | 意味 |
|---|---|
| `--notes-root` | AgentMemory の外の、読ませてよいノートの親フォルダ。`--notes-folder` と一緒に渡す |
| `--notes-folder` | `--notes-root` の直下の、読ませるフォルダの名前。繰り返して渡せる。探す順は、渡した順である。`/`・`\`・制御文字・`#`・`\|`・`[`・`]` を含む名前と、`.` で始まる名前と、前後に空白の在る名前は渡せない |
| `--drafts-dir` | `claudia_memory_draft` が下書きを置くフォルダ。省くと、このツールは使えない |

引数の組み合わせが正しくないとき(`--notes-root` だけ、`--notes-folder` だけ、同じフォルダを 2 回、など)は、終了コード 2 で終わる。読ませるフォルダか下書きの置き場が、起動の時点で無いか、シンボリックリンクを通るときは、失敗にしない。標準エラーに `notes folder=<名前> unavailable` か `drafts folder unavailable` の行を出して、起動する。置き場の無い機械でも、AgentMemory の読み書きは止めないためである。

サブコマンドを付けずに起動すると、claudia-memory は標準入出力で MCP を話す。`claudia-memory serve` で起動すると、HTTP で話す(「HTTP の口」を参照)。

標準入出力の口では、標準入力から 1 行に 1 つの JSON-RPC メッセージを読み、返事を標準出力に 1 行で書く。対応するメソッドは `initialize`・`ping`・`tools/list`・`tools/call` である。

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
既にある記憶を直すときは claudia_memory_revise を、core の記憶を変えたいときは claudia_memory_propose_core_change を使ってください。ただし、別の端末から HTTP の口で使っているときは、この 2 つのツールは無く、既にある記憶の修正と core の変更はできません。そのときは、何をどう直したいかを返答に書いて、利用者に伝えてください。
vault のノートは、claudia_memory_recall の path に [[ノート名]] を渡すと読めます。ノートから知識を蒸留した下書きは、claudia_memory_draft に題名・本文・元にしたノートの名前を渡して置いてください。下書きは新しいファイルとして置かれ、既にあるノートは変わりません。下書きをノートにするかどうかは、利用者が決めます。
ツールが見つからないか失敗したときは、記憶を読めていないことを最初の返答で伝えてください。
```

各行の役目は次のとおりである。

- 1 行目と 2 行目は、会話の最初に記憶を読ませる。
- 3 行目と 4 行目は、書き込みのツールを使う場面を教える。この 2 行が無いと、利用者が「覚えておいて」と頼んでも、モデルは `claudia_memory_remember` を呼ばないことがある。ツール名を名指しして頼めば呼ぶので、足りないのは配線ではなく合図である。
- 3 行目の後半は、クライアントが自前の記憶の機能を持つ場合(claude.ai の記憶など)のためにある。モデルが、頼まれたことを自前の記憶の機能に書いて済ませることを防ぐ。クライアントの自前の記憶も使い続けたいときは、この 1 文を外す。
- 4 行目の後半は、HTTP の口で使えないツールを、モデルに探させないためにある。HTTP の口では、`claudia_memory_revise` と `claudia_memory_propose_core_change` を有効にできない(「この口で使えるツール」を参照)。
- 5 行目は、ノートの読み方と下書きの置き方を教える。ノートの置き場か下書きの置き場を渡していない口だけで使うときは、この行を外す。
- 6 行目は、失敗を見えるようにする。このサーバーに届かない場所(別の端末など)では、モデルが「記憶を読めていない」と言うので、利用者が気づける。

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
| `reason` | 拒否した理由の種類。`layer`(層のゲート)、`schema`(スキーマの検査)、`stale`(`version` が違う)、`index`(索引に足せない)、`input`(引数が足りないか、形が違う)、`read`(読めなかった。読ませないノートと無いノートも、これになる)、`ambiguous`(同じ名前のノートが 2 つ以上のフォルダに在る)、`store`(保存先の読み書きの失敗)、`too-large`(下書きの本文が大きすぎる)、`daily-limit`(その日の下書きの件数の上限)、`no-folder`(下書きの置き場が無い)、`symlink`(下書きの置き場がシンボリックリンクを通る)、`io`(下書きを書けなかった)、`not-configured`(置き場を渡していない `claudia_memory_draft`)、`unknown-tool` |
| `left` | 下書きのツールが、ファイルを作った後に拒否し、作ったファイルを後始末で消せずに置き場に残したときだけ、`left=yes` を出す。後始末は、置き場がまだ実体のフォルダで、消す相手が作ったファイル(同じ dev と inode)のときだけ消すので、確かめられなければ残す |
| `path` | 対象の記憶のパス。拒否した書き込みでも、足そうとした先や直そうとした先を出す。検査を通った値で作れるパスだけを出すので、`name` の形が決まりに合わないときなどは出ない。ノートを読んだときは `[[フォルダ名/ノート名]]` を、見つからなかったときは渡された `[[ノート名]]`(200 文字で切る)を、下書きでは置いたファイルの名前(拒否したときは、題名が検査を通っていれば置こうとしたファイルの名前。`left=yes` のときは、残ったファイルの名前)を出す。行の最後に置く |

記録には、記憶の本文と `description` を出さない。下書きの本文も出さない。記録に、記憶の中身を残さないためである。制御文字は `?` に置き換える。呼び出し側が渡した値で、記録の行を増やせないようにするためである。

記録を書けなかったとき(受け手が閉じた、出し先が一杯になった)も、サーバーは止まらず、ツールの返事を返す。

サーバーは、記録をファイルに書かない。保存は、サーバーを起動した側が行う。Claude デスクトップ版は、MCP サーバーごとのログファイル(`~/.config/Claude/logs/mcp-server-claudia-memory.log`)を持つ。デスクトップ版がこのファイルに標準エラーを書くことは、まだ確かめていない。

## HTTP の口

`claudia-memory serve` は、HTTP で MCP を話す口を起動する。標準入出力の口は、サーバーを子プロセスとして起動するクライアントからしか使えない。HTTP の口は、前段にトンネルを置いて、別の端末の Claude アプリからも使えるようにするための口である。トンネルの設定は「前段のトンネル」に書いてある。

```bash
claudia-memory serve --token-file <ファイル> [--root <フォルダ>] [--port <番号>] [--enable <ツール>]... [ノートと下書きの引数]
```

| 引数 | 意味 |
|---|---|
| `--token-file` | トークンを書いたファイルのパス。省けない。前後の空白と改行は除いて読む |
| `--root` | AgentMemory のルート。決まり方は標準入出力の口と同じである |
| `--port` | 待つポート。省くと 7911 になる。0 を渡すと OS が空いているポートを選び、起動の行(`http listening=127.0.0.1:<番号>`)に出す |
| `--enable` | 有効にする書き込みのツール。省くと、読み出しの `claudia_memory_recall` だけが有効になる |
| `--notes-root`・`--notes-folder`・`--drafts-dir` | ノートと下書きの置き場。意味は標準入出力の口と同じである(「起動のしかた」を参照) |

引数が正しくないときは、理由を標準エラーに書いて終了コード 2 で終わる。トークンのファイルを読めないときと、トークンが 32 文字より短いときも同じである。トークンの値は、どこにも出さない。

### 待つ場所と守り

HTTP の口は `127.0.0.1` だけで待つ。待つアドレスを変える引数は無い。TLS は扱わず、前段のトンネルに任せる。MCP の口のパスは `/mcp` である。

サーバーは、届いた要求を次の順に検査する。1 つでも通らなければ、その段の状態コードを返して接続を閉じる。1 から 5 までは、本文を読む前に検査する。

1. `Authorization: Bearer <トークン>` が 1 つだけあり、トークンが一致すること。通らなければ 401 を返す。パスやメソッドの誤りより先に見るので、トークンを持たない相手には、それらが合っているかどうかも分からない。
2. `Origin` ヘッダーが無いこと。あれば 403 を返す。ブラウザは `Origin` を付け、ブラウザ以外のクライアントは普通は付けない。この口をブラウザから使う相手はいないので、付いている要求をすべて断る。
3. パスが `/mcp` で、メソッドが `POST` であること。通らなければ 404 か 405 を返す。SSE とセッションを提供しないので、`GET` と `DELETE` にも 405 を返す。
4. `MCP-Protocol-Version` ヘッダーが、無いか、`2025-11-25` か `2025-06-18` であること。通らなければ 400 を返す。
5. `Content-Length` が数字 1 つで、256 KiB 以下であること。重複や数字以外は 400、大きすぎれば 413、無ければ 411 を返す。`Transfer-Encoding`(chunked)は受け付けない。
6. 本文が JSON-RPC の 1 つのメッセージであること。通らなければ 400 を返す。配列(バッチ)は、中身をばらさずに全体を断る。

トークンは、どちらもハッシュにしてから、すべてのバイトを比べる。かかる時間の差から、トークンの中身が漏れないようにするためである。

1 つの接続で受ける要求は 1 つだけで、返事を送ったら必ず閉じる。ヘッダーは 16 KiB までである。要求を読み終える期限は 10 秒で、read 1 回ごとではなく要求全体に効く。返事を書き終える期限も 10 秒である。同時に処理する接続は 8 本までで、超えた分は待たせずに 503 で断る。断った後に届くデータは待たないので、503 が相手に届かないことがある。そのとき相手には、接続が切れたように見える。

### この口で使えるツール

標準入出力の口と違い、HTTP の口では、有効にしたツールだけが使える。有効でないツールは、呼び出しを拒否し、`tools/list` にも出さない。

`--enable` で有効にできるのは、`claudia_memory_remember` と `claudia_memory_draft` の 2 つである。

- `claudia_memory_remember` は、有効にしても、足せる枝は `home` だけになる。`branch` は省くか `home` を渡す。それ以外の値は、空文字や文字列でない値も含めて、すべて拒否する。
- `claudia_memory_draft` は、`--enable claudia_memory_draft` と `--drafts-dir` の両方を渡したときだけ使える。どちらかが欠けていれば、呼び出しを拒否し、`tools/list` にも、`initialize` の説明文の「この口で使えるツール」にも出さない。このツールは、下書きの置き場に新しいファイルを作るだけで、既に在るファイルを変えない。
- `claudia_memory_revise` と `claudia_memory_propose_core_change` は、書ける範囲を `home/` に絞る検査がまだ無いので、有効にできない。

AgentMemory の外のノートの読み出しは、`claudia_memory_recall` の一部なので、`--enable` は要らない。`--notes-root` と `--notes-folder` を渡せば、この口でも読める。

### 対応する MCP のバージョン

HTTP の口は、MCP の Streamable HTTP のうち、`initialize` で握手するバージョン(2025-11-25 と 2025-06-18)を話す。`initialize` がほかのバージョンを求めてきたときは、2025-11-25 を返す。

2026-07-28 のバージョンは握手を廃止したので、話せない。`MCP-Protocol-Version: 2026-07-28` の付いた要求には、平文の 400 を返す。新旧の両方を話すクライアントは、この返事を見て `initialize` からやり直すと、2026-07-28 の仕様書に書いてある。2026-07-28 のバージョンだけを話すクライアントは使えない。

### 常駐のサービスとトークンの作り方

native の構成では、`nix/modules/claudia-memory.nix` が systemd の user service `claudia-memory.service` を足す。サービスは `127.0.0.1:7911` で待ち、`claudia_memory_remember` と `claudia_memory_draft` を有効にする。トークンのファイル(`~/.config/claudia-memory/token`)か AgentMemory のフォルダが無い機械では、サービスは失敗にならず、起動が見送られる。

サービスは、`~/Documents/Obsidian/Zettelkasten/` の下の `ResearchNotes`・`LiteratureNotes`・`PermanentNotes`・`ProjectNotes` を読ませるフォルダとして(探す順もこの順)、同じ親の下の `FleetingNotes` を下書きの置き場として渡す。これらのフォルダが無い機械でも、サービスは失敗しない。systemd は、無いフォルダを見せずに起動する。

トークンは、次のコマンドで作る。値は画面にもシェルの履歴にも残らない。ファイルの権限は 600 になる。

```bash
openssl rand -hex 32 | install -D -m 600 /dev/stdin ~/.config/claudia-memory/token
```

`mise run nix:switch` の後でトークンを作ったときと、トークンを作り直したときは、サービスを起動し直す。

```bash
systemctl --user restart claudia-memory
```

systemd はトークンを `LoadCredential` でサービスに渡す。サービスから見えるホームフォルダの中は、次のフォルダだけである。vault のほかのフォルダは見えない。

| フォルダ | 見え方 |
|---|---|
| `~/Documents/Obsidian/AgentMemory` | 読み書きできる(`BindPaths`) |
| `~/Documents/Obsidian/Zettelkasten/` の `ResearchNotes`・`LiteratureNotes`・`PermanentNotes`・`ProjectNotes` | 読み出しだけ(`BindReadOnlyPaths`) |
| `~/Documents/Obsidian/Zettelkasten/FleetingNotes` | 読み書きできる(`BindPaths`)。サーバーが作るのは、下書きの新しいファイルだけである |

ノートのフォルダと下書きの置き場の bind には、`-` を前に付けてある。付けないと、フォルダが無い機械で bind に失敗し(終了の状態 226/NAMESPACE)、`Restart=on-failure` で起動し直しを繰り返す。`BindReadOnlyPaths` と複数の `BindPaths` が user service で効くことと、`-` を付けたときの動きは、`systemd-run --user`(systemd 262)で確かめた。`-%h/...` の形(前置きの `-` と `%h` の組み合わせ)は、`systemd-run` の `-p` では `%h` が展開されないので、同じ形の行を書いた試しの unit ファイルで確かめた。在るフォルダは見え、無いフォルダは飛ばして起動し、シンボリックリンクのフォルダはリンクの先のフォルダとして見える。

シンボリックリンクへの守りは、2 つの層に在る。

| 層 | 守り | 効く場面 |
|---|---|---|
| サーバーの検査 | 読ませるフォルダ自身か下書きの置き場自身がシンボリックリンクなら、読まない・書かない(「AgentMemory の外のノートを読む」と「下書きのツール」を参照) | 標準入出力の口と、sandbox の無い起動 |
| 常駐のサービスの `ConditionPathIsSymbolicLink=!` | 読ませる 4 つのフォルダと下書きの置き場のうち、1 つでもシンボリックリンクなら、サービスの起動を見送る | `claudia-memory.service` |

サービスに 2 つ目の層が要るのは、systemd の bind がリンクを辿り、リンクの先をサービスに見せるからである。サービスの中のサーバーには、リンクだったことが届かないので、1 つ目の層が効かない。リンクが 1 つでも在ると、ノートと下書きだけでなく、AgentMemory の読み書きも含めて、サービス全体が起動を見送られる。見送られたことは `systemctl --user status claudia-memory` の `unmet condition check` の行で分かる。無いフォルダはリンクでないので、この条件を通る。`~/Documents/Obsidian` のように、フォルダより手前の途中のリンクは、条件に掛からない(サーバーの検査が起動の時点で途中のリンクを受け入れるのと同じ線引きである)。

### `curl` で確かめる

トークンをコマンドの引数に書くと、ほかのプロセスから見える。次の形なら、`curl` は標準入力からヘッダーを読むので、引数には出ない。

```bash
sed 's/^/Authorization: Bearer /' ~/.config/claudia-memory/token |
  curl -sS -H @- -H 'Content-Type: application/json' http://127.0.0.1:7911/mcp \
    -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"claudia_memory_recall","arguments":{}}}'
```

### HTTP の口の記録

HTTP の口でも、ツールの呼び出しごとに、「呼び出しを確かめる」と同じ形の 1 行を標準エラーに出す。サービスで動かしているときは、systemd のジャーナルが時刻を付けて保存する。読むコマンドは `journalctl --user -u claudia-memory` である。

この口の制限で拒否した呼び出しには、`reason` に `not-enabled`(有効でないツール)か `branch-not-allowed`(`home` 以外の枝)が付く。ツールに届く前に断った要求は、次の形で出す。トークンと要求の中身は出さない。

```
claudia-memory: http result=refused status=401 reason=token
```

### 前段のトンネル

native の構成では、`nix/modules/cloudflared.nix` が systemd の user service `cloudflared.service` を足す。このサービスは Cloudflare Tunnel のクライアント `cloudflared` を動かし、公開のホスト名に届いた要求を `127.0.0.1:7911` へ運ぶ。トンネルのトークンのファイル(`~/.config/cloudflared/claudia-memory-token`)が無い機械では、サービスは失敗にならず、起動が見送られる。

ホスト名と転送先は、Cloudflare の画面の側が持つ。このリポジトリには書かない。以下の手順では、ホスト名の例に `memory.example.com` を使う。画面の項目名は、2026-12-17 に Cloudflare の公式の文書で確かめた。実際の画面では確かめていない。

#### トンネルを公開する手順

ホスト名の公開は最後に行う。先に公開すると、接続元を絞る規則が入るまでの間、どこからでも要求が届く。

1. **接続元を絞る WAF の規則を入れる。** 対象のドメインの画面で Security rules のページを開き、**Create rule** > **Custom rules** を選ぶ。**Rule name** に `claudia-memory: allow Anthropic only` と入れる。この名前は手順 6 で使う。条件の式に次の 1 行を入れ、**Choose action** で **Block** を選び、**Deploy** を押す。**Save as Draft** では規則が効かない。

   ```
   (lower(http.host) eq "memory.example.com" and not ip.src in {160.79.104.0/21 153.61.208.0/20})
   ```

   式の比較は大文字と小文字を区別するので、`lower()` を外すと、`MEMORY.example.com` のように大文字を混ぜた要求が規則に当たらないおそれがある。

   2 つの範囲は、Anthropic が [IP addresses](https://platform.claude.com/docs/en/api/ip-addresses) の「Outbound IP addresses」で公開している値である(2026-12-17 に確認)。コネクタの要求はどちらの範囲からも来るので、両方を書く。値は変わりうるので、入れる前にこのページを見る。この範囲は Anthropic の利用者全員が共有する。そのため、この規則を入れても、HTTP の口のトークンは要る。
2. **トンネルを作る。** Cloudflare の画面で **Networking** > **Tunnels** を開き、**Create a tunnel** を選ぶ。名前を付けて **Create Tunnel** を押す。次に出るインストール用のコマンドは実行しない。コマンドの引数にトークンが入っていて、シェルの履歴に残るためである。
3. **トンネルのトークンをファイルに置く。** 作ったトンネルの **Overview** タブの **Tunnel token** のカードで、トークンを表示させずにコピーする。続けて次のコマンドを実行する。

   ```bash
   wl-paste | install -D -m 600 /dev/stdin ~/.config/cloudflared/claudia-memory-token
   cliphist -preview-width 10000 list | grep eyJ | cliphist delete
   wl-copy --clear
   ```

   1 行目は、トークンを画面に出さずにファイルへ書く。2 行目は、クリップボードの履歴(cliphist)から、どこかに `eyJ` を含む項目をすべて消す。この環境の cliphist は、コピーした文字をすべて保存するためである。トークンは `eyJ` で始まるので、トークンを含むインストール用のコマンドを誤ってコピーしたときも、その項目が消える。`eyJ` を含むほかの項目(JWT など)も一緒に消える。`-preview-width 10000` を省くと、cliphist は項目の先頭の 100 文字しか見せないので、前置きの長いコマンドの中のトークンを見落とす。3 行目は、クリップボードを空にする。

   数秒待ってから、履歴にトークンが残っていないことを確かめる。次のコマンドは件数だけを出し、トークンは出さない。

   ```bash
   cliphist -preview-width 10000 list | grep -c eyJ
   ```

   `0` が出れば、残っていない。`0` でなければ、上の 2 行目の削除をやり直し、`0` になるまで確かめる。cliphist はコピーした文字を別のプロセスで保存するので、削除の後に保存が終わることがある。

   最後に、ファイル全体がトークンの 1 行だけから成ることを確かめる。次のコマンドは `OK` か `NG` だけを出し、トークンは出さない。

   ```bash
   grep -qzP '\AeyJ[A-Za-z0-9+/=_-]+\n?\z' ~/.config/cloudflared/claudia-memory-token && echo OK || echo NG
   ```

   `NG` なら、ファイルが無いか空であるか、インストール用のコマンドなど別のものをコピーしている。コピーから履歴の確認までをやり直す。
4. **サービスを起動する。** `start` でなく `restart` を使う。`start` は、すでに動いているサービスには何もしないので、置き直したトークンが読まれない。2 行目は、今回の起動の記録だけを出す。

   ```bash
   systemctl --user restart cloudflared
   journalctl --user _SYSTEMD_INVOCATION_ID=$(systemctl --user show -p InvocationID --value cloudflared)
   ```

   記録に `Registered tunnel connection` が出て、画面のトンネルの状態が `Healthy` になれば、トンネルはつながっている。トークンのファイルが無いと、1 行目は失敗を出さずに起動を見送る。
5. **ホスト名を公開する。** トンネルの **Routes** タブで **Add route** > **Published application** を選ぶ。サブドメインとドメインに、手順 1 の式に書いたホスト名を入れる。**Service URL** に `http://127.0.0.1:7911` を入れ、**Add route** を押す。パスは空のままにする。ホスト名の DNS のレコードが自動で作られるかどうかは、公式の文書で確かめられなかった。無ければ、公式の [DNS records](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/routing-to-tunnel/dns/) の手順で CNAME を足す。
6. **規則が効いていることを確かめる。** 次の 3 つを順に確かめる。1 つでも確かめられなければ、手順 5 で足したルートを消してから原因を調べる。公開したまま調べない。

   1. HTTP の口が動いていることを確かめる。次のコマンドが `401` を出せば、動いている。止まっていると、規則が効いていなくても要求が HTTP の口まで届かず、次の確かめの意味が無くなる。

      ```bash
      curl -sS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:7911/mcp
      ```
   2. 公開のホスト名への要求が断られることを確かめる。手元の機械は Anthropic の範囲の外にあるので、次のコマンドは `403` を出すはずである。`401` なら、規則が効かず、要求が HTTP の口まで届いている。`502` など、`403` 以外の値もすべて不合格とする。

      ```bash
      curl -sS -o /dev/null -w '%{http_code}\n' https://memory.example.com/mcp
      ```
   3. 断ったのが手順 1 の規則であることを確かめる。`403` は Cloudflare のほかの防御の機能も返すので、`403` だけでは合格にしない。対象のドメインの **Analytics** のページで **Events** タブ(Security Events)を開く。**Sampled logs** で今の要求を探し、手順 1 で付けた名前の規則が **Block** したことを見る。

#### 止め方と戻し方

| したいこと | 操作 |
|---|---|
| 今だけ止める | `systemctl --user stop cloudflared` を実行する。止まっているのは、手で `start` するか、`mise run nix:switch` を実行するか、user manager が起動し直す(機械の再起動など)までである |
| 止めたままにする | 上のコマンドの後で、トークンのファイルの名前を `claudia-memory-token.off` に変える。ファイルが無い間は、上の 3 つのどれが起きても起動が見送られる |
| 戻す | ファイルの名前を元に戻し、`systemctl --user start cloudflared` を実行する |
| 公開をやめる | 画面の **Routes** タブでルートを消し、ホスト名の DNS のレコードが残っていれば消す |
| トンネルのトークンが漏れた | 下の「トンネルのトークンが漏れたとき」の手順を行う |
| HTTP の口のトークンが漏れた | 下の「HTTP の口のトークンを作り直す手順」を行う |

linger が有効な機械では、ログアウトしても user manager が動き続ける。そのため、ログアウトとログインでは、止めたサービスは動き直さない。linger が無効な機械では、ログアウトで user manager が終わるので、次のログインで動き出す。

#### トンネルのトークンが漏れたとき

漏れたトンネルのトークンを持つ相手は、自分の機械を同じトンネルにつなぎ、届いた要求の `Authorization` の値を読める。そのため、HTTP の口のトークンも漏れたとみなし、次の順に両方を作り直す。

1. **Tunnel token** のカードで **Rotate token** を選び、**Also disconnect existing replicas** も選ぶ。選ばないと、漏れたトークンでつないだ接続が残る。
2. 下の「HTTP の口のトークンを作り直す手順」の手順 1 を行い、古い HTTP の口のトークンを失効させる。上の 1 の切断より先に行うと、残っている相手の接続から、新しいトークンも読まれる。
3. 新しいトンネルのトークンを、「トンネルを公開する手順」の手順 3 で置き直し、手順 4 で `cloudflared` を起動し直す。古い HTTP の口のトークンの失効より先に行うと、再開したトンネル越しにそのトークンを使われうる。Anthropic の接続元の範囲は利用者の全員が共有するので、相手が自分のコネクタから送る要求は、接続元を絞る規則では止まらない。
4. 「HTTP の口のトークンを作り直す手順」の手順 2 と 3 を行い、コネクタを足し直して、履歴を掃除する。

#### HTTP の口のトークンを作り直す手順

1. トークンのファイルを作り直し、`claudia-memory` を起動し直す。起動し直すまでは、古いトークンが使える。

   ```bash
   openssl rand -hex 32 | install -D -m 600 /dev/stdin ~/.config/claudia-memory/token
   systemctl --user restart claudia-memory
   ```
2. Claude のコネクタを消して、新しいトークンで足し直す。コネクタを足した後は、認証の設定(Request headers の値など)を変えられない([公式の文書](https://claude.com/docs/connectors/custom/remote-mcp)で 2026-12-17 に確認)。次のコマンドは、`Authorization` ヘッダーの値を、画面に出さずにクリップボードへ入れる。

   ```bash
   sed 's/^/Bearer /' ~/.config/claudia-memory/token | wl-copy
   ```
3. 貼り付けたら、クリップボードの履歴からトークンを消す。このトークンは `eyJ` を含まないので、トンネルのトークンを消すコマンドでは消えない。次のコマンドは、トークンのファイルと同じ文字を含む項目を消す。

   ```bash
   cliphist -preview-width 10000 list | grep -Ff ~/.config/claudia-memory/token | cliphist delete
   wl-copy --clear
   ```

   数秒待ってから、次のコマンドが `0` を出すことを確かめる。`0` でなければ、削除をやり直す。

   ```bash
   cliphist -preview-width 10000 list | grep -cFf ~/.config/claudia-memory/token
   ```

#### 遠隔のログを debug で見ない

Cloudflare の画面の **Live logs** と `cloudflared tail` では、ログの段階を debug にしない。debug の記録には要求のヘッダーがすべて入るので、HTTP の口のトークン(`Authorization` の値)が見ている画面に出る。

サービスの `--loglevel info` は、手元のジャーナルにだけ効く。遠隔の閲覧の段階は見る側が選び、`cloudflared tail` の既定は debug である。`cloudflared` 2026.11.1 に、遠隔の閲覧を止めるための引数は見つからなかった(`--management-diagnostics` が止めるのは、`/metrics` と `/debug/pprof` だけである)。閲覧には、Cloudflare Tunnel の編集の権限が要る。debug で開いてしまったら、開いている **Live logs** と `cloudflared tail` をすべて終えてから、上の「HTTP の口のトークンを作り直す手順」を行う。開いたままだと、新しいトークンもそこに流れる。

#### 403 と 411 の見分け方

Claude アプリからの要求が失敗したら、`journalctl --user -u claudia-memory` を見て、次の表で原因を分ける。

| 状態コード | `claudia-memory` のジャーナル | 原因 | 対処 |
|---|---|---|---|
| 403 | その時刻の行が無い | Cloudflare が止めた。手順 1 の規則か、ほかの防御の機能である | Cloudflare の Security Events で、止めた規則と接続元を見る。接続元が Anthropic の新しい範囲なら、規則に足す |
| 403 | `reason=origin` | 要求に `Origin` ヘッダーが付いている。ブラウザからの要求か、`Origin` を付けるクライアントである | HTTP の口が断る決まりどおりの動きである。Claude アプリからの要求で出たら、Issue #911 に書く |
| 411 | `reason=length-required` | 要求が `Content-Length` を持たずに届いた | 下の段落を読む |
| 400 | `reason=json` | 本文が JSON として読めない。`Content-Length` も `Transfer-Encoding` も無い要求では、`cloudflared` が QUIC の接続で本文を捨てるので、この形になる | 411 と同じ |

`cloudflared` は、`Content-Length` の付いた要求を、付いたまま HTTP の口へ渡す。長さの分からない要求は chunked で送るので、HTTP の口が 411 を返す。ルートの設定の **Disable Chunked Encoding** を有効にしても、411 は直らない。この設定は chunked をやめるだけで、`Content-Length` を足さない。ここまでは、`cloudflared` 2026.11.1 のソースを手元で動かし、HTTP の口につないで確かめた。

411 が続くときは、次の順に対処する。

1. Cloudflare の Configuration Rules の **Request Body Buffering** を、このホスト名だけ **Full** にして試す。Cloudflare が本文を最後まで受け取ってから送る設定である。これで `Content-Length` が付くかどうかは確かめていない。使える契約の種類も、設定の説明のページには書いていない。
2. 直らなければ、設定を戻して Issue #911 に書く。HTTP の口が chunked を受け付けるように作り直す必要がある。そのときの方針(`src/http.rs` を広げずに `oxhttp` へ乗り換える)は、PR #957 の「クレートの選定」に書いてある。

## 構成

規則を持つ部分を、運び方から切り離してある。標準入出力の口と HTTP の口が同じ規則を使い、後で別の保存先を足すときにも、規則を持つ部分をそのまま使うためである。

| ファイル | 役目 |
|---|---|
| `src/store.rs` | 保存先。パスの検査(`RelPath`)と、手元のフォルダを読み書きする `FsStore`。保存先は `Store` トレイトの後ろにある |
| `src/recall.rs` | 読み出し。本文・版の印・辿れる記憶とノートの一覧を作る。`path` の読み方(パス、`[[...]]`、フォルダの名前)を決める |
| `src/notes.rs` | AgentMemory の外の、読ませてよいノート。許可したフォルダを列挙し、名前が完全に一致したものだけを、読ませない印などを確かめてから読む |
| `src/draft.rs` | 下書きの置き場。題名の検査、ファイルの名前と frontmatter、上限を持つ。新しいファイルを作るだけで、既に在るファイルを変えない |
| `src/frontmatter.rs` | frontmatter の最小の読み書き。索引を作るスクリプトと同じ読み方で、触らない行をそのまま書き戻す。ノートの読ませない印は、読み落とさない側に倒した別の読み方(`Fields`)で読む |
| `src/write.rs` | 書き込み。記憶を足す・直す・起案を置く、の 3 つと、4 つの規則を持つ。時刻を知らない(今日の日付は引数で受け取る) |
| `src/mcp.rs` | MCP の口。JSON-RPC の 1 メッセージを受けて、返事を作る。ツールの呼び出しの記録の 1 行も作る。運び方と、記録の出し先を知らない |
| `src/gate.rs` | HTTP の口で使えるツールと枝の制限。`mcp` の手前と後ろに立つ。ソケットを知らない |
| `src/endpoint.rs` | HTTP の要求の検査と、答え方の決まり。ソケットを知らない |
| `src/token.rs` | トークンの読み込みと、定数時間の比較 |
| `src/http.rs` | HTTP の待ち受け。接続の数、期限、大きさを管理する。ヘッダーの解釈には `httparse` を使う |
| `src/main.rs` | 入り口と、標準入出力の口。引数を読み、`serve` なら HTTP の口を起動する。そうでなければ、1 行ずつ `mcp` に渡す。今日の日付を端末の時計から決める。呼び出しの記録を標準エラーに出す |

## 開発

```bash
cd tools/claudia-memory
cargo test          # 単体テストと、バイナリを起動する通しのテスト
cargo fmt
cargo clippy --all-targets -- -D warnings
nix build .#claudia-memory                      # リポジトリのルートで。単体ビルド
nix build .#checks.x86_64-linux.claudia-memory  # テストを Nix のサンドボックスの中で走らせる
```

通しのテストは、標準入出力の口が `tests/cli.rs`、HTTP の口が `tests/http.rs`、ノートと下書きが `tests/notes.rs` にある。どれも一時フォルダに小さな AgentMemory と vault を作り、本物の vault は読まない。`tests/notes.rs` は、シンボリックリンクと読ませないノートを本物のファイルで作り、許可の外のファイルの中身が返事に出ないことを確かめる。HTTP の口のテストは `127.0.0.1` だけで待ち、ポートは OS に選ばせる。
