//! 偽の Secret Service を、テストだけの dbus-daemon の上に立てて、本体の道を確かめる。
//! Runs the real flow against a fake Secret Service on a test-only dbus-daemon.
//!
//! 生きているセッションバスと鍵束には触らない。dbus-daemon は一時ディレクトリの専用の設定で起動し、
//! 接続はそのアドレスにだけ張る。本体のバイナリを起動するときも、DBUS_SESSION_BUS_ADDRESS と
//! XDG_RUNTIME_DIR をテストのバスに向ける。パスワードは意味の無いダミーである。
//! Never touches the live session bus or keyring: dbus-daemon runs from a private config in a temp
//! directory and every connection goes to that address only. The binary is started with
//! DBUS_SESSION_BUS_ADDRESS and XDG_RUNTIME_DIR pointed at the test bus. The password is a dummy.

use std::ffi::CString;
use std::io::{BufRead, BufReader};
use std::path::PathBuf;
use std::process::{Child, ChildStdout, Command, Output, Stdio};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::Duration;

use dbus::arg::{RefArg, Variant};
use dbus::channel::Channel;
use dbus::message::MessageType;
use dbus::strings::{ErrorName, Path};
use dbus::Message;
use keyring_unlock::{
  run, Mode, COLLECTION_INTERFACE, EXIT_ERROR, EXIT_LOCKED, EXIT_NO_INTERNAL, EXIT_UNLOCKED,
  INTERNAL_INTERFACE, LOGIN_PATH, SERVICE, SERVICE_INTERFACE, SERVICE_PATH, UNLOCK_METHOD,
};

const DUMMY_PASSWORD: &[u8] = b"dummy-password-for-tests";
const WRONG_PASSWORD: &[u8] = b"not-the-dummy";
const SESSION_PATH: &str = "/org/freedesktop/secrets/session/fake1";
const NO_WARN: Duration = Duration::from_secs(600);

static BUS_COUNTER: AtomicUsize = AtomicUsize::new(0);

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
    let dir = std::env::temp_dir().join(format!(
      "keyring-unlock-test-{}-{}",
      std::process::id(),
      BUS_COUNTER.fetch_add(1, Ordering::SeqCst)
    ));
    std::fs::create_dir_all(&dir).unwrap();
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
    Command::new(env!("CARGO_BIN_EXE_keyring-unlock-dbus"))
      .args(args)
      .env("DBUS_SESSION_BUS_ADDRESS", &self.address)
      .env("XDG_RUNTIME_DIR", &self.dir)
      .env_remove("DBUS_STARTER_ADDRESS")
      .stdin(Stdio::null())
      .output()
      .unwrap()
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
}

impl FakeConfig {
  fn locked() -> FakeConfig {
    FakeConfig {
      locked: true,
      introspect_internal: true,
      serve_internal: true,
      delay: Duration::ZERO,
      error_on_unlock: false,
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
        record_in.lock().unwrap().calls.push((sender, member));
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
  let config = FakeConfig {
    delay: Duration::from_millis(1500),
    ..FakeConfig::locked()
  };
  let fake = FakeKeyring::start(&bus, config);
  let child = Command::new(env!("CARGO_BIN_EXE_keyring-unlock-dbus"))
    .arg("--check")
    .env("DBUS_SESSION_BUS_ADDRESS", &bus.address)
    .env("XDG_RUNTIME_DIR", &bus.dir)
    .env_remove("DBUS_STARTER_ADDRESS")
    .stdin(Stdio::null())
    .stdout(Stdio::piped())
    .stderr(Stdio::piped())
    .spawn()
    .unwrap();
  thread::sleep(Duration::from_millis(500));
  // 送り先は、このテストが起動した子の PID だけ / Signals only the child this test started
  unsafe { libc::kill(child.id() as libc::pid_t, libc::SIGHUP) };
  let output = child.wait_with_output().unwrap();
  let record = fake.finish();
  assert_eq!(record.alive_at_reply, [true], "{record:?}");
  assert_eq!(members(&record), ["Get"]);
  assert_eq!(output.status.code(), Some(EXIT_ERROR.into()), "{output:?}");
  assert!(String::from_utf8_lossy(&output.stderr).contains("SIGHUP"));
}
