//! gnome-keyring の login の鍵束を、D-Bus の内部の口 `UnlockWithMasterPassword` で解除する(Issue #966)。
//! Unlocks the gnome-keyring login collection through the internal D-Bus method
//! `UnlockWithMasterPassword` (Issue #966).
//!
//! 鍵束の常駐には、上流に報告された既知の不具合が 2 つある。#203 では、プロパティの取得の要求を出した
//! 呼び出し元が返事の前に切断すると、常駐が落ちる。#206 では、新しい接続の最初の呼び出しが呼び出し元の
//! 登録より先に処理されると、常駐が `OpenSession` の中で落ちる。常駐を落とす形を避けるため、次の 3 つを守る。
//! The keyring daemon has two known crashes upstream: #203 aborts when a caller that asked for a
//! property disconnects before the reply; #206 aborts inside `OpenSession` when a new connection's
//! first call is handled before the caller is registered.
//! To avoid the shapes of calls that trigger them, this module keeps three rules:
//!
//! 1. 1 回の起動で、接続は 1 本だけ使う(`run` は渡された 1 本の `Channel` にすべての呼び出しを載せる)。
//!    One connection per run: `run` puts every call on the single `Channel` it is given.
//! 2. 要求に時間切れを付けない。`warn_after` を過ぎたら警告を 1 回出し、返事を待ち続ける。
//!    返事を待たずに接続を閉じると、要求を出したまま切断することになる(#203 の道)。
//!    No timeout on a request: past `warn_after`, warn once and keep waiting. Closing the connection
//!    before the reply would disconnect with the request pending (the #203 path).
//! 3. 呼び出しをループで繰り返さない。
//!    No call is repeated in a loop.

use std::cell::Cell;
use std::fmt;
use std::io::{self, Write};
use std::time::{Duration, Instant};

use dbus::arg::{RefArg, Variant};
use dbus::channel::Channel;
use dbus::message::MessageType;
use dbus::strings::Path;
use dbus::Message;

/// Secret Service の名前と、login の鍵束のパス / Secret Service bus name and the login collection path
pub const SERVICE: &str = "org.freedesktop.secrets";
pub const SERVICE_PATH: &str = "/org/freedesktop/secrets";
pub const LOGIN_PATH: &str = "/org/freedesktop/secrets/collection/login";
pub const SERVICE_INTERFACE: &str = "org.freedesktop.Secret.Service";
pub const COLLECTION_INTERFACE: &str = "org.freedesktop.Secret.Collection";
/// gnome-keyring の内部の口。公開の仕様ではないので、版が上がると消えうる
/// gnome-keyring's internal interface. It is not part of the public spec and may disappear.
pub const INTERNAL_INTERFACE: &str = "org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface";
pub const UNLOCK_METHOD: &str = "UnlockWithMasterPassword";

/// 返事を待ち始めてから、警告を出すまでの時間 / How long to wait for a reply before warning once
pub const DEFAULT_WARN_AFTER: Duration = Duration::from_secs(10);

/// 警告を出した後に、受信を待つ 1 回分の長さ。待つのを諦めるのではなく、次の 1 回を待つだけである。
/// One slice of waiting after the warning. It never gives up; it just waits for the next slice.
const WAIT_SLICE: Duration = Duration::from_secs(60);

/// 終了コード / Exit codes
pub const EXIT_UNLOCKED: u8 = 0;
pub const EXIT_LOCKED: u8 = 1;
pub const EXIT_ERROR: u8 = 2;
pub const EXIT_NO_INTERNAL: u8 = 3;
/// パスワードの入力中に Ctrl-C で止めた(シェルの慣習の 128 + SIGINT)
/// Ctrl-C at the password prompt (the shell convention, 128 + SIGINT)
pub const EXIT_INTERRUPTED: u8 = 130;
/// パスワードの入力中に SIGQUIT(Ctrl-\)で止めた(128 + SIGQUIT)
/// SIGQUIT (Ctrl-\) at the password prompt (128 + SIGQUIT)
pub const EXIT_QUIT: u8 = 131;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
  /// パスワードを聞かずに Locked を読む / Read Locked without asking for the password
  Check,
  /// ロックされていれば、パスワードを読んで解除する / Unlock, asking for the password if locked
  Unlock,
}

