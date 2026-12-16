//! HTTP の待ち受け。1 つの接続で 1 つの要求だけを受け、必ず閉じる。ヘッダーの解釈は httparse に任せ、
//! 何を受け付けてどう答えるかは `endpoint` が決める。ここが受け持つのは、接続と時間と量の管理である。
//! keep-alive・chunked・SSE は扱わない。これらが要るようになったら、ここを広げずに HTTP サーバーの
//! クレートに替える。
//!
//! The HTTP listener: one request per connection, then always close. httparse parses the head and `endpoint`
//! decides what is accepted and how to answer; this module only manages connections, time and size.
//! No keep-alive, chunked bodies or SSE: should those be needed, switch to an HTTP server crate rather than
//! growing this module.

use std::io::{self, ErrorKind, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::panic::{self, AssertUnwindSafe};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use crate::endpoint::{Endpoint, Head, Reply, MAX_BODY_BYTES};
use crate::mcp::Context;
use crate::store::Store;

const MAX_HEADERS: usize = 64;
/// accept に失敗したとき、次に試すまで待つ時間。 / How long to wait before retrying a failed accept.
const ACCEPT_RETRY: Duration = Duration::from_millis(100);
/// 断った後、相手がまだ送ってくる本文を読み捨てる上限。 / Bounds on discarding what a refused client still sends.
const DRAIN_TIME: Duration = Duration::from_secs(1);
const DRAIN_BYTES: usize = 1024 * 1024;

#[derive(Debug, Clone, Copy)]
pub struct Limits {
  /// ヘッダーの大きさ。 / Size of the request head.
  pub head_bytes: usize,
  /// 要求を読み終えるまでの時間。read 1 回ごとではなく、要求全体に効く。
  /// Time to finish reading the request: the whole of it, not each read.
  pub read: Duration,
  /// 返事を書き終えるまでの時間。 / Time to finish writing the reply.
  pub write: Duration,
  /// 同時に処理する接続の数。 / Connections handled at once.
  pub connections: usize,
}

impl Default for Limits {
  fn default() -> Limits {
    Limits {
      head_bytes: 16 * 1024,
      read: Duration::from_secs(10),
      write: Duration::from_secs(10),
      connections: 8,
    }
  }
}

pub struct Server<'a> {
  pub endpoint: &'a Endpoint,
  pub store: &'a (dyn Store + Sync),
  pub today: &'a (dyn Fn() -> String + Sync),
  /// ログの 1 行を受け取る。ツールの呼び出しは `call …`、HTTP の段で断った要求は `http …` の形で渡す。
  /// Receives one log line: `call …` for a tool call, `http …` for a request refused at the HTTP stage.
  pub log: &'a (dyn Fn(&str) + Sync),
  pub limits: Limits,
}

/// 使っている接続の枠。捨てられると必ず枠を戻すので、途中の切断でも panic でも、数がずれない。
/// A connection slot in use. Dropping it always gives the slot back, so neither a broken connection nor a panic
/// can leave the count off.
struct Slot<'a>(&'a AtomicUsize);

impl<'a> Slot<'a> {
  fn take(busy: &'a AtomicUsize, limit: usize) -> Option<Slot<'a>> {
    busy
      .fetch_update(Ordering::AcqRel, Ordering::Acquire, |n| {
        (n < limit).then_some(n + 1)
      })
      .ok()
      .map(|_| Slot(busy))
  }
}

impl Drop for Slot<'_> {
  fn drop(&mut self) {
    self.0.fetch_sub(1, Ordering::AcqRel);
  }
}

