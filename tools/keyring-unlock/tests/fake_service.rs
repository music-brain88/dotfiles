//! 偽の Secret Service を、テストだけの dbus-daemon の上に立てて、本体の道を確かめる。
//! Runs the real flow against a fake Secret Service on a test-only dbus-daemon.
//!
//! 生きているセッションバスと鍵束には触らない。dbus-daemon は一時ディレクトリの専用の設定で起動し、
//! 接続はそのアドレスにだけ張る。本体のバイナリを起動するときも、DBUS_SESSION_BUS_ADDRESS と
//! XDG_RUNTIME_DIR をテストのバスに向ける。パスワードは意味の無いダミーである。
//! Never touches the live session bus or keyring: dbus-daemon runs from a private config in a temp
//! directory and every connection goes to that address only. The binary is started with
//! DBUS_SESSION_BUS_ADDRESS and XDG_RUNTIME_DIR pointed at the test bus. The password is a dummy.

use std::ffi::{CString, OsString};
use std::fs::File;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::os::fd::{AsRawFd, FromRawFd};
use std::os::unix::ffi::OsStringExt;
use std::os::unix::process::{CommandExt, ExitStatusExt};
use std::path::PathBuf;
use std::process::{Child, ChildStdout, Command, Output, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use dbus::arg::{RefArg, Variant};
use dbus::channel::Channel;
use dbus::message::MessageType;
use dbus::strings::{ErrorName, Path};
use dbus::Message;
use keyring_unlock::{
  run, Mode, COLLECTION_INTERFACE, EXIT_ERROR, EXIT_INTERRUPTED, EXIT_LOCKED, EXIT_NO_INTERNAL,
  EXIT_QUIT, EXIT_UNLOCKED, INTERNAL_INTERFACE, LOGIN_PATH, SERVICE, SERVICE_INTERFACE,
  SERVICE_PATH, UNLOCK_METHOD,
};

const BINARY: &str = env!("CARGO_BIN_EXE_keyring-unlock-dbus");
const DUMMY_PASSWORD: &[u8] = b"dummy-password-for-tests";
const WRONG_PASSWORD: &[u8] = b"not-the-dummy";
const SESSION_PATH: &str = "/org/freedesktop/secrets/session/fake1";
const NO_WARN: Duration = Duration::from_secs(600);

/// 起きるはずのことを待つ上限。過ぎたら、テストは理由を書いて落ちる
/// Upper bound on waiting for something that must happen; past it the test fails with a reason
const PATIENCE: Duration = Duration::from_secs(10);

/// 一時ディレクトリの下に、新しいディレクトリを作る。`mkdtemp` は予測できない名前を 0700 で作り、
/// 既に在るものを使わない(/tmp を共有するほかのユーザーに先回りされない)。
/// Creates a fresh directory under the temp dir. `mkdtemp` picks an unpredictable name, uses mode 0700
/// and never accepts an existing path, so another user of a shared /tmp cannot get there first.
fn make_private_dir() -> PathBuf {
  let template = std::env::temp_dir().join("keyring-unlock-test-XXXXXX");
  let mut template = CString::new(template.into_os_string().into_vec())
    .unwrap()
    .into_bytes_with_nul();
  let made = unsafe { libc::mkdtemp(template.as_mut_ptr().cast()) };
  assert!(
    !made.is_null(),
    "一時ディレクトリを作れない: {}",
    io::Error::last_os_error()
  );
  template.pop(); // 終端の NUL / the trailing NUL
  PathBuf::from(OsString::from_vec(template))
}

/// テストだけの dbus-daemon。起動した子プロセスの handle だけで止める。
/// A test-only dbus-daemon, stopped through the handle of the child we started and nothing else.
struct TestBus {
  child: Child,
  _stdout: BufReader<ChildStdout>,
  dir: PathBuf,
  address: String,
}

impl TestBus {
  fn start() -> TestBus {
    let dir = make_private_dir();
    let config = dir.join("bus.conf");
    // サービスの自動起動のディレクトリを書かないので、本物の gnome-keyring-daemon は起動されない
    // No service directories, so nothing (the real gnome-keyring-daemon included) is ever activated
    std::fs::write(
      &config,
      format!(
        "<busconfig>\n  <type>session</type>\n  <listen>unix:path={}/bus</listen>\n  \
         <auth>EXTERNAL</auth>\n  <policy context=\"default\">\n    \
         <allow send_destination=\"*\" eavesdrop=\"true\"/>\n    <allow eavesdrop=\"true\"/>\n    \
         <allow own=\"*\"/>\n  </policy>\n</busconfig>\n",
        dir.display()
      ),
    )
    .unwrap();
    let mut child = Command::new("dbus-daemon")
      .arg(format!("--config-file={}", config.display()))
      .args(["--nofork", "--nopidfile", "--print-address=1"])
      .stdin(Stdio::null())
      .stdout(Stdio::piped())
      .stderr(Stdio::inherit())
      .spawn()
      .expect("dbus-daemon を起動できない(PATH に要る)");
    let mut stdout = BufReader::new(child.stdout.take().unwrap());
    let mut line = String::new();
    stdout.read_line(&mut line).unwrap();
    let address = line.trim().to_string();
    assert!(
      address.starts_with("unix:"),
      "dbus-daemon のアドレスを読めない: {line:?}"
    );
    TestBus {
      child,
      _stdout: stdout,
      dir,
      address,
    }
  }

  fn connect(&self) -> Channel {
    let mut channel = Channel::open_private(&self.address).unwrap();
    channel.register().unwrap();
    channel
  }

  /// 本体のバイナリを、テストのバスに向けて起動する / Runs the binary against the test bus
  fn run_binary(&self, args: &[&str]) -> Output {
    self.binary(args).output().unwrap()
  }

  /// 本体のバイナリの起動の準備 / Prepares the binary's command
  fn binary(&self, args: &[&str]) -> Command {
    self.command(BINARY, args)
  }

  /// 起動の準備。本体の接続の先は、必ずテストのバスにする
  /// Prepares a command; a binary started from it can only ever connect to the test bus
  fn command(&self, program: &str, args: &[&str]) -> Command {
    let mut command = Command::new(program);
    command
      .args(args)
      .env("DBUS_SESSION_BUS_ADDRESS", &self.address)
      .env("XDG_RUNTIME_DIR", &self.dir)
      .env_remove("DBUS_STARTER_ADDRESS")
      .stdin(Stdio::null())
      .stdout(Stdio::piped())
      .stderr(Stdio::piped());
    command
  }
}

impl Drop for TestBus {
  fn drop(&mut self) {
    let _ = self.child.kill();
    let _ = self.child.wait();
    let _ = std::fs::remove_dir_all(&self.dir);
  }
}

#[derive(Clone)]
struct FakeConfig {
  locked: bool,
  /// Introspect の XML に内部の口を載せるか / Whether Introspect lists the internal method
  introspect_internal: bool,
  /// 内部の口の呼び出しに応えるか / Whether the internal method is actually served
  serve_internal: bool,
  /// 返事の前に待つ時間 / Delay before each reply
  delay: Duration,
  /// 正しいパスワードで解除した後も、エラーを返す / Unlock on the right password, yet reply with an error
  error_on_unlock: bool,
  /// OpenSession に、この名前のエラーを返す / Answer OpenSession with an error of this name
  open_session_error: Option<&'static str>,
  /// 呼び出しを記録した直後(返事を遅らせる前)に、メソッドの名前を送る先
  /// Told each method name right after the call is recorded, before its reply is delayed
  arrived: Option<mpsc::Sender<String>>,
}

impl FakeConfig {
  fn locked() -> FakeConfig {
    FakeConfig {
      locked: true,
      introspect_internal: true,
      serve_internal: true,
      delay: Duration::ZERO,
      error_on_unlock: false,
      open_session_error: None,
      arrived: None,
    }
  }
  fn unlocked() -> FakeConfig {
    FakeConfig {
      locked: false,
      ..FakeConfig::locked()
    }
  }
}

#[derive(Default, Debug)]
struct Record {
  /// (呼び出し元の一意の名前, メソッドの名前) / (caller's unique name, method name)
  calls: Vec<(String, String)>,
  /// 期待と違った引数の記録。空なら、ワイヤの形は期待どおり / Argument mismatches; empty means the wire shape matched
  mismatches: Vec<String>,
  /// 遅らせた返事を送る時に、呼び出し元がまだバスにつながっていたか
  /// Whether the caller was still on the bus when each delayed reply was sent
  alive_at_reply: Vec<bool>,
}

/// 偽の Secret Service。呼ばれた順と引数の食い違いを記録する。
/// A fake Secret Service that records the calls and any argument mismatches.
struct FakeKeyring {
  stop: Arc<AtomicBool>,
  handle: JoinHandle<()>,
  record: Arc<Mutex<Record>>,
}

impl FakeKeyring {
  fn start(bus: &TestBus, config: FakeConfig) -> FakeKeyring {
    let stop = Arc::new(AtomicBool::new(false));
    let record = Arc::new(Mutex::new(Record::default()));
    let (ready_tx, ready_rx) = mpsc::channel();
    let address = bus.address.clone();
    let (stop_in, record_in) = (stop.clone(), record.clone());
    let handle = thread::spawn(move || {
      let mut channel = Channel::open_private(&address).unwrap();
      channel.register().unwrap();
      let request = Message::new_method_call(
        "org.freedesktop.DBus",
        "/org/freedesktop/DBus",
        "org.freedesktop.DBus",
        "RequestName",
      )
      .unwrap()
      .append2(SERVICE, 4u32); // DO_NOT_QUEUE
      let reply = channel
        .send_with_reply_and_block(request, Duration::from_secs(5))
        .unwrap();
      assert_eq!(reply.read1::<u32>().unwrap(), 1, "名前を持てなかった");
      ready_tx.send(()).unwrap();

      let mut locked = config.locked;
      while !stop_in.load(Ordering::SeqCst) {
        let Some(msg) = channel
          .blocking_pop_message(Duration::from_millis(50))
          .unwrap()
        else {
          continue;
        };
        if msg.msg_type() != MessageType::MethodCall {
          continue;
        }
        let sender = msg.sender().map(|s| s.to_string()).unwrap_or_default();
        let member = msg.member().map(|m| m.to_string()).unwrap_or_default();
        record_in
          .lock()
          .unwrap()
          .calls
          .push((sender, member.clone()));
        if let Some(arrived) = &config.arrived {
          // テストが先に落ちて受け手が消えていても、偽の相手は続ける / Carry on even if the test is gone
          let _ = arrived.send(member);
        }
        if !config.delay.is_zero() {
          thread::sleep(config.delay);
          // 返事の前に切断されていないかを、バスの NameHasOwner で確かめる
          // Ask the bus (NameHasOwner) whether the caller disconnected before the reply
          let sender = msg.sender().map(|s| s.to_string()).unwrap_or_default();
          let ask = Message::new_method_call(
            "org.freedesktop.DBus",
            "/org/freedesktop/DBus",
            "org.freedesktop.DBus",
            "NameHasOwner",
          )
          .unwrap()
          .append1(sender);
          let alive = channel
            .send_with_reply_and_block(ask, Duration::from_secs(5))
            .ok()
            .and_then(|r| r.read1::<bool>().ok())
            .unwrap_or(false);
          record_in.lock().unwrap().alive_at_reply.push(alive);
        }
        let reply = respond(&msg, &config, &mut locked, &record_in);
        channel.send(reply).unwrap();
      }
      channel.flush();
    });
    ready_rx
      .recv_timeout(Duration::from_secs(10))
      .expect("偽の Secret Service が立ち上がらない");
    FakeKeyring {
      stop,
      handle,
      record,
    }
  }

  fn finish(self) -> Record {
    self.stop.store(true, Ordering::SeqCst);
    self.handle.join().unwrap();
    std::mem::take(&mut *self.record.lock().unwrap())
  }
}

fn error_reply(msg: &Message, name: &str, text: &str) -> Message {
  msg.error(&ErrorName::from(name), &CString::new(text).unwrap())
}

/// 偽の返事を作る。食い違いは panic にせず記録して、エラーの返事を返す(本体を待たせ続けないため)。
/// Builds the fake reply. Mismatches are recorded and answered with an error rather than a panic,
/// so the code under test is never left waiting.
fn respond(
  msg: &Message,
  config: &FakeConfig,
  locked: &mut bool,
  record: &Mutex<Record>,
) -> Message {
  let interface = msg.interface().map(|i| i.to_string()).unwrap_or_default();
  let member = msg.member().map(|m| m.to_string()).unwrap_or_default();
  let path = msg.path().map(|p| p.to_string()).unwrap_or_default();
  let mismatch = |what: String| {
    record.lock().unwrap().mismatches.push(what.clone());
    error_reply(msg, "org.example.Fake.Mismatch", &what)
  };
  match (interface.as_str(), member.as_str()) {
    ("org.freedesktop.DBus.Properties", "Get") => match msg.read2::<&str, &str>() {
      Ok((COLLECTION_INTERFACE, "Locked")) if path == LOGIN_PATH => {
        msg.method_return().append1(Variant(*locked))
      }
      other => mismatch(format!("Get: {path} {other:?}")),
    },
    ("org.freedesktop.DBus.Introspectable", "Introspect") if path == SERVICE_PATH => {
      let internal = if config.introspect_internal {
        format!(
          "<interface name=\"{INTERNAL_INTERFACE}\"><method name=\"{UNLOCK_METHOD}\">\
           <arg name=\"collection\" type=\"o\" direction=\"in\"/>\
           <arg name=\"master\" type=\"(oayays)\" direction=\"in\"/></method></interface>"
        )
      } else {
        String::new()
      };
      msg.method_return().append1(format!(
        "<node><interface name=\"{SERVICE_INTERFACE}\"/>{internal}</node>"
      ))
    }
    (SERVICE_INTERFACE, "OpenSession") if config.open_session_error.is_some() => error_reply(
      msg,
      config.open_session_error.unwrap_or_default(),
      "no session for you",
    ),
    (SERVICE_INTERFACE, "OpenSession") => match msg.read2::<&str, Variant<Box<dyn RefArg>>>() {
      Ok(("plain", input)) if input.0.as_str() == Some("") => msg
        .method_return()
        .append2(Variant(""), Path::from(SESSION_PATH)),
      other => mismatch(format!("OpenSession: {other:?}")),
    },
    (INTERNAL_INTERFACE, UNLOCK_METHOD) if config.serve_internal => {
      // 型を決めて読むので、引数が o と (oayays) の 2 つでなければ、ここで食い違いになる
      // Reading with fixed types turns anything other than exactly o and (oayays) into a mismatch
      type Secret<'a> = (Path<'a>, Vec<u8>, Vec<u8>, String);
      let count = msg.get_items().len();
      match msg.read2::<Path, Secret>() {
        Ok((collection, (session, parameters, value, content_type)))
          if count == 2
            && &*collection == LOGIN_PATH
            && &*session == SESSION_PATH
            && parameters.is_empty()
            && content_type == "text/plain" =>
        {
          if value == DUMMY_PASSWORD {
            *locked = false;
            if config.error_on_unlock {
              error_reply(
                msg,
                "org.example.Fake.Failed",
                "unlocked, but the call failed",
              )
            } else {
              msg.method_return()
            }
          } else {
            error_reply(
              msg,
              "org.gnome.keyring.Error.Denied",
              "The password was invalid",
            )
          }
        }
        // パスワードの値を記録に出さないように、引数の中身は書かない
        // The arguments are not written out, so no password value reaches the record
        Ok(_) => mismatch(format!("{UNLOCK_METHOD}: 引数の値が期待と違う(数 {count})")),
        Err(e) => mismatch(format!("{UNLOCK_METHOD}: 引数の型が o(oayays) でない: {e}")),
      }
    }
    _ => error_reply(
      msg,
      "org.freedesktop.DBus.Error.UnknownMethod",
      &format!("No such method {interface}.{member}"),
    ),
  }
}

