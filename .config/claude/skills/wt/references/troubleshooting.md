# /wt の Troubleshooting

このファイルは、`/wt` の運用で起きた異常と、その対処をまとめたものである。司令塔と worker は、異常に出会ったら、`/wt` の SKILL.md の「Troubleshooting」にある分類と同じ分類を次の目次で引き、そこに並ぶ見出しと同じ名前の節を読む。目次の項目は、節の見出しの字面のままである。本文の中の「下記」「上記」「手順4」のような指し方は、移す前の `/wt` の SKILL.md の中の位置を指す。

- 起動と名前
  - mise trust 忘れ
  - allowlist テンプレートの cp 失敗
  - auto mode 起動の拒否
  - 新規 worker に出る「Teach auto mode about your environment?」ダイアログで blocked になる
  - 長文プロンプトの inline 渡しが拒否される
  - pane split 直後の agent start が agent_pane_busy で拒否される
  - 起動プロンプト付きの agent start が 0.9.1 でタイムアウトし worker に名前が付かない
  - 起動プロンプトのファイル読みを fork サブエージェントに委任して初手で止まる
  - commander-<repo名> の名前衝突
- herdr の入力と pane
  - send-text は単体では実行されない
  - AskUserQuestion メニュー表示中の誤確定事故
  - send-keys Enter が chat 入力を submit できないことがある
  - agent prompt がユーザー由来の pending テキストを置換で消しうる
  - agent prompt が入力欄の未送信のテキストに連結して送信する(herdr 0.9.5)
  - pane-id は非永続
- 監視と状態の判別
  - 利用上限とアカウントの切り替えで worker が止まる
  - wait の即時解決
  - herdr agent wait の done 受理(0.7.5)
  - 旧 agent wait 構文の移行漏れが「blocked 誤判定」として表面化した
  - SendMessage は司令塔に届かない(構造的理由)
  - 相談待ち idle と完了 idle の判別
  - sleep 主体フェーズで idle が完了前に一時発火する
  - レビュー差し戻しラウンドによる worker context の逼迫
  - ステータスライン切り詰めで 💭 が読めない
- PR・CI・マージ
  - BLOCKED は複合ステータス
  - push 直後の CLEAN は仮 CLEAN
  - push 直後の `gh pr checks --watch` が即失敗する
  - 同一ファイルを 2 worker で区画分けして並列編集した(merge-tree で事前確認)
- git と GPG
  - GPG 署名コミットは worker pane から pinentry を出せない
  - keygrip 特定の awk が [E] サブキーを拾ってキャッシュを誤判定する
  - worktree に残った index.lock で git commit が失敗する
- 検証と作業の注意
  - ライブセッション検証時の誤 kill 事故
  - worktree での headless nvim 起動の成否は検証シグナルにならない
  - worktree での headless nvim 隔離検証は XDG_* 5点セット必須
  - 非ASCII・不可視文字(PUA グリフ等)をファイルに書く場合
  - dynamic workflow のオプトインキーワードが作業指示経由で誤発火する

## mise trust 忘れ
mise trust は絶対パス単位で管理されるため、新規 worktree は毎回 untrusted で始まる。忘れると `mise run` が「no tasks defined」で失敗する — #335。