impl Server<'_> {
  /// 待ち受けを続ける。戻らない。 / Serves forever.
  pub fn run(&self, listener: &TcpListener) -> ! {
    self.run_with(|| listener.accept().map(|(stream, _)| stream))
  }

  /// `accept` を外から渡せる形の `run`。accept の失敗をテストで起こすためである。
  /// `run` with `accept` injected, so that tests can make it fail.
  pub fn run_with(&self, mut accept: impl FnMut() -> io::Result<TcpStream>) -> ! {
    let busy = AtomicUsize::new(0);
    thread::scope(|scope| {
      let mut failing = false;
      loop {
        let stream = match accept() {
          Ok(stream) => stream,
          Err(e) => {
            // 記述子の枯渇などでは、すぐに試し直しても同じ失敗が続く。空回りしないように待つ。続けて失敗している
            // 間は、最初の 1 回だけをログに出す。
            // With descriptors exhausted, for one, an immediate retry fails the same way; wait instead of
            // spinning, and log only the first failure of a row.
            if !failing {
              (self.log)(&format!("http accept=failed error={:?}", e.kind()));
            }
            failing = true;
            thread::sleep(ACCEPT_RETRY);
            continue;
          }
        };
        failing = false;
        let Some(slot) = Slot::take(&busy, self.limits.connections) else {
          self.turn_away(stream);
          continue;
        };
        // スレッドを作れなかったときは、クロージャごと捨てられて、接続は閉じ、枠も戻る。
        // If the thread cannot be created, the closure is dropped: the connection closes and the slot returns.
        let spawned = thread::Builder::new().spawn_scoped(scope, move || {
          let _slot = slot;
          self.serve(stream);
        });
        if let Err(e) = spawned {
          (self.log)(&format!("http spawn=failed error={:?}", e.kind()));
        }
      }
    })
  }

  /// 枠がいっぱいのときに断る。待ち受けのスレッドで行うので、決して待たない。既に届いている分だけを、受け付ける
  /// 要求の最大の大きさまで読み捨てる。理由は `drain` と同じである。断った後に届くデータは待たないので、503 が
  /// 届かず、相手には接続の切断に見えることがある。待つには場所 (スレッドか接続の表) が要り、枠を使い切った
  /// ときに仕事を増やすことになる。
  /// Refuses when every slot is taken. This runs on the accepting thread, so it never waits: it discards only what
  /// has already arrived, up to the largest request accepted, for the reason given at `drain`. Data arriving after
  /// the refusal is not waited for, so the 503 may be lost and the client may see a dropped connection. Waiting
  /// would take somewhere to wait (a thread, a table of connections): more work just when the slots are used up.
  fn turn_away(&self, mut stream: TcpStream) {
    let reply = Reply::refuse(503, "busy");
    self.log_refusal(&reply);
    if stream.set_nonblocking(true).is_err() {
      return;
    }
    let limit = self.limits.head_bytes + MAX_BODY_BYTES;
    discard_arrived(&mut stream, limit);
    let _ = stream.write(&encode(&reply));
    if stream.shutdown(Shutdown::Write).is_ok() {
      discard_arrived(&mut stream, limit);
    }
  }

  fn serve(&self, mut stream: TcpStream) {
    let deadline = Instant::now() + self.limits.read;
    let mut unread = true;
    let reply = match self.receive(&mut stream, deadline) {
      Ok(Some(body)) => {
        unread = false;
        self.answer(&body)
      }
      Ok(None) => return,
      Err(refusal) => refusal,
    };
    self.log_refusal(&reply);
    let sent = write_by(
      &mut stream,
      &encode(&reply),
      Instant::now() + self.limits.write,
    );
    if sent.is_ok() && unread {
      drain(&mut stream);
    }
  }

  /// 1 つの要求を読み、本文を返す。相手が途中で去ったら None、断るなら返事を返す。
  /// トークンなどの検査 (`admit`) が通るまで、本文は読み進めない。
  /// Reads one request and returns its body; None if the client left midway, or the refusal to send.
  /// The body is not read until the checks in `admit`, the token among them, have passed.
  fn receive(&self, stream: &mut TcpStream, deadline: Instant) -> Result<Option<Vec<u8>>, Reply> {
    let mut received = Vec::new();
    let head = loop {
      let start = received.len();
      if !read_some(stream, &mut received, deadline)? {
        return Ok(None);
      }
      // ヘッダーの終わりは必ず改行なので、改行が届いたときだけ解釈する。1 バイトずつ送られても仕事が増えない。
      // A head always ends in a newline, so parse only when one arrives; byte-by-byte senders add no work.
      if received[start..].contains(&b'\n') {
        if let Some((head, used)) = parse_head(&received)? {
          if used > self.limits.head_bytes {
            return Err(Reply::refuse(431, "head-too-large"));
          }
          received.drain(..used);
          break head;
        }
      }
      if received.len() >= self.limits.head_bytes {
        return Err(Reply::refuse(431, "head-too-large"));
      }
    };
    self.endpoint.admit(&head)?;
    let length = self.endpoint.body_length(&head)?;
    if received.len() < length && head.expects_continue() {
      let _ = write_by(stream, b"HTTP/1.1 100 Continue\r\n\r\n", deadline);
    }
    while received.len() < length {
      if !read_some(stream, &mut received, deadline)? {
        return Ok(None);
      }
    }
    received.truncate(length);
    Ok(Some(received))
  }

  /// 本文を処理する。処理が panic しても、500 を返して次の接続に進む。記憶のロック (flock) は、巻き戻しで
  /// ファイルが閉じるときに外れる。メモリの上に壊れうる状態は持たないので、続けてよい。
  /// Handles the body. A panic turns into a 500 and the server moves on: the memory lock (flock) is released when
  /// unwinding closes its file, and no state that could be left broken is kept in memory.
  fn answer(&self, body: &[u8]) -> Reply {
    let answered = panic::catch_unwind(AssertUnwindSafe(|| {
      let ctx = Context {
        store: self.store,
        today: self.today,
        log: &|line| (self.log)(&format!("call {line}")),
      };
      self.endpoint.answer(&ctx, body)
    }));
    answered.unwrap_or_else(|_| Reply::refuse(500, "panic"))
  }

  fn log_refusal(&self, reply: &Reply) {
    if let Some(reason) = reply.refused {
      let status = reply.status;
      (self.log)(&format!(
        "http result=refused status={status} reason={reason}"
      ));
    }
  }
}