struct Outcome {
  code: u8,
  out: String,
  err: String,
  asked: bool,
  record: Record,
}

/// 偽の相手を立て、ライブラリの run を 1 回流す / Starts a fake and runs the library flow once
fn run_flow(
  config: FakeConfig,
  mode: Mode,
  password: &'static [u8],
  warn_after: Duration,
) -> Outcome {
  let bus = TestBus::start();
  let fake = FakeKeyring::start(&bus, config);
  let channel = bus.connect();
  let mut asked = false;
  let mut read_password = || {
    asked = true;
    Ok(password.to_vec())
  };
  let (mut out, mut err) = (Vec::new(), Vec::new());
  let code = run(
    &channel,
    mode,
    &mut read_password,
    &mut out,
    &mut err,
    warn_after,
  );
  drop(channel);
  let record = fake.finish();
  let outcome = Outcome {
    code,
    out: String::from_utf8(out).unwrap(),
    err: String::from_utf8(err).unwrap(),
    asked,
    record,
  };
  // どの道でも、パスワードは出力に出ない / On every path, the password never reaches the output
  for secret in [DUMMY_PASSWORD, WRONG_PASSWORD] {
    let secret = std::str::from_utf8(secret).unwrap();
    assert!(!outcome.out.contains(secret) && !outcome.err.contains(secret));
  }
  outcome
}

