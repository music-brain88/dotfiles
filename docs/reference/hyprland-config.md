# Hyprland の設定 / Hyprland Config

> **Diátaxis:** 📖 Reference

この文書は、`.config/hypr/` の設定ファイルの役割と、機械ごとの機能表 (`machine.lua`) と、動く壁紙 (`scripts/animated_wallpaper.sh`) の使い方をまとめる ([Issue #843](https://github.com/music-brain88/dotfiles/issues/843))。キーバインドは [keybindings.md](./keybindings.md) に、静止画の壁紙の生成は [nix-modules.md の「壁紙の生成と置き場」](./nix-modules.md#壁紙の生成と置き場) に書いてある。

`nix/modules/desktop.nix` は、`.config/hypr` を native profile の機械すべてに同じ内容で symlink する。機械によって有無を変えたい機能は、この文書の「機械ごとの機能表」で切り替える。

---

## 設定ファイルの一覧 / Files

次の表は、`.config/hypr/` の下のファイルと、それぞれが受け持つ設定を並べたものである。Hyprland 0.57 から設定は Lua で書き、`hyprland.lua` がほかの Lua ファイルを `require` で読む。

| ファイル | 役割 |
|---|---|
| `hyprland.lua` | 設定の入口。外観・入力・ジェスチャーを設定し、下の Lua ファイルを `require` で読む |
| `startup.lua` | 起動時に 1 回だけ動かすコマンド (`hyprland.start` のイベント)。hyprpaper と、機能表で有効な機械では動く壁紙を起動する |
| `machine.lua` | 機械ごとの機能表。ホスト名で機械を見分け、機能の有効・無効を返す |
| `keybinds.lua` | キーバインド |
| `window_rules.lua` | ウィンドウのルール |
| `monitors.lua` | モニターの配置と、ワークスペースの割り当てと、フタに合わせた内蔵画面の有効・無効 |
| `plugins.lua` | hyprpm のプラグイン (hyprtasking) の設定 |
| `themes/mocha.lua` | Catppuccin Mocha の色の表 |
| `hyprpaper.conf` | 静止画の壁紙 (hyprpaper) の設定 |
| `hypridle.conf` / `hyprlock.conf` | 画面の消灯とロックの設定 |
| `scripts/animated_wallpaper.sh` | 動く壁紙の起動・停止・絵柄の切り替え |
| `animated_wallpaper/kitty.conf` | 動く壁紙の kitty の設定 (配色・地の透明・文字の大きさ・描画の頻度・入力) |
| `animated_wallpaper/cava.conf` | 絵柄 `cava` の設定 (音の入力・色・フレームレート・バーの高さ) |

---

## 機械ごとの機能表 / Per-machine Features

`machine.lua` は、ホスト名で機械を見分け、機能ごとの有効・無効を決める。ホスト名は `/proc/sys/kernel/hostname` から読み、読めなければ `/etc/hostname` から読む。

- `MACHINES` の表は、ホスト名をキーにして、その機械で既定値から変える機能を書く。
- `MACHINES` に無い機械と、ホスト名を読めなかった場合は、すべての機能が `DEFAULTS` の値 (無効) になる。
- `MACHINES` の行に `DEFAULTS` に無い名前を書いても、その名前は読まれない。機能名を書き間違えても、何も有効にならない。

今の機能は次の 1 つである。

| 機能 | 既定値 | 有効にしている機械 | 有効のときに起きること |
|---|---|---|---|
| `animated_wallpaper` | `false` | `hexagon` (デスクトップ機) | `startup.lua` が起動時に `scripts/animated_wallpaper.sh start` を呼ぶ |

### 機能の足し方

利用者は、次の 3 か所を書いて機能を足す。

1. `machine.lua` の `DEFAULTS` に、機能名と無効の既定値 (`false`) を書く。
2. その機能を使う機械の `MACHINES` の行に、有効の値 (`true`) を書く。行が無い機械は、`<ホスト名> = { <機能名> = true },` の行を足す。ホスト名は `cat /proc/sys/kernel/hostname` で確かめる。
3. 機能を使う Lua ファイルで、`local machine = require("machine")` と読み、`if machine.enabled("<機能名>") then ... end` で分岐する。

`hyprctl reload` は `machine.lua` も読み直すが、`startup.lua` の `hyprland.start` の中の処理は起動時にしか動かない。起動時に何かを始める機能は、次にログインしたときから効く。

---

## 動く壁紙 / Animated Wallpaper

動く壁紙は、kitty の panel 機能 (`kitten panel --edge=background`) で背景の層 (layer-shell の background) に端末を全画面で貼り、その中で TUI の絵柄 (`cava` か `cmatrix`) を流す。`startup.lua` は、機能表で `animated_wallpaper` が有効な機械 (今は `hexagon` だけ) でだけ起動する。ほかの機械は hyprpaper の静止画のままになる。

### 静止画との重なり方

動く壁紙と hyprpaper は、同じ背景の層に全画面の面を 1 枚ずつ出す。Hyprland は、同じ層の面を作られた順に描くので、後から作った面が上に見える (hexagon で `hyprctl layers` と `grim` で確認した)。この性質を使い、動く壁紙は次のように静止画と並存する。

- hyprpaper は、どの機械でも今までどおり起動し、止めない。
- `animated_wallpaper.sh start` は、`hyprctl layers -j` に hyprpaper の層が出るのを最大 10 秒待ってから kitty の panel を作る。panel は hyprpaper より後に作られるので、静止画の上に見える。
- 動く壁紙を止めると、panel の面が消え、下にいた hyprpaper の静止画が見える。

### 起動・停止・切り替え

利用者は、`~/.config/hypr/scripts/animated_wallpaper.sh` に次のサブコマンドを付けて操作する。どの操作も、pid ファイルの PID が自分の起動した panel であることを確かめてから行う (「pid ファイル」節)。

| コマンド | 何をするか |
|---|---|
| `start [絵柄]` | 動く壁紙を起動する。絵柄を省くと既定の絵柄になる。もう動いていれば何もしない。起動から 10 秒以内に panel の層が `hyprctl layers` に出なければ、panel を止めて失敗で終わる |
| `stop` | 動く壁紙を止める。静止画が見える状態に戻る |
| `restart [絵柄]` | 止めて起動し直す。絵柄を省くと、今動いている絵柄で起動し直す |
| `switch <絵柄>` | 絵柄を替える (`restart <絵柄>` と同じ)。知らない絵柄なら、今の壁紙を止めずに断る |
| `toggle` | 動いていれば止め、止まっていれば既定の絵柄で起動する |
| `status` | 動いているかと、PID と絵柄を表示する。読むだけで、pid ファイルもプロセスも変えず、ロックも取らない。pid ファイルが自分の panel を指していないときは `stale pid file (pid=...)` と表示する。古いファイルか起動の途中かは区別できないので、断定しない |

`start` を手で打てば、機能表で無効の機械でも動く壁紙を起動できる。機能表が決めるのは、ログインしたときに自動で起動するかどうかだけである。

### 絵柄

次の表は、選べる絵柄と、それぞれの色と速さの設定を並べたものである。

| 絵柄 | 流すコマンド | 色 | 速さの設定 |
|---|---|---|---|
| `cmatrix` | `cmatrix -b -u 6 -C green` | `-C green` は、`kitty.conf` の 16 色の green (Mocha の green `#A6E3A1`) で描かれる | `-u` は描き直しの間隔 (0〜10、既定 4、大きいほど遅い) |
| `cava` (既定) | `cava -p animated_wallpaper/cava.conf` | `cava.conf` の `[color]` で、下から上へ Mocha の teal から red へのグラデーション | `cava.conf` の `framerate` (既定 60 を 30 に下げている) |

kitty の地は透明 (`kitty.conf` の `background_opacity 0.0`) なので、動く壁紙の後ろに hyprpaper の静止画 (Arch のグリフと `I use Arch btw` の文字) が透けて見え、その手前でバーや文字が動く。kitty が透明にするのは、地の色が `kitty.conf` の `background` (`#1E1E2E`、静止画の地と同じ Mocha の base) と同じセルだけである。絵柄のコマンドが自分で地の色を塗ったセルは透けない。kitty 自身の描画の頻度は、`kitty.conf` の `repaint_delay` (既定 10 ms を 33 ms に上げている) で抑えている。

`cava` は、既定の出力 (スピーカー) の音を PulseAudio の API で拾う (`cava.conf` の `method = pulse`)。音が鳴っていないときは、画面の下端に平らなバーの頭だけが出る。音が無い状態が 5 秒続くと、cava は FFT と描画を止める (`sleep_timer = 5`)。

cava は地の色を塗らない (文字の色だけを出す) ので、`kitty.conf` の透明な地がそのまま効く。cmatrix は、すべての文字の地を 16 色の 0 番 (`kitty.conf` の `color0`、`#45475A`) で塗る。Arch の cmatrix 2.0 が ncurses の `use_default_colors` を使わずにビルドされていて、地を既定の色にできないからである。`kitty.conf` は `transparent_background_colors #45475A` で 0 番の色の地も透明にしている。`color0` を変えるときは、この色も同じ値に変える。

### バーの高さ

`cava.conf` の `max_height = 45` は、cava のバーの高さを端末の高さの 45% までに抑える。45 は、バーが透けて見える静止画の Arch のグリフの裾に少しかかる値で、利用者が hexagon の実機で見て決めた。値の根拠は次の位置である。位置は 3840x1600 の画面 (hexagon の DP-3) で、静止画の PNG の画素から測った。

| 要素 | 画面の y (上から) | 高さに対する割合 |
|---|---|---|
| Arch のグリフ | 433〜963 | 27〜60% |
| 文字 `I use Arch btw` | 1074〜1163 | 67〜73% |
| `max_height = 45` のバーが届く範囲 | 880〜1599 (720px) | 55〜100% |

45% にすると、バーの上端は y = 880 まで届き、グリフの下端 (y = 963) に約 80px かかる。音が大きいときは、バーが文字 `I use Arch btw` の手前を横切る。利用者はこの見え方を承知している。既定の `max_height = 100` のままでは、音楽を流したときにバーが y = 953 まで伸びた (hexagon で確認)。静止画の絵柄の位置 (`tools/wallpaper/mocha_arch.svg`) か画面の縦横比が変わったときは、上の表を測り直して `max_height` を見直す。

### 既定の絵柄を替える

- その場だけ替えるときは、`animated_wallpaper.sh switch cmatrix` を打つ。次にログインしたときは既定の絵柄に戻る。
- いつも流す絵柄を替えるときは、`scripts/animated_wallpaper.sh` の先頭近くの `default_scene="cava"` の 1 行を書き換え、`mise run nix:switch` で配ってから `animated_wallpaper.sh restart <絵柄>` を打つ。
- 絵柄を足すときは、同じスクリプトの `scene_command` の `case` に、絵柄の名前と流すコマンドを足す。

### pid ファイル

`start` は、起動した kitty の panel の PID と絵柄を `$XDG_RUNTIME_DIR/animated_wallpaper.pid` に「PID 絵柄」の 1 行で書く。スクリプトのログは `$XDG_RUNTIME_DIR/animated_wallpaper.log` に残る。

pid ファイルが古いと、その PID が別のプロセスに再利用されていることがある。スクリプトは、pid ファイルを使う前に毎回 `/proc/<PID>/cmdline` を読む。そして、その PID が自分のユーザーのプロセスであり、引数に `panel` と `--app-id=animated_wallpaper` があることを確かめる。確かめられなかったときは、そのプロセスには触らず、pid ファイルだけを消す。停止 (`stop`) の kill と、二重起動の判定 (`start`) は、どちらもこの確認を通る。

pid ファイルを消すのは、ロックを取った操作 (`start`・`stop`・`restart`・`switch`・`toggle`) だけである。`start` は pid ファイルを書いた直後、子プロセスが `kitten panel` に置き換わるまでの一瞬、PID の確認に通らない。ロックの外で pid ファイルを消すと、この一瞬に書いたばかりの pid ファイルを消してしまい、panel を `stop` で止められなくなる。そのため `status` は読むだけにしている (PR #844 のレビュー)。`status` にロックを取らせないのは、`start` が panel の層を最大 10 秒待つあいだロックを持つので、`status` がその間止まるからである。

### 必要なパッケージ

動く壁紙は、`kitty` (panel 機能の `kitten` を含む) と、絵柄のコマンド (`cava`・`cmatrix`) を使う。この 3 つは、hyprpaper と同じく OS の層として pacman で入れる ([tool-management-map.md](./tool-management-map.md))。

```bash
sudo pacman -S kitty cava cmatrix
```

`kitten`・`hyprctl`・`jq`・絵柄のコマンドのどれかが無い機械では、`start` は何も起動せずに終わり、壁紙は静止画のままになる。このときもスクリプトは成功で終わるので、Hyprland の起動は止まらない。理由はログに書く。

### 注意

- **hyprpaper の層が 10 秒以内に出なかったとき**: `start` は待つのをやめ、そのまま kitty の panel を起動する。hyprpaper が入っていない機械や落ちた機械でも、動く壁紙は出る。スクリプトは `hl.exec_cmd` で裏で動くので、待っている間も Hyprland の起動は止まらない。時間切れはログに書く。
- **hyprpaper があとから起動し直されたとき**: hyprpaper の面が動く壁紙より後に作られるので、静止画が上に来て、動く壁紙が隠れる。`animated_wallpaper.sh restart` を打つと、panel が作り直されて静止画の上に戻る。hexagon では、動く壁紙の後に別の背景の面を作って隠し、`restart` で上に戻ることを確かめた。hyprpaper そのものを起動し直しての確認は、まだしていない。
- **静止画の絵柄を変えたとき**: cava のバーの高さ (`cava.conf` の `max_height`) は、静止画のグリフと文字の位置を見て決めた値である。`tools/wallpaper/mocha_arch.svg` の絵柄の位置か、画面の縦横比が変わったら、「バーの高さ」の節の表を測り直して値を見直す。
- **絵柄のコマンドが終わったとき**: kitty の panel も一緒に閉じ、静止画が見える状態に戻る。たとえば `cava.conf` で `method = pipewire` を指定すると、音声を PulseAudio が受け持つ機械 (hexagon) では cava がすぐに終わる。panel が消えたときは、ログと `animated_wallpaper.sh status` で確かめる。
- **入力**: panel は `--focus-policy=not-allowed` で起動するので、キーボードの入力を受け取らない。マウスについては、`kitty.conf` の `clear_all_mouse_actions yes` が、クリック・スクロール・選択の操作をすべて外す。壁紙の上でもカーソルは矢印のまま (`default_pointer_shape arrow`) で、止まっていても隠れない (`mouse_hide_wait 0`)。panel は layer-shell の面なので、`hyprctl clients` には出ず、ウィンドウの切り替えの対象にもならない。
- **モニターが複数あるとき**: kitty の panel は 1 つの出力にしか出せない。今のスクリプトは出力を指定しないので、Hyprland が選んだ 1 枚にだけ動く壁紙が出て、ほかのモニターは静止画のままになる。hexagon のモニターは 1 枚 (DP-3) である。
- **kitty の設定の置き場所**: kitty はこの壁紙のためだけに入れているので、設定は `~/.config/kitty/` ではなく `.config/hypr/animated_wallpaper/kitty.conf` に置き、`--config` で渡す。手で開いた kitty には効かない。

### 負荷

次の 2 つの表は、hexagon (RTX 2070 SUPER、3840x1600 の DP-3 が 1 枚) で、操作していない状態の負荷を条件ごとに 35 秒ずつ測った値である (2026-11-30)。各条件の直前に動く壁紙なしの基準値を測り、その範囲を各表の 1 行目に載せた。

- panel の CPU は、kitty の panel と、その子プロセス (絵柄のコマンドを含む) の CPU 時間の合計で、1 コアを 100% とした値である。
- GPU の使用率と消費電力は、`nvidia-smi --query-gpu=utilization.gpu,power.draw` の 1 秒ごとの値の平均である。

1 つ目の表は、絵柄ごとの速さの設定を比べた値である。この表は、音を鳴らさず kitty の地を不透明にしていたときに測った。

| 条件 (音なし、地は不透明) | panel の CPU | Hyprland の CPU | GPU の使用率 | GPU の消費電力 |
|---|---|---|---|---|
| 動く壁紙なし (基準値 6 回) | 0% | 0.0〜1.4% | 0.1〜17.5% | 17.5〜19.4 W |
| cmatrix `-u 4`、`repaint_delay 10` (どちらも既定値) | 18.6% | 3.8% | 30.4% | 26.0 W |
| cmatrix `-u 6`、`repaint_delay 33` (今の設定) | 13.4% | 3.9% | 26.6% | 26.5 W |
| cmatrix `-u 9`、`repaint_delay 50` | 9.7% | 2.1% | 26.1% | 22.2 W |
| cava `framerate 60`、`sleep_timer 0`、`repaint_delay 10` | 2.3% | 1.9% | 19.7% | 19.7 W |
| cava `framerate 30`、`sleep_timer 5`、`repaint_delay 33` (今の設定) | 1.2% | 0.8% | 7.5% | 19.6 W |

2 つ目の表は、音楽を流したまま、今の設定で地を透明にしたときと不透明にしたとき (`-o background_opacity=1.0`) を比べた値である。基準値の 1 回目 (GPU の使用率 27.2%、21.3 W) は、ほかのアプリの描画で高く出たので範囲から除いた。

| 条件 (音楽あり、今の設定) | panel の CPU | Hyprland の CPU | GPU の使用率 | GPU の消費電力 |
|---|---|---|---|---|
| 動く壁紙なし (基準値 4 回) | 0% | 1.6〜1.9% | 5.0〜6.5% | 18.1〜18.4 W |
| cava、地は透明 | 4.3% | 5.1% | 27.9% | 29.5 W |
| cava、地は不透明 | 4.0% | 4.6% | 28.1% | 26.9 W |
| cmatrix、地は透明 | 13.1% | 4.4% | 29.7% | 26.8 W |
| cmatrix、地は不透明 | 13.6% | 4.4% | 27.3% | 27.2 W |

2 つの表からは次のことが読み取れる。

- cmatrix は流れる文字で画面を描き直し続けるので、GPU の消費電力が基準値より 3〜9 W 上がる。cmatrix の `-u` と kitty の `repaint_delay` を大きくすると、panel の CPU と GPU の消費電力は下がる。GPU の使用率は、設定を下げても 26% 前後から下がらなかった。
- cava は、音が無いと画面がほとんど変わらないので、負荷は基準値とほぼ同じになる。音楽を流すとバーが動き続けるので、GPU の消費電力は基準値より 9〜11 W 上がり、cmatrix と同じくらいになる。
- 地を透明にしても、panel の CPU と GPU の使用率はほとんど変わらなかった。消費電力は、cava では透明のほうが 2.6 W 高く、cmatrix では差が無かった。条件ごとに 1 回ずつの計測なので、cava の差が透明によるものかは言い切れない。
- GPU の使用率は、ほかのアプリの描画によって基準値でも大きく揺れる。比べるときは、各条件の直前に基準値を測る。

負荷を下げたいときは、次の 3 か所の値を変える。

| 絵柄 | 変える値 | 置き場所 |
|---|---|---|
| cmatrix | `-u` (大きいほど文字が遅く流れ、軽くなる) | `scripts/animated_wallpaper.sh` の `scene_command` |
| cava | `framerate` (1 秒あたりの描画の回数) | `animated_wallpaper/cava.conf` |
| 両方 | `repaint_delay` (kitty が画面を描き直す最短の間隔、ミリ秒) | `animated_wallpaper/kitty.conf` |
