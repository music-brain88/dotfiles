# Architecture / アーキテクチャ設計

> **Diátaxis:** 💡 Explanation

このドキュメントでは、dotfilesリポジトリの設計思想とアーキテクチャについて説明します。

---

## 📚 Table of Contents

- [Design Philosophy](#-design-philosophy)
- [Hybrid Approach](#-hybrid-approach)
- [Module Structure](#-module-structure)
- [Per-Host Profiles](#-per-host-profiles)
- [Configuration Strategies](#%EF%B8%8F-configuration-strategies)
- [CI/CD Architecture](#-cicd-architecture)
- [AI Skills and Agent Layers](#-ai-skills-and-agent-layers)

---

## 🎯 Design Philosophy

### Core Principles

1. **Simplicity（シンプルさ）**: Arch Linuxの哲学に倣い、設定や構成を可能な限りシンプルに保つ。不要な複雑さを避け、必要最小限の設定で最大限の効果を得る
2. **Reproducibility（再現性）**: どのマシンでも同じ環境を構築可能。GitHub ActionsやDockerを活用し、環境構築を自動化・標準化する
3. **Efficiency（効率性）**: 頻繁に行う操作や繰り返し作業を自動化し、作業効率を最大化。Fishシェルやskim、Neovimのプラグインを活用
4. **Extensibility（拡張性）**: 将来的な変更や新しいツールの導入に柔軟に対応。モジュール化された設定ファイルやプラグイン管理を通じて、容易に拡張可能な構成を維持
5. **Maintainability（メンテナンス性）**: 設定ファイルやスクリプトを整理し、メンテナンスやアップデートが容易になるように。ドキュメントを整備し、設定の意図や使い方を明確にする
6. **Elegance（美しさ）**: Rust言語のように、設定やコードの美しさや読みやすさを重視。一貫したスタイルやフォーマットを維持
7. **Declarative Management（宣言的管理）**: 「どのように（How）」ではなく「何を（What）」を明確に記述し、設定の意図を明確にしてメンテナンス性を向上させる

### Practical Implementation

上記の設計思想を実現するための具体的な取り組み：

- **設定ファイルのモジュール化**: 用途やツールごとに細かく分割。Neovimは用途ごとにTOMLファイルに分割してdpp.vimで管理
- **シンボリックリンクの活用**: dotfilesリポジトリ内の設定ファイルをホームディレクトリにシンボリックリンクし、一元管理を実現
- **CI/CDによる自動化**: GitHub Actionsを活用して設定ファイルや開発環境の構築を自動化
- **ドキュメントの整備**: 設定ファイルやスクリプトの意図や使い方を明確にするためにドキュメントを整備
- **Rust製ツールの活用**: ripgrep, fd, bat, gituiなどRust製CLIツールを積極的に活用し、作業効率を向上

### Why Nix?（従来のシェルスクリプトとの比較）

従来のシェルスクリプトベースのセットアップには以下の問題がありました:

1. **重複コード**: 同じツールのインストールが複数箇所に存在
2. **再現性の欠如**: 依存関係のバージョンが環境によって異なる
3. **複雑な状態管理**: 複数のスクリプトにまたがる状態管理
4. **ロールバック不可**: 問題が発生した場合、元に戻すのが困難
5. **CI/CDの複雑化**: 9つの別々のワークフローファイルを管理

Nixを使用することで、以下のメリットが得られます:

✅ **再現可能**: どのマシンでも同じ環境を構築可能
✅ **宣言的**: 設定ファイルで環境全体を定義
✅ **アトミック**: アップグレードやロールバックが安全に実行可能
✅ **依存関係の自動管理**: 必要なパッケージを自動的に解決
✅ **バージョン固定**: 特定のバージョンを固定して使用可能
✅ **分離された環境**: 複数のバージョンを共存させることが可能

### Why Nix + Symlinks?

従来のdotfiles管理には2つのアプローチがあります：

| Approach | Pros | Cons |
|----------|------|------|
| **Pure Nix** | 完全な再現性、宣言的 | 既存設定の移行が大変、学習コスト高 |
| **Pure Symlinks** | シンプル、柔軟 | パッケージ管理が別途必要、環境差異 |

**このリポジトリでは「ハイブリッドアプローチ」を採用：**

```
Nix/Home Manager
├── パッケージのインストール（再現性）
├── パッケージのバージョン固定（再現性）
└── シンボリックリンクの作成
    ↓
既存の設定ファイル（柔軟性）
├── .config/nvim/*.toml
├── .config/fish/config.fish
├── .config/hypr/keybinds.lua
└── ...
```

---

## 🔀 Hybrid Approach

### Nixの役割

```nix
# パッケージのインストールのみ
home.packages = with pkgs; [
  fish
  starship
  # ...
];

# 設定ファイルはシンボリックリンク
home.file.".config/fish/config.fish".source = ../../.config/fish/config.fish;
```

**Nixが担当するもの：**
- パッケージのインストール
- 依存関係の解決
- バージョンの固定（flake.lock）
- シンボリックリンクの作成

**Nixが担当しないもの：**
- 設定ファイルの中身
- プラグインの宣言・設定（NeovimのdppのTOML等。dpp.vim本体とdenops.vimだけはNixがstoreから供給し、個々のプラグインはdppが取得する）

### 対話環境の環境変数と PATH は OS 側のビルドに漏れる / Interactive Environment Leaks into OS-side Builds

Nix と mise が対話環境に置くものは、同じシェルから起こした OS 側のビルドにもそのまま継承されます。継承されるのは、Nix が PATH に置く cmake・pkg-config・Nix の python と、Nix が設定する `PKG_CONFIG_PATH` のような環境変数と、mise が PATH の前のほうに置く shim です。この状態で hyprpm や makepkg を起こすと、ビルドは Arch の `/usr/bin` にあるツールより先に Nix や mise のツールを拾います。Nix の cmake と pkg-config は `/usr` を探索しないので、ビルドは Arch のライブラリを見つけられずに失敗します。

次の表は、この型の失敗が起きた 3 回を、漏れたものと取った対処で並べたものです。#418 では、この節を書く作業が積み残しになっていました。

| Issue | 漏れたもの | 壊れたビルド | 取った対処 |
| --- | --- | --- | --- |
| #418 | pkg-config と `PKG_CONFIG_PATH` | AUR の wezterm-git | Issue に暫定の回避策(`PKG_CONFIG=/usr/bin/pkg-config` などを付けて paru を呼ぶ)を書いた。根本の対処は #740 で入った |
| #554 | cmake と pkg-config | hyprpm が管理するプラグインの再ビルド | `.mise.toml` の `hypr:pm-update` が `PATH="/usr/bin:$PATH"` で hyprpm を包んだ |
| #740 | pkg-config と `PKG_CONFIG_PATH` | AUR のパッケージ 6 本 | `rust-tools.nix` から `pkg-config`・`openssl.dev`・`PKG_CONFIG_PATH` を外した(#741) |

このリポジトリは、この漏れを 2 段で抑えます。

1. Arch 側と重なるビルドツールを Nix に入れません(#740、#741)。pkg-config と openssl は Arch の pkgconf と openssl に任せます。Nix に新しいツールを足すときは、Arch のビルドが PATH から拾うツールと重ならないかを確かめます。
2. AUR のビルドを devtools の chroot に隔離します(#743)。paru は makechrootpkg を通して systemd-nspawn の clean な container の中で makepkg を動かすので、対話環境の PATH と環境変数はビルドに届きません。この段は漏れの経路そのものを切るので、1 段目で取りこぼした漏れ(mise の shim や Nix の python など)も防ぎます。手順は [build-aur-packages-in-chroot.md](../how-to/build-aur-packages-in-chroot.md) にあります。

hyprpm のように chroot を使えないビルドは、2 段目の対象外です。こうしたビルドには、#554 と同じように PATH を `/usr/bin` 優先に包む対処が残ります。

Nix and mise put tools (cmake, pkg-config, mise shims, Nix's python) and variables such as `PKG_CONFIG_PATH` into the interactive shell, and OS-side builds started from that shell (hyprpm, makepkg) inherit them. This broke Arch builds three times (#418, #554, #740). The repo defends in two layers: keep build tools that overlap with Arch out of Nix (#740/#741), and build AUR packages in a devtools chroot so the interactive environment never reaches makepkg (#743).

### 言語ランタイムのバージョン方針 / Language Runtime Version Policy

Python / Node などの言語ランタイムは、NixとmiseのW管理にならないよう役割を分担する：

| 担当 | 役割 | 例 |
|------|------|-----|
| **Nix** | ベースライン提供（バージョン指名しない） | `python3`, `nodejs`（`nix/modules/dev-tools.nix`） |
| **mise** | プロジェクトごとのバージョン固定 | 各リポジトリの `.mise.toml`（例: `node = "22.15.1"`） |

- Nix側でバージョンを指名しない理由: デフォルト版はHydraのバイナリキャッシュに乗るが、指名するとソースビルドに落ちやすい（`nix/modules/neovim.nix` のpython3コメント参照）
- miseの `globalConfig` にツールを書かない理由: source of truth を各プロジェクトの `.mise.toml` に一本化するため

Nix provides unpinned baseline runtimes (binary-cache friendly); mise pins versions per project via each repo's `.mise.toml`. No global mise tools, so there is exactly one source of truth per project.

### なぜこのアプローチ？

#### 1. ツールごとに設定形式が異なる

すべてのツールが同じ設定形式になることはありえない。各ツールは独自のエコシステムを持っている：

| Tool | Native Config Format | Why Keep Native |
|------|---------------------|-----------------|
| Neovim (dpp.vim) | TOML + TypeScript | dpp.vimは`config.ts`(Deno)とdpp-ext-tomlのTOML前提の設計 |
| Fish | `.fish` | 補完・関数が独自形式 |
| Starship | TOML | 公式がTOML推奨 |
| Hyprland | Custom DSL | Hypr独自のシンタックス |
| Alacritty | TOML/YAML | 公式ドキュメントがTOML/YAML |
| Tmux | tmux.conf | 独自のコマンド形式 |

**Nix式に統一するメリットがない。むしろ各ツールのネイティブ形式を使う方が：**
- 公式ドキュメントがそのまま使える
- ツール固有の機能（シンタックスハイライト、LSP等）が活用できる
- 設定の共有・参考にしやすい

#### 2. 既存の設定を活かす

Neovimの設定は14個のTOMLファイルと、それらの読み込みを束ねる`dpp/config.ts`、プラグインごとのLuaフック(`hooks/`)で構成されています：

```
.config/nvim/
├── dpp/config.ts       # TOMLの読み込みリスト・lazy区分（Denoで評価）
├── dpp.toml            # コアプラグイン
├── dpp_lazy.toml       # 遅延読み込みプラグイン
├── ddc_settings.toml   # 補完
├── ddu_settings.toml   # ファイラー/検索
├── lsp_settings.toml   # LSP
├── hooks/*.lua         # 各プラグインのフック（TOMLのhooks_fileから参照）
└── ...
```

これらをNix式に書き直すのは：
- 膨大な作業量
- 既存の動作確認済み設定を捨てることになる
- dpp.vimのエコシステム（dpp-ext-tomlによるTOML宣言、dpp-ext-lazyによる遅延読み込み）から離れる

#### 3. Nixの強みに集中

Nixは**パッケージ管理**と**環境の再現性**に特化させる。設定ファイルの管理は各ツールのネイティブ形式に任せる。

---

## 📦 Module Structure

### Nixモジュールの分離

```
nix/modules/
├── base.nix        # 基本パッケージ（gnutar, protobuf, mako/libnotify等の最小構成）
├── rust-tools.nix  # Rustツールチェーン（fd, ripgrep, eza, bat）
├── shell.nix       # シェル関連（fish, starship, plugins）
├── git.nix         # Git関連（git, delta, gh, copilot-cli）
├── tmux.nix        # Tmux関連（herdr 移行完了後に削除予定）
├── herdr.nix       # herdr（agent multiplexer / tmux 後継）
├── neovim.nix      # Neovim + LSP + formatters
├── dev-tools.nix   # 開発ツール（docker, kubectl, awscli）
├── fonts.nix       # フォント
├── desktop.nix     # GUI 設定群（hypr, waybar, wezterm, alacritty 等）— native profile のみ
├── terminal-browser.nix # terminal-browser（承認ページを herdr の pane で開く）— native profile のみ
├── claudia-memory.nix # claudia-memory の HTTP の口の常駐 — native profile のみ
├── cloudflared.nix # HTTP の口の前段の Cloudflare Tunnel の常駐 — native profile のみ
├── compose-service.nix # 非公開のリポジトリの compose のサービスを常駐させるテンプレートのユニット — native profile のみ
└── wsl.nix         # WSL 固有（Obsidian vault symlink, WezTerm/Alacritty 配布）— wsl profile のみ
```

### 分離の基準

1. **関連性**: 同じ目的のパッケージをグループ化
2. **依存関係**: 依存が少ないものを先に
3. **オプショナル**: 環境によって不要なものを分離可能に

---

## 🖥 Per-Host Profiles

### 2マシンとアイデンティティ境界

この dotfiles は2台のマシン（ネイティブ Arch Linux = 個人機、Windows 11 + WSL2 = 仕事機）で運用される。
2つの世界をまたぐ**共有スパイン**と、マシンごとに**分離するアカウント**を明示的に区別する:

| | 個人機 (Arch native) | 仕事機 (Windows + WSL2) |
|---|---|---|
| **共有スパイン** | GitHub（dotfiles = コード環境の再現性）/ Obsidian（vault = 知識の一元化、Obsidian Sync 同期） | 同左 |
| **分離するもの** | 個人の Claude / ClickUp / Google | 仕事の Claude / ClickUp / Google |

### 所有権境界: 「ピクセルは host、プロセスは WSL」

WSL 環境では terminal emulator は Windows ネイティブアプリ（**WezTerm**）を使う。
日本語 IME・HiDPI・クリップボードなど GUI 統合は host OS が最も安定するため、
dotfiles の所有権は「シェルから内側」に限定し、設定は `nix:switch` 時に
Windows 側へ配布する成果物として扱う（`nix/modules/wsl.nix`）。

**emulator の選定経緯（2026-07）**: 当初の Windows 版 Alacritty は ConPTY の画面更新を
取りこぼす未解決バグ（[alacritty/alacritty#8057](https://github.com/alacritty/alacritty/issues/8057)）
があり、herdr の画面切り替えで描画破損が発生した。WSLg + Linux 版 Alacritty への移行も
検証したが、未解決 upstream バグ 3 件への回避策の積み上げとなり体験品質で不採用
（切り分けと知見は [PR #383](https://github.com/music-brain88/dotfiles/pull/383) 参照）。
WezTerm は `conpty.dll` / `OpenConsole.exe` を同梱し ConPTY 実装を自前で持つため
この問題を踏まない。原則（ピクセルは host）はそのままに emulator だけを替える最小修正。
設定は `wezterm.lua` 1枚が両マシン共通の真実（Lua の実行時 OS 分岐が Alacritty 時代の
base + windows.toml ビルド時マージを置き換え）。Windows 側での安定運用確認を経て、
native Arch (Hyprland) のメインターミナルも Alacritty から WezTerm へ統一した
（Phase 3, [#393](https://github.com/music-brain88/dotfiles/issues/393)）。
Alacritty は両マシンとも併存期間中フォールバックとして設定配布を維持する。

### profile の構造

`flake.nix` の `homeConfigurations` は 2 profile を持ち、`mise run nix:switch` がカーネル名から自動判別する:

- **`archie`**（native）: 共通モジュール + `desktop.nix`（GUI 設定群）+ `terminal-browser.nix`（kitty graphics で描くブラウザ。WSL では描画できないので native のみ）+ `paru.nix`（AUR を devtools の chroot でビルドする paru の設定。WSL では systemd-nspawn が動く保証が無いので native のみ）+ `claudia-memory.nix`（AgentMemory を読み書きさせる HTTP の口の常駐。決めた 1 台だけで動かすので native のみ） + `cloudflared.nix`（その HTTP の口の前段に置く Cloudflare Tunnel の常駐。同じ 1 台で動かすので native のみ） + `compose-service.nix`（非公開のリポジトリに置いた compose のサービスを常駐させるテンプレートのユニット。サービスを動かす機械でだけ要るので native のみ）
- **`archie-wsl`**（wsl）: 共通モジュール + `wsl.nix`
  - `~/Documents/Obsidian` → Windows 側 vault への symlink を activation で生成（Claude Cowork / Obsidian Sync が vault の実体を Windows 側に要請するため）。これによりスキル群（session-log 等）はパス変更なしで両環境動作する
  - **vault 配置規約**: Obsidian Sync が同期するのは vault の中身と名前だけで、ローカルの置き場所は各端末で選ぶもの。この dotfiles では「Windows ホストでは `%USERPROFILE%\Documents\music.brain88` に配置する」を運用規約とし、`wsl.nix` はその規約をコード化している（見つからない場合は警告して skip、activation は落ちない）
  - WezTerm 設定（`wezterm.lua`、両マシン共通）を `%USERPROFILE%\.config\wezterm\` へ配布（Windows でも fish + herdr が自動起動）
  - フォールバック用に Windows 側 Alacritty 設定も base + `windows.toml` 差分のマージで生成し `%APPDATA%` へ配布

---

## ⚙️ Configuration Strategies

### Strategy 1: Package Only + Symlink

**使用場面**: 設定が複雑で、既存の設定ファイルを活かしたい場合

```nix
# shell.nix
home.packages = with pkgs; [
  fish
  starship
];

# 設定はシンボリックリンク
home.file.".config/fish/config.fish".source = ../../.config/fish/config.fish;
xdg.configFile."starship.toml".source = ../../.config/starship/starship.toml;
```

**採用例**: Fish, Neovim, Hyprland, WezTerm, herdr（Alacritty, Tmux は移行期間中のフォールバックとして併存）

### Strategy 2: programs.* with Native Config

**使用場面**: Nixが提供する設定オプションを活用しつつ、設定ファイルは別管理

```nix
# neovim.nix
programs.neovim = {
  enable = true;
  defaultEditor = true;
  viAlias = true;
  vimAlias = true;
  extraPackages = with pkgs; [
    lua-language-server
    rust-analyzer
    # ...
  ];
};
```

**ポイント**: `programs.neovim.enable`を使いつつ、設定ファイル自体は`home.file`でシンボリックリンク

**採用例**: Neovim（パッケージはprograms.*、設定はsymlink）

**注意（enable\*Integration の空振り）**: シェルの初期化に触るもの（`atuin init fish`・`starship init fish` のようなフック）は、ネイティブ側の `.config/fish/config.fish` に書く。home-manager の `programs.<tool>.enableFishIntegration` などの `enable*Integration` は、相手側のモジュール（`programs.fish` など）が有効なときだけ init を注入する。このリポジトリは fish を Strategy 1 の symlink で配っていて `programs.fish` を使わないので、`true` にしてもエラーも警告も出ずに何もしない。atuin は 2026-07-29 の導入からこの空振りで履歴を 1 件も記録していなかった（Issue #708）。`programs.<tool>` を `settings` の生成のために使う場合も、`enableFishIntegration` は `false` にして理由を注釈で残す

### Strategy 3: Package Only (No Config)

**使用場面**: 設定不要なCLIツール

```nix
# rust-tools.nix
home.packages = with pkgs; [
  fd
  ripgrep
  eza
  bat
];
```

**採用例**: 大半のCLIツール

### Strategy 4: Initial Seed (Runtime Writable)

**使用場面**: ツールが動的にファイルを読み書きするため、Nixのシンボリックリンク（読み取り専用）では管理できない場合

```nix
# パターンの一般形(<tool> / <file> は置き換える)
home.activation.seedToolConfig = config.lib.dag.entryAfter [ "writeBoundary" ] ''
  target="$HOME/.<tool>/<file>"
  if [ ! -f "$target" ] || [ -L "$target" ]; then
    mkdir -p "$(dirname "$target")"
    rm -f "$target"
    cp ${./.config/<tool>/<file>} "$target"
    chmod 644 "$target"
  fi
'';
```

**動作**:
- ファイルが**存在しない**（新環境） → dotfilesからコピーしてシード
- ファイルが**シンボリックリンク**（旧状態から移行） → 削除して新しくコピー
- ファイルが**普通のファイル**（既に使用中） → 何もしない（ツールの変更を尊重）

**リセット**: `rm <target>` して `nix:switch` すれば dotfiles の内容で再シードされる

**注意（沈黙ドリフト）**: 既存環境では毎回スキップされるため、dotfiles 側の値は初回以降どこにも届かない。ツール側が設定ファイルのスキーマや置き場所を変えても symlink のように壊れて気づくことがなく、dotfiles に古い値が黙って残る。初期値を持つ意味が薄い（ツール内のコマンドで変える値しかない）なら、シードせず Nix 管理外に置く方がよい

**採用例**: 現在なし。かつて GitHub Copilot CLI の `~/.copilot/config.json` のシードに使っていたが、CLI 1.0.7x 以降このファイルは認証トークン・trusted folders 専用の自動管理ファイルになり、ユーザー設定は `~/.copilot/settings.json` に移ったため化石化していた。両ファイルとも Nix 管理外（CLI 任せ）とし、シードは撤去した（Issue #597）

---

## 🔄 CI/CD Architecture

> 詳細は [cicd-evolution.md](./cicd-evolution.md)（Evolution History、Lessons Learned 等）と [ci-cd-pipeline.md](../reference/ci-cd-pipeline.md)（現在の構成）を参照

### Hybrid Docker + Nix Pipeline

GitHub Actionsのディスク容量制限（約14GB）を回避するため、Nixがプリインストールされた Docker コンテナを使用。

```
┌─────────────────────────────────────────────────────┐
│  GitHub Actions (nix.yml)                           │
├─────────────────────────────────────────────────────┤
│                                                     │
│  ┌─────────────┐     ┌─────────────┐               │
│  │ build-image │     │    check    │               │
│  │             │     │             │               │
│  │ Docker image│     │ flake check │  ← 並列実行   │
│  │ build/push  │     │ format check│               │
│  └──────┬──────┘     └──────┬──────┘               │
│         │                   │                       │
│         └─────────┬─────────┘                       │
│                   ▼                                 │
│         ┌─────────────────┐                        │
│         │  verify-docker  │                        │
│         │                 │                        │
│         │ Build & activate│                        │
│         │ in Arch Linux   │                        │
│         │ container       │                        │
│         └─────────────────┘                        │
└─────────────────────────────────────────────────────┘
```

### Pipeline Stages

図では省略しているが、3ジョブの前段に変更検知の `changes` ジョブがあり、docs 等のみの変更なら下流の3ジョブはまとめて skip される（依存グラフの詳細は [ci-cd-pipeline.md](../reference/ci-cd-pipeline.md#pipeline-stages)）。

| Stage | Purpose |
|-------|---------|
| **changes** | 変更ファイルを判定し、下流ジョブの実行要否を決める |
| **build-image** | Docker イメージをビルドしてGHCRにプッシュ |
| **check** | `nix flake check --no-build`、フォーマット検証 |
| **verify-docker** | Arch Linux コンテナ内でビルド＆アクティベーション |

### Caching Strategy

| Layer | Tool | Purpose |
|-------|------|---------|
| Docker | `type=gha` layer cache | Nix installation, base setup |
| Nix (check) | `magic-nix-cache` | 軽量チェック用 |
| Nix (verify) | `cache-nix-action` | Docker内ビルド用 |

**Note**: `magic-nix-cache` はDockerコンテナ内では動作しない（Nix daemonイベント購読方式のため）。
詳細は [cicd-evolution.md - Phase 3](./cicd-evolution.md#phase-3-magic-nix-cache-の限界-216) を参照。

---

## 🧩 AI Skills and Agent Layers

### SKILL.md は呼ぶたびに全文が載る

`/wt` の `SKILL.md` は、2026-12-07 時点で 275 行・24,996 バイトある。全スキル共通の上限は 25,000 バイトなので、余白は 4 バイトしかない。上限を `/wt` に合わせて決めたように見える。

順序は逆だった。上限を先に全スキル一律で決め、`/wt` の本体のほうを上限の内側まで削った。削る前の `.config/claude/skills/wt/SKILL.md` は、958 行・174,861 バイトあった。

スキルの `SKILL.md` は、呼ばれるたびに全文がエージェントのプロンプトに載る。司令塔が 1 回の作業の流れで `/wtload`・`/wt`・`/wtclose` を呼ぶだけで、250KB を超える手順書の本文がプロンプトに載っていた。長い手順書は読み落としも増やす。当時の直近の open Issue のうち 6 割は `wt/SKILL.md` への追記を求めていて、どれを入れても同じ 1 枚のファイルの上で編集がぶつかった。

膨らんだ直接の原因は、性質の違う 4 種類の文章が 1 枚に同居していたことにある。毎回たどる手順、作業者に渡す指示書の雛形、設計の根拠(採らなかった案や実測)、異常の対処の事典の 4 つである。毎回要るのは最初の 1 つだけで、残りの 3 つは特定の場面でしか読まれない。

では、種類ごとにファイルを分ければ片付くのだろうか。分ければ、本体は確かに小さくなる。ただ、`/wt` には作業で得た知見を手順書に書き戻す自己更新の手順があり、その書き戻し先は `SKILL.md` の本体しか無かった。大きさを測る検問も無かった。同居は結果で、根本の原因はこちらにある。ファイルを分けただけなら、次の自己更新がまた本体へ書き足していく。

### 4 層の責務分担

知見の置き場は、次の 4 層に分けた。新しい知見や再発防止策が生まれたら、①から順に置けるかを確かめ、置ける最初の層に置く。

| 層 | 置き場 | 置くもの |
|---|---|---|
| ① 機械強制層 | スクリプト・hook・Linter(`*.sh`・`*.py`・`tools/*`) | 機械で判定できる決まり |
| ② 実務代行層 | `.config/claude/agents/secretary.md` | 判断の要らない定型の作業(git の fast-forward、PR のマージ、配備待ちなど)。司令塔が秘書のサブエージェントに渡す |
| ③ オンデマンド参照層 | 各スキルの `references/`・`templates/` | 特定の場面でだけ要る根拠・異常の対処・雛形 |
| ④ 常駐判断層 | `SKILL.md` の本体 | 毎回たどる判断の分岐だけ |

この順序は、決まりがエージェントの注意に頼らずに守られる順でもある。①は、エージェントが決まりを読み飛ばしても機械が止める。②は、手順そのものを司令塔の文脈から外し、秘書が決まった手順を踏む。③は、エージェントが該当する場面で開いてくれることを当てにしている。④は毎回確実に読まれる代わりに、毎回のプロンプトの容量を使う。下の層へ行くほど、置くための費用は大きくなる。

`/wt` では、③と④のつなぎ方も決めてある。本体の決まりの末尾には `[W-nnn]` の番号が付いていて、`references/constraints.md` の同じ番号に、削る前の決まりの全文が残っている。決まりを変えるときは、本体と `constraints.md` の同じ番号を同じ PR で直す。この取り決めは `/wt` の手順 7(自己更新)に書いてある。

分けた後の `/wt` は、`references/` に `constraints.md` と `rationale.md`(根拠と採らなかった案)、`troubleshooting.md`(異常の対処)、`handoff.md`(引き継ぎの手順)を持ち、`templates/` に `worker-brief.md`(作業指示書の雛形)を持つ。`/wtload`・`/wtclose`・`/wtclean` も、同じ形で `references/` を持つ。

### 容量の上限と検問

上限は、`.config/skills/` と `.config/claude/skills/` の下のすべての `SKILL.md` に、同じ値で掛ける。

- 上限: 25,000 バイト以下、かつ 300 行以下。どちらかを超えると検問が落ちる
- 目標: 15,000 バイト以下。超えても警告を出すだけで通す

`references/` と `templates/` の下のファイルには、上限を掛けない。必要な場面でだけ開くものなので、大きくても毎回のプロンプトには載らない。

バイト数の値には先例がある。AgentMemory(エージェントの記憶の置き場)の索引 `MEMORY.md` は、Claude Code が先頭の 200 行・25KB までしか読まない。その後ろに書いた記憶は、書いても読まれない。そのため `.config/claude/scripts/build_memory_index.py` は、索引を 200 行・25,000 バイトで検問し、目標の 100 行・15,000 バイトを超えたら警告だけを出す。`SKILL.md` の検問は、この上限と目標のバイト数を借り、上限を超えたときに大きい箇所の上位 3 件を並べる出力の形もそろえた。`SKILL.md` で並べるのは、`##` か `###` の単位の節である。

特例は作らない。検問のスクリプトは特例の一覧を持たず、スキルを外す引数も、コメントで検問を止める書き方も持たない。

検問のスクリプトは `nix/checks/skill_size_check.py` である。呼び出し元は 3 か所あり、手元の `mise run lint:skills` と、flake の `checks.skill-size`(`mise run nix:check` で走る)と、CI の `Skill Size Check` ジョブである。

CI の配線は、Issue の段階では既存の `check` ジョブにステップを 1 つ足す計画だった。素直な置き場に見える。ところが `check` ジョブは、変更が `.md`・`docs/`・`llm/` などだけの PR では、`changes` ジョブの判定で丸ごと省かれる。`SKILL.md` も `.md` である。`SKILL.md` だけを書き足した PR、つまり検問で止めたい PR そのものが、検問を通らずに済んでしまう。実際、`.md` だけを変えた [#926](https://github.com/music-brain88/dotfiles/pull/926) では、`check` ジョブが SKIPPED だった。そこで検問は、`changes` の出力に左右されない独立のジョブにした。`changes` の除外の集合は変えていないので、重いジョブを docs だけの PR で走らせない既存の設計はそのまま残る。

### 採らなかった案

- `/wt` を `/wtmerge` や `/wthandoff` のような複数のスラッシュコマンドに分ける案。呼び方と指の記憶が変わる割に、秘書への委譲と `references/` への分離で、同じだけプロンプトを減らせる。
- 司令塔と作業者で `CLAUDE_CONFIG_DIR`(`~/.claude`)を分ける案。認証・`settings.json`・hook・herdr の `--resume` の復元経路の管理が二重になり、保守の手間が見合わない。
- `/wt` だけ上限を 35,000 バイトに緩める案。特例を作ると、追記がまたそこへ集まる。決定者は全スキル一律の 25,000 バイト・300 行を選んだ。
- ファイルを分けるだけで、置き場の規則も検問も入れない案。未完了の追記の Issue と今後の自己更新で、元の大きさに戻る。
- CI の検問を、`SKILL.md` が変わった PR だけで走らせる案。数秒で終わる検査なので、毎回走らせる方が配線が単純になる。必須の check に指定したときに、SKIPPED を通ったと読むかどうかで迷うこともない。

4 つめの案が手を付けずに残すのは、自己更新の書き戻し先が `SKILL.md` の本体しか無いという、膨らんだ根本の原因そのものである。

### 見直すきっかけ

この設計は、本体から `references/` や秘書へ分けた手順を、エージェントが該当する場面で実際に開く(または秘書を呼ぶ)ことを前提にしている。参照先の読み飛ばしで同じ事故が繰り返されたら、その項目は③に置いたままにせず、①の機械強制層へ移す。

毎回たどる判断の分岐だけで 25,000 バイト・300 行に収まらないスキルが現れたときも、上限の値を上げるのは最後にする。先に、スキルの責務を分けられないか、判断をスクリプトへ移せないかを考える。

`/wt` の 4 バイトの余白は、本体に短い 1 文を足すだけで尽きる。そのとき検問が落ち、その知見は①から③のどこかに置き場を探すことになる。25,000 バイトという値が妥当だったかどうかは、その最初の数回で分かるはずだ。

---

## 📊 Decision Matrix

新しいツールを追加する際の判断基準：

| Question | Yes → | No → |
|----------|-------|------|
| 設定ファイルが複雑？ | Symlink | Package Only |
| 既存の設定がある？ | Symlink | programs.* or Package Only |
| ツール固有のDSL/形式？ | Symlink（ネイティブ形式を活用） | - |
| ツールが設定を動的に書き換える？ | Initial Seed（activation script） | Symlink |
| 設定不要なCLI？ | Package Only | - |

---

## 🔗 Related Documentation

- [cicd-evolution.md](./cicd-evolution.md) - CI/CDの課題・変遷・教訓
- [ci-cd-pipeline.md](../reference/ci-cd-pipeline.md) - CI/CDパイプライン詳細
- [install-and-update-packages.md](../how-to/install-and-update-packages.md) - Nix/Home Manager 使い方ガイド
- [directory-structure.md](../reference/directory-structure.md) - ディレクトリ構造
- [daily-workflow-commands.md](../how-to/daily-workflow-commands.md) - 作業ワークフロー
- [AGENTS.md](../../AGENTS.md) - コーディングエージェント向けコンテキスト

---

**この設計により、Nixの再現性と各ツールのネイティブ設定形式の柔軟性を両立しています。** 🎉
