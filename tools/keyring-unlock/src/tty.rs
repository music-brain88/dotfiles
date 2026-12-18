//! 端末(/dev/tty)から、エコーを止めてパスワードを 1 行読む。
//! Reads one line of password from the terminal (/dev/tty) with echo turned off.
//!
//! 標準入力からは読まない。`echo パスワード | keyring-unlock` の形を作らないためである(シェルの履歴に残る)。
//! It never reads standard input, so there is no `echo password | keyring-unlock` form that would
//! leave the password in shell history.

use std::fs::{File, OpenOptions};
use std::io::{self, Read, Write};
use std::os::fd::AsRawFd;

/// 端末の設定を、drop のときに元へ戻す / Restores the terminal settings on drop
struct RestoreOnDrop<'a> {
  tty: &'a File,
  saved: libc::termios,
}

impl Drop for RestoreOnDrop<'_> {
  fn drop(&mut self) {
    unsafe { libc::tcsetattr(self.tty.as_raw_fd(), libc::TCSANOW, &self.saved) };
  }
}

pub fn read_password(prompt: &str) -> io::Result<Vec<u8>> {
  let mut tty = OpenOptions::new()
    .read(true)
    .write(true)
    .open("/dev/tty")
    .map_err(|e| io::Error::new(e.kind(), format!("端末(/dev/tty)を開けない: {e}")))?;
  tty.write_all(prompt.as_bytes())?;
  tty.flush()?;

  let fd = tty.as_raw_fd();
  let mut term: libc::termios = unsafe { std::mem::zeroed() };
  if unsafe { libc::tcgetattr(fd, &mut term) } != 0 {
    return Err(io::Error::last_os_error());
  }
  let guard = RestoreOnDrop {
    tty: &tty,
    saved: term,
  };
  // 打った文字は出さず、Enter の改行だけを出す / Hide typed characters, but echo the newline
  term.c_lflag &= !libc::ECHO;
  term.c_lflag |= libc::ECHONL;
  if unsafe { libc::tcsetattr(fd, libc::TCSAFLUSH, &term) } != 0 {
    return Err(io::Error::last_os_error());
  }

  // 1 バイトずつ読み、改行で止める。バッファ付きの読み出しで余計な複製を作らないためである
  // Read byte by byte up to the newline, so no buffered reader keeps an extra copy
  let mut password = Vec::new();
  let mut byte = [0u8; 1];
  let mut reader = &tty;
  loop {
    match reader.read(&mut byte)? {
      0 => break,
      _ if byte[0] == b'\n' => break,
      _ => password.push(byte[0]),
    }
  }
  drop(guard);
  Ok(password)
}