fn members(record: &Record) -> Vec<&str> {
  record.calls.iter().map(|(_, m)| m.as_str()).collect()
}

/// すべての呼び出しが 1 本の接続(1 つの一意の名前)から来たか / Whether every call came over one connection
fn one_connection(record: &Record) -> bool {
  record.calls.windows(2).all(|w| w[0].0 == w[1].0)
}

#[test]
fn already_unlocked_says_so_without_asking() {
  let o = run_flow(
    FakeConfig::unlocked(),
    Mode::Unlock,
    DUMMY_PASSWORD,
    NO_WARN,
  );
  assert_eq!(o.code, EXIT_UNLOCKED);
  assert!(o.out.contains("解除済み"), "{}", o.out);
  assert!(!o.asked);
  assert_eq!(members(&o.record), ["Get"]);
}

#[test]
fn locked_collection_is_unlocked_over_one_connection() {
  let o = run_flow(FakeConfig::locked(), Mode::Unlock, DUMMY_PASSWORD, NO_WARN);
  assert_eq!(o.code, EXIT_UNLOCKED, "err: {}", o.err);
  assert!(o.asked);
  assert!(o.out.contains("Locked(解除の前): true"), "{}", o.out);
  assert!(o.out.contains("Locked(解除の後): false"), "{}", o.out);
  assert_eq!(
    members(&o.record),
    ["Get", "Introspect", "OpenSession", UNLOCK_METHOD, "Get"]
  );
  assert!(one_connection(&o.record), "{:?}", o.record.calls);
  assert!(o.record.mismatches.is_empty(), "{:?}", o.record.mismatches);
  assert!(o.err.is_empty(), "{}", o.err);
}

