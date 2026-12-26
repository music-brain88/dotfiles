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
  home.packages = [
    pkgs.yazi
    # swayimg: yazi から画像を開くビューア (.config/yazi/yazi.toml の opener が呼ぶ)。
    # 描画に OpenGL を使わないので、Nix のパッケージのまま NixOS でない機械でも動く。
    # imv は Nix のパッケージだと EGL のコンテキストを作れずに落ちるので採らなかった。
    # swayimg: the viewer yazi opens images with (called by the opener in .config/yazi/yazi.toml).
    # It draws without OpenGL, so the Nix package works as is on a non-NixOS machine.
    # imv was rejected: its Nix package aborts because it cannot create an EGL context here.
    pkgs.swayimg
  ];

  # 設定は native の TOML をそのまま配る (Nix 式には変換しない)。
  # The config is deployed as native TOML (never converted to Nix expressions).
  xdg.configFile."yazi/yazi.toml".source = ../../.config/yazi/yazi.toml;
  xdg.configFile."yazi/keymap.toml".source = ../../.config/yazi/keymap.toml;
}
