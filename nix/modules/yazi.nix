{ config, pkgs, ... }:

{
  # yazi: 画像のプレビューが付くターミナルのファイラー。
  # nixpkgs の yazi はラッパーで、プレビューに使う道具 (ffmpeg, poppler, imagemagick,
  # fd, ripgrep, fzf, zoxide など) を PATH に足した状態で起動する。
  # 画像は kitty graphics protocol で描くので、WSL 機では画像だけ出ない (ファイラーとしては使える)。
  # yazi: a terminal file manager with image preview.
  # The nixpkgs yazi is a wrapper that starts with its preview helpers (ffmpeg, poppler,
  # imagemagick, fd, ripgrep, fzf, zoxide, ...) on PATH.
  # Images are drawn with the kitty graphics protocol, so on WSL only the images are missing
  # (it still works as a file manager).
  home.packages = [ pkgs.yazi ];

  # 設定は native の TOML をそのまま配る (Nix 式には変換しない)。
  # The config is deployed as native TOML (never converted to Nix expressions).
  xdg.configFile."yazi/yazi.toml".source = ../../.config/yazi/yazi.toml;
  xdg.configFile."yazi/keymap.toml".source = ../../.config/yazi/keymap.toml;
}