#[test]
fn wrong_password_leaves_it_locked_and_exits_nonzero() {
  let o = run_flow(FakeConfig::locked(), Mode::Unlock, WRONG_PASSWORD, NO_WARN);
  assert_eq!(o.code, EXIT_LOCKED);
  assert!(o.out.contains("Locked(解除の後): true"), "{}", o.out);
  assert!(o.err.contains("解除できなかった"), "{}", o.err);
  assert!(
    o.err.contains("org.gnome.keyring.Error.Denied"),
    "{}",
    o.err
  );
  assert!(o.record.mismatches.is_empty(), "{:?}", o.record.mismatches);
}

#[test]
fn missing_internal_method_is_reported_before_asking() {
  let config = FakeConfig {
    introspect_internal: false,
    serve_internal: false,
    ..FakeConfig::locked()
  };
  let o = run_flow(config, Mode::Unlock, DUMMY_PASSWORD, NO_WARN);
  assert_eq!(o.code, EXIT_NO_INTERNAL);
  assert!(!o.asked);
  assert!(
    o.err.contains(UNLOCK_METHOD) && o.err.contains("無い"),
    "{}",
    o.err
  );
  assert_eq!(members(&o.record), ["Get", "Introspect"]);
}

#[test]
fn internal_method_listed_but_not_served_is_still_reported_as_missing() {
  let config = FakeConfig {
    serve_internal: false,
    ..FakeConfig::locked()
  };
  let o = run_flow(config, Mode::Unlock, DUMMY_PASSWORD, NO_WARN);
  assert_eq!(o.code, EXIT_NO_INTERNAL);
  assert!(
    o.err.contains(UNLOCK_METHOD) && o.err.contains("無い"),
    "{}",
    o.err
  );
}

#[test]
fn check_on_unlocked_exits_zero_with_a_single_read() {
  let o = run_flow(FakeConfig::unlocked(), Mode::Check, DUMMY_PASSWORD, NO_WARN);
  assert_eq!(o.code, EXIT_UNLOCKED);
  assert!(!o.asked);
  assert_eq!(members(&o.record), ["Get"]);
}

