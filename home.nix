{ config, pkgs, lib, inputs, profile, ... }:

let
  # Tool-neutral shared skills (single source of truth, see .config/skills/, Issue #404).
  # Every directory directly under .config/skills/ is mounted to both
  # ~/.claude/skills/<name> and ~/.copilot/skills/<name>, so adding or removing a
  # shared skill needs no edit here (Issue #914).
  # Claude / Copilot 共有スキル(単一ソース。ドリフト防止 — Issue #404)。
  # .config/skills/ 直下のディレクトリを 1 本ずつ拾い、~/.claude/skills/<name> と
  # ~/.copilot/skills/<name> の両方に張る。スキルを足すときも消すときも、ここは直さない(Issue #914)。
  sharedSkillDirs = lib.filterAttrs (_name: type: type == "directory") (builtins.readDir ./.config/skills);
  mkSharedSkillFiles = prefix: lib.mapAttrs'
    (name: _type: lib.nameValuePair "${prefix}/${name}" {
      source = ./.config/skills + "/${name}";
      recursive = true;
    })
    sharedSkillDirs;
  sharedSkillFiles = mkSharedSkillFiles ".claude/skills" // mkSharedSkillFiles ".copilot/skills";
in
{
  # Home Manager needs a bit of information about you and the paths it should manage
  home.username = "archie";
  home.homeDirectory = "/home/archie";

  # This value determines the Home Manager release that your configuration is compatible with
  # You should not change this value, even if you update Home Manager
  home.stateVersion = "24.05";

  # Let Home Manager install and manage itself
  programs.home-manager.enable = true;

  # Import modular configurations
  # profile ("native" | "wsl") は flake.nix の extraSpecialArgs から渡される
  # profile ("native" | "wsl") comes from extraSpecialArgs in flake.nix
  imports = [
    ./nix/modules/base.nix
    ./nix/modules/rust-tools.nix
    ./nix/modules/shell.nix
    ./nix/modules/git.nix
    ./nix/modules/tmux.nix # 併存期間中: herdr 移行完了後に削除予定 / kept during herdr migration
    ./nix/modules/herdr.nix
    ./nix/modules/yazi.nix
    ./nix/modules/neovim.nix
    ./nix/modules/dev-tools.nix
    ./nix/modules/k8s-tools.nix
    ./nix/modules/fonts.nix
  ]
  ++ lib.optionals (profile == "native") [
    ./nix/modules/desktop.nix
    # WSL 機では kitty graphics を描画できないので native 機だけ (Issue #701)
    # Native only: WSL can't render kitty graphics (Issue #701)
    ./nix/modules/terminal-browser.nix
    # AUR のビルドを chroot にするのは native 機だけ (Issue #743)
    # Native only: AUR builds move into a chroot here first (Issue #743)
    ./nix/modules/paru.nix
    # claudia-memory の HTTP の口を常駐させるのは native 機だけ (Issue #911)
    # Native only: the resident HTTP endpoint of claudia-memory (Issue #911)
    ./nix/modules/claudia-memory.nix
    # その前段の Cloudflare Tunnel も native 機だけ (Issue #911)
    # Native only: the Cloudflare Tunnel in front of it (Issue #911)
    ./nix/modules/cloudflared.nix
    # 非公開のリポジトリの compose のサービスを常駐させるのも native 機だけ (Issue #980)
    # Native only: the template unit for compose services from a private repository (Issue #980)
    ./nix/modules/compose-service.nix
    # 資源の使用量を journal に記録する係も native 機だけ (Issue #985)
    # Native only: the recorder of resource usage in the journal (Issue #985)
    ./nix/modules/resource-recorder.nix
  ]
  ++ lib.optionals (profile == "wsl") [ ./nix/modules/wsl.nix ];

  # Environment variables
  home.sessionVariables = let caBundle = "/etc/ssl/certs/ca-certificates.crt"; in {
    EDITOR = "nvim";
    VISUAL = "nvim";
    # device-auth 系 CLI (aws sso login / gh auth login -w / gcloud auth login 等) の
    # 承認 URL を、herdr の中では terminal-browser の pane に開くラッパー。herdr 外では
    # 内部で GUI ブラウザ (xdg-open 等) にフォールバックする (Issue #523, #701)。
    # Opens device-auth approval URLs in a terminal-browser pane inside herdr; falls
    # back to the GUI browser internally outside herdr (Issue #523, #701).
    BROWSER = "${config.home.homeDirectory}/.local/bin/device_auth_browser";
    TERMINAL = "wezterm";
    # CA の信頼判断は、OS 層の ca-certificates-mozilla(pacman)が作るシステムの信頼ストア 1 本に寄せる。
    # OpenSSL を使うツール(curl / git / python / go / mise / rustup / uv)は SSL_CERT_FILE を読む。
    # 自前のルート束を同梱するランタイムは SSL_CERT_FILE を読まないので、ツール固有の変数で同じ束を指す。
    # 各変数の効果は checker ホストで実測した(Issue #738、手順は docs/how-to/verify-ca-trust-stores.md)。
    # CA trust decisions are delegated to the system trust store built by pacman's
    # ca-certificates-mozilla. OpenSSL-based tools honor SSL_CERT_FILE; runtimes that bundle
    # their own root store ignore it, so each gets a tool-specific variable pointing at the
    # same bundle. Every variable was verified against the checker hosts (Issue #738, see
    # docs/how-to/verify-ca-trust-stores.md).
    SSL_CERT_DIR = "/etc/ssl/certs";
    SSL_CERT_FILE = caBundle;
    # node(mise): 同梱の束を捨てて OpenSSL の束に置き換える(--use-system-ca は追加モードなので効かない)
    # node (mise): replace the bundled roots with OpenSSL's store (--use-system-ca only appends)
    NODE_OPTIONS = "--use-openssl-ca";
    # deno(cargo): rustls に OS の束を読ませる / deno (cargo): make rustls read the OS store
    DENO_TLS_CA_STORE = "system";
    # awscli(mise)と requests を使う Python ツール(poetry など)は同梱の certifi を読むので束のパスを渡す
    # awscli (mise) and requests-based Python tools (poetry etc.) ship certifi; hand them the bundle path
    AWS_CA_BUNDLE = caBundle;
    REQUESTS_CA_BUNDLE = caBundle;
    # gcloud(Nix): 同梱の certifi の代わりに読む束 / gcloud (Nix): bundle read instead of its vendored certifi
    CLOUDSDK_CORE_CUSTOM_CA_CERTS_FILE = caBundle;
    # GitHub Copilot CLI の既定モデル。~/.copilot/settings.json に model が無いときだけ効く
    # (優先順は --model > settings.json の model > COPILOT_MODEL。CLI 1.0.91 で実測)。
    # /model で選ぶと settings.json に書かれ、その機械ではそちらが勝つ。この既定に戻すには
    # settings.json から model の行を消す。reasoning effort には環境変数が無いので、
    # 各機械の settings.json の effortLevel で決める。
    # Default model for GitHub Copilot CLI. Only applies while ~/.copilot/settings.json has no
    # `model` key (precedence: --model > settings.json `model` > COPILOT_MODEL, measured on
    # CLI 1.0.91). Picking a model with /model writes settings.json, which then wins on that
    # machine; delete the `model` line there to fall back to this default. Reasoning effort
    # has no environment variable, so it stays in each machine's settings.json (`effortLevel`).
    COPILOT_MODEL = "gemini-4-carbon";
  };

  # XDG base directories
  xdg.enable = true;
  xdg.configHome = "${config.home.homeDirectory}/.config";
  xdg.dataHome = "${config.home.homeDirectory}/.local/share";
  xdg.cacheHome = "${config.home.homeDirectory}/.cache";

  # Manage dotfiles with Home Manager
  # Symlinks matching deploy.sh
  # The generated shared skills come first, so an entry written below (e.g. yomiyasu) wins on a name clash.
  # 生成した共有スキルを左に置くので、名前がぶつかったときは下に書いた個別の定義(yomiyasu など)が勝つ。
  home.file = sharedSkillFiles // {
    # Bash
    ".bashrc".source = ./.config/bash/bashrc;
    ".bash_profile".source = ./.config/bash/bash_profile;

    # Neovim config (keeping existing TOML-based setup)
    ".config/nvim" = {
      source = ./.config/nvim;
      recursive = true;
    };

    # Claude Code (directory-wide symlinks for skills support)
    ".claude" = {
      source = ./.config/claude;
      recursive = true;
    };
    # Make statusline-command.sh executable
    ".claude/statusline-command.sh" = {
      source = ./.config/claude/statusline-command.sh;
      executable = true;
    };

    # Tool-neutral shared skills: the ".claude/skills/<name>" entries are generated
    # by sharedSkillFiles (see the let block at the top). They are mounted on top of
    # the recursive ".claude" mount above, same pattern as statusline-command.sh.
    # 共有スキルの ".claude/skills/<name>" は先頭の let の sharedSkillFiles が生成する。
    # 上記の ".claude" recursive マウントの上に個別スキル単位で重ねて張る(statusline-command.sh と同じパターン)。
    # yomiyasu はリポジトリにコピーせず、flake input (flake.nix の inputs.yomiyasu) で上流をタグ固定で参照する。
    # 上げ方は docs/how-to/update-yomiyasu.md
    # yomiyasu is not vendored: it comes from the tag-pinned upstream flake input (inputs.yomiyasu).
    ".claude/skills/yomiyasu" = { source = "${inputs.yomiyasu}/skills/yomiyasu"; recursive = true; };

    # mise global config (tools available outside project dirs; claude is NOT here — it uses its native installer)
    # mise グローバル設定（プロジェクト外でも使うツール。claude は native installer 管理で node 経由ではない）
    # force: overwrite real files created by `mise use -g` so activation never stalls
    # force: `mise use -g` が作る実ファイルを上書きして activation の停止を防ぐ
    ".config/mise/config.toml" = {
      source = ./.config/mise/config.toml;
      force = true;
    };

    # GitHub Copilot CLI (uses ~/.copilot/)
    # NOTE: ~/.copilot/config.json (auth/trustedFolders, auto-managed) and
    # ~/.copilot/settings.json (user settings, written by /model and /settings)
    # are intentionally left unmanaged by Nix (Issue #597). The default model is
    # set through COPILOT_MODEL in home.sessionVariables above instead.
    # config.json は CLI の自動管理ファイル、settings.json は /model や /settings が
    # 書き換えるユーザー設定のため、どちらも Nix 管理外(CLI 任せ)とする。
    # 既定モデルは上の home.sessionVariables の COPILOT_MODEL で配る
    ".copilot/copilot-instructions.md".source = ./.config/copilot/copilot-instructions.md;
    # Tool-neutral shared skills: the ".copilot/skills/<name>" entries come from the
    # same sharedSkillFiles as the Claude side (Issue #404, #914). There is no recursive
    # ".copilot/skills" mount — Copilot has no skills of its own.
    # 共有スキルの ".copilot/skills/<name>" も Claude 側と同じ sharedSkillFiles が生成する(単一ソース化)。
    # ".copilot/skills" には recursive マウントが無い(Copilot 固有のスキルを持たないため)。
    # Claude 側と同じく、タグ固定の上流 (inputs.yomiyasu) を参照する
    # Same tag-pinned upstream as ".claude/skills/yomiyasu" above
    ".copilot/skills/yomiyasu" = { source = "${inputs.yomiyasu}/skills/yomiyasu"; recursive = true; };
    # Global copilot-instructions for GitHub Copilot (VS Code, etc.)
    ".github/copilot-instructions.md".source = ./.config/copilot/copilot-instructions.md;

    # GUI 系 (hypr / waybar / alacritty / wofi / mako / mpd / ncmpcpp / fontconfig /
    # systemd user units) は nix/modules/desktop.nix へ移動 (native profile のみ)
    # GUI configs moved to nix/modules/desktop.nix (native profile only)
  };
}