/// ヘッダーを解釈する。まだ途中なら None。終わっていれば、使ったバイト数も返す。
/// Parses the head: None while incomplete, otherwise the head and the number of bytes it took.
fn parse_head(received: &[u8]) -> Result<Option<(Head, usize)>, Reply> {
  let mut headers = [httparse::EMPTY_HEADER; MAX_HEADERS];
  let mut request = httparse::Request::new(&mut headers);
  match request.parse(received) {
    Ok(httparse::Status::Partial) => Ok(None),
    Ok(httparse::Status::Complete(used)) => {
      let head = Head {
        method: request.method.unwrap_or("").to_string(),
        target: request.path.unwrap_or("").to_string(),
        headers: request
          .headers
          .iter()
          .map(|h| (h.name.to_string(), h.value.to_vec()))
          .collect(),
      };
      Ok(Some((head, used)))
    }
    Err(httparse::Error::TooManyHeaders) => Err(Reply::refuse(431, "head-too-large")),
    Err(_) => Err(Reply::refuse(400, "malformed")),
  }
}

/// 届いた分を足す。相手が閉じたか切れたら false。期限を過ぎたら 408 にする。
/// Appends what has arrived; false once the peer has closed or broken off, 408 once the deadline has passed.
fn read_some(
  stream: &mut TcpStream,
  received: &mut Vec<u8>,
  deadline: Instant,
) -> Result<bool, Reply> {
  let mut chunk = [0; 8192];
  match read_by(stream, &mut chunk, deadline) {
    Ok(n) => {
      received.extend_from_slice(&chunk[..n]);
      Ok(n > 0)
    }
    Err(e) if e.kind() == ErrorKind::TimedOut => Err(Reply::refuse(408, "timeout")),
    Err(_) => Ok(false),
  }
}

/// 期限までの残り時間。過ぎていたら TimedOut。 / Time left until the deadline, or TimedOut once it has passed.
fn remaining(deadline: Instant) -> io::Result<Duration> {
  match deadline.saturating_duration_since(Instant::now()) {
    Duration::ZERO => Err(ErrorKind::TimedOut.into()),
    left => Ok(left),
  }
}

fn is_retryable(e: &io::Error) -> bool {
  // ソケットの時間切れは WouldBlock で返る。期限を過ぎたかどうかは `remaining` が決める。
  // A socket timeout surfaces as WouldBlock; whether the deadline has passed is for `remaining` to say.
  matches!(
    e.kind(),
    ErrorKind::WouldBlock | ErrorKind::TimedOut | ErrorKind::Interrupted
  )
}

/// 1 回読む。待つのは期限まで。read のたびに残り時間を設定し直すので、少しずつ送っても期限は延びない。
/// Reads once, waiting no later than the deadline. The time left is set anew before each read, so trickling
/// bytes does not push the deadline back.
fn read_by(stream: &mut TcpStream, chunk: &mut [u8], deadline: Instant) -> io::Result<usize> {
  loop {
    stream.set_read_timeout(Some(remaining(deadline)?))?;
    match stream.read(chunk) {
      Err(e) if is_retryable(&e) => continue,
      other => return other,
    }
  }
}