#[test]
fn check_on_locked_exits_nonzero_without_asking() {
  let o = run_flow(FakeConfig::locked(), Mode::Check, DUMMY_PASSWORD, NO_WARN);
  assert_eq!(o.code, EXIT_LOCKED);
  assert!(!o.asked);
  assert!(o.out.contains("ロックされている"), "{}", o.out);
  assert_eq!(members(&o.record), ["Get"]);
}

#[test]
fn slow_daemon_gets_one_warning_and_the_flow_still_finishes() {
  let config = FakeConfig {
    delay: Duration::from_millis(300),
    ..FakeConfig::locked()
  };
  let o = run_flow(
    config,
    Mode::Unlock,
    DUMMY_PASSWORD,
    Duration::from_millis(100),
  );
  assert_eq!(o.code, EXIT_UNLOCKED, "err: {}", o.err);
  // 5 回の呼び出しのどれも遅いが、警告は 1 回だけ / All five calls are slow, but the warning appears once
  assert_eq!(o.err.matches("応答しない").count(), 1, "{}", o.err);
  assert_eq!(o.record.calls.len(), 5);
}

#[test]
fn binary_check_exit_codes_follow_the_lock_state() {
  for (config, expected) in [
    (FakeConfig::locked(), EXIT_LOCKED),
    (FakeConfig::unlocked(), EXIT_UNLOCKED),
  ] {
    let bus = TestBus::start();
    let fake = FakeKeyring::start(&bus, config);
    let output = bus.run_binary(&["--check"]);
    let record = fake.finish();
    assert_eq!(output.status.code(), Some(expected.into()), "{output:?}");
    assert_eq!(members(&record), ["Get"]);
  }
}

#[test]
fn binary_on_unlocked_says_so_without_a_terminal() {
  // 標準入力は /dev/null。解除済みなら、パスワードを読みに行かずに 0 で終わる
  // stdin is /dev/null; when already unlocked it exits 0 without trying to read a password
  let bus = TestBus::start();
  let fake = FakeKeyring::start(&bus, FakeConfig::unlocked());
  let output = bus.run_binary(&[]);
  fake.finish();
  assert_eq!(
    output.status.code(),
    Some(EXIT_UNLOCKED.into()),
    "{output:?}"
  );
  assert!(String::from_utf8_lossy(&output.stdout).contains("解除済み"));
}

#[test]
fn binary_rejects_unknown_arguments() {
  let bus = TestBus::start();
  let output = bus.run_binary(&["--bogus"]);
  assert_eq!(output.status.code(), Some(EXIT_ERROR.into()), "{output:?}");
  assert!(String::from_utf8_lossy(&output.stderr).contains("使い方"));
}

#[test]
fn unlock_call_error_with_unlocked_after_is_a_success_with_a_warning() {
  // 例: 利用者が同じ時に画面の窓で解除した。成否は解除の後の Locked で決める
  // e.g. the user unlocked it in the GUI meanwhile; success follows the Locked read afterwards
  let config = FakeConfig {
    error_on_unlock: true,
    ..FakeConfig::locked()
  };
  let o = run_flow(config, Mode::Unlock, DUMMY_PASSWORD, NO_WARN);
  assert_eq!(o.code, EXIT_UNLOCKED, "err: {}", o.err);
  assert!(o.out.contains("Locked(解除の後): false"), "{}", o.out);
  assert!(o.out.contains("解除した"), "{}", o.out);
  assert_eq!(o.err.lines().count(), 1, "{}", o.err);
  assert!(
    o.err.contains("警告") && o.err.contains("org.example.Fake.Failed"),
    "{}",
    o.err
  );
}

#[test]
fn sighup_while_waiting_keeps_the_process_until_the_reply() {
  // SSH の切断(SIGHUP)が返事を待つ間に届いても、本体は返事を受け取ってから止まる
  // A hang-up while waiting does not kill the process before the reply arrives
  let bus = TestBus::start();
  let (arrived_tx, arrived) = mpsc::channel();
  let config = FakeConfig {
    delay: Duration::from_millis(1500),
    arrived: Some(arrived_tx),
    ..FakeConfig::locked()
  };
  let fake = FakeKeyring::start(&bus, config);
  let child = bus.binary(&["--check"]).spawn().unwrap();
  // Get が偽の相手に届いたなら、本体は要求を送り終えて返事を待っている(シグナルはその前から止めてある)
  // Once Get has arrived, the binary is waiting for the reply, with the signals held since before sending
  let first = arrived
    .recv_timeout(PATIENCE)
    .expect("本体の Get が偽の相手に届かないので、SIGHUP を送る時を決められない");
  assert_eq!(first, "Get");
  // 送り先は、このテストが起動した子の PID だけ / Signals only the child this test started
  unsafe { libc::kill(child.id() as libc::pid_t, libc::SIGHUP) };
  let output = child.wait_with_output().unwrap();
  let record = fake.finish();
  assert_eq!(record.alive_at_reply, [true], "{record:?}");
  assert_eq!(members(&record), ["Get"]);
  assert_eq!(output.status.code(), Some(EXIT_ERROR.into()), "{output:?}");
  assert!(String::from_utf8_lossy(&output.stderr).contains("SIGHUP"));
}

