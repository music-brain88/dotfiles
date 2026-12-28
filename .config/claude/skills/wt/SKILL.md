---
name: wt
description: "タスクの説明からブランチ名を自動生成し、herdr の worktree + workspace を立ち上げ、必要なら作業担当エージェントに委任する。ユーザーが新しい作業を始めたい・worktree を切りたい・「/wt」と言った時に使う。"
---

# Worktree 作成 (herdr)

## Overview
続きは `wtload`、締めは `wtclose` で行う。

## Parameters
- タスク説明(必須): `/wt` に続く自然文
- `--no-quorum`(任意): 合議の審査(`copilot-quorum review`)を外す。既定は付ける

## Steps
末尾の `[W-nnn]` は `~/.claude/skills/wt/references/constraints.md` の同じ番号の全文を指す。根拠は同じ場所の `rationale.md` に在る。

### 1. リポジトリの確認
- MUST: `git rev-parse --show-toplevel` でルートを確かめ、git リポジトリでなければ中断して知らせる[W-001][W-002]

### 2. ブランチ名の生成
- MUST: conventional commit の type(`feat/` `fix/` `chore/` `ci/` `docs/` など)を prefix にする[W-003]
- SHOULD: prefix の後は英語の snake_case で 2〜4 語にし、迷ったら `feat/` か `fix/` にする[W-004][W-005]
- MUST: `git branch --list <name>` で重複を確かめ、重複したら接尾辞を変える[W-006][W-007]

### 3. worktree + workspace の作成

#### 司令塔の起動
```fish
claude
```
- MUST: `--autocompact` を付けずに素の `claude` で起動する(`--model`・`-c` などは可)[W-008]
- MUST NOT: `CLAUDE_CODE_AUTO_COMPACT_WINDOW` をシェルに export しない[W-009]

#### 司令塔の自己命名
```bash
bash ~/.claude/skills/wt/commander_rename.sh
```
stdout と終了コードの意味はスクリプトの先頭のコメントに在る(失敗の理由は stderr)。
- MUST: 名前はこのスクリプトで付け、`herdr agent rename` を手で打たない。規則はスクリプトとこの説明を一緒に直す[W-010]
- MUST: 自分の pane は `$HERDR_PANE_ID` で識別する[W-011]
- MUST: 名前の元 `commander-<repo名>` の直し方・19 文字での切り詰め・`--suffix` の制限(終了コード 64)はスクリプトが持ち、司令塔は名前を組み立てず出力(元は `--base`)を使う[W-012][W-013][W-014][W-015][W-016]
- MUST: `/wt` のたびに worktree を作る前にスクリプトを呼ぶ。スクリプトは自分の pane が既に持つ `commander-<repo名>` か `commander-<repo名>-` で始まる名前を出し、無ければ `-2`・`-3`…と試して `agent_name_taken` でない最初の名前を採る(ほかの失敗は終了コード 1)[W-017][W-018]
- MAY: 同じリポジトリで司令塔が複数動くときは `--suffix <語>` を付けてよい[W-019]
- MUST: 終了コード 1 なら古い pane を閉じるかを利用者に相談し、2 で herdr の外なら herdr の pane で呼び直す[W-021]
- MUST NOT: 自分の pane 以外(作業者など)の名前を書き換えない[W-022]
```bash
herdr worktree create --cwd <repo-root> --branch <branch-name> --base main --focus
```
- MUST: 作る前に `git fetch origin && git merge --ff-only origin/main` で main を最新にし、ベースは `main`(ユーザーの指定があればそれ)にする[W-023][W-024]
- MUST: worktree のパスと workspace ID を報告し、応答の `result.root_pane.pane_id` を手順4の split 元として控える[W-025][W-026]

#### worktree の準備
- MUST: 作成直後に全部の `.mise.toml` を trust する: `find <worktree-path> -name .mise.toml -not -path '*/node_modules/*' -not -path '*/target/*' -exec mise trust {} \;`[W-027]
- MUST: allowlist を置く: `mkdir -p <worktree-path>/.claude && cp ~/.claude/templates/wt-settings.local.json <worktree-path>/.claude/settings.local.json`[W-028]

