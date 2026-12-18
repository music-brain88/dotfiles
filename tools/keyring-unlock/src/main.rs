//! keyring-unlock-dbus: fish の関数 keyring-unlock から呼ばれる本体(Issue #966)。
//! keyring-unlock-dbus: the binary behind the fish function keyring-unlock (Issue #966).
//!
//! 使い方 / Usage:
//!   keyring-unlock-dbus           ロックされていれば、端末からパスワードを読んで解除する
//!                                 Unlock, reading the password from the terminal if locked
//!   keyring-unlock-dbus --check   パスワードを聞かずに Locked を読む。ロックされていれば 1 で終わる
//!                                 Read Locked without asking; exit 1 when locked

mod tty;

use std::io;
use std::process::ExitCode;

use dbus::channel::{BusType, Channel};
use keyring_unlock::{run, Mode, DEFAULT_WARN_AFTER, EXIT_ERROR, EXIT_UNLOCKED};

const USAGE: &str = "使い方: keyring-unlock [--check]\n\
  (引数なし)  ロックされていれば、端末からパスワードを読んで login の鍵束を解除する\n\
  --check     パスワードを聞かずに Locked を読む。ロックされていれば終了コード 1\n\
  終了コード: 0 解除されている / 1 ロックされている・解除できなかった / 2 失敗 / 3 内部の口が無い / 130 入力中に Ctrl-C で止めた / 131 入力中に Ctrl-\\ で止めた\n\
  注意: --check を短い間隔で繰り返し呼ばない。外側を timeout で包まない(鍵束の常駐の既知の不具合)";

/// このプロセスを core dump の対象から外す。どう落ちても、メモリの中のパスワードがファイルに残らない。
/// Excludes this process from core dumps, so however it dies, no password in memory reaches a file.
fn refuse_core_dumps() -> io::Result<()> {
  let off: libc::c_ulong = 0;
  if unsafe { libc::prctl(libc::PR_SET_DUMPABLE, off, off, off, off) } != 0 {
    return Err(io::Error::last_os_error());
  }
  Ok(())
}

fn main() -> ExitCode {
  // 守りが無いまま、パスワードを読まない / Never go on to read a password without this protection
  if let Err(e) = refuse_core_dumps() {
    eprintln!("keyring-unlock: core dump の対象から外せないので、止まる: {e}");
    return ExitCode::from(EXIT_ERROR);
  }
  let args: Vec<String> = std::env::args().skip(1).collect();
  let mode = match args
    .iter()
    .map(String::as_str)
    .collect::<Vec<_>>()
    .as_slice()
  {
    [] => Mode::Unlock,
    ["--check"] => Mode::Check,
    ["-h"] | ["--help"] => {
      println!("{USAGE}");
      return ExitCode::from(EXIT_UNLOCKED);
    }
    _ => {
      eprintln!("{USAGE}");
      return ExitCode::from(EXIT_ERROR);
    }
  };

  // 1 回の起動で接続は 1 本だけ。run が返ってから(最後の返事を受け取った後で)drop して閉じる
  // One connection per run. It is dropped, and closed, only after run returns with every reply in.
  let channel = match Channel::get_private(BusType::Session) {
    Ok(c) => c,
    Err(e) => {
      eprintln!(
        "keyring-unlock: セッションバスにつながらない: {}",
        e.message().unwrap_or("")
      );
      return ExitCode::from(EXIT_ERROR);
    }
  };
  let mut read_password = || tty::read_password("login の鍵束のパスワード: ");
  let code = run(
    &channel,
    mode,
    &mut read_password,
    &mut io::stdout(),
    &mut io::stderr(),
    DEFAULT_WARN_AFTER,
  );
  drop(channel);
  ExitCode::from(code)
}

#[cfg(test)]
mod tests {
  use super::*;

  #[test]
  fn core_dumps_are_refused() {
    refuse_core_dumps().unwrap();
    assert_eq!(unsafe { libc::prctl(libc::PR_GET_DUMPABLE) }, 0);
  }
}
