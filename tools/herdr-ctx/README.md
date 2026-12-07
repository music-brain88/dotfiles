# herdr-ctx

Gathers the machine-readable values of the `/wt` board: each herdr agent's context usage regardless of pane width, and the decision maker's open review requests on GitHub.

herdr-ctx は、`/wt` の司令塔と決定者が同じ盤面を見るために、機械が取れる値を集める計器である。集める値は次の 2 つである。

- herdr の各 agent の context 使用率とトークン数。司令塔は worker に「context 300,000 トークンで引き継ぎ」を課しているが(2026-12-03 までは 50%、その後は 30% の割合で課していた。Issue #865・#875)、これまでは pane 下部の `💭 n%` を目視で読むしかなく、pane が狭いと値が `…` で切れた。herdr-ctx はこの値をファイル経由で読めるようにする(Issue #784 のゴール 3)。
- 決定者に割り当てられた open のレビュー依頼。herdr-ctx が GitHub から集めて `~/.herdr/ctx/reviews.json` に書き、盤面を映す窓はこのファイルを読むだけにする(Issue #805)。値を集める係を herdr-ctx の 1 か所にまとめるためである。

herdr-ctx は、herdr 本体には手を入れない外付けの道具である。名前の `ctx` は最初の役目である context の計器に由来する。

## 何を読んで何を書くか

herdr-ctx は、Claude Code の statusline が書く sidecar と `herdr agent list` の出力を、pane id で結合する。sidecar は、statusline の入力に含まれる使用率を pane ごとに書き出した JSON ファイルである。レビュー依頼は、`gh api` で GitHub の検索 API から取る。次の表は、関係するファイルとコマンドを、書き手と読み手ごとに示す。

| 対象 | 書き手 | 読み手 |
|---|---|---|
| `~/.herdr/ctx/panes/<pane id>.json`(sidecar) | `.config/claude/statusline-command.sh` | `herdr-ctx list`、`self`、`watch` |
| `herdr agent list`、`herdr agent get` | herdr | `herdr-ctx list`、`self`、`watch` |
| `~/.herdr/ctx/agents.json` | `herdr-ctx watch` | 司令塔などの利用者 |
| `~/.herdr/ctx/notify_state.json` | `herdr-ctx watch` | `herdr-ctx watch` |
| `gh api search/issues`(GitHub の検索 API) | GitHub | `herdr-ctx reviews`、`watch` |
| ログイン鍵束の `Locked` プロパティ(`busctl` で読む) | Secret Service(gnome-keyring-daemon など) | `herdr-ctx watch` |
| `~/.herdr/ctx/reviews.json` | `herdr-ctx watch` | 盤面を映す窓(Herdr アプリの mod の試作。このリポジトリの外にある)、司令塔 |

statusline のスクリプトは Claude Code の子プロセスなので、herdr が pane に設定した環境変数 `HERDR_PANE_ID` を継承している。この変数が結合のキーになる。herdr-ctx は transcript の JSONL を読まない。

## サブコマンド

4 つのサブコマンドは、読む人と呼ばれる場面がそれぞれ違う。

### list

`herdr-ctx list` は、全 agent の使用率を 1 行 1 agent の JSON(JSON Lines)で出す。司令塔はこの 1 回の実行で worker 全員の残量を読める。`ctx_tokens` は、今の context のトークン数(sidecar の `total_input_tokens`)である。歯止めは `pct` でなく `ctx_tokens` で読む(Issue #875)。`pct` の分母は Claude Code の版と起動のしかたで変わるからである(「### self」参照)。`--table` を付けると、人が読む表(名前・状態・pct・最終更新)を出す。

```json
{"name":"commander-dotfiles","pane_id":"w3C:p1W","agent_status":"working","cwd":"/home/archie/dotfiles","pct":62,"ctx_tokens":620000,"context_window_size":1000000,"model":"Fable 5.1","last_turn_at":"2026-11-05T12:34:56Z","stale":false,"note":null,"session_match":true}
```

次の表は、値が欠けるときの出力を示す。どの場合も agent は一覧から落とさない。

| 状況 | 出力 |
|---|---|
| sidecar が無い | `pct` が null で、`note` が `"no sidecar"` になる |
| sidecar を読めない | `pct` が null で、`note` が `"unreadable sidecar"` になる |
| sidecar が agent の session のものでない | `session_match` が false になり、値はそのまま出る。`--table` は PCT に `(session?)` を添える |
| agent が Claude Code ではない(`herdr agent list` の `agent` が `claude` 以外) | context の欄が null で、`note` が `"not a claude agent"` になる。前の Claude Code の sidecar が pane に残っていても結合しない |
| `used_percentage` が null である(最初の API 呼び出しの前と `/compact` の直後) | `pct` が null で、`note` も null になる |
| sidecar に `total_input_tokens` が無い(トークン数を書く前の版の statusline が書いた sidecar) | `ctx_tokens` が null で、`pct` はそのまま出る |
| `updated_at` が 10 分より古い | `stale` が true になり、値はそのまま出る |

statusline はイベントでしか走らないので、待機中の agent も 10 分で `stale` になる。`stale` は値が古い可能性を示す印であり、値の誤りを意味しない。

`session_match` は、sidecar が agent の session のものかを示す。同じ pane で新しいセッションが最初の statusline の更新より前に始まると、前のセッションの sidecar が残っているからである。herdr-ctx は、sidecar の `session_id` と `herdr agent list` の `agent_session.value` を比べる。両方あって一致すれば true になる。違うときは、sidecar の `transcript_path` のファイル名(拡張子を除く)が `agent_session.value` と一致すれば true になり、それでも違えば false になる。どちらかが無ければ null になる。

裏の job に乗ったセッションでは、TUI 側と backend 側で id が違うことがある。そのため、値が正しくても false が付く可能性がある。司令塔が配備後に実機で確かめて、次の PR で判定を詰める。

### self

`herdr-ctx self` は、自分の pane の使用率と context のトークン数を 1 行で出す。Claude Code の UserPromptSubmit の hook がこのコマンドを呼び、stdout の内容が Claude の文脈に足される。

```text
context 75% (300k tokens, pane w3C:p1W, model Fable 5.1, as of 21:34)
```

`as of` の時刻は、実行した機械の地方時である。トークン数は、sidecar の `total_input_tokens`(今の context の量)を千の位で切り捨てた値である。切り捨てるので、上限に届く前に上限の値を表示することはない。context のトークン数が上限に達すると、`herdr agent get` で読んだ agent の名前に応じて、2 行目に次の表の助言を足す。

| agent の名前 | 上限 | 2 行目の内容 |
|---|---|---|
| `commander-` で始まる | 600,000 トークン | 次の worker の報告の節目で `/wtclose` を呼び、新しいセッションに交代する |
| それ以外 | 300,000 トークン | 差し戻しのラウンドを受ける前に、司令塔へ引き継ぎの準備を相談する |

上限はトークン数で持ち、使用率(`pct`)では判定しない(Issue #875)。使用率の分母は Claude Code が決める値で、版によって変わるからである。Claude Code 2.1.336 で `--autocompact 400k` を付けて起動した worker では、sidecar の `context_window_size` が 1,000,000 のままなのに、`used_percentage` の分母が約 400k になった。分母が 1M である前提で決めていた前の版の上限 30% は、約 120k トークンで発火した。

worker は起動のフラグ `--autocompact 400k` で自動の要約の窓 400k を明示して起動するので(`/wt` の SKILL.md の手順4)、要約は約 367k トークンで走る。worker の上限 300,000 トークンは、要約まで差し戻しの 1 ラウンド分(約 67k)の余白を残す値である(Issue #865)。司令塔は素の `claude` で起動し、窓はユーザー設定(`.config/claude/settings.json`)の最上位の `autoCompactWindow` で 1M に決まる(Issue #869)。司令塔の上限 600,000 トークンは、自動の要約(約 967k)まで、交代に要る量の約 3 倍の余白を残す値である(Issue #890)。上限を変えるときは、`/wt` の SKILL.md の「worker の自動の要約の窓と context の閾値」と同じ PR でそろえる。上限の定数(`src/report.rs` の `WORKER_LIMIT_TOKENS` と `COMMANDER_LIMIT_TOKENS`)は `watch` の既定の通知の閾値にも使われるので(「### watch」参照)、上限を変えると `watch` の通知も変わる。

sidecar に `total_input_tokens` が無いときは、`self` は 1 行目をトークン数なしの形(`context 62% (pane w3C:p1W, model Fable 5.1, as of 21:34)`)で出し、助言を出さない。トークン数を書く前の版の statusline が書いた sidecar が、これに当たる。読み手(hook の行を読む司令塔と worker)は、トークン数なしの 1 行を「トークン数を読めなかった」として扱い、割合を歯止めの判定に使わない。代わりに読む場所は、`/wt` の SKILL.md の手順9(司令塔)と、作業指示プロンプトのテンプレート(`.config/claude/skills/wt/templates/worker-brief.md`)の `## 制約`(worker)に書いてある。使用率と `context_window_size` からトークン数を逆算する案は採らなかった。分母の定義が変わると、逆算も知らせなしで外れるからである。

worker(名前が `commander-` で始まらない agent)の context が 400k トークンを超えると、`self` は上限の助言の後に、窓のずれを知らせる行を足す(Issue #868)。

```text
context が 400k トークンを超えたので、自動の要約の窓が 400k でない(起動の --autocompact 400k が外れている。herdr の復元の後など)。300,000 トークンの歯止めの根拠が当てはまらないことを司令塔へ知らせる(Issue #868)
```

窓 400k の worker は約 367k で自動の要約に入るので、context は 400k トークンを超えない。超えた worker は、起動のフラグ `--autocompact 400k` を失って、窓が設定の既定(1M)になっている。herdr が pane を `claude --resume <id>` で復元すると、こうなる(`docs/reference/nix-modules.md` の「Claude Code の pane の復元」)。境界は sidecar のトークン数と直接比べる(Issue #875)。前の版は、境界を使用率に直して比べていた(分母が 1M なら 40%)。そのため、分母が約 400k の worker では、実際には約 16 万トークンの所で境界を超えたと判定し、正しく起動した worker に窓のずれを誤って知らせた。窓が 400k 以下のモデルでは、context が 400k トークンを超えないので、ずれも知らせない。司令塔は窓が設定で 1M なので、この判定の対象にしない。

agent の起動の引数(`/proc/<pid>/cmdline`)を読んで `--autocompact` が無いことを見つける案(Issue #868 の案 B)は採らなかった。起動の引数の読み方が `/wtload` と `herdr-ctx` の 2 か所になり、`/proc` が無い機械では使えないからである。この判定は、ずれてから context が 400k を超えるまで気づけない。また、窓 400k の worker でも、自動の要約が走る直前に大きいツールの出力が重なると、context が一時的に 400k トークンを超えうる。この誤報が起きるかは確かめていない。気づくのが遅いと分かったとき、正しく起動した worker(`--autocompact 400k` 付き)に窓のずれを誤って知らせたとき、または Claude Code が自動の要約の走る位置を変えたときに、見直す。

`$HERDR_PANE_ID` か sidecar が無いときと使用率が null のときは、何も出さず終了コード 0 で終わる。sidecar を読めないときも同じである。トークン数が 300,000(2 つの上限の小さいほう)未満のときは、hook の実行を軽くするために `herdr` を呼ばない。窓のずれの境界(400k)は worker の上限より上にあるので、この条件でずれを取りこぼすことはない。`herdr` に繋がらないときは、1 行目だけを出して助言を省き、理由を stderr に 1 行書く。hook の主な役目は 1 行目の使用率とトークン数を届けることなので、このときも終了コードは 0 である。

hook から呼ばれたときは、stdin の JSON の `session_id` と `transcript_path` を sidecar の値と照らす。同じ pane で新しいセッションが最初の statusline の更新より前に prompt を送ると、前のセッションの sidecar が残っているからである。どちらかの鍵が両方にあって一致すれば、sidecar を使う。どちらも一致しないときは、何も出さず終了コード 0 で終わり、stderr に「sidecar は別の session のもの」と 1 行書く。`transcript_path` を第 2 の鍵にするのは、`/remote-control` などで裏の job に乗ったセッションでは、TUI 側と backend 側で session id が違うことがあるからである。stdin に照合できる JSON が無いときは、照合せずに出す。stdin が端末か空のときと、JSON でないときと、鍵が無いときがこれに当たる。手で `herdr-ctx self` を打ったときも同じである。

### reviews

`herdr-ctx reviews` は、決定者個人に割り当てられた open のレビュー依頼の一覧を、JSON で stdout に出す。検索の条件は `is:pr is:open user-review-requested:@me` である。herdr-ctx は `gh api` を子プロセスとして呼び、GitHub の検索 API(`search/issues`)に `sort=updated`、`order=desc`、`per_page=100` で 1 回だけ問い合わせる。認証は `gh` に任せるので、herdr-ctx はトークンを持たない。出力の形は「ファイルの形」の節の `reviews.json` と同じである。`reviews` はファイルを書かない。`reviews` は人が端末から打つコマンドなので、ログイン鍵束の状態を確かめずに `gh` を呼ぶ。鍵束の状態を確かめるのは `watch` だけである。

`review_requests` は `updated_at` の新しい順に並ぶ。herdr-ctx は、検索 API が返した順を並べ替えずに保つ。

依頼が 100 件を超えるとき、herdr-ctx は先頭の 100 件だけを `review_requests` に入れ、続きのページを取りに行かない。`total_count` は検索に一致した全体の数なので、読む側は `total_count` と `review_requests` の件数の差から「ほか n 件」を出せる。この形を選んだのは、問い合わせが 1 回で済んで実装が単純になり、新しい順の先頭 100 件があれば盤面には足りるからである。

次の表は、失敗したときの stderr の例を示す。どの場合も、herdr-ctx は理由を stderr に 1 行書き、stdout には何も出さず、終了コード 1 で終わる。

| 状況 | stderr の例 |
|---|---|
| `gh` が無い | `herdr-ctx: gh を実行できない: No such file or directory (os error 2)` |
| `gh` が失敗した(認証が切れたときなど) | `herdr-ctx: gh: Bad credentials (HTTP 401)` |
| `gh` が期限内に応答しない | `herdr-ctx: gh が 15 秒以内に応答しない` |
| 応答が壊れた JSON である | `herdr-ctx: GitHub の JSON を読めない: …` |
| 検索が途中で打ち切られた(応答の `incomplete_results` が true) | `herdr-ctx: GitHub の検索が途中で打ち切られた(incomplete_results)` |
| `repository_url` から `owner/name` を取り出せない | `herdr-ctx: repository_url を読めない: …` |

herdr-ctx は、検索が途中で打ち切られた応答も失敗として扱う。打ち切られた一覧を書くと、まだある依頼が一覧から消えて見えるからである。

### watch

`herdr-ctx watch` は、常駐して 30 秒おきに `list` と同じ計算をする。結果を `~/.herdr/ctx/agents.json` に書き、閾値を下から上に跨いだ agent ごとに、`herdr notification show` で 1 回だけ知らせる。閾値は context のトークン数(`ctx_tokens`)で持ち、使用率では判定しない(Issue #875)。周期は `--interval <秒>` で変えられる。

引数なしで起動した `watch` は、agent の役割ごとに次の表の閾値を使う(Issue #867)。役割の見分け方は `self` の助言と同じで、名前が `commander-` で始まれば司令塔、それ以外(名前が無い agent を含む)は worker である。閾値は `src/report.rs` の上限の定数(`COMMANDER_LIMIT_TOKENS`・`COMMANDER_OVERDUE_TOKENS`・`WORKER_LIMIT_TOKENS`)から作るので、上限を変えると `self` と `watch` の両方が変わる。

| 役割 | 閾値 | 根拠 |
|---|---|---|
| 司令塔 | 600,000 / 800,000 トークン | 600,000 は `self` の交代の助言の上限である。800,000 は、600,000 で交代しないまま進んだ司令塔への 2 度目の通知である。司令塔の窓は 1M なので、800,000 でも要約(約 967k)まで約 167k の余白が残る |
| worker | 300,000 トークン | `self` の引き継ぎの相談の上限である。窓 400k の worker は約 367k で自動の要約に入るので、それより上の閾値には届かない |

`--thresholds <トークン数のカンマ区切り>` を明示して起動した `watch` は、明示した値を役割によらず全部の agent に使う。値はトークン数で書く(例: `--thresholds 300000,600000`)。100 以下の値は、前の版の割合の書き方(`50,60,80` など)を写したものとみなし、`watch` はエラーで終わる。そのまま受けると、50 トークンで知らせる閾値になるからである。

全部の agent に 50 / 60 / 80 % を使っていた前の既定は、窓 400k の worker がどの閾値にも届かず、`self` と手順書が 30% を言う中で `watch` だけが 50% を待っていた。既定に 30 を足す案(Issue #867 の案 A)は採らなかった。窓 1M の司令塔にも要らない 30% の通知が出て、`watch` の既定と `self` の上限を別々に直すことになるからである。司令塔の 50% の通知を外したのは、手順書にも `self` の助言にも 50% に対応する決まりが無いからである。司令塔の交代の規則や worker の閾値が変わったときは、`report.rs` の上限の定数を直せば、この表も同じ値に変わる。

worker の context が 400k トークンを超えると、`watch` は窓のずれを 1 回知らせる(Issue #868)。境界と根拠は「### self」と同じである。通知の題は `<名前> context <トークン数>k tokens: 窓が 400k でない` で、本文の末尾に `--autocompact 400k が外れている` を足すので、ふつうの閾値の通知と見分けが付く。

通知の判定は次の規則に従う。

- 一度に複数の閾値を跨いだときは、通知を 1 回だけ出す。
- 起動して最初に見た値が閾値を超えていたときも、1 回知らせる。
- ふつうの閾値の通知の題は `<名前> context <トークン数>k tokens` である。トークン数は、`self` の 1 行目と同じく千の位で切り捨てる。
- トークン数が下がると、記録を今のトークン数以下の閾値まで下げる。このとき通知は出さない。同じ閾値をもう一度上に跨ぐと、再び知らせる。
- agent が一覧から消えると、その agent の記録を消す。
- 同じ pane で sidecar の `session_id` が変わると、前の session の記録を消してから判定する。前の session が 800k で知らせた pane で別の session が 620k から始まると、新しい session の閾値として 1 回知らせる。
- `session_match` が false の行は、通知を出さず、記録も変えない。別のセッションの値かもしれないからである。
- トークン数が null の周期は、同じ session の記録を変えない。`/compact` の直後の null で同じ閾値を知らせ直さないためである。トークン数を持たない古い sidecar も、同じ扱いにする。
- 通知に失敗したときは、知らせた記録を残さず、次の周期でもう一度試す。herdr は通知を表示しなかったときも成功の応答を返すので、応答の `shown` が `true` でないときも失敗として扱う。
- `notify_state.json` の保存に失敗したときは、メモリ上の記録を保ったまま、次の周期で保存をもう一度試す。
- 記録の段は数のまま比べ、単位を換算しない。配備の前の版は、段を割合(司令塔の 60 や 80、worker の 30 など)で記録していた。割合の記録は、どのトークン数の段よりも小さい数である。このため、上に跨いでいない段を知らせることはない。司令塔の記録が 60 のまま 550k の周期を迎えると、550k は司令塔のどの閾値にも届かないので、記録を消して何も知らせない。その後 600k を跨ぐと、1 回知らせる。
- 配備の直後に段の上にいる agent には、割合の記録が残っていても、通知が 1 回出る。前の版が同じ位置を割合で知らせていた agent(たとえば 60% を知らせ済みで 620k にいる司令塔)には、これが重複の通知になる。重複は配備の直後の 1 回だけで、次の周期からは知らせない。割合の記録をトークン数に換算して重複を防ぐ案は採らなかった。換算のコードが配備のためだけに残り続け、分母が約 400k の worker では、300k の通知を 1 回取りこぼすからである。重複の 1 回を許すほうが、失敗の向きが安全である。
- 窓のずれは、段とは別の印(`window_drift`)で 1 回だけ知らせる。前の版の記録には印が無いので、記録が 50 の worker でも、ずれは 1 回知らせる。印は記録が消えるまで残るので、境界のまわりでトークン数が上下しても知らせ直さない。トークン数が段にも境界にも届かなくなると、記録は消える。自動の要約などで記録が消えた後に、もう一度境界を超えると、再び知らせる。
- 窓のずれは、段に届いていない agent でも判定する。`--thresholds` に 400k より上の値だけを明示した起動では、境界が最小の閾値より下に来るからである。段に届かないまま窓のずれだけを知らせた記録は、`threshold` を 0 にする。その agent が後で最小の閾値を跨ぐと、ふつうの段の通知を 1 回知らせる。
- 窓のずれの題と本文は、ずれを初めて知らせる通知だけに付ける。ずれを知らせた後に上の段を跨いだ通知は、ふつうの題と本文にする。

herdr のソケットに繋がらないときは、stderr に 1 行書いて次の周期まで待つ。このとき `agents.json` は更新しない。SIGTERM を受けると、`watch` はそのまま終了する。

`watch` はスレッドを 2 本持つ。主スレッドは、ここまでに書いた agent の一覧と通知を受け持つ。もう 1 本のスレッドは、`reviews` と同じ取得を起動の直後に 1 回行い、以後は 5 分おきに行って、結果を `~/.herdr/ctx/reviews.json` に書く。この周期は `--reviews-interval <秒>` で変えられる。2 本のスレッドは状態を共有せず、書くファイルも別なので、`reviews.json` の更新は agent の一覧の周期と独立している。`gh` が遅くても失敗しても、agent の一覧と通知の 30 秒の周期は遅れない。GitHub の検索 API の上限は 1 分あたり 30 回なので、5 分おきの取得は上限に届かない。

スレッドは、`gh` を呼ぶ前に、ログイン鍵束(Secret Service の既定のコレクション)がロックされているかを読む。読むコマンドは `busctl --user get-property org.freedesktop.secrets /org/freedesktop/secrets/aliases/default org.freedesktop.Secret.Collection Locked` である。プロパティの読み取りは解錠を要求しない。次の表は、読んだ結果ごとの動きを示す。

| 鍵束の状態 | 判定の条件 | その周期の動き |
|---|---|---|
| ロックされている | `busctl` が `b true` を返した | `gh` を呼ばずに取得を見送る。`reviews.json` は書き換えない |
| 解錠されている | `busctl` が `b false` を返した | `gh` を呼ぶ |
| 確かめられない | `busctl` が無い、Secret Service が無い、`busctl` が失敗した、期限を過ぎた、出力を解釈できない | `gh` を呼ぶ |

ロックされている間に `gh` を呼ばないのは、呼び出しを繰り返すこと自体が鍵束を使えなくするからである。`gh` はトークンを読むために鍵束の解錠を要求する。画面が無い機械では、gnome-keyring-daemon は解錠のダイアログを起動できず、失敗のたびに記述子を 1 個失う。記述子が上限に達すると、利用者がログインしても鍵束を開けない(Issue #823)。linger が有効な機械では、`watch` が再起動の直後からログインの前まで動くので、この状況が起きる。

レビュー依頼の取得は、次の規則に従う。

- 鍵束の判定について stderr に書くのは、取得を見送り始めた周期と、取得を再開した周期だけである。状態が変わらない周期は書かない。5 分おきに同じ行を書くと journal が埋まるからである。見送り始めた周期は `herdr-ctx: 鍵束がロックされているので、レビュー依頼の取得を見送る` と書く。再開した周期は `herdr-ctx: 鍵束が解錠されたので、レビュー依頼の取得を再開する` と書く。ロックされた状態から確かめられない状態に変わって再開した周期は `herdr-ctx: 鍵束の状態を確かめられないので、レビュー依頼の取得を再開する` と書く。
- 取得・解釈・書き込みのどこかで失敗した周期は、`reviews.json` を書き換えない。理由は `herdr-ctx: レビュー依頼を更新できない: <理由>` の 1 行で stderr に書く。空の一覧で上書きすると、読む側には「依頼が 0 件」に見えるからである。読む側は `generated_at` で古さを判断する。
- 依頼が 0 件の周期は成功なので、`review_requests` が空の `reviews.json` を書く。
- 失敗した周期の後も、スレッドは止まらずに次の周期でもう一度取得する。万一 panic しても、その周期だけを捨てて続ける。スレッドが黙って止まると、`reviews.json` が古いまま誰も気づけないからである。
- `gh` が無い機械では、`reviews.json` は作られない。GitHub に繋がらない機械では、`reviews.json` は前の中身のまま残る。どちらの機械でも、agent の一覧と通知は今までどおり動く。

子プロセスの呼び出しには期限がある。`herdr` の期限は、`list` と `self` が 3 秒で、`watch` が 10 秒である。`gh` の期限は、`reviews` と `watch` のどちらも 15 秒である。`busctl` の期限は 10 秒で、過ぎると鍵束の状態は「確かめられない」になる。期限を過ぎると、herdr-ctx は子プロセスを止めて、失敗として扱う。`self` の期限を hook の 5 秒より短くしているのは、1 行目の使用率を出す時間を残すためである。環境変数 `HERDR_CTX_TIMEOUT_SECS` は、`herdr` と `gh` と `busctl` のすべての期限を上書きする。統合テストが期限を短くするために使う。

## ファイルの形

statusline と `watch` は、どちらも同じディレクトリの一時ファイルに書いてから置き換える。読む側が書きかけのファイルを見ることはない。

sidecar のファイル名は、pane id の `:` を `_` に置き換えたものである(例: `w3C_p1W.json`)。次の例は sidecar の中身を示す。

```json
{"pane_id":"w3C:p1W","session_id":"…","transcript_path":"…","cwd":"/home/archie/dotfiles","model_id":"claude-fable-5-1","model_name":"Fable 5.1","used_percentage":62,"context_window_size":1000000,"total_input_tokens":620000,"updated_at":"2026-11-05T12:34:56Z"}
```

`used_percentage` は statusline の入力の `context_window.used_percentage` をそのまま写した値である。入力に無いときは、statusline が `current_usage` から計算した値を書く。`total_input_tokens` は `current_usage` の 3 つのトークン数の合計である。

`agents.json` は、`generated_at` と、`list` の 1 行と同じ形の要素を持つ配列 `agents` からなる。`notify_state.json` は、pane id をキーに、今いる閾値(`threshold`)とその閾値を知らせた session(`session_id`)の組を値に持つオブジェクトである。窓のずれを知らせた記録だけは、`"window_drift": true` も持つ。この鍵は `false` のとき書かないので、窓のずれを知らない前の版も同じファイルを読める。段に届かないまま窓のずれだけを知らせた記録の `threshold` は 0 である。`null` にしないのは、前の版が `threshold` を整数としてしか読めないからである。`watch` を再起動しても同じ通知を繰り返さないように、この状態をファイルに残す。

`reviews.json` は、`herdr-ctx reviews` の出力と同じ形を持つ。盤面を映す窓がこのファイルを読むので、形を変えるときは窓の側も直す。次の例のリポジトリ名・題・作者は架空の値である。

```json
{
  "generated_at": "2026-11-14T02:13:38Z",
  "total_count": 152,
  "review_requests": [
    {
      "repo": "owner/name",
      "number": 123,
      "title": "Add the widget",
      "url": "https://github.com/owner/name/pull/123",
      "author": "login",
      "draft": false,
      "updated_at": "2026-11-13T09:00:00Z",
      "created_at": "2026-11-10T01:00:00Z"
    }
  ]
}
```

次の表は、各鍵の中身と出所を示す。

| 鍵 | 中身 |
|---|---|
| `generated_at` | 取得した時刻(UTC) |
| `total_count` | 検索に一致した全体の数。100 を超えても、`review_requests` は先頭の 100 件だけを持つ |
| `review_requests[].repo` | 検索 API の `repository_url` のうち、最初の `/repos/` より後ろ(`owner/name`) |
| `review_requests[].number` | PR の番号 |
| `review_requests[].title` | PR の題 |
| `review_requests[].url` | PR の画面の URL(検索 API の `html_url`) |
| `review_requests[].author` | PR を出した人の login(`user.login`)。応答に `user` が無いときは null |
| `review_requests[].draft` | draft の PR なら true。応答に `draft` が無いときは false |
| `review_requests[].updated_at`、`created_at` | 検索 API の時刻をそのまま写した値 |

`reviews.json` は、非公開のリポジトリの名前と PR の題を含みうる。そのため、このファイルを `~/.herdr/ctx/` の外に写さない。`watch` は、同じ機械の他のユーザーに読ませないように、`reviews.json` を所有者だけが読み書きできる権限(0600)で書く。`watch` は一時ファイルを作る時点で 0600 にするので、書いてから権限を変えるまでの間に中身を読まれることは無い。置き換える前のファイルが 0644 でも、置き換えた後のファイルは 0600 になる。`agents.json` と `notify_state.json` は、umask に従う今までの権限のまま書く。

## 常駐の起動のしかた

`nix/modules/herdr.nix` が、`herdr-ctx watch` を systemd の user service `herdr-ctx-watch` として定義する。`systemd.user.startServices` の既定値は `true` なので、`mise run nix:switch` を実行すると service が起動する。手で打つコマンドは要らない。

WSL 機で systemd の user session が動いていないときは、home-manager が service の起動を飛ばす。その機械では `watch` は常駐しない。`list` と `self` は sidecar を直接読むので、常駐が無くても動く。

## 確かめ方

`herdr-ctx` のテストは、`mise run nix:check` でも走る。`flake.nix` の `checks.herdr-ctx` が `herdr-ctx` をビルドし、`package.nix` の `doCheck = true` の `cargo test` を Nix のサンドボックスの中で走らせるからである。サンドボックスの中でだけ落ちるテスト（PATH に頼る偽のコマンドなど）は、`cargo test` だけでは見つからない。`herdr-ctx` のソースを変えた後の最初の 1 回だけ、Rust のビルドの分だけ遅くなる。

`mise run nix:switch` の後に、次の 5 つを確かめる。

1. `herdr-ctx list --table` の pct が、各 pane の statusline の `💭` の値と一致する。一致を見るには、対象の agent が switch の後に 1 ターン以上動いて、sidecar が書かれている必要がある。
2. `systemctl --user status herdr-ctx-watch` が `active (running)` を示す。
3. 新しい Claude Code のセッションの 2 ターン目以降の prompt で、文脈に `context n%` の行が入る。最初のターンでは出ない。最初の API 応答の前は `used_percentage` が null で、`self` は何も出さないからである。
4. 裏の job に乗ったセッション(`/remote-control` など)でも、文脈に `context n%` の行が入り、`herdr-ctx list` の `session_match` が false にならない。statusline が TUI 側と backend 側のどちらの session id を受け取るかが未確認なので、司令塔が配備後に確かめる。false が付くと、`watch` はその agent を知らせない。
5. `~/.herdr/ctx/reviews.json` の `generated_at` が 5 分以内の時刻を示し、`journalctl --user -u herdr-ctx-watch` に「レビュー依頼を更新できない」の行が続いていない。この行が続くときは、service から `gh` の認証を読めていない可能性がある。`generated_at` が古いまま「取得を見送る」の行があるときは、ログイン鍵束がロックされている。

## 開発

```sh
cd tools/herdr-ctx
cargo test                       # 単体テスト + tests/cli.rs(偽の herdr と偽の gh と偽の busctl で終了コードと出力を確かめる)
cargo run -- list --table
nix build .#herdr-ctx            # dotfiles のルートで実行する
mise run nix:check               # dotfiles のルートで実行する。checks.herdr-ctx が、Nix のサンドボックスの中で cargo test を走らせる
bash .config/claude/scripts/tests/statusline_sidecar_test.sh   # dotfiles のルートで実行する。sidecar の中身を確かめる
```

rustfmt の設定 `rustfmt.toml` は、リポジトリの規約に合わせてインデントを 2 スペースにしている。

## やらないこと

次の 6 つは、今の範囲に入れていない。

- `herdr pane rename` で pane のラベルに `[62%]` を付ける。agent の名前は `herdr agent prompt` の宛先なので触らない。
- transcript の JSONL を読む。形式が Claude Code の内部形式で、context window の大きさも分からないので、フォールバックとしても作らない。
- 常駐の HTTP サーバーを立てる。`watch` が書くファイルを読むだけで、司令塔も hook も足りる。
- ログイン鍵束を解錠する。herdr-ctx は状態を読むだけで、解錠はログインと利用者に任せる。
- レビュー依頼の 101 件目より先を、ページを辿って取る。理由は「reviews」の節に書いた。
- 自分が出した PR について、マージできるか、未解決の review thread の数、CI の結果を集める。これは別の Issue で扱う。
