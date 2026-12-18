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

/// SIGINT の handler。何もしない。入れておくことで、Ctrl-C がプロセスを終わらせずに `read` を
/// `Interrupted` で戻す。 / The SIGINT handler does nothing: being installed is what turns Ctrl-C from
/// killing the process into `read` returning `Interrupted`.
extern "C" fn ignore_sigint(_signal: libc::c_int) {}

/// SIGINT の handler を入れ、drop のときに元の扱いへ戻す / Installs the SIGINT handler, restoring the old one on drop
struct CatchSigint {
  old: libc::sigaction,
}

impl CatchSigint {
  fn new() -> io::Result<CatchSigint> {
    unsafe {
      let mut action: libc::sigaction = std::mem::zeroed();
      let mut old: libc::sigaction = std::mem::zeroed();
      action.sa_sigaction = ignore_sigint as extern "C" fn(libc::c_int) as libc::sighandler_t;
      libc::sigemptyset(&mut action.sa_mask);
      // SA_RESTART を付けない。付けると、カーネルが read を黙って続けてしまう
      // No SA_RESTART: with it the kernel would silently resume the read
      action.sa_flags = 0;
      if libc::sigaction(libc::SIGINT, &action, &mut old) != 0 {
        return Err(io::Error::last_os_error());
      }
      Ok(CatchSigint { old })
    }
  }
}

impl Drop for CatchSigint {
  fn drop(&mut self) {
    unsafe { libc::sigaction(libc::SIGINT, &self.old, std::ptr::null_mut()) };
  }
}

/// 案内を出して、パスワードを 1 行読む。Ctrl-C は `Interrupted` のエラーになる。
/// Shows the prompt and reads one line of password. Ctrl-C becomes an `Interrupted` error.
pub fn read_password(prompt: &str) -> io::Result<Vec<u8>> {
  let tty = OpenOptions::new()
    .read(true)
    .write(true)
    .open("/dev/tty")
    .map_err(|e| io::Error::new(e.kind(), format!("端末(/dev/tty)を開けない: {e}")))?;

  let fd = tty.as_raw_fd();
  let mut term: libc::termios = unsafe { std::mem::zeroed() };
  if unsafe { libc::tcgetattr(fd, &mut term) } != 0 {
    return Err(io::Error::last_os_error());
  }
  // drop は宣言の逆の順に走る。端末の設定を戻し終えるまで、SIGINT で死なないようにする
  // Drops run in reverse order, so SIGINT cannot kill us until the terminal is restored
  let _sigint = CatchSigint::new()?;
  let _restore = RestoreOnDrop {
    tty: &tty,
    saved: term,
  };
  // 打った文字は出さず、Enter の改行だけを出す / Hide typed characters, but echo the newline
  term.c_lflag &= !libc::ECHO;
  term.c_lflag |= libc::ECHONL;
  if unsafe { libc::tcsetattr(fd, libc::TCSAFLUSH, &term) } != 0 {
    return Err(io::Error::last_os_error());
  }

  // 案内はエコーを止めた後に出す。案内を見てすぐ打たれた文字も、画面に出ない
  // The prompt comes after echo is off, so even input typed the moment it appears stays hidden
  (&tty).write_all(prompt.as_bytes())?;

  // 容量を先に取るのは、伸びるたびに古い領域が塗られずに残るのを減らすためである
  // Reserved up front so that growing the buffer leaves fewer unwiped old allocations behind
  let mut password = Vec::with_capacity(256);
  let result = read_secret_line(&mut &tty, &mut password);
  if matches!(&result, Err(e) if e.kind() == io::ErrorKind::Interrupted) {
    // 次の文が案内と同じ行に続かないようにする / Keep the next message off the prompt's line
    let _ = (&tty).write_all(b"\n");
  }
  result.map(|()| password)
}

/// 1 バイトずつ読み、改行で止める。バッファ付きの読み出しで余計な複製を作らないためである。
/// 改行の前に EOF が来たら `UnexpectedEof` を返す。`Interrupted`(Ctrl-C)は読み直さずにそのまま返す。
/// どのエラーでも、途中まで読んだ分を消してから返す(解除の呼び出しは送らない)。
/// Reads byte by byte up to the newline, so no buffered reader keeps an extra copy. EOF before the
/// newline returns `UnexpectedEof`; `Interrupted` (Ctrl-C) is returned as is, never retried. Every
/// error wipes what was read first, and no unlock call is sent.
fn read_secret_line(reader: &mut impl Read, password: &mut Vec<u8>) -> io::Result<()> {
  let mut byte = [0u8; 1];
  loop {
    let error = match reader.read(&mut byte) {
      Ok(0) => io::Error::new(
        io::ErrorKind::UnexpectedEof,
        "改行の前に入力が終わった(EOF)",
      ),
      Ok(_) if byte[0] == b'\n' => return Ok(()),
      Ok(_) => {
        password.push(byte[0]);
        continue;
      }
      Err(e) => e,
    };
    keyring_unlock::wipe(password);
    return Err(error);
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  /// 中身を出し切った後に、Ctrl-C と同じ `Interrupted` を 1 回返し、その後は改行を返す読み手。
  /// 黙って読み直す実装なら、改行まで読んで成功してしまう。
  /// Yields its bytes, then `Interrupted` once (as Ctrl-C does), then a newline, so an
  /// implementation that silently retried would wrongly succeed.
  struct InterruptedAfter {
    data: &'static [u8],
    interrupted: bool,
  }

  impl Read for InterruptedAfter {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
      if !self.data.is_empty() {
        return self.data.read(buf);
      }
      if !self.interrupted {
        self.interrupted = true;
        return Err(io::ErrorKind::Interrupted.into());
      }
      buf[0] = b'\n';
      Ok(1)
    }
  }

  #[test]
  fn a_line_ending_in_newline_is_returned_without_it() {
    let mut input: &[u8] = b"dummy-secret\nrest";
    let mut password = Vec::new();
    read_secret_line(&mut input, &mut password).unwrap();
    assert_eq!(password, b"dummy-secret");
  }

  #[test]
  fn eof_before_newline_is_an_error_and_wipes_what_was_read() {
    for data in [&b"dummy-part"[..], b""] {
      let mut input = data;
      let mut password = Vec::new();
      let err = read_secret_line(&mut input, &mut password).unwrap_err();
      assert_eq!(err.kind(), io::ErrorKind::UnexpectedEof);
      assert_eq!(password, vec![0; data.len()]);
    }
  }

  #[test]
  fn interrupted_is_returned_without_retrying_and_wipes_what_was_read() {
    let data = b"dummy-part";
    let mut input = InterruptedAfter {
      data,
      interrupted: false,
    };
    let mut password = Vec::new();
    let err = read_secret_line(&mut input, &mut password).unwrap_err();
    assert_eq!(err.kind(), io::ErrorKind::Interrupted);
    assert_eq!(password, vec![0; data.len()]);
  }
}
