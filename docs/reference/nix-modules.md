# Nix Modules / Nixモジュール構成

> **Diátaxis:** 📖 Reference

このドキュメントでは、`nix/modules/` 配下のNixモジュール構成を説明します。なぜこのように分割されているかは [architecture.md](../explanation/architecture.md) を参照してください。

---

## 📂 Module Structure

### base.nix

`base.nix` は、最小構成の基本的なシステムパッケージを定義します。curl/wget/cmakeはdev-tools.nixへ、gitはgit.nixへ移動済みです。pkg-config は Nix では入れず、Arch の pkgconf を使います(#740)。
- gnutar, gzip
- protobuf
- mako, libnotify
- wl-clipboard, cliphist, hypridle
- tree, which, file

### rust-tools.nix

`rust-tools.nix` は、Rust開発ツールとCLIツールを定義します。 native crate のビルドに使う pkg-config と openssl は Nix では入れず、Arch の pkgconf と openssl に任せます。Nix の pkg-config は `/usr` を探索できないので、PATH で先に来ると AUR のビルドが Arch のライブラリを見つけられなくなるためです([#740](https://github.com/music-brain88/dotfiles/issues/740))。
- rustup, cargo
- fd, ripgrep, eza, bat
- gitui, tealdeer, hyperfine

### shell.nix

`shell.nix` は、Fish shellとStarshipを設定します。
- Fish shell with plugins (z, bass)
- Starship prompt configuration
- Shell aliases and functions

### git.nix

`git.nix` は、Git の次の項目を設定します。
- User information
- Aliases
- Delta (better diff viewer)
- GitHub CLI (gh)

### tmux.nix

`tmux.nix` は、Tmux の次の項目を設定します。
- Key bindings
- Status bar configuration
- Plugins (sensible, yank, resurrect, etc.)

### herdr.nix

`herdr.nix` は、herdr (agent multiplexer、tmuxの後継) に関する次の 6 つを管理します。
- herdr パッケージ (flake.nix の overlay 経由で新しい nixpkgs から供給)
- `.config/herdr/config.toml` のシンボリックリンク (keybindは旧tmux設定互換)
- device-auth の承認 URL を、herdr の中では terminal-browser の pane に開く `$BROWSER` ラッパー (Issue #523, #701)。terminal-browser 本体は `terminal-browser.nix` が native 機だけに入れる。
- herdr 公式の Claude Code 用フックを、`~/.claude/hooks/herdr-agent-state.sh` に置きます (Issue #755)。仕組みと制約は、次の「Claude Code の pane の復元」に書きます。
- herdr-ctx パッケージ。司令塔と決定者が見る盤面の値を集める自作の CLI です。各 agent の context 使用率を pane の幅に依存せず読み (Issue #784)、決定者に割り当てられた open のレビュー依頼を集めます (Issue #805)。詳細は [tools/herdr-ctx/README.md](../../tools/herdr-ctx/README.md) に書きます。
- systemd の user service `herdr-ctx-watch`。`herdr-ctx watch` を常駐させます。`systemd.user.startServices` の既定値が `true` なので、`mise run nix:switch` のときに起動します。unit の `PATH` には `herdr` と `gh` と `systemd` を入れます。`gh` はレビュー依頼の取得に使います。`systemd` の `busctl` は、ログイン鍵束がロックされているかを読むのに使います。ロックされている間は `gh` を呼びません (Issue #823)。

#### Claude Code の pane の復元

herdr は、server を止めて起動し直したときに、Claude Code の pane を `claude --resume <id>` で会話ごと再開します。再開に使う session ID は、herdr 公式の Claude Code 用フックが Claude Code の `SessionStart` のたびに herdr へ報告します。フックが入っていないか、フックを呼ぶエントリが `settings.json` に無いと、herdr は session ID を受け取れません。その場合、pane は保存されたディレクトリの普通のシェルとして戻ります。herdr の sidebar と `herdr agent list` は画面の検出で agent を見分けて再開しない pane も `claude` と表示するので、見た目では配線の欠けに気づけません。

公式インストーラ `herdr integration install claude` は `~/.claude/settings.json` に書き込もうとしますが、このリポジトリではこのファイルが home-manager の読み取り専用の symlink なので失敗します。そこでこのリポジトリは、インストーラを Nix のビルドの中で生成器として実行し、生成されたスクリプトを home-manager で配ります。本物の `~/.claude` に対してインストーラを実行しないでください。

次の表は、復元を支える部品と置き場所を並べたものです。

| 部品 | 置き場所 | 役割 |
|---|---|---|
| フックのスクリプトの生成 | `flake.nix` の overlay (`pkgs.herdr-claude-hook`) | ビルド時に `CLAUDE_CONFIG_DIR=$out herdr integration install claude` を実行し、flake で固定した herdr と同じ版のスクリプトを作る。スクリプトの中の `python3` は Nix の python3 の絶対パスに置き換える。単体のビルドは `nix build .#herdr-claude-hook` |
| フックのスクリプトの配置 | `nix/modules/herdr.nix` | 生成したスクリプトを `~/.claude/hooks/herdr-agent-state.sh` に置く。`home.nix` の `".claude"` の recursive マウントの下に、`statusline-command.sh` と同じ形の個別エントリで足す。`.config/claude/` には `hooks/` が無いので、recursive マウントとは衝突しない |
| フックを呼ぶエントリ | `.config/claude/settings.json` の `hooks.SessionStart` | matcher `^(startup\|resume\|clear\|compact\|fork)$` で `bash $HOME/.claude/hooks/herdr-agent-state.sh session` を呼ぶ。手書きで、既存の `inject_core_memory.sh` のエントリとは別のエントリにしてある |
| エントリの検査 | `flake.nix` の `checks.herdr-claude-hook-entries` と `nix/checks/herdr_claude_hook_entries.sh` | インストーラが生成した `settings.json` のエントリと、手書きのエントリを比べる。比べるのは、イベント名・matcher・スクリプトの後ろの引数・timeout の 4 つ。手書きの `SessionStart` に herdr のエントリが無いときも落ちる |

この配線には、次の制約があります。

- **起動フラグは復元されません。** herdr が組み立てる再開コマンドは `claude --resume <id>` だけです。`/wt` の作業者のように `--permission-mode` などのフラグを付けて起動した pane は、再開した後にそのフラグを失います。herdr 0.9.5 の状態ファイル(`~/.config/herdr/session.json`)は、pane ごとに session ID を持ちますが、起動の引数を持ちません。`herdr agent start` で起動した pane も同じです。
- **復元した worker の自動の要約の窓は、400k から 1M に変わります。** `/wt` の worker は `--autocompact 400k` で窓を 400k にしていますが、復元でこのフラグを失うと、窓はユーザー設定の最上位の `autoCompactWindow`(1M)になります。再開したセッションは、元のセッションの窓を引き継ぎません。2026-12-03 に Claude Code 2.1.335 で、`claude -p --autocompact 400k --debug-file <A>` で作ったセッションを、フラグなしの `claude -p --resume <id> --debug-file <B>` で再開し、debug ログの `effectiveWindow` が 380000 から 980000 に変わることを確かめました(Issue #868)。この実測は `-p` のセッションで行いました。対話のセッションで同じ結果になるかと、herdr が実際に復元した pane の起動の引数は、確かめていません。司令塔の窓は設定の既定で 1M なので、復元しても変わりません。
- **窓が変わった worker には、`herdr-ctx` が気づきます。** worker の context が 400k トークンを超えると(sidecar のトークン数と直接比べます)、`herdr-ctx self` の助言と `herdr-ctx watch` の通知が、窓が 400k でないことを 1 行で知らせます(`tools/herdr-ctx/README.md` の「### self」)。ずれてから context が 400k を超えるまでは気づけません。
- **`herdr integration status` は、フックを呼ぶエントリを見ません。** status はスクリプトの存在と版だけを見て `claude: current (vN)` と表示するので、エントリが無くても正常に見えます。エントリの有無は、上の検査で確かめます。

再開のコマンドにフラグを足して、ずれ自体を防ぐ案(Issue #868 の案 C)は、Issue #868 の PR では採りませんでした。herdr 0.9.5 には、pane の再開のコマンドを報告する口(`herdr pane report-agent-session <pane> --source <ID> --agent <LABEL> ... -- <RESUME_ARG>...`)があります。この口を使うには、worker の pane だけに `--autocompact 400k` 付きの再開のコマンドを報告する自前のフックが要ります。herdr が配る `herdr-agent-state.sh` は、herdr の版が上がるたびに作り直されるので、手を入れられません。また、この口の効き方は確かめられていません。司令塔が後続の Issue で、隔離した herdr の server で確かめてから判断します。herdr が起動の引数を復元するようになったとき、または上の口の効き方を確かめられたときに、案 C を見直します。

herdr の版が上がったときのずれは、`checks.herdr-claude-hook-entries` が見つけます。スクリプトは flake の更新で自動的に新しい版になりますが、エントリは手書きなので、herdr が matcher などを変えるとずれます。ずれていれば `checks.herdr-claude-hook-entries` が生成物と手書きの差分を表示して落ちるので、表示に合わせて `.config/claude/settings.json` を直します。CI の `check` ジョブは `nix flake check --no-build` なのでこの検査を実行しませんが、`verify-docker` ジョブがコンテナの中でこの検査をビルドして実行します。そのため、週次の `flake.lock` の自動更新 PR で herdr の版が上がったときも、ずれていれば CI が落ちます。手元で `mise run nix:check` を実行すると、PR を出す前に同じ検査を走らせられます。herdr がスクリプトの形を変えて `python3` の置き換えが当たらなくなったときは、`substituteInPlace --replace-fail` が `pkgs.herdr-claude-hook` のビルドを落とします。このビルドの失敗は、CI の `verify-docker` ジョブでも起きます。

### yazi.nix

`yazi.nix` は、画像のプレビューが付くターミナルのファイラー yazi を入れ、`.config/yazi/` の `yazi.toml` と `keymap.toml` を `~/.config/yazi/` に symlink します (`xdg.configFile`、Issue #995)。nixpkgs の `yazi` はラッパーで、プレビューに使う道具 (ffmpeg・poppler・imagemagick・fd・ripgrep・fzf・zoxide など) を PATH に足した状態で起動します。

`keymap.toml` は、次の 4 つのキーを足します。yazi の既定のコピーのキー (`c c` など) は変えません。

| キー | 動作 |
|------|------|
| `c s` | 選択中のファイルのパスを、fish に貼る形 (fish の `string escape` でエスケープ済みで、空白区切りの 1 行) でクリップボードに入れる |
| `c a` | 選択中のファイルのパスを、エージェントに貼る形 (1 行に 1 つ、頭に `@` を付ける) でクリップボードに入れる。空白を含むパスには `@` を付けず、パスだけを 1 行に書く |
| `c i` | カーソルの下の画像そのものを、PNG としてクリップボードに入れる。PNG でない画像は `magick` で変換し、変換に成功したときだけクリップボードに入れる。失敗したときは通知を出す |
| `B` | 選択中の画像を左から横に並べた 1 枚を一時ファイルに作り、swayimg で開く |

このモジュールは、画像のビューア swayimg も入れます。`yazi.toml` の `[opener]` が、画像を開く先を swayimg に固定します。1 枚を開いたとき、swayimg は同じディレクトリの画像も読み込み、開いた画像から始めます。複数を選んで開いたとき、swayimg は選んだ画像だけを読み込むので、利用者は矢印キーで切り替えて同じ位置で見比べられます。開く先を `xdg-open` の関連付けに任せないのは、関連付けが機械ごとに変わるからです。swayimg は描画に OpenGL を使わないので、Nix のパッケージのまま NixOS でない機械でも動きます。imv の Nix のパッケージは、EGL のコンテキストを作れずに落ちるので採りませんでした。

`home.nix` は、このモジュールを native と WSL の両方の profile で読み込みます。yazi は、画像の描き方を端末に合わせて選びます (WezTerm では Inline images protocol、herdr の pane では kitty graphics protocol)。画像が表示されるかどうかは、端末とマルチプレクサとその版で決まります。native 機では、WezTerm の窓と herdr の pane の両方で表示を確かめました。WSL 機での表示は確かめていません。

### neovim.nix

`neovim.nix` は、Neovim の次の要素を設定します。
- Language servers (LSP)
- Formatters and linters
- Tree-sitter
- Python environment for Neovim

### dev-tools.nix

`dev-tools.nix` は、次の開発ツールを定義します。
- Container tools (Docker, lazydocker)
- Cloud tools (AWS CLI, Google Cloud SDK, OpenTofu, Ansible) — kubectl/k9s/helmはk8s-tools.nixに集約(「k8s-tools.nix」節参照)
- Database clients
- Language runtimes
- System monitoring tools

### k8s-tools.nix

`k8s-tools.nix` は、Kubernetes / hexhive クラスタの運用ツールを定義します。k8s関連ツールは dev-tools.nix から分離し、このモジュールに集約しています。
- talosctl (Talos Linux CLI、hexhive ノード管理)
- kubectl, k9s (Kubernetes CLI/TUI)
- helm (Kubernetesパッケージ管理)
- fluxcd (Flux の CLI。GitOps の導入と操作)
- sops, age (Secrets暗号化)
- Pulumi (クラスタの外側にある SaaS のエッジ層の IaC。TypeScript 用の Node.js の言語ホストを同梱。`mise.toml` で Pulumi の版を決めているリポジトリでは、そちらが優先される)

### fonts.nix

`fonts.nix` は、次のフォントパッケージを定義します。
- hackgen-nf-font (等幅、ターミナル・エディタ用)
- source-han-sans, source-han-serif (システムUI用)
- noto-fonts-color-emoji (絵文字フォールバック用)

native profile では、デスクトップの設定が名前で指名する次のフォントも入れます (WSL profile では入れません)。
- noto-fonts (fontconfig の sans-serif・serif の標準)
- noto-fonts-cjk-sans, noto-fonts-cjk-serif (Waybar・Wofi・hyprlock・fontconfig の日本語)
- nerd-fonts.jetbrains-mono (Waybar・Wofi・Mako の文字とアイコン)

### desktop.nix

`desktop.nix` は、ネイティブArch (Hyprland) 専用のGUI設定群を定義します (WSL profileではimportされません)。
- Hyprland, systemd user units (Hyprlandセッションターゲット)
- Waybar, Wofi, Mako
- WezTerm (メインターミナル), Alacritty (併存期間中のフォールバック)
- MPD, ncmpcpp, fontconfig
- 壁紙 `~/.local/share/wallpapers/mocha_arch.png` (Issue #840)
- 配備の後の Hyprland の設定の読み直し (Issue #995)

#### 配備の後の読み直し

`desktop.nix` は、配備 (activation) の最後に `hyprctl reload` を実行します (`home.activation.reloadHyprland`)。`~/.config/hypr/` の中身は Nix ストアへの symlink で、配備はその向き先を差し替えます。Hyprland はこの差し替えを設定の変更として拾わないので、読み直さないとキーバインドや窓のルールが古いまま残ります。

Hyprland が動いていないとき (`HYPRLAND_INSTANCE_SIGNATURE` が空のとき。TTY や CI) は、何もしません。読み直しに失敗したときは、警告を出して配備を続けます。

#### 壁紙の生成と置き場

`desktop.nix` は、`tools/wallpaper/` の SVG から Nix が描いた PNG を `~/.local/share/wallpapers/mocha_arch.png` に置きます (`home.file`)。描くのは `tools/wallpaper/package.nix` で、resvg が `mocha_arch.svg` を 3840x2400 の PNG にします。Nix のサンドボックスには fontconfig の設定が無いので、`package.nix` はフォントを名前で探させず、`nerd-fonts.jetbrains-mono` のパッケージの中の ttf を `--use-font-file` で直接渡します。生成した画像は Nix ストアにだけあり、git には入れません。

`.config/hypr/hyprpaper.conf` は、Nix ストアのパスではなくこの固定パスを `~/.local/share/wallpapers/mocha_arch.png` と書いて指します。hyprpaper 0.8 系は `path` の先頭の `~` を `$HOME` に展開します。`monitor` を空にした `wallpaper` ブロックは、個別の指定が無いすべてのモニターに貼るフォールバックになり、`fit_mode = cover` は縦横比を保ったまま画面を覆ってはみ出た部分を切り取ります。そのため元絵は、グリフと文字を中央の約 1000x740 の範囲に収め、2.4:1 から 4:3 までのどの比率で切り取られても欠けないようにしています。

配色やフォントを変えたときは、`mocha_arch.svg` の色と `package.nix` のフォントのファイルを直し、`mise run nix:switch` で作り直します。画像だけを確かめるときは `nix build .#mocha-arch-wallpaper` で単体ビルドします。

デスクトップ機 (`hexagon`) では、この静止画の上に、kitty の panel で端末を貼った動く壁紙が重なります。動く壁紙を止めると、この静止画が見えます。動く壁紙の起動のしかたと切り替え方は [hyprland-config.md](./hyprland-config.md#動く壁紙--animated-wallpaper) にあります (Issue #843)。

### terminal-browser.nix

`terminal-browser.nix` は、device-auth の承認ページを herdr の pane で開くブラウザ terminal-browser に関する次の 4 つを管理します (Issue #701)。`home.nix` は native profile のときだけこのモジュールを読み込みます。WSL 機では ConPTY が kitty graphics を通さないので、terminal-browser は描画できないからです。
- terminal-browser パッケージ (flake.nix の overlay が release の tarball を版と hash で固定して包む)
- スキルの自動リンクを止める `~/.local/state/terminal-browser/skills-choice` (`xdg.stateFile`)
- テレメトリを止める環境変数 `TERMINAL_BROWSER_NO_TELEMETRY` (`home.sessionVariables`)
- 版を上げた後に残る古いプロファイルを消す activation (`cleanTerminalBrowserProfiles`)

設定ごとの理由は [terminal-browser.md](./terminal-browser.md) を参照してください。

### paru.nix

`paru.nix` は、AUR ヘルパー paru のユーザー設定 `.config/paru/paru.conf` を `~/.config/paru/paru.conf` に symlink します (`xdg.configFile`、Issue #743)。この設定は `Include = /etc/paru.conf` で system 側の設定を取り込み、`LocalRepo`・`Chroot`・`SudoLoop` を有効にして、AUR のビルドを devtools の chroot に移します。paru と devtools は OS 層 (pacman) が入れるので、このモジュールはパッケージを入れません。`home.nix` は native profile のときだけこのモジュールを読み込みます。chroot が使う systemd-nspawn が WSL 機で動く保証は無いからです。

symlink を当てる前に system 側で `/etc/pacman.conf` の `[aur]` と devtools を準備する必要があります。手順と順序の理由は [build-aur-packages-in-chroot.md](../how-to/build-aur-packages-in-chroot.md) を参照してください。

### wsl.nix

`wsl.nix` は、WSL固有の設定を定義します (wsl profileでのみ使います)。
- Obsidian vault symlink (実体はWindows側、Cowork/Obsidian Syncの都合)
- WezTerm/Alacritty設定のWindows側への配布 (drift防止、activation時にコピー)

---

## 📝 Notes

### Username Configuration

現在、`home.nix` ではハードコードされたユーザー名 `archie` を使用しています。
利用者は、環境に応じて次の 2 行を変更してください（手順は [customize-your-fork.md](../how-to/customize-your-fork.md) を参照）。

```nix
home.username = "your-username";  # Change this
home.homeDirectory = "/home/your-username";  # And this
```

### Platform Support

現在の設定は `x86_64-linux` をターゲットにしています。
他のプラットフォーム (macOS, ARM) のサポートも可能ですが、追加の設定が必要です。

---

## 🔗 Related Documentation

- [architecture.md](../explanation/architecture.md) - モジュール分割の設計思想
- [customize-your-fork.md](../how-to/customize-your-fork.md) - 新しいモジュールの作成方法
- [directory-structure.md](./directory-structure.md) - ディレクトリ構造
