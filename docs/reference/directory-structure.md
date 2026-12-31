# Directory Structure / ディレクトリ構造

> **Diátaxis:** 📖 Reference

このドキュメントでは dotfilesリポジトリのディレクトリ構造と各コンポーネントの役割を説明する。

---

## Overview

```
dotfiles/
├── .config/                 # アプリケーション設定ファイル
├── .github/                 # GitHub Actions ワークフロー
├── docs/                    # ドキュメント (Diátaxis構成)
│   ├── adr/                 # 設計判断の記録 (象限の外)
│   ├── tutorials/           # 学習向け
│   ├── how-to/              # 作業向け
│   ├── reference/           # 逆引き向け
│   └── explanation/         # 理解向け
├── llm/                     # LLM コンテキストファイル
├── nix/                     # Nix モジュールと flake の検査
├── tools/                   # 自作ツールと壁紙のソース (flake の overlay でパッケージ化)
├── .mise.toml               # タスクランナー設定
├── flake.nix                # Nix Flake エントリーポイント
├── home.nix                 # Home Manager メイン設定
├── Dockerfile               # Docker 環境構築用
├── AGENTS.md                # コーディングエージェント向けコンテキスト
└── README.md                # プロジェクト概要
```

---

## Root Files / ルートファイル

### Nix Configuration

| File | Description |
|------|-------------|
| `flake.nix` | Nix Flake のエントリーポイント。依存関係と出力を定義 |
| `flake.lock` | 依存関係のバージョンをロック |
| `home.nix` | Home Manager のメイン設定ファイル |

### In-repo Tools / 自作ツール

