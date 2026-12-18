//! 端末(/dev/tty)から、エコーを止めてパスワードを 1 行読む。
//! Reads one line of password from the terminal (/dev/tty) with echo turned off.
//!
//! 標準入力からは読まない。`echo パスワード | keyring-unlock` の形を作らないためである(シェルの履歴に残る)。
//! It never reads standard input, so there is no `echo password | keyring-unlock` form that would
//! leave the password in shell history.

use std::fs::{File, OpenOptions};
use std::io::{self, Read, Write};
use std::os::fd::{AsRawFd, RawFd};
use std::sync::atomic::{AtomicI32, Ordering};

use keyring_unlock::InputSignal;

/// 端末の設定を、drop のときに元へ戻す。読み終えていなければ(失敗と中断)、その前に、まだ読んでいない
/// 入力を捨てる。打ちかけのパスワードを、次の読み手(シェル)に渡さないためである。
/// Restores the terminal settings on drop. Unless the line was read (so on failure or a signal), it
/// first discards unread input, so a half-typed password never reaches the next reader (the shell).
struct RestoreOnDrop<'a> {
  tty: &'a File,
  saved: libc::termios,
  /// 1 行を読み終えた。その後の先打ちは残す / The line was read; keep any typeahead after it
  line_read: bool,
}

impl Drop for RestoreOnDrop<'_> {
  fn drop(&mut self) {
    let fd = self.tty.as_raw_fd();
    if !self.line_read {
      unsafe { libc::tcflush(fd, libc::TCIFLUSH) };
    }
    unsafe { libc::tcsetattr(fd, libc::TCSANOW, &self.saved) };
  }
}

/// 入力のあいだに受けて、中断にするシグナル。扱う範囲の境界は README.md の「入力のあいだに扱うシグナル」
/// The signals that cancel the input. README.md draws the line around which signals are handled
const SIGNALS: [libc::c_int; 4] = [libc::SIGINT, libc::SIGQUIT, libc::SIGHUP, libc::SIGTERM];

/// 届いたシグナルの番号(0 は届いていない) / The signal that arrived, or 0
static CAUGHT: AtomicI32 = AtomicI32::new(0);

/// handler は番号を書くだけ(async-signal-safe) / Only stores the number (async-signal-safe)
extern "C" fn note_signal(signal: libc::c_int) {
  CAUGHT.store(signal, Ordering::SeqCst);
}

/// 入力のあいだ、`SIGNALS` を止めておく。届くのは `wait_readable` の `ppoll` の中だけなので、
/// 読み取りの合間に届いても失われない。SIGTSTP(Ctrl-Z)は無視する。エコーを止めたまま、打ちかけの入力を
/// 残してシェルに戻らないためである。drop で、マスク、シグナルの扱いの順に元へ戻す。
/// Holds `SIGNALS` during input. They are delivered only inside the `ppoll` of `wait_readable`, so
/// one arriving between reads is never lost. SIGTSTP (Ctrl-Z) is ignored, so we never return to the
/// shell with echo off and input half typed. Drop restores the mask, then the old dispositions.
struct InputSignals {
  before: libc::sigset_t,
  old: [libc::sigaction; SIGNALS.len()],
  old_suspend: libc::sigaction,
}

impl InputSignals {
  fn hold() -> InputSignals {
    CAUGHT.store(0, Ordering::SeqCst);
    unsafe {
      let mut held: InputSignals = std::mem::zeroed();
      let mut action: libc::sigaction = std::mem::zeroed();
      action.sa_sigaction = note_signal as extern "C" fn(libc::c_int) as libc::sighandler_t;
      libc::sigemptyset(&mut action.sa_mask);
      for signal in SIGNALS {
        libc::sigaddset(&mut action.sa_mask, signal);
      }
      libc::pthread_sigmask(libc::SIG_BLOCK, &action.sa_mask, &mut held.before);
      for (signal, old) in SIGNALS.iter().zip(&mut held.old) {
        libc::sigaction(*signal, &action, old);
      }
      action.sa_sigaction = libc::SIG_IGN;
      libc::sigaction(libc::SIGTSTP, &action, &mut held.old_suspend);
      held
    }
  }