### 4. エージェントの起動(任意)

#### 指示書の材料集め(Explore)のモデル
- SHOULD: Explore の `model` は `opus` にし、実装制約(置き場・鍵の材料・`cfg(test)`・docs のドリフト)まで洗うときだけ `fable` にする[W-029]
- SHOULD: 報告の長さは数えられる制約(引用 N 本・1 節 M 行まで)で書く[W-030]
- MUST: 報告の行番号は `sed -n` / `grep -n` で標本検査してから写す[W-031]

#### GPG パスフレーズキャッシュの事前チェック
委任前に worker pane が pinentry なしで署名できるかを確かめる:
```bash
bash ~/.claude/skills/wt/gpg_cache_check.sh
```
stdout(`cached=1` は署名が通った、`cached=0` は失敗した)と終了コードの意味はスクリプトの先頭のコメントに在る(失敗の理由は stderr)。
- MUST: 判定はこのスクリプトで行い(手書きのワンライナーにしない)、判定の手順(`--pinentry-mode error` の試しの署名 1 回)はスクリプトとこの説明を一緒に直す[W-032][W-033]
- MUST: KEYINFO の `[S]` の cached の列で判定する方式に戻さない[W-034]
- MUST: 終了コード 2 なら推測せず、stderr の理由を添えて確かめられなかったと報告する(時間切れは `cached=0` と別)[W-035]
- SHOULD: `cached=0` なら、ユーザーに `echo test | gpg --clearsign -o /dev/null` での温めを頼む[W-036]
- MAY: 温めは委任と並行してよい(worker のコミットより前が望ましい)[W-037]

#### 作業物の置き場(作業記憶)
指示書・判定表・報告・供養ログは作業記憶に、wait のログはスクラッチパッドに置く。場所は次で求め、md には下記の heredoc の frontmatter を付ける:
```bash
wb="$(bash ~/.claude/skills/wtclose/close_gate.sh --where workbench_dir)" && mkdir -p "$wb"
```
- MUST: `kind` は `brief`・`verdict`・`report`・`memorial`・`handoff` のどれかにし、`index` は使わない[W-038]
- MUST: `unit` はブランチ名にし、PR 番号なら `"#663"` と引用符で囲む[W-039]
- SHOULD: 複数のリポジトリを束ねる記憶では `unit` に修飾子を付ける(`"owner/repo#663"`)[W-040]
- MUST: ファイル名は `<YYYYMMDD>-<kind>-<ブランチ名の / と _ を - に置き換えたもの>.md` にし、重なれば `-2` を付ける[W-041]
- MUST NOT: 作った後で別のフォルダへ移さない[W-042]
- MUST: 次のセッションでも読む作業物は状態ファイル・セッションノート・メモリのどれかからリンクする(辿れず 14 日を過ぎると検問が候補に出し、ユーザーの OK で消す)[W-043]
- MUST: `--where` が失敗する機械では自分のスクラッチパッドに置く[W-044]