| ディレクトリ | 説明 |
|---|---|
| `tools/standalone-check/` | 配布文書の自立可読性チェッカー(Rust)。`standalone-report-writing` skill の点検手順から呼ぶ。`flake.nix` の overlay で `pkgs.standalone-check` として定義し、`nix/modules/dev-tools.nix` の `home.packages` で配る。単体ビルドは `nix build .#standalone-check`、開発は `cargo test`(Issue #639) |
| `tools/herdr-ctx/` | 司令塔と決定者が見る盤面の値を集める CLI(Rust)。herdr の各 agent の context 使用率を pane の幅に依存せず読むために、Claude Code の statusline が書く sidecar を `herdr agent list` と結合する。決定者に割り当てられた open のレビュー依頼も `gh api` で集める(Issue #805)。`flake.nix` の overlay で `pkgs.herdr-ctx` として定義し、`nix/modules/herdr.nix` の `home.packages` で配る。`watch` は同じモジュールの systemd の user service で常駐する。単体ビルドは `nix build .#herdr-ctx`、開発は `cargo test`(Issue #784)。`flake.nix` の `checks.herdr-ctx` が、`mise run nix:check` でこの道具のテストを Nix のサンドボックスの中で走らせる(Issue #807) |
| `tools/claudia-memory/` | AgentMemory(vault の中のエージェントの記憶)を読み書きさせる MCP サーバー(Rust)。口は、標準入出力と、`127.0.0.1` だけで待つ HTTP(`claudia-memory serve`、Issue #911)の 2 つである。Claude デスクトップ版のように、Claude Code の記憶の配線を持たないクライアントが、同じ記憶を読み、同じ規則で書くために起動する。ツールは、読み出しの `claudia_memory_recall` と、書き込みの `claudia_memory_remember`・`claudia_memory_revise`・`claudia_memory_propose_core_change` と、下書きを置く `claudia_memory_draft` の 5 つである。記憶として読み書きするのは、AgentMemory のルートの下の Markdown だけである。書き込みは、層のゲート・スキーマの検査・版の一致・索引の整合の 4 つの規則を通ったものだけを行う(Issue #910)。起動の引数でノートの置き場を渡すと、`claudia_memory_recall` は許可したフォルダの直下のノートを `[[ノート名]]` の形で読む。frontmatter の `remote_read` の値が `true` でないノートは読ませない。ノートは直せない。起動の引数で下書きの置き場を渡すと、`claudia_memory_draft` がそこに新しいファイルを 1 つ作る。既に在るファイルは変えない。HTTP の口で使えるのは、読み出しと、明示して有効にした `claudia_memory_remember`(`home/` だけ)と `claudia_memory_draft` に限る。native の構成では、`nix/modules/claudia-memory.nix` が HTTP の口を常駐させる。`flake.nix` の overlay で `pkgs.claudia-memory` として定義し、`nix/modules/dev-tools.nix` の `home.packages` で配る。単体ビルドは `nix build .#claudia-memory`、開発は `cargo test`。`flake.nix` の `checks.claudia-memory` がテストを Nix のサンドボックスの中で走らせる |
| `tools/keyring-unlock/` | gnome-keyring の `login` の鍵束を、画面の入力の窓を使わずに端末から解除する本体 `keyring-unlock-dbus`(Rust、Issue #966)。fish の関数 `keyring-unlock` から呼ぶ。D-Bus の内部の口 `UnlockWithMasterPassword` を、1 本の接続の上で、時間切れを付けずに呼ぶ。`flake.nix` の overlay で `pkgs.keyring-unlock` として定義し、`nix/modules/shell.nix` の `home.packages` で配る。単体ビルドは `nix build .#keyring-unlock`、開発は `cargo test`(テストは自分だけの `dbus-daemon` に偽の Secret Service を立てる)。`flake.nix` の `checks.keyring-unlock` が、`mise run nix:check` でこのテストを Nix のサンドボックスの中で走らせる |
| `tools/resource_recorder/` | RAM・GPU のメモリ (VRAM)・cgroup・プロセスの使用量を、一定の間隔で 1 行の JSON にして標準出力へ書くスクリプト `resource_recorder.py`(Python の標準ライブラリだけ、Issue #985)。`nix/modules/resource-recorder.nix` の user service が動かし、出力は journal に入る。ふだんは 60 秒ごと、閾値を超えている間は 5 秒ごとに記録する。テストは `tests/` にあり、`flake.nix` の `checks.resource-recorder` が流す。記録の読み方は [investigate-resource-exhaustion.md](../how-to/investigate-resource-exhaustion.md) |
| `tools/wallpaper/` | Hyprland の壁紙の元絵 `mocha_arch.svg` と、それを PNG にする `package.nix`。元絵は Catppuccin Mocha の地に、Nerd Font の Arch グリフ (U+F303) と `I use Arch btw` を中央に置く。`package.nix` は resvg で SVG を 3840x2400 の PNG にし、フォントは名前ではなく `nerd-fonts.jetbrains-mono` のパッケージの中の ttf を直接渡す。`flake.nix` の overlay で `pkgs.mocha-arch-wallpaper` として定義し、`nix/modules/desktop.nix` が `~/.local/share/wallpapers/mocha_arch.png` に置く (native profile のみ)。生成した画像は git に入れない。単体ビルドは `nix build .#mocha-arch-wallpaper` で、`checks.mocha-arch-wallpaper` が `mise run nix:check` でも描けることを確かめる (Issue #840) |

`tools/` の下に道具を足すときは、`packages` と overlay に加えて、`flake.nix` の `checks.${system}` にも同じ形で足す。`packages` だけでは `nix flake check` が評価しかしないので、`package.nix` の `doCheck` のテストが手元の `mise run nix:check` で走らないからである。`tools/standalone-check/` は、まだ `checks` に入っていない。

### Task Runner

| File | Description |
|------|-------------|
| `.mise.toml` | mise タスク定義とツールバージョン管理 |

### Docker

| File | Description |
|------|-------------|
| `Dockerfile` | CI/CD および開発用 Docker イメージ |
| `.dockerignore` | Docker イメージのビルドコンテキストから除くファイルの一覧 |

---

## .config/ - Application Configurations

`.config/` には各アプリケーションの設定ファイルを格納している。

### Terminal & Shell

| Directory | Description |
|-----------|-------------|
| `bash/` | Bash 設定 (bashrc, bash_profile) - Fish へのブートストラップ用 |
| `fish/` | Fish shell 設定 (config.fish, functions/, conf.d/) |
| `tmux/` | Tmux 設定 (tmux.conf) |
| `wezterm/` | WezTerm ターミナル設定 (`wezterm.lua`、native Arch と Windows で共通)。native Arch のメインターミナル(Phase 3, #393) |
| `alacritty/` | Alacritty ターミナル設定 (併存期間中のフォールバック) |
| `starship/` | Starship プロンプト設定 |
| `herdr/` | herdr (agent multiplexer、tmux の後継) 設定 (`config.toml`) |
| `herdr-app/` | herdr-app (GUI の Herdr アプリ) の設定。キーの割り当て (`keys.json`) と、自作の mod の `mods/prefix/` (prefix キーの後の 1 キーでコマンドを流す popup)・`mods/navigator/` (space・tab・pane のツリー)。Nix は配らない。配るタスクは Issue #1014 が作る |

### Editor

| Directory | Description |
|-----------|-------------|
| `nvim/` | Neovim 設定 (TOML ベースのプラグイン管理) |

### Window Managers

| Directory | Description |
|-----------|-------------|
| `hypr/` | Hyprland 設定 (Wayland)。`hyprpaper.conf` は、Nix が置いた `~/.local/share/wallpapers/mocha_arch.png` を全モニターに `cover` で貼る (Issue #840)。`machine.lua` は、ホスト名で機械を見分ける機能表で、表に無い機械ではすべての機能が無効になる。`scripts/animated_wallpaper.sh` は、kitty の panel で背景の層に端末を貼る動く壁紙を起動・停止し、絵柄 (`cava` / `cmatrix`) を切り替える。`animated_wallpaper/` には、その kitty の設定 `kitty.conf` と cava の設定 `cava.conf` を置く。動く壁紙は、機能表で有効な `hexagon` でだけ起動時に動く (Issue #843)。各ファイルの役割と使い方は [hyprland-config.md](./hyprland-config.md) |

### Notifications & Session

| Directory | Description |
|-----------|-------------|
| `gtk-3.0/` | GTK3 のスタイルの上書き (`gtk.css` のみ。CSD の影の余白を消す) |
| `mako/` | Mako 通知デーモン設定 (Wayland) |
| `systemd/` | systemd user units (`user/hyprland-session.target`) |

### Status Bars

| Directory | Description |
|-----------|-------------|
| `waybar/` | Waybar 設定 (Wayland) |

### Launchers

| Directory | Description |
|-----------|-------------|
| `wofi/` | Wofi ランチャー設定 (Wayland) |

### Version Control

| Directory | Description |
|-----------|-------------|
| `git/` | Git 設定 (config, ignore, config.local.sample) |

### AI Assistant Skills

スキルは配線経路によって次の 2 層に分かれる。

- **tool-neutral 層**(`skills/`): エージェント横断の共有 SOP と、Claude 以外のエージェントも使う道具の操作手順を置く(例: `learn`、`session-log`、`distill`、`herdr`)。`home.nix` は `.config/skills/` 直下のディレクトリを `builtins.readDir` で拾い、`.claude/skills/<name>` と `.copilot/skills/<name>` の両方へのマウントを生成する。そのため、スキルを足すときも消すときも `home.nix` を直す必要はなく、単一ソースからドリフトしない(Issue #404、#914)。
- **Claude 専用層**(`claude/skills/`): harness 固有の運用スキルを置く(例: `wt`、`wtclean`、`wtclose`、`wtload`、`browser-acceptance`)。これらは `.claude` 全体の recursive マウント(`home.nix` の `".claude"` エントリ)でそのまま配布され、tool-neutral 層のような個別スキル単位の上書きマウントは持たない(`home.nix` が `.claude/skills/<name>` の項目を持つのは、あくまで tool-neutral 層の共有スキル(`.config/skills/` から生成する項目)と yomiyasu を上書きで張るためである)。

新しいスキルを追加する際は、「特定 harness(Claude Code)の機能に依存するか」で配置を判断する。依存しなければ tool-neutral 層に置き、依存すれば Claude 専用層に置く。

次の表はスキルとエージェント設定に関わるディレクトリを並べたものである。

| Directory | Description |
|-----------|-------------|
| `skills/` | ツール中立な共有スキル層。各サブディレクトリに `SKILL.md`(frontmatter は `name`/`description` を基本とし、`~/.claude/scripts/` のスクリプトを確認なしで呼ぶ `session-log` は `allowed-tools` も持つ)。`home.nix` で `.claude/skills/<name>` と `.copilot/skills/<name>` の両方にマウントし、単一ソースからのドリフトを構造的に防ぐ(Issue #404)。スキルの一覧は `.config/skills/` 配下が正(列挙は追加のたびに腐るためここには書かない)。例外は yomiyasu で、`.config/skills/` に置かず、`flake.nix` の flake input でタグを固定した上流を同じ 2 か所にマウントする([how-to/update-yomiyasu.md](../how-to/update-yomiyasu.md)) |
| `claude/skills/` | Claude Code 専用スキル。`wt`/`wtclean`/`wtclose`/`wtload`(Claude の人格・herdr 前提。`wt` は司令塔の名前の付け直しの共通スクリプト `commander_rename.sh` と worker の手紙の待ち受け `worker_wait.sh` と終わった担当を移す `worker_shelve.sh` と合議の審査 `quorum_review.sh` と合議の不成立に決定者の答えを足す `quorum_answer.sh` を、`wtclose` は Stop hook が呼ぶ検問スクリプト `close_gate.sh` を、`wtload` は再開の突き合わせのスクリプト `wtload.py` を、それぞれのテストとともに同梱する)、`browser-acceptance`(Chrome の代行で dev の画面を検収するときの道具のクセと回避・設定を直した後の検収の順・fetch の包みの決まり。スクリプトは同梱しない)。旧 `claude/commands/` はスキル形式に統合済み(Claude Code はスキルをスラッシュコマンドとしても呼べる) |
| `claude/agents/` | Claude Code のユーザー階層のサブエージェント。`.claude` 全体の recursive マウントで `~/.claude/agents/` に配布される。`secretary.md` は /wt の司令塔の手足の仕事を引き受ける秘書エージェントで、司令塔が `subagent_type: secretary` で呼ぶ(Issue #784) |
| `claude/` | Claude Code のユーザー階層の設定のうち、上の `claude/skills/` と `claude/agents/` を除く分。`home.nix` の `".claude"` エントリが、ディレクトリ全体を recursive マウントで `~/.claude/` に配布する。グローバルの指示 `CLAUDE.md`、hooks と statusline を定義する `settings.json`、`keybindings.json`、statusline のスクリプト `statusline-command.sh`(`home.nix` が実行権つきで個別に張る)、hooks が呼ぶスクリプトの `scripts/`(テストは `scripts/tests/`)、`wt` が worktree に写す `settings.local.json` の雛形を持つ `templates/` を置く |
| `copilot/` | GitHub Copilot CLI 設定。実体は `~/.copilot/`(`~/.config/copilot` ではない)。スキルは `skills/` からマウントされる共有分のみで、Copilot 固有のスキルディレクトリは持たない |

各スキルのディレクトリには本体の `SKILL.md` のほかに、必要な場面でだけ開くファイルの置き場を 2 つ置ける。本体には毎回たどる判断の分岐だけを書き、根拠や異常の対処や雛形はこの 2 つの置き場に分ける。次の表は 2 つの置き場の役割と実例を示す。

| Directory | Role | Example |
|-----------|------|---------|
| `<skill>/references/` | 本体から指す参照資料を置く。エージェントは、本体が指す場面でだけ開いて読む | `claude/skills/wt/references/` は、決まりの全文(`constraints.md`)と根拠と採らなかった案(`rationale.md`)と異常の対処(`troubleshooting.md`)と引き継ぎの手順(`handoff.md`)を持つ。`wt` の本体の決まりの末尾にある `[W-nnn]` は、`constraints.md` の同じ番号の全文を指す。`wtload`・`wtclose`・`wtclean`・`formal` も `references/` を持つ |
| `<skill>/templates/` | スキルの手順の中で書く文書の雛形を置く | `claude/skills/wt/templates/worker-brief.md` は、司令塔が作業者に渡す作業指示書の雛形である |

`skills/` と `claude/skills/` の下の全 `SKILL.md` には、同じ容量の上限が掛かる。上限は 25,000 バイト以下かつ 300 行以下で、目標は 15,000 バイト以下である。どのスキルにも特例は設けず、検問は特例の一覧も除外の引数も持たない。`references/` と `templates/` の下のファイルには上限を掛けない。flake input から張る yomiyasu は `.config/skills/` に無いので、検問の対象に入らない。バイト数は `wc -c` と同じ UTF-8 のバイト数で数え、行数は `wc -l` と同じ改行の数で数える。次の表は `SKILL.md` の大きさに応じて検問がどう振る舞うかを示す。

| `SKILL.md` の大きさ | 検問の振る舞い |
|---------------------|----------------|
| 15,000 バイト以下に収まる | 何も出さずに通す |
| 15,000 バイトを超えるが、上限の内側に収まる | 標準エラーに警告を出し、終了コード 0 で通す |
| 25,000 バイトか 300 行のどちらかを超える | パスと行数とバイト数に加えて、バイト数の大きい節(`##` か `###` の単位)の上位 3 件を標準エラーに並べ、終了コード 1 で止める |

検問のスクリプトは `nix/checks/skill_size_check.py` である。手元では `mise run lint:skills` が検問と単体テストを流し、`mise run nix:check` も flake の `checks.skill-size` として同じ検問を流す。CI では `nix.yml` の `Skill Size Check` ジョブが PR ごとに検問と単体テストを流す。上限の値を決めた理由と採らなかった案は、[explanation/architecture.md の「AI Skills and Agent Layers」](../explanation/architecture.md#-ai-skills-and-agent-layers) に書いてある。

### Security

| Directory | Description |
|-----------|-------------|
| `gnupg/` | GPG agent 設定 (`gpg-agent.conf`、パスフレーズキャッシュTTL、pinentry-programの明示) |
| `pinentry/` | pinentry を curses/tty へ強制するフック (`preexec`、SSHセッションでのgnome3誤選択対策) |

### Media & Misc

| Directory | Description |
|-----------|-------------|
| `mpd/` | Music Player Daemon 設定 |
| `ncmpcpp/` | ncmpcpp (MPD クライアント) 設定 |
| `wakatime/` | WakaTime 設定 (config.sample のみ) |
| `fontconfig/` | フォント設定・トラブルシューティング |
| `mise/` | mise グローバル設定 (`config.toml`、リポジトリ横断のタスク・ツールバージョン管理) |
| `obsidian-web-clipper/` | Obsidian Web Clipper (ブラウザ拡張) のクリップテンプレート設定 |
| `ranger/` | ranger ファイラー設定 (`rc.conf`, `scope.sh`) |
| `yazi/` | yazi (画像のプレビューが付くターミナルのファイラー) 設定 (`yazi.toml`, `keymap.toml`)。`nix/modules/yazi.nix` が配置する |
| `paru/` | paru (AUR ヘルパー) 設定 (`paru.conf`)。AUR のパッケージを devtools の chroot の中でビルドし、Nix と mise の PATH をビルドに持ち込まない。`nix/modules/paru.nix` が配置する — native profile のみ (Issue #743) |

---

## nix/modules/ - Nix Modules

Home Manager の設定は `nix/modules/` の下でモジュールに分けている。

| Module | Description |
|--------|-------------|
| `base.nix` | 基本パッケージ (gnutar, protobuf, mako, libnotify, etc. — curl/wget/git/cmake は他モジュールへ移動済み) |
| `rust-tools.nix` | Rust 開発ツール (fd, ripgrep, eza, bat, etc.) |
| `shell.nix` | Fish shell + Starship 設定 |
| `git.nix` | Git 設定 (aliases, delta, gh) |
| `tmux.nix` | Tmux 設定とプラグイン (herdr 移行完了後に削除予定) |
| `herdr.nix` | herdr (agent multiplexer / tmux 後継) |
| `yazi.nix` | yazi (画像のプレビューが付くターミナルのファイラー)、yazi が画像を開くビューア swayimg、`.config/yazi/` の配置 |
| `neovim.nix` | Neovim + LSP + formatters |
| `dev-tools.nix` | 開発ツール (Docker, AWS CLI, etc. — kubectl は k8s-tools.nix へ移動済み) |
| `k8s-tools.nix` | Kubernetes 関連ツール (talosctl, kubectl, k9s, helm, fluxcd, sops, age) と、クラスタの外側のエッジ層を管理する Pulumi。k8s のツールはこのモジュールに集約する |
| `fonts.nix` | フォント |
| `desktop.nix` | GUI 設定群 (hypr, waybar, wezterm, alacritty, wofi, gtk-3.0 の gtk.css, mako, mpd, ncmpcpp, fontconfig) と、`tools/wallpaper/` から描いた壁紙の配置 — native profile のみ |
| `terminal-browser.nix` | terminal-browser (device-auth の承認ページを herdr の pane で開くブラウザ) と、その既定の挙動を止める設定 — native profile のみ |
| `paru.nix` | `.config/paru/paru.conf` の配置 (AUR のビルドを devtools の chroot に移す、Issue #743)。paru と devtools は OS 層 (pacman) が入れるので、パッケージは入れない — native profile のみ |
| `claudia-memory.nix` | claudia-memory の HTTP の口を常駐させる systemd の user service (Issue #911)。home を空に見せ、AgentMemory と下書きの置き場 (Zettelkasten の `FleetingNotes`) を書ける形で、読ませるノートのフォルダ (`ResearchNotes`・`LiteratureNotes`・`PermanentNotes`・`ProjectNotes`) を読み出し専用で見せる。`claudia_memory_remember` と `claudia_memory_draft` を有効にする。ノートのフォルダか下書きの置き場が無い機械では、そのフォルダを見せないだけで起動する。それらのフォルダが 1 つでもシンボリックリンクなら、起動を見送る (systemd の bind がリンクの先を見せ、サーバーの中のリンクの検査が効かないため)。トークンのファイルが無い機械では起動を見送る — native profile のみ |
| `cloudflared.nix` | claudia-memory の HTTP の口の前段に置く Cloudflare Tunnel のクライアントを常駐させる systemd の user service (Issue #911)。ホスト名と転送先は Cloudflare の画面が持つ。トンネルのトークンのファイルが無い機械では起動を見送る — native profile のみ |
| `compose-service.nix` | 非公開のリポジトリに置いた Docker Compose のサービスを常駐させる、systemd の user service のテンプレートのユニット `compose-service@.service` (Issue #980)。Docker のデーモンと tailnet の IP を待ってから、`docker compose up` を前面で動かす。有効にするインスタンスは、機械の上で `default.target.wants/` にリンクを作って決め、このリポジトリには書かない (作り方はモジュールの先頭のコメントにある)。compose のファイルが無い機械では起動を見送る — native profile のみ |
| `resource-recorder.nix` | 資源の使用量を journal に記録する systemd の user service `resource-recorder` (Issue #985)。機械が固まって再起動した後に、前回の起動の記録から原因のプロセスを特定するために置く。`nvidia-smi` は OS の物を `/usr/bin` から使い、無い機械では VRAM の値を省く — native profile のみ |
| `wsl.nix` | WSL 固有: Obsidian vault symlink と Windows 側 WezTerm/Alacritty 設定の配布 — wsl profile のみ |

profile 分割の設計意図は [architecture.md の Per-Host Profiles](../explanation/architecture.md#-per-host-profiles) に書いてある。

---

## nix/checks/ - Flake Checks

`nix/checks/` には `flake.nix` の `checks` 出力が呼ぶ検査スクリプトを置く。`mise run nix:check` (`nix flake check`) がこれらを実行する。`checks` にはスクリプトを呼ぶ検査のほかに、`tools/` の下の道具のビルドとテスト (`checks.herdr-ctx`、`checks.claudia-memory`、`checks.keyring-unlock`) と、壁紙を描けるかを確かめる検査 (`checks.mocha-arch-wallpaper`) も入っている。CI の `check` ジョブは `nix flake check --no-build` なので、評価だけして実行しない。

| File | Description |
|------|-------------|
| `herdr_claude_hook_entries.sh` | herdr の Claude Code 用フックを呼ぶ hooks のエントリを、herdr のインストーラが生成した `settings.json` と `.config/claude/settings.json` とで比べる (`checks.herdr-claude-hook-entries`、Issue #755)。詳細は [nix-modules.md の「Claude Code の pane の復元」](./nix-modules.md#claude-code-の-pane-の復元) |
| `skill_size_check.py` | `.config/skills/` と `.config/claude/skills/` の下の全 `SKILL.md` を、25,000 バイト・300 行の上限で検問する (`checks.skill-size`、Issue #919)。単体テストは `tests/skill_size_check_test.py` にある。CI では、`check` ジョブとは別の `Skill Size Check` ジョブがこのスクリプトを直接実行する。上限と目標は「AI Assistant Skills」節に書いてある |

---

## docs/ - Documentation (Diátaxis)

`docs/` の文書は Diátaxis (https://diataxis.fr) に沿って4象限に分類している。詳細は [docs/README.md](../README.md) に書いてある。

| Directory | 象限 | Description |
|-----------|------|-------------|
| `tutorials/` | 🎓 Tutorial | 学習向け・ステップバイステップガイド |
| `how-to/` | 🔧 How-to | 作業向け・特定タスクの解決手順 |
| `reference/` | 📖 Reference | 逆引き向け・技術仕様の一覧 |
| `explanation/` | 💡 Explanation | 理解向け・設計や背景の解説 |

4 つの象限の外にある `adr/` には個別の設計判断とトラブルシューティングの根本原因を記録した Architecture Decision Record を置く。

---

## llm/ - LLM Context Files

`llm/` には AI アシスタント向けのコンテキストファイルを置いている。

| Directory/File | Description |
|----------------|-------------|
| `context/` | `environment.md` は 2 台の開発機の環境 (マシンごとのアカウントの分け方、OS、ハードウェア) を書く。`outcomes.md` はこのリポジトリの改善を紐づける外部アウトカムへのポインタを書く |

---

## .github/ - GitHub Configuration

### Workflows

| File | Description |
|------|-------------|
| `workflows/nix.yml` | Nix CI/CD パイプライン |
| `workflows/build-docker-image.yml` | Docker イメージビルド (nix.yml から呼び出し) |
| `workflows/docs-lint.yml` | Markdown リンク切れチェック |
| `workflows/release-drafter.yml` | リリースノート自動生成 |
| `workflows/update-flake-lock.yml` | flake inputs の週次自動更新 (毎週月曜 03:00 UTC、更新 PR を自動作成) |

### Dependabot & Release Drafter

| File | Description |
|------|-------------|
| `dependabot.yml` | Dependabot の設定。ルートの `Dockerfile` のベースイメージの更新を毎日確かめる (`package-ecosystem: docker`) |
| `release-drafter.yml` | Release Drafter の設定 (リリースノートの雛形とラベルごとの分類)。`workflows/release-drafter.yml` が読む |

### Instructions & Templates

次の表は GitHub Copilot 向けの指示ファイルと、Issue・PR のテンプレートを並べたものである。

| Directory/File | Description |
|-----------------|-------------|
| `copilot-instructions.md` | GitHub Copilot 向けコンテキスト |
| `ISSUE_TEMPLATE/` | Issue テンプレート |
| `PULL_REQUEST_TEMPLATE.md` | PR テンプレート |

---

## Related Documentation

- [README.md](../../README.md) - プロジェクト概要とクイックスタート
- [architecture.md](../explanation/architecture.md) - アーキテクチャ設計・設計思想
- [getting-started.md](../tutorials/getting-started.md) - Nix/Home Manager 詳細ガイド
- [keybindings.md](./keybindings.md) - キーバインド・ショートカット一覧
- [neovim-config.md](./neovim-config.md) - Neovim 設定ガイド
- [AGENTS.md](../../AGENTS.md) - コーディングエージェント向けコンテキスト
