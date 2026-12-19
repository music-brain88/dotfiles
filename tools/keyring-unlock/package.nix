# keyring-unlock: gnome-keyring の login の鍵束を、端末から解除する本体 keyring-unlock-dbus(Rust、Issue #966)。
# flake.nix の overlay から callPackage され、nix/modules/shell.nix の home.packages で配る。
# 入口の fish の関数 keyring-unlock は、同じ shell.nix の home.file で配る。
# Built via overlay in flake.nix and shipped through home.packages (shell.nix), next to the fish
# function keyring-unlock that wraps it.
{ lib, rustPlatform, pkg-config, dbus }:

rustPlatform.buildRustPackage {
  pname = "keyring-unlock";
  version = "0.1.0";

  src = lib.cleanSource ./.;
  cargoLock.lockFile = ./Cargo.lock;

  # dbus クレートは libdbus に pkg-config でつなぐ / The dbus crate links libdbus through pkg-config
  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ dbus ];

  # tests/fake_service.rs は、一時ディレクトリの専用の設定で dbus-daemon を起動し、偽の Secret Service を立てる。
  # サービスの自動起動を書かない設定なので、本物の鍵束の常駐は起動されず、生きているバスにも触らない
  # tests/fake_service.rs starts dbus-daemon from a private config in a temp directory and runs a fake
  # Secret Service on it. The config activates no services, so no real keyring daemon or live bus is touched.
  nativeCheckInputs = [ dbus ];
  doCheck = true;

  meta = with lib; {
    description = "gnome-keyring の login の鍵束を、画面の入力の窓を使わずに端末から解除する";
    homepage = "https://github.com/music-brain88/dotfiles/tree/main/tools/keyring-unlock";
    license = licenses.mit;
    mainProgram = "keyring-unlock-dbus";
    platforms = platforms.linux;
  };
}