#### pane の用意とエージェント起動
pane を割る:
```bash
herdr pane split --pane <split 元の pane-id> --direction down --cwd <worktree-path>
```
作業指示を書く:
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
`--no-quorum` が無ければ、ここで指示書を合議に流す(下記「計画の審査(合議)」)。その後、別の Bash で `result.pane.pane_id` に起動プロンプトなしで起動する(1 段目):
```bash
herdr agent start claude-<branch-name 由来のユニーク名> --kind claude --pane <new-pane-id> -- --model <model> --effort <effort> --permission-mode auto --autocompact 400k
```
起動プロンプトを名前宛てに送る(2 段目):
```bash
herdr agent get claude-<branch-name 由来のユニーク名>
herdr agent read claude-<branch-name 由来のユニーク名> --source visible

herdr agent prompt claude-<branch-name 由来のユニーク名> "<作業記憶のディレクトリ>/<YYYYMMDD>-brief-<branch-slug>.md をあなた自身が読み(サブエージェントに委任しない)、その内容全体をあなたへの作業指示として忠実に実行してください。" --wait --until working --until blocked
```
- MUST: split 元の `--pane` は、1 人目は手順3の `result.root_pane.pane_id`、同じ worktree の 2 人目からは直前の担当の pane(`herdr agent get` の `result.agent.pane_id`。その pane が既に `done` で始まる tab に居れば、同じ workspace の `done` で始まらない tab の pane)にし、`$HERDR_PANE_ID` にしない[W-045]
- MUST: 2 人目からは、割った後に、終わった担当(`idle`・`done`)を `bash ~/.claude/skills/wt/worker_shelve.sh <名前>...` で `done` の tab へ移し、最後の 1 行 `result=…` と終了コードで読む。`herdr pane move` を自分で組み立てず、`skipped:` の担当(動いている)は移さない[W-143][W-144][W-145]
- MUST: `pane split` には `--cwd` と `--direction down` を付ける[W-046][W-047]
- MUST: split 直後に起動せず、`herdr pane process-info --pane <new-pane-id>` の `result.process_info.foreground_processes[].name` がシェルになってから起動する(数秒待って再試行)[W-048]
- MUST NOT: `agent start` に `--workspace` / `--cwd` / `--split` / `--focus` と、`--` の後の起動プロンプトを渡さない(pane は `--pane`)[W-049][W-051]
- MUST: `--kind claude` を使い、`--` の後は実行ファイル名を除いた引数だけにする[W-050]
- MUST: 2 段目の前に 1 段目の終了コード 0・`result.agent.name` が付けた名前で `result.agent.interactive_ready` が `true`・`herdr agent get` の成功と、`herdr agent read` でメニューと入力欄の未送信テキストが無いことを確かめ、`timeout` か `agent_not_found` なら 2 段目を送らず troubleshooting.md の回復手順に従う[W-052]
- MUST: 作業指示は inline せずファイルに書き、起動プロンプトは上のコードの 1 行(パスは `$wb` を展開した絶対パス)にして「あなた自身が読み(サブエージェントに委任しない)」を削らない[W-053][W-054]
- MUST: 2 段目には `--wait --until working --until blocked` を付ける[W-055]
- MUST: 2 段目の後は戻り値(`agent_prompt_stalled`・`timeout`)によらず `herdr agent get` で読み、`working` なら手順5(2)の待ち受けを流し、`blocked` なら Enter で追撃せず知らせ、ほかはメニューが無いのを見て Enter で追撃する[W-056]
- MUST: エージェント名は、ブランチ名の prefix を除き `_` と `/` を `-` にして `claude-` を前置し、32 文字を超えたら単語を間引く[W-057]
- MUST: `--model` は下記「作業者モデルの選択基準」で決め、ユーザーの指定があれば従う[W-058]
- MUST: `--permission-mode auto` と `--autocompact 400k` を付けて起動する[W-059][W-061]
- MUST NOT: `--dangerously-skip-permissions` を使わない[W-060]
- MUST: blocked は代理承認せず、即検知して人間に知らせる[W-062]
- MUST: auto mode の起動がハーネスに拒否されたら、AskUserQuestion 等でユーザーの許可を取って再実行する[W-063]
- MUST NOT: タスクが曖昧なら起動しない。MUST: その場合は workspace の準備完了だけ報告する[W-064]

#### 作業者モデルの選択基準
ファイル数より、作業者に委ねる判断の量・完了条件の検証可能性・挙動への影響で決める:

| モデル | 使いどころ |
|---|---|
| `claude-opus-5-5`(既定・暫定) | 仕様の読み解き・選択肢の比較・食い違いの実測と【相談】が要るタスク。影響の大きい 1 ファイルも |
| `claude-sonnet-5-5` | 手順・完了条件・検証方法が明確で解釈の余地が小さいタスク(effort medium 相当)。機械的な置換 |