  /// 入力かシグナルを待つ。シグナルなら `Interrupted` / Waits for input, or `Interrupted` on a signal
  fn wait_readable(&self, fd: RawFd) -> io::Result<()> {
    let mut poll = libc::pollfd {
      fd,
      events: libc::POLLIN,
      revents: 0,
    };
    match unsafe { libc::ppoll(&mut poll, 1, std::ptr::null(), &self.before) } {
      n if n < 0 => Err(io::Error::last_os_error()),
      _ => Ok(()),
    }
  }

  /// 元の扱いに戻してから、入力の結果を決める。読める入力が在ると、`ppoll` は保留のシグナルより
  /// 入力を先に返す。そのシグナルはマスクを戻した時に handler に届くので、ここで必ず確かめる。
  /// Restores everything, then settles the result. With input ready, `ppoll` reports it ahead of a
  /// pending signal; that signal reaches the handler once the mask is restored, so check here.
  fn finish(self, result: io::Result<()>, mut password: Vec<u8>) -> io::Result<Vec<u8>> {
    drop(self);
    match CAUGHT.load(Ordering::SeqCst) {
      0 => result.map(|()| password),
      signal => {
        keyring_unlock::wipe(&mut password);
        Err(io::Error::new(
          io::ErrorKind::Interrupted,
          InputSignal(signal),
        ))
      }
    }
  }
}

impl Drop for InputSignals {
  fn drop(&mut self) {
    unsafe {
      libc::pthread_sigmask(libc::SIG_SETMASK, &self.before, std::ptr::null_mut());
      for (signal, old) in SIGNALS.iter().zip(&self.old) {
        libc::sigaction(*signal, old, std::ptr::null_mut());
      }
      libc::sigaction(libc::SIGTSTP, &self.old_suspend, std::ptr::null_mut());
    }
  }
}

/// 案内を出して、パスワードを 1 行読む。入力中のシグナルでは死なず、端末の設定を戻してからエラーを返す。
/// そのエラーは、届いたシグナルを `InputSignal` として持つ。
/// Shows the prompt and reads one line of password. A signal during input does not kill us: the
/// terminal is restored first, then the error carries the signal as an `InputSignal`.
pub fn read_password(prompt: &str) -> io::Result<Vec<u8>> {
  let tty = OpenOptions::new()
    .read(true)
    .write(true)
    .open("/dev/tty")
    .map_err(|e| io::Error::new(e.kind(), format!("端末(/dev/tty)を開けない: {e}")))?;

  // 容量を先に取るのは、伸びるたびに古い領域が塗られずに残るのを減らすためである
  // Reserved up front so that growing the buffer leaves fewer unwiped old allocations behind
  let mut password = Vec::with_capacity(256);
  let signals = InputSignals::hold();
  let result = read_without_echo(&tty, prompt, &signals, &mut password);
  let password = signals.finish(result, password);
  if CAUGHT.load(Ordering::SeqCst) != 0 {
    // 1 行を読み終えた後に中断と分かった場合も、残りの入力を捨てる
    // Also discard the rest when the signal was only noticed after the line had been read
    unsafe { libc::tcflush(tty.as_raw_fd(), libc::TCIFLUSH) };
    // 次の文が案内と同じ行に続かないようにする / Keep the next message off the prompt's line
    let _ = (&tty).write_all(b"\n");
  }
  password
}

