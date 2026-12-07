# Directory Structure / ディレクトリ構造

> **Diátaxis:** 📖 Reference

このドキュメントでは、dotfilesリポジトリのディレクトリ構造と各コンポーネントの役割を説明します。

---

## 📁 Overview

```
dotfiles/
├── .config/                 # アプリケーション設定ファイル
├── .github/                 # GitHub Actions ワークフロー
├── docs/                    # ドキュメント (Diátaxis構成)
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
└── README.md                # プロジェクト概要
```

---

## 📄 Root Files / ルートファイル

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
| `tools/claudia-memory/` | AgentMemory(vault の中のエージェントの記憶)を MCP で読ませる関所(Rust、stdio)。Claude デスクトップ版のように、Claude Code の記憶の配線を持たないクライアントが、同じ記憶を読むために起動する。ツールは `claudia_memory_recall` の 1 つで、AgentMemory のルートの下の Markdown だけを返す。`flake.nix` の overlay で `pkgs.claudia-memory` として定義し、`nix/modules/dev-tools.nix` の `home.packages` で配る。単体ビルドは `nix build .#claudia-memory`、開発は `cargo test`。`flake.nix` の `checks.claudia-memory` がテストを Nix のサンドボックスの中で走らせる |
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

---

## 📁 .config/ - Application Configurations

`.config/` には、各アプリケーションの設定ファイルを格納している。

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

スキルは、配線経路によって次の 2 層に分かれる。

