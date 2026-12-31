# /wt の決まりの全文(縮める前)

このファイルは、`/wt` の本体(`SKILL.md`)の決まりを縮める前の全文で、決まりごとの理由・実測・事故の経緯の記録である。本体の決まりの末尾の `[W-nnn]` は、このファイルの行頭の同じ番号に対応し、決まりの正は本体である(W-069・W-076・W-118 は、縮めるときに本体の側で、移した先の置き場に合わせて中身を直した)。ただし、W-069・W-070 は `references/thresholds.md` に、W-071〜W-077 は `references/parallel_edit.md` に、W-113〜W-116 は `templates/verdict.md` に、W-117〜W-120 は `references/self_update.md` に、本体の文のまま移した。W-133〜W-142 は、足したときから `references/quorum.md` に置いた。これらの番号は本体の発火の決まりに残り、決まりの正は移した先の文である。廃止した番号(W-020・W-081)は、番号を詰めずに行を残し、代わりの決まりの番号を書いた(#947)。番号の無い「指示書と申し送りを file:line で書く」の本文は、`templates/worker-brief.md` の前書きに移した(#931)。司令塔は、決まりの理由を確かめたいとき、決まりを変えるとき、本体の決まりだけでは場面に当てはめられないときに、同じ番号の行を読む。本文の中の「下記」「上記」「手順4」などは縮める前の本体の中の位置を指し、「Troubleshooting「…」」は `~/.claude/skills/wt/references/troubleshooting.md` の同じ見出しを指す。

## Steps

### 1. リポジトリの確認

**Constraints:**
- [W-001] **MUST**: `git rev-parse --show-toplevel` でリポジトリルートを確認する
- [W-002] **MUST**: git リポジトリでない場合は中断してユーザーに知らせる

### 2. ブランチ名の生成

ユーザーの入力からブランチ名を生成する。

**Constraints:**
- [W-003] **MUST**: conventional commit message のような形式で生成する(`feat/` `fix/` `chore/` `ci/` `docs/` などの type を prefix にする)
- [W-004] **SHOULD**: prefix 以降は英語の snake_case で、単語 2〜4 個を目安に簡潔に
- [W-005] **SHOULD**: 迷ったら `feat/` か `fix/` に寄せる
- [W-006] **MUST**: 生成したブランチ名が既存ブランチと重複していないか `git branch --list <name>` で確認する
- [W-007] **MUST**: 重複する場合は接尾辞を変えて再生成する

### 3. worktree + workspace の作成

#### 司令塔の起動

```fish
claude
```

自動の要約の窓の決まり方と実測の表、採らなかった案は、`~/.claude/skills/wt/references/rationale.md` の「司令塔の起動」にある。

**Constraints:**
- [W-008] **MUST**: 司令塔は、`--autocompact` を付けずに素の `claude` で起動する。`--model`・`-c` などの引数は付けてよい。`/wtload` は、司令塔のセッションの起動の引数と配備されたユーザー設定を読み、窓が 1M でないと分かったときは「窓が 1M でない」の注意を、1M かを決められないとき(ユーザー設定に値が無い、`modelSettings` に 1M より小さい値が在る、など)は「窓が 1M かを確かめられない」の注意を、1 行出す(`/wtload` の SKILL.md の「窓の確かめ方と、確かめられないこと」参照)
- [W-009] **MUST NOT**: 環境変数 `CLAUDE_CODE_AUTO_COMPACT_WINDOW` をシェルに export しない。この変数は起動のフラグと設定より優先される(2026-12-03 に `--autocompact 1M` と `CLAUDE_CODE_AUTO_COMPACT_WINDOW=500000` を両方渡して、窓が 500k になることを確かめた)。pane が環境を引き継ぐと、司令塔と worker の窓が同じ値になる

#### 司令塔の自己命名

worktree を作成する前に、司令塔自身に安定した名前を付ける。`herdr-ctx` は名前が `commander-` で始まるエージェントに context の助言と通知を出し、`/wtload` と `/wtclean` は同じプロジェクトの別の司令塔を名前で見つけ、決定者は名前で司令塔の pane を見分けるため。作業者の上り報告(手順5「(3) 上り=内容」参照)は、#947 から郵便受け `commander-<project>` に入り、この名前を宛先にしない(切り替えの前の作業指示で動いている作業者は、まだこの名前あてに push を送ってくることがある)。名前の規則は同梱スクリプト `commander_rename.sh` に閉じ込めてある。`/wtload` も最初に同じスクリプトを呼ぶので、規則を直す場所は 1 か所である(#842)。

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
- [W-010] **MUST**: 名前の付け直しは、このスクリプトで行う。司令塔は `herdr agent rename` を手で打たない。規則を変えるときは、スクリプトとこの説明を一緒に直す(`/wtload` は、このスクリプトの実行を前の司令塔のセッションの目印にも使う。コマンドの字面は `wtload` のテストが守る)
- [W-011] **MUST**: `$HERDR_PANE_ID` は herdr が各ペインのシェルに注入する環境変数で、司令塔自身の pane を自己識別する(実機確認済み)
- [W-012] **MUST**: スクリプトは、名前の元を `commander-<repo名>`(`git rev-parse --show-toplevel` の basename)にする。複数リポジトリで司令塔が並行稼働しても衝突しない
- [W-013] **MUST**: スクリプトは、`<repo名>` を herdr が受け付ける形に直してから使う(#857)。herdr が受け付ける名前は、先頭が英小文字で、英小文字・数字・`-`・`_` だけから成る 1〜32 文字である。スクリプトは英大文字を小文字にし、herdr が断るほかの字を `-` に置き換え、両端の `-` を落とす(例: `My-Repo` → `commander-my-repo`、`foo.nvim` → `commander-foo-nvim`)。この文書の `commander-<repo名>` は、どれもこの直した後の名前を指す
- [W-014] **MUST**: `<repo名>` は 19 文字までである(`commander-<repo名>-20` が 32 文字に収まる長さ)。直した後の名前がそれより長いとき、スクリプトは 14 文字で切り、`-` と、元の basename のチェックサムの 16 進 4 桁を付ける(例: `terraform-aws-modules-foo` → `commander-terraform-aws-` + 4 桁)。頭が同じ長い名前のリポジトリ同士が、同じ名前にならないためである。司令塔は名前を自分で組み立てず、スクリプトの出力(名前の元だけが要るときは `--base`)を使う
- [W-015] **MUST**: 自分の pane が、切る前の名前(`commander-` + 切っていない 20〜22 文字の `<repo名>`)を既に持っているとき、スクリプトは付け直さずにその名前を出す。この名前は #857 より前に herdr が受け付けていた名前で、前のセッションの worker がその名前あてに push を送ってくることがあるためである。名前の無い pane には、切った名前を付ける
- [W-016] **MUST**: `--suffix <語>` の語に使える字は、英小文字・数字・`_`・`-` だけである。`commander-<repo名>-<語>-20` が 32 文字に収まらない語は、スクリプトが終了コード 64 で断り、付けられる文字数を stderr に出す
- [W-017] **MUST**: 司令塔は、`/wt` を始めるたびにスクリプトを呼ぶ。スクリプトは、自分の pane が既に `commander-<repo名>` か `commander-<repo名>-` で始まる名前を持っていれば、付け直さずにその名前を出す。前のセッションの worker が、その名前あてに push を送ってくることがあるためである。同じセッションで `/wtload` と `/wt` の両方が呼んでも、名前は変わらない
- [W-018] **MUST**: 自分の pane がまだ名前を持っていなければ、スクリプトは `commander-<repo名>`、`commander-<repo名>-2`、`-3`…の順に `herdr agent rename "$HERDR_PANE_ID" <名前>` を試し、`agent_name_taken` で断られなかった最初の名前を採る。rename は herdr デーモン再起動・セッション終了を跨いで pane に名前が残るため、過去セッションの pane が同名を保持していることがある(実例3件: #427)。`agent_name_taken` 以外の失敗では、スクリプトは次の候補を試さずに終了コード 1 で止まる
- [W-019] **MAY**: 同一リポジトリで複数司令塔が同時稼働している場合、どの司令塔か人間が識別しやすいように、タスク由来の意味サフィックスを `--suffix <語>` で付けてよい(例: `--suffix dpp` で `commander-dotfiles-dpp`。取られていれば `commander-dotfiles-dpp-2`…)。要件はユニークであることのみ
- [W-020] 廃止(#947)。代わりの決まりは W-128。worker の【相談】【報告】は郵便受けに入り、宛先は `claude_mail.sh` が worker の居るリポジトリから求めるので、作業指示に司令塔の名前を埋めない(廃止の前の決まり: サフィックス付き名を採用した場合、作業指示の司令塔宛先 3 箇所を、スクリプトが出した名前に統一する)
- [W-021] **MUST**: 終了コード 1 のときは、名前を持っている古い pane を閉じるかを利用者に相談する。終了コード 2 で herdr の外と出たときは、herdr の pane の中で呼び直す
- [W-022] **MUST NOT**: 名前を付けるのは司令塔自身(`$HERDR_PANE_ID`)の pane だけである。スクリプトも自分の pane だけを rename する。作業者や他ペインの名前を司令塔側から書き換えない

```bash
herdr worktree create --cwd <repo-root> --branch <branch-name> --base main --focus
```

**Constraints:**
- [W-023] **MUST**: worktree 作成前に `git fetch origin && git merge --ff-only origin/main` でローカル main を最新化する(特にマージ直後に続けて次の worktree を切る連続運用で必須。詳細: `/wtclean` Troubleshooting「git branch -d の not yet merged to HEAD 警告」参照)
- [W-024] **MUST**: ベースブランチはデフォルト `main`。ユーザーが入力内で別のベースを指定した場合はそれに従う
- [W-025] **MUST**: 作成結果(worktree のパス、workspace ID)をユーザーに報告する
- [W-026] **MUST**: 応答 JSON の `result.root_pane.pane_id`(worktree 専用 workspace のルート pane)を控えておく。手順4でエージェント用 pane を割る際の split 元として使う

#### worktree の準備

worktree 作成直後に以下を行う:

**Constraints:**
- [W-027] **MUST**: worktree 内の全部の `.mise.toml` を trust する: `find <worktree-path> -name .mise.toml -not -path '*/node_modules/*' -not -path '*/target/*' -exec mise trust {} \;`(ルートだけを trust しても、子ディレクトリ(`backend/`・`frontend/` など)の `.mise.toml` は未信頼のまま残る。`.mise.local.toml` や `mise.toml` も拾うなら `-name '*mise*.toml'` にする。詳細: Troubleshooting「mise trust 忘れ」参照)
- [W-028] **MUST**: allowlist を配置する: `mkdir -p <worktree-path>/.claude && cp ~/.claude/templates/wt-settings.local.json <worktree-path>/.claude/settings.local.json`
  - コピー元は `<repo-root>/.config/claude/templates/...` ではなく `~/.claude/templates/...` を使う。`<repo-root>` は `/wt` を呼び出した対象リポジトリ次第で変わり、dotfiles 以外のリポジトリではこのテンプレートを含まないため
  - `~/.claude` への反映は home-manager 経由(`home.nix` の `home.file ".claude".source = ./.config/claude`)で、`mise run nix:switch` 実行時に `/nix/store` スナップショットへの per-file symlink が生成される方式。テンプレートを追加・変更したら `mise run nix:switch` を実行しないと `~/.claude/templates/` に反映されない(詳細: Troubleshooting「allowlist テンプレートの cp 失敗」参照)
  - 定型で安全な操作(`git`・`gh`・`mise`・`herdr` の一部サブコマンド、司令塔がタスク指示を置く作業記憶 `~/Documents/Obsidian/AgentMemory/workbench/` の読み書き、vault が無い機械でタスク指示を置くスクラッチパッドの読み取り)を宣言的に許可し、作業者の permission 往復(A類)を設計で消す。詳細は allowlist テンプレート本体を参照

### 4. エージェントの起動(任意)

タスク内容が具体的な場合、新しい workspace でエージェントを起動してタスクを渡す。

#### 指示書の材料集め(Explore)のモデル

作業指示プロンプトの「## 背景」に載せる事実(関連ファイル・行番号・既存の契約・テスト基盤)を Explore サブエージェントに集めさせる場合の指針:

**Constraints:**
- [W-029] **SHOULD**: Explore の `model` は `opus` を既定にする。実装制約(置き場・鍵の材料・テスト基盤の `cfg(test)` 制約・docs のドリフト)まで洗い出したいときだけ `fable` にする(所要とトークンは 2〜3 倍、md ファイルの行番号がずれる癖がある。ズレ幅はまちまちで、2026-09-27 の比較では 5 件中 4 件が 1〜3 行、1 件は 9 行だった)
- [W-030] **SHOULD**: 報告の長さは「5,000 字程度」のような目安ではなく、数えられる制約(引用 N 本まで・1 節 M 行まで)で書く(2026-09-27 の比較では 3 モデルとも目安を守らなかった)
- [W-031] **MUST**: Explore の報告の行番号は司令塔が `sed -n` / `grep -n` で標本検査してから指示書に写す(モデルに依らず md の行番号はずれうる)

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
- [W-032] **MUST**: 確認は同梱スクリプト `gpg_cache_check.sh` で行い、司令塔が手書きのワンライナーで判定しない。判定の手順をスクリプトに閉じ込めておけば、手順を直すときに直す場所が 1 か所で済む。以前は SKILL.md の本文に awk を書いていたが、Claude Code は skill を引数つきで呼ぶと、本文にある位置引数の形(ドル記号と数字)を引数の語に置き換えるため、本文の awk は呼び方次第で壊れた(#666)。スクリプトのファイルは置き換えの対象にならない
- [W-033] **MUST**: スクリプトは次の手順で判定する: `git config user.signingkey` で署名鍵を取得し、`gpg --batch --pinentry-mode error --clearsign -u <署名鍵> -o /dev/null` を 1 回実行する(標準入力には短い固定の文字列を渡す)。`--pinentry-mode error` は、パスフレーズが要るときに尋ねずに失敗させるので、成否が「pinentry を出せない worker pane で署名が通るか」と一致する。試しの署名は `timeout` で区切り(既定 10 秒。環境変数 `GPG_CACHE_CHECK_TIMEOUT` で、0 より大きい整数か小数の秒数に変えられる。`0` や `--help` のような値を渡すと、`timeout` が期限なしになったり gpg を実行せずに成功したりするので、スクリプトはそれ以外の値を終了コード 2 で拒む)、出力は `/dev/null` に捨てるので、ファイルは残らず、鍵束と gpg-agent の設定も変わらない。手順を変えるときはスクリプトとこの説明を一緒に直す
- [W-034] **MUST**: 以前の判定(gpg-agent の KEYINFO 行のうち `[S]` サブキーの cached の列を読む方式)には戻さない。2026-11-14 の実測で、その列が `-` のまま試しの署名が通り、判定が署名の可否とずれた(#814。経緯は Troubleshooting「keygrip 特定の awk が [E] サブキーを拾ってキャッシュを誤判定する」)
- [W-035] **MUST**: 終了コード 2 を受けたら、キャッシュの有無を推測せず、stderr の理由(`user.signingkey` 未設定・gpg が PATH に無い・時間切れなど)を添えて、署名できるかを確かめられなかったとユーザーに報告する。時間切れは gpg-agent が応答していないことを表しうるので、`cached=0` とは別に扱う
- [W-036] **SHOULD**: 冷えている(`cached=0`)場合、ユーザーに1回署名(`echo test | gpg --clearsign -o /dev/null`)によるキャッシュ温めを依頼する
- [W-037] **MAY**: 温めは委任と並行に進めてよいが、worker がコミットに到達する前に温まっているのが望ましい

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
- [W-038] **MUST**: `kind` は `brief`(指示書)・`verdict`(判定表)・`report`(報告)・`memorial`(供養ログ)・`handoff`(HANDOFF.md の写し)のどれかにする。`index` は検問が書く一覧の専用で、司令塔は使わない
- [W-039] **MUST**: `unit` は、作業物が属する作業のブランチ名にする(指示書を書く時点では PR 番号がまだ無いため)。PR 番号で書く場合は `"#663"` のように引用符で囲む(囲まないと YAML が `#` から後ろをコメントとして読む)
- [W-040] **SHOULD**: 1 つの記憶に複数のリポジトリを束ねている場合は、`unit` にリポジトリの修飾子を付ける(`"owner/repo#663"`、`"owner/repo@feat/x"`)。修飾子を省いた `unit` は、検問が走っているリポジトリの単位として読まれる
- [W-041] **MUST**: ファイル名は `<YYYYMMDD>-<kind>-<ブランチ名の / と _ を - に置き換えたもの>.md` にする(例: `20261004-brief-feat-wtclose-close-gate.md`)。同じ日に同じ組み合わせがもう 1 つ要るときは `-2` を付ける
- [W-042] **MUST NOT**: 作った後で別のフォルダへ移さない。メモリや起動プロンプトが絶対パスで参照する
- [W-043] **MUST**: 次のセッションでも読む作業物は、状態ファイル・セッションノート・メモリのどれかからリンクする。どこからも辿れなくなって 14 日を過ぎた作業物は、締めの検問が忘れる候補として一覧に出す(消すのはユーザーの OK の後)
- [W-044] **MUST**: `--where` が失敗する環境(vault が無い機械)では、従来どおり司令塔自身のスクラッチパッドディレクトリに置く

#### pane の用意とエージェント起動

司令塔は、pane の用意とエージェント起動を分けて行う。エージェント起動はさらに、起動プロンプトを付けない `herdr agent start`(1 段目)と、名前宛ての `herdr agent prompt` による起動プロンプトの送達(2 段目)に分ける。herdr 0.9.1 では、起動プロンプトを引数に付けた `agent start` がタイムアウトし、worker に名前が付かないため(詳細: Troubleshooting「起動プロンプト付きの agent start が 0.9.1 でタイムアウトし worker に名前が付かない」参照)。まず worktree 専用 workspace のルート pane(手順3で控えた `result.root_pane.pane_id`)から下に pane を割り、作業指示は作業記憶(上記「作業物の置き場」参照)にファイルとして書く(長文プロンプトを直接 inline できない理由は下記 Constraints 参照):

```bash
herdr pane split --pane <root-pane-id> --direction down --cwd <worktree-path>
```

新しい pane-id は応答 JSON の `result.pane.pane_id` から取得する。同じ worktree の 2 人目からの担当では、司令塔は split 元を直前の担当の pane にし、割った後に、終わった担当を `worker_shelve.sh` で「終わった担当」用の tab へ移す(下記 Constraints の W-045 と W-143〜W-145)。続けて作業指示をファイルに書く:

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
```

指示書を書く Bash と、worker を起こす Bash を分けるのは、あいだに計画の審査が入るためである。司令塔は、`--no-quorum` が無ければ、ここで指示書を合議に流し(下記「計画の審査(合議)」)、指摘を受けて指示書を直すなら、worker が読む前に直す。その後、別の Bash で、起動プロンプトを付けずにエージェントを起動する(1 段目):

```bash
herdr agent start claude-<branch-name 由来のユニーク名> --kind claude --pane <new-pane-id> -- --model <model> --effort <effort> --permission-mode auto --autocompact 400k
```

1 段目が成功すると、`agent start` は終了コード 0 を返し、結果 JSON の `result.agent` に付けた名前(`name`)・`"agent_status":"idle"`・`"interactive_ready":true` が入る(2026-10-05 の実測では約 4.0 秒で戻った)。司令塔は、これと `herdr agent get <名前>` の成功で名前が登録されたことを確かめる。続けて司令塔は、手順5(1)の Constraints のとおり `herdr agent read` で、メニューが出ていないことと、入力欄に未送信のテキストが残っていないことを確かめる。そのうえで、起動プロンプトを名前宛ての `agent prompt` で渡す(2 段目):

```bash
herdr agent get claude-<branch-name 由来のユニーク名>
herdr agent read claude-<branch-name 由来のユニーク名> --source visible

herdr agent prompt claude-<branch-name 由来のユニーク名> "<作業記憶のディレクトリ>/<YYYYMMDD>-brief-<branch-slug>.md をあなた自身が読み(サブエージェントに委任しない)、その内容全体をあなたへの作業指示として忠実に実行してください。" --wait --until working --until blocked
```

2 段目の後、司令塔は手順5(1)の標準手順で `working` への遷移を確かめる。司令塔は `herdr agent get <名前>` で状態を読み、次のように分ける:
- `working` なら、司令塔は手順5(2)の `worker_wait.sh` を流す
- `blocked` なら、worker は承認待ちのメニューを出している。司令塔は Enter で追撃せず、下記 Constraints の blocked の項のとおりユーザーに知らせる
- どちらでもなければ、司令塔は `herdr agent read` でメニューが出ていないことを確かめたうえで、`herdr pane send-keys <pane-id> Enter` で追撃する(詳細: 手順5「(1) 下り=指示」の Constraints 参照)

**Constraints:**
- [W-045] **MUST**: pane の用意は `herdr pane split` で行う。split 元の `--pane` には、その worktree の 1 人目の担当では、手順3の `result.root_pane.pane_id`(worktree 専用 workspace のルート pane)を使う。同じ worktree の 2 人目からの担当(手順8の引き継ぎの後任と、前の担当が終わった後に続けて起こす担当)では、直前の担当の pane(`herdr agent get <直前の担当の名前>` の `result.agent.pane_id`)を使う。2 人目からもルートの pane から割る形にしないのは、前のセッションの司令塔が作った worktree では、後のセッションの司令塔がルートの pane の ID を持っておらず、ルートの pane が閉じられていることも在るためである(#1010)。直前の担当の pane が、名前が `done` で始まる tab に既に居るとき(割る前に移してしまったとき)は、司令塔はその pane を split 元にしない。次の担当の pane が「終わった担当」用の tab に出来るためである。そのときは、司令塔は `herdr tab list --workspace <workspace-id>` と `herdr pane list --workspace <workspace-id>` で、名前が `done` で始まらない tab に在る pane を選び、split 元にする(`<workspace-id>` は `herdr agent get` の `result.agent.workspace_id`)。司令塔自身の pane(`$HERDR_PANE_ID`)を split 元にすると、worker pane が司令塔の workspace 側に作られてしまい、worker を worktree 専用 workspace に置く設計(旧構文の `--workspace` 指定が担っていた部分)が壊れる
- [W-046] **MUST**: `--cwd` は必須。省略すると split 元 pane の cwd を引き継ぎ、worktree 外で作業が始まってしまう
- [W-047] **MUST**: `pane split` の `--direction down` で pane を上下分割にする(省略時はデフォルトの `right` で左右分割になってしまう)
- [W-048] **MUST**: pane split 直後に `herdr agent start` を投げない。split 直後は pane 内のシェルがまだ使える状態になっておらず、`agent_pane_busy`(`agent target pane <pane-id> is not an available shell`)で拒否されうる。`herdr pane process-info --pane <new-pane-id>` の `result.process_info.foreground_processes[].name` で前面プロセスがシェルになったことを確認してから起動し、確認できなければ数秒待って再試行する(詳細: Troubleshooting「pane split 直後の agent start が agent_pane_busy で拒否される」参照)
- [W-049] **MUST NOT**: `herdr agent start` に `--workspace` / `--cwd` / `--split` / `--focus` を渡さない。herdr 0.7.5 で廃止され `unknown option` エラーになる。pane はあらかじめ `pane split` で用意し、`agent start` には `--pane <pane split で得た pane-id>` を渡す
- [W-050] **MUST**: `--kind claude` が実行ファイルの正典を与えるため、`--` 以降には実行ファイル名(`claude`)を含めず、引数のみを渡す
- [W-051] **MUST NOT**: `agent start` の `--` 以降に起動プロンプトを付けない。herdr 0.9.1 では、起動プロンプト付きの `agent start` は worker を起動するものの、約 30 秒(既定の `--timeout 30000`)後に `timeout` エラーと終了コード 1 を返し、worker に名前が付かない(2026-10-05 に 5 体中 5 体で再現。詳細: Troubleshooting「起動プロンプト付きの agent start が 0.9.1 でタイムアウトし worker に名前が付かない」参照)
- [W-052] **MUST**: 2 段目に進む前に、1 段目の終了コードが 0 であること、結果 JSON の `result.agent.name` が付けた名前で `result.agent.interactive_ready` が `true` であること、`herdr agent get <名前>` が成功することを確かめる。1 段目が `timeout` を返した場合や、`agent get` が `agent_not_found` を返した場合は、名前宛ての 2 段目を送らず、Troubleshooting「起動プロンプト付きの agent start が 0.9.1 でタイムアウトし worker に名前が付かない」の回復手順に従う
- [W-053] **MUST**: 作業指示プロンプトは起動プロンプトに直接 inline しない。作業指示は作業記憶(上記「作業物の置き場」参照)にファイルとして書き、起動プロンプトは「<パス> をあなた自身が読み(サブエージェントに委任しない)、その内容全体をあなたへの作業指示として忠実に実行してください。」の1行にして、2 段目の `agent prompt` で渡す。起動プロンプトの `<パス>` は、`$wb` を展開した絶対パスで書く。複数行 heredoc を `agent start` の `AGENT_ARG` にそのまま渡すと `invalid_agent_argument: agent arguments cannot be encoded safely for the target shell` で拒否された(詳細: Troubleshooting「長文プロンプトの inline 渡しが拒否される」参照)。`agent prompt` の `<TEXT>` に複数行を渡したときの挙動は確かめていない
- [W-054] **MUST**: 起動プロンプトには「自分で読む(サブエージェント委任禁止)」を明記する(上記の文言に含まれている「あなた自身が読み(サブエージェントに委任しない)」を削らない)。「読み、実行してください」だけだと作業者本人が読むか委任するかが曖昧になり、fork サブエージェントへの委任という遠回りな解釈を許して初手で止まりうる(詳細: Troubleshooting「起動プロンプトのファイル読みを fork サブエージェントに委任して初手で止まる」参照)
- [W-055] **MUST**: 2 段目の `agent prompt` には `--wait --until working --until blocked` を付ける。`--until` を省いた `--wait` は `idle` / `done` / `blocked` のどれかまで待つため、起動プロンプトでは worker の最初のターン(作業全体)が終わるまで戻らない。2026-10-05 の実測では、司令塔が `--wait --timeout 60000` で送ったところ、60,039 ms 後に `timeout`(`timed out waiting for agent status`)と終了コード 1 が返った。このとき submit は成功しており、直後の `herdr agent get` は `agent_status: "working"`・`interactive_ready: true` を返し、名前も保たれていた。`--until working --until blocked` を付けると受理の直後に戻るという挙動は、`herdr agent prompt --help`(0.9.1)の記述に基づく(help は、submit 後 5000 ms 以内に `working` か `blocked` を観測できなければ `agent_prompt_stalled` を返すとも書いている)。2026-10-05 に司令塔がこの 2 段で worker 3 体を起動して確かめた: 1 段目(起動プロンプトなしの `agent start`)は 3 体とも 3.5〜4.0 秒で終了コード 0 を返し、結果 JSON に名前と `interactive_ready: true` が入っていた。2 段目(`agent prompt <名前> "<起動プロンプト>" --wait --until working --until blocked --timeout 30000`)は 3 体とも 0.5〜0.6 秒で終了コード 0 と `agent_status: "working"` を返し、`agent_prompt_stalled` は出なかった
- [W-056] **MUST**: 2 段目が `agent_prompt_stalled` や `timeout` を返しても、submit の成否は戻り値で決めず、上記の手順5(1)の `herdr agent get` で確かめる(2026-10-05 の実測では、`timeout` が返っても submit は成功していた)
- [W-057] **MUST**: エージェント名はセッション全体でユニーク制約があるため、固定名 `claude` ではなくブランチ名由来の名前にする。変換ルール: ブランチ名から prefix(`fix/` 等)を除き、`_` と `/` を `-` に置換して `claude-` を前置する(例: `fix/wt_agent_start_options` → `claude-wt-agent-start-options`)。herdr の agent 名は 1〜32 文字に制限されており(超過すると `invalid_agent_name: agent name must start with a lowercase letter and contain only lowercase letters, digits, '-' or '_' (1-32 characters)` で起動に失敗する)、変換後の名前が32文字を超える場合は、意味が保たれる範囲で単語を間引いて32文字以内に短縮する(ユニーク性が保てればよい)。実例(2026-08-01、#539): `fix/wt_agent_prompt_submit_check` → `claude-wt-agent-prompt-submit-check`(35文字)が拒否され、`claude-wt-prompt-submit-check`(29文字)に短縮して復旧した
- [W-058] **MUST**: 作業者モデル(`--model <model>`)は下記「作業者モデルの選択基準」で決め、既定は `claude-opus-5-5`(司令塔=メインセッションが計画とレビュー、作業者が実装を担う分業は変わらない)。ユーザーが入力内で別モデルを指定した場合はそれに従う
- [W-059] **MUST**: `--permission-mode auto` で起動する。定型操作は自動承認され、判断が必要な操作だけが blocked として表面化する
- [W-060] **MUST NOT**: `--dangerously-skip-permissions` は使わない(監督を全て外すのではなく、エスカレーションのレーンを残すのが目的)
- [W-061] **MUST**: `--autocompact 400k` を付けて起動する。worker の自動の要約の窓を、設定の既定(1M)ではなく役割で 400k に決めるためである。起動のフラグは設定に勝つ(手順3「司令塔の起動」の実測の表)。司令塔は設定の 1M で動き、worker と司令塔のモデルを入れ替えた日も、窓は役割に付いて変わらない。このフラグを付け忘れた worker の窓は、設定の 1M になる。worker の context の閾値(300,000 トークン)は、この 400k の窓から決めている(下記「worker の自動の要約の窓と context の閾値」参照)
- [W-062] **MUST**: それでも blocked が発生した場合、司令塔は代理承認できない(Claude Code が禁止している)。司令塔の責務は「即検知して人間に知らせる」まで(#332 の対話プロトコル参照)
- [W-063] **MUST**: auto mode 起動がハーネス(auto mode 分類器)に拒否された場合、AskUserQuestion 等でユーザーに auto mode 起動の許可を明示的に確認してから再実行する(詳細: Troubleshooting「auto mode 起動の拒否」参照)
- [W-064] **MUST NOT**: タスクが曖昧な場合は起動しない。**MUST**: その場合は workspace の準備完了だけ報告して終わる

W-143〜W-145 は、同じ worktree で担当を続けて起こすときに、終わった担当の pane を「終わった担当」用の tab へ移す決まりである(#1010)。理由・採らなかった案・herdr 0.9.5 の実測・見直すきっかけは、`references/rationale.md` の「終わった担当を「終わった担当」用の tab へ移す」にある。

- [W-143] **MUST**: 司令塔は、同じ worktree で次の担当の pane を割るとき(この節の pane の用意と、手順8の引き継ぎの後任の起動)に、その workspace の終わった担当を、`bash ~/.claude/skills/wt/worker_shelve.sh <終わった担当の名前>...` でまとめて移す。終わった担当は、herdr の状態が `idle` か `done` で、司令塔がもう指示を送らない担当である。スクリプトは、担当の pane を、同じ workspace の、名前が `done` で始まる tab へ移す。tab が無ければ作り(名前は `done`、`done 2`、…)、1 つの tab の pane が 8 個に達していたら次の tab を作り、どの移動にも `--no-focus` を付けて、利用者のフォーカスを動かさない。司令塔は、`herdr pane move` を自分で組み立てない。自分で組み立てると、tab の ID と隣に置く pane の選び方と、`--label` と `--tab-label` の取り違え(`--new-tab` に `--tab-label` を付けると、終了コード 2 で何も動かない)を、司令塔が毎回持つことになる。担当が 1 人だけの worktree には移す担当が居ないので、司令塔はスクリプトを呼ばない。移した後も、担当の pane ID・名前・会話は変わらず、司令塔は `herdr agent read <名前>` で会話を読める。`/wtclean` の `herdr worktree remove` は、「終わった担当」用の tab の pane も workspace ごと閉じるので、片付けの手順は増えない
- [W-144] **MUST**: 司令塔は、次の担当の pane を割った後に、スクリプトを呼ぶ。割る前に移すと、split 元(直前の担当の pane)が「終わった担当」用の tab に入り、次の担当の pane がその tab に出来る。割った後なら、次の担当の pane は元の tab に残る(herdr 0.9.5 の実測: 直前の pane から割った pane は、直前の pane を別の tab へ移しても、元の tab に残った)。tab の最後の pane を別の tab へ移すと、元の tab は自動で閉じる(同じ実測)。割った後に移す順なら、動いている担当の tab には pane が 1 つ以上残る
- [W-145] **MUST**: 司令塔は、スクリプトの成否を、stdout の最後の 1 行 `result=<all|partial|none> shelved=<n> skipped=<n> missing=<n>` と終了コード(0 が all、1 が partial か none、2 がスクリプトが動けない(結果の行なし))で読む。終了コードが 1 のときは、司令塔は結果の行の前の `skipped: <名前> status=<状態>` と `missing: <名前>` の行を読む。`skipped:` は、状態が `idle` でも `done` でもなく、スクリプトが動かさなかった担当である。司令塔は、その担当を `herdr pane move` で自分で移さず、その担当が終わった後の、次にスクリプトを呼ぶ機会に、名前をもう一度渡す。スクリプトが動いている担当(`working`・`blocked`)を移さないのは、その担当の居る tab が、決定者が会話を読む tab だからである(herdr は、動いている担当の pane も害なく移せる。実測は rationale.md)。`missing:` は、herdr に居ない名前である(名前の打ち間違いか、pane が既に閉じられた担当)。終了コードが 2 のときは、司令塔は stderr の理由を読み、herdr の様子を確かめてから、同じ呼び出しを流し直す。失敗の前に移した担当は移ったままで、流し直すと `moved=no` で数え直される。司令塔は、スクリプトの成否で、次の担当の起動を止めない。移すのは画面の整理で、次の担当の作業の前提ではないためである。契約の全文は、`worker_shelve.sh` の先頭のコメントにある

#### 作業者モデルの選択基準

司令塔が「作業者にどれだけ判断を委ねるか」で決める。変更するファイル数ではなく、必要な判断の量・完了条件の検証可能性・変更が挙動に与える影響を優先する(下の effort 表にある「複数ファイル」は思考予算の目安であり、モデル選択の基準ではない)。既定は `claude-opus-5-5`(暫定運用):

| モデル | 使いどころ |
|--------|-----------|
| `claude-opus-5-5`(既定) | 既存仕様の読み解き・選択肢の比較・指示書の前提と実態が食い違ったときに自分で実測して【相談】できることが要るタスク。1 ファイルでも挙動への影響が大きければこちら |
| `claude-sonnet-5-5` | 手順・完了条件・検証方法が明確で、解釈の余地が小さいタスク(effort medium 相当)。複数ファイルでも機械的な置換ならこちら |

目的や完了条件が曖昧な場合はどちらも起動しない(上の MUST NOT のとおり、workspace の準備完了だけ報告して終わる)。

**Constraints:**
- [W-065] **MUST**: 既定の見直しは手順 7 の自己更新プロトコル(issue-first)で行う。単発の失敗で既定を戻さず、同種タスクの所要時間・差し戻し回数・費用を Sonnet 作業者と比較したうえで、Issue で既定を再評価する。現行の既定は 2026-09-27 の実測(N=1: Explore 3 モデル比較 + Opus 作業者 1 件。Sonnet 作業者との同条件比較は未実施)に基づく暫定運用で、数値の詳細は #600 と vault の比較ノートを参照
- [W-066] **SHOULD**: 定型タスクまで Opus にしない(単価が高い)。解釈の余地が小さいなら `claude-sonnet-5-5` を選ぶ

#### effort の選択基準

司令塔がタスクの難易度を見て判断する:

| effort | 使いどころ |
|--------|-----------|
| medium | 定型・機械的な変更(バージョン bump、typo 修正、設定1行の変更) |
| high | 通常の実装タスク(迷ったらこれ) |
| xhigh | 難しい実装・複数ファイルにまたがる変更・設計判断を含むタスク |

**Constraints:**
- [W-067] **MUST NOT**: `low` は /wt では使わない(under-thinking のリスクがあるため)
- [W-068] **SHOULD**: `medium` 以下では Sonnet 作業者が指示を literal に解釈する(Sonnet 5 で観測、5.5 では未検証)ため、作業指示プロンプトの完了条件を具体的に書く

#### worker の自動の要約の窓と context の閾値

この節の W-069・W-070 は、本体から `references/thresholds.md` に移した(本体には発火の決まりと番号を残した。#931)。

worker は自動の要約の窓 400k(`--autocompact 400k`)で動き、司令塔は worker の context が 300,000 トークン以上になったら追加の作業ラウンドを送らない(手順5(1))。歯止めは、割合でなくトークン数で持つ(#875)。司令塔の歯止めも、トークン数で持ち、値は 600,000 トークンにする(#890、2026-12-05 に決定者が決めた)。

300,000 と 600,000 の根拠、採らなかった案、見直すきっかけ、`herdr-ctx watch` と窓のずれの説明は、`~/.claude/skills/wt/references/rationale.md` の「worker の自動の要約の窓と context の閾値」にある。

**Constraints:**
- [W-069] **MUST**: 閾値を変えるときは、この節・手順5(1)・手順8・手順9・作業指示プロンプトのテンプレートの `## 制約`・`tools/herdr-ctx/src/report.rs` の `WORKER_LIMIT_TOKENS`・`COMMANDER_LIMIT_TOKENS`・`COMMANDER_OVERDUE_TOKENS` と助言文・`tools/herdr-ctx/README.md`(「### self」と「### watch」の表)を同じ PR でそろえる。`herdr-ctx watch` の既定の通知の閾値は、この 3 つの定数から作るので、定数を直せば `watch` も同じ値に変わる。手順書と hook の助言と `watch` の通知が違う数字を言うと、worker と司令塔がどちらに従うかで迷う(#808・#867)
- [W-070] **MUST**: worker の自動の要約の窓(手順4の `--autocompact 400k`)を変えるときは、`tools/herdr-ctx/src/report.rs` の窓のずれの境界 `WORKER_WINDOW_TOKENS` と README の「### self」を同じ PR でそろえる。境界が窓より小さいと、正しく起動した worker にも窓のずれを知らせる(#868)

#### 同一ファイルの並列編集(区画分け)

この節の決まりは、本体から `references/parallel_edit.md` に移した(本体には発火の決まりと番号を残した。#931)。

同じファイルに独立した追記が複数たまり(例: この SKILL.md への SOP 追記が十数件)、1 worker に全部を任せると context が逼迫する場合、司令塔はファイルを区画に分けて複数 worker に並列で編集させてよい。区画分けの背景と割り当ての例は、`~/.claude/skills/wt/references/rationale.md` の「同一ファイルの並列編集(区画分け)」にある。

**Constraints:**
- [W-071] **MUST**: 司令塔は各 worker の作業指示で、追記の挿入位置を既存見出しの名前で明示する(「`### X` の直後に新節」「`#### Y` の節内」)。行番号は並行作業でずれるので、行番号を書く場合も見出し名と併記した補助情報に留める
- [W-072] **MUST**: 司令塔はファイル末尾への追記を 1 worker だけに割り当てる。2 worker がそれぞれ末尾に追記すると、両方の hunk が同じ末尾の文脈行を持つため必ずコンフリクトする
- [W-073] **MUST**: 司令塔は各 worker の作業指示に、他の worker の区画を「編集禁止区画」として列挙する。完了条件には「`git diff main -- <file>` で、自分の区画以外に差分が無いことを確認し、確認結果を最終報告に書く」を入れる
- [W-074] **MUST**: 司令塔は挿入位置同士を、最低でも既存の 1 節分(数行以上)離す。git の 3-way merge は、各 hunk の文脈行(前後 3 行)が重ならなければ自動で通る
- [W-075] **MUST**: 両 PR が出た時点で、司令塔は `git fetch origin` のあと `git merge-tree --write-tree --merge-base <base> origin/<A> origin/<B>` で clean merge を事前に確認する。`<base>` は両ブランチが分岐した main のコミットで、`git merge-base origin/<A> origin/<B>` で引ける。exit code 0 なら clean で、1 ならコンフリクトがあり、出力に該当ファイルが列挙される
- [W-076] **SHOULD**: dotfiles は squash マージなので、司令塔は先着 PR をマージしたあと、後着 PR を `gh pr update-branch <PR番号>` で main を取り込む形で玉突きする(手順 6 のマージ世話)。先着 PR 以外の変更が main に入っていなければ、merge-tree で確認した clean merge がそのまま再現する
- [W-077] **SHOULD**: 自分の区画をまたぐ追記(どの worker の区画にも属さない箇所への注意書き等)が必要になったら、worker はその場で書かずに最終報告に書き、司令塔はそれを別 Issue に切り出して次の PR に回す(#629 の実例)

#### 指示書と申し送りを file:line で書く

この節の本文は、本体から `templates/worker-brief.md` の前書きに移した(本体の W-080 がそこを指す。#931)。

司令塔は worker への指示書に、前任の worker は後任への申し送り(HANDOFF.md)に、次の 3 つを file:line か関数の名前で書く。

1. 読む場所: 読み手が読むファイルと、その行か関数の範囲
2. 直す場所: 読み手が直すファイルと、その行か関数の範囲
3. 前提と期待の根拠: 指示書の「## 背景」「## 完了条件」と、HANDOFF.md の (d) に書く前提と期待の根拠。仕様に拠るものは reference の行、振る舞いに拠るものは判定の関数の行、口や画面があることに拠るものは道の定義の行を引く

書き手は、根拠を main の現物で確かめていない前提と期待を「未確認の前提」「未確認の期待」と書く。読み手は、根拠の無い前提と期待と、「未確認」と書かれた前提と期待を、使う前に main の現物と照らす。

この決まりを置く理由の 3 件の実測と、見直すきっかけと確かめていないことは、`~/.claude/skills/wt/references/rationale.md` の「指示書と申し送りを file:line で書く」にある。

司令塔は、読む段と実装する段の分け方も指示書で決める。手本を広く読む段(設計の覚えを書く段)は、それだけで 20 万トークン前後を使う(2026-12-04 の実測、worker 2 体)。司令塔は、設計の覚えを書く worker と実装する worker を最初から分けるか、読むファイルと行の範囲を指示書で名指す。司令塔は、前任の指示書を後任の指示書から参照させず、要る行を後任の指示書に写す(前任 2 体の指示書を参照する形の指示書を受けた検証役は、指示書を 3 枚読んだ。#879)。

この決まりに沿って書く場所は、テンプレートの `## 制約` の読む場所の行と前提と期待を照らす行(worker 向け)、テンプレートの後の `**Constraints:**`(司令塔向け)、手順8の「HANDOFF.md の様式」の (d) と (f)、「後任ブリーフ(新 worker へ)」である。

#### 作業指示プロンプトのテンプレート

司令塔は、作業指示を払い出すときに `~/.claude/skills/wt/templates/worker-brief.md` を Read し、4 つのバッククォートで囲んだ範囲の中身のプレースホルダを埋めて使う。

**Constraints:**
- [W-078] **SHOULD**: 背景と完了条件を具体的に書く(書くほど作業品質が安定する)
- [W-079] **MUST**: テンプレートの `## 制約` の context の閾値(300,000 トークン)と、自動の要約の後の指示書の読み直しの 2 行を削らない。閾値は、worker の窓 400k から決めた既定値である(上記「worker の自動の要約の窓と context の閾値」参照)。司令塔が作業の段に合わせて値を下げるときは、その行に理由を 1 行足す
- [W-080] **MUST**: 司令塔は、上記「指示書と申し送りを file:line で書く」の決まりに沿って指示書を書く(対象は、読む場所・直す場所・前提と期待の根拠の 3 つ)。読む量の上限の数字だけを書いて済ませない
- [W-081] 廃止(#947)。代わりの決まりは W-128(廃止の前の決まり: テンプレートの `commander-<repo名>` 3 箇所を、司令塔が手順3で名乗った名前に置き換えてから作業者に渡す)
- [W-128] **MUST**: 司令塔は、テンプレートの差出人 `<sender>`(【相談】と【報告】の `claude_mail.sh post` の 2 箇所)に worker の herdr の名前(手順4のユニーク名)を埋めてから作業者に渡す。名前が付かなかった worker では、ブランチ名の `/` を `-` に置き換えた名前を埋める。`claude_mail.sh` は、英数字で始まり英数字と `.`・`_`・`-` だけでできた 100 バイトまでの差出人を受け、`/` を拒否するためである。宛先は作業指示に埋めない。`claude_mail.sh` が worker の居るリポジトリ(linked worktree でも元のリポジトリ)から `commander-<project>` を求めるためで、herdr の司令塔の名前は切り詰めとサフィックスが付くので、宛先に使うと郵便受けの名前と合わない(#913 の決定 6・7)。差出人が司令塔の持つ worker の名前と合うので、司令塔は W-129 で自分の worker の手紙を見分けられる

#### 計画の審査(合議)

この節の決まりは、足したときから `references/quorum.md` に置いた(本体には発火の決まりと番号を置いた)。

`copilot-quorum review` は、複数のモデルが 1 つの入力を審査して投票する道具である。司令塔は、指示書を書いた後で worker を起こす前に指示書を合議に流し(計画の審査)、secretary は、関所を取り直すときに PR を合議に流す(差分の審査。手順 6)。票を数える仕事と、同じ先頭のコミットを 2 回審査しない仕事は、手順書ではなく `~/.claude/skills/wt/quorum_review.sh` が持つ。スクリプトの契約の全文は、その先頭のコメントにある。決まりの理由・採らなかった案・見直すきっかけは、`~/.claude/skills/wt/references/rationale.md` の「合議の審査(copilot-quorum review)」にある。

**Constraints:**
- [W-133] **MUST**: 司令塔は合議を既定で付け、`/wt` の引数に `--no-quorum` が在る作業単位でだけ外す。合議の結果は、計画の審査でも差分の審査でも関門にしない。結果が否認でも、合議が不成立でも、司令塔は worker の起動・関所・決定者へのマージの可否の問いを止めず、合議の結果を関所の条件(secretary の定型 2 の 3 条件)に足さない。今の `copilot-quorum review` は、モデルが審査の前置きや道具の呼び出しの文を返すとその票を否認と数えることがあり、終了コードと統合の結論が食い違うこともある。結果をそのまま関門に使うと、審査の中身と関係なく作業が止まるためである
- [W-134] **MUST**: 送ってよいリポジトリの確認は、司令塔ではなく `quorum_review.sh` が、計画と差分の両方で行う。審査は差分や指示書をリポジトリの外のモデルに送る。そのためスクリプトは、許可の一覧に無いリポジトリでは、審査を呼ばずに `result=not_allowed` を返す。許可の一覧は `~/.claude/quorum_allow` で、1 行に 1 つ、リポジトリのルートの絶対パスを書く(`#` で始まる行と空の行は読み飛ばす。linked worktree は本体のルートで照らす)。一覧のファイルが無いときも `not_allowed` である。一覧は、審査するリポジトリの外に在ることも要る。スクリプトは、一覧の実体のパス(symlink を解いた先)を求め、リポジトリの本体のルートと、`git worktree list` が出す全部の worktree のルートに、ディレクトリの境界で照らす。一覧がどれかの中に在るときは、中身を読む前に、審査を呼ばずに `not_allowed` を返す。環境変数 `QUORUM_REVIEW_ALLOW` がリポジトリの中のファイルを指すと、リポジトリの側で書き換えられる一覧を根拠に、差分が外のモデルへ送られるためである。一覧の実体のパスを求められないときと、worktree の一覧を取れないときも、`not_allowed` である。「既定で合議を付ける」は、許可されたリポジトリの中での既定である。司令塔は、一覧を自分で書き足さない(どのリポジトリを外に送ってよいかは決定者が決める)。司令塔は、一覧の中身をリポジトリにも PR にも書かず、合議を呼ばなかったことを決定者への報告に書く
- [W-135] **MUST**: 司令塔は、決定者への報告で次の 6 つを区別して書き、`reason:` の行を添える。合議が成立した(`approved`・`rejected`)。「合議は不成立」(`no_quorum`。投じられた票が定足数に満たず、`copilot-quorum review` が終了コード 2 と、`quorum_met` が `false` の JSON を返した。承認でも否認でもない)。「合議を呼べなかった」(`unavailable`。コマンドが無い、時間切れ、実行の失敗、使える JSON が残らない、review の終了コードと `quorum_met` が合わない、`quorum_met` を返さない古い copilot-quorum、のどれか。スクリプトの終了コード 2 も同じに扱う)。「審査の間に先頭のコミットが動いたので結果を捨てた」(`head_changed`)。「未許可のリポジトリなので呼ばなかった」(`not_allowed`)。「`--no-quorum` で外した」。司令塔は、合議が成立しなかった作業単位を、合議を通ったものとして黙って進めない。合議が成立したかどうかは、`copilot-quorum review` が JSON の `quorum_met` で返し、スクリプトはそれを読む。既定の定足数は、設定した審査のモデルの過半数である(3 モデルなら 2 票)。スクリプトは、票の数(`configured`・`cast`・`approve`・`reject`・`errors`)を報告のために出すが、票の数からは結果を決めない。合議が成立した回でも、`errors` が 1 以上なら票を入れなかったモデルが在るので、司令塔は `reason:` の行(数えなかった票の `verdict` と数)を添える。`no_quorum` の回にはモデルの結論が無いので、司令塔は、どうするかを決定者に聞く。スクリプトは、新しい審査が `no_quorum` で終わるときに、不成立を決定者に渡した記録 `${XDG_STATE_HOME:-$HOME/.local/state}/quorum_review/handoffs.jsonl`(追記だけの JSON Lines)に「渡した」の 1 行を書き、その行の ID を `reason:` の行に `id=nq-…` で出す。決定者の答えが出たら、司令塔は、この ID を写して `bash ~/.claude/skills/wt/quorum_answer.sh nq-0123456789ab rework "直してから出し直す"` の形で、同じ記録に「答え」の 1 行を足す。2 つ目の引数は、決定者が取った行動で、`proceed`(そのまま進めた)・`rework`(直しに戻した)・`rereview`(審査し直した)のどれかにする。不成立の回には機械の案が無いので、値は「案に従ったか」ではなく、取った行動を表す。3 つ目の引数は自由な 1 行で、省ける。同じ ID に答えを 2 回足すと、後の行が効いている答えになり、前の行は履歴として残る。記録に無い ID には、`quorum_answer.sh` は行を足さずに終了コード 1 で終わる。記録を状態ファイルに書かないのは、差分の審査を呼ぶ secretary が vault に書かないためである。保存した `no_quorum` の JSON は再利用される(`cached=1`)。再利用の回は記録に行を足さず、`reason:` の行に、前の回が書いた行の `id=` を出す。前の回が記録を書けていなかったときは、行が無いことを出し、後から補って書かない(その審査には答えを足せない)。記録を書けなくても、結果の行は変わらない。`--retry` を付けても、スクリプトは不成立を審査し直さない(`--retry` が消すのは、失敗の印だけである)。決定者が審査し直すと決めたときは、差分では、司令塔が `json=` のファイルの名前を変えて(または消して)から、関所の確認を委ね直す。計画では、別の JSON の名前を渡す(名前の付け方は W-138 と同じ)。結果の行の読み方は、`references/quorum.md` の「結果の読み方」の表に在る
- [W-136] **MUST**: 司令塔は、指示書のファイルを書いた後、`herdr agent start` の前に、リポジトリの中で `bash ~/.claude/skills/wt/quorum_review.sh plan <指示書のパス> <JSON のパス>` を呼ぶ。worker を起こす前に呼ぶのは、指摘を受けて指示書を直すなら、worker が読む前に直すためである。指示書のパスには、実際に書いた指示書のファイルを渡す。同じ日に同じ作業単位の 2 つ目の指示書を書くと、ファイル名に `-2` が付く(W-041)。決まった名前を渡すと、新しい worker の計画ではなく、前の指示書と前の JSON が使われるためである。JSON は、作業記憶に、指示書のファイル名の `-brief-` を `-quorum-` に替え、末尾の `.md` を `-plan.json` に替えた名前で置く(指示書が `<YYYYMMDD>-brief-<branch-slug>-2.md` なら、JSON は `<YYYYMMDD>-quorum-<branch-slug>-2-plan.json`)。JSON の名前を指示書ごとに決めるのは、スクリプトが、同じ名前の使える JSON を再利用するためである。`review` には計画を渡す専用の口が無いので、スクリプトは指示書を標準入力に流す。これは試しである。スクリプトは `--focus` に、「入力は差分ではなく、作業の計画(指示書)である。計画の抜け・矛盾・危険な手順を指摘する」という決まった文だけを渡す。司令塔は、自分の見立てを足さない。Bash の timeout は 600000 にする(1 回の呼び出しは、590 秒の内に終わる)
- [W-137] **MUST**: 司令塔は、JSON の `votes[].reasoning` と `synthesis` を読み、指摘ごとに指示書を直すかどうかを決める。直さなかった指摘は、決定者への報告に書く。結果が否認でも、指示書を直すかどうかは司令塔が決める(W-133 のとおり、結果は関門ではない)
- [W-138] **MUST**: 計画の審査は、1 つの指示書につき 1 回とする。指摘を受けて指示書を直した後に流し直すかどうかは司令塔が決め、流し直すのは 1 回までとする。審査は呼ぶたびに利用料と時間がかかり、流すたびに別の指摘が出るので、回数を決めないと指示書が worker に届かないためである。流し直すときは、同じ指示書のパスを渡し、JSON の名前の末尾を `-plan-2.json` に替える(指示書が `<YYYYMMDD>-brief-<branch-slug>-2.md` なら、JSON は `<YYYYMMDD>-quorum-<branch-slug>-2-plan-2.json`)。スクリプトは、同じ名前の使える JSON が在ると、審査を呼ばずにそれを再利用するためである

### 5. 対話プロトコル(委任後の監視と対話)

エージェント起動後、司令塔(このセッション)と作業者エージェントの間のやり取りは、以下の4本柱からなる対話プロトコルとして運用する(設計の背景は #332、上り=内容の push 設計は #341、push から郵便受けへの切り替えは #913・#947 参照)。(4) 供養 は `/wtclean` 側で扱う。

#### (1) 下り=指示

委任時の指示は手順4のファイル渡し方式(作業記憶へのファイル書き込み+1行の起動プロンプト)で渡す。委任後に追加の指示を送りたい場合は、`herdr agent prompt <agent-name> "<追加指示のテキスト>"` の1コマンドで送る。agent 名を直接ターゲットにできるため pane-id の引き直しが不要になる。作業者からの【相談】(手順4テンプレート「## 相談」参照)への回答もこの手順で送る(詳細な判別・応答フローは下記(2)「相談 idle の判別」参照):

```bash
herdr agent prompt <agent-name> "<追加指示のテキスト>"
```

**Constraints:**
- [W-082] **MUST**: `<agent-name>` は手順4でエージェントに付けたユニーク名をそのまま使う。pane-id の引き直しは不要
- [W-083] **MUST**: 実行前に対象の agent 名を必ず確認する(宛先を誤ると、無関係なエージェントに指示が届いてしまう。`agent prompt` はテキストを引数としてそのまま送るだけで、確認や取り消しは挟まらない)
- [W-084] **MUST**: 送信前に `herdr agent read` で対象 pane の状態を確認する。AskUserQuestion 等のメニューが表示中は `agent prompt` を使わない(chat 入力欄への送信になるため、ハイライトされている選択肢を誤確定させる罠がある。`send-text` + Enter でこの誤確定による実害が実際に出ており(詳細: Troubleshooting「AskUserQuestion メニュー表示中の誤確定事故」参照)、`agent prompt` も同じくメニュー表示中の pane に送信する以上、予防的に避ける)。メニューの選択肢確定自体は従来どおり `herdr pane send-keys <pane-id> Enter` で行う(pane-id は `herdr agent get <agent-name>` で都度引く。詳細: Troubleshooting「pane-id は非永続」参照)。ダイアログを `send-keys` で操作した直後は、数秒置いて再 read する。閉じた直後は表示が遅れてダイアログが残って見えることがあるため、ダイアログが消えたことを確かめてから次のキーや `agent prompt` を送る(詳細: Troubleshooting「新規 worker に出る「Teach auto mode about your environment?」ダイアログで blocked になる」参照)
- [W-085] **MUST**: 送信前の `herdr agent read` では、メニュー表示の有無に加えて**入力欄の pending テキストの有無**も確認する。`agent prompt` は入力欄の pending テキストを消さず、その後ろに新テキストを連結して送信する(2026-12-12 に herdr 0.9.5 と Claude Code 2.1.346 で確かめた。#913。herdr 0.7.5 では置き換えると記録されていた)。ユーザー由来と思われるテキスト(【相談】【報告】プレフィックスが付いていない未送信テキスト)が残っている場合は、ユーザーの書きかけの文が指示と 1 通になって worker に届くので、そのまま送らず、ユーザーに確認するか、送達(手動 Enter)を待ってから送る(詳細: Troubleshooting「agent prompt が入力欄の未送信のテキストに連結して送信する(herdr 0.9.5)」と「agent prompt がユーザー由来の pending テキストを置換で消しうる」参照)。ただし Claude Code は直前の assistant 出力から次のプロンプト候補(placeholder)を生成して入力欄に薄字で表示し、`herdr agent read` や `herdr pane read` のテキスト出力では placeholder とユーザーが手で打った未送信テキスト(実入力)を区別できない。pending テキストを見つけたら、次の Constraint の基準で placeholder か実入力かを判別してから扱いを決める
- [W-086] **MUST**: pending テキストが placeholder か実入力かは次の基準で判別する。placeholder の特徴は、(a) worker のターン終了直後に出現し、内容が worker の最終出力の続きとして自然である(例: 最終報告で PR を作った直後の「CI 終わったら報告して」「PRのマージをお願い」)、(b) 【相談】【報告】プレフィックスが無い、(c) 時間を置いて `herdr pane read <pane-id> --source visible` を取り直すと内容が変わるか消える、の 3 点である。実入力の特徴は、ターンをまたいでも同じ文言が残ること、ユーザーが在席していることの 2 点である。placeholder と判別できたテキストがあるときは、そのまま `agent prompt` を送ってよい。ユーザーへの確認は判別に迷う場合に限る。ユーザーが不在で判別できない場合は placeholder とみなして送ってよいが、送る前に、連結されうる文言を司令塔のログ(会話内の出力)にそのまま書き残し、実入力だった場合に、指示に混ざった文言をユーザーが見分けられるようにする
- [W-087] **SHOULD**: placeholder と実入力の判別は、まず `herdr pane read <pane-id> --source visible --format ansi | grep -a '❯' | tail -1 | cat -v` で ANSI 属性を見て機械的に行う(pane-id は `herdr agent get <agent-name>` で引く)。Claude Code は placeholder を dim(SGR 2)で描画し、herdr の ANSI 出力はそれを `\e[2m` のまま返すため、`❯` の後ろに続く SGR 0 のリセット(`^[[0m`)を読み飛ばし、その次が `^[[2m` で始まる薄字だけなら placeholder であり(実測では `❯ ^[[0m^[[2m<文言>` の形)、SGR の付かない文字が続けば実入力である(Claude Code 2.1.289 + herdr 0.9.1 で実測。詳細: Troubleshooting「agent prompt がユーザー由来の pending テキストを置換で消しうる」参照)。ターン終了後のプロンプト候補のほか、起動直後の例文(`Try "..."`)や、キューに入ったメッセージの案内(`Press up to edit queued messages`)も同じ dim の placeholder である。ANSI 属性で判別できた場合は、上記 (c) の時間を置いた取り直しを省いてよい。Claude Code や herdr の版上げで描画が変わり、ANSI 出力に `\e[2m` が見当たらなくなった場合は、上記 (a)〜(c) の基準に戻る
- [W-088] **MUST**: `agent prompt` 送信後は `herdr agent get <agent-name>` で `working` へ遷移したことを確認する。コマンドは `agent_prompted` を正常に返すが、それだけでは submit の成否を判定できない(詳細: Troubleshooting「send-keys Enter が chat 入力を submit できないことがある」参照)。遷移せずテキストが入力欄に残っている場合は、`herdr agent read` で pane の状態(メニュー非表示であること。上記 Constraint 参照)を確認したうえで `herdr pane send-keys <pane-id> Enter` で submit する(pane-id は `herdr agent get <agent-name>` で引く)
- [W-089] **MUST**: レビュー差し戻し等、委任後に追加の作業ラウンドを送る前に、司令塔は `herdr-ctx list` の出力から対象の worker の行を `name` で選び、context のトークン数の `ctx_tokens` が 300000 未満であることを確かめる。境界の 300000 は、`herdr-ctx self` が worker に引き継ぎの助言を出す条件(300,000 トークン以上)と同じ側に置いている(300,000 トークンの根拠と、`pct` で判定しない理由は手順4「worker の自動の要約の窓と context の閾値」参照)。コマンドは `herdr-ctx list | jq -c 'select(.name == "<agent-name>") | {ctx_tokens, pct, stale, session_match, note}'` で、出力は `{"ctx_tokens":128338,"pct":32,"stale":false,"session_match":true,"note":null}` の形の 1 行になる。行を `name` で選ぶのは、herdr が同じ名前の agent を `agent_name_taken` で拒むので名前で 1 行に決まり、非永続の `pane_id` と違って `herdr agent get` で引き直さずに済むからである(`herdr-ctx list` の鍵と値が欠けるときの出力は `tools/herdr-ctx/README.md` の「### list」参照)。300,000 トークン以上の場合は追加ラウンドを送らず、(a) 司令塔が直接対応する、(b) 新 worker へ引き継ぐ(引き継ぎブリーフ = 元ブリーフ + ここまでの成果物参照(PR URL / コミット)+ 残作業のみ。引き継ぎ指示・HANDOFF.md・後任ブリーフの具体手順は手順8「引き継ぎモード」参照)、のいずれかを選ぶ。ユーザーより先に司令塔が検知すべきシグナルであり、使用率が閾値に達したことを検知したら対応方針とあわせてユーザーに報告する(詳細: Troubleshooting「レビュー差し戻しラウンドによる worker context の逼迫」参照)
- [W-090] **MUST**: `herdr-ctx list` の値が次のどれかに当たる場合、司令塔はその値を信用せず、従来どおり `herdr agent get <agent-name>` で pane-id を引いて `herdr pane read <pane-id> --source visible` を実行し、末尾行の pane 下部ステータスラインで context 使用率(💭 n%)を読む。💭 は割合しか出さず、分母は Claude Code の版と起動のしかたで変わるので、司令塔は 💭 の値をトークン数に換算しない。💭 が 30% 未満なら、分母が 1M でも約 400k でも 300,000 トークンに届いていないので、追加ラウンドを送ってよい。30% 以上なら、トークン数が分からないので、保守的に (a) 直接対応 または (b) 引き継ぎ 側へ倒す。`herdr-ctx` が入っていない機械(`command -v herdr-ctx` が失敗する機械)と、対象の worker の行が出力に無い場合も、司令塔は同じ手順に戻る。ステータスラインが pane 幅で `…` に切り詰められて 💭 の値が読めない場合、司令塔は使用率を推測で埋めず、保守的に (a) 直接対応 または (b) 引き継ぎ 側へ倒す(詳細: Troubleshooting「ステータスライン切り詰めで 💭 が読めない」参照)
  - `pct` が null である。`note` も null なら、worker は最初の API 呼び出しの前か `/compact` の直後にいる
  - `ctx_tokens` が null である。sidecar がトークン数を書く前の版の statusline のものかもしれない
  - `note` が付いている(`"no sidecar"`、`"unreadable sidecar"`、`"not a claude agent"` のどれか)
  - `session_match` が false である。sidecar が同じ pane の前のセッションのものかもしれない
- [W-091] **MUST**: `stale` が true であることだけでは、司令塔は値を疑わない。`stale` は sidecar が 10 分より長く更新されていないことを示す印である。statusline はイベントでしか走らないので、レビューの結果を待って止まっている worker はたいてい `stale` になる。pane のステータスラインも同じ statusline の実行で描かれるので、ステータスラインを読み直しても新しい値は得られない。司令塔は `stale` が true の行の `ctx_tokens` をそのまま 300,000 トークンの判定に使う
- [W-092] **MAY**: `--wait` / `--until <STATUS>`(繰り返し指定可)/ `--timeout <MS>` を併用すると、送信と応答待ちを1コマンドに畳められる(詳細: Troubleshooting「send-keys Enter が chat 入力を submit できないことがある」参照)

#### (2) 上り=イベント

司令塔は、worker に指示か回答を送ったら、ターンを終える前に、手紙の待ち受け `worker_wait.sh` を worker ごとに 1 つ、`run_in_background` で流す:

```bash
bash ~/.claude/skills/wt/worker_wait.sh <agent-name>
```

`worker_wait.sh` は、worker の【相談】【報告】が郵便受けに届くまで待つ。worker は CI の結果を待つ間もターンを終えるので、herdr の状態は `done` になる。`herdr agent wait` だけの待ち受けはそこで返り、その後に届く手紙に司令塔は気づけなかった(#958)。`worker_wait.sh` は、worker が休んでも手紙が無ければ待ち続ける。worker が手紙を置いた後も働き続けるときは、5 分ごとに郵便受けを読み直すので、遅くとも 5 分後に返る。仕様は dotfiles の `docs/reference/worker-wait.md` に在る。

**Constraints:**
- [W-130] **MUST**: 司令塔は、`herdr agent start` の後の起動プロンプト・追加の指示・【相談】への回答のどれを送ったときも、ターンを終える前に、その worker の `worker_wait.sh` が裏で動いていなければ流す。動いていれば、それを使い続ける。同じ worker の待ち受けが 2 つ在ると、どちらも同じ手紙で終わり、司令塔のターンが 2 回始まるためである。worker の手紙は司令塔のターンを起こさない。起こすのは、裏のコマンドが終わったことだけである。2026-12-17 の司令塔は、回答を 3 回送って 3 回とも待ち受けを流さず、手紙に 22 分と 1 時間 45 分気づかなかった(#958)。`working` への遷移を確かめてから流す必要は無い。worker がまだ休んでいても、手紙が無ければ `worker_wait.sh` は返らない。`herdr agent wait` と、`--wait` 付きの `herdr agent prompt` は、手紙の待ち受けの代わりにならない。どちらも herdr の状態だけを待つので、worker が CI を待って休むと手紙の前に終わり、`--until blocked` なら手紙が届いても終わらない
- [W-131] **MUST**: 司令塔は、`worker_wait.sh` の成否を stdout の最後の 1 行 `result=…` で読む。その直前の行に、次の一手の案内が出る。`mail` なら手紙の行(`ack` のコマンド付き)が出るので、`herdr agent read` で会話の全文を読む。手紙を扱って `ack` した後、worker がまだ働いているか、後で動き出す(回答を送った、CI を待っている、など)なら、同じ待ち受けを流し直す。`mail` で待ち受けは終わっているので、流し直さないと次の手紙に気づけない。`blocked` ならユーザーに承認を仰ぐ。`no_mail` は、手紙が無いまま 25 分休んでいることを表す。worker が `post` に失敗して会話内の報告に縮退したのかもしれないので、会話を読んで下記「相談 idle の判別」で分ける。`gone` は herdr に worker が居ないことを、`timeout` は 6 時間の時間切れを表す。`herdr_error` は herdr の誤りが続いたことを表し、worker の状態は分からないままである。流し直す前に確かめることは W-100 に在る。終了コードが 2 で結果の行が無いときは、スクリプトが動けなかった(worker の居場所が git の外、など)ので、stderr の理由を読む
- [W-132] **MUST**: Stop hook(`~/.claude/scripts/worker_wait_gate.sh`)は、このセッションが指示を送った worker が `working` なのに裏の `worker_wait.sh` が無いとき、司令塔のターンを 1 回止めて、流すコマンドを出す。`herdr agent wait` と、`--wait` 付きの `herdr agent prompt` は、待ち受けと数えない(理由は W-130)。司令塔は、出たコマンドを `run_in_background` で流してからターンを終える。待たなくてよい worker なら、何もせずにターンを終えてよい(hook は続けて 2 回は止めない)。hook が止めないことを、待ち受けが在ることの証拠にしない。hook は、確かめられないときは通すためである
- [W-093] **MUST**: `herdr agent wait` を直接使うときは、ログファイル名に `<agent-name>` を含める。複数 worktree を並行監視しているときに固定ファイル名だと内容が上書きされてしまうため
- [W-094] **MUST**: 出力先は司令塔自身のスクラッチパッドディレクトリ(システムプロンプトに明記されるセッション固有の `/tmp/claude-<uid>/<cwd正規化>/<session-id>/scratchpad`)配下とする。`/tmp` 直下の固定パスは読み取り時に権限分類器の確認対象になりうるため使わない。2026-07-19(#446 の運用中)、司令塔が `/tmp/wait-idle-<agent-name>.json` を `cat` する Bash コマンドが権限確認プロンプト(`Yes, allow reading from tmp/ from this project`)で停止し、作業者の【相談】に長時間応答できなくなった(#462。作業者側の影響は #463)
- [W-095] **MUST**: `<agent-name>` は手順4でエージェントに付けたユニーク名。`worker_wait.sh` / `herdr agent wait` / `herdr agent read` は pane-id ではなく agent 名を直接ターゲットにできるため、監視中に pane-id を引き直す必要がない。名前が付かなかった worker では、`worker_wait.sh <pane-id> <差出人>` の形で、W-128 で作業指示に埋めた差出人も渡す。手紙の差出人が pane-id と違うためである
- [W-096] **MUST NOT**: 定期ポーリング(`herdr pane list` 等を一定間隔で呼び続けるループ)は禁止。コストが高いうえ、このプロトコルが解消したいアンチパターンそのもの。`worker_wait.sh` が 5 分ごとに郵便受けを読み直すのは、裏のスクリプトの中で行うので司令塔の context を使わず、状態の変化は `herdr agent wait` で待つので、この禁止に当たらない
- [W-097] **MUST**: 特定のステータスだけを待ちたい場合(手紙の待ち受けは、これとは別に `worker_wait.sh` で流す)は `--until <STATUS>` を明示する(繰り返し指定可、例: `--until blocked --until idle`)。`done` は herdr 0.7.5 以降 `--until` / デフォルトの両方で受理される(詳細: Troubleshooting「herdr agent wait の done 受理(0.7.5)」参照)
- [W-098] **MUST**: 似た用途で `herdr wait agent-status <pane-id> --status <...|done|...>` というコマンドもあるが、こちらは pane-id が必須の UI 向けのコマンド。CLI 主導のこのプロトコルでは agent 名を直接使える `herdr agent wait <agent-name>` を使う
- [W-099] **MAY**: `--timeout`(ミリ秒)は省略可能で、省略すると無期限にブロックする。バックグラウンドで放置する分には問題ないが、安全弁として妥当な値を指定してもよい
- [W-100] **MUST**: `worker_wait.sh` が `result=timeout` で終わったら、同じ待ち受けを流し直す(これは定期ポーリングではなく、イベント待ちの再武装)。`result=herdr_error` のときは、すぐに流し直さない。司令塔は `herdr agent get <agent-name>` で、herdr が答えることと、worker がまだ居て待つ必要が在ることを確かめてから流し直す。herdr が止まったまま流し直すと、同じ誤りで終わることを繰り返すためである。herdr が答えないときは、決定者に知らせる。W-097 の `herdr agent wait` が時間切れになったときは、そのステータスをまだ待つ必要が在れば流し直す
- [W-101] 廃止(#958)。代わりの決まりは W-130。`worker_wait.sh` が、作業者が裏の処理を待って休む間も待ち続けるので、司令塔が 2 つの wait をつなぐ必要が無い(廃止の前の決まり: 作業者が裏の処理を仕掛けてターンを終えた直後に待ち受けを張り直すときは、`herdr agent wait <agent-name> --until working` と既定の `herdr agent wait <agent-name>` を `&&` で連結する)

**相談 idle の判別:**

作業者は【相談】送信後も司令塔からの回答を待つ間 `idle` に遷移する(手順4テンプレート「## 相談」参照)。また、作業者の bash が `sleep` 主体の待ち(実機検証のポーリング等)に入ると、完了前でも一時的に `idle` が発火することがある(フラップ)。そのため `idle` 発火は「完了」「相談待ち」「作業続行中のフラップ」「裏の処理(CI の watch)の待ち」のいずれもありうる。

- [W-102] **MUST**: `idle` 発火時は完了と断定せず、`herdr agent read <agent-name> --source recent --lines 50` で直近ログを確認し、次の4通りで判定する: (1) 末尾付近に `【相談】` がある → 「相談待ちの idle」、(2) 完了報告がある → 「完了の idle」、(3) spinner が稼働中で最終報告がまだ無い → 「作業続行中のフラップ」、(4) spinner が止まっていて pane 下部に「1 shell still running」が出ていて最終報告が無い → 「裏の処理(CI の watch)の待ち」
- [W-103] **MUST**: (3)「作業続行中のフラップ」と判定したら、`worker_wait.sh` をそのまま流し直す。`worker_wait.sh` は休んでいる worker でもすぐには返らないので、`working` への遷移を先に確かめる必要は無い(詳細: Troubleshooting「sleep 主体フェーズで idle が完了前に一時発火する」参照)
- [W-104] **MUST**: (4)「裏の処理(CI の watch)の待ち」と判定したら、`worker_wait.sh` をそのまま流し直す
- [W-105] **MUST**: 「相談待ちの idle」と判定したら、上記(1)「下り=指示」の手順(`herdr agent prompt <agent-name> "<回答>"`)で回答を返し、W-088 のとおり `working` への遷移を確かめる。続けて、回答した【相談】の手紙を `ack` で消してから(W-107)、`worker_wait.sh` を流し直す。手紙を残したまま流すと、`worker_wait.sh` は同じ手紙を見つけてすぐに返る(詳細: Troubleshooting「相談待ち idle と完了 idle の判別」参照)

#### (3) 上り=内容

作業者からの報告内容そのもの(進捗・完了・気づき)を受け取るチャネル。内容の正は作業者の会話で、司令塔は手順5(2)の `worker_wait.sh` が返ったら `herdr agent read <agent-name> --source recent --lines 50` で会話内容を読みに行く(プル型)。

作業者は完了時、上記のプル型に加えて司令塔の郵便受けに 1 行の【報告】も入れる(`bash ~/.claude/scripts/claude_mail.sh post report <sender> "<用件>"`。作業指示プロンプトの「## 報告」欄に規定。手順4「作業指示プロンプトのテンプレート」参照)。手紙は、司令塔の待ち受けを終わらせる合図であり、内容の正ではない(#958)。手紙が置けなかったときは、`worker_wait.sh` が `no_mail` で返り、司令塔は会話を読む。#947 より前は、作業者が `herdr agent prompt` で司令塔の pane の入力欄に push を送っていた。push は決定者が打っている途中の文に連結して届き、決定者の決定と取り違えられたので、郵便受けに替えた(#913)。切り替えの前の作業指示で動いている作業者は、まだ push を送ってくることがある。

作業者はこれとは別に、完了を待たず判断に迷った時点で郵便受けに【相談】を入れることがある(`post consult`。作業指示プロンプトの「## 相談」欄に規定。手順4「作業指示プロンプトのテンプレート」参照)。【報告】が完了時の事後報告なのに対し、【相談】は判断時点でのエスカレーションで、置いた後に作業者がターンを終えて `idle` 化する点が異なる。作業者が自分の推奨案で進めるのは、【相談】を置けなかった(`post` の終了コードが 0 以外の)ときだけである(#913 の決定 8)。判別と応答の手順は上記(2)「相談 idle の判別」を参照。

**Constraints:**
- [W-106] **MUST**: 手紙と `blocked` の検知は `worker_wait.sh`(手順5(2))で行う。手紙は、それだけでは司令塔のターンを起こさない。待ち受けの外で郵便受けを読むときは、司令塔は `bash ~/.claude/scripts/claude_mail.sh list --no-sync --kind consult,report` を使う。`post` は同期せずに置くので、同じ機械の worker の手紙は `--no-sync` で atuin の同期を省いても読める。決定者が何かを送ったときは UserPromptSubmit の hook が、セッションを始めたときは SessionStart の hook と /wtload が、未読の手紙を司令塔に渡す(#913 の「移した後の流れ」)
- [W-107] **MUST**: 【相談】【報告】の正は worker の会話内の報告(プル型で回収する側)で、郵便受けの手紙は用件 1 行の要約である(用件の形は `<branch>: <一行サマリ>（<PR URL>）` などで、種別は `list` の行の頭の【相談】【報告】が示す)。司令塔は、手紙を扱い終えたら(【相談】に回答したら、【報告】の PR を受け取ったら)、`list` の行の末尾に出る `bash ~/.claude/scripts/claude_mail.sh ack <宛先> <キー>` で消す。消さない手紙は、次のセッションの SessionStart の hook と /wtload が出し続け、【相談】は /wtclose の検問も注意として出す
- [W-108] **MUST NOT**: 郵便受けに【報告】が無いことを理由に、作業者の完了報告そのものを止めない(待たない)。`post` はベストエフォートで、作業者は終了コードが 0 以外なら会話内報告のみに縮退する
- [W-129] **MUST**: 同じプロジェクトに司令塔が 2 つ在るとき、2 つの司令塔は同じ郵便受け `commander-<project>` を読む(宛先は herdr の名前でなくプロジェクトで決まる)。司令塔は、差出人が自分の起こした worker の名前(W-128 で作業指示に埋めた名前)の手紙だけを扱い、ほかの差出人の手紙は ack しない。ほかの司令塔の worker の手紙を消すと、その司令塔が読む前に手紙が無くなるためである

### 6. PR のマージ世話

作業者から PR 作成の完了報告(`idle`)を確認したら、司令塔はマージ可否を判断する(背景: #355)。関所の確認とマージの実行のコマンドと決まりの正は、`~/.claude/agents/secretary.md` の定型 2「gh の関所の取り直し」・定型 3「マージ」・「罠」である。

**Constraints:**
- [W-109] **MUST**: 関所の確認とマージの実行は、`subagent_type: secretary` に委ねる。マージを委ねるのは、決定者の OK が在るときだけである(プロンプトに対象の PR の一覧と「決定者の OK を取った」ことを書く)。secretary が関所を通さずに返した PR は、次の 3 つの決まりで扱う
- [W-110] **MUST**: 未解決の review thread が1件以上あれば、CI結果を待たずに即エスカレーションする(作業者へ差し戻すか、ユーザーに報告する)
- [W-111] **MUST**: 未解決の review thread が0件なら、required checks の完了を待つ
- [W-112] **MUST**: `DIRTY`(コンフリクトあり)なら、作業者に rebase/merge を差し戻すか、ユーザーにエスカレーションする

W-139〜W-142 は、合議による差分の審査の決まりで、足したときから `references/quorum.md` に置いた(本体には発火の決まりと番号を置いた)。合議の全体の説明は、手順 4 の「計画の審査(合議)」にある。

- [W-139] **MUST**: 司令塔は、関所の確認を secretary に委ねるときに、PR ごとに「合議を呼ぶ」か「合議は呼ばない」(`--no-quorum` の作業単位)かと、合議の JSON を置くディレクトリ `${XDG_STATE_HOME:-$HOME/.local/state}/quorum_review` をプロンプトに書く。差分の審査は、secretary が定型 2 の中で `quorum_review.sh pr` を呼んで行う。スクリプトは、渡されたディレクトリの下に、リポジトリごとのディレクトリ(名前は、本体のルートの basename と、ルートの絶対パスの SHA-256 の先頭 12 桁から作る)を作り、JSON・失敗の印・lock のファイルをそこに置く。司令塔はどのリポジトリでも同じディレクトリを渡すので、fork のように PR 番号と先頭のコミットが同じでも、別のリポジトリの JSON を再利用しないためである。マージを委ねるとき(secretary の定型 3)には、司令塔は合議の指示を渡さない。secretary は、合議の指示が無い PR では、合議を呼ばずにそのことを戻りに書き、関所の確認とマージを続ける。合議は関門ではない(W-133)ので、指示が無いことでマージを止めないためである。JSON の置き場をセッションをまたいで残るディレクトリにするのは、スクリプトが「審査が済んだか」をそこに保存した JSON から導くためである。セッションごとに替わるスクラッチパッドを渡すと、セッションが替わった後の関所の取り直しで、同じ先頭のコミットがもう一度審査される。この置き場は vault の外なので、vault に書かない secretary が書ける。司令塔は、`--focus` に渡す文や自分の見立てを secretary に渡さない(実装した側の見立てを、審査する側に渡さないため)。「`--retry` を付ける」と渡すのは、失敗の印で `unavailable`(`cached=1`)が返った PR を、司令塔が呼び直すと決めたときだけにする
- [W-140] **MUST**: 司令塔は、決定者にマージの可否を聞くときに、投票の内訳を必ず添える。内訳は、結果の行の `json=` の JSON から読んだ、モデルごとの票(`votes[].model` と `verdict`)・否認の票の理由(`reasoning`)・統合の結論(`synthesis.conclusion`)である(合議が不成立の回の JSON には、統合の結論が無い)。投じられた票に数えられなかった票は、モデルを名指しし、`verdict` の値(`no_verdict` は判定行の無い応答、`model_error` は応答を得られなかったモデル、`abstain` は棄権)と、その票が承認にも否認にも数えられていないことを書く。合議が成立した回でも書く。`review` は、応答の最後の空でない行だけから判定行(`VERDICT: APPROVE` か `VERDICT: REJECT`)を読み、判定行の無い応答(前置きや道具の呼び出しの文だけの応答)を、否認ではなく `no_verdict` の票にする。この票は、投じられた票にも定足数にも数えられない。成立した回でも書くのは、定足数が過半数で、1 つのモデルが欠けたまま成立する回が在るためである。決定者は、どのモデルが欠けた審査かを読んで、マージの可否を決める。集計(`result=`)と統合の結論が食い違うときは、片方に寄せず、両方をそのまま見せる。合議の結果は関門ではない(W-133)ので、マージの可否を決めるのは、内訳を読んだ決定者である
- [W-141] **MUST**: 司令塔は、差分の JSON(結果の行の `json=` のパス)を、作業記憶に `<YYYYMMDD>-quorum-<branch-slug>-diff.json` の名前で写す。secretary は vault に書かないので、スクリプトは JSON を vault の外に保存する。作業記憶に写すと、決定者と次のセッションの司令塔が内訳を読み直せる
- [W-142] **MUST**: `--no-quorum` で合議を外した作業単位が残ったまま、セッションを締めるときと、途中の状態を書き出すとき(手順 9)は、司令塔は、状態ファイルの「次の入口」に `- <ブランチ名> は --no-quorum で合議を外した。関所を委ねるときは「合議は呼ばない」と渡す` の形で 1 行書く。PR が在る作業単位では、ブランチ名の後ろに `(PR #<番号>)` を足す。ブランチ名を先に書くのは、PR がまだ無い作業単位でも書けるようにするためである。合議を外したことは、git にも GitHub にも痕跡が残らない。合議は既定で付くので、次のセッションの司令塔がこれを知らないと、外したはずの作業単位で合議が呼ばれる。「残っているもの」の行の補足に書いても `/wtclose` の検問の条件には触れないが、`/wtload` が出力に写すのは「次の入口」だけで、補足は写さない。そのため「次の入口」に書く。検問は「次の入口」が空でないことだけを確かめるので、この行は検問の条件に触れない。`/wtload`(`wtload.py`)は、「次の入口」の行のうち `--no-quorum` の字を持つ行を、作業単位のかたまりより先に `注意:` の行として出し、「次の入口」の写しにもそのまま残す(#1021)。司令塔が、作業単位に手を打つ前に、この行を読めるようにするためである。前は、司令塔が「次の入口」に進む前に作業単位に手を打つので、この行が在っても、外した作業単位で合議が 1 回呼ばれることがあった。`wtload.py` は、行の中の `--no-quorum` の字を目印にするので、司令塔は、この字を書き換えない。注意の行は、状態ファイルが古いときにも出る(出さないと、決定者の指示に反して差分を外のモデルに送ることになるため)

#### 差し戻しの渡し方

この節の決まりは、本体から `templates/verdict.md` に移した(本体には発火の決まりと番号を残した。#931)。

Copilot などのレビュー指摘を作業者に差し戻すとき、司令塔は判定表を作業記憶(手順4「作業物の置き場」参照)にファイルとして置き、1 行の `agent prompt` で渡す(#725)。差し戻しの文面をその場で組み立てると、thread id や「直さない理由」が会話にしか残らないため。2026-10-19 の PR #721 の運用では、司令塔が Copilot の未解決 thread 5 件の判定表を置いて 1 行で渡し、作業者は修正・テスト追加・5 thread への返信と resolve・PR 本文の更新・CI 待ち・【報告】の push まで自走した(司令塔の介入は 0 回)。

**Constraints:**
- [W-113] **MUST**: 未解決の review thread を作業者へ差し戻すときは、司令塔が各 thread を読んで判定(直す・一部直す・直さない)を決め、判定表を作業記憶に `<YYYYMMDD>-verdict-<branch-slug>.md`(frontmatter の `kind: verdict`。ファイル名と frontmatter の規約は手順4「作業物の置き場」に従う)として書く。表の列は、場所・thread id・判定・やること(足すテストを含む)にする。thread id は `reviewThreads(first:100){nodes{id isResolved line}}` の GraphQL で引ける。判定表に載せると作業者が引き直さずに済む
- [W-114] **MUST**: 判定表の「手順」に、返信と resolve のコマンド(`gh api graphql` の `addPullRequestReviewThreadReply` と `resolveReviewThread`)、新しいコミットを積む(amend しない)こと、PR 本文の更新、CI 待ち(テンプレートの `## 制約` の CI 待ちの行と同じく、`ci_wait.sh` を run_in_background で呼び、最後の 1 行と終了コードで成否を読む形)と、郵便受けへの【報告】(`bash ~/.claude/scripts/claude_mail.sh post report <sender> "<用件>"`。`<sender>` は作業指示と同じ差出人。#947)を書く
- [W-115] **MUST**: 差し戻しは手順5(1) の手順で送る(context 300,000 トークンの確認を含む)。起動プロンプトは「<判定表の絶対パス> をあなた自身が読み(サブエージェントに委任しない)、PR #<番号> のレビュー対応として忠実に実行してください。」の 1 行にする
- [W-116] **SHOULD**: 「直さない」判定は、thread に理由を返信して resolve させる。仕様の読み違いによる指摘は、コードではなく docstring や docs の明文化で応える

### 7. 自己更新(Self-update)

この節の置き場の順と W-117〜W-120 は、本体から `references/self_update.md` に移した(W-121 と同期の決まりは本体に残した。#931)。

運用中に踏んだ罠・バグ・環境摩擦の知見を、該当する skill/command の SOP に還流するプロトコル(背景: #358)。入力は以下のいずれか:
- 作業者からの気づき報告(作業指示プロンプトの「## 報告」欄。手順5(2)で `idle` 確認時に読む)
- `/wtclean` の供養ステップ(手順6「知見の回収(供養)」)で抽出された Issue 候補
- 司令塔自身の運用ミス(例: pane-id の宛先誤り、ローカル main 更新漏れ)

再発防止の知見を起案するときは、次の優先順で置き場を決める。

- 1 番目は機械強制層（`*.sh`・`*.py`・`tools/*`・hook で機械的に判定・強制できるもの）とする。
- 2 番目は実務代行層（`agents/secretary.md` に任せられる定型オペレーション）とする。
- 3 番目はオンデマンド参照層（異常時の事典である `references/troubleshooting.md`、設計根拠である `references/rationale.md`、雛形である `templates/`）とする。
- 4 番目は常駐判断層（毎回必ず踏む判断分岐のみを置く `SKILL.md` 本体。25,000 バイト・300 行の上限を超えない範囲に限る）とする。

**Constraints:**
- [W-117] **MUST**: 司令塔はフィルターを適用する。「再発しうる」かつ「タスク横断的」な知見のみを対象とし、1回きり・タスク固有の知見は対象外とする(過学習による SOP 肥大化の防止)
- [W-118] **MUST**: フィルターを通過した知見は、該当する skill/command の diff 案(Constraint 追記または Troubleshooting 追記)として Issue 化する
- [W-119] **MUST**: フィルターを通過した教訓を Issue 化する際、llm/context/outcomes.md(未整備の場合は Issue #395 を参照)の外部アウトカム①-③のどれに効くか(どれでもなければ『プロセス改善のみ』)を Issue 本文に1行で明記する
- [W-120] **MUST**: 実装は issue-first(まず Issue 化)→ 作業者へ委任 → PR 作成 → 人間レビュー・マージ、という既存ゲート(手順4)と同じフローを通す
- [W-121] **MUST NOT**: 司令塔・作業者が自分でマージしない。自己更新は「自己起案」であって「自己マージ」ではない(自分の行動規範を自分で書き換えるループは、誤った教訓の一般化が全後続エージェントに複利で効くため、人間ゲートを安全弁として維持する)

### 8. 引き継ぎモード(worker 交代)

手順5(1) の 300,000 トークンの Constraint で「(b) 新 worker へ引き継ぐ」を選んだ場合の実行手順。前任 worker への引き継ぎ指示、HANDOFF.md の様式、後任 worker のブリーフ、HANDOFF.md のライフサイクルを規定する(2026-08-02 の実戦運用を標準化。背景: #553)。

司令塔は、引き継ぎを選んだときに `~/.claude/skills/wt/references/handoff.md` を Read し、そこに書かれた手順に従う。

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
- [W-122] **MUST**: 司令塔は、ターンの最初には hook が足した行の `<n>k tokens` で自分のトークン数を確かめる。ターンの途中の節目(worker の完了報告を処理したときと PR をマージしたとき)では、司令塔は上記の `herdr-ctx self </dev/null` を実行して今の値を読み直す。どちらも出ないとき、または出た行に `<n>k tokens` が無いときは、司令塔はトークン数を読めなかったものとして扱い、上記の `herdr pane read` で自分の pane の末尾のステータスラインを読む。`herdr-ctx self` は、`herdr-ctx` が入っていない機械、セッションの最初の API 応答の前、`/compact` の直後に何も出さない。hook の行は、sidecar が別のセッションのものであるときにも出ない(`tools/herdr-ctx/README.md` の「### self」参照)
- [W-123] **MUST**: context が 600,000 トークン以上になったら、司令塔は途中の状態を状態ファイルに書き出し、新しいセッションで続けるか締めるかをユーザーに相談する。`herdr-ctx self` は、名前が `commander-` で始まる agent の context が 600,000 トークン以上のときに 2 行目の助言を出す。手順書と hook の助言が違う数字を言うと、司令塔がどちらに従うかで迷う(#808)。600,000 という値と、割合でなくトークン数で持つ理由は、手順4「worker の自動の要約の窓と context の閾値」の司令塔の歯止めの段落に書いた(#890)
- [W-124] **MUST**: 状態ファイルの置き場と書式は、`~/.claude/skills/wtclose/SKILL.md` の「状態ファイルの書式」節に従う。司令塔はこの節を Read ツールで読む
- [W-125] **MUST NOT**: 途中の書き出しのために `wtclose` を Skill ツールや `/wtclose` で呼ばない。呼んだ時点で締めの検問(Stop hook)が登録され、締めの条件がそろうまでターンを終えられなくなる
- [W-126] **MUST**: hook の行も `herdr-ctx self` の出力も出ておらず(または出た行に `<n>k tokens` が無く)、ステータスラインも切り詰められて 💭 の値が読めない場合、司令塔は使用率を推測で埋めず、閾値に達したものとして書き出す(Troubleshooting「ステータスライン切り詰めで 💭 が読めない」参照)
- [W-127] **MUST**: 締めるときは `wtclose` を呼ぶ。途中の書き出しは締めの代わりにならない