- MUST: 既定は手順 7 で見直し、単発の失敗で戻さず、所要時間・差し戻し回数・費用を Sonnet 作業者と比べて Issue で再評価する[W-065]
- SHOULD: 解釈の余地が小さい定型タスクは `claude-sonnet-5-5` にする[W-066]

#### effort の選択基準

| effort | 使いどころ |
|---|---|
| medium | 定型・機械的な変更(bump・typo・設定1行) |
| high | 通常の実装タスク(迷ったらこれ) |
| xhigh | 難しい実装・複数ファイルにまたがる変更・設計判断を含むタスク |

- MUST NOT: `low` は使わない[W-067]
- SHOULD: `medium` 以下では Sonnet 作業者が literal に読むので、完了条件を具体的に書く[W-068]

#### worker の自動の要約の窓と context の閾値
worker の窓は 400k、追加の作業ラウンドを止める閾値は 300,000 トークン(手順5(1))、司令塔の歯止めは 600,000 トークンで、どれも割合でなくトークン数で持つ。300,000 は決定者が決めた上限なので、司令塔はこれより上げない。司令塔は歯止めを決めるとき、起動直後の固定費を先に引いて作業に使える量を見積もる。`herdr-ctx` の窓のずれの助言を受けた worker は、司令塔へ知らせる。
- MUST: 閾値か worker の窓を変えるときは、`references/thresholds.md` を Read して、一覧のファイルを同じ PR でそろえる[W-069][W-070]

#### 同一ファイルの並列編集(区画分け)
同じファイルへの独立した追記で 1 worker の context が逼迫するなら、区画に分けて並列で編集させてよい。
- MUST: 区画に分けるときは、指示書を書く前と両 PR が出たときに `references/parallel_edit.md` を Read して従う[W-071][W-072][W-073][W-074][W-075][W-076][W-077]

#### 作業指示プロンプトのテンプレート
作業指示は `templates/worker-brief.md` を Read し、4 つのバッククォートの囲みの中を埋める。
- SHOULD: 背景と完了条件を具体的に書く[W-078]
- MUST: `## 制約` の context の閾値(300,000 トークン)と要約の後の読み直しの 2 行を削らない。値を下げるときはその行に理由を 1 行足す[W-079]
- MUST: 指示書は `templates/worker-brief.md` の前書きの file:line の決まりに沿って書き、読む量の上限の数字だけで済ませない[W-080]
- MUST: テンプレートの差出人 `<sender>`(2 箇所)には worker の herdr の名前を、名前が無ければブランチ名の `/` を `-` にした名前を埋める[W-128]

#### 計画の審査(合議)
- MUST: `--no-quorum` が無ければ、指示書を書いた後、`herdr agent start` の前に `references/quorum.md` を Read し、指示書を合議に流す。結果は関門にしない[W-133][W-134][W-135][W-136][W-137][W-138]

### 5. 対話プロトコル(委任後の監視と対話)

