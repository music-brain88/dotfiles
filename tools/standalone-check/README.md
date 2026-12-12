# standalone-check

配布文書(報告・依頼書・引き継ぎ資料・Issue と PR の本文)の自立可読性を機械的に点検する CLI である。`.config/skills/standalone-report-writing/SKILL.md` の「執筆後の点検手順」から呼ばれる。もとは Python スクリプトだったが、dotfiles に Python のツールを持たない方針で Rust に書き直した(Issue #639)。

## 何を検査するか

検査は 6 種類あり、次の表にコードと内容と重さを示す。

| コード | 内容 | 重さ |
|---|---|---|
| MAIN | 節の冒頭の段落が句点で終わる文を含まない | WARN |
| MAIN | 節の冒頭が表か箇条書きで始まる(見出しが主文を兼ねているか確認する) | INFO |
| TAIGEN | 段落が句点で終わらない、または文が名詞で終わる(体言止め) | WARN |
| LIST | 20 字以上の箇条書き項目が句点で終わらない | WARN |
| CONTEXT | 直前の会話を前提にする語(「こっち」「先方」「例の」「さっき」など) | WARN |
| TOUTEN | 1 文に読点が 3 つ以上あり、節がつながれている | WARN |
| TSUIKU | 「X は A、Y は B」型の並列で動詞がない(対句の疑い) | WARN |

CONTEXT は、「例の件」のように書き手と読み手が共有していると決めつけた対象を指す「例の」を WARN にする。直前の文字が漢字の「例の」(「事例の」「判例の」)と、直前が「この」「その」「次の」「上の」「表の」「以下の」の「例の」(例そのものを指す書き方)は WARN にしない。表の行でも段落と同じく、インラインコードの中は CONTEXT の検査の対象にしない。

判定は物理行ではなく段落単位で行う。連続する本文行と引用行は 1 つの段落に結合し、箇条書きは続きの行(インデント行と、空行を挟まない直後の行)を項目に結合する。行に `<!-- standalone: ignore -->` を置くと、その行は検査しない。

本ツールは文でない Markdown の構造を検査しない(Issue #649)。検査しない構造は次の 3 つである。

- 水平線: `---`・`***`・`___` だけの行(間の空白も許すので `- - -` も含む)を区切りとして扱う。MAIN は水平線を読み飛ばし、その次のかたまりを節の冒頭として見る。
- メタ情報の行: 前後に引用の行が無い 1 行だけの引用で、中身が「太字のラベルとコロン、その後ろに値」の形をしているものを指す。コロンは太字の内側(`**Diátaxis:**`)でも外側(`**Note**:`)でもよい。値が 40 字以内で、句点(`。`・`.`・`!`・`?` など)を含まないときだけメタ情報の行とする。Diátaxis の象限バッジ(`> **Diátaxis:** 📖 Reference`)がこれに当たる。MAIN はメタ情報の行も読み飛ばす。`> **Note:** 〜です。` のように文を含む引用は今までどおり検査する。
- リンクで始まる箇条書きの体言止め: 項目の先頭が Markdown のリンク(`[名前](先)` と、太字で包んだ `**[名前](先)**`)の箇条書きは索引の行として扱い、LIST の検査だけを外す。CONTEXT と、句点で終わる文への TAIGEN・TOUTEN・TSUIKU は今までどおり検査する。

## 使い方

```sh
standalone-check FILE [FILE ...]
standalone-check FILE --with-yomiyasu            # yomiyasu の lint も実行する
standalone-check FILE --yomiyasu-script PATH      # lint の場所を指定する(.py なら python3 で実行)
standalone-check FILE --json                      # JSON で出力する
```

終了コードは、WARN なしが 0、本ツールの WARN か yomiyasu の warn / error があれば 1、ファイルを読めないか lint を実行できなければ 2 である。INFO と yomiyasu の info は表示だけで、終了コードに影響しない。

lint の異常終了は、JSON を出力していても失敗として扱う。終了コードが 0 の場合も、応答は `findings` 配列を持つ JSON オブジェクトでなければならない。各指摘には文字列の `message` と `snippet` が必要で、`severity` は `info` / `warn` / `error` を大文字小文字を区別せずに受ける。`severity` の省略時は従来どおり `warn` とする。`line` や `rule` などの追加フィールドは保持する。応答形式が不正な場合は、終了コード 2 と `yomiyasu_status` の `failed` で返し、通常出力では `[SKIP]` と表示する。

`--with-yomiyasu` は `~/.claude/skills/yomiyasu/scripts/yomiyasu_lint.py`(次に `~/.copilot/skills/...`)を探し、`python3` で実行する。環境変数 `STANDALONE_CHECK_YOMIYASU` でも場所を指定できる。yomiyasu は dotfiles にコピーせず、`flake.nix` の flake input でタグを固定して参照している(上げ方は `docs/how-to/update-yomiyasu.md`)。

本ツールは、文書をパスの引数ではなく lint の標準入力で渡す(`<lint> - --json < FILE` の形)。yomiyasu 3.0.0 からの lint は、作業フォルダの外のファイルと、作業フォルダからの道筋に名前が点で始まる部分(`.config/` など)があるファイルを引数で渡されると、読まずに終了コード 2 で止まる。標準入力で渡せば、`.config/skills/` 配下の SKILL.md とリポジトリの外の文書を、どのフォルダで実行しても検査できる。v3.1.0 から v3.5.0 までの lint では引数で渡したときと標準入力で渡したときで、`--json` の出力と指摘の行番号は同じである。指摘の `file` には、lint の出力ではなく、本ツールに渡されたパスを入れる。`--yomiyasu-script` に渡す代役のスクリプトも、`-` と `--json` の 2 つの引数を受け、文書を標準入力から読む形にする(`tests/fixtures/fake_yomiyasu_stdin.sh`)。

### yomiyasu の指摘のうち除外するもの

本ツールは、yomiyasu の指摘のうち本環境の表記と衝突するものを、指摘の `rule`(規則の ID)で見分けて除外する。除外の理由は `.config/skills/standalone-report-writing/SKILL.md` の「yomiyasu の指摘の読み方」にある。次の表は、除外する指摘と見分け方を示す。

| 除外する指摘 | 見分け方 |
|---|---|
| 太字の頻度 | `rule` が `excess_bold` である |
| 箇条書きの比率 | `rule` が `excess_list` である |
| 用語「正本」 | `rule` が `slop_vocabulary` で、`message` が `「正本」`(鉤括弧つき)を含む |

- `rule` を持たない指摘と、`rule` が文字列でない指摘は除外しない。上流が出力の形式を変えたときに、指摘を消さずに表示するためである。`message` の文言だけを見て除外することはしない。
- 「正本」の判定は上流 v3.5.0 の `slop_vocabulary` の message の形「AI頻出語彙「<語>」が含まれています…」に依存する。この形は v2.5.0 から v3.5.0 まで変わっていない。v2.5.0 から v3.5.0 までの `snippet` は当たった語ではなく行全体で、当たった語は JSON に出ない。`snippet` で判定すると、同じ行にある別のスロップ語(「土台」など)の指摘まで消えるので、`message` の鉤括弧の部分で見分ける。上流がこの形を変えると、「正本」の指摘は除外されずに表示される。yomiyasu を上げるたびに、この形が変わっていないかを確かめる(`docs/how-to/update-yomiyasu.md` の更新手順)。
- Diátaxis の象限の絵文字(🎓🔧📖💡)は指摘を除くのでなく、lint に渡す前の文書から消す。本ツールは 4 つの字と、その直後の異体字セレクタ(U+FE0F)だけを消す。改行には触れないので、行の数と指摘の行番号は変わらない。ほかの絵文字は消さないので、今までどおり `emoji_prohibited` として表示される。本ツール自身の検査には元の文書を使う。象限の絵文字は docs の 4 つの象限を表す語彙として使っているので、読まない(`.config/skills/standalone-report-writing/SKILL.md` の表)。
- 象限の絵文字を `emoji_prohibited` の `message` で見分けて除く方式は採らない。lint は絵文字の指摘を 1 行につき 1 件だけ出し、`message` に載せる絵文字は先頭の 3 つまでである。象限の絵文字 3 つと飾りの絵文字 1 つが同じ行にあると、`message` で除いたときに飾りの絵文字を見逃す。
- 和欧文間の半角空白の指摘は、上流が v2 系から出さなくなったので、除外の対象から外した。
- 上流の `--doc-type`(文書の種類ごとに規則を外す)と `.yomiyasu-words/allow.txt`(語の一覧)は使わない。本ツールは点検する文書の種類を知らない。また、上流は `.yomiyasu-words/` を作業中のリポジトリの git の最上位から探すので、ほかのリポジトリで書く文書には dotfiles の一覧が適用されない。

## 開発

```sh
cd tools/standalone-check
cargo test                      # 単体テスト + tests/cli.rs(fixtures は #638 のレビューの再現ケース)
cargo run -- path/to/doc.md
nix build ..#standalone-check   # dotfiles ルートで nix build .#standalone-check
```

配布は `flake.nix` の overlay で `pkgs.standalone-check` を定義し、`nix/modules/dev-tools.nix` の `home.packages` に入れている。`mise run nix:switch` で `~/.nix-profile/bin/standalone-check` に入る。
