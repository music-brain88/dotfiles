# Keybindings / キーバインド

> **Diátaxis:** 📖 Reference

このドキュメントでは、dotfilesリポジトリで設定されているキーバインドとショートカットを説明します。

---

## 📚 Table of Contents

- [Fish Shell](#-fish-shell)
- [herdr](#-herdr)
- [herdr-app](#-herdr-app)
- [Tmux](#%EF%B8%8F-tmux-deprecated-herdrへ移行中) *(deprecated)*
- [Hyprland](#-hyprland)
- [Neovim](#-neovim) *(separate document)*
- [Shell Aliases](#-shell-aliases)

---

## 🐟 Fish Shell

Fish shellのキーバインドは `.config/fish/functions/fish_user_key_bindings.fish` で定義されています。

### Fuzzy Finder (skim)

次の表は、[skim](https://github.com/lotabout/skim) を使ったファジーファインダー連携のキーバインドを並べたものです。

| Keybind | Description | 説明 |
|---------|-------------|------|
| `Ctrl+t` | File search with preview | ファイル検索（プレビュー付き） |
| `Alt+r` | Command history search | コマンド履歴検索 |
| `Alt+e` | Directory search | ディレクトリ検索・移動 |

### History Search (atuin)

| Keybind | Description | 説明 |
|---------|-------------|------|
| `Ctrl+r` | Command history search with [atuin](https://atuin.sh) (filter by exit code and cwd) | atuin の履歴検索（exit code・cwd で絞れる） |

### Git Integration

| Keybind | Description | 説明 |
|---------|-------------|------|
| `Ctrl+y` | Git branch checkout with skim | ブランチをskim選択してcheckout |

### Docker Integration

| Keybind | Description | 説明 |
|---------|-------------|------|
| `Alt+d` | Select Docker container and show logs | Dockerコンテナ選択＆ログ表示 |

### skim Tips

- `Ctrl+t` のファイル検索では `bat` によるシンタックスハイライト付きプレビューが表示されます。
- `Ctrl+y` のブランチ選択では最新20件のコミットログがプレビュー表示されます。
- `Alt+d` のDocker選択では `p` キーでプレビュー（ログ）の表示/非表示を切り替えられます。

---

## 🤖 herdr

herdrの設定は `.config/herdr/config.toml` で定義されています。keybindは旧tmux設定を踏襲しています。

### Prefix Key

| Key | Description |
|-----|-------------|
| `Ctrl+g` | Prefix key (prefixキー) |

### ナビゲーション4層モデル

herdrのナビゲーションは one-shot キーだけでなく、**モード層**(NAVIGATE モード / セッションナビゲーター)も持つ(実機検証済み・2026-07-07)。用途に応じて4層を使い分ける。

| 層 | 手段 | 用途 |
|---|------|------|
| 俯瞰 | `prefix + g` セッションナビゲーター(+状態フィルタ) | 艦隊トリアージ・遠距離ジャンプ |
| 歩行 | `prefix + w` NAVIGATE モード | 見回り・その場の管理操作 |
| 直行 | indexed (`prefix + 1..9` タブ / `prefix + shift + 1..9` ワークスペース / `prefix + alt + 1..9` エージェント) | 反射ジャンプ |
| 割り込み | `prefix + o` 通知ジャンプ | 呼ばれた時 |

#### 俯瞰: セッションナビゲーター (`prefix + g`)

セッションナビゲーターは、全 workspace × tab × pane をツリー表示します。

| Keybind | Description | 説明 |
|---------|-------------|------|
| `/` | Search | 検索 |
| `j/k` / `↑/↓` | Move | 上下移動 |
| `enter` | Switch to selected | 選択先へ切替 |
| `b` | Filter: blocked | 状態フィルタ: ブロック中 |
| `w` | Filter: working | 状態フィルタ: 作業中 |
| `i` | Filter: idle | 状態フィルタ: 待機中 |
| `d` | Filter: done | 状態フィルタ: 完了 |
| `a` | Filter: all | 全表示 |

「詰まってる作業者だけ表示して駆けつける」は `prefix+g → b → enter` で完結する。

#### 歩行: NAVIGATE モード (`prefix + w`)

NAVIGATE モードに入ると、画面下部にバーが表示されます。モード滞在中はベアキー(prefixなし)で操作できます。

| Keybind | Description | 説明 |
|---------|-------------|------|
| `↑ / ↓` | Switch workspace | ワークスペース切替 |
| `→` | Move to pane | ペインへ移動 |
| `g` | Open navigator | ナビゲーターを開く |
| `c` | New tab | 新規タブ |
| `v` / `\|` / `-` | Split pane | ペイン分割 |
| `z` | Zoom | ズーム |
| `r` | Resize mode | リサイズモード |
| `x` | Close | 閉じる |
| `esc` | Back | 戻る |

#### 直行: indexed ジャンプ

| Keybind | Description | 説明 |
|---------|-------------|------|
| `prefix + 1..9` | Jump to tab | タブへ直行 |
| `prefix + shift + 1..9` | Jump to workspace | ワークスペースへ直行 |
| `prefix + alt + 1..9` | Jump to agent | エージェントへ直行 |

#### 割り込み: 通知ジャンプ

| Keybind | Description | 説明 |
|---------|-------------|------|
| `prefix + o` | Jump to the pane that raised a notification | 通知を上げたペインへジャンプ |

### Pane Operations

| Keybind | Description | 説明 |
|---------|-------------|------|
| `prefix + \|` / `prefix + v` | Split pane vertically | ペインを縦に分割 |
| `prefix + -` | Split pane horizontally | ペインを横に分割 |
| `prefix + h/j/k/l` | Move between panes (Vim-style) | ペイン間を移動 (Vim風) |
| `prefix + z` | Zoom focused pane | ペインをズーム |
| `prefix + x` | Close pane | ペインを閉じる |
| `prefix + r` | Resize mode (then `h/j/k/l`) | リサイズモード (h/j/k/lで調整) |

### Tab (Window) Operations

| Keybind | Description | 説明 |
|---------|-------------|------|
| `prefix + c` | New tab | 新規タブ |
| `prefix + Ctrl+h` / `prefix + p` | Previous tab | 前のタブへ |
| `prefix + Ctrl+l` / `prefix + n` | Next tab | 次のタブへ |
| `prefix + 1..9` | Jump to tab | タブへジャンプ |

### Session / Workspace

| Keybind | Description | 説明 |
|---------|-------------|------|
| `prefix + q` | Detach (session keeps running) | デタッチ (セッションは維持) |
| `prefix + w` | Enter NAVIGATE mode | NAVIGATE モードへ入る |
| `prefix + g` | Open session navigator | セッションナビゲーターを開く |
| `prefix + b` | Toggle sidebar | サイドバー表示切替 |
| `prefix + Shift+r` | Reload config | 設定ファイルをリロード |
| `prefix + ?` | Show all keybindings | 全keybind一覧を表示 |

### Copy Mode

`prefix + [` でコピーモードに入ります。コピーモードではviキーバインドを使用します。

| Keybind | Description | 説明 |
|---------|-------------|------|
| `v` | Begin selection | 選択開始 |
| `y` | Copy to clipboard | クリップボードにコピー |
| `q` / `Esc` | Exit copy mode | コピーモードを抜ける |

herdr はマウス操作にネイティブに対応しています (クリック・ドラッグ選択・境界ドラッグでリサイズ)。

---

## 🪟 herdr-app

herdr-app(GUI の Herdr アプリ)のキーは `.config/herdr-app/keys.json` と、自作の mod の `.config/herdr-app/mods/prefix/`・`.config/herdr-app/mods/navigator/` で定義されています。キーは、上の herdr(TUI)の割り当てを継承しています。

herdr-app の `keys.json` は、1 つのキーに 1 つの動作しか書けません。prefix キーの後に 1 キーを押す 2 段押しは、`prefix` の mod が実現しています。`Ctrl+g` を押すと `prefix` の mod が小さい popup を開き、次の 1 キーを読んで、元の pane にコマンドを流して閉じます。

このリポジトリのファイルは、まだ自動では配られません。配るタスクは Issue #1014 が作ります。それまでは、`mods/prefix/` と `mods/navigator/` を `~/.config/herdr-app/mods/` へ写し、`keys.json` の `global` の `ctrl-g` と `mod:prefix` の節を、実機の `~/.config/herdr-app/keys.json` へ手で足します。

### Prefix Key

| Key | Description |
|-----|-------------|
| `Ctrl+g` | Prefix key (prefixキー)。popup が開く |
| `Ctrl+g` `Ctrl+g` | Send `Ctrl+g` to the terminal (tmux の `send-prefix` 相当)。中で動く herdr や tmux に prefix を届ける |

app が `Ctrl+g` を取るので、端末の中のプログラムに `Ctrl+g` を届けるには 2 回押します。

### Prefix の後のキー

| Keybind | Description | 説明 |
|---------|-------------|------|
| `prefix + -` | Split pane horizontally | ペインを横に分割 (下に新しい pane) |
| `prefix + \|` / `prefix + v` | Split pane vertically | ペインを縦に分割 (右に新しい pane) |
| `prefix + h/j/k/l` | Move between panes (Vim-style) | ペイン間を移動 (Vim風) |
| `prefix + z` | Zoom focused pane | ペインをズーム |
| `prefix + x` | Close pane | ペインを閉じる |
| `prefix + r` | Resize mode | リサイズモードへ入る |
| `prefix + w` | NAVIGATE mode | NAVIGATE モードへ入る |
| `prefix + g` | Open navigator | ナビゲーターを開く |
| `prefix + o` | Jump to the agent that needs you | 呼んでいる agent へジャンプ |
| `prefix + c` | New tab | 新規タブ |
| `prefix + Shift+c` | New space | 新規 space (herdr の workspace に当たる) |
| `prefix + Ctrl+h` / `prefix + p` | Previous tab | 前のタブへ |
| `prefix + Ctrl+l` / `prefix + n` | Next tab | 次のタブへ |
| `prefix + 1..9` | Jump to tab | タブへ直行 |
| `prefix + Shift+1..9` | Jump to space | space へ直行 |
| `prefix + Alt+1..9` | Jump to agent | エージェントへ直行 |
| `prefix + b` | Toggle sidebar | サイドバー表示切替 |
| `prefix + ?` | Show all keybindings | 全keybind一覧を表示 |

割り当ての無いキーを押すと、popup は閉じずに、届いたキーの名前を出します。`Esc` で閉じます。

`prefix + o` は、状態が blocked の agent を done の agent より先に選び、同じ状態の中では最後に状態が変わった agent を選びます。今居る agent は選びません。当てはまる agent が居ないときは、通知を 1 つ出します。

### リサイズモード (`prefix + r`)

| Keybind | Description | 説明 |
|---------|-------------|------|
| `h/j/k/l` / `←/↓/↑/→` | Move the border by 40px | 境界を 40px ずつ動かす |
| `Esc` / `Enter` / `q` | Leave | 抜ける |

### NAVIGATE モード (`prefix + w`)

| Keybind | Description | 説明 |
|---------|-------------|------|
| `↑ / ↓` | Switch space | space 切替 (モードに留まる) |
| `→` / `Enter` | Move to pane | ペインへ移動 |
| `g` | Open navigator | ナビゲーターを開く |
| `c` | New tab | 新規タブ |
| `v` / `\|` / `-` | Split pane | ペイン分割 |
| `z` | Zoom | ズーム |
| `r` | Resize mode | リサイズモード |
| `x` | Close | 閉じる |
| `esc` | Back | 戻る |

herdr の NAVIGATE モードと違い、`↑ / ↓` と `r` のほかのキーは、1 回押すと popup が閉じます。

### ナビゲーター (`prefix + g`)

ナビゲーターは、全部の space × tab × pane を、畳まずにツリー表示します。見出しに、状態ごとの pane の数が出ます。

| Keybind | Description | 説明 |
|---------|-------------|------|
| `/` | Search | 検索 (`Enter` で絞ったまま移動に戻る) |
| `j/k` / `↑/↓` | Move | 上下移動 |
| `enter` | Switch to selected | 選択先へ切替 |
| `b` | Filter: blocked | 状態フィルタ: ブロック中 |
| `w` | Filter: working | 状態フィルタ: 作業中 |
| `i` | Filter: idle | 状態フィルタ: 待機中 |
| `d` | Filter: done | 状態フィルタ: 完了 |
| `a` | Filter: all | 全表示 |
| `esc` | Close | 閉じる |

ナビゲーターが出すのは、herdr-app の space だけです。herdr-app の端末の中で動かしている herdr(TUI)の workspace は、1 つの pane として出ます。

### herdr から継承していないキー

| herdr のキー | 役 | 理由 |
|---|---|---|
| `prefix + [` | Copy mode | herdr-app にコピーモードが無い |
| `prefix + q` | Detach | herdr-app は、窓を閉じても端末が動き続ける |
| `prefix + Shift+r` | Reload config | `keys.json` は、保存した時点で効く |

### Prefix を使わないキー

`keys.json` の `global` と `terminal` の節には、herdr-app の既定に近い同時押しのキーも残しています(`Alt+h/j/k/l` でペイン移動、`Ctrl+Shift+o` / `Ctrl+Shift+e` で分割、`Ctrl+Shift+k` で picker など)。全部の一覧は `prefix + ?` で出ます。

---

## 🖥️ Tmux (deprecated: herdrへ移行中)

> **Note**: herdrへの併存移行期間中です。移行完了後にこのセクションと設定は削除されます。

Tmuxの設定は `.tmux.conf` で定義されています。

### Prefix Key

デフォルトの `Ctrl+b` から変更されています。

| Key | Description |
|-----|-------------|
| `Ctrl+g` | Prefix key (prefixキー) |

### Pane Operations

| Keybind | Description | 説明 |
|---------|-------------|------|
| `prefix + \|` | Split pane vertically | ペインを縦に分割 |
| `prefix + -` | Split pane horizontally | ペインを横に分割 |

### Pane Navigation (Vim-style)

| Keybind | Description | 説明 |
|---------|-------------|------|
| `prefix + h` | Move to left pane | 左のペインへ移動 |
| `prefix + j` | Move to bottom pane | 下のペインへ移動 |
| `prefix + k` | Move to top pane | 上のペインへ移動 |
| `prefix + l` | Move to right pane | 右のペインへ移動 |

### Window Navigation

| Keybind | Description | 説明 |
|---------|-------------|------|
| `prefix + Ctrl+h` | Previous window | 前のウィンドウへ |
| `prefix + Ctrl+l` | Next window | 次のウィンドウへ |

### Pane Resizing

| Keybind | Description | 説明 |
|---------|-------------|------|
| `prefix + H` | Resize pane left (5 cells) | ペインを左に5セル拡大 |
| `prefix + J` | Resize pane down (5 cells) | ペインを下に5セル拡大 |
| `prefix + K` | Resize pane up (5 cells) | ペインを上に5セル拡大 |
| `prefix + L` | Resize pane right (5 cells) | ペインを右に5セル拡大 |

### Utility

| Keybind | Description | 説明 |
|---------|-------------|------|
| `prefix + r` | Reload tmux config | 設定ファイルをリロード |
| `prefix + C` | Launch / re-attach a persistent Claude Code popup (per git root) | git リポジトリ root ごとの永続 Claude Code セッションを popup で起動・再アタッチ（popup 内で `prefix + d` でデタッチ、セッションは維持） |

### Copy Mode

Tmux のコピーモードはviキーバインドを使用します。

| Keybind | Description | 説明 |
|---------|-------------|------|
| `v` | Begin selection | 選択開始 |
| `y` | Copy to clipboard | クリップボードにコピー |
| Scroll up | Enter copy mode | コピーモードに入る |

### Mouse Support

マウス操作が有効化されています。スクロールでコピーモードに入り、最後までスクロールダウンすると自動的に抜けます。

---

## 🪟 Hyprland

Hyprlandのキーバインドは `.config/hypr/keybinds.lua` で定義されています(Hyprland 0.57 から設定は Lua で書きます)。

> **Note**: メインの修飾キーは `Super` (Windowsキー) です。以下では `Super` と表記します。

### Application Launcher

| Keybind | Description | 説明 |
|---------|-------------|------|
| `Super + Enter` | Open terminal (WezTerm) | ターミナルを開く |
| `Super + D` | Application launcher (Wofi) | アプリランチャー |
| `Super + Space` | Application launcher (Wofi) | アプリランチャー（代替） |
| `Super + I` | Open browser (Vivaldi) | ブラウザを開く |
| `Super + E` | Open file manager (Nautilus) | ファイルマネージャーを開く |
| `Super + Shift + E` | Open terminal file manager (yazi in WezTerm) | ターミナルのファイラーを開く (WezTerm の中の yazi) |
| `Super + L` | Lock screen (Hyprlock) | 画面をロック |
| `Super + M` | Logout menu (Wlogout) | ログアウトメニュー |

### Window Management

| Keybind | Description | 説明 |
|---------|-------------|------|
| `Alt + F4` | Close active window | アクティブウィンドウを閉じる |
| `Super + V` | Toggle floating mode | フローティングモード切り替え |
| `Super + P` | Toggle pseudo-tiling | 疑似タイリング切り替え |
| `Super + J` | Toggle split direction | 分割方向を切り替え |
| `Super + F` | Toggle fullscreen | フルスクリーン切り替え |

### Window Focus

| Keybind | Description | 説明 |
|---------|-------------|------|
| `Super + ←` | Focus left | 左のウィンドウにフォーカス |
| `Super + →` | Focus right | 右のウィンドウにフォーカス |
| `Super + ↑` | Focus up | 上のウィンドウにフォーカス |
| `Super + ↓` | Focus down | 下のウィンドウにフォーカス |
| `Alt + Tab` | Cycle windows in current workspace | 現在のワークスペース内でウィンドウ切り替え |
| `Alt + Shift + Tab` | Cycle windows in current workspace (reverse) | 現在のワークスペース内でウィンドウ切り替え（逆順） |

### Window Movement

| Keybind | Description | 説明 |
|---------|-------------|------|
| `Super + Shift + ←` | Move window left | ウィンドウを左に移動 |
| `Super + Shift + →` | Move window right | ウィンドウを右に移動 |
| `Super + Shift + ↑` | Move window up | ウィンドウを上に移動 |
| `Super + Shift + ↓` | Move window down | ウィンドウを下に移動 |
| `Super + 左ドラッグ` | Move window (mouse) | マウスでウィンドウを移動 |
| `Super + 右ドラッグ` | Resize window (mouse) | マウスでウィンドウをリサイズ |

### Monitor Navigation

ワークスペースの住所は、モニターが何枚でも通し番号で言います。モニターは役割を持ちます。作業台は ws1〜3 を、詰め所は ws4〜6 を、予備は ws7〜9 を受け持ちます。役割を決めるのは、つないでいるモニターの組ごとに保存したプロファイルの `role` です。保存の処理は、外部モニターの広い順に作業台と詰め所を振ります。ノート PC の内蔵画面は、外部モニターがあれば予備になり、無ければ作業台になります。保存していない組では、ノート PC は内蔵画面が作業台になり、ws1 から始まります。そのため、外部モニターを抜くと ws1〜3 は中のウィンドウごと内蔵画面へ戻ります。各モニターのバーにはそのモニターの番号が常に出ているので、別のモニターへウィンドウを送るときは、送り先のバーに見えている番号を `Super + Shift + 番号` で押します。割り当ては `.config/hypr/monitors.lua` にあり、プロファイルの保存先と `role` の直し方は [hyprland-config.md の「モニターのプロファイル」](./hyprland-config.md#モニターのプロファイル--monitor-profiles) にあります。

下の表は、番号ではなく向きで動かすキーです。向きはモニターの配置に従います。その向きにモニターが無ければ何も起きません。

| Keybind | Description | 説明 |
|---------|-------------|------|
| `Super + Ctrl + ←/→/↑/↓` | Focus the monitor in that direction | その向きのモニターにフォーカスを移す |
| `Super + Ctrl + Shift + ←/→/↑/↓` | Move the active window to the monitor in that direction | アクティブウィンドウをその向きのモニターへ送る |
| `Super + Alt + ←/→/↑/↓` | Move the current workspace to the monitor in that direction | 今のワークスペースをその向きのモニターへ移す |

モニターの並びは、次の 3 つのキーで扱います。利用者は `Super + Ctrl + M` で wdisplays を開いてモニターを動かし、`Super + Ctrl + Shift + M` でいまの組の並びをプロファイルに保存します。画面が映らなくなったときは、`Super + Ctrl + Alt + M` で全部の出力を有効に戻します。初めてつなぐ組は、1 回保存するまで自動配置になります。

| Keybind | Description | 説明 |
|---------|-------------|------|
| `Super + Ctrl + M` | Open wdisplays to move the live monitor layout | wdisplays を開き、いまのモニターの配置を動かす(ファイルは書かない) |
| `Super + Ctrl + Shift + M` | Save the current set's layout to the monitor profile | いまつないでいる組の並びをプロファイルに保存し、すぐに当て直す |
| `Super + Ctrl + Alt + M` | Rescue: close wdisplays, enable every output and re-apply the layout | 救出: wdisplays を閉じ、全部の出力を有効にして並びを当て直す(画面が映らないときに見えないまま押す) |

### Window Resize Mode

`Super + R` でリサイズモードに入ります。

| Keybind | Description | 説明 |
|---------|-------------|------|
| `←` | Resize left (-10px) | 左に縮小 |
| `→` | Resize right (+10px) | 右に拡大 |
| `↑` | Resize up (-10px) | 上に縮小 |
| `↓` | Resize down (+10px) | 下に拡大 |
| `Enter` / `Escape` | Exit resize mode | リサイズモード終了 |

### Workspace Navigation

| Keybind | Description | 説明 |
|---------|-------------|------|
| `Super + 1-9, 0` | Switch to workspace 1-10 (press the same number again to go back) | ワークスペース1-10に移動（同じ番号を再度押すと直前のワークスペースに戻る） |
| `Super + Shift + 1-9, 0` | Move window to workspace 1-10 | ウィンドウをワークスペース1-10に移動 |
| `Super + Tab` | Toggle previous workspace | 直前のワークスペースとトグル |
| `Super + Grave` (バッククォート) | Toggle the workspace overview (hyprtasking) on the monitor under the cursor | カーソルのあるモニターでワークスペースの俯瞰(hyprtasking)を開閉 |
| `Super + Shift + Grave` | Toggle the workspace overview on all monitors | 全部のモニターでワークスペースの俯瞰を開閉 |
| `Super + S` | Toggle special workspace | スクラッチパッドの表示/非表示 |
| `Super + Alt + S` | Move window to special workspace | ウィンドウをスクラッチパッドへ送る |
| `Super + O` | Toggle Obsidian drawer (special workspace) | Obsidian引き出しの表示/非表示 |
| `Super + A` | Toggle Claude Desktop drawer (special workspace) | Claude Desktop引き出しの表示/非表示 |
| `Super + Shift + O` | Send active window back to Obsidian drawer | アクティブウィンドウをObsidian引き出しへ送り返す |
| `Super + Shift + A` | Send active window back to Claude Desktop drawer | アクティブウィンドウをClaude Desktop引き出しへ送り返す |
| `Super + Y` | Bring: pick a window (wofi) and pull it into the current workspace | Bring: wofiでウィンドウを選び、現在のワークスペースへ引き込む |
| `Super + Shift + Y` | Go: pick a window (wofi) and jump to where it lives | Go: wofiでウィンドウを選び、そのウィンドウの場所へ飛ぶ |

### Touchpad Gestures

タッチパッドのある機械だけで働きます。3 本指は MacBook の割り当てに合わせています。

| Gesture | Description | 説明 |
|---------|-------------|------|
| 3 本指で左右にスワイプ | Switch workspaces on the monitor under the cursor | カーソルのあるモニターのワークスペースを切り替える |
| 3 本指で上にスワイプ | Open the workspace overview (hyprtasking): a strip of workspaces along the top edge | ワークスペースの俯瞰(hyprtasking)を開く。画面の上端にワークスペースの帯が出る |
| 3 本指で下にスワイプ | Close the workspace overview | ワークスペースの俯瞰を閉じる |
| 4 本指で上 / 下にスワイプ | Open / close the workspace overview on all monitors | 全部のモニターでワークスペースの俯瞰を開く / 閉じる |
| 2 本指でクリック / タップ | Right click | 右クリック |

### Screenshot

| Keybind | Description | 説明 |
|---------|-------------|------|
| `Print` | Screenshot (region to clipboard) | 選択領域をクリップボードにコピー |
| `Super + Shift + S` | Screenshot (region to file and clipboard) | 選択領域をファイルに保存し、クリップボードにも入れる |
| `Shift + Print` | Screenshot (region to file and clipboard) | 選択領域をファイルに保存し、クリップボードにも入れる |

### Media Controls

| Keybind | Description | 説明 |
|---------|-------------|------|
| `XF86AudioRaiseVolume` | Volume up (+5%, hold to repeat) | 音量アップ（長押しリピート対応） |
| `XF86AudioLowerVolume` | Volume down (-5%, hold to repeat) | 音量ダウン（長押しリピート対応） |
| `XF86AudioMute` | Toggle mute | ミュート切り替え |
| `XF86AudioPlay` | Play / pause (playerctl) | 再生 / 一時停止 |
| `XF86AudioNext` | Next track | 次のトラック |
| `XF86AudioPrev` | Previous track | 前のトラック |
| `XF86MonBrightnessUp` | Brightness up (+5%, hold to repeat) | 明るさアップ（長押しリピート対応） |
| `XF86MonBrightnessDown` | Brightness down (-5%, hold to repeat) | 明るさダウン（長押しリピート対応） |

### System Management

| Keybind | Description | 説明 |
|---------|-------------|------|
| `Super + Shift + P` | Package manager (paru) | パッケージマネージャーを開く |
| `Super + N` | Toggle notifications | 通知のトグル |
| `Super + Shift + N` | Clear notifications | 通知をクリア |
| `Super + Shift + V` | Clipboard history (cliphist) | クリップボード履歴から選んでコピー |

---

## 📝 Neovim

Neovimのキーバインドは量が多いため、別ドキュメントにまとめています。

👉 **[neovim-config.md](./neovim-config.md#%EF%B8%8F-keybindings)** - Neovim キーバインド・設定リファレンス

### Quick Reference

| Category | Key Examples | Description |
|----------|--------------|-------------|
| **Buffer** | `Ctrl+j/k` | バッファ切り替え |
| **Filer** | `,m` | ファイラーを開く |
| **Search** | `,g`, `,b`, `,w` | 全文検索、バッファ、grep |
| **LSP** | `gd`, `gr`, `gh` | 定義、参照、ホバー |
| **Copilot** | `<leader>c*` | CopilotChat機能 |
| **Comment** | `gc`, `gcc` | コメントトグル |
| **Surround** | `sa`, `sd`, `sr` | 囲み操作 |

---

## 🔧 Shell Aliases

この節は、`.config/fish/config.fish` で定義されているエイリアスを並べます。

### Editor

| Alias | Command | Description |
|-------|---------|-------------|
| `vim` | `nvim` | Neovimをvimコマンドで起動 |

### Modern CLI Replacements

モダンなCLIツールが自動的にエイリアスされます（インストールされている場合）。

| Alias | Replacement | Description |
|-------|-------------|-------------|
| `ls` | `eza --icons` | ファイル一覧（アイコン付き） |
| `cat` | `bat` | ファイル表示（シンタックスハイライト付き） |
| `ps` | `procs` | プロセス一覧（カラフル表示） |

### Utility Functions

| Command | Description |
|---------|-------------|
| `reload` | Fish shellをリロード |

---

## 🔗 Related Files

| File | Description |
|------|-------------|
| `.config/fish/functions/fish_user_key_bindings.fish` | Fish キーバインド定義 |
| `.config/fish/config.fish` | Fish 基本設定・エイリアス |
| `.tmux.conf` | Tmux 設定 |
| `.config/hypr/keybinds.lua` | Hyprland キーバインド定義 |
| `.config/hypr/hyprland.lua` | Hyprland メイン設定(エントリ。ほかのファイルを `require` で読む) |
| `.config/hypr/monitors.lua` | Hyprland モニターの配置 (プロファイルの適用と保存) と、ワークスペースの役割と、フタに合わせた内蔵画面の有効・無効 |
| `.config/hypr/monitor_profiles.lua` | モニターのプロファイルの純粋なロジック (組のキー、役割の自動割り当て、ファイルの読み書き) |
| `.config/hypr/plugins.lua` | Hyprland プラグイン(hyprtasking)の設定。俯瞰のジェスチャーもここ |
| `.config/hypr/machine.lua` | 機械ごとの機能表。動く壁紙などを機械ごとに有効にする([hyprland-config.md](./hyprland-config.md)) |

キーバインドを追加・変更したい場合は [customize-keybindings.md](../how-to/customize-keybindings.md) を参照してください。

---

## 🔗 Related Documentation

- [README.md](../../README.md) - プロジェクト概要
- [directory-structure.md](./directory-structure.md) - ディレクトリ構造
- [getting-started.md](../tutorials/getting-started.md) - Nix/Home Manager ガイド
