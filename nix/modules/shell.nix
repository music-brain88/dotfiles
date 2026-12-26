{ config, pkgs, lib, ... }:

{
  # Fish shell - package only, config via symlinks
  home.packages = with pkgs; [
    fish
    starship
    fishPlugins.done
    fishPlugins.forgit
    fishPlugins.z
    fishPlugins.bass
    # keyring-unlock-dbus: fish の関数 keyring-unlock の本体 (tools/keyring-unlock、Rust、flake overlay で定義、#966)
    # The binary behind the fish function keyring-unlock (tools/keyring-unlock, Rust, defined in the flake overlay, #966)
    keyring-unlock
  ];

  # Fish config symlinks (matching deploy.sh)
  home.file.".config/fish/config.fish".source = ../../.config/fish/config.fish;
  home.file.".config/fish/functions/fish_user_key_bindings.fish".source = ../../.config/fish/functions/fish_user_key_bindings.fish;
  home.file.".config/fish/functions/gpg-unlock.fish".source = ../../.config/fish/functions/gpg-unlock.fish;
  # Unlock the gnome-keyring login collection from a terminal (#966) / 端末から鍵束を解除する(#966)
  home.file.".config/fish/functions/keyring-unlock.fish".source = ../../.config/fish/functions/keyring-unlock.fish;
  # The unread mail of every /wt commander (#946) / 全部の /wt の司令塔あての未読(#946)
  home.file.".config/fish/functions/mailbox.fish".source = ../../.config/fish/functions/mailbox.fish;
  # Open yazi and cd to where it exited / yazi を開き、終了した場所へ cd する
  home.file.".config/fish/functions/y.fish".source = ../../.config/fish/functions/y.fish;
  home.file.".config/fish/completions" = {
    source = ../../.config/fish/completions;
    recursive = true;
  };

  # Starship config symlink
  xdg.configFile."starship.toml".source = ../../.config/starship/starship.toml;
}