- **tool-neutral 層**(`skills/`): エージェント横断の共有 SOP と、Claude 以外のエージェントも使う道具の操作手順を置く(例: `learn`、`session-log`、`distill`、`herdr`)。`home.nix` は `.config/skills/` 直下のディレクトリを `builtins.readDir` で拾い、`.claude/skills/<name>` と `.copilot/skills/<name>` の両方へのマウントを生成する。そのため、スキルを足すときも消すときも `home.nix` を直す必要はなく、単一ソースからドリフトしない(Issue #404、#914)。
- **Claude 専用層**(`claude/skills/`): harness 固有の運用スキルを置く(例: `wt`、`wtclean`、`wtclose`、`wtload`、`browser-acceptance`)。これらは `.claude` 全体の recursive マウント(`home.nix` の `".claude"` エントリ)でそのまま配布され、tool-neutral 層のような個別スキル単位の上書きマウントは持たない(`home.nix` が `.claude/skills/<name>` の項目を持つのは、あくまで tool-neutral 層の共有スキル(`.config/skills/` から生成する項目)と yomiyasu を上書きで張るためである)。

新しいスキルを追加する際は、「特定 harness(Claude Code)の機能に依存するか」で配置を判断する。依存しなければ tool-neutral 層に置き、依存すれば Claude 専用層に置く。

次の表は、スキルとエージェント設定に関わるディレクトリを並べたものである。

| Directory | Description |
|-----------|-------------|
| `skills/` | ツール中立な共有スキル層。各サブディレクトリに `SKILL.md`(frontmatter は `name`/`description` を基本とし、`~/.claude/scripts/` のスクリプトを確認なしで呼ぶ `session-log` は `allowed-tools` も持つ)。`home.nix` で `.claude/skills/<name>` と `.copilot/skills/<name>` の両方にマウントし、単一ソースからのドリフトを構造的に防ぐ(Issue #404)。スキルの一覧は `.config/skills/` 配下が正(列挙は追加のたびに腐るためここには書かない)。例外は yomiyasu で、`.config/skills/` に置かず、`flake.nix` の flake input でタグを固定した上流を同じ 2 か所にマウントする([how-to/update-yomiyasu.md](../how-to/update-yomiyasu.md)) |
| `claude/skills/` | Claude Code 専用スキル。`wt`/`wtclean`/`wtclose`/`wtload`(Claude の人格・herdr 前提。`wt` は司令塔の名前の付け直しの共通スクリプト `commander_rename.sh` を、`wtclose` は Stop hook が呼ぶ検問スクリプト `close_gate.sh` を、`wtload` は再開の突き合わせのスクリプト `wtload.py` を、それぞれのテストとともに同梱する)、`browser-acceptance`(Chrome の代行で dev の画面を検収するときの道具のクセと回避・設定を直した後の検収の順・fetch の包みの決まり。スクリプトは同梱しない)。旧 `claude/commands/` はスキル形式に統合済み(Claude Code はスキルをスラッシュコマンドとしても呼べる) |
| `claude/agents/` | Claude Code のユーザー階層のサブエージェント。`.claude` 全体の recursive マウントで `~/.claude/agents/` に配布される。`secretary.md` は /wt の司令塔の手足の仕事を引き受ける秘書エージェントで、司令塔が `subagent_type: secretary` で呼ぶ(Issue #784) |
| `copilot/` | GitHub Copilot CLI 設定。実体は `~/.copilot/`(`~/.config/copilot` ではない)。スキルは `skills/` からマウントされる共有分のみで、Copilot 固有のスキルディレクトリは持たない |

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

---

## 📁 nix/modules/ - Nix Modules

Home Manager の設定は、`nix/modules/` の下でモジュールに分けている。

| Module | Description |
|--------|-------------|
| `base.nix` | 基本パッケージ (gnutar, protobuf, mako, libnotify, etc. — curl/wget/git/cmake は他モジュールへ移動済み) |
| `rust-tools.nix` | Rust 開発ツール (fd, ripgrep, eza, bat, etc.) |
| `shell.nix` | Fish shell + Starship 設定 |
| `git.nix` | Git 設定 (aliases, delta, gh) |
| `tmux.nix` | Tmux 設定とプラグイン (herdr 移行完了後に削除予定) |
| `herdr.nix` | herdr (agent multiplexer / tmux 後継) |
| `neovim.nix` | Neovim + LSP + formatters |
| `dev-tools.nix` | 開発ツール (Docker, AWS CLI, kubectl, etc.) |
| `fonts.nix` | フォント |
| `desktop.nix` | GUI 設定群 (hypr, waybar, wezterm, alacritty, wofi, gtk-3.0 の gtk.css, mako, mpd, ncmpcpp, fontconfig) と、`tools/wallpaper/` から描いた壁紙の配置 — native profile のみ |
| `terminal-browser.nix` | terminal-browser (device-auth の承認ページを herdr の pane で開くブラウザ) と、その既定の挙動を止める設定 — native profile のみ |
| `wsl.nix` | WSL 固有: Obsidian vault symlink と Windows 側 WezTerm/Alacritty 設定の配布 — wsl profile のみ |

profile 分割の設計意図は [architecture.md の Per-Host Profiles](../explanation/architecture.md#-per-host-profiles) に書いてある。

---

## 📁 nix/checks/ - Flake Checks

`nix/checks/` には、`flake.nix` の `checks` 出力が呼ぶ検査スクリプトを置く。`mise run nix:check` (`nix flake check`) がこれらを実行する。`checks` には、スクリプトを呼ぶ検査のほかに、`tools/` の下の道具のビルドとテスト (`checks.herdr-ctx`、`checks.claudia-memory`) も入っている。CI の `check` ジョブは `nix flake check --no-build` なので、評価だけして実行しない。

| File | Description |
|------|-------------|
| `herdr_claude_hook_entries.sh` | herdr の Claude Code 用フックを呼ぶ hooks のエントリを、herdr のインストーラが生成した `settings.json` と `.config/claude/settings.json` とで比べる (`checks.herdr-claude-hook-entries`、Issue #755)。詳細は [nix-modules.md の「Claude Code の pane の復元」](./nix-modules.md#claude-code-の-pane-の復元) |

---

## 📁 docs/ - Documentation (Diátaxis)

`docs/` の文書は、Diátaxis (https://diataxis.fr) に沿って4象限に分類している。詳細は [docs/README.md](../README.md) に書いてある。

| Directory | 象限 | Description |
|-----------|------|-------------|
| `tutorials/` | 🎓 Tutorial | 学習向け・ステップバイステップガイド |
| `how-to/` | 🔧 How-to | 作業向け・特定タスクの解決手順 |
| `reference/` | 📖 Reference | 逆引き向け・技術仕様の一覧 |
| `explanation/` | 💡 Explanation | 理解向け・設計や背景の解説 |

---

## 📁 llm/ - LLM Context Files

`llm/` には、AI アシスタント向けのコンテキストファイルを置いている。

| Directory/File | Description |
|----------------|-------------|
| `context/` | プロジェクト情報、技術スタック、ワークフロー |

---

## 📁 .github/ - GitHub Configuration

### Workflows

| File | Description |
|------|-------------|
| `workflows/nix.yml` | Nix CI/CD パイプライン |
| `workflows/build-docker-image.yml` | Docker イメージビルド (nix.yml から呼び出し) |
| `workflows/docs-lint.yml` | Markdown リンク切れチェック |
| `workflows/release-drafter.yml` | リリースノート自動生成 |
| `workflows/update-flake-lock.yml` | flake inputs の週次自動更新 (毎週月曜 03:00 UTC、更新 PR を自動作成) |

### Instructions & Templates

次の表は、GitHub Copilot 向けの指示ファイルと、Issue・PR のテンプレートを並べたものである。

| Directory/File | Description |
|-----------------|-------------|
| `copilot-instructions.md` | GitHub Copilot 向けコンテキスト |
| `ISSUE_TEMPLATE/` | Issue テンプレート |
| `PULL_REQUEST_TEMPLATE.md` | PR テンプレート |

---

## 🔗 Related Documentation

- [README.md](../../README.md) - プロジェクト概要とクイックスタート
- [architecture.md](../explanation/architecture.md) - アーキテクチャ設計・設計思想
- [getting-started.md](../tutorials/getting-started.md) - Nix/Home Manager 詳細ガイド
- [keybindings.md](./keybindings.md) - キーバインド・ショートカット一覧
- [neovim-config.md](./neovim-config.md) - Neovim 設定ガイド
- [AGENTS.md](../../AGENTS.md) - コーディングエージェント向けコンテキスト