ルートの `.mise.toml` を trust しても、子ディレクトリ(`backend/`・`frontend/` など)の `.mise.toml` は別の設定ファイルなので未信頼のまま残る。2026-10-21、業務リポジトリ A のモノレポで、worker が `cd backend/` と `cd frontend/` の後にこれを 1 回ずつ踏んだ。mise の信頼の確認が出て `cd` の後のコマンドが止まり、`python3` も mise の shim で動かなかった(#737)。auto mode の worker はこの確認に自分で答えられないため、司令塔は worktree の準備で worktree 内の全部の `.mise.toml` を trust する(手順3「worktree の準備」参照)。

## allowlist テンプレートの cp 失敗
`~/.claude` への反映は home-manager 経由で、`mise run nix:switch` を実行しないと `~/.claude/templates/` に反映されない。`cp` が `No such file or directory` で失敗したら、まず nix:switch 漏れを疑う。

## auto mode 起動の拒否
auto mode での起動自体がハーネス(auto mode 分類器)に「ユーザーの明示許可がない」として拒否されることがある。その場合は AskUserQuestion 等でユーザーに auto mode 起動の許可を明示的に確認してから再実行する。

## 新規 worker に出る「Teach auto mode about your environment?」ダイアログで blocked になる
Claude Code のオンボーディングダイアログで、権限要求ではない。司令塔が `herdr pane send-keys <pane-id> esc` で閉じてよい(キー名は小文字 `esc` が正典、`escape` も可。大文字 `Escape` は効かない)。閉じた直後の `herdr agent read` は表示が遅れてダイアログが残って見えることがあるので、数秒置いて再 read し、メニューが消えたことを確認してから次のキーや `agent prompt` を送る。確認せずに `2`+`Enter` を続けて送ると、閉じた後の chat 入力に「2」として submit される(2026-10-01 実例、#528 と同型。#636)。「3. Don't show again」を選べば以後出なくなるが、worker ごとに新規セッションなので毎回出うる。

## 長文プロンプトの inline 渡しが拒否される
`herdr agent start` の `--` 以降(`AGENT_ARG`)に複数行 heredoc の作業指示プロンプトをそのまま渡すと、`invalid_agent_argument: agent arguments cannot be encoded safely for the target shell` で拒否される(2026-07-30、#520 で実機確認)。回避策: 作業指示をファイルとして書き(置き場は手順4「作業物の置き場」の作業記憶。当時はスクラッチパッドだった)、起動プロンプトは「<パス> をあなた自身が読み(サブエージェントに委任しない)、その内容全体をあなたへの作業指示として忠実に実行してください。」の1行にする。#520 の当時は、この 1 行を `agent start` の引数で渡していた。herdr 0.9.1 では起動プロンプト付きの `agent start` がタイムアウトして worker に名前が付かないため、司令塔はこの 1 行を `agent start` には付けず、起動後に名前宛ての `herdr agent prompt` で渡す(手順4「pane の用意とエージェント起動」の 2 段目と、下記「起動プロンプト付きの agent start が 0.9.1 でタイムアウトし worker に名前が付かない」参照)。allowlist テンプレート(手順3「worktree の準備」参照)は「司令塔がタスク指示を置く作業記憶の読み書き」を既に許可しており、この方式と整合している。

## pane split 直後の agent start が agent_pane_busy で拒否される
2026-09-27 の並行運用で、司令塔が `herdr pane split` の直後に同じコマンド列で `herdr agent start` を投げたところ、`agent_pane_busy`(`agent target pane w4V:p2 is not an available shell`)で拒否された(#614)。pane split 直後は pane 内のシェルがまだ起動しておらず、前面プロセスがシェルとして使える状態になるまでラグがあるため、直後の `agent start` はタイミング依存で失敗しうる。同日 2 回発生し(#596・#611 の worker 起動時)、2 回目は 5 秒待ってから同じコマンドを再実行して成功した。`agent_pane_busy` を受けたら失敗扱いにせず、数秒後に同じコマンドを再実行する(2 回目で通る)。予防策として、起動前に `herdr pane process-info --pane <pane-id>` で前面プロセスがシェルになったことを確認する(手順4「pane の用意とエージェント起動」参照)。

## 起動プロンプト付きの agent start が 0.9.1 でタイムアウトし worker に名前が付かない
2026-10-04、herdr 0.9.1(クライアント・サーバーとも)の環境で、司令塔は当時の手順4のとおり、起動プロンプトを `herdr agent start` の引数に付けて worker を起動した。約 30 秒後に `{"error":{"code":"timeout","message":"timed out waiting for agent startup"}}` が返り、worker に名前が付かなかった(#664)。worker 自体は起動しており、起動プロンプトの作業を進めていた。`herdr agent get <名前>` は `agent_not_found` を返し、`herdr agent list` ではその worker が `name: null` で載っていた。司令塔は、pane ID を宛先にして `agent get`・`agent wait`・`agent read`・`agent prompt` を通し、セッションの最後まで pane ID で運用した。

2026-10-05、司令塔は同じ形(`herdr agent start <名前> --kind claude --pane <pane-id> -- --model <model> --effort <effort> --permission-mode auto "<起動プロンプト 1 行>"`)で 5 体の worker を並行に起動し、5 体とも同じ結果になった(5/5 で再現)。5 体とも、約 30 秒(既定の `--timeout 30000`)後に `timeout` エラーと終了コード 1 が返り、直後の `herdr agent get <名前>` は `agent_not_found` を返した。`herdr agent list` では、5 体とも `name: null`・`agent_status: "working"` で、`cwd` は正しい worktree だった。worker は起動プロンプトを受け取って作業しており、うち 1 体が送った【相談】(`herdr agent prompt "commander-dotfiles" "…"`)は司令塔に届いた。同じ日、司令塔は 6 体目を起動プロンプトなしで起動した。`agent start` は約 4.0 秒で終了コード 0 を返し、結果 JSON の `result.agent` には付けた名前・`"agent_status":"idle"`・`"interactive_ready":true` が入っていた。直後の `herdr agent get <名前>` も成功した。続けて司令塔が名前宛ての `herdr agent prompt <名前> "<起動プロンプト 1 行>" --wait --timeout 60000` で起動プロンプトを渡したところ、起動プロンプトは worker に届いた。ただし `--wait` は 60,039 ms 後に `timeout`(`timed out waiting for agent status`)と終了コード 1 を返した。`--until` を省いた `--wait` は `idle` / `done` / `blocked` まで待つので、worker の最初のターンが終わるまで戻らないためである。直後の `herdr agent get <名前>` は `agent_status: "working"`・`interactive_ready: true` を返し、名前も保たれていた。

原因は確かめていない。推測(未検証)は次のとおり: 起動プロンプトを引数で渡すと、worker はすぐ `working` に入る。そのため herdr は「入力待ち(interactive readiness)」を `--timeout` の間に観測できず、タイムアウトする。名前の登録は、起動が成功したときにだけ行われる。`herdr agent start --help`(0.9.1)の文面「The pane must be at its interactive shell prompt. Success means the expected agent was detected in the same terminal and is ready for input.」と、末尾の案内「next: herdr agent prompt <TARGET> <TEXT> --wait」は、この推測と整合する。

司令塔は、手順4の 2 段(起動プロンプトなしの `agent start` → 名前宛ての `agent prompt`)で worker を起動する。それでも `agent start` が `timeout` を返した場合や、起動プロンプト付きで起動してしまった場合は、司令塔は `herdr agent get <名前>` と `herdr agent list` で対象の pane の worker の状態を確かめ、次の 3 つに分けて回復する。2026-10-04 と 2026-10-05 に観測したのは 2 つ目だけで、1 つ目と 3 つ目は観測していない:
1. 名前付きで載っている場合(`herdr agent get <名前>` が成功する)。司令塔は名前を宛先にしてそのまま続ける。起動プロンプトをまだ渡していなければ、司令塔は手順4の 2 段目から行う
2. 名前なしで載っている場合(`herdr agent list` で、対象の pane ID の worker が `name: null` で、`cwd` が対象の worktree)。司令塔は、そのセッションの間、その worker の宛先を名前ではなく pane ID にして手順5を回す(`agent get`・`agent wait`・`agent read`・`agent prompt` は pane ID 宛てで通る。2026-10-04 に 4 つとも、2026-10-05 に `agent prompt` を実機で確かめた)。手紙の待ち受けは `worker_wait.sh <pane-id> <差出人>` の形で流す(W-095)。起動プロンプトをまだ渡していない場合(起動プロンプトなしの 1 段目がタイムアウトした場合)は、司令塔は 2 段目の `agent prompt` も pane ID 宛てで送る。pane ID は非永続なので(下記「pane-id は非永続」参照)、司令塔は pane ID 宛てに送る前に `herdr agent list` で pane ID と `cwd` の対応を確かめ直す
3. 一覧に載っていない場合。司令塔は `herdr pane read <pane-id> --source recent` で pane の状態を確かめる。pane がシェルのプロンプトに戻っていれば、司令塔は手順4の 1 段目をやり直す。それ以外の状態(claude が動いているように見えるのに herdr が検知していない等)では、司令塔は推測で続けず、ユーザーに報告する

どの場合も、司令塔は名前の付かなかった worker を `herdr agent rename` で名付け直さない(手順3「司令塔の自己命名」の MUST NOT)。

worker から司令塔への【相談】【報告】は、`claude_mail.sh post` で郵便受けに入れるので、worker に名前が付かなくても影響を受けない。司令塔は、名前の付かなかった worker の作業指示の差出人に、ブランチ名の `/` を `-` に置き換えた名前を埋める(手順4の W-128。#947)。#947 より前の push も、司令塔の名前を宛先にしていたので影響を受けなかった(2026-10-05 に、名前の付かなかった worker の【相談】が司令塔に届いた)。

## 起動プロンプトのファイル読みを fork サブエージェントに委任して初手で止まる
2026-09-27 の 7 体並行運用で、作業者 1 体(Sonnet 5 / effort high)が当時の起動プロンプト「<パス> を読み、その内容全体をあなたへの作業指示として忠実に実行してください。」を受けて、ファイルを自分で読まず Agent ツール(`subagent_type: fork`)に読ませ、そのままターンを終えて done になった(#609)。fork の結果通知が届かず、司令塔が `agent prompt` で「サブエージェントに委任せず自分で cat して実行」と差し替えるまで止まった(約 8 分のロス)。起動プロンプトが「読み、実行してください」だけだと、作業者本人が読むか委任するかが曖昧で、fork への委任という遠回りな解釈を許してしまう。起動プロンプトには「あなた自身が読み(サブエージェントに委任しない)」を明記する(手順4「pane の用意とエージェント起動」参照)。

## ライブセッション検証時の誤 kill 事故
2026-07-05、作業者エージェントが検証用に起動したはずの Alacritty が実際にはマップされておらず、直後に `pgrep -af alacritty` で拾った PID をテスト用ウィンドウと誤認して kill し、ユーザーが元から開いていた既存の Alacritty(workspace 2)を誤終了させた(#354、PR #353)。自分が起動したプロセスは起動時の `$!` で PID を捕捉して追跡し、事後に名前ベースの `pgrep` で「自分のものらしきプロセス」を探して kill するのは禁止。

2026-10-13 の業務リポジトリ A の /wt 運用で、worker は自分で裏に流した `cargo test --workspace --locked -j 4` のベースラインの計測を止めるために `pkill -f "cargo test --workspace --locked -j 4"` を実行し、自分の Bash のシェルまで止めた(#705)。同じ時間帯には、同じリポジトリの別の worktree で別の司令塔の worker も起動しうる状態で、kill した瞬間に何に当たったかは確かめられなかった。当時のテンプレートはこの禁止を「ライブセッションでの検証時」に限って書いていたため、worker はふだんのテストの作業を対象外だと読んだ。この経緯から、手順4のテンプレートの「## 制約」は、名前で探したプロセスの kill の禁止を作業の全体に広げている(止めてよいのは自分が起動したプロセスだけで、PID は起動したときに `$!` で控える。長い実行は `timeout` で区切る)。

## worktree での headless nvim 起動の成否は検証シグナルにならない
worktree で Neovim 設定(`.config/nvim/*.toml` 等)を変更するタスクで `XDG_CONFIG_HOME=<worktree>/.config nvim --headless "+qa!"` を検証に使うと、変更内容とは無関係なプラグイン層起因のエラーが出て、起動の成否が変更の正しさのシグナルとして機能しないことがある。原因は構造的なもので、実機の `~/.config/nvim` は home-manager が最後の `nix:switch` 時点の設定を配布したもの(Nix store への symlink)であり、プラグインキャッシュと state(dpp.vim の `~/.cache/dpp` 配下の `repos/`・`state.vim`・`startup.vim`)もその実機設定を前提に生成・インストールされている。worktree の `.config/nvim` はそれと食い違うため、headless 起動は「worktree の設定 × 実機のキャッシュ / state」という混ざった状態を検証してしまう。さらに `init.lua` の `dpp_base` は `XDG_CACHE_HOME`(未設定なら `$HOME/.cache`)+ `/dpp` で決まり、`XDG_CONFIG_HOME` とは別の変数に従う。そのため `XDG_CONFIG_HOME` だけを worktree に向けて起動すると、worktree の設定で実機の state を読み、再生成まで走らせうる(state 鮮度管理の経路は `docs/reference/neovim-config.md` の「Plugin Management (dpp)」章参照)。

実例(dein 時代): 2026-07-18、#444(telescope.nvim 廃止)の検証で、変更後の headless 起動は dein 内部で `E897: List or Blob required`(`dein#source` 経由)、切り分けのため `git stash` で変更前に戻して再実行すると別種のエラー(`ddc.vim` の `hook_source` 失敗、`lspconfig` 非推奨警告)が出た。どちらも telescope/ddu とは無関係で、変更前後どちらでも「その時点のエラー」が出る状態だった(#453)。当時の原因は dein のプラグインキャッシュ・自動インストール状態の食い違いだが、dpp.vim へ移行した現在も「worktree の設定と実機のキャッシュ / state が食い違う」構造は変わらない。

教訓: Neovim 設定を変更するタスクでは、headless 起動の「エラーなし=正しい」を当てにせず、以下を標準の検証手順とする:
1. 静的検証: `grep` での参照漏れチェック、`git diff` での意図しない変更(特に PUA グリフ等の非ASCII文字を含む箇所)の不在確認、TOML 構文チェック(例: `python3 -c "import tomllib, sys; tomllib.load(open(sys.argv[1], 'rb'))" .config/nvim/ddc_settings.toml`。パスは変更した TOML に置き換える。成功時は無出力で exit 0、構文エラー時は `TOMLDecodeError` で exit 1)
2. ベースライン比較: 変更前の状態(一時 WIP コミットや `git worktree` の別チェックアウト等)で同じ headless コマンドを実行し、エラーの有無・種類を比較する。変更前後どちらでも同じ(無関係な)エラーが出るなら、そのエラーは環境由来と判断してよい
3. 実際に起動して確かめる必要がある場合は、次項の XDG_* 5点セットでキャッシュ / state ごと隔離した環境で行う
4. headless 検証が不安定な場合は無理に続行せず、静的検証で代替した旨を最終報告に明記する

## worktree での headless nvim 隔離検証は XDG_* 5点セット必須
2026-07-26、#495 の隔離検証(PR #500)で `HOME` 環境変数だけをスクラッチディレクトリへ上書きして headless nvim を起動したところ、修正後にもかかわらず `[ddc] Not found source: cmdline-history` が出続け「まだ直っていない」ように見えた(偽陰性)。原因は、このリポジトリの Nix (home-manager) セットアップが `XDG_CONFIG_HOME` / `XDG_CACHE_HOME` / `XDG_STATE_HOME` / `XDG_DATA_HOME` をログインシェルのグローバル環境変数として実ホームのパスに固定しており、`HOME` より優先されること。`vim.fn.stdpath('config')` 等はこれらの `XDG_*` を先に見るため、`HOME` だけの上書きでは隔離が漏れ、headless nvim は隔離先ではなく実ファイル(未修正の設定)を読んでしまう。`HOME` に加えて4つの `XDG_*` もすべてスクラッチディレクトリへ上書きして再検証したところ、正しく隔離された状態で修正の効果(`Not found source` が0件、`sourced: true`)を確認できた(#501)。

教訓: worktree での headless nvim 隔離検証(dpp state 再生成の事前確認など)では、`HOME` に加えて `XDG_CONFIG_HOME` / `XDG_CACHE_HOME` / `XDG_STATE_HOME` / `XDG_DATA_HOME` の4変数もスクラッチディレクトリへ明示的に上書きする(計5点)。`HOME` だけ、あるいは `XDG_CONFIG_HOME` だけの片側上書きは、前項の通り dpp の state が `XDG_CACHE_HOME`(未設定なら `$HOME/.cache`)の下の `dpp`、設定が `stdpath('config')` と別々の変数で決まるため、どちらかが実機側に漏れる。

## send-text は単体では実行されない
`pane send-text` は pane の入力欄にテキストを挿入するだけで、送信(実行)はされない。実機確認済み: `send-text` の直後に `pane read` してもコマンドは未実行のまま入力欄に残っており、続けて `pane send-keys <pane-id> Enter` を送って初めて実行される。

## AskUserQuestion メニュー表示中の誤確定事故
2026-07-26、#494/#466 の並行 worktree 運用(worker 2体 + 司令塔)で、作業者への追加指示のつもりで送った `send-text` + Enter が、表示中だった AskUserQuestion メニューの選択肢1「GPG エージェントをリセットして再試行」を誤確定させた。作業者が `gpgconf --kill gpg-agent` を実行し、ユーザーが直前に温めたパスフレーズキャッシュが消える実害が出た(#498)。手順5(1)の Constraint の通り、送信前に必ず `herdr agent read` で pane の状態を確認し、メニュー表示中は send-text を使わない(選択肢の Enter 確定のみで応答するか、メニューの解除を待つ)。

## send-keys Enter が chat 入力を submit できないことがある
2026-07-26、#494/#466 の並行運用で、pane の入力欄にテキストが置かれたまま `pane send-keys <pane-id> Enter` が繰り返し効かず、作業者が再開できなくなった(同じ pane でメニューの選択肢確定には Enter が効いていたため、原因切り分けに時間を要した)。これは上記「send-text は単体では実行されない」(send-text だけでは実行されず別途 Enter が要る、という話)とは別の話 — real Enter を送っても Claude Code の chat 入力側で submit されないケースがある、という話。

当時の回避策(`herdr pane run <pane-id> ""` で空文字+real Enter を送り pending テキストを submit する)は herdr 0.7.5 では効かないケースが確認されている(2026-07-30、#520)。0.7.5 で新設された `herdr agent prompt <agent-name> "<text>"` は、入力欄に既存の pending テキストが残っていてもそれを新テキストで**置換する**ところまでは実機確認できているが(herdr 0.7.5 で確かめた振る舞い。herdr 0.9.5 では置換せず、後ろに連結して送信する。下記「agent prompt が入力欄の未送信のテキストに連結して送信する(herdr 0.9.5)」参照)、この罠自体を踏まない上位互換の解ではない — **置換はされても submit されないケース**が確認されている(2026-07-31、#528。並行 worktree 運用の同一セッション内で4回再現。宛先 worker の状態は done / idle の両方で発生。いずれも `herdr pane send-keys <pane-id> Enter` の追撃で submit され復旧した)。herdr 0.7.5 はこのケースでもコマンドが `agent_prompted` を正常に返すため、戻り値だけでは失敗を検知できない。手順5(1)の標準手順は `agent prompt` 送信後に `herdr agent get <agent-name>` で working 遷移を確認し、遷移していなければ `herdr agent read` でメニュー非表示を確認のうえ `herdr pane send-keys <pane-id> Enter` で追撃する防御的手順とセットで運用する(詳細はそちらを参照)。`--wait` / `--until <STATUS>`(繰り返し指定可)/ `--timeout <MS>` を併用すれば送信と応答待ちを1コマンドに畳められる。

なお AskUserQuestion メニューの選択肢確定(ハイライト行の Enter)は、この submit 不全とは別の経路のため、従来どおり `pane send-keys <pane-id> Enter` で機能する。効かないのはあくまで chat 入力の submit。

2026-08-07 の /wt 運用(#570 → PR #571)で、この submit 不全が **worker→司令塔方向でも発生する**ことを初観測した。worker が完了時に送った【報告】push(#947 より前の作業指示の `herdr agent prompt` で、司令塔の名前を宛先にしていた)が司令塔 pane の chat 入力欄に置かれたまま submit されず滞留し、ユーザーが滞留テキストに気づいて手動 Enter で送達して初めて司令塔セッションに user message として届いた。これまでの再現(#528 の4回 + 2026-07-31 の実踏)はすべて司令塔→worker方向であり、双方向で起きることが今回初めて確認された(詳細: #572)。

push の不達を前提に主チャネル(手順5(2)の `agent wait` + `agent read` によるプル型検知)で検知する既存設計は変更しない — 今回も司令塔はプル型で先に完了を検知・処理しており、push 不達による実害はなかった。

ユーザー向け救済手順: 司令塔 pane の chat 入力欄に滞留テキスト(【相談】【報告】プレフィックス付き)を見つけたら、手動 Enter で送達できる(#947 からは worker が【相談】【報告】を郵便受けに入れるので、滞留しうるのは切り替えの前の作業指示で動いている worker の push だけである)。司令塔がターン処理中の場合、送達したテキストはキューに入り、ターン終了後に届く(正常系)。

## agent prompt がユーザー由来の pending テキストを置換で消しうる
2026-08-12 の /wt 運用(Issue #553 → PR #579、worker 3 体 + 司令塔の並行運用)で、司令塔が Copilot レビュー差し戻し指示を `herdr agent prompt` で worker へ送った際、宛先 worker pane の chat 入力欄にユーザーが手で打った未送信テキスト(「PR #579の内容とレビュー結果を確認して」)が残っており、`agent prompt` の置換仕様(#520/#528 で実機確認済み。herdr 0.7.5 で確かめた振る舞いで、0.9.5 では置換せず連結して送信する。上記「send-keys Enter が chat 入力を submit できないことがある」と下記「agent prompt が入力欄の未送信のテキストに連結して送信する(herdr 0.9.5)」参照)により消えた(#580)。消えたテキストは司令塔の差し戻し指示と実質重複していたため実害はなかったが、構造としては**ユーザーの未送信入力を司令塔が無断で消しうる**。同一セッション内で別 worker pane にもユーザー由来と思われる未送信テキスト(「PR #578のCI結果を確認して」)が置かれているのを観測しており、ユーザーが worker pane に直接入力する運用は一回きりではない。送信前の `herdr agent read` はメニュー誤確定の防止(#498)だけでなく、pending テキストの保全のためにも行う(手順5(1)の Constraint 参照。関連: #572)。

逆向きの偽陽性も観測している(#630)。2026-09-28 の docs 掃除の /wt 運用(worker 6 体 + 司令塔の並行運用)で、司令塔が一度も `agent prompt` を送っていない worker pane の入力行(`❯` 行)に「CI 終わったら報告して」「CIの結果見て報告して」「PRのマージをお願い」などの文言が表示され、ターンをまたぐと「アンカー切れの件で Issue 作って」のように内容が変わった。ユーザーは不在で、何も入力していなかった。これは Claude Code が直前の assistant 出力から生成して入力欄に薄字で表示するプロンプト候補(placeholder)であり、`herdr agent read` / `herdr pane read` のテキスト出力では薄字と実入力の区別が付かないため、上記の保全チェックを字義どおり適用すると worker がターンを終えるたびに「ユーザー入力が残っている」と判定して司令塔がユーザー確認で止まる(この運用では 6 worker × 複数ラウンドで毎回該当した)。このときの司令塔は、内容が worker 自身の最終報告に対応していること、【相談】【報告】プレフィックスが無いこと、ターンをまたいで内容が変わることから placeholder と判断して `agent prompt` を送り、置換後の submit も正常で実害はなかった。この判断基準を手順5(1)の Constraint に判別基準として書き足し、保全の目的(実入力を消さない)は維持したまま placeholder を無視できるようにした。なお、上記 2026-08-12 の実例(「PR #579の内容とレビュー結果を確認して」)が実入力だったのか placeholder だったのかは、今となっては検証できない。

ANSI 出力で placeholder を機械的に判別できるかは、2026-10-05 に実測した(#630)。herdr 0.9.1 の `herdr pane read --source visible --format ansi` は、pane に出した SGR 2 を `\e[2m` のまま返す(自分で split した pane で `printf '\033[2m...'` を出して確認)。Claude Code 2.1.289 は入力欄の placeholder を `\e[2m` で描画しており、ターンを終えて idle になった worker pane の placeholder(「Copilot のレビューが付いたら対応して」)は `❯` の後ろが `^[[0m^[[2m` で始まっていた。一方、テスト用に起動した claude pane の入力欄に `herdr pane send-text` で Enter なしで入れた文字列(実入力の代わり)には SGR が付かず、素の文字だった。テキスト出力ではどちらも `❯ <文言>` と同じ見た目になるが、ANSI 出力ではこの差で判別できるため、手順5(1)の SHOULD にコマンド例として載せた。スクリプトで判定したい場合は、dim の区間と残りの SGR を取り除き、残った文字列が空かどうかを見る。出力が空なら入力欄は空か placeholder だけであり、空でなければ実入力が残っている:

```bash
herdr pane read <pane-id> --source visible --format ansi | grep -a '❯' | tail -1 \
  | sed -E $'s/\x1b\\[2m[^\x1b]*//g; s/\x1b\\[[0-9;]*m//g; s/\r//g; s/^.*❯//; s/\xc2\xa0//g; s/^[[:space:]]+|[[:space:]]+$//g'
```

この判定は入力欄の 1 行目(`❯` を含む行)だけを見る。また、実測は Claude Code と herdr の上記の版に限られる。版上げ後に placeholder が `\e[2m` 以外(例: RGB のグレー指定)で描画されるようになると、この判定は placeholder を実入力と誤判定する(安全側の誤り)ため、その場合は手順5(1)の (a)〜(c) の基準に戻る。

## agent prompt が入力欄の未送信のテキストに連結して送信する(herdr 0.9.5)

2026-12-12 に herdr 0.9.5 と Claude Code 2.1.346 で確かめた結果、`herdr agent prompt` は宛先の入力欄の未送信のテキストを置き換えず、その後ろに新しいテキストを連結して送信する(#913)。試験用の pane の入力欄に、Enter を押さずに「マージしていいよ、でも」と入れ、その pane に `herdr agent prompt` で「【相談】probe: A案とB案、推奨はA」を送った。試験用のエージェントには、「マージしていいよ、でも【相談】probe: A案とB案、推奨はA」が 1 通のメッセージとして届いた。別の文面でもう 1 回試して、同じ結果になった。直接の原因は、`herdr agent prompt` が宛先の入力欄を確かめずに、テキストの貼り付けと Enter を続けて送ることである。

この振る舞いは、上記「send-keys Enter が chat 入力を submit できないことがある」と「agent prompt がユーザー由来の pending テキストを置換で消しうる」が herdr 0.7.5 で確かめた「置き換える」と違う。置き換えなら、書きかけの文は消える。連結なら、書きかけの文が送ったテキストと 1 通になって届き、受け手はそれを書き手の決定として読みうる。

/wt の運用では、worker が司令塔の pane に送った【相談】【報告】の push が、決定者が打っている途中の入力と混ざって届いた(司令塔の教訓の記録、2026-11-25〜12-07)。決定者の「推奨でいいよ」と worker の【相談】が 1 つの入力として届いた回、決定者の文が途中で切れて届いた回、司令塔がマージの承認を待っている間に worker の【報告】が決定者の入力として届いた回が在った。根本の原因は、決定者の決定と worker の知らせが、司令塔の入力欄という同じ 1 本の経路を通ることである。

対処は、上りと下りで分ける。

- 上り(worker から司令塔へ): worker は【相談】【報告】を `claude_mail.sh post` で郵便受けに入れ、司令塔の入力欄には送らない(#947。作業指示の「## 相談」「## 報告」と、手順5(3) の W-106〜W-108)。切り替えの前の作業指示で動いている worker は、まだ push を送ってくることがある。
- 下り(司令塔から worker へ): 司令塔は `herdr agent prompt` を使い続けるので、送信前に `herdr agent read` で入力欄を確かめ、placeholder か実入力かを判別してから送る(手順5(1) の W-085〜W-087)。決定者が worker の pane に打った書きかけの文は、司令塔の指示と連結して worker に届く。

push が送信されずに入力欄に残る場面(#528)は、2026-12-12 の試験では再現させていない。herdr か Claude Code の版を上げたときに振る舞いが変わるかは分からないので、版を上げたら同じ試験をやり直す。

## 利用上限とアカウントの切り替えで worker が止まる
2026-10-13、業務リポジトリ A の /wt 運用で、worker 2 体と司令塔の code-review のフォークが利用上限(`You've hit your session limit · resets 8pm`)に当たった(#706)。worker の pane には「Usage limit reached · Continuing automatically at 8pm · esc to cancel」が出て、`herdr agent get` は `idle` を返した。司令塔は `idle` の発火だけでは完了か上限かを見分けられず、pane を読んで初めて上限と分かった。続けてユーザーは、司令塔と worker の pane で別の組織のアカウントへ `/login` した。その組織の server-managed settings(`"disableAutoMode": "disable"` と `"allowManagedMcpServersOnly": true` と空の `allowedMcpServers`)により、worker は manual mode(pane に「auto mode disabled by settings」)になった。司令塔の claude.ai コネクタ(ClickUp など)も「blocked by enterprise managed policy」で使えなくなった。その後の再起動で再開した worker の effort は、起動のときの指定(high と xhigh)ではなく medium だった。司令塔は `/effort high` などを pane に送ったが、`~/.claude/settings.json` を読めない(EACCES)エラーで変えられなかった。

司令塔は、次の 3 点で扱う:
1. worker が `idle` で報告が無いときは、pane の末尾に「Usage limit reached」の表示があるかを読む。表示があれば、worker は上限で止まっている。司令塔はリセットの時刻まで待つか、ユーザーにアカウントの切り替えを頼む
2. アカウントを切り替えた後は、司令塔は各 worker の pane の末尾で「auto mode on」と effort の表示を確かめる。manual mode なら、司令塔は差し戻しを送る前にユーザーに相談する(manual mode の worker は承認待ちで止まり、承認を司令塔が代行できないため)。effort が起動の指定と違えば、司令塔はユーザーに伝える(`~/.claude/settings.json` に書けない環境では `/effort` で変えられない)
3. 司令塔の MCP が「blocked by enterprise managed policy」になったら、司令塔は `~/.claude/remote-settings.json` の `allowManagedMcpServersOnly` と `allowedMcpServers` を読む。組織の server-managed settings が原因なら、手元では直せない(組織の Owner が管理画面の `allowedMcpServers` に `serverUrl` を足す)。足した後も、動いているセッションは起動のときの設定を持ち続けるので、司令塔は新しいプロセス(`claude mcp list`)で接続を確かめる(2026-10-13 の観測では、動いているセッションの `/mcp` は blocked のままで、新しいプロセスの `claude mcp list` は Connected だった)

再起動などで herdr の agent 名が外れたときの立て直し(自己命名のやり直し・`herdr agent list` での確かめ・pane ID 宛て)は、この節では扱わない(#698 で扱う)。

## GPG 署名コミットは worker pane から pinentry を出せない
worker pane は tty を持たず(`GPG_TTY` も stale)、pinentry を表示できない構造がある。gpg-agent のパスフレーズキャッシュ(このリポジトリは TTL 8h)は agent プロセスのメモリ内にあり、`gpgconf --kill gpg-agent` や agent の再起動を行うと TTL に関係なく消える。運用(実機確認済み、2026-07-26、#494/#466、#498): ユーザーが自分の生きている端末で1回署名(例: `echo test | gpg --clearsign -o /dev/null`)してキャッシュを温めれば、同一セッションの全 worker のコミットが通るようになる。司令塔は、手順4の `gpg_cache_check.sh` で、pinentry を出さない設定の試しの署名が通るか(`cached=1`)を確認できる。gpg-agent の KEYINFO の cached フラグは、署名の可否と一致しないことがあるので、確認には使わない(#814)。署名コミットで詰まった場合、worker に `gpgconf --kill gpg-agent` 等でエージェントを殺させず、ユーザーに1回解除(署名)を依頼する。

この詰まりは委任前の事前チェックで予防できる。詳細は手順4「GPG パスフレーズキャッシュの事前チェック」参照。

## keygrip 特定の awk が [E] サブキーを拾ってキャッシュを誤判定する
2026-08-31、業務リポジトリ A の /wt 運用で、司令塔が GPG パスフレーズキャッシュの事前チェック(手順4)を実装した際、keygrip 特定の awk が「最初の ssb 行」の Keygrip を拾う形になっていた(#583)。鍵構成が `ssb [E]`(暗号化)→ `ssb [S]`(署名)の順だったため [E] サブキーの keygrip でキャッシュを照会してしまい、実際には温まっていた署名キャッシュを「冷えている(`-`)」と誤判定して、ユーザーに不要なキャッシュ温めを依頼した。SOP の散文(「[S] フラグ付き ssb 行の直後の Keygrip を読む」)は正しく、司令塔が都度書いた awk が仕様を満たしていなかった。[E] が先に並ぶのは gpg の既定出力順で、ssb が複数ある鍵構成では誰でも踏みうる。

誤っていた awk は、[S] フラグを見ずに、最初の ssb 行の後に現れた Keygrip 行の 3 列目を出していた。正しい awk は、`[S]` フラグ付きの ssb 行を見つけてから、その直後の Keygrip 行を読む。今のスクリプトは試しの署名で判定するので、この awk はどちらも使っていない。どちらの awk も、#814 より前の版の `gpg_cache_check.sh`(git の履歴)にだけ残っている。SKILL.md に awk を載せなかったのは、本文にある位置引数の形が skill の引数で置き換えられて壊れるため(#666。2026-10-04 と 2026-10-05 に観測。2026-10-05 の観測では、置き換えは 0 始まりの語番号で行われ、該当する語が無い番号はそのまま残り、`$HERDR_PANE_ID` のような名前つきの変数は置き換えられなかった)。

keygrip で判定していた時期の手順は、2026-08-31 に WSL2 + ed25519 primary [SC] / cv25519 ssb [E] / ed25519 ssb [S] 構成で、[S] サブキーの keygrip を正しく選択し cached=`1` を返すことを確認していた(2026-09-28 に Arch Linux の同構成でも再確認。2026-10-05 にスクリプト化した版でも同じ構成で `cached=1` を確認)。当時のスクリプトは、keygrip が空になると agent に問い合わせる前に終了コード 2 で止まり(空の keygrip で照会すると全 KEYINFO 行にマッチしてしまうため。PR #625 のレビュー指摘)、[E] が先に並ぶ鍵構成での誤判定は同梱テストが回帰として確かめていた。今のテスト `tests/gpg_cache_check_test.sh` は、keygrip と KEYINFO のケースを持たず、試しの署名の成否と終了コードの契約を確かめる。

2026-11-14 には、keygrip を正しく選んでいても判定がずれる事例が起きた(#814)。機械の再起動の後、ユーザーが SSH の認証でパスフレーズを入れた状態で、スクリプトは `cached=0` を返し続けたが、`gpg --batch --pinentry-mode error --clearsign` による試しの署名は終了コード 0 で通った。gpg-agent の KEYINFO 行では、cached の列が `1` だったのは `[A]`(認証用)サブキーだけで、`[S]` サブキーの列は `-` のままだった。`[S]` の列が `-` のまま署名が通る理由は確かめていない(同じパスフレーズを持つ別の鍵のキャッシュを gpg-agent が試している、という推測は未検証である)。この事例で、司令塔はユーザーに不要なキャッシュの温めを 1 回頼んだ。KEYINFO の列は署名の可否を表す保証が無いので、スクリプトは判定を、pinentry を出さない設定の試しの署名に変えた(手順4)。awk を都度手書きせず、手順4の `bash ~/.claude/skills/wt/gpg_cache_check.sh` を使う。

## pane-id は非永続
herdr 0.9.5 では、閉じた tab と pane の ID は使い回されない。pane を別の workspace へ移すと、その pane には workspace を含む新しい pane ID が付く(`.config/skills/herdr/SKILL.md:72`。`herdr --skill` が出す 0.9.5 同梱の文書にも同じ文がある)。そのため、司令塔が前に引いた pane-id は、pane が閉じられた後や移された後には同じ pane を指さない。`pane move` の後は、司令塔は `.result.move_result.pane.pane_id` かエージェントの名前で続ける。古い ID は `.result.move_result.previous_pane_id` に出るが、古い ID を解決し続けるのは移された pane のプロセス自身だけなので、司令塔はそれを宛先に使わない。司令塔が pane-id を送るたびに `herdr agent get` で引き直すのは、この理由による。`herdr pane --help`・`herdr pane move --help`・`herdr pane close --help` には ID の振る舞いの説明が無いので、help では確かめていない(未確認)。生きている pane を閉じたり移したりする実験もしていない。

## wait の即時解決
標準の待ち受けの `worker_wait.sh`(手順5(2))は、休んでいる worker でも手紙が無ければ返らないので、この節は `herdr agent wait` を直接使うときだけに当たる。

gotcha(実機確認済み): `herdr agent wait` は対象が既に指定ステータスだと即座に解決する。作業者がまだ `working` に遷移していない段階で `idle` 待ちを仕掛けると、起動直後の未初期化状態を完了と誤検知しかねない。

## herdr agent wait の done 受理(0.7.5)
`done` は「人間がまだ見ていない完了」を表す UI 向けの状態。かつては `herdr agent wait` に `done` を渡すとエラーになっていた(実機確認済みのエラーメッセージ: `done is a UI attention state; use idle for CLI agent completion waits`)。herdr 0.7.5 では `--status` オプション自体が廃止されて `--until <STATUS>`(繰り返し指定可)に変わり、`done` も `--until done` および `--until` 省略時のデフォルトの両方で受理されるようになった(2026-07-30、#520 で実機確認)。手順5(2)の待ち受けは、#958 から `worker_wait.sh` であり、`herdr agent wait` のデフォルト待ちは手紙の待ち受けに使わない。

## 旧 agent wait 構文の移行漏れが「blocked 誤判定」として表面化した
2026-07-30、#520 の運用で `--status blocked` / `--status idle` を2本バックグラウンドで張る旧構文のまま監視を仕掛けたところ、`--status` が `unknown option` で即座に両方とも失敗終了し、`wait -n` がその即死を「先に終了した方」として即解決、`kill -0` 判別ロジックが `FIRED_STATUS=blocked` と誤判定した。作業者自体は新構文で正常に稼働していたため、監視側だけが空振りして誤った状態を報告するという紛らわしい形で表面化した。CLI 側の破壊的変更を SOP が追随できていないことの検知パターンとして記録しておく — 監視が異常終了せず不自然に即決着した場合は、CLI のオプション互換性を疑う。

## BLOCKED は複合ステータス
2026-07-05 の運用で、PR #348/#350 の `mergeStateStatus: BLOCKED` を「CI待ち」と解釈し、監視スクリプトが90分待機した(#355)。実際のブロック要因は Copilot レビューの未解決 conversation で、このリポジトリのブランチ保護では conversation 未解決はマージ不可。`BLOCKED` は CI実行中と conversation 未解決を区別できない複合ステータスのため、検知時は必ず GraphQL で reviewThreads の未解決数を確認する。

## push 直後の CLEAN は仮 CLEAN
「`mergeStateStatus=CLEAN` を確認 → `gh pr merge` 実行」の間に Copilot の自動レビューが非同期で着弾し、「base branch policy prohibits the merge」(conversation 未解決)でマージが拒否される TOCTOU(Time-of-check to time-of-use)が繰り返し発生している。共通パターンは、(1) 新コミット push または `gh pr update-branch` → (2) required checks 通過で `CLEAN` を確認 → (3) この時点で Copilot の(再)レビューはまだ実行中(push から着弾まで1〜2分の遅延がある)→ (4) マージ実行が policy 拒否 → (5) 再取得すると `BLOCKED` かつ未解決 reviewThreads が増えている、というもの。

- 2026-07-08、PR #384 と PR #387 で同日2回発生(#388)。PR #387 では「CLEAN 確認後に15秒待って reviewThreads を再チェック」を試したが、レビュー着弾がそれより遅く防げなかった
- 2026-08-01、PR #540 / #541 で PR 作成直後に `CLEAN`・未解決 thread 0件を確認してマージしたところ policy 拒否、再取得で `BLOCKED` + Copilot の未解決 thread 各1件が判明した(#542)

教訓: push から数分以内の `CLEAN` は「レビュー未着弾の仮 CLEAN」でありうる。`CLEAN` は判定時点のスナップショットにすぎないため、マージ直前に再取得し、push から十分(2分以上)待ってから reviewThreads を最終チェックする。policy 拒否はエラーではなく「conversation が割り込んだ」シグナルとして扱う(手順6 の Constraints 参照)。

## SendMessage は司令塔に届かない(構造的理由)
2026-07-04、copilot-quorum #303 の作業者が完了報告のため `SendMessage` を試行し、`You are the main conversation` エラーで失敗した(#341)。Claude Code のセッション間に直接チャネルはなく、作業者は自セッションの main のため司令塔という宛先が存在しない。上り報告は `SendMessage` ではなく、会話内テキスト出力(司令塔が `herdr agent read` で回収するプル型)と、herdr 経由の push(手順5「(3) 上り=内容」参照)の組み合わせで行う。

herdr が使えない環境(worktree だけで完結させたい等)では、作業者が report ファイルをスクラッチパッドに書き、司令塔が Monitor 等でポーリングするファイルベースのフォールバックも考えられる(#341 案C)。ただしポーリングコストがあり、herdr が使える環境では手順5「(3) 上り=内容」の下位互換にとどまるため、標準経路には採用していない。

## 相談待ち idle と完了 idle の判別
作業者は【相談】送信後も司令塔からの回答を待つ間 `idle` に遷移するため、休んでいることだけでは完了と断定できない(#394)。判別・応答の手順は手順5「(2) 上り=イベント」の「相談 idle の判別」参照。

## sleep 主体フェーズで idle が完了前に一時発火する
2026-07-12 の copilot-quorum 運用(PR #321 の作業者)で、作業者が headless TUI の実機検証で `sleep 3`〜`sleep 20` を挟むポーリングをしていた間、`idle` 発火 → `herdr agent read` で確認すると spinner 稼働中(作業継続中)、というフラップが 2 回続き、都度 wait を仕掛け直した(#428)。ステータスは idle→done→working を行き来した。上記「相談待ち idle と完了 idle の判別」の二分岐だけだと、この作業途中の一時 `idle` を完了と誤認するリスクがある。`idle` 発火時の recent ログ確認では、【相談】の有無・完了報告の有無に加えて spinner の稼働と最終報告の有無も見て「作業続行中のフラップ」を判別し、`worker_wait.sh` を流し直す(手順5「(2) 上り=イベント」の「相談 idle の判別」参照)。この件の当時は `herdr agent wait` だけで待っていたので、`idle` のたびに返っていた。`worker_wait.sh` は、手紙が無ければ返らない(#958)。

## レビュー差し戻しラウンドによる worker context の逼迫
本業リポジトリの PR(2026-07-27)で、差し戻し2ラウンド後に worker が context 60% に到達し、ユーザーが先に検知した。差し戻しは元実装の全文脈を保持した worker に送るのが品質上望ましい一方、ラウンドごとに context は単調に増える。今の決まりでは、300,000 トークンを目安に「直接対応 or 引き継ぎ」へ切り替える(上記手順5(1) の Constraint。当時の目安は 50% だった。worker の窓が 400k になったので 30% に下げ(#865)、分母が変わって 30% の位置がずれたのでトークン数に直した(#875))。司令塔は worker のトークン数を、`herdr-ctx list` の対象の worker の行の `ctx_tokens` で、pane の幅に依存せず読める。値が信用できない場合と `herdr-ctx` が入っていない機械では、司令塔は `herdr agent get <agent-name>` で pane-id を引いてから `herdr pane read <pane-id> --source visible` を実行し、その末尾行のステータスラインで読む(手順5(1) の Constraint 参照)。ステータスラインは pane 幅が狭いと切り詰められて読めないことがある(詳細は次項「ステータスライン切り詰めで 💭 が読めない」参照)。

## ステータスライン切り詰めで 💭 が読めない
2026-07-31、上記の運用で `herdr pane read <pane-id> --source visible` の末尾ステータスラインが pane 幅で切り詰められ(`⚡ Sonnet 5  xhigh …` までで省略)、💭 の値が読めないケースが発生した(#529)。ステータスラインの表示順で 💭 が右寄りにあるため、pane が狭いと機械的に読めない。

調査の結果(実機確認済み)、herdr CLI に pane 幅非依存で context 使用率を取得できる経路は見つからなかった:
- `herdr agent get <agent-name>` の JSON 出力(`agent`/`agent_status`/`cwd`/`pane_id`/`workspace_id` 等) に context 使用率相当のフィールドは無い
- `herdr pane read <pane-id>` の `--source visible/recent/recent-unwrapped/detection` を総当たりしても、`recent-unwrapped`(改行の折り返し解除)や `--raw`、`--format text/ansi` を組み合わせても 💭 の省略記号(`…`)は変わらない。Claude Code 側の TUI がステータスラインを pane の列数に応じて描画時点で切り詰めており、pane 幅そのものを変えない限り herdr 側の出力オプションでは回避できない
- `herdr api snapshot` にはペイン分割レイアウトの `ratio`(split の分割比率であり context 使用率とは無関係)はあるが、context/token/usage 相当のフィールドは無い
- `herdr agent explain` は working/idle 等の検知根拠のみ、`herdr pane process-info` は前面プロセスの argv/cwd のみで、いずれも context 情報は含まない

herdr の CLI に経路が無いことは、今も変わらない。ただし、2026-11-05 にマージした PR #788 で足した計器 `herdr-ctx` を使えば、司令塔は使用率を pane の幅に依存せず読める。`herdr-ctx` は、Claude Code の statusline が pane ごとに書く sidecar(`~/.herdr/ctx/panes/` の JSON)を `herdr agent list` の出力と pane id で結合する。司令塔は worker の使用率を `herdr-ctx list` で読み(手順5(1) の Constraint)、自分の使用率をターンの最初は hook が足す `context n%` の行で読み、ターンの途中は `herdr-ctx self` を自分で実行して読む(手順9)。司令塔がステータスラインを読むのは、`herdr-ctx` が入っていない機械と `herdr-ctx list` の値が信用できない場合に限る。そこでも切り詰められて読めない場合、司令塔は従来どおり保守的に (a) 直接対応 または (b) 引き継ぎ 側へ倒す。pane を広げれば読める可能性はあるが、他 worker の pane レイアウトを都合で変更するのは対話プロトコル上望ましくないため、標準手順としては採用しない。

2026-11-14 の PR #806 の運用で、司令塔が差し戻しを送る前に worker の pane を読むと、pane の幅が狭く、ステータスラインは使用率の手前で切れていた。古い手順書どおりなら、司令塔は使用率を読めないものとして扱い、差し戻しをやめて直接対応か引き継ぎに倒す場面だった。司令塔は代わりに `herdr-ctx list` で worker の行を読み、`pct` が 20、`stale` が false、`session_match` が true であることを確かめてから差し戻しを送った。worker は使用率 22% で作業を終えた(#808)。

## commander-<repo名> の名前衝突
同リポジトリの過去セッション pane が名前を保持していると `herdr agent rename` が
`agent_name_taken` で失敗する。他 pane の rename は禁止(MUST NOT)のため、
`commander_rename.sh`(手順3「司令塔の自己命名」)は `commander-<repo名>-2`、`-3`…の数字サフィックスで空いている名前まで試して自分を命名する(タスク由来の意味サフィックスは `--suffix <語>`)。
司令塔は、作業指示に自分の名前を埋めない。worker の【相談】【報告】は郵便受けに入り、宛先は `claude_mail.sh` がリポジトリから `commander-<project>` と求めるので、サフィックス付きの名前の司令塔にも同じ郵便受けで届く(#947。作業指示の宛先 3 箇所を名前に揃える W-020 は廃止した)。
同じプロジェクトに司令塔が 2 つ在るときは、2 つが同じ郵便受けを読むので、司令塔は自分の起こした worker の手紙だけを扱う(手順5(3) の W-129)。#947 より前の push でも、サフィックス付き名で上り報告プロトコルは機能した(実機確認済み)。
名前を保持している pane が今も動いている別の司令塔なら、`/wtload` は「別の司令塔が動いている」の注意を出す。

3件の実例で再発しており、衝突は1回きりの偶発事象ではなく再発する運用パターンであることを示す:
- 2026-07-12 copilot-quorum: `commander-copilot-quorum` → `-2`
- 2026-07-18 dotfiles: `commander-dotfiles` → `-2` → `-3`(サフィックスが2つ埋まっている状態での発生)
- 2026-07-20 dotfiles: `commander-dotfiles` → 意味サフィックス `-dpp`。このケースでは保持者(pane `w3C:p2`)が過去セッションの残骸ではなく、**同リポジトリで別タスクを進行中の同時稼働 live セッション**だったことが判明した。この種の衝突は正当な同時運用が原因のため、stale 名の掃除では解決せず、サフィックス命名規定そのものが本質的な対応になる(意味サフィックスは複数司令塔が並行稼働時にどれがどれか識別しやすい利点がある)

## 非ASCII・不可視文字(PUA グリフ等)をファイルに書く場合
Nerd Font の PUA グリフ等をツール呼び出しで直接タイプすると、バイト列が消失して空文字列になったり、意図せず `\uXXXX` テキストに化けたりする(不可視文字はエディタ・diff・レビューUIのどこでも見えず、目視でのミス検出ができない構造的な罠 — #363、PR #366)。該当する書き込みは以下の手順で行う: JSON ファイルへは、コードポイントが BMP 内(U+FFFF 以下)なら `\uXXXX` エスケープをリテラル ASCII 文字列として書いてよいが、U+10000 以上(サロゲートペアが必要。Nerd Fonts 由来の記号で頻出、例: `U+F0A1E`)では `\uXXXX` 単体では表現できず手順が破綻するため、`python3 -c "import json; print(json.dumps('<文字>', ensure_ascii=True))"` 等でサロゲートペアのエスケープを機械生成して貼る。JSON 以外のファイルは Python の `chr()` でコードポイントから機械的に文字列を組み立ててファイル I/O で書き込む。書き込み後は、native・WSL・Docker のどの環境にも在る coreutils の `od -An -tx1 <ファイル>` で hex dump を取り、期待するバイト列と機械的に照合する(目視確認は禁止。`xxd` は vim のパッケージに含まれるため、無い機械がある)。例として、`python3 -c "import sys; sys.stdout.write(chr(0xE0B0) + chr(0xF0A1E))" > out.txt` で U+E0B0(BMP の PUA)と U+F0A1E を書いた後に `od -An -tx1 out.txt` を実行すると、`ee 82 b0 f3 b0 a8 9e` と出力される。先頭の 3 バイト `ee 82 b0` が U+E0B0 の UTF-8 であり、続く 4 バイト `f3 b0 a8 9e` が U+F0A1E の UTF-8 である。コードポイントの正典は `ryanoasis/nerd-fonts` リポジトリの `glyphnames.json`。

## push 直後の `gh pr checks --watch` が即失敗する
2026-09-23、業務リポジトリ A の並行 worktree 運用(PR #179 / #180)で、force-push・push の直後に仕掛けた `gh pr checks <n> --watch` が「no checks reported」で exit 1 になり、CI 監視が空振りした(worker 2 体で同時に発生)。GitHub 側の check 登録に数秒〜十数秒のラグがあるため。対処は「15〜20 秒待ってから再実行」で、失敗扱いにしない。`sleep N && gh pr checks` に逃げるとハーネスに blocked されうるので、待ちは run_in_background の watch の再武装で行う。

今の標準の待ち受けは、`CI_WAIT_HEAD="$(git rev-parse HEAD)" bash ~/.claude/skills/wt/ci_wait.sh <PR番号>` を run_in_background で呼び、stdout の最後の 1 行(`result=…`)と終了コードで成否を読む形である(手順4のテンプレートの `## 制約` の CI 待ちの行と同じ形。#876)。`ci_wait.sh` は check が登録されるまで待ってから結果の行を出すので、上の空振りは起きない。この節の対処(15〜20 秒待って watch を再武装する)は、`ci_wait.sh` が使えないとき(終了コード 2 で動けないときなど)の手順である。その場合、`gh pr checks` の exit code 8 は「pending あり」で、失敗ではない。

## dynamic workflow のオプトインキーワードが作業指示経由で誤発火する
Claude Code は、ユーザープロンプト中に `ultra` と `code` を連結した1語のキーワードを見つけると、multi-agent orchestration(dynamic workflow)へのオプトインとして扱う(Claude Code 2.1.160 で旧キーワードから改名)。作業指示プロンプト経由で worker に渡った文字列も「ユーザープロンプト」として発火するため、worker が意図しない「Run a dynamic workflow?」ダイアログで `blocked` になる。2026-07-24、claude:effort のこのキーワード対応(#487 / PR #488)を委任した際に実発生し、worker は司令塔の介入指示で workflow を辞退して逐次実装に切り替えた(成果物への影響なし、#489)。司令塔は代理承認できない(手順4)ため、発火のたびに人間へのエスカレーションが必要になる。

教訓:
- 作業指示プロンプトにこのキーワードを連結形のまま書かない。「`ultra` と `code` を連結したキーワード」のように分割して書くか、「dynamic workflow のオプトインキーワード(#489 参照)」のように間接表記する。キーワード自体を扱うタスクでも同様で、コミットメッセージ・PR タイトル・PR 本文にも連結形を書かないよう作業指示に明記する
- この SOP 自体もスキル起動時にセッションへ読み込まれるため、SKILL.md に連結形を書くと /wt を使うたびに誤発火しうる。この節も含め、SOP への追記では連結形を使わない
- 発火した場合の標準対処: `herdr agent read` でダイアログ表示を確認し、人間の判断で辞退(No)する場合は `herdr pane send-keys <pane-id> 3` でダイアログを辞退してから、逐次実装で進める旨の補足指示を送る(送信手順は手順5(1) の標準手順に従う)

## 同一ファイルを 2 worker で区画分けして並列編集した(merge-tree で事前確認)
2026-09-28 の docs 掃除(司令塔が 6 worker を並行運用したセッション)で、この SKILL.md への SOP 追記が 13 件たまり、1 worker に全部を任せると context が逼迫する状況になった。司令塔は追記を 2 worker に区画分けし、#623 が 5 件(手順 6 の仮 CLEAN 対処と、headless nvim 検証・キーワード誤発火の Troubleshooting)、#625 が 8 件(起動・対話プロトコル周りの運用知見)を並列に消化した。司令塔は各 worker の作業指示で挿入位置を既存見出しの直後として指定し、相手の区画を編集禁止区画として列挙した。両 PR が出た時点で、司令塔は `git merge-tree --write-tree --merge-base <base> origin/<A> origin/<B>` で clean merge を事前に確認した。先着の #623 をマージしたあと、後着の #625 は `gh pr update-branch` で main を取り込み、コンフリクトなしで通ってそのままマージできた。

副作用として、手順 4「作業指示プロンプトのテンプレート」への注意書き(headless nvim 検証の代替手順とキーワード回避)はどちらの worker の区画にも属さなかったため、2 つの PR には入れず、別 Issue の #629 に切り出して次の PR に回した。この手順は手順 4「同一ファイルの並列編集(区画分け)」に還流した(#631)。

## worktree に残った index.lock で git commit が失敗する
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