/// パスワードの入力を中断したシグナル。`read_password` のエラーの中身として渡し、終了コードを決める
/// The signal that cancelled the password input; carried inside `read_password`'s error to pick the exit code
#[derive(Debug)]
pub struct InputSignal(pub libc::c_int);

impl InputSignal {
  fn exit_code(&self) -> u8 {
    match self.0 {
      libc::SIGINT => EXIT_INTERRUPTED,
      libc::SIGQUIT => EXIT_QUIT,
      _ => EXIT_ERROR,
    }
  }
}

impl fmt::Display for InputSignal {
  fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
    let name = match self.0 {
      libc::SIGINT => "SIGINT(Ctrl-C)",
      libc::SIGQUIT => "SIGQUIT(Ctrl-\\)",
      libc::SIGHUP => "SIGHUP",
      libc::SIGTERM => "SIGTERM",
      _ => "シグナル",
    };
    write!(
      f,
      "入力中に {name} を受け取った(解除の呼び出しは送っていない)"
    )
  }
}

impl std::error::Error for InputSignal {}

/// 呼び出しが失敗した理由 / Why a call failed
#[derive(Debug)]
enum Failure {
  /// 返事がエラーだった(名前とメッセージ) / The reply was an error (name and message)
  Reply { name: String, message: String },
  /// 返事を読めなかった、または接続が切れた / The reply could not be read, or the connection dropped
  Transport(String),
  /// 返事を待つ間に SIGHUP か SIGTERM が届いた。返事は受け取ったが、次の要求は送らない
  /// SIGHUP or SIGTERM arrived while waiting; the reply was received, but no further request is sent
  Interrupted,
}

impl Failure {
  fn is_unknown_method(&self) -> bool {
    matches!(self, Failure::Reply { name, .. }
      if name == "org.freedesktop.DBus.Error.UnknownMethod"
        || name == "org.freedesktop.DBus.Error.UnknownInterface"
        || name == "org.freedesktop.DBus.Error.UnknownObject")
  }

  fn describe(&self) -> String {
    match self {
      Failure::Reply { name, message } => format!("{name}: {message}"),
      Failure::Transport(reason) => reason.clone(),
      Failure::Interrupted => {
        "SIGHUP か SIGTERM を受け取ったので、返事を受け取ってから止まる".to_string()
      }
    }
  }
}

/// 1 本の接続の上で、要求を送り、その返事だけを待つ。
/// Sends requests over one connection and waits for each one's own reply.
struct Caller<'a> {
  channel: &'a Channel,
  warn_after: Duration,
  warned: Cell<bool>,
  /// SIGHUP か SIGTERM を受け取り、止まると決めた / Stopping after a SIGHUP or SIGTERM
  interrupted: bool,
  err: &'a mut dyn Write,
}