#[test]
fn open_session_failure_stops_before_the_unlock_call() {
  // UnknownMethod でも「内部の口が無い」とは報告しない / Even UnknownMethod is not "the internal method is missing"
  for name in [
    "org.freedesktop.DBus.Error.UnknownMethod",
    "org.freedesktop.DBus.Error.Failed",
  ] {
    let config = FakeConfig {
      open_session_error: Some(name),
      ..FakeConfig::locked()
    };
    let o = run_flow(config, Mode::Unlock, DUMMY_PASSWORD, NO_WARN);
    assert_eq!(o.code, EXIT_ERROR, "err: {}", o.err);
    // UnlockWithMasterPassword も、解除の後の Get も届かない / Neither the unlock call nor the second Get arrives
    assert_eq!(members(&o.record), ["Get", "Introspect", "OpenSession"]);
    assert!(
      o.err.contains("OpenSession に失敗した") && o.err.contains(name),
      "{}",
      o.err
    );
    assert!(!o.err.contains("内部の口"), "{}", o.err);
  }
}

/// 擬似端末。本体はこれを制御端末として開くので、テストを流している端末には触らない。
/// A pseudo-terminal the binary gets as its controlling terminal, leaving the real one alone.
struct Pty {
  master: File,
  slave: File,
}

impl Pty {
  fn open() -> Pty {
    let (mut master, mut slave) = (-1, -1);
    let opened = unsafe {
      libc::openpty(
        &mut master,
        &mut slave,
        std::ptr::null_mut(),
        std::ptr::null(),
        std::ptr::null(),
      )
    };
    assert_eq!(
      opened,
      0,
      "擬似端末を開けない: {}",
      io::Error::last_os_error()
    );
    for fd in [master, slave] {
      unsafe { libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) };
    }
    unsafe {
      Pty {
        master: File::from_raw_fd(master),
        slave: File::from_raw_fd(slave),
      }
    }
  }

  /// この擬似端末を制御端末にして起動する / Starts the command with this as its controlling terminal
  fn spawn(&self, mut command: Command) -> Child {
    command.stdin(self.slave.try_clone().unwrap());
    unsafe {
      command.pre_exec(|| {
        if libc::setsid() < 0 || libc::ioctl(0, libc::TIOCSCTTY, 0) < 0 {
          return Err(io::Error::last_os_error());
        }
        Ok(())
      });
    }
    command.spawn().unwrap()
  }

  fn echo_is_on(&self) -> bool {
    let mut term: libc::termios = unsafe { std::mem::zeroed() };
    let got = unsafe { libc::tcgetattr(self.slave.as_raw_fd(), &mut term) };
    assert_eq!(got, 0, "{}", io::Error::last_os_error());
    term.c_lflag & libc::ECHO != 0
  }

  /// 画面への出力を止める・再開する。止めている間、本体が端末に書く処理は返らない
  /// Stops or resumes output; while stopped, the binary's writes to the terminal block
  fn set_output(&self, action: libc::c_int) {
    let done = unsafe { libc::tcflow(self.slave.as_raw_fd(), action) };
    assert_eq!(done, 0, "{}", io::Error::last_os_error());
  }

  /// 文字を打ち、端末の入力の待ち行列に入り終えるまで待つ。最後に打つ Ctrl-S は待ち行列に入らず、
  /// 出力の停止としてパケットモードで知らされるので、それが来たら前の文字は入り終えている。
  /// Types and waits until it is all queued as terminal input. The trailing Ctrl-S is not queued but
  /// reported as a stop in packet mode, and by then everything typed before it has been queued.
  fn type_and_settle(&mut self, typed: &[u8]) {
    let on: libc::c_int = 1;
    let set = unsafe { libc::ioctl(self.master.as_raw_fd(), libc::TIOCPKT, &on) };
    assert_eq!(set, 0, "{}", io::Error::last_os_error());
    self.master.write_all(typed).unwrap();
    self.master.write_all(b"\x13").unwrap();
    let deadline = Instant::now() + PATIENCE;
    let stopped = |packet: Vec<u8>| {
      packet
        .first()
        .is_some_and(|b| libc::c_int::from(*b) & TIOCPKT_STOP != 0)
    };
    while !stopped(self.read_available(100)) {
      assert!(Instant::now() < deadline, "打った文字が端末に入らない");
    }
  }

  /// 本体が残した入力。シェルと同じように、行単位でない読み方に変えて読む
  /// The input left behind, read the way a shell would: with line mode off
  fn leftover_input(&mut self) -> Vec<u8> {
    let fd = self.slave.as_raw_fd();
    let mut count: libc::c_int = 0;
    unsafe {
      let mut term: libc::termios = std::mem::zeroed();
      assert_eq!(libc::tcgetattr(fd, &mut term), 0);
      term.c_lflag &= !(libc::ICANON | libc::ECHO);
      assert_eq!(libc::tcsetattr(fd, libc::TCSANOW, &term), 0);
      assert_eq!(libc::ioctl(fd, libc::FIONREAD, &mut count), 0);
    }
    let mut left = vec![0; count as usize];
    self.slave.read_exact(&mut left).unwrap();
    left
  }

  /// 画面に出た文字を、`wanted` が出るまで読む / Reads what was displayed until `wanted` shows up
  fn read_until(&mut self, wanted: &str) -> String {
    let deadline = Instant::now() + PATIENCE;
    let mut seen = Vec::new();
    while !String::from_utf8_lossy(&seen).contains(wanted) {
      assert!(
        Instant::now() < deadline,
        "端末に {wanted:?} が出ない: {:?}",
        String::from_utf8_lossy(&seen)
      );
      seen.extend(self.read_available(100));
    }
    String::from_utf8(seen).unwrap()
  }

  fn read_available(&mut self, wait_ms: libc::c_int) -> Vec<u8> {
    let mut poll = libc::pollfd {
      fd: self.master.as_raw_fd(),
      events: libc::POLLIN,
      revents: 0,
    };
    if unsafe { libc::poll(&mut poll, 1, wait_ms) } <= 0 {
      return Vec::new();
    }
    let mut buf = [0u8; 1024];
    let n = self.master.read(&mut buf).unwrap();
    buf[..n].to_vec()
  }
}

