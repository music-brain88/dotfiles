# Hyprland の設定 / Hyprland Config

> **Diátaxis:** 📖 Reference

この文書は、`.config/hypr/` の設定ファイルの役割と、機械ごとの機能表 (`machine.lua`) と、モニターのプロファイル (`monitors.lua`) と、動く壁紙 (`scripts/animated_wallpaper.sh`) の使い方をまとめる ([Issue #843](https://github.com/music-brain88/dotfiles/issues/843)、[#848](https://github.com/music-brain88/dotfiles/issues/848)、[#849](https://github.com/music-brain88/dotfiles/issues/849))。キーバインドは [keybindings.md](./keybindings.md) に、静止画の壁紙の生成は [nix-modules.md の「壁紙の生成と置き場」](./nix-modules.md#壁紙の生成と置き場) に書いてある。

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
| `monitors.lua` | モニターの配置 (プロファイルの適用と保存) と、ワークスペースの役割の割り当てと、フタに合わせた内蔵画面の有効・無効。`hl` との糊だけを持つ |
| `monitor_profiles.lua` | モニターのプロファイルの純粋なロジック (組のキー、役割の自動割り当て、ファイルの読み書き、役割の決定)。`hl` に触らないので素の lua でテストできる |
| `tests/monitor_profiles_test.lua` | `monitor_profiles.lua` のテスト。`mise run hypr:monitor-profiles-test` で走らせる |
| `plugins.lua` | hyprpm のプラグイン (hyprtasking) の設定 |
| `themes/mocha.lua` | Catppuccin Mocha の色の表 |
| `hyprpaper.conf` | 静止画の壁紙 (hyprpaper) の設定 |
| `hypridle.conf` / `hyprlock.conf` | 画面の消灯とロックの設定 |
| `scripts/animated_wallpaper.sh` | 動く壁紙の起動・停止・絵柄の切り替え |
| `scripts/screenshot.sh` | 選択した領域のスクリーンショットを `~/Pictures/Screenshots/` に保存し、同じ画像をクリップボードにも入れる |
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

## モニターのプロファイル / Monitor Profiles

`monitors.lua` は、モニターの並び (位置・モード・scale・回転) とワークスペースの役割を、リポジトリではなく機械ローカルのプロファイルから読む ([Issue #848](https://github.com/music-brain88/dotfiles/issues/848)、[#849](https://github.com/music-brain88/dotfiles/issues/849))。机の上の並びは機械と場所ごとに違う状態なので、全部の機械で共有する設定ファイルには書かない。`~/.config/hypr` の各ファイルは Nix の store への symlink なので、GUI のツールに設定ファイルを書き換えさせる方式も使えない。そこで、GUI のツール (wdisplays) はライブの配置を動かすだけに使い、保存と適用は `monitors.lua` が受け持つ。

### 並びの変え方

利用者は、次の 4 つの手順で並びを変えて保存する。

1. `Super + Ctrl + M` を押して wdisplays を開く。
2. wdisplays でモニターを動かし、Apply を押す。wdisplays はライブの配置を変えるだけで、ファイルは書かない。
3. `Super + Ctrl + Shift + M` を押して、いまつないでいる組の並びを保存する。保存すると、組のモニターの枚数と各モニターの役割を Hyprland の通知が知らせる。`monitors.lua` は、保存したエントリをその場でモニターのルールとして当て直し、役割も割り当て直す。
4. wdisplays を閉じる。

wdisplays を開いている間は、wdisplays が当てた値を Hyprland がモニターのルールより優先する。その間は、フタを閉じても内蔵画面が無効にならないことがある。wdisplays が当てた値は wdisplays を閉じると外れるので、保存したら wdisplays を閉じる。保存せずに閉じた場合は、次にモニターのルールを当てたとき (抜き差し、フタの開閉、`hyprctl reload`) に、保存済みの並びか既定の自動配置へ戻る。

### 画面が映らなくなったとき

利用者は、画面が映らなくなったら `Super + Ctrl + Alt + M` を押す。このキーは、画面が見えない状態でも押せる脱出口である。たとえば、wdisplays で最後の 1 枚のモニターの Enabled を外して Apply すると、画面が無くなり、wdisplays の操作では戻せなくなる。

このキーは、次の 3 つを順に行う。

1. wdisplays を閉じる。wdisplays が当てた値は、モニターのルールより優先されるからである。
2. つないでいる全部の出力を、既定の配置 (推奨の解像度、自動配置) で有効にする。wdisplays を閉じただけでは、無効にされた出力は戻らない。Hyprland がルールを当て直すきっかけが要る。
3. プロファイル、フタの処理、役割を、抜き差しのときと同じ順で当て直す。保存済みの組であれば、保存した並びに戻る。フタを閉じたままであれば、内蔵画面は無効のままになる。

最後の 1 枚を無効にした場合は、キーを押さなくても `monitors.lua` が自動で同じ処理を行う。`monitors.lua` は、出力が消えるたびに約 0.5 秒待ってから数え直し、出力がつながっているのに有効なものが 1 枚も無ければ救出する。待つのは、出力が消えた時点では、抜かれたのか無効にされたのかを見分けられないからである。そのため、最後の 1 枚のモニターは無効にできない。救出のキーは、映っているはずなのに真っ暗なとき (モニターが映せないモードを選んだ、など) のためにある。`monitors.lua` はこの状態を検知できない。

このキーはプロファイルのファイルを書き換えない。保存の処理は無効かどうかを書かないので、モニターを無効にした状態がプロファイルに残ることも無い。

### 保存先とファイルの形

プロファイルは `$XDG_STATE_HOME/hypr/monitor_profiles.lua` に保存される。`XDG_STATE_HOME` が無いとき (または絶対パスでないとき) は、`~/.local/state/hypr/monitor_profiles.lua` に保存される。保存の処理は、同じディレクトリの一時ファイルに書いてから名前を付け替えるので、書きかけのファイルが読まれることは無い。ディレクトリが無ければ作る。

ファイルは Lua の表を返す。次の例は、外部モニター 2 枚と内蔵画面の組を保存したファイルである。description はすべて架空のものである。

```lua
return {
  ["Example Corp EX-2400 #SERIAL2\nExample Corp EX-2700 #SERIAL1\nExample Display Co. 0x0001"] = {
    monitors = {
      {
        description = "Example Corp EX-2400 #SERIAL2",
        mode        = "1920x1080@60.00",
        position    = "0x360",
        scale       = 1,
        transform   = 0,
        role        = "depot",
      },
      -- (外部モニター EX-2700 と内蔵画面の行が続く)
    },
  },
}
```

次の表は、各行の項目と、その値の意味を並べたものである。

| 項目 | 値の意味 |
|---|---|
| `description` | Hyprland が返すモニターの description (シリアルを含む)。ルールは `desc:` でこの文字列を指すので、挿すポートが変わっても並びは崩れない |
| `mode` | モードのピクセル数とリフレッシュレート。scale も回転も掛けない値で書く。Hyprland は、いちばん近いモードを選ぶ |
| `position` | scale を掛けた後の論理ピクセルでの位置 |
| `scale` / `transform` | 拡大率と回転 (0〜7) |
| `role` | ワークスペースの役割。次の「役割」の節を参照 |

利用者が行を手で書き換えるときは、次の表の形の値だけを書ける。表の形は、Hyprland 0.57 のモニターのルールの解釈が受け付ける形のうち、行に書いてよいものに絞ってある。どれかの行が表の形に合わないと、`monitors.lua` はファイル全体を壊れたものとして扱う (「ファイルが無いとき・壊れているとき」の節)。Hyprland は誤った値を受け取っても、誤りを記録して残りの項目だけを更新したルールを登録するので、読み込みの時点で落としている。

| 項目 | 書ける値 |
|---|---|
| `mode` | `preferred`、`highrr`、`highres`、`maxwidth` のどれかの語、または `幅x高さ`、または `幅x高さ@リフレッシュレート` (保存の処理が書く形)。幅・高さ・リフレッシュレートは正の数で書く。modeline は書けない |
| `position` | `auto`、`auto-right`、`auto-left`、`auto-up`、`auto-down`、`auto-center-right`、`auto-center-left`、`auto-center-up`、`auto-center-down` のどれかの語、または `整数x整数` (負の数も書ける) |
| `scale` | 文字列の `"auto"`、または 0.25 以上 10 以下の数。下限は Hyprland が 0.25 未満を拒むことに合わせた。Hyprland に上限は無く、上限 10 は書き間違いを拾うために `monitor_profiles.lua` が置いたもの |
| `transform` | 0〜7 の整数。省くと 0 (回転なし) として当てる |
| `role` | `workbench`、`depot`、`spare`、`none` のどれか。省くと役割なしになる |

`monitors.lua` はこのファイルを空の環境で読むので、ファイルの中からは `os` も `io` も呼べない。それでも中身は Lua として実行されるので、ファイルは利用者だけが書ける場所 (利用者の state ディレクトリ) に置く。

### 組の見分け方と適用

プロファイルの各エントリは、つないでいるモニターの組 1 つに対応する。エントリのキーは、組の全モニターの description を並べ替えて改行でつないだ文字列である。キーは、つないだ順序にもポートにも依らない。フタを閉じて無効にした内蔵画面もキーに数えるので、フタを開け閉めしても同じ組のままになる。

`monitors.lua` は、設定を読み込んだときと、モニターをつないだとき・抜いたときに、組のキーを計算して次のように振る舞う。

- キーが保存済みのエントリと完全に一致したときは、各モニターにその行の配置を当てる。
- 一部のモニターだけが一致する組 (保存した 3 枚のうち 2 枚をつないだ組など) には、エントリを当てない。3 枚の組の座標を 2 枚に当てると、画面が離れて配置されるからである。
- 一致が無いときは、既定のルール (推奨のモード、自動の位置と scale) で自動配置する。前の組のエントリで当てたルールは、既定のルールで宣言し直して消す。Hyprland のモニターのルールは設定を読み直すまで残るので、宣言し直さないと前の組の座標が残るからである。

初めてつなぐ組は、利用者が 1 回並べて保存するまで自動配置になる。ノート PC では、外部モニターをつないだ組と、ノート PC 単体の組を、それぞれ 1 回ずつ保存する。ノート PC 単体の組を保存しないと、内蔵画面の scale は Hyprland が自動で決める。プロファイルを保存していない機械 (デスクトップ機など) では、モニターの配置はこの仕組みの前と変わらない。ワークスペースの振る舞いだけが変わる (次の「役割」の節)。

### 役割

ワークスペースの役割は、一致したエントリの各行の `role` で決まる。次の表は、`role` に書ける値と、その役割が受け持つワークスペースを並べたものである。

| `role` | 役割 | 受け持つワークスペース |
|---|---|---|
| `workbench` | 作業台 | ws1〜3 |
| `depot` | 詰め所 | ws4〜6 |
| `spare` | 予備 | ws7〜9 |
| `none` | 役割なし | 割り当てない |

保存の処理は、`role` を次の規則で自動で振る。

- 外部モニターは、モードのピクセル数が広い順に作業台、詰め所とする。内蔵画面が無ければ 3 枚目は予備とし、残りは `none` とする。
- 内蔵画面 (出力名が `eDP` で始まる出力) は、外部モニターがあれば予備とし、無ければ作業台とする。

自動で振った `role` が合わないときは、利用者がファイルの `role` を書き換えてから `hyprctl reload` を打つ。同じ組の並びを保存し直しても、その組のエントリに既にある `role` は書き換えない。そのため、手で直した `role` は残る。同じ `role` を 2 つの行に書いたときは、ファイルで先にある行がその役割を取る。

一致するエントリが無い組では、`monitors.lua` は次のように役割を割り当てる。

- 内蔵画面がある機械 (ノート PC) では、内蔵画面を作業台にし、詰め所と予備は割り当てない。外部モニターを抜いて一致が外れると、ws1〜3 は中のウィンドウごと内蔵画面へ戻る。
- 内蔵画面も無い機械 (デスクトップ機) では、役割のルールを宣言しない。この仕組みの前は、つないでいないモニター宛ての役割のルール (ws1〜6) が宣言されていたので、ウィンドウの無いワークスペースも空のまま残っていた。この仕組みの後は、ウィンドウの無いワークスペースは Hyprland が消す。空のワークスペースを残したい場合は、利用者がデスクトップ機でも並びを 1 回保存する。保存すると、そのモニターが作業台になり、ws1〜3 が空でも残る。詰め所と予備は割り当て先のモニターが無いので残らない。

俯瞰 (hyprtasking) のマスの数は、役割を持つ有効なモニターが 2 枚以上なら 1 行 3 列になり、そうでなければ 3 行 2 列になる。役割を持つモニターが無い役割は、ルールを無効にする。予備を内蔵画面に割り当てたままにすると、ノート PC 単体のときに hyprtasking が ws7〜9 のマスを先に確保し、詰め所 (ws4〜6) が俯瞰からあふれるからである。

### フタとの関係

フタを開けたときに内蔵画面に当てるルールは、いま当てているエントリの内蔵画面の行である。そのため、フタを開けると、内蔵画面の配置と scale はプロファイルの行どおりに戻る。一致するエントリが無いときは、内蔵画面に既定のルールを当てる。

Hyprland は、ルールで出力を無効にしたときにも、抜いたときと同じ `monitor.removed` のイベントを出す。このイベントは、フタを閉じて内蔵画面を無効にしたときにも届く。`monitors.lua` は内蔵画面の `monitor.removed` を「無効になった」と読み、組のキーから外さない。内蔵画面は物理的に抜けないからである。そのため、フタを閉じても組は変わらず、外部モニターの並びと役割もそのまま残る。

フタを閉じて内蔵画面を無効にしたまま保存すると、無効な内蔵画面の配置は読めない。この場合、保存の処理は、その組の保存済みの行の配置を残す。保存済みの行が無いときは、既定の配置 (`preferred` / `auto` / `auto`) を書く。

### ファイルが無いとき・壊れているとき

プロファイルのファイルが無いのは正常な状態で、`monitors.lua` は通知を出さずに既定のルールで続ける。ファイルが壊れているとき (Lua の構文の誤り、「保存先とファイルの形」の節の表に合わない値、キーと行の description の食い違いなど) は、`monitors.lua` は設定の読み込み 1 回につき 1 回だけ通知を出し、既定のルールで続ける。Hyprland の起動は止まらない。

ファイルが壊れている間は、保存のキーを押しても保存しない。上書きすると、読めなかったほかの組のエントリも消えるからである。利用者は、通知に出たファイルのパスと理由を見てファイルを直すか消し、保存し直す。

### 制約

プロファイルの保存と適用には、次の 3 つの制約がある。

- 同じ description のモニターが 2 枚ある組は保存できない。EDID にシリアルが無い同じ機種を 2 枚つないだときに起こる。保存のキーは、通知で理由を知らせて何もしない。
- 外部モニターを wdisplays で無効にして保存しても、無効であることは記録されない。プロファイルの行に有効・無効の項目が無いので、次に適用したときにそのモニターは有効に戻る。
- 外部モニターを wdisplays などルール以外の経路で無効にすると、`monitors.lua` はそのモニターを抜かれたものとして扱う。Hyprland が抜いたときと同じ `monitor.removed` を出し、`monitors.lua` は外部モニターについては抜いたのか無効にしたのかを見分けないからである。組のキーからそのモニターが外れるので、多くの場合は一致が外れて既定の配置になる。

### 必要なパッケージ

wdisplays は、Hyprland と同じく OS の層として pacman で入れる ([tool-management-map.md](./tool-management-map.md))。

```bash
sudo pacman -S wdisplays
```

wdisplays のウィンドウは、`window_rules.lua` のルールで浮かせて画面の中央に出す。wdisplays は GTK3 のアプリで、自前のタイトルバーの影のための透明な余白を持つ。この余白があると、Hyprland の上では中身がウィンドウの枠から右下へずれて描かれ、閉じるボタンが枠の外に切れる。`.config/gtk-3.0/gtk.css` がこの影と余白を消す (GTK3 のアプリ全部に効く)。wdisplays が無い機械でも、保存のキーはいまの配置をそのまま保存できる。

### テスト

`monitor_profiles.lua` のテストは、`mise run hypr:monitor-profiles-test` で走らせる。テストは素の lua (Hyprland の中の Lua と同じ 5.5) で動き、Hyprland にも実物の `~/.local/state` にも触らない。ファイルを書くテストは、`mktemp -d` で作った一時ディレクトリだけを使う。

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