/// エコーを止め、案内を出し、1 行読む。返る時には、端末の設定は元に戻っている。
/// Turns echo off, shows the prompt and reads a line. The terminal is restored by the time it returns.
fn read_without_echo(
  tty: &File,
  prompt: &str,
  signals: &InputSignals,
  password: &mut Vec<u8>,
) -> io::Result<()> {
  let fd = tty.as_raw_fd();
  let mut term: libc::termios = unsafe { std::mem::zeroed() };
  if unsafe { libc::tcgetattr(fd, &mut term) } != 0 {
    return Err(io::Error::last_os_error());
  }
  let mut restore = RestoreOnDrop {
    tty,
    saved: term,
    line_read: false,
  };
  // 打った文字は出さず、Enter の改行だけを出す / Hide typed characters, but echo the newline
  term.c_lflag &= !libc::ECHO;
  term.c_lflag |= libc::ECHONL;
  if unsafe { libc::tcsetattr(fd, libc::TCSAFLUSH, &term) } != 0 {
    return Err(io::Error::last_os_error());
  }

  // 案内はエコーを止めた後に出す。案内を見てすぐ打たれた文字も、画面に出ない
  // The prompt comes after echo is off, so even input typed the moment it appears stays hidden
  let mut tty = tty;
  tty.write_all(prompt.as_bytes())?;

  // Ctrl-C は端末に溜まった入力も捨てる。ppoll の後に捨てられても、シグナルを止めたまま read で
  // 固まらないようにする(この設定は、ここで開いた /dev/tty だけに効く)
  // Ctrl-C also flushes the terminal's input. If that happens right after ppoll, a blocking read
  // would hang with the signals held. This only affects the /dev/tty opened here.
  if unsafe { libc::fcntl(fd, libc::F_SETFL, libc::O_NONBLOCK) } != 0 {
    return Err(io::Error::last_os_error());
  }
  read_secret_line(&mut || signals.wait_readable(fd), &mut tty, password)?;
  restore.line_read = true;
  Ok(())
}

/// 1 バイトずつ、`wait` で待ってから読み、改行で止める。バッファ付きの読み出しで余計な複製を作らない
/// ためである。改行の前に EOF が来たら `UnexpectedEof` を返す。`Interrupted` は待ち直さずにそのまま返す。
/// どのエラーでも、途中まで読んだ分を消してから返す(解除の呼び出しは送らない)。
/// Reads byte by byte up to the newline, calling `wait` before each, so no buffered reader keeps an
/// extra copy. EOF before the newline returns `UnexpectedEof`; `Interrupted` is returned as is, never
/// retried. Every error wipes what was read first, and no unlock call is sent.
fn read_secret_line(
  wait: &mut impl FnMut() -> io::Result<()>,
  reader: &mut impl Read,
  password: &mut Vec<u8>,
) -> io::Result<()> {
  let mut byte = [0u8; 1];
  loop {
    let error = match wait().and_then(|()| reader.read(&mut byte)) {
      Ok(0) => io::Error::new(
        io::ErrorKind::UnexpectedEof,
        "改行の前に入力が終わった(EOF)",
      ),
      Ok(_) if byte[0] == b'\n' => return Ok(()),
      Ok(_) => {
        password.push(byte[0]);
        continue;
      }
      // 待った後に入力が捨てられた。待ち直す / The input was flushed after the wait; wait again
      Err(e) if e.kind() == io::ErrorKind::WouldBlock => continue,
      Err(e) => e,
    };
    keyring_unlock::wipe(password);
    return Err(error);
  }
}

#[cfg(test)]
mod tests {
  use super::*;
  use std::os::unix::net::UnixStream;
  use std::sync::mpsc;
  use std::thread;
  use std::time::Duration;

  fn ready() -> io::Result<()> {
    Ok(())
  }

  #[test]
  fn a_line_ending_in_newline_is_returned_without_it() {
    let mut input: &[u8] = b"dummy-secret\nrest";
    let mut password = Vec::new();
    read_secret_line(&mut ready, &mut input, &mut password).unwrap();
    assert_eq!(password, b"dummy-secret");
  }

  #[test]
  fn eof_before_newline_is_an_error_and_wipes_what_was_read() {
    for data in [&b"dummy-part"[..], b""] {
      let mut input = data;
      let mut password = Vec::new();
      let err = read_secret_line(&mut ready, &mut input, &mut password).unwrap_err();
      assert_eq!(err.kind(), io::ErrorKind::UnexpectedEof);
      assert_eq!(password, vec![0; data.len()]);
    }
  }

  #[test]
  fn an_interrupted_wait_wipes_what_was_read_and_is_not_retried() {
    // 0 は、読み始める前に中断が来ている場合。中断は 1 回だけなので、待ち直す実装なら成功してしまう
    // 0 means interrupted before the first read. It happens once, so a retry would wrongly succeed
    for read_before in [0, 5] {
      let mut input: &[u8] = b"dummy-secret\n";
      let mut password = Vec::new();
      let mut waits = 0;
      let mut wait = || {
        waits += 1;
        if waits == read_before + 1 {
          return Err(io::ErrorKind::Interrupted.into());
        }
        Ok(())
      };
      let err = read_secret_line(&mut wait, &mut input, &mut password).unwrap_err();
      assert_eq!(err.kind(), io::ErrorKind::Interrupted);
      assert_eq!(password, vec![0; read_before]);
    }
  }