/// 子が終わるのを待つ。終わらなければ、その子だけを止めて、テストを落とす(CI を固まらせない)。
/// Waits for the child to exit; if it does not, kills that child only and fails instead of hanging CI.
fn wait_for_exit(mut child: Child) -> Output {
  let deadline = Instant::now() + PATIENCE;
  while child.try_wait().unwrap().is_none() {
    if Instant::now() >= deadline {
      let _ = child.kill();
      panic!("本体が終わらないので止めた: {:?}", child.wait_with_output());
    }
    thread::sleep(Duration::from_millis(5));
  }
  child.wait_with_output().unwrap()
}

/// パケットモードで、出力の停止を知らせるビット(linux の asm-generic/ioctls.h。libc に無い)
/// The packet-mode bit for "output stopped" (Linux asm-generic/ioctls.h; missing from libc)
const TIOCPKT_STOP: libc::c_int = 4;

const PROMPT: &str = "パスワード: ";

#[test]
fn echo_is_already_off_when_the_prompt_appears() {
  let bus = TestBus::start();
  let fake = FakeKeyring::start(&bus, FakeConfig::locked());
  let mut pty = Pty::open();
  assert!(pty.echo_is_on());
  // 出力を止めておくと、本体は案内を書くところで止まる。案内が先の作りなら、エコーは止まらないままになる
  // With output stopped, the binary blocks writing the prompt. If the prompt came first, echo would stay on
  pty.set_output(libc::TCOOFF);
  let mut child = pty.spawn(bus.binary(&[]));
  let deadline = Instant::now() + PATIENCE;
  while pty.echo_is_on() {
    if Instant::now() >= deadline {
      let _ = child.kill();
      panic!("案内を出す前に、エコーが止まらない");
    }
    thread::sleep(Duration::from_millis(5));
  }
  assert!(
    pty.read_available(0).is_empty(),
    "エコーを止める前に、案内が出た"
  );
  pty.set_output(libc::TCOON);
  let mut screen = pty.read_until(PROMPT);
  // 案内を見てすぐ打っても、打った文字は捨てられず、画面にも出ない
  // Input typed the moment the prompt appears is neither dropped nor displayed
  pty.master.write_all(DUMMY_PASSWORD).unwrap();
  pty.master.write_all(b"\n").unwrap();
  let output = wait_for_exit(child);
  let record = fake.finish();
  screen.push_str(&String::from_utf8_lossy(&pty.read_available(0)));
  assert_eq!(
    output.status.code(),
    Some(EXIT_UNLOCKED.into()),
    "{output:?}"
  );
  assert!(record.mismatches.is_empty(), "{:?}", record.mismatches);
  assert!(!screen.contains(std::str::from_utf8(DUMMY_PASSWORD).unwrap()));
  assert!(pty.echo_is_on(), "終わった後に、エコーが戻っていない");
}

#[test]
fn ctrl_c_at_the_prompt_restores_echo_and_sends_nothing_more() {
  let bus = TestBus::start();
  let fake = FakeKeyring::start(&bus, FakeConfig::locked());
  let mut pty = Pty::open();
  let child = pty.spawn(bus.binary(&[]));
  pty.read_until(PROMPT);
  // 途中まで打ってから Ctrl-C(0x03)。端末が SIGINT に変える。本体が入力を待ち始める前に届いてもよい
  // Type a part, then Ctrl-C, which the tty turns into SIGINT. It may even land before the wait begins
  pty.master.write_all(b"dummy-part\x03").unwrap();
  let output = wait_for_exit(child);
  let record = fake.finish();
  assert_eq!(
    output.status.code(),
    Some(EXIT_INTERRUPTED.into()),
    "{output:?}"
  );
  assert!(pty.echo_is_on(), "Ctrl-C の後に、エコーが戻っていない");
  assert_eq!(members(&record), ["Get", "Introspect"]);
  assert!(String::from_utf8_lossy(&output.stderr).contains("Ctrl-C"));
}

