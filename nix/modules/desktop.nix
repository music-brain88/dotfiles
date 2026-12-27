{ config, pkgs, ... }:

{
  # ネイティブ Arch (Hyprland) 専用の GUI 設定群。WSL profile では import されない。
  # GUI configs for native Arch (Hyprland) only; not imported by the WSL profile.
  home.file = {
    # Hyprland config
    ".config/hypr" = {
      source = ../../.config/hypr;
      recursive = true;
    };

    # systemd user units (Hyprland session target)
    ".config/systemd/user" = {
      source = ../../.config/systemd/user;
      recursive = true;
    };

    # Waybar config
    ".config/waybar" = {
      source = ../../.config/waybar;
      recursive = true;
    };

    # Alacritty config (併存期間中のフォールバック。WSL では Windows 側 Alacritty に配布する。nix/modules/wsl.nix 参照)
    # Alacritty config (fallback during the WezTerm migration; on WSL this is deployed to the Windows side, see nix/modules/wsl.nix)
    ".config/alacritty" = {
      source = ../../.config/alacritty;
      recursive = true;
    };

    # WezTerm config (native Arch のメインターミナル。wezterm.lua は両マシン共通の真実、Windows 側は wsl.nix が配布)
    # WezTerm config (primary terminal on native Arch; wezterm.lua is the single source of truth shared with Windows, distributed there by wsl.nix)
    ".config/wezterm" = {
      source = ../../.config/wezterm;
      recursive = true;
    };

    # Wofi config
    ".config/wofi" = {
      source = ../../.config/wofi;
      recursive = true;
    };

    # GTK3 のスタイルの上書き(CSD の影の余白を消す。gtk.css だけを配り、settings.ini などは機械ごとのまま)
    # GTK3 style override (drops the CSD shadow margin); only gtk.css is deployed, settings.ini etc. stay per machine
    ".config/gtk-3.0/gtk.css".source = ../../.config/gtk-3.0/gtk.css;

    # Mako config
    ".config/mako" = {
      source = ../../.config/mako;
      recursive = true;
    };

    # MPD config
    ".config/mpd" = {
      source = ../../.config/mpd;
      recursive = true;
    };

    # ncmpcpp config
    ".config/ncmpcpp" = {
      source = ../../.config/ncmpcpp;
      recursive = true;
    };

    # fontconfig
    ".config/fontconfig" = {
      source = ../../.config/fontconfig;
      recursive = true;
    };

    # 壁紙 (Issue #840)。tools/wallpaper/ の SVG から Nix が描いた PNG を固定パスに置く。
    # .config/hypr/hyprpaper.conf はストアのパスではなくこの固定パスを指す。
    # Wallpaper (Issue #840): the PNG Nix renders from tools/wallpaper/ is placed at a fixed path,
    # which .config/hypr/hyprpaper.conf points to instead of a store path.
    ".local/share/wallpapers/mocha_arch.png".source = "${pkgs.mocha-arch-wallpaper}/mocha_arch.png";
  };

  # 配備の後に、動いている Hyprland へ設定を読み直させる。
  # ~/.config/hypr の中身は Nix ストアへの symlink で、配備はその向き先を差し替える。
  # Hyprland はこの差し替えを設定の変更として拾わないので、読み直さないと
  # キーバインドや窓のルールが古いまま残る (Issue #995)。
  # Hyprland が動いていないとき (TTY や CI) と、読み直しに失敗したときは、配備を止めない。
  # hyprctl は OS 層 (pacman) の Hyprland のものを使う。
  # Make the running Hyprland re-read its config after activation.
  # ~/.config/hypr holds symlinks into the Nix store, and activation swaps their targets.
  # Hyprland does not pick that swap up as a config change, so without a reload the old
  # keybinds and window rules stay live (Issue #995).
  # Activation never fails here: not when Hyprland is not running (TTY, CI), nor when the
  # reload itself fails. hyprctl is the one from the OS layer (pacman) Hyprland.
  home.activation.reloadHyprland = config.lib.dag.entryAfter [ "linkGeneration" ] ''
    # activation の PATH は Nix ストアの道具だけなので、OS 層の置き場を足して hyprctl を探す。
    # The activation PATH only holds Nix store tools, so add the OS-layer directories to find hyprctl.
    hypr_ctl="$(PATH="$PATH:/usr/local/bin:/usr/bin" command -v hyprctl || true)"
    if [[ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" && -n "$hypr_ctl" ]]; then
      run "$hypr_ctl" reload >/dev/null || warnEcho "hyprctl reload failed; run it by hand to apply the new Hyprland config"
    fi
    unset hypr_ctl
  '';
}
