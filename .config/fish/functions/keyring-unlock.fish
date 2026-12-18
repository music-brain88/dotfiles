function keyring-unlock --description "Unlock the gnome-keyring login collection from a terminal, without the GUI prompt / 画面の入力の窓を使わずに端末から鍵束(login)を解除する"
  # The D-Bus calls live in keyring-unlock-dbus (tools/keyring-unlock, shipped by Nix).
  # That program reads the password from the terminal with echo off, so it never goes
  # through argv, the environment or fish history. Only flags such as --check pass here.
  # D-Bus を呼ぶ本体は keyring-unlock-dbus(tools/keyring-unlock、Nix で配る)にある。
  # パスワードは本体が端末からエコーなしで読むので、引数・環境変数・fish の履歴を通らない。
  # ここから渡すのは --check などのフラグだけ。
  if not command -q keyring-unlock-dbus
    echo "keyring-unlock: keyring-unlock-dbus が見つからない(mise run nix:switch で配備する)" >&2
    return 127
  end
  command keyring-unlock-dbus $argv
end