impl Caller<'_> {
  fn call(&mut self, msg: Message) -> Result<Message, Failure> {
    // シグナルで止まると決めた後は、次の要求を送らない / Once stopping on a signal, send nothing more
    if self.interrupted {
      return Err(Failure::Interrupted);
    }
    // 要求を送る前から返事を受け取るまで、SIGHUP(SSH の切断)と SIGTERM で死なないようにする。
    // 死ぬと、要求を出したまま切断することになる(#203 の道)。SIGINT(Ctrl-C)は止めない
    // From before sending until the reply arrives, SIGHUP (SSH hang-up) and SIGTERM cannot kill us;
    // dying there would disconnect with the request pending (the #203 path). SIGINT is left alone.
    let hold = SignalHold::new();
    let sent = self
      .channel
      .send(msg)
      .map_err(|()| Failure::Transport("要求を送れなかった".to_string()));
    let reply = sent.and_then(|serial| self.wait_reply(serial));
    if hold.release() {
      self.interrupted = true;
      return Err(Failure::Interrupted);
    }
    let mut reply = reply?;
    if reply.msg_type() == MessageType::Error {
      let error = reply.as_result().err();
      let name = error
        .as_ref()
        .and_then(|e| e.name())
        .unwrap_or("(名前なし)")
        .to_string();
      let message = error
        .as_ref()
        .and_then(|e| e.message())
        .unwrap_or("")
        .to_string();
      return Err(Failure::Reply { name, message });
    }
    Ok(reply)
  }

  /// 自分の要求への返事が届くまで待つ。時間切れで諦めることはしない(モジュールの決まり 2)。
  /// Waits until the reply to our own request arrives, never giving up on a timeout (rule 2).
  fn wait_reply(&mut self, serial: u32) -> Result<Message, Failure> {
    let sent = Instant::now();
    loop {
      let waited = sent.elapsed();
      if !self.warned.get() && waited >= self.warn_after {
        self.warned.set(true);
        let _ = writeln!(
          self.err,
          "keyring-unlock: 鍵束の常駐が {} 秒応答しない。返事を待ち続ける \
           (SSH の切断と SIGTERM では、返事を受け取ってから止まる。Ctrl-C では止まるが、\
           返事の前に止めると常駐を落としうる)",
          self.warn_after.as_secs()
        );
      }
      let slice = if self.warned.get() {
        WAIT_SLICE
      } else {
        self.warn_after - waited
      };
      // blocking_pop_message は受信を待つだけで、要求を取り消さず、接続も閉じない
      // blocking_pop_message only waits for input; it cancels nothing and never closes the connection
      match self.channel.blocking_pop_message(slice) {
        Ok(Some(msg)) if msg.get_reply_serial() == Some(serial) => return Ok(msg),
        // ほかの宛ての信号(NameAcquired など)と、待ちの 1 回分の終わり
        // Unrelated signals (NameAcquired and the like) and the end of one wait slice
        Ok(_) => {}
        Err(e) => {
          return Err(Failure::Transport(format!(
            "D-Bus の接続が切れた: {}",
            e.message().unwrap_or("")
          )))
        }
      }
    }
  }

  fn method_call(path: &str, interface: &str, member: &str) -> Message {
    Message::new_method_call(SERVICE, path, interface, member)
      .expect("constant names are valid D-Bus names")
  }

  fn locked(&mut self) -> Result<bool, Failure> {
    let msg = Self::method_call(LOGIN_PATH, "org.freedesktop.DBus.Properties", "Get")
      .append2(COLLECTION_INTERFACE, "Locked");
    let reply = self.call(msg)?;
    reply
      .read1::<Variant<bool>>()
      .map(|v| v.0)
      .map_err(|e| Failure::Transport(format!("Locked の値を読めなかった: {e}")))
  }

  /// 内部の口が在るかを、Introspect の XML で確かめる。パスワードを聞く前に確かめるためである。
  /// Checks the Introspect XML for the internal method, so we know before asking for the password.
  fn has_internal_unlock(&mut self) -> Result<bool, Failure> {
    let msg = Self::method_call(
      SERVICE_PATH,
      "org.freedesktop.DBus.Introspectable",
      "Introspect",
    );
    let reply = self.call(msg)?;
    let xml: &str = reply
      .read1()
      .map_err(|e| Failure::Transport(format!("Introspect の返事を読めなかった: {e}")))?;
    Ok(introspection_has_unlock(xml))
  }

  fn open_session(&mut self) -> Result<Path<'static>, Failure> {
    let msg = Self::method_call(SERVICE_PATH, SERVICE_INTERFACE, "OpenSession")
      .append2("plain", Variant(""));
    let reply = self.call(msg)?;
    let (_output, session) = reply
      .read2::<Variant<Box<dyn RefArg>>, Path>()
      .map_err(|e| Failure::Transport(format!("OpenSession の返事を読めなかった: {e}")))?;
    Ok(session.into_static())
  }

  /// `UnlockWithMasterPassword(o, (oayays))` を呼ぶ。2 つ目の引数は Secret Service の Secret の struct
  /// (セッション、パラメータ、値、内容の型)である。
  /// Calls `UnlockWithMasterPassword(o, (oayays))`. The second argument is the Secret Service
  /// Secret struct: (session, parameters, value, content type).
  fn unlock(&mut self, session: &Path<'static>, password: &[u8]) -> Result<(), Failure> {
    let collection = Path::from(LOGIN_PATH);
    let secret = (session.clone(), Vec::<u8>::new(), password, "text/plain");
    let msg = Self::method_call(SERVICE_PATH, INTERNAL_INTERFACE, UNLOCK_METHOD)
      .append2(collection, secret);
    self.call(msg).map(|_| ())
  }
}

