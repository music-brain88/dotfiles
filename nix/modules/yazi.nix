{ config, pkgs, ... }:

{
  # yazi: 画像のプレビューが付くターミナルのファイラー。
  # nixpkgs の yazi はラッパーで、プレビューに使う道具 (ffmpeg, poppler, imagemagick,
  # fd, ripgrep, fzf, zoxide など) を PATH に足した状態で起動する。
  # 画像の描き方は、yazi が端末に合わせて選ぶ (WezTerm では Inline images protocol、herdr の pane では
  # kitty graphics protocol)。画像が出るかどうかは、端末とマルチプレクサとその版で決まる。
  # WSL 機での画像の表示は確かめていない (画像が出なくても、ファイラーとしては使える)。
  # yazi: a terminal file manager with image preview.
  # The nixpkgs yazi is a wrapper that starts with its preview helpers (ffmpeg, poppler,
  # imagemagick, fd, ripgrep, fzf, zoxide, ...) on PATH.
  # yazi picks the image protocol to match the terminal (the Inline images protocol in WezTerm, the
  # kitty graphics protocol in a herdr pane). Whether images show depends on the terminal, the
  # multiplexer and their versions. Image display on WSL is unverified (without images it still
  # works as a file manager).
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