#### (1) 下り=指示
追加の指示と【相談】への回答は `herdr agent prompt <agent-name> "<追加指示のテキスト>"` で送る。
- MUST: 宛先は手順4のユニーク名で、実行前に確かめる[W-082][W-083]
- MUST: 送信前に `herdr agent read` で見る。メニュー表示中は `agent prompt` を使わない。blocked は代理承認せず、即検知して人間に知らせる。選択肢を確定するときは `herdr pane send-keys <pane-id> Enter`(pane-id は都度 `herdr agent get` で引く)を使い、ダイアログの操作後は数秒置いて消えたのを確かめてから次を送る[W-084]
- MUST: `agent prompt` は未送信テキストの後ろに連結して送るので、【相談】【報告】の無い未送信テキストは placeholder か実入力かを判別するまで送らない[W-085]
- MUST: placeholder((a) ターン終了直後の最終出力の続き、(b)【相談】【報告】が無い、(c) 取り直すと変わる)なら送ってよく、実入力(ターンをまたいで残る・ユーザー在席)はユーザーに確かめるか送達を待つ。判別に迷えばユーザーに確かめ、不在なら連結されうる文言を会話に残して送る[W-086]
- SHOULD: 判別はまず `herdr pane read <pane-id> --source visible --format ansi | grep -a '❯' | tail -1 | cat -v` で、`❯` の後が `^[[0m^[[2m` の薄字だけなら placeholder とし、`^[[2m` が見当たらなければ (a)〜(c) に戻る[W-087]
- MUST: 送信後は `herdr agent get` で `working` を確かめ、`working` にならずテキストが残れば、メニューが無いのを確かめて `herdr pane send-keys <pane-id> Enter` で submit する[W-088]
- MUST: 追加の作業ラウンドの前に、`herdr-ctx list | jq -c 'select(.name == "<agent-name>") | {ctx_tokens, pct, stale, session_match, note}'` の `ctx_tokens` が 300000 未満かを確かめ、以上なら送らず (a) 直接対応か (b) 引き継ぎ(手順8)を選んで報告する[W-089]
- MUST: `pct` か `ctx_tokens` が null・`note` が付いている・`session_match` が false のどれかか、`herdr-ctx` が無いか対象の worker の行が無ければ、ステータスラインの 💭(`herdr agent get` で pane-id を引き `herdr pane read <pane-id> --source visible` の末尾行。トークン数に換算しない)が 30% 未満なら送り、30% 以上か読めなければ (a) か (b) にする[W-090]
- MUST: `stale` が true なだけでは値を疑わない[W-091]
- MAY: `--wait` / `--until <STATUS>` / `--timeout <MS>` で送信と待ちを畳んでよい[W-092]

#### (2) 上り=イベント
指示か回答を送ったら、ターンを終える前に、その worker の `worker_wait.sh` が裏で動いていなければ、次を `run_in_background` で流す。動いていれば、それを使い続ける[W-130]:
```bash
bash ~/.claude/skills/wt/worker_wait.sh <agent-name>
```
`worker_wait.sh` は、worker が CI の待ちなどで休んでも、手紙が届くまで待つ。終わったら、最後の行の `result=` で分ける[W-131]:

| `result` | 司令塔がやること |
|---|---|
| `mail` | 手紙と、W-102 のコマンドで会話を読む。`ack` の後、worker がまだ働いているか後で動き出すなら、流し直す |
| `blocked` | 代理承認せず、人間に知らせる |
| `no_mail` | 手紙が無いまま 25 分休んでいる。会話を読み、下記で判別する |
| `gone` | `herdr agent list` で worker を探す |
| `timeout` | 同じ待ち受けを流し直す[W-100] |
| `herdr_error` | `herdr agent get` で herdr と worker を確かめ、要るなら流し直す[W-100] |

- MUST: Stop hook が「裏の待ち受けが無い」と止めたら、出たコマンドを流す。待たなくてよい worker なら、そのままターンを終える[W-132]
- MUST NOT: 定期ポーリング(`herdr pane list` 等のループ)をしない[W-096]
- MUST: 待ち受けと read は手順4のユニーク名を直接指す。名前の無い worker は、待ち受けに `<pane-id> <差出人>` を渡す[W-095]
- MAY: 特定のステータスだけを待つとき(手紙は不可)は、`herdr agent wait <agent-name> --until <STATUS>` を裏で流す(`herdr wait agent-status` は使わない)。出力は、自分のスクラッチパッドの下の `<agent-name>` を含む名前のファイルに書く[W-097][W-098][W-099][W-093][W-094]

**相談 idle の判別:**
- MUST: 休んでいる worker を完了と断定せず、`herdr agent read <agent-name> --source recent --lines 50` で (1) 末尾近くに `【相談】`=相談待ち、(2) 完了報告=完了、(3) spinner が動き報告が無い=フラップ、(4) spinner が止まり「1 shell still running」で報告が無い=裏の処理の待ち、に分ける[W-102]
- MUST: (1) は手順5(1)で回答し、手紙を `ack` してから、(3) と (4) はそのまま、待ち受けを流し直す[W-105][W-103][W-104]