#[test]
fn unread_input_is_discarded_unless_the_line_was_read() {
  struct Case<'a> {
    name: &'a str,
    typed: &'a [u8],
    signal: Option<libc::c_int>,
    code: u8,
    left: &'a [u8],
  }
  let line_and_typeahead = [DUMMY_PASSWORD, b"\nnext"].concat();
  let cases = [
    Case {
      name: "SIGTERM",
      typed: b"dummy-part",
      signal: Some(libc::SIGTERM),
      code: EXIT_ERROR,
      left: b"",
    },
    Case {
      name: "SIGQUIT",
      typed: b"dummy-part",
      signal: Some(libc::SIGQUIT),
      code: EXIT_QUIT,
      left: b"",
    },
    Case {
      name: "SIGHUP",
      typed: b"dummy-part",
      signal: Some(libc::SIGHUP),
      code: EXIT_ERROR,
      left: b"",
    },
    // Ctrl-D を 2 回打つと、改行の前の EOF になる / Two Ctrl-Ds make an EOF before the newline
    Case {
      name: "EOF",
      typed: b"dummy-part\x04\x04dummy-rest",
      signal: None,
      code: EXIT_ERROR,
      left: b"",
    },
    Case {
      name: "success",
      typed: &line_and_typeahead,
      signal: None,
      code: EXIT_UNLOCKED,
      left: b"next",
    },
  ];
  for Case {
    name,
    typed,
    signal,
    code,
    left,
  } in cases
  {
    let bus = TestBus::start();
    let fake = FakeKeyring::start(&bus, FakeConfig::locked());
    let mut pty = Pty::open();
    let child = pty.spawn(bus.binary(&[]));
    pty.read_until(PROMPT);
    // 打った文字が入り終えるまで、このテストの子を止めておく。途中まで入った所で読み終えるのを防ぐ
    // Our own child stays stopped until everything is queued, so it cannot finish on a partial queue
    let pid = child.id() as libc::pid_t;
    unsafe { libc::kill(pid, libc::SIGSTOP) };
    pty.type_and_settle(typed);
    if let Some(signal) = signal {
      unsafe { libc::kill(pid, signal) };
    }
    unsafe { libc::kill(pid, libc::SIGCONT) };
    let output = wait_for_exit(child);
    fake.finish();
    assert_eq!(
      output.status.code(),
      Some(code.into()),
      "{name}: {output:?}"
    );
    assert!(pty.echo_is_on(), "{name}: エコーが戻っていない");
    assert_eq!(pty.leftover_input(), left, "{name}: 端末に残った入力が違う");
  }
}

#[test]
fn ctrl_z_at_the_prompt_does_not_suspend_and_the_line_is_still_read() {
  let bus = TestBus::start();
  let fake = FakeKeyring::start(&bus, FakeConfig::locked());
  let mut pty = Pty::open();
  // ジョブ制御のあるシェルから起動する。擬似端末から直に起動すると、プロセスグループが孤児になり、
  // カーネルが SIGTSTP で止めないので、確かめたことにならない。本体が止まると、sh は 148 で終わる。
  // sh は stderr を端末として使ってジョブ制御を始めるので、stderr も擬似端末につなぐ
  // Started from a shell with job control: spawned directly, its process group would be orphaned and
  // the kernel would never stop it on SIGTSTP, proving nothing. If it does stop, sh exits with 148.
  // sh sets up job control through stderr, so that goes to the pseudo-terminal as well
  let mut shell = bus.command("sh", &["-m", "-c", "\"$0\"; exit $?", BINARY]);
  shell.stderr(pty.slave.try_clone().unwrap());
  let child = pty.spawn(shell);
  let screen = pty.read_until(PROMPT);
  assert!(
    !screen.contains("job control"),
    "sh のジョブ制御が働いていない: {screen:?}"
  );
  // Ctrl-Z は、打ちかけの入力を端末に捨てさせる。その後に打った 1 行だけが読まれる
  // Ctrl-Z makes the terminal drop what was half typed; only the line typed after it is read
  let typed = [b"dummy-part\x1a", DUMMY_PASSWORD, b"\n"].concat();
  pty.master.write_all(&typed).unwrap();
  let output = wait_for_exit(child);
  let record = fake.finish();
  assert_eq!(
    output.status.code(),
    Some(EXIT_UNLOCKED.into()),
    "{output:?}"
  );
  assert!(record.mismatches.is_empty(), "{:?}", record.mismatches);
  assert!(pty.echo_is_on(), "終わった後に、エコーが戻っていない");
}

#[test]
fn dying_with_the_password_in_memory_leaves_no_core_dump() {
  // 解除の返事を待つ間(パスワードがメモリに在る)に Ctrl-\ で落とす。core dump を取らない環境では、
  // 守りが無くても通るので、prctl そのものは src/main.rs の単体のテストでも確かめる
  // Ctrl-\ while waiting for the unlock reply, with the password in memory. Where core dumps are off
  // anyway this passes regardless, so a unit test in src/main.rs checks the prctl itself too
  let bus = TestBus::start();
  let (arrived_tx, arrived) = mpsc::channel();
  let config = FakeConfig {
    delay: Duration::from_millis(300),
    arrived: Some(arrived_tx),
    ..FakeConfig::locked()
  };
  let fake = FakeKeyring::start(&bus, config);
  let mut pty = Pty::open();
  let child = pty.spawn(bus.binary(&[]));
  pty.read_until(PROMPT);
  pty
    .master
    .write_all(&[DUMMY_PASSWORD, b"\n"].concat())
    .unwrap();
  while arrived
    .recv_timeout(PATIENCE)
    .expect("解除の呼び出しが偽の相手に届かない")
    != UNLOCK_METHOD
  {}
  pty.master.write_all(b"\x1c").unwrap();
  let status = wait_for_exit(child).status;
  fake.finish();
  assert_eq!(status.signal(), Some(libc::SIGQUIT), "{status:?}");
  assert!(!status.core_dumped(), "core dump が作られた");
}