  #[test]
  fn input_flushed_after_the_wait_is_waited_for_again() {
    struct FlushedOnce(bool, &'static [u8]);
    impl Read for FlushedOnce {
      fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if !std::mem::replace(&mut self.0, true) {
          return Err(io::ErrorKind::WouldBlock.into());
        }
        self.1.read(buf)
      }
    }
    let mut password = Vec::new();
    let mut input = FlushedOnce(false, b"dummy-secret\n");
    read_secret_line(&mut ready, &mut input, &mut password).unwrap();
    assert_eq!(password, b"dummy-secret");
  }

  /// 端末の代わりのソケットから、本物のシグナルの仕組みを通して 1 行読む。シグナルはこのスレッドに送る。
  /// Reads a line from a socket standing in for the terminal, through the real signal handling. The
  /// signal is sent to this thread only.
  fn read_with_signal(typed: &[u8], signal: Option<libc::c_int>) -> io::Result<Vec<u8>> {
    let (reader, mut writer) = UnixStream::pair().unwrap();
    writer.write_all(typed).unwrap();
    // シグナルを取りこぼす実装でも固まらずに落ちるように、10 秒たったら改行を送る
    // If a broken implementation loses the signal, a newline after 10 s makes it fail, not hang
    let (done, wait_done) = mpsc::channel::<()>();
    let watchdog = thread::spawn(move || {
      if wait_done.recv_timeout(Duration::from_secs(10)) == Err(mpsc::RecvTimeoutError::Timeout) {
        let _ = writer.write_all(b"\n");
      }
    });
    let signals = InputSignals::hold();
    if let Some(signal) = signal {
      unsafe { libc::raise(signal) };
    }
    let mut password = Vec::new();
    let fd = reader.as_raw_fd();
    let result = read_secret_line(
      &mut || signals.wait_readable(fd),
      &mut &reader,
      &mut password,
    );
    if typed.is_empty() {
      assert!(result.is_err(), "シグナルが ppoll に届いていない");
    }
    let outcome = signals.finish(result, password);
    drop(done);
    watchdog.join().unwrap();
    outcome
  }

  // シグナルの扱いはプロセスで 1 つなので、本物のシグナルを使う検査はこの 1 本にまとめる
  // Signal handlers are process-wide, so everything using real signals lives in this one test
  #[test]
  fn a_real_signal_is_never_lost_and_the_old_handling_comes_back() {
    let actions = || {
      [
        libc::SIGINT,
        libc::SIGQUIT,
        libc::SIGHUP,
        libc::SIGTERM,
        libc::SIGTSTP,
      ]
      .map(|signal| unsafe {
        let mut now: libc::sigaction = std::mem::zeroed();
        libc::sigaction(signal, std::ptr::null(), &mut now);
        now.sa_sigaction
      })
    };
    let before = actions();
    // 本体の SIGNALS を使わずに書き並べる。1 つ外れたら、ここで落ちる
    // Spelled out rather than reusing SIGNALS, so dropping one from it fails here
    for signal in [libc::SIGINT, libc::SIGQUIT, libc::SIGHUP, libc::SIGTERM] {
      // 入力を待つ前に届いていた場合と、行が既に読める時に届いていた場合
      // Already pending before the wait, and pending while a whole line is ready to read
      for typed in [&b""[..], b"dummy-secret\n"] {
        let err = read_with_signal(typed, Some(signal)).unwrap_err();
        let caught = err
          .get_ref()
          .and_then(|inner| inner.downcast_ref::<InputSignal>())
          .map(|caught| caught.0);
        assert_eq!(caught, Some(signal), "{err}");
      }
    }
    assert_eq!(
      read_with_signal(b"dummy-secret\n", None).unwrap(),
      b"dummy-secret"
    );
    assert_eq!(actions(), before);
  }
}