#### (3) 上り=内容
- MUST: 手紙と `blocked` の検知は `worker_wait.sh` で行う。待ち受けの外で郵便受けを読むときは `bash ~/.claude/scripts/claude_mail.sh list --no-sync --kind consult,report` を使う[W-106]
- MUST: 【相談】【報告】の正は会話で、手紙は要約 1 行である。扱い終えた手紙は行の末尾の `ack` で消す[W-107]
- MUST NOT: 郵便受けに【報告】が無いことで完了報告を止めない(worker は置けなければ会話内報告に縮退する)[W-108]
- MUST: 同じプロジェクトに司令塔が 2 つ在るときは、差出人が自分の起こした worker の手紙だけを扱い、ほかは ack しない[W-129]

### 6. PR のマージ世話
PR 作成の報告を受けたらマージ可否を判断する(関所とマージの正は `~/.claude/agents/secretary.md` の定型 2・3 と「罠」)。
- MUST: 関所の確認とマージは `subagent_type: secretary` に委ね、マージは決定者の OK が在るときだけ(PR の一覧と OK を書いて)委ねる[W-109]
- MUST: 関所を委ねる前に `references/quorum.md` を Read し、合議を呼ぶかどうかと JSON の置き場を secretary に渡す。マージの可否を聞くときは投票の内訳を添え、合議の結果を関所の条件に足さない[W-139][W-140][W-141][W-142]
- MUST: 関所を通らずに返った PR は、未解決の review thread が 1 件以上なら CI を待たずに即エスカレーションし(差し戻すか報告する)、0 件なら required checks の完了を待ち、`DIRTY` なら rebase/merge を差し戻すかエスカレーションする[W-110][W-111][W-112]

#### 差し戻しの渡し方
- MUST: 差し戻すときは `templates/verdict.md` を Read して作業記憶に `<YYYYMMDD>-verdict-<branch-slug>.md` を作り、手順5(1)で(W-089 の 300,000 の確認を含む)1 行のプロンプトを送る[W-113][W-114][W-115][W-116]

### 7. 自己更新(Self-update)
- MUST: SOP に還流する知見(作業者の気づき・`/wtclean` の供養・運用ミス)を Issue にするときは、`references/self_update.md` を Read して置き場の順と Issue の書き方に従う[W-117][W-118][W-119][W-120]
- MUST NOT: 司令塔・作業者が自分でマージしない[W-121]
- MUST: 本体の決まりを変えるときは、`references/constraints.md` の同じ番号の全文を同じ PR で直す。決まりを足すときは、続きの番号を両方に足す

### 8. 引き継ぎモード(worker 交代)
手順5(1) で「(b) 引き継ぐ」を選んだら、`references/handoff.md` を Read して従う。

### 9. 司令塔の context 使用率の自己確認(途中の書き出し)
途中の節目に読む:
```bash
herdr-ctx self </dev/null
```
ステータスラインの 💭 n% は次で読む(窓 1M で 💭 60% が 600,000 トークン):
```bash
herdr pane read "$HERDR_PANE_ID" --source visible
```
- MUST: ターンの最初は hook の行、途中の節目(完了報告の処理とマージの後)は `herdr-ctx self </dev/null` で確かめ、`<n>k tokens` が読めなければステータスラインを読む[W-122]
- MUST: 600,000 トークン以上なら途中の状態を状態ファイルに書き出し、新しいセッションで続けるか締めるかをユーザーに相談する[W-123]
- MUST: 状態ファイルの置き場と書式は `~/.claude/skills/wtclose/SKILL.md` の「状態ファイルの書式」節を Read して従う[W-124]
- MUST NOT: 途中の書き出しのために `wtclose` を Skill ツールや `/wtclose` で呼ばない[W-125]
- MUST: 💭 も読めなければ、推測せず閾値に達したものとして書き出す[W-126]
- MUST: 締めるときは `wtclose` を呼ぶ(途中の書き出しは代わりにならない)[W-127]

## Examples
```
/wt CIのキャッシュが壊れてるのを直したい
```

## Troubleshooting
異常のときは `references/troubleshooting.md` の冒頭の目次から該当の見出しを引いて読む。
