---
name: wt
description: "タスクの説明からブランチ名を自動生成し、herdr の worktree + workspace を立ち上げ、必要なら作業担当エージェントに委任する。ユーザーが新しい作業を始めたい・worktree を切りたい・「/wt」と言った時に使う。"
---

# Worktree 作成 (herdr)

## Overview

タスクの説明からブランチ名を自動生成し、herdr の worktree + workspace を立ち上げます。

司令塔はセッションを締めるときに `wtclose` を呼ぶ。締めの条件は、`wtclose` の Stop hook が呼ぶ検問スクリプトが確かめる(#658)。

司令塔のセッションは、素の `claude` で起動する。自動の要約の窓は、ユーザー設定で 1M に決まる(手順3「司令塔の起動」。#865・#869)。

司令塔は、新しいセッションで前のセッションの続きを始めるときに、最初に `wtload` を呼ぶ。`wtload` は、司令塔の名前を付け直し(手順3「司令塔の自己命名」と同じスクリプト)、状態ファイルを現物と atuin の履歴に突き合わせて、作業単位ごとの現況と次の入口を出す(#842)。

## Parameters

- **タスク説明**(必須): ユーザーが `/wt` に続けて入力する自然文。ブランチ名の生成、worktree/workspace の作成、および該当する場合はエージェントへの作業指示プロンプト作成の入力になる(実体は末尾の [引数](#引数) セクション参照)

## Steps

### 1. リポジトリの確認

**Constraints:**
- **MUST**: `git rev-parse --show-toplevel` でリポジトリルートを確認する
- **MUST**: git リポジトリでない場合は中断してユーザーに知らせる

### 2. ブランチ名の生成

ユーザーの入力からブランチ名を生成する。

**Constraints:**
- **MUST**: conventional commit message のような形式で生成する(`feat/` `fix/` `chore/` `ci/` `docs/` などの type を prefix にする)
- **SHOULD**: prefix 以降は英語の snake_case で、単語 2〜4 個を目安に簡潔に
- **SHOULD**: 迷ったら `feat/` か `fix/` に寄せる
- **MUST**: 生成したブランチ名が既存ブランチと重複していないか `git branch --list <name>` で確認する
- **MUST**: 重複する場合は接尾辞を変えて再生成する

### 3. worktree + workspace の作成

#### 司令塔の起動

司令塔のセッションは、素の `claude` で起動する。自動の要約(auto-compact)の窓は、ユーザー設定(`.config/claude/settings.json`。home-manager が `~/.claude/settings.json` に配る)の最上位の `"autoCompactWindow": 1000000` で 1M に決まる(#869)。Claude Code 2.1.334 から、1M の窓のモデルでも窓の既定(`auto`)は 400k になり、約 367k で自動の要約が走る。司令塔は決定者とのやり取りの経緯(何をいつ決めたか、どの質問が未回答か)を会話の中に持つので、司令塔は窓を 1M にして要約を遅らせる。worker の窓は 400k で、手順4「pane の用意とエージェント起動」の `herdr agent start` の引数 `--autocompact 400k` で明示する。起動のフラグは設定に勝つので、worker の窓は設定の 1M にならない。`/autocompact` と `/config` は、窓の値を読み取り専用の `~/.claude/settings.json` に保存できない(`docs/how-to/troubleshoot-nix.md` の「Claude Code の `/autocompact` と `/config` が設定を保存できない」参照)。窓の既定を変えるときは、`.config/claude/settings.json` を直して配備する。

```fish
claude
```

窓の決まり方は、2026-12-03 に司令塔と worker が `claude -p --no-session-persistence --debug-file <ファイル>` の debug ログの `effectiveWindow` で確かめた(Claude Code 2.1.334 と 2.1.335)。

| 条件 | `effectiveWindow` |
|---|---|
| ログイン済みのアカウントで、窓の指定なし | 380000(既定の 400k) |
| ログイン済みのアカウントで、`--settings '{"autoCompactWindow":1000000}'` | 980000(1M) |
| 同じ `--settings` と `--autocompact 400k` | 380000(フラグが設定に勝つ) |
| 隔離した `CLAUDE_CONFIG_DIR` に、このリポジトリの `settings.json`(最上位の `autoCompactWindow` が 1000000)を写したもの | 980000 |
| 同じ設定と `--autocompact 400k` | 380000 |
| 隔離した `CLAUDE_CONFIG_DIR` の設定の最上位の `autoCompactWindow` が 500000 | 480000 |
| 同じ設定と `--autocompact 400k` | 380000 |
| 同じ設定と `--autocompact auto` | 980000(隔離した環境の既定。フラグの `auto` も設定に勝つ) |
| 設定の `modelSettings.<モデル>.autoCompactWindow` が 500000 と `--autocompact 400k` | 380000(フラグはモデル別の値にも勝つ) |

優先順は、環境変数 `CLAUDE_CODE_AUTO_COMPACT_WINDOW`、起動のフラグ `--autocompact`、設定の順である。設定の中では、モデル別の `modelSettings.<モデル>.autoCompactWindow` が最上位より優先される。ログインしていない隔離した環境では、窓の指定なしでも `effectiveWindow` は 980000 になるので、設定の効き方は 500000 のような別の値で確かめる。

決定者は 2026-12-03 に、次の表の「採る」の形に決めた(#869)。評価軸は、役割(司令塔か worker か)で窓が分かれるか、崩れたときに気づけるか、司令塔の起動に覚えることが要るか、の 3 つである。

| 案 | 形 | 役割で分かれるか | 崩れ方と、気づけるか | 司令塔の起動 |
|---|---|---|---|---|
| 採らない(#866 の形) | 2026-12-03 の PR #866 では、司令塔を `claude_commander` という fish の関数(`claude --autocompact 1M` を実行する)で起動していた。worker は `--autocompact 400k` | 分かれる | 素の `claude` で起動した司令塔の窓が 400k になる。`/wtload` の注意で気づける | 別の名前を覚える |
| 採る | 設定の最上位で既定を 1M にし、worker は `--autocompact 400k` | 分かれる | 起動のフラグを失った worker(herdr が `claude --resume <id>` で復元した pane)の窓が 1M になる。気づく仕組みは `herdr-ctx` の側に足す(#867・#868) | 素の `claude` |
| 採らない | 設定の `modelSettings` でモデルごとに決める | 分かれない。司令塔と worker のモデルを入れ替えた日に、値も逆になる | 何も出ずに逆になる | 素の `claude` |

採る形では、`/wt` を使わないふだんのセッションの窓も 1M になる。決定者は、これを承知で決めた。司令塔は、Claude Code が窓の優先順(環境変数・フラグ・設定)や設定のキーの名前を変えたとき、または herdr がフラグを失った worker の窓を見つけられないと分かったときに、この形を見直す。

**Constraints:**
- **MUST**: 司令塔は、`--autocompact` を付けずに素の `claude` で起動する。`--model`・`-c` などの引数は付けてよい。`/wtload` は、司令塔のセッションの起動の引数と配備されたユーザー設定を読み、窓が 1M でないと分かったときは「窓が 1M でない」の注意を、1M かを決められないとき(ユーザー設定に値が無い、`modelSettings` に 1M より小さい値が在る、など)は「窓が 1M かを確かめられない」の注意を、1 行出す(`/wtload` の SKILL.md の「窓の確かめ方と、確かめられないこと」参照)
- **MUST NOT**: 環境変数 `CLAUDE_CODE_AUTO_COMPACT_WINDOW` をシェルに export しない。この変数は起動のフラグと設定より優先される(2026-12-03 に `--autocompact 1M` と `CLAUDE_CODE_AUTO_COMPACT_WINDOW=500000` を両方渡して、窓が 500k になることを確かめた)。pane が環境を引き継ぐと、司令塔と worker の窓が同じ値になる

#### 司令塔の自己命名

worktree を作成する前に、司令塔自身に安定した名前を付ける。作業者からの上り報告(手順5「(3) 上り=内容」参照)の push 先として使うため。名前の規則は同梱スクリプト `commander_rename.sh` に閉じ込めてある。`/wtload` も最初に同じスクリプトを呼ぶので、規則を直す場所は 1 か所である(#842)。

```bash
bash ~/.claude/skills/wt/commander_rename.sh
```

スクリプトの結果は stdout の 1 行と終了コードで返る:

| stdout | 終了コード | 意味 |
|--------|-----------|------|
| 採用した名前 | 0 | 名前を付けた。または、自分の pane が既に持っていた名前をそのまま使う |
| (なし) | 1 | 名前を採れなかった(`commander-<repo名>` から `commander-<repo名>-20` まで全部取られている、または herdr が `agent_name_taken` 以外の理由で断った)。理由は stderr に出る |
| (なし) | 2 | git リポジトリの外、herdr の外(`$HERDR_PANE_ID` が無い)、または herdr のコマンドが無い。理由は stderr に出る |

**Constraints:**
- **MUST**: 名前の付け直しは、このスクリプトで行う。司令塔は `herdr agent rename` を手で打たない。規則を変えるときは、スクリプトとこの説明を一緒に直す(`/wtload` は、このスクリプトの実行を前の司令塔のセッションの目印にも使う。コマンドの字面は `wtload` のテストが守る)
- **MUST**: `$HERDR_PANE_ID` は herdr が各ペインのシェルに注入する環境変数で、司令塔自身の pane を自己識別する(実機確認済み)
- **MUST**: スクリプトは、名前の元を `commander-<repo名>`(`git rev-parse --show-toplevel` の basename)にする。複数リポジトリで司令塔が並行稼働しても衝突しない
- **MUST**: スクリプトは、`<repo名>` を herdr が受け付ける形に直してから使う(#857)。herdr が受け付ける名前は、先頭が英小文字で、英小文字・数字・`-`・`_` だけから成る 1〜32 文字である。スクリプトは英大文字を小文字にし、herdr が断るほかの字を `-` に置き換え、両端の `-` を落とす(例: `My-Repo` → `commander-my-repo`、`foo.nvim` → `commander-foo-nvim`)。この文書の `commander-<repo名>` は、どれもこの直した後の名前を指す
- **MUST**: `<repo名>` は 19 文字までである(`commander-<repo名>-20` が 32 文字に収まる長さ)。直した後の名前がそれより長いとき、スクリプトは 14 文字で切り、`-` と、元の basename のチェックサムの 16 進 4 桁を付ける(例: `terraform-aws-modules-foo` → `commander-terraform-aws-` + 4 桁)。頭が同じ長い名前のリポジトリ同士が、同じ名前にならないためである。司令塔は名前を自分で組み立てず、スクリプトの出力(名前の元だけが要るときは `--base`)を使う
- **MUST**: 自分の pane が、切る前の名前(`commander-` + 切っていない 20〜22 文字の `<repo名>`)を既に持っているとき、スクリプトは付け直さずにその名前を出す。この名前は #857 より前に herdr が受け付けていた名前で、前のセッションの worker がその名前あてに push を送ってくることがあるためである。名前の無い pane には、切った名前を付ける
- **MUST**: `--suffix <語>` の語に使える字は、英小文字・数字・`_`・`-` だけである。`commander-<repo名>-<語>-20` が 32 文字に収まらない語は、スクリプトが終了コード 64 で断り、付けられる文字数を stderr に出す
- **MUST**: 司令塔は、`/wt` を始めるたびにスクリプトを呼ぶ。スクリプトは、自分の pane が既に `commander-<repo名>` か `commander-<repo名>-` で始まる名前を持っていれば、付け直さずにその名前を出す。前のセッションの worker が、その名前あてに push を送ってくることがあるためである。同じセッションで `/wtload` と `/wt` の両方が呼んでも、名前は変わらない
- **MUST**: 自分の pane がまだ名前を持っていなければ、スクリプトは `commander-<repo名>`、`commander-<repo名>-2`、`-3`…の順に `herdr agent rename "$HERDR_PANE_ID" <名前>` を試し、`agent_name_taken` で断られなかった最初の名前を採る。rename は herdr デーモン再起動・セッション終了を跨いで pane に名前が残るため、過去セッションの pane が同名を保持していることがある(実例3件: #427)。`agent_name_taken` 以外の失敗では、スクリプトは次の候補を試さずに終了コード 1 で止まる
- **MAY**: 同一リポジトリで複数司令塔が同時稼働している場合、どの司令塔か人間が識別しやすいように、タスク由来の意味サフィックスを `--suffix <語>` で付けてよい(例: `--suffix dpp` で `commander-dotfiles-dpp`。取られていれば `commander-dotfiles-dpp-2`…)。要件はユニークであることのみ
- **MUST**: サフィックス付き名を採用した場合、以降そのセッションで使う「作業指示プロンプト」内の司令塔宛先(手順4テンプレートの `commander-<repo名>` 箇所すべて。【相談】【報告】の push 2箇所と、「## 相談」の無応答フォールバックの `herdr agent get` の計3箇所)を、スクリプトが出した名前に統一する
- **MUST**: 終了コード 1 のときは、名前を持っている古い pane を閉じるかを利用者に相談する。終了コード 2 で herdr の外と出たときは、herdr の pane の中で呼び直す
- **MUST NOT**: 名前を付けるのは司令塔自身(`$HERDR_PANE_ID`)の pane だけである。スクリプトも自分の pane だけを rename する。作業者や他ペインの名前を司令塔側から書き換えない

```bash
herdr worktree create --cwd <repo-root> --branch <branch-name> --base main --focus
```

**Constraints:**
- **MUST**: worktree 作成前に `git fetch origin && git merge --ff-only origin/main` でローカル main を最新化する(特にマージ直後に続けて次の worktree を切る連続運用で必須。詳細: `/wtclean` Troubleshooting「git branch -d の not yet merged to HEAD 警告」参照)
- **MUST**: ベースブランチはデフォルト `main`。ユーザーが入力内で別のベースを指定した場合はそれに従う
- **MUST**: 作成結果(worktree のパス、workspace ID)をユーザーに報告する
- **MUST**: 応答 JSON の `result.root_pane.pane_id`(worktree 専用 workspace のルート pane)を控えておく。手順4でエージェント用 pane を割る際の split 元として使う

#### worktree の準備

worktree 作成直後に以下を行う:

**Constraints:**
- **MUST**: worktree 内の全部の `.mise.toml` を trust する: `find <worktree-path> -name .mise.toml -not -path '*/node_modules/*' -not -path '*/target/*' -exec mise trust {} \;`(ルートだけを trust しても、子ディレクトリ(`backend/`・`frontend/` など)の `.mise.toml` は未信頼のまま残る。`.mise.local.toml` や `mise.toml` も拾うなら `-name '*mise*.toml'` にする。詳細: Troubleshooting「mise trust 忘れ」参照)
- **MUST**: allowlist を配置する: `mkdir -p <worktree-path>/.claude && cp ~/.claude/templates/wt-settings.local.json <worktree-path>/.claude/settings.local.json`
  - コピー元は `<repo-root>/.config/claude/templates/...` ではなく `~/.claude/templates/...` を使う。`<repo-root>` は `/wt` を呼び出した対象リポジトリ次第で変わり、dotfiles 以外のリポジトリではこのテンプレートを含まないため
  - `~/.claude` への反映は home-manager 経由(`home.nix` の `home.file ".claude".source = ./.config/claude`)で、`mise run nix:switch` 実行時に `/nix/store` スナップショットへの per-file symlink が生成される方式。テンプレートを追加・変更したら `mise run nix:switch` を実行しないと `~/.claude/templates/` に反映されない(詳細: Troubleshooting「allowlist テンプレートの cp 失敗」参照)
  - 定型で安全な操作(`git`・`gh`・`mise`・`herdr` の一部サブコマンド、司令塔がタスク指示を置く作業記憶 `~/Documents/Obsidian/AgentMemory/workbench/` の読み書き、vault が無い機械でタスク指示を置くスクラッチパッドの読み取り)を宣言的に許可し、作業者の permission 往復(A類)を設計で消す。詳細は allowlist テンプレート本体を参照

### 4. エージェントの起動(任意)

タスク内容が具体的な場合、新しい workspace でエージェントを起動してタスクを渡す。

#### 指示書の材料集め(Explore)のモデル

作業指示プロンプトの「## 背景」に載せる事実(関連ファイル・行番号・既存の契約・テスト基盤)を Explore サブエージェントに集めさせる場合の指針:

**Constraints:**
- **SHOULD**: Explore の `model` は `opus` を既定にする。実装制約(置き場・鍵の材料・テスト基盤の `cfg(test)` 制約・docs のドリフト)まで洗い出したいときだけ `fable` にする(所要とトークンは 2〜3 倍、md ファイルの行番号がずれる癖がある。ズレ幅はまちまちで、2026-09-27 の比較では 5 件中 4 件が 1〜3 行、1 件は 9 行だった)
- **SHOULD**: 報告の長さは「5,000 字程度」のような目安ではなく、数えられる制約(引用 N 本まで・1 節 M 行まで)で書く(2026-09-27 の比較では 3 モデルとも目安を守らなかった)
- **MUST**: Explore の報告の行番号は司令塔が `sed -n` / `grep -n` で標本検査してから指示書に写す(モデルに依らず md の行番号はずれうる)

#### GPG パスフレーズキャッシュの事前チェック

worker はコミット時に GPG 署名で詰まりやすい(worker pane は tty を持たず pinentry を表示できない構造的制約。詳細: Troubleshooting「GPG 署名コミットは worker pane から pinentry を出せない」参照)。委任前に、pinentry なしで署名できるかを確認し、できなければキャッシュを温めておく。

```bash
bash ~/.claude/skills/wt/gpg_cache_check.sh
```

スクリプトの結果は stdout の 1 行と終了コードで返る:

| stdout | 終了コード | 意味 |
|--------|-----------|------|
| `cached=1` | 0 | pinentry を出さない設定の試しの署名が通った(worker の署名コミットも通る) |
| `cached=0` | 1 | 試しの署名が失敗した(パスフレーズが要る、鍵が無いなど)。gpg の理由は stderr に出る |
| (なし) | 2 | `user.signingkey` が設定されていない、gpg を実行できない、`GPG_CACHE_CHECK_TIMEOUT` が正の秒数でない、または試しの署名が時間切れになった。理由は stderr に出る |

**Constraints:**
- **MUST**: 確認は同梱スクリプト `gpg_cache_check.sh` で行い、司令塔が手書きのワンライナーで判定しない。判定の手順をスクリプトに閉じ込めておけば、手順を直すときに直す場所が 1 か所で済む。以前は SKILL.md の本文に awk を書いていたが、Claude Code は skill を引数つきで呼ぶと、本文にある位置引数の形(ドル記号と数字)を引数の語に置き換えるため、本文の awk は呼び方次第で壊れた(#666)。スクリプトのファイルは置き換えの対象にならない
- **MUST**: スクリプトは次の手順で判定する: `git config user.signingkey` で署名鍵を取得し、`gpg --batch --pinentry-mode error --clearsign -u <署名鍵> -o /dev/null` を 1 回実行する(標準入力には短い固定の文字列を渡す)。`--pinentry-mode error` は、パスフレーズが要るときに尋ねずに失敗させるので、成否が「pinentry を出せない worker pane で署名が通るか」と一致する。試しの署名は `timeout` で区切り(既定 10 秒。環境変数 `GPG_CACHE_CHECK_TIMEOUT` で、0 より大きい整数か小数の秒数に変えられる。`0` や `--help` のような値を渡すと、`timeout` が期限なしになったり gpg を実行せずに成功したりするので、スクリプトはそれ以外の値を終了コード 2 で拒む)、出力は `/dev/null` に捨てるので、ファイルは残らず、鍵束と gpg-agent の設定も変わらない。手順を変えるときはスクリプトとこの説明を一緒に直す
- **MUST**: 以前の判定(gpg-agent の KEYINFO 行のうち `[S]` サブキーの cached の列を読む方式)には戻さない。2026-11-14 の実測で、その列が `-` のまま試しの署名が通り、判定が署名の可否とずれた(#814。経緯は Troubleshooting「keygrip 特定の awk が [E] サブキーを拾ってキャッシュを誤判定する」)
- **MUST**: 終了コード 2 を受けたら、キャッシュの有無を推測せず、stderr の理由(`user.signingkey` 未設定・gpg が PATH に無い・時間切れなど)を添えて、署名できるかを確かめられなかったとユーザーに報告する。時間切れは gpg-agent が応答していないことを表しうるので、`cached=0` とは別に扱う
- **SHOULD**: 冷えている(`cached=0`)場合、ユーザーに1回署名(`echo test | gpg --clearsign -o /dev/null`)によるキャッシュ温めを依頼する
- **MAY**: 温めは委任と並行に進めてよいが、worker がコミットに到達する前に温まっているのが望ましい

#### 作業物の置き場(作業記憶)

司令塔は、指示書・判定表・報告・供養ログを、vault の作業記憶 `AgentMemory/workbench/<project>/` に置く(#658)。これらはセッションとマシンを跨いで読まれるため、セッションが終わると消えるスクラッチパッドには置かない。`herdr agent wait` の待ち受けログは、そのセッションの中だけで使うので、スクラッチパッドに残す(手順5(2) 参照)。

作業記憶の場所は、締めの検問スクリプトが求める。検問と同じ求め方(記憶の配線 `autoMemoryDirectory` を先に見る)を使うため、司令塔は自分で組み立てない:

```bash
wb="$(bash ~/.claude/skills/wtclose/close_gate.sh --where workbench_dir)" && mkdir -p "$wb"
```

作業記憶に置く md は、先頭に次の frontmatter を持つ:

```yaml
---
type: agent-workbench
kind: brief
unit: <branch-name>
created: <YYYY-MM-DD>
---
```

**Constraints:**
- **MUST**: `kind` は `brief`(指示書)・`verdict`(判定表)・`report`(報告)・`memorial`(供養ログ)・`handoff`(HANDOFF.md の写し)のどれかにする。`index` は検問が書く一覧の専用で、司令塔は使わない
- **MUST**: `unit` は、作業物が属する作業のブランチ名にする(指示書を書く時点では PR 番号がまだ無いため)。PR 番号で書く場合は `"#663"` のように引用符で囲む(囲まないと YAML が `#` から後ろをコメントとして読む)
- **SHOULD**: 1 つの記憶に複数のリポジトリを束ねている場合は、`unit` にリポジトリの修飾子を付ける(`"owner/repo#663"`、`"owner/repo@feat/x"`)。修飾子を省いた `unit` は、検問が走っているリポジトリの単位として読まれる
- **MUST**: ファイル名は `<YYYYMMDD>-<kind>-<ブランチ名の / と _ を - に置き換えたもの>.md` にする(例: `20261004-brief-feat-wtclose-close-gate.md`)。同じ日に同じ組み合わせがもう 1 つ要るときは `-2` を付ける
- **MUST NOT**: 作った後で別のフォルダへ移さない。メモリや起動プロンプトが絶対パスで参照する
- **MUST**: 次のセッションでも読む作業物は、状態ファイル・セッションノート・メモリのどれかからリンクする。どこからも辿れなくなって 14 日を過ぎた作業物は、締めの検問が忘れる候補として一覧に出す(消すのはユーザーの OK の後)
- **MUST**: `--where` が失敗する環境(vault が無い機械)では、従来どおり司令塔自身のスクラッチパッドディレクトリに置く

#### pane の用意とエージェント起動

司令塔は、pane の用意とエージェント起動を分けて行う。エージェント起動はさらに、起動プロンプトを付けない `herdr agent start`(1 段目)と、名前宛ての `herdr agent prompt` による起動プロンプトの送達(2 段目)に分ける。herdr 0.9.1 では、起動プロンプトを引数に付けた `agent start` がタイムアウトし、worker に名前が付かないため(詳細: Troubleshooting「起動プロンプト付きの agent start が 0.9.1 でタイムアウトし worker に名前が付かない」参照)。まず worktree 専用 workspace のルート pane(手順3で控えた `result.root_pane.pane_id`)から下に pane を割り、作業指示は作業記憶(上記「作業物の置き場」参照)にファイルとして書く(長文プロンプトを直接 inline できない理由は下記 Constraints 参照):

```bash
herdr pane split --pane <root-pane-id> --direction down --cwd <worktree-path>
```

新しい pane-id は応答 JSON の `result.pane.pane_id` から取得する。続けて作業指示をファイルに書き、起動プロンプトを付けずにエージェントを起動する(1 段目):

```bash
cat > "$wb/<YYYYMMDD>-brief-<branch-slug>.md" <<'PROMPT'
---
type: agent-workbench
kind: brief
unit: <branch-name>
created: <YYYY-MM-DD>
---

<作業指示プロンプト（複数行可）>
PROMPT

herdr agent start claude-<branch-name 由来のユニーク名> --kind claude --pane <new-pane-id> -- --model <model> --effort <effort> --permission-mode auto --autocompact 400k
```

1 段目が成功すると、`agent start` は終了コード 0 を返し、結果 JSON の `result.agent` に付けた名前(`name`)・`"agent_status":"idle"`・`"interactive_ready":true` が入る(2026-10-05 の実測では約 4.0 秒で戻った)。司令塔は、これと `herdr agent get <名前>` の成功で名前が登録されたことを確かめる。続けて司令塔は、手順5(1)の Constraints のとおり `herdr agent read` で、メニューが出ていないことと、入力欄に未送信のテキストが残っていないことを確かめる。そのうえで、起動プロンプトを名前宛ての `agent prompt` で渡す(2 段目):

```bash
herdr agent get claude-<branch-name 由来のユニーク名>
herdr agent read claude-<branch-name 由来のユニーク名> --source visible

herdr agent prompt claude-<branch-name 由来のユニーク名> "<作業記憶のディレクトリ>/<YYYYMMDD>-brief-<branch-slug>.md をあなた自身が読み(サブエージェントに委任しない)、その内容全体をあなたへの作業指示として忠実に実行してください。" --wait --until working --until blocked
```

2 段目の後、司令塔は手順5(1)の標準手順で `working` への遷移を確かめる。司令塔は `herdr agent get <名前>` で状態を読み、次のように分ける:
- `working` なら、司令塔は手順5(2)の `herdr agent wait` を仕掛ける
- `blocked` なら、worker は承認待ちのメニューを出している。司令塔は Enter で追撃せず、下記 Constraints の blocked の項のとおりユーザーに知らせる
- どちらでもなければ、司令塔は `herdr agent read` でメニューが出ていないことを確かめたうえで、`herdr pane send-keys <pane-id> Enter` で追撃する(詳細: 手順5「(1) 下り=指示」の Constraints 参照)

**Constraints:**
- **MUST**: pane の用意は `herdr pane split` で行う。split 元の `--pane` には手順3の `result.root_pane.pane_id`(worktree 専用 workspace のルート pane)を使う。司令塔自身の pane(`$HERDR_PANE_ID`)を split 元にすると、worker pane が司令塔の workspace 側に作られてしまい、worker を worktree 専用 workspace に置く設計(旧構文の `--workspace` 指定が担っていた部分)が壊れる
- **MUST**: `--cwd` は必須。省略すると split 元 pane の cwd を引き継ぎ、worktree 外で作業が始まってしまう
- **MUST**: `pane split` の `--direction down` で pane を上下分割にする(省略時はデフォルトの `right` で左右分割になってしまう)
- **MUST**: pane split 直後に `herdr agent start` を投げない。split 直後は pane 内のシェルがまだ使える状態になっておらず、`agent_pane_busy`(`agent target pane <pane-id> is not an available shell`)で拒否されうる。`herdr pane process-info --pane <new-pane-id>` の `result.process_info.foreground_processes[].name` で前面プロセスがシェルになったことを確認してから起動し、確認できなければ数秒待って再試行する(詳細: Troubleshooting「pane split 直後の agent start が agent_pane_busy で拒否される」参照)
- **MUST NOT**: `herdr agent start` に `--workspace` / `--cwd` / `--split` / `--focus` を渡さない。herdr 0.7.5 で廃止され `unknown option` エラーになる。pane はあらかじめ `pane split` で用意し、`agent start` には `--pane <pane split で得た pane-id>` を渡す
- **MUST**: `--kind claude` が実行ファイルの正典を与えるため、`--` 以降には実行ファイル名(`claude`)を含めず、引数のみを渡す
- **MUST NOT**: `agent start` の `--` 以降に起動プロンプトを付けない。herdr 0.9.1 では、起動プロンプト付きの `agent start` は worker を起動するものの、約 30 秒(既定の `--timeout 30000`)後に `timeout` エラーと終了コード 1 を返し、worker に名前が付かない(2026-10-05 に 5 体中 5 体で再現。詳細: Troubleshooting「起動プロンプト付きの agent start が 0.9.1 でタイムアウトし worker に名前が付かない」参照)
- **MUST**: 2 段目に進む前に、1 段目の終了コードが 0 であること、結果 JSON の `result.agent.name` が付けた名前で `result.agent.interactive_ready` が `true` であること、`herdr agent get <名前>` が成功することを確かめる。1 段目が `timeout` を返した場合や、`agent get` が `agent_not_found` を返した場合は、名前宛ての 2 段目を送らず、Troubleshooting「起動プロンプト付きの agent start が 0.9.1 でタイムアウトし worker に名前が付かない」の回復手順に従う
- **MUST**: 作業指示プロンプトは起動プロンプトに直接 inline しない。作業指示は作業記憶(上記「作業物の置き場」参照)にファイルとして書き、起動プロンプトは「<パス> をあなた自身が読み(サブエージェントに委任しない)、その内容全体をあなたへの作業指示として忠実に実行してください。」の1行にして、2 段目の `agent prompt` で渡す。起動プロンプトの `<パス>` は、`$wb` を展開した絶対パスで書く。複数行 heredoc を `agent start` の `AGENT_ARG` にそのまま渡すと `invalid_agent_argument: agent arguments cannot be encoded safely for the target shell` で拒否された(詳細: Troubleshooting「長文プロンプトの inline 渡しが拒否される」参照)。`agent prompt` の `<TEXT>` に複数行を渡したときの挙動は確かめていない
- **MUST**: 起動プロンプトには「自分で読む(サブエージェント委任禁止)」を明記する(上記の文言に含まれている「あなた自身が読み(サブエージェントに委任しない)」を削らない)。「読み、実行してください」だけだと作業者本人が読むか委任するかが曖昧になり、fork サブエージェントへの委任という遠回りな解釈を許して初手で止まりうる(詳細: Troubleshooting「起動プロンプトのファイル読みを fork サブエージェントに委任して初手で止まる」参照)
- **MUST**: 2 段目の `agent prompt` には `--wait --until working --until blocked` を付ける。`--until` を省いた `--wait` は `idle` / `done` / `blocked` のどれかまで待つため、起動プロンプトでは worker の最初のターン(作業全体)が終わるまで戻らない。2026-10-05 の実測では、司令塔が `--wait --timeout 60000` で送ったところ、60,039 ms 後に `timeout`(`timed out waiting for agent status`)と終了コード 1 が返った。このとき submit は成功しており、直後の `herdr agent get` は `agent_status: "working"`・`interactive_ready: true` を返し、名前も保たれていた。`--until working --until blocked` を付けると受理の直後に戻るという挙動は、`herdr agent prompt --help`(0.9.1)の記述に基づく(help は、submit 後 5000 ms 以内に `working` か `blocked` を観測できなければ `agent_prompt_stalled` を返すとも書いている)。2026-10-05 に司令塔がこの 2 段で worker 3 体を起動して確かめた: 1 段目(起動プロンプトなしの `agent start`)は 3 体とも 3.5〜4.0 秒で終了コード 0 を返し、結果 JSON に名前と `interactive_ready: true` が入っていた。2 段目(`agent prompt <名前> "<起動プロンプト>" --wait --until working --until blocked --timeout 30000`)は 3 体とも 0.5〜0.6 秒で終了コード 0 と `agent_status: "working"` を返し、`agent_prompt_stalled` は出なかった
- **MUST**: 2 段目が `agent_prompt_stalled` や `timeout` を返しても、submit の成否は戻り値で決めず、上記の手順5(1)の `herdr agent get` で確かめる(2026-10-05 の実測では、`timeout` が返っても submit は成功していた)
- **MUST**: エージェント名はセッション全体でユニーク制約があるため、固定名 `claude` ではなくブランチ名由来の名前にする。変換ルール: ブランチ名から prefix(`fix/` 等)を除き、`_` と `/` を `-` に置換して `claude-` を前置する(例: `fix/wt_agent_start_options` → `claude-wt-agent-start-options`)。herdr の agent 名は 1〜32 文字に制限されており(超過すると `invalid_agent_name: agent name must start with a lowercase letter and contain only lowercase letters, digits, '-' or '_' (1-32 characters)` で起動に失敗する)、変換後の名前が32文字を超える場合は、意味が保たれる範囲で単語を間引いて32文字以内に短縮する(ユニーク性が保てればよい)。実例(2026-08-01、#539): `fix/wt_agent_prompt_submit_check` → `claude-wt-agent-prompt-submit-check`(35文字)が拒否され、`claude-wt-prompt-submit-check`(29文字)に短縮して復旧した
- **MUST**: 作業者モデル(`--model <model>`)は下記「作業者モデルの選択基準」で決め、既定は `claude-opus-5-5`(司令塔=メインセッションが計画とレビュー、作業者が実装を担う分業は変わらない)。ユーザーが入力内で別モデルを指定した場合はそれに従う
- **MUST**: `--permission-mode auto` で起動する。定型操作は自動承認され、判断が必要な操作だけが blocked として表面化する
- **MUST NOT**: `--dangerously-skip-permissions` は使わない(監督を全て外すのではなく、エスカレーションのレーンを残すのが目的)
- **MUST**: `--autocompact 400k` を付けて起動する。worker の自動の要約の窓を、設定の既定(1M)ではなく役割で 400k に決めるためである。起動のフラグは設定に勝つ(手順3「司令塔の起動」の実測の表)。司令塔は設定の 1M で動き、worker と司令塔のモデルを入れ替えた日も、窓は役割に付いて変わらない。このフラグを付け忘れた worker の窓は、設定の 1M になる。worker の context の閾値(300,000 トークン)は、この 400k の窓から決めている(下記「worker の自動の要約の窓と context の閾値」参照)
- **MUST**: それでも blocked が発生した場合、司令塔は代理承認できない(Claude Code が禁止している)。司令塔の責務は「即検知して人間に知らせる」まで(#332 の対話プロトコル参照)
- **MUST**: auto mode 起動がハーネス(auto mode 分類器)に拒否された場合、AskUserQuestion 等でユーザーに auto mode 起動の許可を明示的に確認してから再実行する(詳細: Troubleshooting「auto mode 起動の拒否」参照)
- **MUST NOT**: タスクが曖昧な場合は起動しない。**MUST**: その場合は workspace の準備完了だけ報告して終わる

#### 作業者モデルの選択基準

司令塔が「作業者にどれだけ判断を委ねるか」で決める。変更するファイル数ではなく、必要な判断の量・完了条件の検証可能性・変更が挙動に与える影響を優先する(下の effort 表にある「複数ファイル」は思考予算の目安であり、モデル選択の基準ではない)。既定は `claude-opus-5-5`(暫定運用):

| モデル | 使いどころ |
|--------|-----------|
| `claude-opus-5-5`(既定) | 既存仕様の読み解き・選択肢の比較・指示書の前提と実態が食い違ったときに自分で実測して【相談】できることが要るタスク。1 ファイルでも挙動への影響が大きければこちら |
| `claude-sonnet-5-5` | 手順・完了条件・検証方法が明確で、解釈の余地が小さいタスク(effort medium 相当)。複数ファイルでも機械的な置換ならこちら |

目的や完了条件が曖昧な場合はどちらも起動しない(上の MUST NOT のとおり、workspace の準備完了だけ報告して終わる)。

**Constraints:**
- **MUST**: 既定の見直しは手順 7 の自己更新プロトコル(issue-first)で行う。単発の失敗で既定を戻さず、同種タスクの所要時間・差し戻し回数・費用を Sonnet 作業者と比較したうえで、Issue で既定を再評価する。現行の既定は 2026-09-27 の実測(N=1: Explore 3 モデル比較 + Opus 作業者 1 件。Sonnet 作業者との同条件比較は未実施)に基づく暫定運用で、数値の詳細は #600 と vault の比較ノートを参照
- **SHOULD**: 定型タスクまで Opus にしない(単価が高い)。解釈の余地が小さいなら `claude-sonnet-5-5` を選ぶ

#### effort の選択基準

司令塔がタスクの難易度を見て判断する:

| effort | 使いどころ |
|--------|-----------|
| medium | 定型・機械的な変更(バージョン bump、typo 修正、設定1行の変更) |
| high | 通常の実装タスク(迷ったらこれ) |
| xhigh | 難しい実装・複数ファイルにまたがる変更・設計判断を含むタスク |

**Constraints:**
- **MUST NOT**: `low` は /wt では使わない(under-thinking のリスクがあるため)
- **SHOULD**: `medium` 以下では Sonnet 作業者が指示を literal に解釈する(Sonnet 5 で観測、5.5 では未検証)ため、作業指示プロンプトの完了条件を具体的に書く

#### worker の自動の要約の窓と context の閾値

worker は自動の要約の窓 400k(`--autocompact 400k`)で動き、司令塔は worker の context が 300,000 トークン以上になったら追加の作業ラウンドを送らない(手順5(1))。300,000 トークンは次の 3 つの実測から決めた(#865、2026-12-03。当時は割合の 30% として決め、#875 でトークン数に直した)。

- `--autocompact 400k` で起動した Claude Code は、debug ログに `effectiveWindow=380000` を出す。自動の要約は約 367k トークンで走る
- Claude Code 2.1.334 が入った後の worker の sidecar は、要約の直前で頭打ちになっていた(当時の分母 1M の `pct` で 35〜37%)。要約が約 367k で走ることと合う
- 閾値の目的は、差し戻しの 1 ラウンドが自動の要約にかからないことである。300,000 トークンなら、要約まで約 67k の余白が残る

歯止めは、割合でなくトークン数で持つ(#875)。#865 で 30% と決めたときは、`herdr-ctx` の `pct` の分母が statusline の入力の `context_window.context_window_size`(モデルの窓の全体。worker のモデルでは 1M)で、sidecar の `used_percentage` は `total_input_tokens / context_window_size` と一致していた。この前提は、Claude Code 2.1.336 で成り立たなくなった。`--autocompact 400k` で起動した worker では、`context_window_size` は 1,000,000 のままなのに、`used_percentage` の分母が約 400k になった(#875 の表: `pct` 32 で 128,338 トークン、`pct` 51 で 205,817 トークン)。このため、30% の歯止めは約 120k トークンで発火し、worker は想定より早く区切った。歯止めの根拠(要約の位置と差し戻しの余白)はもともとトークン数で決まっていて、割合はその写しにすぎない。割合で持つと、Claude Code が分母の定義を変えるたびに、知らせなしで歯止めの位置がずれる。そこで、`herdr-ctx` は sidecar の `total_input_tokens`(今の context の量)を直接 300,000 と比べ、手順書も 300,000 トークンで書く。worker は自分のトークン数を、hook が足す行か `herdr-ctx self </dev/null` の 1 行目(`context 75% (300k tokens, pane …)` の形)で読む。司令塔は worker のトークン数を、`herdr-ctx list` の `ctx_tokens` で読む。

worker の歯止めの既定値は 300,000 トークンである。作業指示プロンプトのテンプレートの `## 制約` の context の行は、この値を写す。司令塔は、作業の段に合わせて値を下げてよいが、下げるときは指示書に理由を 1 行書く。300,000 は決定者が決めた上限なので、司令塔はこれより上げない。歯止めの値を指示書ごとにその場で決めると、値がばらつき、途中で送る引き上げの連絡が worker に間に合わないことがある(#875)。

司令塔は、worker の歯止めを決めるときに、起動直後の固定費を先に引いて、作業に使える量を見積もる。2026-12-04 の実測では、worker は作業を始める前に、道具・skill・MCP サーバ・agent の一覧の添付で、300,000 トークンの歯止めの約 2 割を使った(#878)。作業に使えるのは、歯止めの約 8 割である。歯止めを 200,000 に下げると、固定費がその約 3 割を占める。

司令塔は、次の 4 案を採らなかった。

- 350,000 トークン(#865 が例に挙げた 35%)を採らなかった。要約まで約 17k しか余らず、差し戻しの 1 ラウンドでほぼ確実に要約に入るためである
- 前の 50%(500,000 トークン)のまま据え置く案を採らなかった。worker は 500,000 に届く前に要約に入るので、閾値のガードが働かないためである
- 割合のまま、値を 75% に上げる案(#875 の案 B)を採らなかった。Claude Code が分母をまた変えると、今回と同じ形で、知らせなしで位置がずれるためである
- `herdr-ctx` が `total_input_tokens ÷ used_percentage` で分母を逆算し、割合を 1M 基準に直して出す案(#875 の案 C)を採らなかった。逆算の誤差と、`pct` が小さいときの不安定さが残るためである

司令塔は、次のどれかが起きたら 300,000 トークンを見直す。Claude Code が窓の既定や `--autocompact` の効き方を変えたとき。自動の要約が走る位置(約 367k)が変わったとき。sidecar の `total_input_tokens` の定義(statusline の入力の `context_window.current_usage` の 3 つの入力トークンの合計)が変わったとき。worker のモデルの窓が 400k より小さくなったとき(窓が 400k より小さいモデルでは、`--autocompact 400k` はモデルの窓に丸められるはずである。`--autocompact 2M` が 1M の窓に丸められることは、2026-12-03 に debug ログの `effectiveWindow=980000` で確かめた)。起動直後の固定費が変わったとき(#878 で worker の起動を絞れたときと、Claude Code が添付の形を変えたとき)。

司令塔の歯止めも、トークン数で持ち、値は 600,000 トークンにする(#890、2026-12-05 に決定者が決めた)。60% と同じ位置なので、司令塔が交代する位置は変わらない。単位をトークン数にするのは、割合で持つと、Claude Code が `used_percentage` の分母の定義を変えたときに、知らせなしで位置がずれるからである。これは worker で起きたこと(#875)と同じ根で、司令塔の窓は設定で 1M なので今はずれていないだけである。`herdr-ctx` の判定と助言を、役割によらず 1 つの単位にそろえる目的もある。600,000 は、自動の要約(約 967k トークンで走る)まで、交代に要る量の約 3 倍の余白を残す値である。交代に要る量は、司令塔の過去のセッションで、60% の助言が出てからセッションが終わるまでに使ったトークン数の、最大の値を使った。600,000 は、性能の根拠を持たない。60% を決めた記録(#784・#808)に、性能の理由は書かれていない。#890 で調べた研究は、入力の長さ(トークン数)が増えると性能が落ちることを示していて、窓に対する割合では測っていない(出典は #890)。今の司令塔のモデルで測った資料は見つかっていない。

司令塔の歯止めについて、決定者は次の 3 案を採らなかった。

- 60% のまま、割合で持つ案を採らなかった。割合に根拠が無く、分母の定義が変わるとずれるためである
- トークン数で持ち、値を上げる案(約 750k まで)を採らなかった。余白の計算では、ここまで上げても交代は自動の要約に巻き込まれない。ただし、歯止めで交代しているセッションは全体の約半分で、上げるとその分のターンが 600,000 を超える context で動く。1 ターンの費用は context の大きさに比例し、研究の向きも長い入力を後押ししないためである
- トークン数で持ち、値を下げる案を採らなかった。研究の向きには合うが、どこまで下げるかの根拠が無い。司令塔の交代は `/wtclose` が要って重いので、根拠なしに回数を増やさないためである

司令塔は、次のどれかが起きたら 600,000 トークンを見直す。

- 値を上げる側: 司令塔の交代が多すぎて、運用が滞るとき
- 値を下げる側: 司令塔が古い決定を取り違えた、または指示を落とした事例を、そのときのトークン数と一緒に拾えたとき
- 余白を測り直す側: 自動の要約が走る位置が変わったとき。長い配備待ちの途中で歯止めを跨ぎ、交代までに使う量が今の見積もりを超えたとき

`herdr-ctx watch` は、引数なしの起動では、`self` と同じ上限の定数から役割ごとの通知の閾値を作る。worker は 300,000 トークン、司令塔は 600,000 トークンと 800,000 トークンで 1 回ずつ通知を受ける(#867・#875)。`watch` の通知は herdr の画面に出る通知で、pane への入力ではないので、司令塔の会話には届かない。司令塔が worker のトークン数を確かめる手段は、今までどおり手順5(1) の `herdr-ctx list` である。

起動のフラグ `--autocompact 400k` を失った worker の窓は、設定の既定の 1M になる。2026-12-03 に、`--autocompact 400k` で作ったセッションをフラグなしの `claude -p --resume <id>` で再開すると、debug ログの `effectiveWindow` が 380000 から 980000 に変わることを確かめた(#868)。再開したセッションは、元のセッションの窓を引き継がない。herdr が pane を `claude --resume <id>` で復元した worker は、この状態になる(`docs/reference/nix-modules.md` の「Claude Code の pane の復元」)。窓 1M の worker では、300,000 トークンの根拠(要約が約 367k で走る)が当てはまらない。`herdr-ctx` は、worker の context が 400k トークンを超えたら、窓が 400k でないと判断して、`self` の助言と `watch` の通知で 1 行知らせる(`tools/herdr-ctx/README.md` の「### self」)。境界は sidecar のトークン数と直接比べる。worker はこの助言を受けたら、司令塔へ知らせる。

**Constraints:**
- **MUST**: 閾値を変えるときは、この節・手順5(1)・手順8・手順9・作業指示プロンプトのテンプレートの `## 制約`・`tools/herdr-ctx/src/report.rs` の `WORKER_LIMIT_TOKENS`・`COMMANDER_LIMIT_TOKENS`・`COMMANDER_OVERDUE_TOKENS` と助言文・`tools/herdr-ctx/README.md`(「### self」と「### watch」の表)を同じ PR でそろえる。`herdr-ctx watch` の既定の通知の閾値は、この 3 つの定数から作るので、定数を直せば `watch` も同じ値に変わる。手順書と hook の助言と `watch` の通知が違う数字を言うと、worker と司令塔がどちらに従うかで迷う(#808・#867)
- **MUST**: worker の自動の要約の窓(手順4の `--autocompact 400k`)を変えるときは、`tools/herdr-ctx/src/report.rs` の窓のずれの境界 `WORKER_WINDOW_TOKENS` と README の「### self」を同じ PR でそろえる。境界が窓より小さいと、正しく起動した worker にも窓のずれを知らせる(#868)

#### 同一ファイルの並列編集(区画分け)

同じファイルに独立した追記が複数たまり(例: この SKILL.md への SOP 追記が十数件)、1 worker に全部を任せると context が逼迫する場合、司令塔はファイルを区画に分けて複数 worker に並列で編集させてよい。区画分けをしないと、司令塔は「1 worker で直列に消化して context の逼迫を受け入れる」か「コンフリクトを前提に後着 PR を rebase に差し戻す」かの二択になる。実例は Troubleshooting「同一ファイルを 2 worker で区画分けして並列編集した(merge-tree で事前確認)」を参照。

区画の割り当ての例(2026-10-05、この SKILL.md を 4 worker で並列編集したときの割り当て):

| worker | 区画 1(手順の本文) | 区画 2(Troubleshooting) |
|---|---|---|
| #630 | 手順 5(1) の Constraints | 既存節「agent prompt がユーザー由来の pending テキストを置換で消しうる」の節内 |
| #631 | 「effort の選択基準」の直後に新小節 | ファイル末尾に新節(末尾追記はこの worker だけ) |
| #664 | 「pane の用意とエージェント起動」 | 「pane split 直後の agent start が agent_pane_busy で拒否される」の直後に新節 |
| #666 | 「GPG パスフレーズキャッシュの事前チェック」 | 既存節「keygrip 特定の awk が [E] サブキーを拾ってキャッシュを誤判定する」の節内 |

**Constraints:**
- **MUST**: 司令塔は各 worker の作業指示で、追記の挿入位置を既存見出しの名前で明示する(「`### X` の直後に新節」「`#### Y` の節内」)。行番号は並行作業でずれるので、行番号を書く場合も見出し名と併記した補助情報に留める
- **MUST**: 司令塔はファイル末尾への追記を 1 worker だけに割り当てる。2 worker がそれぞれ末尾に追記すると、両方の hunk が同じ末尾の文脈行を持つため必ずコンフリクトする
- **MUST**: 司令塔は各 worker の作業指示に、他の worker の区画を「編集禁止区画」として列挙する。完了条件には「`git diff main -- <file>` で、自分の区画以外に差分が無いことを確認し、確認結果を最終報告に書く」を入れる
- **MUST**: 司令塔は挿入位置同士を、最低でも既存の 1 節分(数行以上)離す。git の 3-way merge は、各 hunk の文脈行(前後 3 行)が重ならなければ自動で通る
- **MUST**: 両 PR が出た時点で、司令塔は `git fetch origin` のあと `git merge-tree --write-tree --merge-base <base> origin/<A> origin/<B>` で clean merge を事前に確認する。`<base>` は両ブランチが分岐した main のコミットで、`git merge-base origin/<A> origin/<B>` で引ける。exit code 0 なら clean で、1 ならコンフリクトがあり、出力に該当ファイルが列挙される
- **SHOULD**: dotfiles は squash マージなので、司令塔は先着 PR をマージしたあと、後着 PR を `gh pr update-branch <PR番号>` で main を取り込む形で玉突きする(手順 6 のマージ世話)。先着 PR 以外の変更が main に入っていなければ、merge-tree で確認した clean merge がそのまま再現する
- **SHOULD**: 自分の区画をまたぐ追記(どの worker の区画にも属さない箇所への注意書き等)が必要になったら、worker はその場で書かずに最終報告に書き、司令塔はそれを別 Issue に切り出して次の PR に回す(#629 の実例)

#### 指示書と申し送りを file:line で書く

司令塔は worker への指示書に、前任の worker は後任への申し送り(HANDOFF.md)に、次の 3 つを file:line か関数の名前で書く。

1. 読む場所: 読み手が読むファイルと、その行か関数の範囲
2. 直す場所: 読み手が直すファイルと、その行か関数の範囲
3. 前提と期待の根拠: 指示書の「## 背景」「## 完了条件」と、HANDOFF.md の (d) に書く前提と期待の根拠。仕様に拠るものは reference の行、振る舞いに拠るものは判定の関数の行、口や画面があることに拠るものは道の定義の行を引く

書き手は、根拠を main の現物で確かめていない前提と期待を「未確認の前提」「未確認の期待」と書く。読み手は、根拠の無い前提と期待と、「未確認」と書かれた前提と期待を、使う前に main の現物と照らす。

この決まりを置く理由は、3 件の実測である。

- 読む量の上限の数字だけでは、読みの総量は減らなかった。1 回の読みを 150 行までにした回で、worker は 150 行ずつに分けてファイルを全部読んだ(#880)。
- 前任の覚えが直す所を file:line で名指していた回は、後任が探す作業をほぼせずに PR を出した。前任が読んだものを覚えに書かなかった回は、後任が前任と同じ計画書と docs を読み直した(読み直しは概算 5 万〜6 万トークン。#879)。
- 根拠の無い前提と期待は、読み手が、現物で確かめたものか書き手の推測かを見分けられない。前任が書き足した期待が仕様の行と逆向きだった回と、司令塔の指示書が main に無い読み取りの口を前提にしていた回があった(#889)。

司令塔は、読む段と実装する段の分け方も指示書で決める。手本を広く読む段(設計の覚えを書く段)は、それだけで 20 万トークン前後を使う(2026-12-04 の実測、worker 2 体)。司令塔は、設計の覚えを書く worker と実装する worker を最初から分けるか、読むファイルと行の範囲を指示書で名指す。司令塔は、前任の指示書を後任の指示書から参照させず、要る行を後任の指示書に写す(前任 2 体の指示書を参照する形の指示書を受けた検証役は、指示書を 3 枚読んだ。#879)。

この決まりに沿って書く場所は、テンプレートの `## 制約` の読む場所の行と前提と期待を照らす行(worker 向け)、テンプレートの後の `**Constraints:**`(司令塔向け)、手順8の「HANDOFF.md の様式」の (d) と (f)、「後任ブリーフ(新 worker へ)」である。

見直すきっかけと、確かめていないこと:
- 読む場所を名指す形で読みの総量が減るかは、まだ数えていない。名指した範囲だけを読んだ worker の読みの総量を、名指さなかった回と比べる(#880)
- 司令塔が file:line を書く手間と context がどれだけ増えるかは、測っていない。重すぎると分かったら、根拠を求めるのを合否に使う期待だけに絞る(#880・#889)
- 前任が歯止めの近くで HANDOFF.md の (f) を書き切れない場合は、(f) を「後任が要る file:line の一覧だけ」に縮める。設計の覚えを書く worker と実装する worker を分けたときに全体の利用枠が減るかは、確かめていない(#879)
- この決まりは根拠を書くことを求めるが、根拠が足りているかまでは保証しない。検証役が判定の関数だけを読んで、その場面が作られる別の決まりを読み落とした事例があった(#889)

#### 作業指示プロンプトのテンプレート

````
あなたは worktree <worktree-path>（ブランチ <branch-name>）で作業する実装担当エージェントです。

## タスク
<ユーザー入力を司令塔が具体化したタスク説明>

## 背景
<司令塔が把握している文脈・関連ファイルのパス・調査済みの事実。事実には根拠の file:line を添え、確かめていないものは「未確認の前提」と書く>

## 完了条件
- <具体的な完了条件を箇条書き>
- bash(`*.sh` や、タスク定義の中のシェル)を変えた PR では、ShellCheck をローカルで実行し、info 級を含めて指摘ゼロを確認する。dotfiles では `mise run lint:shellcheck` を使う(ほかのリポジトリでは、司令塔が指示書を書くときにこの行を対象リポジトリに合った検証コマンドへ書き換える)
- push の前に、ワークスペース全体のテストを、最初の失敗で止まらない形で流す(cargo なら `cargo test --workspace --no-fail-fast`。ほかのリポジトリでは、司令塔が指示書を書くときに対象リポジトリの検査に書き換える)。落ちた回のテストの本数を PR の本文に写さない
- 変更をコミットし、gh pr create で main 向け PR を作成する（タイトル・本文は日本語）。作った PR の番号と URL は、`gh pr create` の出力でなく、`gh pr view --json number,url` で読む(出力の末尾が `gh event listen` の案内になり、URL が出ないことがある)
- 関連 Issue があれば PR 本文に Closes #<番号> を入れる

## 制約
- 作業はこの worktree 内で完結させる（リポジトリ本体には触らない）
- コミットメッセージ・PR・ドキュメントは日本語。会話の地の文・相談・報告も日本語で書く(コードのコメントを英語と日本語で併記する作業でも、地の文は日本語のままにする。司令塔は日本語で読む)
- 判断に迷う大きな設計変更はせず、迷った点は最終報告に書く(ただし実装の方向を左右する判断は最終報告まで抱え込まず、下記「## 相談」の手順でその場でエスカレーションする。最終報告に書くのは、エスカレーションするほどではない小さな迷いの受け皿)
- ドキュメントの大規模なフォーマット変換・構造変換を行う場合、変換前にコードブロック等の不変であるべき部分を機械的に diff できるチェック(例: awk でコードブロックを抽出して新旧比較)を仕込み、変換後に意図しない変更がないことを確認する
- プロセスを止めるときは、自分が起動したプロセスだけを止める。PID は起動したときに `$!` で控える。`pkill -f <パターン>` や、`pgrep` で名前から見つけた PID の kill はしない(同じ機械のほかの worker のビルドやテストを巻き込むため)。長い実行は `timeout` で区切る
- ライブセッションでの検証時、起動・生成が確認できない場合は検証を中止して報告する(推測で続行しない)
- ライブセッションでの検証時、ユーザーの既存ウィンドウ・既存プロセスは操作しない(読み取りのみ可)
- Neovim 設定(`.config/nvim/*.toml` 等)を変更するタスクでは、headless 起動の成否を検証シグナルにせず、静的検証と XDG_* 5点セットでの隔離検証を標準とする(`/wt` の SKILL.md の Troubleshooting「worktree での headless nvim 起動の成否は検証シグナルにならない」「worktree での headless nvim 隔離検証は XDG_* 5点セット必須」参照)
- 作業指示・コミットメッセージ・PR に、`ultra` と `code` を連結したキーワードを書かない(dynamic workflow のオプトインとして誤発火するため。SKILL.md 自体にも連結形を書かない。`/wt` の SKILL.md の Troubleshooting「dynamic workflow のオプトインキーワードが作業指示経由で誤発火する」参照)
- 書いてはいけない語が自分の変更に混ざっていないかを確かめるときは、足した行だけを見る: `git fetch origin && git diff origin/main...HEAD | grep '^+' | grep -vE '^\+\+\+ (b/|/dev/null)' | grep -ciE '<語の正規表現>'`。2 つ目の grep が落とすのは、ファイルの見出しの行(`+++ b/<パス>` と `+++ /dev/null`)だけで、中身が `++` で始まる足した行は残る。`git diff` の出力をそのまま grep すると、見出しの行(`@@` の後ろ)と前後の既存の行にも当たる
- GPG 署名で詰まった場合、`gpgconf --kill gpg-agent` 等で gpg-agent を殺さない(キャッシュ破壊で他作業者を巻き込む)。署名の失敗は「## 相談」の手順で司令塔へエスカレーションする
- 自分のブランチの変更だけを確かめる(コミットに余計なパスや値が混ざっていないかの確認など)ときは、`git fetch origin && git diff origin/main...HEAD`(3 点。分かれた地点からの変更だけを出す)を使う。2 点の `git diff origin/main..HEAD` は 2 つの先端の差を出すので、作業中に main が進んでいると、main 側で足された変更が、ブランチで消されたかのように逆向きに出る
- context が 300,000 トークン以上になったら、新しい作業に着手せず、その時点の状態を「## 相談」の手順で司令塔に知らせる。トークン数は、プロンプトのたびに hook が足す行か、`herdr-ctx self </dev/null` の 1 行目の `(<n>k tokens, …)` で読む。1 行目に `<n>k tokens` が無いときは、`herdr-ctx list | jq -c 'select(.name == "<agent-name>") | .ctx_tokens'` で読み、それも null なら、トークン数を読めないことを「## 相談」の手順で司令塔に知らせる。割合(`context n%`)では判断しない(300,000 トークンの根拠と、割合で読まない理由は `/wt` の SKILL.md の「worker の自動の要約の窓と context の閾値」参照)
- 自動の要約(compaction)が走った後は、作業を続ける前に、この指示書を自分で読み直す(起動プロンプトに書かれたパスのファイル)。要約は指示書の制約や完了条件を落としうるためである
- 読む場所は、指示書が file:line か関数の名前で名指した範囲だけにする。名指されていないファイルを読むときは、関数の範囲だけを読む。行数で区切ってファイルを全部読まない(理由は `/wt` の SKILL.md の「指示書と申し送りを file:line で書く」参照)
- `cat` でファイルを丸ごと読まない。`gh pr view` は `--json body` などで欄を絞る。出力が 30KB を超えて persisted になったら、そのファイルを Read で全文読まず、範囲を狭めて読み直す
- 1 行が長い docs は、行数でなく字数で区切って読む。探すときは `cut -c1-300` で各行の先頭 300 字だけを見る。要る行が見つかったら、その行の続きを `sed -n '<行>p' <ファイル> | cut -c301-600` のように範囲をずらして読む。先頭だけを見て、行の全体を読んだことにしない
- 裏の処理(CI・テスト・ビルド)を待つ間は、返答を 1〜2 文で終えてターンを閉じる。空の行やタグで返答を埋めない
- 指示書と前任の申し送りに書かれた前提と期待のうち、根拠の file:line が無いものと、「未確認」と書かれたものは、使う前に main の現物と照らす。食い違ったら、その前提と期待を使わずに「## 相談」の手順で司令塔に知らせる。自分が後任や司令塔に渡す期待にも根拠の file:line を書き、照らしていない期待は「未確認の期待」と書く(理由は `/wt` の SKILL.md の「指示書と申し送りを file:line で書く」参照)
- 裏(run_in_background)で流したコマンドの成否は、完了の通知の exit code で決めない。通知の exit code はコマンドの全体の最後のコマンドのもので、後ろに `echo` を置いたり、パイプで `tail` などに渡したりすると、テストや CI の成否を表さない。裏で流すコマンドは、出力をログに書き、末尾で終了コードもログに書く(例: `<コマンド> > <ログ> 2>&1; echo "EXIT $?" >> <ログ>`)。成否は、ログの終了コードと結果の行(cargo なら `test result:` の行、CI なら次の行の `ci_wait.sh` の最後の 1 行 `result=…`)を読んで決める
- CI 待ちは `bash ~/.claude/skills/wt/ci_wait.sh <PR番号>` を run_in_background で呼ぶ(パイプで `tail` などに渡さない)。成否は、stdout の最後の 1 行 `result=<pass|fail|no_checks|timeout|api_error> passed=<n> failed=<n> pending=<n> head=<sha>` と終了コード(0 が pass、1 が fail、2 がスクリプトが動けない(結果の行なし)、3 が no_checks、4 が timeout、5 が api_error)で読む。`head=` が自分の push したコミットの先頭 7 桁と合うことも確かめる。push の直後に check がまだ登録されていない間と、check が pending の間は、スクリプトが待ち続けるので、「no checks reported」を見て自分で再実行する手順は要らない。`sleep N && gh pr checks` は使わない(ハーネスに blocked されうる。待ちはスクリプトが受け持つ)。pass 以外は通ったと扱わない。fail なら、結果の行の前の `failed:` の行で落ちた check の名前を読んで直す。no_checks・timeout・api_error は成否が決まっていない結果なので、結果の行をそのまま報告に書く(契約の全文は `ci_wait.sh` の先頭のコメント参照)

## 相談
実装の方向を左右する判断で確信が持てないときは、最終報告まで抱え込まず、その場で司令塔へ相談を push する。判断に迷う点のうち、実装の方向を左右しない小さなものは上記「## 制約」の通り最終報告に書けばよい。

エスカレーションすべき判断の例:
- 複数の妥当な実装方式があり、どれを選ぶかで挙動やインターフェースが変わる
- Issue や指示の内容と、現状のコードベースの実態が食い違っている
- 破壊的変更(既存の挙動・データ・API 等を壊しうる変更)を伴う判断

**丸投げ禁止**: 相談には必ず「選択肢(A/B...) + 自分の推奨」をセットで送る。判断材料を示さず「どうしましょう」とだけ聞かない。

```bash
herdr agent prompt "commander-<repo名>" "【相談】<branch>: <選択肢A/B + 自分の推奨>" || true
```

相談を送ったら、司令塔からの回答(pane に届く追加指示)を待つ。回答が届くまで、相談した論点については実装を進めない。push 送信後、司令塔からの回答が長時間届かない場合、push 自体が司令塔 pane の入力欄に滞留して届いていない可能性がある(詳細: Troubleshooting「send-keys Enter が chat 入力を submit できないことがある」参照)。

- `commander-<repo名>` が見つからない等、push が失敗した場合はエラーで止まらない。返答を待ち続けると作業が止まってしまうため、その場で自分の推奨案を採用して実装を進め、判断の経緯を最終報告に書く(push はあくまで即時性のための冗長化で、必須経路ではない)
- push が成功しても、司令塔からの応答が得られないまま作業が止まる場合がある(例: 司令塔セッションが別件の権限プロンプト等で長時間ブロックされている)。この場合は無期限に待ち続けず、以下の手順でフォールバックする(`<commander-pane-id>` は `herdr agent get "commander-<repo名>"` の応答 JSON の `pane_id` で引く):
  1. `herdr pane read <commander-pane-id> --source recent --lines 20` 等で司令塔側の直近状態を複数回確認する(間隔・回数は状況に応じて判断してよいが、単発の確認だけで無応答と決めつけない)
  2. 複数回確認しても状態に変化がなければ、相談時に提示した自分の推奨案を採用して実装を進める
  3. 判断の経緯(相談を送った時刻・確認した回数・採用した推奨案とその理由)を最終報告および成果物(PR本文等)に明記する
  4. 事後に司令塔からの応答が届いた場合は、既に進めた実装との整合を確認し、応答内容と食い違う変更があれば追従する

## 報告
報告の正はこの会話へのテキスト出力(司令塔が `herdr agent read` で回収する)。**`SendMessage` は使わない** — 作業者は自セッションの main のため司令塔という宛先が存在せず、`You are the main conversation` エラーになる。

完了したら、変更ファイル・PR の URL・確認した動作を簡潔にまとめてこの会話に書く。指示外の気づき（環境の摩擦・想定外の挙動・自分で編み出した回避策）があれば、解決済みであっても必ず報告する（該当なしなら「なし」と明記する）。

会話内報告に加えて、完了時に司令塔へ1行の push 報告を送る(フォーマット: `【報告】<branch>: <一行サマリ>（<PR URL>）`。詳細は上記の会話内報告に書き、push は要約1行のみでよい):

```bash
herdr agent prompt "commander-<repo名>" "【報告】<branch>: <一行サマリ>（<PR URL>）" || true
```

- `commander-<repo名>` が見つからない等、push が失敗した場合はエラーで止まらず、会話内報告のみに縮退して続行する(push はあくまで即時性のための冗長化で、必須経路ではない)
````

**Constraints:**
- **SHOULD**: 背景と完了条件を具体的に書く(書くほど作業品質が安定する)
- **MUST**: テンプレートの `## 制約` の context の閾値(300,000 トークン)と、自動の要約の後の指示書の読み直しの 2 行を削らない。閾値は、worker の窓 400k から決めた既定値である(上記「worker の自動の要約の窓と context の閾値」参照)。司令塔が作業の段に合わせて値を下げるときは、その行に理由を 1 行足す
- **MUST**: 司令塔は、上記「指示書と申し送りを file:line で書く」の決まりに沿って指示書を書く(対象は、読む場所・直す場所・前提と期待の根拠の 3 つ)。読む量の上限の数字だけを書いて済ませない
- **MUST**: テンプレート中の `commander-<repo名>`(【相談】【報告】の push 2箇所と、「## 相談」の無応答フォールバックの `herdr agent get` の計3箇所)はプレースホルダ。司令塔が手順3で実際に名乗った名前(サフィックス付きの場合はそれを含む)に置き換えてから作業者に渡す

### 5. 対話プロトコル(委任後の監視と対話)

エージェント起動後、司令塔(このセッション)と作業者エージェントの間のやり取りは、以下の4本柱からなる対話プロトコルとして運用する(設計の背景は #332、上り=内容の push 設計は #341 参照)。(4) 供養 は `/wtclean` 側で扱う。

#### (1) 下り=指示

委任時の指示は手順4のファイル渡し方式(作業記憶へのファイル書き込み+1行の起動プロンプト)で渡す。委任後に追加の指示を送りたい場合は、`herdr agent prompt <agent-name> "<追加指示のテキスト>"` の1コマンドで送る。agent 名を直接ターゲットにできるため pane-id の引き直しが不要になる。作業者からの【相談】(手順4テンプレート「## 相談」参照)への回答もこの手順で送る(詳細な判別・応答フローは下記(2)「相談 idle の判別」参照):

```bash
herdr agent prompt <agent-name> "<追加指示のテキスト>"
```

**Constraints:**
- **MUST**: `<agent-name>` は手順4でエージェントに付けたユニーク名をそのまま使う。pane-id の引き直しは不要
- **MUST**: 実行前に対象の agent 名を必ず確認する(宛先を誤ると、無関係なエージェントに指示が届いてしまう。`agent prompt` はテキストを引数としてそのまま送るだけで、確認や取り消しは挟まらない)
- **MUST**: 送信前に `herdr agent read` で対象 pane の状態を確認する。AskUserQuestion 等のメニューが表示中は `agent prompt` を使わない(chat 入力欄への送信になるため、ハイライトされている選択肢を誤確定させる罠がある。`send-text` + Enter でこの誤確定による実害が実際に出ており(詳細: Troubleshooting「AskUserQuestion メニュー表示中の誤確定事故」参照)、`agent prompt` も同じくメニュー表示中の pane に送信する以上、予防的に避ける)。メニューの選択肢確定自体は従来どおり `herdr pane send-keys <pane-id> Enter` で行う(pane-id は `herdr agent get <agent-name>` で都度引く。詳細: Troubleshooting「pane-id は非永続」参照)。ダイアログを `send-keys` で操作した直後は、数秒置いて再 read する。閉じた直後は表示が遅れてダイアログが残って見えることがあるため、ダイアログが消えたことを確かめてから次のキーや `agent prompt` を送る(詳細: Troubleshooting「新規 worker に出る「Teach auto mode about your environment?」ダイアログで blocked になる」参照)
- **MUST**: 送信前の `herdr agent read` では、メニュー表示の有無に加えて**入力欄の pending テキストの有無**も確認する。`agent prompt` は入力欄の pending テキストを新テキストで置換するため、ユーザー由来と思われるテキスト(【相談】【報告】プレフィックスが付いていない未送信テキスト)が残っている場合は置換で消さず、ユーザーに確認するか、送達(手動 Enter)を待ってから送る(詳細: Troubleshooting「agent prompt がユーザー由来の pending テキストを置換で消しうる」参照)。ただし Claude Code は直前の assistant 出力から次のプロンプト候補(placeholder)を生成して入力欄に薄字で表示し、`herdr agent read` や `herdr pane read` のテキスト出力では placeholder とユーザーが手で打った未送信テキスト(実入力)を区別できない。pending テキストを見つけたら、次の Constraint の基準で placeholder か実入力かを判別してから扱いを決める
- **MUST**: pending テキストが placeholder か実入力かは次の基準で判別する。placeholder の特徴は、(a) worker のターン終了直後に出現し、内容が worker の最終出力の続きとして自然である(例: 最終報告で PR を作った直後の「CI 終わったら報告して」「PRのマージをお願い」)、(b) 【相談】【報告】プレフィックスが無い、(c) 時間を置いて `herdr pane read <pane-id> --source visible` を取り直すと内容が変わるか消える、の 3 点である。実入力の特徴は、ターンをまたいでも同じ文言が残ること、ユーザーが在席していることの 2 点である。placeholder と判別できたテキストは置換してよく、そのまま `agent prompt` を送る。ユーザーへの確認は判別に迷う場合に限る。ユーザーが不在で判別できない場合は placeholder とみなして送ってよいが、送る前に置換で消える文言を司令塔のログ(会話内の出力)にそのまま書き残し、実入力だった場合にユーザーが復元できるようにする
- **SHOULD**: placeholder と実入力の判別は、まず `herdr pane read <pane-id> --source visible --format ansi | grep -a '❯' | tail -1 | cat -v` で ANSI 属性を見て機械的に行う(pane-id は `herdr agent get <agent-name>` で引く)。Claude Code は placeholder を dim(SGR 2)で描画し、herdr の ANSI 出力はそれを `\e[2m` のまま返すため、`❯` の後ろに続く SGR 0 のリセット(`^[[0m`)を読み飛ばし、その次が `^[[2m` で始まる薄字だけなら placeholder であり(実測では `❯ ^[[0m^[[2m<文言>` の形)、SGR の付かない文字が続けば実入力である(Claude Code 2.1.289 + herdr 0.9.1 で実測。詳細: Troubleshooting「agent prompt がユーザー由来の pending テキストを置換で消しうる」参照)。ターン終了後のプロンプト候補のほか、起動直後の例文(`Try "..."`)や、キューに入ったメッセージの案内(`Press up to edit queued messages`)も同じ dim の placeholder である。ANSI 属性で判別できた場合は、上記 (c) の時間を置いた取り直しを省いてよい。Claude Code や herdr の版上げで描画が変わり、ANSI 出力に `\e[2m` が見当たらなくなった場合は、上記 (a)〜(c) の基準に戻る
- **MUST**: `agent prompt` 送信後は `herdr agent get <agent-name>` で `working` へ遷移したことを確認する。コマンドは `agent_prompted` を正常に返すが、それだけでは submit の成否を判定できない(詳細: Troubleshooting「send-keys Enter が chat 入力を submit できないことがある」参照)。遷移せずテキストが入力欄に残っている場合は、`herdr agent read` で pane の状態(メニュー非表示であること。上記 Constraint 参照)を確認したうえで `herdr pane send-keys <pane-id> Enter` で submit する(pane-id は `herdr agent get <agent-name>` で引く)
- **MUST**: レビュー差し戻し等、委任後に追加の作業ラウンドを送る前に、司令塔は `herdr-ctx list` の出力から対象の worker の行を `name` で選び、context のトークン数の `ctx_tokens` が 300000 未満であることを確かめる。境界の 300000 は、`herdr-ctx self` が worker に引き継ぎの助言を出す条件(300,000 トークン以上)と同じ側に置いている(300,000 トークンの根拠と、`pct` で判定しない理由は手順4「worker の自動の要約の窓と context の閾値」参照)。コマンドは `herdr-ctx list | jq -c 'select(.name == "<agent-name>") | {ctx_tokens, pct, stale, session_match, note}'` で、出力は `{"ctx_tokens":128338,"pct":32,"stale":false,"session_match":true,"note":null}` の形の 1 行になる。行を `name` で選ぶのは、herdr が同じ名前の agent を `agent_name_taken` で拒むので名前で 1 行に決まり、非永続の `pane_id` と違って `herdr agent get` で引き直さずに済むからである(`herdr-ctx list` の鍵と値が欠けるときの出力は `tools/herdr-ctx/README.md` の「### list」参照)。300,000 トークン以上の場合は追加ラウンドを送らず、(a) 司令塔が直接対応する、(b) 新 worker へ引き継ぐ(引き継ぎブリーフ = 元ブリーフ + ここまでの成果物参照(PR URL / コミット)+ 残作業のみ。引き継ぎ指示・HANDOFF.md・後任ブリーフの具体手順は手順8「引き継ぎモード」参照)、のいずれかを選ぶ。ユーザーより先に司令塔が検知すべきシグナルであり、使用率が閾値に達したことを検知したら対応方針とあわせてユーザーに報告する(詳細: Troubleshooting「レビュー差し戻しラウンドによる worker context の逼迫」参照)
- **MUST**: `herdr-ctx list` の値が次のどれかに当たる場合、司令塔はその値を信用せず、従来どおり `herdr agent get <agent-name>` で pane-id を引いて `herdr pane read <pane-id> --source visible` を実行し、末尾行の pane 下部ステータスラインで context 使用率(💭 n%)を読む。💭 は割合しか出さず、分母は Claude Code の版と起動のしかたで変わるので、司令塔は 💭 の値をトークン数に換算しない。💭 が 30% 未満なら、分母が 1M でも約 400k でも 300,000 トークンに届いていないので、追加ラウンドを送ってよい。30% 以上なら、トークン数が分からないので、保守的に (a) 直接対応 または (b) 引き継ぎ 側へ倒す。`herdr-ctx` が入っていない機械(`command -v herdr-ctx` が失敗する機械)と、対象の worker の行が出力に無い場合も、司令塔は同じ手順に戻る。ステータスラインが pane 幅で `…` に切り詰められて 💭 の値が読めない場合、司令塔は使用率を推測で埋めず、保守的に (a) 直接対応 または (b) 引き継ぎ 側へ倒す(詳細: Troubleshooting「ステータスライン切り詰めで 💭 が読めない」参照)
  - `pct` が null である。`note` も null なら、worker は最初の API 呼び出しの前か `/compact` の直後にいる
  - `ctx_tokens` が null である。sidecar がトークン数を書く前の版の statusline のものかもしれない
  - `note` が付いている(`"no sidecar"`、`"unreadable sidecar"`、`"not a claude agent"` のどれか)
  - `session_match` が false である。sidecar が同じ pane の前のセッションのものかもしれない
- **MUST**: `stale` が true であることだけでは、司令塔は値を疑わない。`stale` は sidecar が 10 分より長く更新されていないことを示す印である。statusline はイベントでしか走らないので、レビューの結果を待って止まっている worker はたいてい `stale` になる。pane のステータスラインも同じ statusline の実行で描かれるので、ステータスラインを読み直しても新しい値は得られない。司令塔は `stale` が true の行の `ctx_tokens` をそのまま 300,000 トークンの判定に使う
- **MAY**: `--wait` / `--until <STATUS>`(繰り返し指定可)/ `--timeout <MS>` を併用すると、送信と応答待ちを1コマンドに畳められる(詳細: Troubleshooting「send-keys Enter が chat 入力を submit できないことがある」参照)

#### (2) 上り=イベント

委任直後、作業者の状態が `working` に遷移したことを確認してから、`herdr agent wait` で状態遷移を待ち受ける(詳細: Troubleshooting「wait の即時解決」参照)。`--until` を省略した場合のデフォルトで `idle` / `done` / `blocked` のいずれかにマッチして戻ってくるため、1コマンドで済む:

```bash
# gotcha: 対象が既に指定ステータスだと即座に解決してしまうため、working に遷移済みか確認してから仕掛ける
AGENT_NAME=<agent-name>
herdr agent get "$AGENT_NAME"

herdr agent wait "$AGENT_NAME" > "<司令塔自身のスクラッチパッドディレクトリ>/wait-${AGENT_NAME}.json"
```

発火後、出力 JSON に含まれるステータスを確認して分岐する。`blocked` ならユーザーに承認を仰ぎ、`idle` / `done` なら `herdr agent read "$AGENT_NAME" --source recent --lines 50` で完了報告を確認する(`idle` の場合は完了と断定せず下記「相談 idle の判別」も併せて行う)。

**Constraints:**
- **MUST**: ログファイル名には `<agent-name>` を含める。複数 worktree を並行監視しているときに固定ファイル名だと内容が上書きされてしまうため
- **MUST**: 出力先は司令塔自身のスクラッチパッドディレクトリ(システムプロンプトに明記されるセッション固有の `/tmp/claude-<uid>/<cwd正規化>/<session-id>/scratchpad`)配下とする。`/tmp` 直下の固定パスは読み取り時に権限分類器の確認対象になりうるため使わない。2026-07-19(#446 の運用中)、司令塔が `/tmp/wait-idle-<agent-name>.json` を `cat` する Bash コマンドが権限確認プロンプト(`Yes, allow reading from tmp/ from this project`)で停止し、作業者の【相談】に長時間応答できなくなった(#462。作業者側の影響は #463)
- **MUST**: `<agent-name>` は手順4でエージェントに付けたユニーク名。`herdr agent wait` / `herdr agent read` は pane-id ではなく agent 名を直接ターゲットにできるため、監視中に pane-id を引き直す必要がない
- **MUST NOT**: 定期ポーリング(`herdr pane list` 等を一定間隔で呼び続けるループ)は禁止。コストが高いうえ、このプロトコルが解消したいアンチパターンそのもの
- **MUST**: 特定のステータスだけを待ちたい場合は `--until <STATUS>` を明示する(繰り返し指定可、例: `--until blocked --until idle`)。`done` は herdr 0.7.5 以降 `--until` / デフォルトの両方で受理される(詳細: Troubleshooting「herdr agent wait の done 受理(0.7.5)」参照)
- **MUST**: 似た用途で `herdr wait agent-status <pane-id> --status <...|done|...>` というコマンドもあるが、こちらは pane-id が必須の UI 向けのコマンド。CLI 主導のこのプロトコルでは agent 名を直接使える `herdr agent wait <agent-name>` を使う
- **MAY**: `--timeout`(ミリ秒)は省略可能で、省略すると無期限にブロックする。バックグラウンドで放置する分には問題ないが、安全弁として妥当な値を指定してもよい
- **MUST**: タイムアウトした場合は同じ wait を仕掛け直す(これは定期ポーリングではなく、イベント待ちの再武装)
- **SHOULD**: 作業者が CI 待ちなどで裏の処理を仕掛けてターンを終えた直後(`herdr agent get` が `done` か `idle` で、直近ログに最終報告が無い)に待ち受けを張り直すときは、`herdr agent wait <agent-name> --until working` と既定の `herdr agent wait <agent-name>` を `&&` で連結した 1 本のバックグラウンドコマンドにする。前半が作業者の再開で解決し、後半が最終報告の後の `idle` / `done` / `blocked` で解決する。既定の待ちだけを張り直すと、対象が既に `done` か `idle` なので即座に解決する(Troubleshooting「wait の即時解決」参照)。2026-10-04〜05 の運用(worker 4 体)と 2026-10-19 の PR #721 の運用(PR 作成後とレビュー対応後の CI 待ちの 2 回)で、司令塔はこの形で最終報告の時点に 1 回の通知を受けた。待っているあいだは、PR の差分のレビューに使ってよい:
  ```bash
  herdr agent wait "$AGENT_NAME" --until working > "<司令塔自身のスクラッチパッドディレクトリ>/wait-working-${AGENT_NAME}.json" \
    && herdr agent wait "$AGENT_NAME" > "<司令塔自身のスクラッチパッドディレクトリ>/wait-${AGENT_NAME}.json"
  ```

**相談 idle の判別:**

作業者は【相談】送信後も司令塔からの回答を待つ間 `idle` に遷移する(手順4テンプレート「## 相談」参照)。また、作業者の bash が `sleep` 主体の待ち(実機検証のポーリング等)に入ると、完了前でも一時的に `idle` が発火することがある(フラップ)。そのため `idle` 発火は「完了」「相談待ち」「作業続行中のフラップ」「裏の処理(CI の watch)の待ち」のいずれもありうる。

- **MUST**: `idle` 発火時は完了と断定せず、`herdr agent read "$AGENT_NAME" --source recent --lines 50` で直近ログを確認し、次の4通りで判定する: (1) 末尾付近に `【相談】` がある → 「相談待ちの idle」、(2) 完了報告がある → 「完了の idle」、(3) spinner が稼働中で最終報告がまだ無い → 「作業続行中のフラップ」、(4) spinner が止まっていて pane 下部に「1 shell still running」が出ていて最終報告が無い → 「裏の処理(CI の watch)の待ち」
- **MUST**: (3)「作業続行中のフラップ」と判定したら、作業者が `working` に遷移したことを `herdr agent get` で確認してから `herdr agent wait` を仕掛け直す(これはポーリングではなくイベント待ちの再武装。詳細: Troubleshooting「sleep 主体フェーズで idle が完了前に一時発火する」参照)。この事前確認は (3) だけに効く
- **MUST**: (4)「裏の処理(CI の watch)の待ち」と判定したら、`working` の事前確認はせずに、上記 Constraints の SHOULD の連結 wait(`--until working` と既定の wait を `&&` で連結)を直接張る。先に `working` を待ってから張ると、短い `working` を見逃して作業者が最終報告まで進み、既定の wait が即時解決する
- **MUST**: 「相談待ちの idle」と判定したら、上記(1)「下り=指示」の手順(`herdr agent prompt <agent-name> "<回答>"`)で回答を返す。回答後は作業者が再び `working` に遷移したことを確認したうえで、`herdr agent wait` を仕掛け直す(詳細: Troubleshooting「相談待ち idle と完了 idle の判別」参照)

#### (3) 上り=内容

作業者からの報告内容そのもの(進捗・完了・気づき)を受け取るチャネル。主チャネルはあくまで手順5(2)の `herdr agent wait` で、作業者が `idle`/`blocked` に遷移したのを検知してから `herdr agent read "$AGENT_NAME" --source recent --lines 50` で会話内容を読みに行くプル型。

作業者は完了時、上記のプル型に加えて司令塔へ1行の push 報告も送る(作業指示プロンプトの「## 報告」欄に規定。手順4「作業指示プロンプトのテンプレート」参照)。push はこのプロトコルの主チャネルではなく、agent wait が発火する前に司令塔の手が空いていた場合などに拾える即時性のための副次的な冗長化と位置づける。

作業者はこれとは別に、完了を待たず判断に迷った時点で【相談】push を送ることがある(作業指示プロンプトの「## 相談」欄に規定。手順4「作業指示プロンプトのテンプレート」参照)。【報告】が完了時の事後報告なのに対し、【相談】は判断時点でのエスカレーションで、送信後に作業者が `idle` 化する点が異なる。判別と応答の手順は上記(2)「相談 idle の判別」を参照。

**Constraints:**
- **MUST**: `idle`/`blocked` の検知は push の有無に関わらず `herdr agent wait`(手順5(2))で行う。push は agent wait を代替しない
- **MUST**: 報告フォーマットは `【報告】<branch>: <一行サマリ>（<PR URL>）`。詳細は会話内報告(プル型で回収する側)に書き、push は要約1行のみ
- **MUST NOT**: push の失敗(`commander-<repo名>` が見つからない等)を理由に作業者の完了報告そのものを止めない。push はベストエフォートで、失敗時は会話内報告のみに縮退する

### 6. PR のマージ世話

作業者から PR 作成の完了報告(`idle`)を確認したら、司令塔はマージ可否を判断する(背景: #355)。マージ可能なのは以下の3条件が揃った(AND)ときだけ:
- required checks がすべて通過している
- base ブランチに追随できている(BEHIND でない)
- conversation がすべて解決している(未解決の review thread がない)

```bash
gh pr view <PR番号> --json mergeStateStatus --jq .mergeStateStatus
```

`mergeStateStatus` 別の対応:

| mergeStateStatus | 対応 |
|--------|-----------|
| BEHIND | `gh pr update-branch <PR番号>` で base に追随させる |
| CLEAN | マージしてよい(実行はユーザー承認のもとで)。ただし push 直後の CLEAN は仮 CLEAN の可能性がある(下記 Constraints 参照) |
| DIRTY | コンフリクトあり。作業者に rebase/merge を差し戻すか、ユーザーにエスカレーションする |
| BLOCKED | 単体では判別不能な複合ステータス。下記の GraphQL で切り分ける(詳細: Troubleshooting「BLOCKED は複合ステータス」参照) |
| UNKNOWN | base 更新の直後に GitHub が非同期で再計算している間の値。判定せず数秒おいて取り直す(マージ直後の残りの PR で出る) |

`BLOCKED` 検知時は reviewThreads の未解決数を確認する:

```bash
gh api graphql -f query='
  query($owner: String!, $repo: String!, $pr: Int!) {
    repository(owner: $owner, name: $repo) {
      pullRequest(number: $pr) {
        reviewThreads(first: 100) { nodes { isResolved } }
      }
    }
  }' -f owner=<owner> -f repo=<repo> -F pr=<PR番号> \
  --jq '[.data.repository.pullRequest.reviewThreads.nodes[] | select(.isResolved == false)] | length'
```

**Constraints:**
- **MUST**: `BLOCKED` を検知したら、CI実行中と conversation 未解決を区別するため上記 GraphQL で reviewThreads の未解決数を確認する
- **MUST**: 未解決の review thread が1件以上あれば、CI結果を待たずに即エスカレーションする(作業者へ差し戻すか、ユーザーに報告する)
- **MUST**: 未解決の review thread が0件なら、required checks の完了を待つ
- **MUST**: 複数 PR を直列にマージする場合、1本マージするたびに残りの PR が base 更新で BEHIND に戻る玉突きを前提にループを設計する(全PRを一度に判定してから順にマージ、ではなく「1本マージ→残りのステータスを再取得→次を判定」を繰り返す)
- **MUST**: 1本マージした直後に残りの PR の `mergeStateStatus` を取ると、GitHub が再計算を終えるまで `UNKNOWN` が返ることがある(2026-10-04〜05 に 2 回確認。数秒後に取り直すと `BEHIND` になった)。`UNKNOWN` の間は値を判定に使わず、数秒おいて取り直す。取り直しは、`UNKNOWN` でなくなるまで数回に限って繰り返す(観測した 2 回はどちらも数秒で解けた。上限は確かめていない)。`UNKNOWN` を `BEHIND` でも `CLEAN` でもない値として素通りさせると、追随が 1 手遅れる
- **MUST**: マージ実行の直前に `mergeStateStatus` を再取得し、`CLEAN` であることを確かめてから `gh pr merge` を実行する。判定時点の `CLEAN` を使い回さない(CLEAN 確認とマージ実行の間に Copilot レビューが割り込む TOCTOU がある — #542、#388。詳細: Troubleshooting「push 直後の CLEAN は仮 CLEAN」)
- **MUST**: push(`gh pr update-branch` を含む)から間もない `CLEAN` は、Copilot 自動レビュー未着弾の暫定値(仮 CLEAN)とみなす。Copilot の自動レビューは push から着弾まで1〜2分かかるため、最新 push から少なくとも2分待ってから reviewThreads の未解決数(上記 GraphQL)を最終チェックする。15秒待ちでは着弾が間に合わず防げなかった実例がある(#388)
- **MAY**: 着弾の手がかりとして `gh pr view <PR番号> --json headRefOid,reviews --jq '{head: .headRefOid, reviewed: [.reviews[] | select(.author.login == "copilot-pull-request-reviewer") | .commit.oid]}'` で Copilot レビューが最新コミットに付いたかを見てよい。ただし Copilot は push ごとに必ず再レビューするとは限らないため、「最新コミットへのレビュー着弾」をマージの必須条件にはしない(来ないレビューを待ち続けることになる)
- **MUST**: マージが「base branch policy prohibits the merge」で拒否されたら、`CLEAN` 表示を信用せず reviewThreads を再取得する(この拒否は conversation 割り込みのシグナル)。未解決 thread があれば上記の即エスカレーションに合流する
- **MUST NOT**: `mergeStateStatus` が `CLEAN` になる前にマージを実行しない
- **MUST NOT**: マージ時に `--delete-branch` を付けない。worktree が生存中はローカルブランチ削除が必ず失敗して紛らわしいため、ブランチ削除(リモート含む)は `/wtclean` の領分とする

#### 差し戻しの渡し方

Copilot などのレビュー指摘を作業者に差し戻すとき、司令塔は判定表を作業記憶(手順4「作業物の置き場」参照)にファイルとして置き、1 行の `agent prompt` で渡す(#725)。差し戻しの文面をその場で組み立てると、thread id や「直さない理由」が会話にしか残らないため。2026-10-19 の PR #721 の運用では、司令塔が Copilot の未解決 thread 5 件の判定表を置いて 1 行で渡し、作業者は修正・テスト追加・5 thread への返信と resolve・PR 本文の更新・CI 待ち・【報告】の push まで自走した(司令塔の介入は 0 回)。

**Constraints:**
- **MUST**: 未解決の review thread を作業者へ差し戻すときは、司令塔が各 thread を読んで判定(直す・一部直す・直さない)を決め、判定表を作業記憶に `<YYYYMMDD>-verdict-<branch-slug>.md`(frontmatter の `kind: verdict`。ファイル名と frontmatter の規約は手順4「作業物の置き場」に従う)として書く。表の列は、場所・thread id・判定・やること(足すテストを含む)にする。thread id は `reviewThreads(first:100){nodes{id isResolved line}}` の GraphQL で引ける。判定表に載せると作業者が引き直さずに済む
- **MUST**: 判定表の「手順」に、返信と resolve のコマンド(`gh api graphql` の `addPullRequestReviewThreadReply` と `resolveReviewThread`)、新しいコミットを積む(amend しない)こと、PR 本文の更新、CI 待ち(テンプレートの `## 制約` の CI 待ちの行と同じく、`ci_wait.sh` を run_in_background で呼び、最後の 1 行と終了コードで成否を読む形)と【報告】の push を書く
- **MUST**: 差し戻しは手順5(1) の手順で送る(context 300,000 トークンの確認を含む)。起動プロンプトは「<判定表の絶対パス> をあなた自身が読み(サブエージェントに委任しない)、PR #<番号> のレビュー対応として忠実に実行してください。」の 1 行にする
- **SHOULD**: 「直さない」判定は、thread に理由を返信して resolve させる。仕様の読み違いによる指摘は、コードではなく docstring や docs の明文化で応える

### 7. 自己更新(Self-update)

運用中に踏んだ罠・バグ・環境摩擦の知見を、該当する skill/command の SOP に還流するプロトコル(背景: #358)。入力は以下のいずれか:
- 作業者からの気づき報告(作業指示プロンプトの「## 報告」欄。手順5(2)で `idle` 確認時に読む)
- `/wtclean` の供養ステップ(手順6「知見の回収(供養)」)で抽出された Issue 候補
- 司令塔自身の運用ミス(例: pane-id の宛先誤り、ローカル main 更新漏れ)

**Constraints:**
- **MUST**: 司令塔はフィルターを適用する。「再発しうる」かつ「タスク横断的」な知見のみを対象とし、1回きり・タスク固有の知見は対象外とする(過学習による SOP 肥大化の防止)
- **MUST**: フィルターを通過した知見は、該当する skill/command の diff 案(Constraint 追記または Troubleshooting 追記)として Issue 化する
- **MUST**: フィルターを通過した教訓を Issue 化する際、llm/context/outcomes.md(未整備の場合は Issue #395 を参照)の外部アウトカム①-③のどれに効くか(どれでもなければ『プロセス改善のみ』)を Issue 本文に1行で明記する
- **MUST**: 実装は issue-first(まず Issue 化)→ 作業者へ委任 → PR 作成 → 人間レビュー・マージ、という既存ゲート(手順4)と同じフローを通す
- **MUST NOT**: 司令塔・作業者が自分でマージしない。自己更新は「自己起案」であって「自己マージ」ではない(自分の行動規範を自分で書き換えるループは、誤った教訓の一般化が全後続エージェントに複利で効くため、人間ゲートを安全弁として維持する)

### 8. 引き継ぎモード(worker 交代)

手順5(1) の 300,000 トークンの Constraint で「(b) 新 worker へ引き継ぐ」を選んだ場合の実行手順。前任 worker への引き継ぎ指示、HANDOFF.md の様式、後任 worker のブリーフ、HANDOFF.md のライフサイクルを規定する(2026-08-02 の実戦運用を標準化。背景: #553)。

#### 引き継ぎ指示(前任 worker へ)

司令塔が `herdr agent prompt <agent-name>`(手順5(1)参照)で前任 worker へ送る指示は、以下の5点をこの順で含める:

```
以下の5点を守ってください:

1. 新規着手禁止: これ以降は新しい作業項目に着手しない
2. 区切りまで仕上げ: 進行中の変更をコンパイル/チェックが通る最小の区切りまで仕上げる
3. 署名コミット: 計画のコミット分割方針に沿ってコミットする(粒度は粗くてよい)
4. HANDOFF.md 書き出し: worktree ルートに以下の6点セットで作成する(コミットに含めない。様式は下記「HANDOFF.md の様式」参照)
5. 停止: 報告して終了する(PR 作成はしない)
```

**Constraints:**
- **MUST**: 5点を過不足なく、この順で含める
- **MUST NOT**: 前任に PR 作成やレビュー対応を続けさせない(5番目の「停止」が前任の最終ステップ)

#### HANDOFF.md の様式

worktree ルートに以下の6点セットで書く:
- (a) 完了した項目(計画の C 番号・コミット hash 対応)
- (b) 未完了項目と残作業のファイル単位リスト
- (c) 実装中に下した判断と計画からの差分
- (d) ハマった点・回避策・次の作業者への注意。後任に見てほしい場面の期待を書くときは、期待ごとに根拠の file:line を書き、根拠の無い期待は「未確認の期待」と書く
- (e) 検証状態: 検査の名前ごとに 1 行で書く。流した検査には成否(通った・落ちた。途中で止まったなら、どこで止まったか)を書き、流していない検査には「流していない」と書く。流していない検査も省かない(後任が「通った」と読み違えないため)。例: `全体のテスト: 落ちた(<テストの名前> の 1 本)`
- (f) 読んだ範囲の要点: 後任が要る file:line と、そこから読み取った規則の要点。後任が同じファイルを読み直さずに済むように書く

**Constraints:**
- **MUST**: 6点とも省略しない((c)(d) は特に後任の手戻りを防ぐ。(d) と (f) を file:line で書く理由は、手順4の「指示書と申し送りを file:line で書く」参照)
- **MUST**: HANDOFF.md はコミットに含めない(untracked のまま置く。理由は下記「HANDOFF.md のライフサイクル」参照)

#### 後任ブリーフ(新 worker へ)

後任 worker の起動プロンプトは手順4のテンプレートを踏襲しつつ、以下を追加/変更する:
- 最初に読むものの順序を明示する: **HANDOFF.md → 承認済み実装計画 → 正典 docs** の順
- 「前任が読んで HANDOFF.md の (f) に書いたので、読まなくてよいもの」を列挙する。後任が読み直してよいのは、(f) に無い範囲と、(f) の要点が足りないと後任が判断した範囲だけである
- 残作業(HANDOFF.md の (b))と司令塔補足を「## タスク」「## 背景」に反映する

**Constraints:**
- **MUST**: 前任の署名コミットを rebase/amend しない(区切りまで仕上げた署名コミットが引き継ぎの前提であり、履歴の書き換えはその前提を壊す)
- **MUST**: 300,000 トークンのルールを後任のブリーフにも最初から組み込む(引き継ぎは連鎖しうるため。手順5(1) の Constraint 参照)。手順4のテンプレートの `## 制約` を踏襲すれば入る
- **MUST**: 後任 worker も、手順4「pane の用意とエージェント起動」と同じ形(`--autocompact 400k` を含む)で起動する。後任だけフラグを落とすと、後任の窓は設定の 1M になり、300,000 トークンの閾値の根拠(要約が約 367k で走る)が後任に当てはまらなくなる
- **MUST**: 後任 agent 名は前任の名前(手順4の変換ルール参照)に数字サフィックスを付けた連番とする(例: `claude-wt-agent-start-options` → `claude-wt-agent-start-options-2`。手順3の司令塔自己命名の数字サフィックス運用と同じ考え方)
- **MUST**: 連番付与後の名前にも手順4の32文字制限と短縮規定(手順4「pane の用意とエージェント起動」の名前変換ルール参照)が適用される。サフィックスの分だけ前任より長くなるため、前任が32文字以内でも超過しうる。例: `claude-breaking-cleanup-cutover-2`(33文字)は拒否されうるため `claude-cutover-2`(16文字)に短縮する

#### HANDOFF.md のライフサイクル

1. **untracked のまま置く**: `/wtclean` の未コミット変更チェックが、引き継ぎ文書の残る worktree を誤って削除しない安全弁として偶然機能する(`/wtclean` 側の複数 worker 対応は #552 参照)
2. **削除前に作業記憶へアーカイブする**: `cp` で作業記憶(手順4「作業物の置き場」参照)へ `<YYYYMMDD>-handoff-<branch-slug>.md` としてコピーし、先頭に `kind: handoff` の frontmatter を付ける。HANDOFF.md は `/wtclean` の供養の素材で、供養は別のセッションで行われることがある。セッションが終わると消えるスクラッチパッドに置くと、供養の前に失われうる。削除後は worktree 側に実体が残らないため、アーカイブを削除より先に行う
3. **PR 作成前に削除する**: アーカイブ済みであることを確認したうえで削除する

**Constraints:**
- **MUST**: アーカイブしてから削除する(逆順にすると供養素材が失われる)
- **MUST NOT**: HANDOFF.md をコミットに含めない(上記「HANDOFF.md の様式」の Constraint と同じ理由)

### 9. 司令塔の context 使用率の自己確認(途中の書き出し)

司令塔は、作業の途中で自分の context のトークン数を確かめ、閾値に達したら途中の状態を状態ファイルに書き出す(#658)。自動の要約(compaction)が走ると、冒頭で読んだ SOP や判定の途中の結論が会話から落ちうるため、要約の前に状態を会話の外へ逃がしておく。

司令塔は、ターンの最初のトークン数を、UserPromptSubmit の hook が毎ターン文脈に足す次の形の行で知る。hook は `.config/claude/settings.json` に定義してあり、`herdr-ctx self` を呼ぶ。括弧の中の `<n>k tokens` が、今の context のトークン数である。

```text
context 26% (260k tokens, pane w3C:p1W, model Fable 5.2, as of 22:29)
```

hook の行は、プロンプトが送られた時点の値である。司令塔が 1 つのターンの中で報告の回収・レビュー・マージを続けると、その間に使用率が上がっても hook の行は変わらない。一方、statusline はターンの途中でも API の応答のたびに sidecar を書き直す。そのため、司令塔はターンの途中の節目で、次のコマンドを自分で実行して今の値を読み直す。出力は hook の行と同じ形で、閾値に達していれば 2 行目に助言が付く。stdin を待たずに終わるように、`/dev/null` をつなぐ。

```bash
herdr-ctx self </dev/null
```

hook の行も `herdr-ctx self` の出力も出ていないときは、司令塔は次のコマンドで自分の pane を読み、末尾のステータスラインで context 使用率(💭 n%)を確かめる。行は出たが、括弧の中に `<n>k tokens` が無いとき(トークン数を書く前の版の statusline が書いた sidecar など)も、司令塔はトークン数を読めなかったものとして扱い、同じコマンドでステータスラインを読む。💭 は割合しか出さない。司令塔の窓は設定で 1M なので、今は 💭 の 60% が 600,000 トークンにあたる。ただし、分母の定義が変わるとこの対応はずれる(手順4「worker の自動の要約の窓と context の閾値」参照)。

```bash
herdr pane read "$HERDR_PANE_ID" --source visible
```

**Constraints:**
- **MUST**: 司令塔は、ターンの最初には hook が足した行の `<n>k tokens` で自分のトークン数を確かめる。ターンの途中の節目(worker の完了報告を処理したときと PR をマージしたとき)では、司令塔は上記の `herdr-ctx self </dev/null` を実行して今の値を読み直す。どちらも出ないとき、または出た行に `<n>k tokens` が無いときは、司令塔はトークン数を読めなかったものとして扱い、上記の `herdr pane read` で自分の pane の末尾のステータスラインを読む。`herdr-ctx self` は、`herdr-ctx` が入っていない機械、セッションの最初の API 応答の前、`/compact` の直後に何も出さない。hook の行は、sidecar が別のセッションのものであるときにも出ない(`tools/herdr-ctx/README.md` の「### self」参照)
- **MUST**: context が 600,000 トークン以上になったら、司令塔は途中の状態を状態ファイルに書き出し、新しいセッションで続けるか締めるかをユーザーに相談する。`herdr-ctx self` は、名前が `commander-` で始まる agent の context が 600,000 トークン以上のときに 2 行目の助言を出す。手順書と hook の助言が違う数字を言うと、司令塔がどちらに従うかで迷う(#808)。600,000 という値と、割合でなくトークン数で持つ理由は、手順4「worker の自動の要約の窓と context の閾値」の司令塔の歯止めの段落に書いた(#890)
- **MUST**: 状態ファイルの置き場と書式は、`~/.claude/skills/wtclose/SKILL.md` の「状態ファイルの書式」節に従う。司令塔はこの節を Read ツールで読む
- **MUST NOT**: 途中の書き出しのために `wtclose` を Skill ツールや `/wtclose` で呼ばない。呼んだ時点で締めの検問(Stop hook)が登録され、締めの条件がそろうまでターンを終えられなくなる
- **MUST**: hook の行も `herdr-ctx self` の出力も出ておらず(または出た行に `<n>k tokens` が無く)、ステータスラインも切り詰められて 💭 の値が読めない場合、司令塔は使用率を推測で埋めず、閾値に達したものとして書き出す(Troubleshooting「ステータスライン切り詰めで 💭 が読めない」参照)
- **MUST**: 締めるときは `wtclose` を呼ぶ。途中の書き出しは締めの代わりにならない

## Examples

```
/wt CIのキャッシュが壊れてるのを直したい
/wt nvimにcopilot連携を追加する
```

## Troubleshooting

### mise trust 忘れ
mise trust は絶対パス単位で管理されるため、新規 worktree は毎回 untrusted で始まる。忘れると `mise run` が「no tasks defined」で失敗する — #335。

ルートの `.mise.toml` を trust しても、子ディレクトリ(`backend/`・`frontend/` など)の `.mise.toml` は別の設定ファイルなので未信頼のまま残る。2026-10-21、業務リポジトリ A のモノレポで、worker が `cd backend/` と `cd frontend/` の後にこれを 1 回ずつ踏んだ。mise の信頼の確認が出て `cd` の後のコマンドが止まり、`python3` も mise の shim で動かなかった(#737)。auto mode の worker はこの確認に自分で答えられないため、司令塔は worktree の準備で worktree 内の全部の `.mise.toml` を trust する(手順3「worktree の準備」参照)。

### allowlist テンプレートの cp 失敗
`~/.claude` への反映は home-manager 経由で、`mise run nix:switch` を実行しないと `~/.claude/templates/` に反映されない。`cp` が `No such file or directory` で失敗したら、まず nix:switch 漏れを疑う。

### auto mode 起動の拒否
auto mode での起動自体がハーネス(auto mode 分類器)に「ユーザーの明示許可がない」として拒否されることがある。その場合は AskUserQuestion 等でユーザーに auto mode 起動の許可を明示的に確認してから再実行する。

### 新規 worker に出る「Teach auto mode about your environment?」ダイアログで blocked になる
Claude Code のオンボーディングダイアログで、権限要求ではない。司令塔が `herdr pane send-keys <pane-id> esc` で閉じてよい(キー名は小文字 `esc` が正典、`escape` も可。大文字 `Escape` は効かない)。閉じた直後の `herdr agent read` は表示が遅れてダイアログが残って見えることがあるので、数秒置いて再 read し、メニューが消えたことを確認してから次のキーや `agent prompt` を送る。確認せずに `2`+`Enter` を続けて送ると、閉じた後の chat 入力に「2」として submit される(2026-10-01 実例、#528 と同型。#636)。「3. Don't show again」を選べば以後出なくなるが、worker ごとに新規セッションなので毎回出うる。

### 長文プロンプトの inline 渡しが拒否される
`herdr agent start` の `--` 以降(`AGENT_ARG`)に複数行 heredoc の作業指示プロンプトをそのまま渡すと、`invalid_agent_argument: agent arguments cannot be encoded safely for the target shell` で拒否される(2026-07-30、#520 で実機確認)。回避策: 作業指示をファイルとして書き(置き場は手順4「作業物の置き場」の作業記憶。当時はスクラッチパッドだった)、起動プロンプトは「<パス> をあなた自身が読み(サブエージェントに委任しない)、その内容全体をあなたへの作業指示として忠実に実行してください。」の1行にする。#520 の当時は、この 1 行を `agent start` の引数で渡していた。herdr 0.9.1 では起動プロンプト付きの `agent start` がタイムアウトして worker に名前が付かないため、司令塔はこの 1 行を `agent start` には付けず、起動後に名前宛ての `herdr agent prompt` で渡す(手順4「pane の用意とエージェント起動」の 2 段目と、下記「起動プロンプト付きの agent start が 0.9.1 でタイムアウトし worker に名前が付かない」参照)。allowlist テンプレート(手順3「worktree の準備」参照)は「司令塔がタスク指示を置く作業記憶の読み書き」を既に許可しており、この方式と整合している。

### pane split 直後の agent start が agent_pane_busy で拒否される
2026-09-27 の並行運用で、司令塔が `herdr pane split` の直後に同じコマンド列で `herdr agent start` を投げたところ、`agent_pane_busy`(`agent target pane w4V:p2 is not an available shell`)で拒否された(#614)。pane split 直後は pane 内のシェルがまだ起動しておらず、前面プロセスがシェルとして使える状態になるまでラグがあるため、直後の `agent start` はタイミング依存で失敗しうる。同日 2 回発生し(#596・#611 の worker 起動時)、2 回目は 5 秒待ってから同じコマンドを再実行して成功した。`agent_pane_busy` を受けたら失敗扱いにせず、数秒後に同じコマンドを再実行する(2 回目で通る)。予防策として、起動前に `herdr pane process-info --pane <pane-id>` で前面プロセスがシェルになったことを確認する(手順4「pane の用意とエージェント起動」参照)。

### 起動プロンプト付きの agent start が 0.9.1 でタイムアウトし worker に名前が付かない
2026-10-04、herdr 0.9.1(クライアント・サーバーとも)の環境で、司令塔は当時の手順4のとおり、起動プロンプトを `herdr agent start` の引数に付けて worker を起動した。約 30 秒後に `{"error":{"code":"timeout","message":"timed out waiting for agent startup"}}` が返り、worker に名前が付かなかった(#664)。worker 自体は起動しており、起動プロンプトの作業を進めていた。`herdr agent get <名前>` は `agent_not_found` を返し、`herdr agent list` ではその worker が `name: null` で載っていた。司令塔は、pane ID を宛先にして `agent get`・`agent wait`・`agent read`・`agent prompt` を通し、セッションの最後まで pane ID で運用した。

2026-10-05、司令塔は同じ形(`herdr agent start <名前> --kind claude --pane <pane-id> -- --model <model> --effort <effort> --permission-mode auto "<起動プロンプト 1 行>"`)で 5 体の worker を並行に起動し、5 体とも同じ結果になった(5/5 で再現)。5 体とも、約 30 秒(既定の `--timeout 30000`)後に `timeout` エラーと終了コード 1 が返り、直後の `herdr agent get <名前>` は `agent_not_found` を返した。`herdr agent list` では、5 体とも `name: null`・`agent_status: "working"` で、`cwd` は正しい worktree だった。worker は起動プロンプトを受け取って作業しており、うち 1 体が送った【相談】(`herdr agent prompt "commander-dotfiles" "…"`)は司令塔に届いた。同じ日、司令塔は 6 体目を起動プロンプトなしで起動した。`agent start` は約 4.0 秒で終了コード 0 を返し、結果 JSON の `result.agent` には付けた名前・`"agent_status":"idle"`・`"interactive_ready":true` が入っていた。直後の `herdr agent get <名前>` も成功した。続けて司令塔が名前宛ての `herdr agent prompt <名前> "<起動プロンプト 1 行>" --wait --timeout 60000` で起動プロンプトを渡したところ、起動プロンプトは worker に届いた。ただし `--wait` は 60,039 ms 後に `timeout`(`timed out waiting for agent status`)と終了コード 1 を返した。`--until` を省いた `--wait` は `idle` / `done` / `blocked` まで待つので、worker の最初のターンが終わるまで戻らないためである。直後の `herdr agent get <名前>` は `agent_status: "working"`・`interactive_ready: true` を返し、名前も保たれていた。

原因は確かめていない。推測(未検証)は次のとおり: 起動プロンプトを引数で渡すと、worker はすぐ `working` に入る。そのため herdr は「入力待ち(interactive readiness)」を `--timeout` の間に観測できず、タイムアウトする。名前の登録は、起動が成功したときにだけ行われる。`herdr agent start --help`(0.9.1)の文面「The pane must be at its interactive shell prompt. Success means the expected agent was detected in the same terminal and is ready for input.」と、末尾の案内「next: herdr agent prompt <TARGET> <TEXT> --wait」は、この推測と整合する。

司令塔は、手順4の 2 段(起動プロンプトなしの `agent start` → 名前宛ての `agent prompt`)で worker を起動する。それでも `agent start` が `timeout` を返した場合や、起動プロンプト付きで起動してしまった場合は、司令塔は `herdr agent get <名前>` と `herdr agent list` で対象の pane の worker の状態を確かめ、次の 3 つに分けて回復する。2026-10-04 と 2026-10-05 に観測したのは 2 つ目だけで、1 つ目と 3 つ目は観測していない:
1. 名前付きで載っている場合(`herdr agent get <名前>` が成功する)。司令塔は名前を宛先にしてそのまま続ける。起動プロンプトをまだ渡していなければ、司令塔は手順4の 2 段目から行う
2. 名前なしで載っている場合(`herdr agent list` で、対象の pane ID の worker が `name: null` で、`cwd` が対象の worktree)。司令塔は、そのセッションの間、その worker の宛先を名前ではなく pane ID にして手順5を回す(`agent get`・`agent wait`・`agent read`・`agent prompt` は pane ID 宛てで通る。2026-10-04 に 4 つとも、2026-10-05 に `agent prompt` を実機で確かめた)。起動プロンプトをまだ渡していない場合(起動プロンプトなしの 1 段目がタイムアウトした場合)は、司令塔は 2 段目の `agent prompt` も pane ID 宛てで送る。pane ID は非永続なので(下記「pane-id は非永続」参照)、司令塔は pane ID 宛てに送る前に `herdr agent list` で pane ID と `cwd` の対応を確かめ直す
3. 一覧に載っていない場合。司令塔は `herdr pane read <pane-id> --source recent` で pane の状態を確かめる。pane がシェルのプロンプトに戻っていれば、司令塔は手順4の 1 段目をやり直す。それ以外の状態(claude が動いているように見えるのに herdr が検知していない等)では、司令塔は推測で続けず、ユーザーに報告する

どの場合も、司令塔は名前の付かなかった worker を `herdr agent rename` で名付け直さない(手順3「司令塔の自己命名」の MUST NOT)。

worker から司令塔への push(【相談】【報告】)は、司令塔の名前を宛先にするので、worker に名前が付かなくても影響を受けない(2026-10-05 に、名前の付かなかった worker の【相談】が司令塔に届いた)。

### 起動プロンプトのファイル読みを fork サブエージェントに委任して初手で止まる
2026-09-27 の 7 体並行運用で、作業者 1 体(Sonnet 5 / effort high)が当時の起動プロンプト「<パス> を読み、その内容全体をあなたへの作業指示として忠実に実行してください。」を受けて、ファイルを自分で読まず Agent ツール(`subagent_type: fork`)に読ませ、そのままターンを終えて done になった(#609)。fork の結果通知が届かず、司令塔が `agent prompt` で「サブエージェントに委任せず自分で cat して実行」と差し替えるまで止まった(約 8 分のロス)。起動プロンプトが「読み、実行してください」だけだと、作業者本人が読むか委任するかが曖昧で、fork への委任という遠回りな解釈を許してしまう。起動プロンプトには「あなた自身が読み(サブエージェントに委任しない)」を明記する(手順4「pane の用意とエージェント起動」参照)。

### ライブセッション検証時の誤 kill 事故
2026-07-05、作業者エージェントが検証用に起動したはずの Alacritty が実際にはマップされておらず、直後に `pgrep -af alacritty` で拾った PID をテスト用ウィンドウと誤認して kill し、ユーザーが元から開いていた既存の Alacritty(workspace 2)を誤終了させた(#354、PR #353)。自分が起動したプロセスは起動時の `$!` で PID を捕捉して追跡し、事後に名前ベースの `pgrep` で「自分のものらしきプロセス」を探して kill するのは禁止。

2026-10-13 の業務リポジトリ A の /wt 運用で、worker は自分で裏に流した `cargo test --workspace --locked -j 4` のベースラインの計測を止めるために `pkill -f "cargo test --workspace --locked -j 4"` を実行し、自分の Bash のシェルまで止めた(#705)。同じ時間帯には、同じリポジトリの別の worktree で別の司令塔の worker も起動しうる状態で、kill した瞬間に何に当たったかは確かめられなかった。当時のテンプレートはこの禁止を「ライブセッションでの検証時」に限って書いていたため、worker はふだんのテストの作業を対象外だと読んだ。この経緯から、手順4のテンプレートの「## 制約」は、名前で探したプロセスの kill の禁止を作業の全体に広げている(止めてよいのは自分が起動したプロセスだけで、PID は起動したときに `$!` で控える。長い実行は `timeout` で区切る)。

### worktree での headless nvim 起動の成否は検証シグナルにならない
worktree で Neovim 設定(`.config/nvim/*.toml` 等)を変更するタスクで `XDG_CONFIG_HOME=<worktree>/.config nvim --headless "+qa!"` を検証に使うと、変更内容とは無関係なプラグイン層起因のエラーが出て、起動の成否が変更の正しさのシグナルとして機能しないことがある。原因は構造的なもので、実機の `~/.config/nvim` は home-manager が最後の `nix:switch` 時点の設定を配布したもの(Nix store への symlink)であり、プラグインキャッシュと state(dpp.vim の `~/.cache/dpp` 配下の `repos/`・`state.vim`・`startup.vim`)もその実機設定を前提に生成・インストールされている。worktree の `.config/nvim` はそれと食い違うため、headless 起動は「worktree の設定 × 実機のキャッシュ / state」という混ざった状態を検証してしまう。さらに `init.lua` の `dpp_base` は `XDG_CACHE_HOME`(未設定なら `$HOME/.cache`)+ `/dpp` で決まり、`XDG_CONFIG_HOME` とは別の変数に従う。そのため `XDG_CONFIG_HOME` だけを worktree に向けて起動すると、worktree の設定で実機の state を読み、再生成まで走らせうる(state 鮮度管理の経路は `docs/reference/neovim-config.md` の「Plugin Management (dpp)」章参照)。

実例(dein 時代): 2026-07-18、#444(telescope.nvim 廃止)の検証で、変更後の headless 起動は dein 内部で `E897: List or Blob required`(`dein#source` 経由)、切り分けのため `git stash` で変更前に戻して再実行すると別種のエラー(`ddc.vim` の `hook_source` 失敗、`lspconfig` 非推奨警告)が出た。どちらも telescope/ddu とは無関係で、変更前後どちらでも「その時点のエラー」が出る状態だった(#453)。当時の原因は dein のプラグインキャッシュ・自動インストール状態の食い違いだが、dpp.vim へ移行した現在も「worktree の設定と実機のキャッシュ / state が食い違う」構造は変わらない。

教訓: Neovim 設定を変更するタスクでは、headless 起動の「エラーなし=正しい」を当てにせず、以下を標準の検証手順とする:
1. 静的検証: `grep` での参照漏れチェック、`git diff` での意図しない変更(特に PUA グリフ等の非ASCII文字を含む箇所)の不在確認、TOML 構文チェック(例: `python3 -c "import tomllib, sys; tomllib.load(open(sys.argv[1], 'rb'))" .config/nvim/ddc_settings.toml`。パスは変更した TOML に置き換える。成功時は無出力で exit 0、構文エラー時は `TOMLDecodeError` で exit 1)
2. ベースライン比較: 変更前の状態(一時 WIP コミットや `git worktree` の別チェックアウト等)で同じ headless コマンドを実行し、エラーの有無・種類を比較する。変更前後どちらでも同じ(無関係な)エラーが出るなら、そのエラーは環境由来と判断してよい
3. 実際に起動して確かめる必要がある場合は、次項の XDG_* 5点セットでキャッシュ / state ごと隔離した環境で行う
4. headless 検証が不安定な場合は無理に続行せず、静的検証で代替した旨を最終報告に明記する

### worktree での headless nvim 隔離検証は XDG_* 5点セット必須
2026-07-26、#495 の隔離検証(PR #500)で `HOME` 環境変数だけをスクラッチディレクトリへ上書きして headless nvim を起動したところ、修正後にもかかわらず `[ddc] Not found source: cmdline-history` が出続け「まだ直っていない」ように見えた(偽陰性)。原因は、このリポジトリの Nix (home-manager) セットアップが `XDG_CONFIG_HOME` / `XDG_CACHE_HOME` / `XDG_STATE_HOME` / `XDG_DATA_HOME` をログインシェルのグローバル環境変数として実ホームのパスに固定しており、`HOME` より優先されること。`vim.fn.stdpath('config')` 等はこれらの `XDG_*` を先に見るため、`HOME` だけの上書きでは隔離が漏れ、headless nvim は隔離先ではなく実ファイル(未修正の設定)を読んでしまう。`HOME` に加えて4つの `XDG_*` もすべてスクラッチディレクトリへ上書きして再検証したところ、正しく隔離された状態で修正の効果(`Not found source` が0件、`sourced: true`)を確認できた(#501)。

教訓: worktree での headless nvim 隔離検証(dpp state 再生成の事前確認など)では、`HOME` に加えて `XDG_CONFIG_HOME` / `XDG_CACHE_HOME` / `XDG_STATE_HOME` / `XDG_DATA_HOME` の4変数もスクラッチディレクトリへ明示的に上書きする(計5点)。`HOME` だけ、あるいは `XDG_CONFIG_HOME` だけの片側上書きは、前項の通り dpp の state が `XDG_CACHE_HOME`(未設定なら `$HOME/.cache`)の下の `dpp`、設定が `stdpath('config')` と別々の変数で決まるため、どちらかが実機側に漏れる。

### send-text は単体では実行されない
`pane send-text` は pane の入力欄にテキストを挿入するだけで、送信(実行)はされない。実機確認済み: `send-text` の直後に `pane read` してもコマンドは未実行のまま入力欄に残っており、続けて `pane send-keys <pane-id> Enter` を送って初めて実行される。

### AskUserQuestion メニュー表示中の誤確定事故
2026-07-26、#494/#466 の並行 worktree 運用(worker 2体 + 司令塔)で、作業者への追加指示のつもりで送った `send-text` + Enter が、表示中だった AskUserQuestion メニューの選択肢1「GPG エージェントをリセットして再試行」を誤確定させた。作業者が `gpgconf --kill gpg-agent` を実行し、ユーザーが直前に温めたパスフレーズキャッシュが消える実害が出た(#498)。手順5(1)の Constraint の通り、送信前に必ず `herdr agent read` で pane の状態を確認し、メニュー表示中は send-text を使わない(選択肢の Enter 確定のみで応答するか、メニューの解除を待つ)。

### send-keys Enter が chat 入力を submit できないことがある
2026-07-26、#494/#466 の並行運用で、pane の入力欄にテキストが置かれたまま `pane send-keys <pane-id> Enter` が繰り返し効かず、作業者が再開できなくなった(同じ pane でメニューの選択肢確定には Enter が効いていたため、原因切り分けに時間を要した)。これは上記「send-text は単体では実行されない」(send-text だけでは実行されず別途 Enter が要る、という話)とは別の話 — real Enter を送っても Claude Code の chat 入力側で submit されないケースがある、という話。

当時の回避策(`herdr pane run <pane-id> ""` で空文字+real Enter を送り pending テキストを submit する)は herdr 0.7.5 では効かないケースが確認されている(2026-07-30、#520)。0.7.5 で新設された `herdr agent prompt <agent-name> "<text>"` は、入力欄に既存の pending テキストが残っていてもそれを新テキストで**置換する**ところまでは実機確認できているが、この罠自体を踏まない上位互換の解ではない — **置換はされても submit されないケース**が確認されている(2026-07-31、#528。並行 worktree 運用の同一セッション内で4回再現。宛先 worker の状態は done / idle の両方で発生。いずれも `herdr pane send-keys <pane-id> Enter` の追撃で submit され復旧した)。herdr 0.7.5 はこのケースでもコマンドが `agent_prompted` を正常に返すため、戻り値だけでは失敗を検知できない。手順5(1)の標準手順は `agent prompt` 送信後に `herdr agent get <agent-name>` で working 遷移を確認し、遷移していなければ `herdr agent read` でメニュー非表示を確認のうえ `herdr pane send-keys <pane-id> Enter` で追撃する防御的手順とセットで運用する(詳細はそちらを参照)。`--wait` / `--until <STATUS>`(繰り返し指定可)/ `--timeout <MS>` を併用すれば送信と応答待ちを1コマンドに畳められる。

なお AskUserQuestion メニューの選択肢確定(ハイライト行の Enter)は、この submit 不全とは別の経路のため、従来どおり `pane send-keys <pane-id> Enter` で機能する。効かないのはあくまで chat 入力の submit。

2026-08-07 の /wt 運用(#570 → PR #571)で、この submit 不全が **worker→司令塔方向でも発生する**ことを初観測した。worker が完了時に送った【報告】push(`herdr agent prompt "commander-<repo名>" "..."`)が司令塔 pane の chat 入力欄に置かれたまま submit されず滞留し、ユーザーが滞留テキストに気づいて手動 Enter で送達して初めて司令塔セッションに user message として届いた。これまでの再現(#528 の4回 + 2026-07-31 の実踏)はすべて司令塔→worker方向であり、双方向で起きることが今回初めて確認された(詳細: #572)。

push の不達を前提に主チャネル(手順5(2)の `agent wait` + `agent read` によるプル型検知)で検知する既存設計は変更しない — 今回も司令塔はプル型で先に完了を検知・処理しており、push 不達による実害はなかった。

ユーザー向け救済手順: 司令塔 pane の chat 入力欄に滞留テキスト(【相談】【報告】プレフィックス付き)を見つけたら、手動 Enter で送達できる。司令塔がターン処理中の場合、送達したテキストはキューに入り、ターン終了後に届く(正常系)。

### agent prompt がユーザー由来の pending テキストを置換で消しうる
2026-08-12 の /wt 運用(Issue #553 → PR #579、worker 3 体 + 司令塔の並行運用)で、司令塔が Copilot レビュー差し戻し指示を `herdr agent prompt` で worker へ送った際、宛先 worker pane の chat 入力欄にユーザーが手で打った未送信テキスト(「PR #579の内容とレビュー結果を確認して」)が残っており、`agent prompt` の置換仕様(#520/#528 で実機確認済み。上記「send-keys Enter が chat 入力を submit できないことがある」参照)により消えた(#580)。消えたテキストは司令塔の差し戻し指示と実質重複していたため実害はなかったが、構造としては**ユーザーの未送信入力を司令塔が無断で消しうる**。同一セッション内で別 worker pane にもユーザー由来と思われる未送信テキスト(「PR #578のCI結果を確認して」)が置かれているのを観測しており、ユーザーが worker pane に直接入力する運用は一回きりではない。送信前の `herdr agent read` はメニュー誤確定の防止(#498)だけでなく、pending テキストの保全のためにも行う(手順5(1)の Constraint 参照。関連: #572)。

逆向きの偽陽性も観測している(#630)。2026-09-28 の docs 掃除の /wt 運用(worker 6 体 + 司令塔の並行運用)で、司令塔が一度も `agent prompt` を送っていない worker pane の入力行(`❯` 行)に「CI 終わったら報告して」「CIの結果見て報告して」「PRのマージをお願い」などの文言が表示され、ターンをまたぐと「アンカー切れの件で Issue 作って」のように内容が変わった。ユーザーは不在で、何も入力していなかった。これは Claude Code が直前の assistant 出力から生成して入力欄に薄字で表示するプロンプト候補(placeholder)であり、`herdr agent read` / `herdr pane read` のテキスト出力では薄字と実入力の区別が付かないため、上記の保全チェックを字義どおり適用すると worker がターンを終えるたびに「ユーザー入力が残っている」と判定して司令塔がユーザー確認で止まる(この運用では 6 worker × 複数ラウンドで毎回該当した)。このときの司令塔は、内容が worker 自身の最終報告に対応していること、【相談】【報告】プレフィックスが無いこと、ターンをまたいで内容が変わることから placeholder と判断して `agent prompt` を送り、置換後の submit も正常で実害はなかった。この判断基準を手順5(1)の Constraint に判別基準として書き足し、保全の目的(実入力を消さない)は維持したまま placeholder を無視できるようにした。なお、上記 2026-08-12 の実例(「PR #579の内容とレビュー結果を確認して」)が実入力だったのか placeholder だったのかは、今となっては検証できない。

ANSI 出力で placeholder を機械的に判別できるかは、2026-10-05 に実測した(#630)。herdr 0.9.1 の `herdr pane read --source visible --format ansi` は、pane に出した SGR 2 を `\e[2m` のまま返す(自分で split した pane で `printf '\033[2m...'` を出して確認)。Claude Code 2.1.289 は入力欄の placeholder を `\e[2m` で描画しており、ターンを終えて idle になった worker pane の placeholder(「Copilot のレビューが付いたら対応して」)は `❯` の後ろが `^[[0m^[[2m` で始まっていた。一方、テスト用に起動した claude pane の入力欄に `herdr pane send-text` で Enter なしで入れた文字列(実入力の代わり)には SGR が付かず、素の文字だった。テキスト出力ではどちらも `❯ <文言>` と同じ見た目になるが、ANSI 出力ではこの差で判別できるため、手順5(1)の SHOULD にコマンド例として載せた。スクリプトで判定したい場合は、dim の区間と残りの SGR を取り除き、残った文字列が空かどうかを見る。出力が空なら入力欄は空か placeholder だけであり、空でなければ実入力が残っている:

```bash
herdr pane read <pane-id> --source visible --format ansi | grep -a '❯' | tail -1 \
  | sed -E $'s/\x1b\\[2m[^\x1b]*//g; s/\x1b\\[[0-9;]*m//g; s/\r//g; s/^.*❯//; s/\xc2\xa0//g; s/^[[:space:]]+|[[:space:]]+$//g'
```

この判定は入力欄の 1 行目(`❯` を含む行)だけを見る。また、実測は Claude Code と herdr の上記の版に限られる。版上げ後に placeholder が `\e[2m` 以外(例: RGB のグレー指定)で描画されるようになると、この判定は placeholder を実入力と誤判定する(安全側の誤り)ため、その場合は手順5(1)の (a)〜(c) の基準に戻る。

### 利用上限とアカウントの切り替えで worker が止まる
2026-10-13、業務リポジトリ A の /wt 運用で、worker 2 体と司令塔の code-review のフォークが利用上限(`You've hit your session limit · resets 8pm`)に当たった(#706)。worker の pane には「Usage limit reached · Continuing automatically at 8pm · esc to cancel」が出て、`herdr agent get` は `idle` を返した。司令塔は `idle` の発火だけでは完了か上限かを見分けられず、pane を読んで初めて上限と分かった。続けてユーザーは、司令塔と worker の pane で別の組織のアカウントへ `/login` した。その組織の server-managed settings(`"disableAutoMode": "disable"` と `"allowManagedMcpServersOnly": true` と空の `allowedMcpServers`)により、worker は manual mode(pane に「auto mode disabled by settings」)になった。司令塔の claude.ai コネクタ(ClickUp など)も「blocked by enterprise managed policy」で使えなくなった。その後の再起動で再開した worker の effort は、起動のときの指定(high と xhigh)ではなく medium だった。司令塔は `/effort high` などを pane に送ったが、`~/.claude/settings.json` を読めない(EACCES)エラーで変えられなかった。

司令塔は、次の 3 点で扱う:
1. worker が `idle` で報告が無いときは、pane の末尾に「Usage limit reached」の表示があるかを読む。表示があれば、worker は上限で止まっている。司令塔はリセットの時刻まで待つか、ユーザーにアカウントの切り替えを頼む
2. アカウントを切り替えた後は、司令塔は各 worker の pane の末尾で「auto mode on」と effort の表示を確かめる。manual mode なら、司令塔は差し戻しを送る前にユーザーに相談する(manual mode の worker は承認待ちで止まり、承認を司令塔が代行できないため)。effort が起動の指定と違えば、司令塔はユーザーに伝える(`~/.claude/settings.json` に書けない環境では `/effort` で変えられない)
3. 司令塔の MCP が「blocked by enterprise managed policy」になったら、司令塔は `~/.claude/remote-settings.json` の `allowManagedMcpServersOnly` と `allowedMcpServers` を読む。組織の server-managed settings が原因なら、手元では直せない(組織の Owner が管理画面の `allowedMcpServers` に `serverUrl` を足す)。足した後も、動いているセッションは起動のときの設定を持ち続けるので、司令塔は新しいプロセス(`claude mcp list`)で接続を確かめる(2026-10-13 の観測では、動いているセッションの `/mcp` は blocked のままで、新しいプロセスの `claude mcp list` は Connected だった)

再起動などで herdr の agent 名が外れたときの立て直し(自己命名のやり直し・`herdr agent list` での確かめ・pane ID 宛て)は、この節では扱わない(#698 で扱う)。

### GPG 署名コミットは worker pane から pinentry を出せない
worker pane は tty を持たず(`GPG_TTY` も stale)、pinentry を表示できない構造がある。gpg-agent のパスフレーズキャッシュ(このリポジトリは TTL 8h)は agent プロセスのメモリ内にあり、`gpgconf --kill gpg-agent` や agent の再起動を行うと TTL に関係なく消える。運用(実機確認済み、2026-07-26、#494/#466、#498): ユーザーが自分の生きている端末で1回署名(例: `echo test | gpg --clearsign -o /dev/null`)してキャッシュを温めれば、同一セッションの全 worker のコミットが通るようになる。司令塔は、手順4の `gpg_cache_check.sh` で、pinentry を出さない設定の試しの署名が通るか(`cached=1`)を確認できる。gpg-agent の KEYINFO の cached フラグは、署名の可否と一致しないことがあるので、確認には使わない(#814)。署名コミットで詰まった場合、worker に `gpgconf --kill gpg-agent` 等でエージェントを殺させず、ユーザーに1回解除(署名)を依頼する。

この詰まりは委任前の事前チェックで予防できる。詳細は手順4「GPG パスフレーズキャッシュの事前チェック」参照。

### keygrip 特定の awk が [E] サブキーを拾ってキャッシュを誤判定する
2026-08-31、業務リポジトリ A の /wt 運用で、司令塔が GPG パスフレーズキャッシュの事前チェック(手順4)を実装した際、keygrip 特定の awk が「最初の ssb 行」の Keygrip を拾う形になっていた(#583)。鍵構成が `ssb [E]`(暗号化)→ `ssb [S]`(署名)の順だったため [E] サブキーの keygrip でキャッシュを照会してしまい、実際には温まっていた署名キャッシュを「冷えている(`-`)」と誤判定して、ユーザーに不要なキャッシュ温めを依頼した。SOP の散文(「[S] フラグ付き ssb 行の直後の Keygrip を読む」)は正しく、司令塔が都度書いた awk が仕様を満たしていなかった。[E] が先に並ぶのは gpg の既定出力順で、ssb が複数ある鍵構成では誰でも踏みうる。

誤っていた awk は、[S] フラグを見ずに、最初の ssb 行の後に現れた Keygrip 行の 3 列目を出していた。正しい awk は、`[S]` フラグ付きの ssb 行を見つけてから、その直後の Keygrip 行を読む。今のスクリプトは試しの署名で判定するので、この awk はどちらも使っていない。どちらの awk も、#814 より前の版の `gpg_cache_check.sh`(git の履歴)にだけ残っている。SKILL.md に awk を載せなかったのは、本文にある位置引数の形が skill の引数で置き換えられて壊れるため(#666。2026-10-04 と 2026-10-05 に観測。2026-10-05 の観測では、置き換えは 0 始まりの語番号で行われ、該当する語が無い番号はそのまま残り、`$HERDR_PANE_ID` のような名前つきの変数は置き換えられなかった)。

keygrip で判定していた時期の手順は、2026-08-31 に WSL2 + ed25519 primary [SC] / cv25519 ssb [E] / ed25519 ssb [S] 構成で、[S] サブキーの keygrip を正しく選択し cached=`1` を返すことを確認していた(2026-09-28 に Arch Linux の同構成でも再確認。2026-10-05 にスクリプト化した版でも同じ構成で `cached=1` を確認)。当時のスクリプトは、keygrip が空になると agent に問い合わせる前に終了コード 2 で止まり(空の keygrip で照会すると全 KEYINFO 行にマッチしてしまうため。PR #625 のレビュー指摘)、[E] が先に並ぶ鍵構成での誤判定は同梱テストが回帰として確かめていた。今のテスト `tests/gpg_cache_check_test.sh` は、keygrip と KEYINFO のケースを持たず、試しの署名の成否と終了コードの契約を確かめる。

2026-11-14 には、keygrip を正しく選んでいても判定がずれる事例が起きた(#814)。機械の再起動の後、ユーザーが SSH の認証でパスフレーズを入れた状態で、スクリプトは `cached=0` を返し続けたが、`gpg --batch --pinentry-mode error --clearsign` による試しの署名は終了コード 0 で通った。gpg-agent の KEYINFO 行では、cached の列が `1` だったのは `[A]`(認証用)サブキーだけで、`[S]` サブキーの列は `-` のままだった。`[S]` の列が `-` のまま署名が通る理由は確かめていない(同じパスフレーズを持つ別の鍵のキャッシュを gpg-agent が試している、という推測は未検証である)。この事例で、司令塔はユーザーに不要なキャッシュの温めを 1 回頼んだ。KEYINFO の列は署名の可否を表す保証が無いので、スクリプトは判定を、pinentry を出さない設定の試しの署名に変えた(手順4)。awk を都度手書きせず、手順4の `bash ~/.claude/skills/wt/gpg_cache_check.sh` を使う。

### pane-id は非永続
pane-id はセッション中に compact されうる非永続 ID(詳細は `.config/claude/skills/herdr/SKILL.md` 参照)。

### wait の即時解決
gotcha(実機確認済み): `herdr agent wait` は対象が既に指定ステータスだと即座に解決する。作業者がまだ `working` に遷移していない段階で `idle` 待ちを仕掛けると、起動直後の未初期化状態を完了と誤検知しかねない。

### herdr agent wait の done 受理(0.7.5)
`done` は「人間がまだ見ていない完了」を表す UI 向けの状態。かつては `herdr agent wait` に `done` を渡すとエラーになっていた(実機確認済みのエラーメッセージ: `done is a UI attention state; use idle for CLI agent completion waits`)。herdr 0.7.5 では `--status` オプション自体が廃止されて `--until <STATUS>`(繰り返し指定可)に変わり、`done` も `--until done` および `--until` 省略時のデフォルトの両方で受理されるようになった(2026-07-30、#520 で実機確認)。手順5(2)は `idle` / `done` / `blocked` のいずれかにマッチするデフォルト待ちを前提にしている。

### 旧 agent wait 構文の移行漏れが「blocked 誤判定」として表面化した
2026-07-30、#520 の運用で `--status blocked` / `--status idle` を2本バックグラウンドで張る旧構文のまま監視を仕掛けたところ、`--status` が `unknown option` で即座に両方とも失敗終了し、`wait -n` がその即死を「先に終了した方」として即解決、`kill -0` 判別ロジックが `FIRED_STATUS=blocked` と誤判定した。作業者自体は新構文で正常に稼働していたため、監視側だけが空振りして誤った状態を報告するという紛らわしい形で表面化した。CLI 側の破壊的変更を SOP が追随できていないことの検知パターンとして記録しておく — 監視が異常終了せず不自然に即決着した場合は、CLI のオプション互換性を疑う。

### BLOCKED は複合ステータス
2026-07-05 の運用で、PR #348/#350 の `mergeStateStatus: BLOCKED` を「CI待ち」と解釈し、監視スクリプトが90分待機した(#355)。実際のブロック要因は Copilot レビューの未解決 conversation で、このリポジトリのブランチ保護では conversation 未解決はマージ不可。`BLOCKED` は CI実行中と conversation 未解決を区別できない複合ステータスのため、検知時は必ず GraphQL で reviewThreads の未解決数を確認する。

### push 直後の CLEAN は仮 CLEAN
「`mergeStateStatus=CLEAN` を確認 → `gh pr merge` 実行」の間に Copilot の自動レビューが非同期で着弾し、「base branch policy prohibits the merge」(conversation 未解決)でマージが拒否される TOCTOU(Time-of-check to time-of-use)が繰り返し発生している。共通パターンは、(1) 新コミット push または `gh pr update-branch` → (2) required checks 通過で `CLEAN` を確認 → (3) この時点で Copilot の(再)レビューはまだ実行中(push から着弾まで1〜2分の遅延がある)→ (4) マージ実行が policy 拒否 → (5) 再取得すると `BLOCKED` かつ未解決 reviewThreads が増えている、というもの。

- 2026-07-08、PR #384 と PR #387 で同日2回発生(#388)。PR #387 では「CLEAN 確認後に15秒待って reviewThreads を再チェック」を試したが、レビュー着弾がそれより遅く防げなかった
- 2026-08-01、PR #540 / #541 で PR 作成直後に `CLEAN`・未解決 thread 0件を確認してマージしたところ policy 拒否、再取得で `BLOCKED` + Copilot の未解決 thread 各1件が判明した(#542)

教訓: push から数分以内の `CLEAN` は「レビュー未着弾の仮 CLEAN」でありうる。`CLEAN` は判定時点のスナップショットにすぎないため、マージ直前に再取得し、push から十分(2分以上)待ってから reviewThreads を最終チェックする。policy 拒否はエラーではなく「conversation が割り込んだ」シグナルとして扱う(手順6 の Constraints 参照)。

### SendMessage は司令塔に届かない(構造的理由)
2026-07-04、copilot-quorum #303 の作業者が完了報告のため `SendMessage` を試行し、`You are the main conversation` エラーで失敗した(#341)。Claude Code のセッション間に直接チャネルはなく、作業者は自セッションの main のため司令塔という宛先が存在しない。上り報告は `SendMessage` ではなく、会話内テキスト出力(司令塔が `herdr agent read` で回収するプル型)と、herdr 経由の push(手順5「(3) 上り=内容」参照)の組み合わせで行う。

herdr が使えない環境(worktree だけで完結させたい等)では、作業者が report ファイルをスクラッチパッドに書き、司令塔が Monitor 等でポーリングするファイルベースのフォールバックも考えられる(#341 案C)。ただしポーリングコストがあり、herdr が使える環境では手順5「(3) 上り=内容」の下位互換にとどまるため、標準経路には採用していない。

### 相談待ち idle と完了 idle の判別
作業者は【相談】送信後も司令塔からの回答を待つ間 `idle` に遷移するため、`herdr agent wait` の `idle` 発火だけでは完了と断定できない(#394)。判別・応答の手順は手順5「(2) 上り=イベント」の「相談 idle の判別」参照。

### sleep 主体フェーズで idle が完了前に一時発火する
2026-07-12 の copilot-quorum 運用(PR #321 の作業者)で、作業者が headless TUI の実機検証で `sleep 3`〜`sleep 20` を挟むポーリングをしていた間、`idle` 発火 → `herdr agent read` で確認すると spinner 稼働中(作業継続中)、というフラップが 2 回続き、都度 wait を仕掛け直した(#428)。ステータスは idle→done→working を行き来した。上記「相談待ち idle と完了 idle の判別」の二分岐だけだと、この作業途中の一時 `idle` を完了と誤認するリスクがある。`idle` 発火時の recent ログ確認では、【相談】の有無・完了報告の有無に加えて spinner の稼働と最終報告の有無も見て「作業続行中のフラップ」を判別し、`working` 遷移を待ってから wait を仕掛け直す(手順5「(2) 上り=イベント」の「相談 idle の判別」参照)。

### レビュー差し戻しラウンドによる worker context の逼迫
本業リポジトリの PR(2026-07-27)で、差し戻し2ラウンド後に worker が context 60% に到達し、ユーザーが先に検知した。差し戻しは元実装の全文脈を保持した worker に送るのが品質上望ましい一方、ラウンドごとに context は単調に増える。今の決まりでは、300,000 トークンを目安に「直接対応 or 引き継ぎ」へ切り替える(上記手順5(1) の Constraint。当時の目安は 50% だった。worker の窓が 400k になったので 30% に下げ(#865)、分母が変わって 30% の位置がずれたのでトークン数に直した(#875))。司令塔は worker のトークン数を、`herdr-ctx list` の対象の worker の行の `ctx_tokens` で、pane の幅に依存せず読める。値が信用できない場合と `herdr-ctx` が入っていない機械では、司令塔は `herdr agent get <agent-name>` で pane-id を引いてから `herdr pane read <pane-id> --source visible` を実行し、その末尾行のステータスラインで読む(手順5(1) の Constraint 参照)。ステータスラインは pane 幅が狭いと切り詰められて読めないことがある(詳細は次項「ステータスライン切り詰めで 💭 が読めない」参照)。

### ステータスライン切り詰めで 💭 が読めない
2026-07-31、上記の運用で `herdr pane read <pane-id> --source visible` の末尾ステータスラインが pane 幅で切り詰められ(`⚡ Sonnet 5  xhigh …` までで省略)、💭 の値が読めないケースが発生した(#529)。ステータスラインの表示順で 💭 が右寄りにあるため、pane が狭いと機械的に読めない。

調査の結果(実機確認済み)、herdr CLI に pane 幅非依存で context 使用率を取得できる経路は見つからなかった:
- `herdr agent get <agent-name>` の JSON 出力(`agent`/`agent_status`/`cwd`/`pane_id`/`workspace_id` 等) に context 使用率相当のフィールドは無い
- `herdr pane read <pane-id>` の `--source visible/recent/recent-unwrapped/detection` を総当たりしても、`recent-unwrapped`(改行の折り返し解除)や `--raw`、`--format text/ansi` を組み合わせても 💭 の省略記号(`…`)は変わらない。Claude Code 側の TUI がステータスラインを pane の列数に応じて描画時点で切り詰めており、pane 幅そのものを変えない限り herdr 側の出力オプションでは回避できない
- `herdr api snapshot` にはペイン分割レイアウトの `ratio`(split の分割比率であり context 使用率とは無関係)はあるが、context/token/usage 相当のフィールドは無い
- `herdr agent explain` は working/idle 等の検知根拠のみ、`herdr pane process-info` は前面プロセスの argv/cwd のみで、いずれも context 情報は含まない

herdr の CLI に経路が無いことは、今も変わらない。ただし、2026-11-05 にマージした PR #788 で足した計器 `herdr-ctx` を使えば、司令塔は使用率を pane の幅に依存せず読める。`herdr-ctx` は、Claude Code の statusline が pane ごとに書く sidecar(`~/.herdr/ctx/panes/` の JSON)を `herdr agent list` の出力と pane id で結合する。司令塔は worker の使用率を `herdr-ctx list` で読み(手順5(1) の Constraint)、自分の使用率をターンの最初は hook が足す `context n%` の行で読み、ターンの途中は `herdr-ctx self` を自分で実行して読む(手順9)。司令塔がステータスラインを読むのは、`herdr-ctx` が入っていない機械と `herdr-ctx list` の値が信用できない場合に限る。そこでも切り詰められて読めない場合、司令塔は従来どおり保守的に (a) 直接対応 または (b) 引き継ぎ 側へ倒す。pane を広げれば読める可能性はあるが、他 worker の pane レイアウトを都合で変更するのは対話プロトコル上望ましくないため、標準手順としては採用しない。

2026-11-14 の PR #806 の運用で、司令塔が差し戻しを送る前に worker の pane を読むと、pane の幅が狭く、ステータスラインは使用率の手前で切れていた。古い手順書どおりなら、司令塔は使用率を読めないものとして扱い、差し戻しをやめて直接対応か引き継ぎに倒す場面だった。司令塔は代わりに `herdr-ctx list` で worker の行を読み、`pct` が 20、`stale` が false、`session_match` が true であることを確かめてから差し戻しを送った。worker は使用率 22% で作業を終えた(#808)。

### commander-<repo名> の名前衝突
同リポジトリの過去セッション pane が名前を保持していると `herdr agent rename` が
`agent_name_taken` で失敗する。他 pane の rename は禁止(MUST NOT)のため、
`commander_rename.sh`(手順3「司令塔の自己命名」)は `commander-<repo名>-2`、`-3`…の数字サフィックスで空いている名前まで試して自分を命名する(タスク由来の意味サフィックスは `--suffix <語>`)。
司令塔は、**作業指示プロンプト内の宛先(【相談】【報告】の push 2箇所と、相談の無応答フォールバックの `herdr agent get` の計3箇所)も、スクリプトが出した名前に揃える**こと。
サフィックス付き名でも上り報告プロトコルはそのまま機能する(実機確認済み)。
名前を保持している pane が今も動いている別の司令塔なら、`/wtload` は「別の司令塔が動いている」の注意を出す。

3件の実例で再発しており、衝突は1回きりの偶発事象ではなく再発する運用パターンであることを示す:
- 2026-07-12 copilot-quorum: `commander-copilot-quorum` → `-2`
- 2026-07-18 dotfiles: `commander-dotfiles` → `-2` → `-3`(サフィックスが2つ埋まっている状態での発生)
- 2026-07-20 dotfiles: `commander-dotfiles` → 意味サフィックス `-dpp`。このケースでは保持者(pane `w3C:p2`)が過去セッションの残骸ではなく、**同リポジトリで別タスクを進行中の同時稼働 live セッション**だったことが判明した。この種の衝突は正当な同時運用が原因のため、stale 名の掃除では解決せず、サフィックス命名規定そのものが本質的な対応になる(意味サフィックスは複数司令塔が並行稼働時にどれがどれか識別しやすい利点がある)

### 非ASCII・不可視文字(PUA グリフ等)をファイルに書く場合
Nerd Font の PUA グリフ等をツール呼び出しで直接タイプすると、バイト列が消失して空文字列になったり、意図せず `\uXXXX` テキストに化けたりする(不可視文字はエディタ・diff・レビューUIのどこでも見えず、目視でのミス検出ができない構造的な罠 — #363、PR #366)。該当する書き込みは以下の手順で行う: JSON ファイルへは、コードポイントが BMP 内(U+FFFF 以下)なら `\uXXXX` エスケープをリテラル ASCII 文字列として書いてよいが、U+10000 以上(サロゲートペアが必要。Nerd Fonts 由来の記号で頻出、例: `U+F0A1E`)では `\uXXXX` 単体では表現できず手順が破綻するため、`python3 -c "import json; print(json.dumps('<文字>', ensure_ascii=True))"` 等でサロゲートペアのエスケープを機械生成して貼る。JSON 以外のファイルは Python の `chr()` でコードポイントから機械的に文字列を組み立ててファイル I/O で書き込む。書き込み後は、native・WSL・Docker のどの環境にも在る coreutils の `od -An -tx1 <ファイル>` で hex dump を取り、期待するバイト列と機械的に照合する(目視確認は禁止。`xxd` は vim のパッケージに含まれるため、無い機械がある)。例として、`python3 -c "import sys; sys.stdout.write(chr(0xE0B0) + chr(0xF0A1E))" > out.txt` で U+E0B0(BMP の PUA)と U+F0A1E を書いた後に `od -An -tx1 out.txt` を実行すると、`ee 82 b0 f3 b0 a8 9e` と出力される。先頭の 3 バイト `ee 82 b0` が U+E0B0 の UTF-8 であり、続く 4 バイト `f3 b0 a8 9e` が U+F0A1E の UTF-8 である。コードポイントの正典は `ryanoasis/nerd-fonts` リポジトリの `glyphnames.json`。

### push 直後の `gh pr checks --watch` が即失敗する
2026-09-23、業務リポジトリ A の並行 worktree 運用(PR #179 / #180)で、force-push・push の直後に仕掛けた `gh pr checks <n> --watch` が「no checks reported」で exit 1 になり、CI 監視が空振りした(worker 2 体で同時に発生)。GitHub 側の check 登録に数秒〜十数秒のラグがあるため。対処は「15〜20 秒待ってから再実行」で、失敗扱いにしない。`sleep N && gh pr checks` に逃げるとハーネスに blocked されうるので、待ちは run_in_background の watch の再武装で行う。

今の標準の待ち受けは、`bash ~/.claude/skills/wt/ci_wait.sh <PR番号>` を run_in_background で呼び、stdout の最後の 1 行(`result=…`)と終了コードで成否を読む形である(手順4のテンプレートの `## 制約` の CI 待ちの行と同じ形。#876)。`ci_wait.sh` は check が登録されるまで待ってから結果の行を出すので、上の空振りは起きない。この節の対処(15〜20 秒待って watch を再武装する)は、`ci_wait.sh` が使えないとき(終了コード 2 で動けないときなど)の手順である。その場合、`gh pr checks` の exit code 8 は「pending あり」で、失敗ではない。

### dynamic workflow のオプトインキーワードが作業指示経由で誤発火する
Claude Code は、ユーザープロンプト中に `ultra` と `code` を連結した1語のキーワードを見つけると、multi-agent orchestration(dynamic workflow)へのオプトインとして扱う(Claude Code 2.1.160 で旧キーワードから改名)。作業指示プロンプト経由で worker に渡った文字列も「ユーザープロンプト」として発火するため、worker が意図しない「Run a dynamic workflow?」ダイアログで `blocked` になる。2026-07-24、claude:effort のこのキーワード対応(#487 / PR #488)を委任した際に実発生し、worker は司令塔の介入指示で workflow を辞退して逐次実装に切り替えた(成果物への影響なし、#489)。司令塔は代理承認できない(手順4)ため、発火のたびに人間へのエスカレーションが必要になる。

教訓:
- 作業指示プロンプトにこのキーワードを連結形のまま書かない。「`ultra` と `code` を連結したキーワード」のように分割して書くか、「dynamic workflow のオプトインキーワード(#489 参照)」のように間接表記する。キーワード自体を扱うタスクでも同様で、コミットメッセージ・PR タイトル・PR 本文にも連結形を書かないよう作業指示に明記する
- この SOP 自体もスキル起動時にセッションへ読み込まれるため、SKILL.md に連結形を書くと /wt を使うたびに誤発火しうる。この節も含め、SOP への追記では連結形を使わない
- 発火した場合の標準対処: `herdr agent read` でダイアログ表示を確認し、人間の判断で辞退(No)する場合は `herdr pane send-keys <pane-id> 3` でダイアログを辞退してから、逐次実装で進める旨の補足指示を送る(送信手順は手順5(1) の標準手順に従う)

### 同一ファイルを 2 worker で区画分けして並列編集した(merge-tree で事前確認)
2026-09-28 の docs 掃除(司令塔が 6 worker を並行運用したセッション)で、この SKILL.md への SOP 追記が 13 件たまり、1 worker に全部を任せると context が逼迫する状況になった。司令塔は追記を 2 worker に区画分けし、#623 が 5 件(手順 6 の仮 CLEAN 対処と、headless nvim 検証・キーワード誤発火の Troubleshooting)、#625 が 8 件(起動・対話プロトコル周りの運用知見)を並列に消化した。司令塔は各 worker の作業指示で挿入位置を既存見出しの直後として指定し、相手の区画を編集禁止区画として列挙した。両 PR が出た時点で、司令塔は `git merge-tree --write-tree --merge-base <base> origin/<A> origin/<B>` で clean merge を事前に確認した。先着の #623 をマージしたあと、後着の #625 は `gh pr update-branch` で main を取り込み、コンフリクトなしで通ってそのままマージできた。

副作用として、手順 4「作業指示プロンプトのテンプレート」への注意書き(headless nvim 検証の代替手順とキーワード回避)はどちらの worker の区画にも属さなかったため、2 つの PR には入れず、別 Issue の #629 に切り出して次の PR に回した。この手順は手順 4「同一ファイルの並列編集(区画分け)」に還流した(#631)。

### worktree に残った index.lock で git commit が失敗する
2026-12-04 に、/wt が払い出した worker 1 体の `git commit` が、worktree の `index.lock` が残っていたので終了コード 128 で失敗した(1 回。#887)。`index.lock` は 0 バイトで、作られた時刻は worker の起動より前だった。同じ worktree で前任の worker が動いていた時間帯だが、作った主は分かっていない。worktree では、`index.lock` は worktree ごとの git のディレクトリ(`.git/worktrees/<名前>/index.lock`)に置かれる。

worker は、`index.lock` を消す前に、次の 3 つを確かめる。

1. `git rev-parse --git-path index.lock` で、この worktree の `index.lock` のパスを引く。worktree の中で実行すると、`.git/worktrees/<名前>/index.lock` の絶対パスが返る。
2. この worktree の index を使いうる git のプロセスが無いことを確かめる。`pgrep -a git` はコマンドラインしか出さず、cwd も環境変数も出さない。ほかの worktree で動く git も一覧に混ざるので、出力を読むだけでは判断できない。そこで、プロセスごとに、cwd(`/proc/<PID>/cwd`)・引数(`/proc/<PID>/cmdline`)・環境変数(`/proc/<PID>/environ` の `GIT_INDEX_FILE`・`GIT_DIR`・`GIT_WORK_TREE`)を読み、この worktree のルートか、この worktree の git のディレクトリのパスを含むかを比べる。cwd が別でも、`git -C <worktree>` や `--git-dir`、`GIT_INDEX_FILE` で、この worktree の index を使う git がありうるためである。プロセスは止めない。

   ```bash
   wt_root=$(git rev-parse --show-toplevel)
   git_dir=$(git rev-parse --absolute-git-dir)
   for pid in $(pgrep -x git); do
     cwd=$(readlink "/proc/$pid/cwd" 2>/dev/null) &&
       args=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null) &&
       envs=$(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null) || {
       [ -d "/proc/$pid" ] && echo "確かめられない: $pid"
       continue
     }
     envs=$(printf '%s\n' "$envs" | grep -E '^GIT_(INDEX_FILE|DIR|WORK_TREE)=' || true)
     case "$cwd $args $envs" in
       *"$wt_root"*|*"$git_dir"*) echo "関係がある: $pid cwd=$cwd args=$args" ;;
     esac
   done
   ```

   ループが出す行は 2 種類である。「関係がある」は、この worktree の index を使いうる git が動いていることを示す。「確かめられない」は、プロセスが在るのに cwd・引数・環境変数のどれかを読めなかった(ほかのユーザーの git など)ことを示す。読もうとした時点で終わっていたプロセスは、何も出さない。照合はパスの文字列を含むかどうかだけで行い、相対パス・シンボリックリンク・`GIT_COMMON_DIR` は解釈しない。解釈しない分の取りこぼしは、手順 3 で受ける。

3. `index.lock` の時刻が、自分のセッションの起動より前であることを確かめる。自分より後に作られた `index.lock` は、自分か、今動いている誰かが作ったものだからである。Claude Code は、自分のプロセスの PID を環境変数 `CLAUDE_PID` で子のシェルに渡す(この環境で、祖先の `claude` プロセスの PID と一致することを確かめた)。起動の時刻は、今の時刻から、そのプロセスの経過秒(`ps -o etimes=`)を引いて求める。`CLAUDE_PID` が無いなど、時刻を読めないときは、「消さずに相談」の側に倒れる。

   ```bash
   lock=$(git rev-parse --git-path index.lock)
   started=$(( $(date +%s) - $(ps -o etimes= -p "${CLAUDE_PID:?}") ))
   if [ "$(stat -c '%Y' "$lock")" -lt "$started" ]; then
     echo "起動より前に作られた: 時刻の守りを満たす"
   else
     echo "起動より後に作られたか、時刻を読めない: 消さずに相談する"
   fi
   ```

worker が `index.lock` を消してよいのは、手順 2 のループが何も出さず、かつ手順 3 が「時刻の守りを満たす」を出したときだけである。ループが 1 行でも出したとき(関係がある・確かめられない、のどちらでも)と、時刻の守りを満たさないときは、`index.lock` を消さず、「## 相談」の手順で司令塔に知らせる。消すときは、消す前に `stat -c '%y %s' <手順 1 のパス>` でファイルの時刻と大きさを読み、消したことと、その時刻と大きさを、最終報告の「指示外の気づき」に書く。