/// Introspect の XML で、内部の口の interface の要素の中に、解除の method の要素が在るかを見る。
/// 属性の引用符(`"` と `'`)、空白と改行、コメントの違いには左右されない。
/// Whether the Introspect XML declares the unlock method inside the internal interface element.
/// Quote style (`"` or `'`), whitespace, newlines and comments make no difference.
pub fn introspection_has_unlock(xml: &str) -> bool {
  let mut rest = xml;
  let mut inside = false;
  while let Some(open) = rest.find('<') {
    rest = &rest[open + 1..];
    if let Some(comment) = rest.strip_prefix("!--") {
      let Some(end) = comment.find("-->") else {
        return false;
      };
      rest = &comment[end + 3..];
      continue;
    }
    let Some(end) = tag_end(rest) else {
      return false;
    };
    let tag = &rest[..end];
    rest = &rest[end + 1..];

    if let Some(closed) = tag.strip_prefix('/') {
      if closed.trim_end() == "interface" {
        inside = false;
      }
      continue;
    }
    let (tag, self_closing) = match tag.strip_suffix('/') {
      Some(t) => (t, true),
      None => (tag, false),
    };
    let (element, attributes) = tag
      .split_once(|c: char| c.is_ascii_whitespace())
      .unwrap_or((tag, ""));
    match element {
      "interface" => {
        inside = !self_closing && attribute(attributes, "name") == Some(INTERNAL_INTERFACE)
      }
      "method" if inside && attribute(attributes, "name") == Some(UNLOCK_METHOD) => return true,
      _ => {}
    }
  }
  false
}

/// タグを閉じる `>` の位置。引用符の中の `>` は数えない / Position of the `>` ending a tag, skipping quoted ones
fn tag_end(tag: &str) -> Option<usize> {
  let mut quote = None;
  tag.char_indices().find_map(|(i, c)| {
    match quote {
      Some(q) if c == q => quote = None,
      Some(_) => {}
      None if c == '"' || c == '\'' => quote = Some(c),
      None if c == '>' => return Some(i),
      None => {}
    }
    None
  })
}

/// 属性の並び(`key="value" key='value'`)から、1 つの属性の値を取り出す
/// Picks one attribute's value out of a `key="value" key='value'` list
fn attribute<'a>(attributes: &'a str, wanted: &str) -> Option<&'a str> {
  let mut rest = attributes;
  loop {
    let (key, after) = rest.split_once('=')?;
    let after = after.trim_start();
    let quote = after.chars().next().filter(|c| matches!(c, '"' | '\''))?;
    let (value, next) = after[1..].split_once(quote)?;
    if key.trim() == wanted {
      return Some(value);
    }
    rest = next;
  }
}

/// 要求を送ってから返事を受け取るまで、SIGHUP と SIGTERM を止めておく(`pthread_sigmask`)。
/// 止めている間に届いたシグナルは保留されるので、`poll` も割り込まれない。
/// Holds SIGHUP and SIGTERM (`pthread_sigmask`) from sending a request until its reply arrives.
/// A signal arriving meanwhile stays pending, so `poll` is not interrupted either.
struct SignalHold {
  set: libc::sigset_t,
  old: libc::sigset_t,
}

impl SignalHold {
  fn new() -> SignalHold {
    unsafe {
      let mut set: libc::sigset_t = std::mem::zeroed();
      let mut old: libc::sigset_t = std::mem::zeroed();
      libc::sigemptyset(&mut set);
      libc::sigaddset(&mut set, libc::SIGHUP);
      libc::sigaddset(&mut set, libc::SIGTERM);
      libc::pthread_sigmask(libc::SIG_BLOCK, &set, &mut old);
      SignalHold { set, old }
    }
  }

  /// 止めていた間に届いたシグナルを取り出して捨て、元の扱いに戻す。届いていたかを返す。
  /// Takes and drops any signal that arrived while held, restores the old mask, and says whether one came.
  fn release(self) -> bool {
    unsafe {
      let mut pending: libc::sigset_t = std::mem::zeroed();
      libc::sigpending(&mut pending);
      let arrived = libc::sigismember(&pending, libc::SIGHUP) == 1
        || libc::sigismember(&pending, libc::SIGTERM) == 1;
      let now = libc::timespec {
        tv_sec: 0,
        tv_nsec: 0,
      };
      while arrived && libc::sigtimedwait(&self.set, std::ptr::null_mut(), &now) > 0 {}
      libc::pthread_sigmask(libc::SIG_SETMASK, &self.old, std::ptr::null_mut());
      arrived
    }
  }
}

