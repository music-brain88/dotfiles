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

  let password = read_secret_line(&mut &tty);
  drop(guard);
  password
}

/// 1 バイトずつ読み、改行で止める。バッファ付きの読み出しで余計な複製を作らないためである。
/// 改行の前に EOF が来たら、途中まで読んだ分を消してから `UnexpectedEof` を返す(解除の呼び出しは送らない)。
/// 容量を先に取るのは、伸びるたびに古い領域が塗られずに残るのを減らすためである。
/// Reads byte by byte up to the newline, so no buffered reader keeps an extra copy. EOF before the
/// newline wipes what was read and returns `UnexpectedEof`, so no unlock call is sent. The capacity
/// is reserved up front so that growing the buffer leaves fewer unwiped old allocations behind.
fn read_secret_line(reader: &mut impl Read) -> io::Result<Vec<u8>> {
  let mut password = Vec::with_capacity(256);
  let mut byte = [0u8; 1];
  loop {
    let n = match reader.read(&mut byte) {
      Ok(n) => n,
      Err(e) => {
        keyring_unlock::wipe(&mut password);
        return Err(e);
      }
    };
    match n {
      0 => {
        keyring_unlock::wipe(&mut password);
        return Err(io::Error::new(
          io::ErrorKind::UnexpectedEof,
          "改行の前に入力が終わった(EOF)",
        ));
      }
      _ if byte[0] == b'\n' => return Ok(password),
      _ => password.push(byte[0]),
    }
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  #[test]
  fn a_line_ending_in_newline_is_returned_without_it() {
    let mut input: &[u8] = b"dummy-secret\nrest";
    assert_eq!(read_secret_line(&mut input).unwrap(), b"dummy-secret");
  }

  #[test]
  fn eof_before_newline_is_an_error_not_a_short_password() {
    let mut input: &[u8] = b"dummy-part";
    let err = read_secret_line(&mut input).unwrap_err();
    assert_eq!(err.kind(), io::ErrorKind::UnexpectedEof);
    let mut empty: &[u8] = b"";
    assert_eq!(
      read_secret_line(&mut empty).unwrap_err().kind(),
      io::ErrorKind::UnexpectedEof
    );
  }
}
