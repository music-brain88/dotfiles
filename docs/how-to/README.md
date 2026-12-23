# How-to Guides / ハウツーガイド

ハウツーガイドは作業向けの文書で、すでに基本を理解している人が特定の目的を達成するためのものです。

- [install-and-update-packages.md](./install-and-update-packages.md) — パッケージの追加・更新・ロールバック
- [customize-your-fork.md](./customize-your-fork.md) — フォークして自分用にカスタマイズする
- [troubleshoot-nix.md](./troubleshoot-nix.md) — Nix関連のトラブルシューティング
- [run-with-docker.md](./run-with-docker.md) — Dockerでの動作確認
- [customize-keybindings.md](./customize-keybindings.md) — キーバインドの追加・変更
- [daily-workflow-commands.md](./daily-workflow-commands.md) — 日常的によく使うコマンド集
- [troubleshoot-fonts.md](./troubleshoot-fonts.md) — フォント関連のトラブルシューティング
- [manage-gpg-keys.md](./manage-gpg-keys.md) — GPG鍵の複数端末運用(新端末セットアップ・SSH 認証の一元化・期限延長)
- [install-unmanaged-tools.md](./install-unmanaged-tools.md) — Nix管理外ツールの導入(Claude Code・OS層・化石の掃除)
- [sync-atuin-history-across-machines.md](./sync-atuin-history-across-machines.md) — atuin の履歴を複数端末で同期する(register・同じ鍵での login)
- [send-mail-across-machines.md](./send-mail-across-machines.md) — 別の機械の司令塔に連絡する(本文は vault、呼び鈴は `atuin kv`)
- [verify-ca-trust-stores.md](./verify-ca-trust-stores.md) — CA の事故のときに各 TLS クライアントが問題のチェーンを拒否するか確かめる
- [build-aur-packages-in-chroot.md](./build-aur-packages-in-chroot.md) — paru が AUR のパッケージを devtools の chroot でビルドするように設定する
- [update-yomiyasu.md](./update-yomiyasu.md) — flake input でタグを固定して参照している yomiyasu スキルのバージョンを上げ、読み替えを見直す
- [investigate-resource-exhaustion.md](./investigate-resource-exhaustion.md) — 機械が固まって再起動した後に、資源の記録 (`resource-recorder`) から原因のプロセスを調べる