/// 本体の流れ。終了コードを返す。`read_password` は鍵束がロックされていて、内部の口が在るときだけ呼ぶ。
/// The whole flow; returns the exit code. `read_password` is called only when the collection is
/// locked and the internal method exists.
pub fn run(
  channel: &Channel,
  mode: Mode,
  read_password: &mut dyn FnMut() -> io::Result<Vec<u8>>,
  out: &mut dyn Write,
  err: &mut dyn Write,
  warn_after: Duration,
) -> u8 {
  let mut caller = Caller {
    channel,
    warn_after,
    warned: Cell::new(false),
    interrupted: false,
    err,
  };
  let code = flow(&mut caller, mode, read_password, out);
  let _ = out.flush();
  code
}

fn flow(
  caller: &mut Caller,
  mode: Mode,
  read_password: &mut dyn FnMut() -> io::Result<Vec<u8>>,
  out: &mut dyn Write,
) -> u8 {
  let before = match caller.locked() {
    Ok(v) => v,
    Err(f) => return fail(caller, "鍵束の状態(Locked)を読めなかった", &f),
  };
  if !before {
    let _ = writeln!(out, "鍵束(login)は解除済み");
    return EXIT_UNLOCKED;
  }
  if mode == Mode::Check {
    let _ = writeln!(
      out,
      "鍵束(login)はロックされている(keyring-unlock で解除する)"
    );
    return EXIT_LOCKED;
  }
  let _ = writeln!(out, "Locked(解除の前): {before}");

  match caller.has_internal_unlock() {
    Ok(true) => {}
    Ok(false) => return no_internal(caller),
    Err(f) => return fail(caller, "内部の口の有無を確かめられなかった", &f),
  }

  // パスワードは、返事を待つ要求が 1 つも無いところで読む。入力中に Ctrl-C で止めても、
  // 要求を出したまま切断することにならない
  // The password is read while no request is pending, so a Ctrl-C at the prompt never
  // disconnects with a request in flight.
  let mut password = match read_password() {
    Ok(p) => p,
    Err(e) => {
      let _ = writeln!(caller.err, "keyring-unlock: パスワードを読めなかった: {e}");
      return e
        .get_ref()
        .and_then(|inner| inner.downcast_ref::<InputSignal>())
        .map_or(EXIT_ERROR, InputSignal::exit_code);
    }
  };
  let session = match caller.open_session() {
    Ok(s) => s,
    Err(f) => {
      wipe(&mut password);
      return fail(caller, "OpenSession に失敗した", &f);
    }
  };
  let unlocked = caller.unlock(&session, &password);
  wipe(&mut password);

  // 「内部の口が無い」と読むのは、解除の呼び出しの返事だけ
  // Only the unlock call's own reply can mean "the internal method is missing"
  if let Err(f) = &unlocked {
    if f.is_unknown_method() {
      return no_internal(caller);
    }
  }
  let after = match caller.locked() {
    Ok(v) => v,
    Err(f) => return fail(caller, "解除の後の Locked を読めなかった", &f),
  };
  let _ = writeln!(out, "Locked(解除の後): {after}");
  // 成否は解除の後の Locked だけで決める。解除の呼び出しがエラーを返しても、解除されていれば成功とし、
  // エラーは警告として出す(例: 利用者が同じ時に画面の窓で解除した)
  // Success is decided by the Locked read after the attempt alone. If the unlock call failed but the
  // collection is unlocked (say, the user unlocked it in the GUI meanwhile), warn and succeed.
  match (unlocked, after) {
    (result, false) => {
      if let Err(f) = result {
        let _ = writeln!(
          caller.err,
          "keyring-unlock: 警告: 解除の呼び出しはエラーを返したが、鍵束は解除されている: {}",
          f.describe()
        );
      }
      let _ = writeln!(out, "鍵束(login)を解除した");
      EXIT_UNLOCKED
    }
    (result, true) => {
      // パスワードの違いを疑えるのは、常駐がエラーの返事を返したときだけ
      // A wrong password is only suspected when the daemon answered with an error
      let reason = match result {
        Err(f @ Failure::Reply { .. }) => {
          format!("(パスワードが違う可能性がある): {}", f.describe())
        }
        Err(f) => format!(": {}", f.describe()),
        Ok(()) => ": 常駐はエラーを返さなかったが、Locked が true のまま".to_string(),
      };
      let _ = writeln!(caller.err, "keyring-unlock: 解除できなかった{reason}");
      EXIT_LOCKED
    }
  }
}

