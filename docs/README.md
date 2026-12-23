# Documentation / ドキュメント

このディレクトリのドキュメントは [Diátaxis](https://diataxis.fr) フレームワークに沿って4つの象限に分類されています。「今なにをしたいか」によって見るべき場所が変わります。

個別の設計判断の記録は [adr/](./adr/) にあります。

次の表は、4つの象限ごとに、目的と、その象限を読むべき場面を並べたものです。

| 象限 | 目的 | こんなときに |
|------|------|-------------|
| 🎓 **Tutorials** | 学習向け | まっさらな状態から手を動かして環境を作りたい |
| 🔧 **How-to** | 作業向け | すでに使っていて、特定の作業を済ませたい |
| 📖 **Reference** | 逆引き向け | 特定の情報（コマンド、キーバインド等）を調べたい |
| 💡 **Explanation** | 理解向け | なぜこの設計になっているのか背景を知りたい |

---

## 🎓 Tutorials / チュートリアル

チュートリアルは学習向けの文書で、何も知らない状態から手を動かして環境を作り上げるための、順を追ったガイドです。

- [tutorials/getting-started.md](./tutorials/getting-started.md) - Nixのインストールから初回セットアップまで

---

## 🔧 How-to Guides / ハウツーガイド

ハウツーガイドは作業向けの文書で、すでに基本を理解している人が特定の目的を達成するためのものです。

- [how-to/install-and-update-packages.md](./how-to/install-and-update-packages.md) - パッケージの追加・更新・ロールバック
- [how-to/customize-your-fork.md](./how-to/customize-your-fork.md) - フォークして自分用にカスタマイズする
- [how-to/troubleshoot-nix.md](./how-to/troubleshoot-nix.md) - Nix関連のトラブルシューティング
- [how-to/run-with-docker.md](./how-to/run-with-docker.md) - Dockerでの動作確認
- [how-to/customize-keybindings.md](./how-to/customize-keybindings.md) - キーバインドの追加・変更
- [how-to/daily-workflow-commands.md](./how-to/daily-workflow-commands.md) - 日常的によく使うコマンド集
- [how-to/troubleshoot-fonts.md](./how-to/troubleshoot-fonts.md) - フォント関連のトラブルシューティング
- [how-to/manage-gpg-keys.md](./how-to/manage-gpg-keys.md) - GPG鍵の複数端末運用(SSH 認証の一元化を含む)
- [how-to/install-unmanaged-tools.md](./how-to/install-unmanaged-tools.md) - Nix管理外ツールの導入(Claude Code・OS層・化石の掃除)
- [how-to/sync-atuin-history-across-machines.md](./how-to/sync-atuin-history-across-machines.md) - atuin の履歴を複数端末で同期する(register・同じ鍵での login)
- [how-to/send-mail-across-machines.md](./how-to/send-mail-across-machines.md) - 別の機械の司令塔に連絡する(本文は vault、呼び鈴は `atuin kv`)
- [how-to/verify-ca-trust-stores.md](./how-to/verify-ca-trust-stores.md) - CA の事故のときに各 TLS クライアントが問題のチェーンを拒否するか確かめる
- [how-to/build-aur-packages-in-chroot.md](./how-to/build-aur-packages-in-chroot.md) - paru が AUR のパッケージを devtools の chroot でビルドするように設定する
- [how-to/update-yomiyasu.md](./how-to/update-yomiyasu.md) - flake input でタグを固定して参照している yomiyasu スキルのバージョンを上げ、読み替えを見直す
- [how-to/investigate-resource-exhaustion.md](./how-to/investigate-resource-exhaustion.md) - 機械が固まって再起動した後に、資源の記録 (`resource-recorder`) から原因のプロセスを調べる

---

## 📖 Reference / リファレンス

リファレンスは逆引き向けの文書で、特定の情報を調べるための技術的な一覧と仕様をまとめています。

- [reference/mise-tasks.md](./reference/mise-tasks.md) - mise タスク一覧
- [reference/directory-structure.md](./reference/directory-structure.md) - ディレクトリ構造
- [reference/nix-modules.md](./reference/nix-modules.md) - Nixモジュール構成
- [reference/keybindings.md](./reference/keybindings.md) - Fish/Tmux/Hyprlandのキーバインド
- [reference/hyprland-config.md](./reference/hyprland-config.md) - Hyprland の設定ファイルの役割、機械ごとの機能表、動く壁紙の操作
- [reference/neovim-config.md](./reference/neovim-config.md) - Neovimの設定ファイル構成とキーバインド
- [reference/ci-cd-pipeline.md](./reference/ci-cd-pipeline.md) - CI/CDパイプラインの仕様
- [reference/fontconfig.md](./reference/fontconfig.md) - フォント設定
- [reference/color-palette.md](./reference/color-palette.md) - カラーパレット基準表 (onedark)
- [reference/tool-management-map.md](./reference/tool-management-map.md) - ツール管轄マップ(どのツールをどの層が管理するか)
- [reference/claude-mail.md](./reference/claude-mail.md) - 司令塔の郵便受け `claude_mail.sh` の仕様(worker の【相談】【報告】、一覧のコマンド `mailbox`、UserPromptSubmit の hook)
- [reference/worker-wait.md](./reference/worker-wait.md) - worker の手紙の待ち受け `worker_wait.sh` と、待ち受けの流し忘れを止める Stop hook `worker_wait_gate.sh` の仕様(止まる条件・外し方)
- [reference/terminal-browser.md](./reference/terminal-browser.md) - terminal-browser の導入と、device-auth の承認ページを開くラッパーの振り分け

---

## 💡 Explanation / 解説

解説は理解向けの文書で、設計や背景にある「なぜ」を説明します。

- [explanation/architecture.md](./explanation/architecture.md) - 設計思想、Nix+Symlinkハイブリッドの理由
- [explanation/shell-boot-flow.md](./explanation/shell-boot-flow.md) - シェルの起動フローとBash/Fishの役割分担
- [explanation/cicd-evolution.md](./explanation/cicd-evolution.md) - CI/CDパイプラインの変遷と教訓
- [explanation/neovim-plugin-architecture.md](./explanation/neovim-plugin-architecture.md) - Neovimプラグイン構成の設計
- [explanation/daily-workflow-context.md](./explanation/daily-workflow-context.md) - 日々の作業内容と今後の展望
- [adr/](./adr/) - 個別の設計判断・トラブルシューティングの根本原因を記録する Architecture Decision Record

---

## 📖 Where to Start / どこから読むか

### 初めての方

1. **[explanation/architecture.md](./explanation/architecture.md)** - まずは設計思想を理解
2. **[tutorials/getting-started.md](./tutorials/getting-started.md)** - セットアップ方法とNixの使い方
3. **[reference/directory-structure.md](./reference/directory-structure.md)** - ディレクトリ構造を把握

### キーバインドを知りたい

- **[reference/keybindings.md](./reference/keybindings.md)** - Fish, Tmux, Hyprlandのショートカット
- **[reference/neovim-config.md](./reference/neovim-config.md)** - Neovimのキーバインドとプラグイン構成

### 特定のトピック

| 知りたいこと | ドキュメント |
|-------------|-------------|
| なぜNix + Symlinkなの？ | [explanation/architecture.md](./explanation/architecture.md) |
| Nixのインストール方法は？ | [tutorials/getting-started.md](./tutorials/getting-started.md) |
| パッケージの追加方法は？ | [how-to/install-and-update-packages.md](./how-to/install-and-update-packages.md#adding-new-packages) |
| ターミナルのショートカットは？ | [reference/keybindings.md](./reference/keybindings.md) |
| Neovimの使い方は？ | [reference/neovim-config.md](./reference/neovim-config.md) |
| ファイル構成を知りたい | [reference/directory-structure.md](./reference/directory-structure.md) |
| CI/CDでハマった問題を知りたい | [explanation/cicd-evolution.md](./explanation/cicd-evolution.md) |
| フォントがおかしいときは | [how-to/troubleshoot-fonts.md](./how-to/troubleshoot-fonts.md) |
| このツールはどの層で管理されてる？ | [reference/tool-management-map.md](./reference/tool-management-map.md) |
| CA の事故が起きた。どのツールが影響を受ける？ | [how-to/verify-ca-trust-stores.md](./how-to/verify-ca-trust-stores.md) |
| AUR のビルドが Nix や mise のツールを拾って失敗する | [how-to/build-aur-packages-in-chroot.md](./how-to/build-aur-packages-in-chroot.md) |
| 機械が固まって再起動した。何がメモリを使っていた？ | [how-to/investigate-resource-exhaustion.md](./how-to/investigate-resource-exhaustion.md) |

---

## 📚 External Resources / 外部リソース

### Official Documentation

- [Nix Manual](https://nixos.org/manual/nix/stable/)
- [Home Manager Manual](https://nix-community.github.io/home-manager/)
- [Nixpkgs Manual](https://nixos.org/manual/nixpkgs/stable/)

### Community Resources

- [Nix Dev](https://nix.dev/)
- [Zero to Nix](https://zero-to-nix.com/)
- [Nix Pills](https://nixos.org/guides/nix-pills/)

### Search Tools

- [NixOS Search](https://search.nixos.org/)
- [Home Manager Options](https://nix-community.github.io/home-manager/options.html)

---

## 🔗 Related

- [../README.md](../README.md) - プロジェクト概要とクイックスタート
- [../AGENTS.md](../AGENTS.md) - コーディングエージェント向けコンテキスト