/// 全部を書く。期限までに書き終わらなければ、途中でやめる。
/// Writes everything, giving up if the deadline passes first.
fn write_by(stream: &mut TcpStream, mut bytes: &[u8], deadline: Instant) -> io::Result<()> {
  while !bytes.is_empty() {
    stream.set_write_timeout(Some(remaining(deadline)?))?;
    match stream.write(bytes) {
      Ok(0) => return Err(ErrorKind::WriteZero.into()),
      Ok(n) => bytes = &bytes[n..],
      Err(e) if is_retryable(&e) => continue,
      Err(e) => return Err(e),
    }
  }
  Ok(())
}

/// 断った相手がまだ送ってくるものを、中身を見ずに読み捨てる。受け取っていないデータを残して閉じると、カーネルが
/// 接続を打ち切り (RST)、先に送った返事が相手に届かないことがあるためである。時間と量に上限を付ける。
/// Discards, unseen, what a refused client is still sending. Closing with unread data makes the kernel reset the
/// connection, which can destroy the reply already sent. Bounded in time and size.
fn drain(stream: &mut TcpStream) {
  if stream.shutdown(Shutdown::Write).is_err() {
    return;
  }
  let deadline = Instant::now() + DRAIN_TIME;
  let mut chunk = [0; 8192];
  let mut discarded = 0;
  while discarded < DRAIN_BYTES {
    match read_by(stream, &mut chunk, deadline) {
      Ok(0) | Err(_) => return,
      Ok(n) => discarded += n,
    }
  }
}

/// ノンブロッキングのソケットに既に届いている分を、`limit` まで読み捨てる。届いていない分は待たない。
/// Discards what has already arrived on a non-blocking socket, up to `limit`, without waiting for more.
fn discard_arrived(stream: &mut TcpStream, limit: usize) {
  let mut chunk = [0; 8192];
  let mut discarded = 0;
  while discarded < limit {
    match stream.read(&mut chunk) {
      Ok(0) => return,
      Ok(n) => discarded += n,
      Err(e) if e.kind() == ErrorKind::Interrupted => continue,
      Err(_) => return,
    }
  }
}

fn encode(reply: &Reply) -> Vec<u8> {
  let mut text = format!("HTTP/1.1 {} {}\r\n", reply.status, phrase(reply.status));
  for (name, value) in &reply.headers {
    text.push_str(&format!("{name}: {value}\r\n"));
  }
  text.push_str(&format!(
    "Content-Length: {}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n{}",
    reply.body.len(),
    reply.body
  ));
  text.into_bytes()
}

fn phrase(status: u16) -> &'static str {
  match status {
    200 => "OK",
    202 => "Accepted",
    400 => "Bad Request",
    401 => "Unauthorized",
    403 => "Forbidden",
    404 => "Not Found",
    405 => "Method Not Allowed",
    408 => "Request Timeout",
    411 => "Length Required",
    413 => "Content Too Large",
    431 => "Request Header Fields Too Large",
    500 => "Internal Server Error",
    503 => "Service Unavailable",
    _ => "Unknown",
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  /// 受け取らない相手への書き込みは、期限で終わる。 / Writing to a peer that never reads ends at the deadline.
  #[test]
  fn a_write_to_a_peer_that_never_reads_gives_up_at_the_deadline() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let _silent = TcpStream::connect(listener.local_addr().unwrap()).unwrap();
    let (mut stream, _) = listener.accept().unwrap();
    let start = Instant::now();
    let bytes = vec![0; 64 * 1024 * 1024];
    let error = write_by(&mut stream, &bytes, start + Duration::from_millis(300)).unwrap_err();
    assert_eq!(error.kind(), ErrorKind::TimedOut);
    assert!(start.elapsed() < Duration::from_secs(5));
  }

  #[test]
  fn slots_come_back_when_dropped_even_by_a_panic() {
    let busy = AtomicUsize::new(0);
    for _ in 0..5 {
      let _ = panic::catch_unwind(AssertUnwindSafe(|| {
        let _slot = Slot::take(&busy, 1).expect("a free slot");
        assert!(Slot::take(&busy, 1).is_none());
        panic::resume_unwind(Box::new("途中で止まる"));
      }));
    }
    assert_eq!(busy.load(Ordering::Acquire), 0);
  }
}