fn no_internal(caller: &mut Caller) -> u8 {
  let _ = writeln!(
    caller.err,
    "keyring-unlock: gnome-keyring に内部の口 {INTERNAL_INTERFACE}.{UNLOCK_METHOD} が無い。\
     公開の仕様ではないので、版が上がって消えた可能性がある。画面の入力の窓で解除する"
  );
  EXIT_NO_INTERNAL
}

fn fail(caller: &mut Caller, what: &str, failure: &Failure) -> u8 {
  let _ = writeln!(caller.err, "keyring-unlock: {what}: {}", failure.describe());
  EXIT_ERROR
}

/// パスワードの複製を、使い終わったら 0 で塗る(最適化で消されないように volatile で書く)。
/// libdbus が送信のために持った複製は消せないので、ここで消せるのは自分の分だけである。
/// Overwrites our copy of the password with zeros (volatile, so it is not optimised away).
/// The copy libdbus made for sending is out of reach; this only clears our own.
pub fn wipe(buf: &mut [u8]) {
  for b in buf.iter_mut() {
    unsafe { std::ptr::write_volatile(b, 0) };
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  #[test]
  fn introspection_finds_the_unlock_method_inside_the_internal_interface() {
    let xml = format!(
      "<node><interface name=\"{INTERNAL_INTERFACE}\">\
       <method name=\"ChangeWithMasterPassword\"/><method name=\"{UNLOCK_METHOD}\"/>\
       </interface></node>"
    );
    assert!(introspection_has_unlock(&xml));
  }

  #[test]
  fn introspection_without_the_interface_or_the_method_is_false() {
    let other = format!(
      "<node><interface name=\"org.example.Other\"><method name=\"{UNLOCK_METHOD}\"/></interface>\
       <interface name=\"{INTERNAL_INTERFACE}\"><method name=\"CreateWithMasterPassword\"/></interface></node>"
    );
    assert!(!introspection_has_unlock(&other));
    assert!(!introspection_has_unlock("<node/>"));
  }

  #[test]
  fn introspection_accepts_equivalent_xml_formatting() {
    let single_quoted = format!(
      "<node><interface name='{INTERNAL_INTERFACE}'><method name='{UNLOCK_METHOD}'/></interface></node>"
    );
    let newline_before_name = format!(
      "<node>\n<interface\n  name=\"{INTERNAL_INTERFACE}\"\n>\n\
       <method\n\tname = \"{UNLOCK_METHOD}\" >\n</method>\n</interface>\n</node>"
    );
    let other_attribute_first = format!(
      "<node><interface version='a>b' name=\"{INTERNAL_INTERFACE}\">\
       <method since=\"1\" name='{UNLOCK_METHOD}'/></interface></node>"
    );
    for xml in [single_quoted, newline_before_name, other_attribute_first] {
      assert!(introspection_has_unlock(&xml), "{xml}");
    }
  }

  #[test]
  fn introspection_ignores_the_method_outside_the_internal_interface() {
    let method = format!("<method name='{UNLOCK_METHOD}'/>");
    let after_the_interface = format!(
      "<node><interface name='{INTERNAL_INTERFACE}'></interface >\
       <interface name='org.example.Other'>{method}</interface></node>"
    );
    let after_a_self_closing_interface = format!(
      "<node><interface name='{INTERNAL_INTERFACE}'/>\
       <interface name='org.example.Other'>{method}</interface></node>"
    );
    let in_a_comment =
      format!("<node><interface name='{INTERNAL_INTERFACE}'><!-- {method} --></interface></node>");
    for xml in [
      after_the_interface,
      after_a_self_closing_interface,
      in_a_comment,
    ] {
      assert!(!introspection_has_unlock(&xml), "{xml}");
    }
  }
}
