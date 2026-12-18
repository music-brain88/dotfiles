//! HTTP の口の通しのテスト。待つのは 127.0.0.1 だけで、ポートは OS に選ばせる。
//! 前半は実際のバイナリを `serve` で起動する。後半は、時間や接続の数の上限を縮めるために、ライブラリの
//! `http::Server` を別のスレッドで動かす。
//! End-to-end tests of the HTTP endpoint, on 127.0.0.1 with a port chosen by the OS. The first half spawns the
//! real binary with `serve`; the second runs `http::Server` in a thread, to shrink its time and connection limits.

use std::fs;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use claudia_memory::endpoint::{Endpoint, MAX_BODY_BYTES};
use claudia_memory::gate::Gate;
use claudia_memory::http::{Limits, Server};
use claudia_memory::store::{FsStore, RelPath, Store, StoreError, StoreLock};
use claudia_memory::token::Token;
use serde_json::{json, Value};

const TOKEN: &str = "test-token-0123456789abcdef0123456789abcdef";
const REMEMBER: &str = "claudia_memory_remember";
static COUNTER: AtomicUsize = AtomicUsize::new(0);

/// 一時フォルダの小さな AgentMemory と、トークンのファイル。 / A small AgentMemory and a token file, in a temp folder.
struct Fixture {
  base: PathBuf,
}

impl Fixture {
  fn new() -> Fixture {
    let n = COUNTER.fetch_add(1, Ordering::SeqCst);
    let base = std::env::temp_dir().join(format!("claudia-memory-http-{}-{n}", std::process::id()));
    let _ = fs::remove_dir_all(&base);
    let fx = Fixture { base };
    fx.write(
      "AgentMemory/core/MEMORY.md",
      "# Core\n\n- [Values](values.md)\n",
    );
    fx.write("AgentMemory/core/values.md", "誠実さ。\n");
    fx.write("AgentMemory/home/MEMORY.md", "# Home\n\n## 受信箱\n\n");
    fx.write(
      "AgentMemory/dotfiles/MEMORY.md",
      "# dotfiles\n\n## 受信箱\n\n",
    );
    fx.write(
      "AgentMemory/workbench/obsidian/_reachability.md",
      "置き場\n",
    );
    fx.write("token", &format!("{TOKEN}\n"));
    fx
  }

  fn write(&self, rel: &str, body: &str) {
    let path = self.base.join(rel);
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, body).unwrap();
  }

  fn root(&self) -> PathBuf {
    self.base.join("AgentMemory")
  }

  /// AgentMemory の全部のファイルと中身。 / Every file in AgentMemory with its content.
  fn snapshot(&self) -> Vec<(PathBuf, String)> {
    fn walk(dir: &Path, found: &mut Vec<(PathBuf, String)>) {
      for entry in fs::read_dir(dir).unwrap() {
        let path = entry.unwrap().path();
        if path.is_dir() {
          walk(&path, found);
        } else {
          let body = fs::read_to_string(&path).unwrap();
          found.push((path, body));
        }
      }
    }
    let mut found = Vec::new();
    walk(&self.root(), &mut found);
    found.sort();
    found
  }

  fn serve(&self, extra: &[&str]) -> Serving {
    let mut command = Command::new(env!("CARGO_BIN_EXE_claudia-memory"));
    command
      .args(["serve", "--port", "0", "--root"])
      .arg(self.root())
      .arg("--token-file")
      .arg(self.base.join("token"))
      .args(extra);
    Serving::spawn(command)
  }
}

impl Drop for Fixture {
  fn drop(&mut self) {
    let _ = fs::remove_dir_all(&self.base);
  }
}

/// 起動した `serve`。標準エラーは別のスレッドで集め続ける。 / A running `serve`; a thread keeps collecting stderr.
struct Serving {
  child: Child,
  address: SocketAddr,
  collector: Option<thread::JoinHandle<Vec<String>>>,
}

impl Serving {
  fn spawn(mut command: Command) -> Serving {
    let mut child = command
      .stdin(Stdio::null())
      .stdout(Stdio::null())
      .stderr(Stdio::piped())
      .spawn()
      .unwrap();
    let mut lines = BufReader::new(child.stderr.take().unwrap()).lines();
    let first = lines.next().expect("serve exited at startup").unwrap();
    let address = first
      .strip_prefix("claudia-memory: http listening=")
      .unwrap_or_else(|| panic!("unexpected first line: {first}"))
      .parse()
      .unwrap();
    let collector = thread::spawn(move || lines.map_while(Result::ok).collect());
    Serving {
      child,
      address,
      collector: Some(collector),
    }
  }

  fn post(&self, message: &Value) -> Answer {
    post(self.address, message)
  }

  /// 止めて、起動の行より後に出たログを返す。 / Stops the server and returns the log after the startup line.
  fn stop(mut self) -> Vec<String> {
    self.child.kill().unwrap();
    self.child.wait().unwrap();
    self.collector.take().unwrap().join().unwrap()
  }
}

impl Drop for Serving {
  fn drop(&mut self) {
    let _ = self.child.kill();
    let _ = self.child.wait();
  }
}

#[derive(Debug)]
struct Answer {
  status: u16,
  head: String,
  body: String,
}

impl Answer {
  fn json(&self) -> Value {
    serde_json::from_str(&self.body).unwrap_or_else(|_| panic!("not JSON: {self:?}"))
  }

  fn text(&self) -> String {
    let json = self.json();
    json["result"]["content"][0]["text"]
      .as_str()
      .unwrap()
      .to_string()
  }
}

fn connect(address: SocketAddr) -> TcpStream {
  let stream = TcpStream::connect(address).unwrap();
  let patience = Some(Duration::from_secs(20));
  stream.set_read_timeout(patience).unwrap();
  stream.set_write_timeout(patience).unwrap();
  stream
}

fn read_answer(stream: &mut TcpStream) -> Answer {
  let mut raw = Vec::new();
  stream.read_to_end(&mut raw).unwrap();
  parse_answer(raw)
}

fn parse_answer(raw: Vec<u8>) -> Answer {
  let raw = String::from_utf8(raw).unwrap();
  let (head, body) = raw
    .split_once("\r\n\r\n")
    .unwrap_or_else(|| panic!("no HTTP reply: {raw:?}"));
  Answer {
    status: head.split(' ').nth(1).unwrap().parse().unwrap(),
    head: head.to_string(),
    body: body.to_string(),
  }
}

fn request(address: SocketAddr, raw: &[u8]) -> Answer {
  let mut stream = connect(address);
  stream.write_all(raw).unwrap();
  read_answer(&mut stream)
}

fn raw_post(token: &str, body: &str) -> String {
  format!(
    "POST /mcp HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer {token}\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
    body.len()
  )
}

fn post(address: SocketAddr, message: &Value) -> Answer {
  request(address, raw_post(TOKEN, &message.to_string()).as_bytes())
}

fn rpc(method: &str, params: Value) -> Value {
  json!({ "jsonrpc": "2.0", "id": 1, "method": method, "params": params })
}

fn call(tool: &str, arguments: Value) -> Value {
  rpc(
    "tools/call",
    json!({ "name": tool, "arguments": arguments }),
  )
}

fn recall(path: &str) -> Value {
  call("claudia_memory_recall", json!({ "path": path }))
}

fn memory(name: &str) -> Value {
  json!({
    "name": name, "description": "SECRET-DESCRIPTION", "type": "reference", "kind": "fact",
    "subject": "tool", "scope": "global", "authority": "observed", "body": "SECRET-BODY"
  })
}

fn tool_names(answer: &Answer) -> Vec<String> {
  let json = answer.json();
  let tools = json["result"]["tools"].as_array().unwrap();
  tools
    .iter()
    .map(|t| t["name"].as_str().unwrap().to_string())
    .collect()
}

// ---- 実際のバイナリ / the real binary ----

#[test]
fn requests_without_the_right_token_get_401_and_leave_a_log_line() {
  let fx = Fixture::new();
  let serving = fx.serve(&[]);
  let body = recall("core/values.md").to_string();
  let wrong = TOKEN.replace("test", "tess");
  let without = format!(
    "POST /mcp HTTP/1.1\r\nHost: x\r\nContent-Length: {}\r\n\r\n{body}",
    body.len()
  );
  for raw in [without, raw_post(&wrong, &body), raw_post("", &body)] {
    let answer = request(serving.address, raw.as_bytes());
    assert_eq!(answer.status, 401);
    assert!(answer.head.contains("WWW-Authenticate: Bearer"));
    assert!(!answer.body.contains("誠実さ"));
  }
  let log = serving.stop();
  assert_eq!(
    log,
    ["claudia-memory: http result=refused status=401 reason=token"; 3]
  );
}

#[test]
fn a_client_can_shake_hands_list_tools_and_recall() {
  let fx = Fixture::new();
  let serving = fx.serve(&[]);
  let hello = rpc(
    "initialize",
    json!({ "protocolVersion": "2025-06-18", "capabilities": {} }),
  );
  let answer = serving.post(&hello);
  assert_eq!(answer.status, 200);
  assert!(answer.head.contains("Content-Type: application/json"));
  assert_eq!(answer.json()["result"]["protocolVersion"], "2025-06-18");
  let ready = json!({ "jsonrpc": "2.0", "method": "notifications/initialized" });
  let answer = serving.post(&ready);
  assert_eq!((answer.status, answer.body.as_str()), (202, ""));
  let answer = serving.post(&rpc("tools/list", json!({})));
  assert_eq!(tool_names(&answer), ["claudia_memory_recall"]);
  assert!(serving
    .post(&recall("core/values.md"))
    .text()
    .contains("誠実さ"));
  let get = format!(
    "GET /mcp HTTP/1.1\r\nAuthorization: Bearer {TOKEN}\r\nAccept: text/event-stream\r\n\r\n"
  );
  let answer = request(serving.address, get.as_bytes());
  assert_eq!(answer.status, 405);
  assert!(answer.head.contains("Allow: POST"));
}

#[test]
fn only_127_0_0_1_is_listened_on() {
  let fx = Fixture::new();
  let serving = fx.serve(&[]);
  assert_eq!(serving.address.ip().to_string(), "127.0.0.1");
  // 0.0.0.0 で待っていれば、127.0.0.2 にもつながる。 / Listening on 0.0.0.0 would answer on 127.0.0.2 as well.
  assert!(TcpStream::connect(("127.0.0.2", serving.address.port())).is_err());
}

#[test]
fn every_write_is_refused_by_default() {
  let fx = Fixture::new();
  let before = fx.snapshot();
  let serving = fx.serve(&[]);
  let revise = json!({ "path": "core/values.md", "version": "sha256:0", "body": "x" });
  let propose = json!({ "target": "values", "change": "x", "reason": "y" });
  for message in [
    call(REMEMBER, memory("a")),
    call("claudia_memory_revise", revise),
    call("claudia_memory_propose_core_change", propose),
  ] {
    assert_eq!(serving.post(&message).json()["error"]["code"], -32602);
  }
  assert_eq!(fx.snapshot(), before);
  assert!(serving
    .stop()
    .iter()
    .all(|l| l.ends_with("result=refused reason=not-enabled")));
}

#[test]
fn an_enabled_remember_writes_to_home_only_and_the_log_carries_no_content() {
  let fx = Fixture::new();
  let serving = fx.serve(&["--enable", REMEMBER]);
  let tools = serving.post(&rpc("tools/list", json!({})));
  assert_eq!(tool_names(&tools), ["claudia_memory_recall", REMEMBER]);
  let answer = serving.post(&call(REMEMBER, memory("cafe-wifi")));
  assert_eq!(answer.json()["result"]["isError"], false);
  let before = fx.snapshot();
  for branch in [
    json!("dotfiles"),
    json!("core"),
    json!(""),
    json!(1),
    json!(["home"]),
  ] {
    let mut elsewhere = memory("elsewhere");
    elsewhere["branch"] = branch;
    let answer = serving.post(&call(REMEMBER, elsewhere));
    assert_eq!(answer.json()["result"]["isError"], true);
  }
  let batch = json!([call(REMEMBER, memory("in-a-batch"))]);
  assert_eq!(serving.post(&batch).status, 400);
  assert_eq!(fx.snapshot(), before);
  let log = serving.stop();
  assert_eq!(
    log[0],
    "claudia-memory: call tool=claudia_memory_remember result=ok path=home/cafe-wifi.md"
  );
  assert_eq!(log.len(), 7, "{log:?}");
  let log = log.join("\n");
  assert!(!log.contains("SECRET") && !log.contains(TOKEN), "{log}");
}

/// 大きすぎる本文は、読み切らずに断る。相手が送り続けていても、返事は届く。
/// An oversized body is refused without reading it through, and the reply arrives while the client still sends.
#[test]
fn an_oversized_body_is_refused_and_the_reply_still_arrives() {
  let fx = Fixture::new();
  let serving = fx.serve(&[]);
  let big = "a".repeat(MAX_BODY_BYTES + 1);
  assert_eq!(
    request(serving.address, raw_post(TOKEN, &big).as_bytes()).status,
    413
  );
  let padded = format!(
    "{}{}",
    " ".repeat(MAX_BODY_BYTES - 200),
    rpc("ping", json!({}))
  );
  assert_eq!(
    request(serving.address, raw_post(TOKEN, &padded).as_bytes()).status,
    200
  );
  let head = format!(
    "POST /mcp HTTP/1.1\r\nAuthorization: Bearer {TOKEN}\r\nX: {}",
    "a".repeat(20_000)
  );
  assert_eq!(request(serving.address, head.as_bytes()).status, 431);
}

#[test]
fn startup_is_refused_for_bad_tokens_and_bad_arguments_without_showing_the_token() {
  let fx = Fixture::new();
  fx.write("empty", "\n");
  fx.write("short", "SHORT-TOKEN");
  let run = |args: &[&str]| {
    let output = Command::new(env!("CARGO_BIN_EXE_claudia-memory"))
      .args(["serve", "--port", "0", "--root"])
      .arg(fx.root())
      .args(args)
      .output()
      .unwrap();
    (
      output.status.code(),
      String::from_utf8(output.stderr).unwrap(),
    )
  };
  let path = |name: &str| fx.base.join(name).to_str().unwrap().to_string();
  let good = path("token");
  for args in [
    vec![],
    vec!["--token-file", &path("empty")],
    vec!["--token-file", &path("short")],
    vec!["--token-file", &path("missing")],
    vec!["--token-file", &good, "--enable", "claudia_memory_revise"],
    vec![
      "--token-file",
      &good,
      "--enable",
      "claudia_memory_propose_core_change",
    ],
    vec!["--token-file", &good, "--port", "70000"],
    vec!["--token-file", &good, "--host", "0.0.0.0"],
  ] {
    let (code, stderr) = run(&args);
    assert_eq!(code, Some(2), "{args:?}: {stderr}");
    assert!(!stderr.contains("SHORT-TOKEN") && !stderr.contains(TOKEN));
  }
}

/// 記述子が足りなくなっても、止まらず、空回りもせず、空いたら答える。
/// Running out of descriptors neither stops the server nor makes it spin; it answers again once some are free.
#[test]
fn running_out_of_file_descriptors_is_survived() {
  let fx = Fixture::new();
  let mut command = Command::new("sh");
  command
    .args(["-c", "ulimit -n 8; exec \"$0\" \"$@\""])
    .arg(env!("CARGO_BIN_EXE_claudia-memory"))
    .args(["serve", "--port", "0", "--root"])
    .arg(fx.root())
    .arg("--token-file")
    .arg(fx.base.join("token"));
  let serving = Serving::spawn(command);
  let idle: Vec<TcpStream> = (0..7).map(|_| connect(serving.address)).collect();
  thread::sleep(Duration::from_millis(500));
  let ticks = cpu_ticks(serving.child.id());
  thread::sleep(Duration::from_secs(1));
  // 1 tick は 10 ミリ秒。空回りしていれば、1 秒で 100 tick ほど使う。
  // One tick is 10 ms; a spinning loop would use about 100 of them in a second.
  assert!(cpu_ticks(serving.child.id()) - ticks < 30);
  drop(idle);
  // サーバーが切断に気づいて記述子を閉じるまでは、受け取れても記憶のファイルを開けないことがある。
  // Until the server notices the hang-ups and closes them, it may accept a request yet fail to open the memory.
  let start = Instant::now();
  while !post_when_free(serving.address, &recall("core/values.md"))
    .text()
    .contains("誠実さ")
  {
    assert!(
      start.elapsed() < Duration::from_secs(15),
      "the server never recovered"
    );
    thread::sleep(Duration::from_millis(20));
  }
  let log = serving.stop();
  // 回数の上限は見ない。聞き直しのあいだに受け取りが通ると、次の失敗はまたログに出るためである。続けて失敗する
  // 間に 1 行しか出さないことは `failing_accepts_are_waited_out_and_logged_once` が確かめる。
  // No upper bound: an accept that succeeds during the retries lets the next failure be logged again. That a row
  // of failures logs one line is covered by `failing_accepts_are_waited_out_and_logged_once`.
  assert!(
    log.iter().any(|l| l.contains("http accept=failed")),
    "{log:?}"
  );
}

fn cpu_ticks(pid: u32) -> u64 {
  let stat = fs::read_to_string(format!("/proc/{pid}/stat")).unwrap();
  let fields: Vec<&str> = stat
    .rsplit(')')
    .next()
    .unwrap()
    .split_whitespace()
    .collect();
  fields[11].parse::<u64>().unwrap() + fields[12].parse::<u64>().unwrap()
}

// ---- 上限を縮めたサーバー / a server with shrunken limits ----

type Log = Arc<Mutex<Vec<String>>>;

fn limits(read_ms: u64, connections: usize) -> Limits {
  Limits {
    read: Duration::from_millis(read_ms),
    connections,
    ..Limits::default()
  }
}

/// 別のスレッドでサーバーを動かす。`failures` 回だけ、accept を先に失敗させる。
/// Runs a server in a thread; `accept` fails `failures` times before it starts working.
fn start(
  fx: &Fixture,
  store: impl Store + Send + Sync + 'static,
  limits: Limits,
  mut failures: usize,
) -> (SocketAddr, Log) {
  start_accepting(fx, store, limits, move |listener| {
    if failures > 0 {
      failures -= 1;
      return Err(io::Error::from_raw_os_error(24)); // EMFILE
    }
    listener.accept().map(|(stream, _)| stream)
  })
}

/// 別のスレッドで、接続の受け取り方を差し替えたサーバーを動かす。
/// Runs a server in a thread with its way of accepting connections replaced.
fn start_accepting(
  fx: &Fixture,
  store: impl Store + Send + Sync + 'static,
  limits: Limits,
  mut accept: impl FnMut(&TcpListener) -> io::Result<TcpStream> + Send + 'static,
) -> (SocketAddr, Log) {
  let listener = TcpListener::bind("127.0.0.1:0").unwrap();
  let address = listener.local_addr().unwrap();
  let token = Token::read(&fx.base.join("token")).ok().unwrap();
  let mut gate = Gate::read_only();
  gate.enable(REMEMBER).unwrap();
  let log = Log::default();
  let sink = log.clone();
  thread::spawn(move || {
    let endpoint = Endpoint { token, gate };
    Server {
      endpoint: &endpoint,
      store: &store,
      today: &|| "2026-12-17".to_string(),
      log: &|line| sink.lock().unwrap().push(line.to_string()),
      limits,
    }
    .run_with(|| accept(&listener))
  });
  (address, log)
}

/// 枠が空くまで試し直しながら送る。枠は、相手が返事を読み終えた少し後に戻るためである。
/// Sends, retrying while the server is busy: a slot returns slightly after its client has read the reply.
fn post_when_free(address: SocketAddr, message: &Value) -> Answer {
  let raw = raw_post(TOKEN, &message.to_string());
  let start = Instant::now();
  loop {
    let mut stream = connect(address);
    let mut reply = Vec::new();
    let sent = stream.write_all(raw.as_bytes());
    let read = sent.and_then(|()| stream.read_to_end(&mut reply));
    let busy = read.is_err() || reply.starts_with(b"HTTP/1.1 503 ");
    if !busy {
      return parse_answer(reply);
    }
    assert!(
      start.elapsed() < Duration::from_secs(15),
      "the slot never came back"
    );
    thread::sleep(Duration::from_millis(20));
  }
}

const BUSY: &str = "http result=refused status=503 reason=busy";

/// 枠がいっぱいで断った行を除いたログ。 / The log without the lines about being busy.
fn log_without_busy(log: &Log) -> Vec<String> {
  let log = log.lock().unwrap();
  log.iter().filter(|l| *l != BUSY).cloned().collect()
}

fn fs_store(fx: &Fixture) -> FsStore {
  FsStore::open(&fx.root()).ok().unwrap()
}

/// 1 バイトずつ送り続けて、サーバーが切るまでの時間と、届いた返事を返す。
/// Sends byte by byte until the server gives up; returns how long that took and what was answered.
fn trickle(address: SocketAddr, head: &str) -> (Duration, String) {
  let mut stream = connect(address);
  stream.write_all(head.as_bytes()).unwrap();
  let start = Instant::now();
  let mut reader = stream.try_clone().unwrap();
  let answer = thread::spawn(move || {
    let mut raw = [0; 64];
    let n = reader.read(&mut raw).unwrap_or(0);
    (
      Instant::now(),
      String::from_utf8_lossy(&raw[..n]).to_string(),
    )
  });
  while !answer.is_finished() && start.elapsed() < Duration::from_secs(15) {
    let _ = stream.write_all(b"a");
    thread::sleep(Duration::from_millis(50));
  }
  let (answered, text) = answer.join().unwrap();
  (answered - start, text)
}

#[test]
fn a_client_trickling_bytes_is_cut_off_at_the_deadline_of_the_whole_request() {
  let fx = Fixture::new();
  let body =
    format!("POST /mcp HTTP/1.1\r\nAuthorization: Bearer {TOKEN}\r\nContent-Length: 1000\r\n\r\n");
  for head in ["POST /mcp HTTP/1.1\r\nX: ", body.as_str()] {
    let (address, _) = start(&fx, fs_store(&fx), limits(600, 1), 0);
    let (took, answer) = trickle(address, head);
    assert!(answer.starts_with("HTTP/1.1 408 "), "{answer:?}");
    assert!((400..5000).contains(&took.as_millis()), "{took:?}");
    // 枠は 1 つしかない。戻れば、次の要求に答える。 / There is a single slot; once it is back, requests are answered.
    assert_eq!(post_when_free(address, &rpc("ping", json!({}))).status, 200);
  }
}

#[test]
fn connections_over_the_limit_are_refused_at_once_and_slots_come_back() {
  let fx = Fixture::new();
  let (address, log) = start(&fx, fs_store(&fx), limits(60_000, 2), 0);
  // 途中で切れた接続の枠は、期限 (60 秒) を待たずに戻る。戻らなければ、次の回で枠を全部は取れない。
  // Slots of broken connections return without waiting for the deadline (60 seconds); if one did not, the next
  // round could not take them all.
  for _ in 0..3 {
    let mut idle = hold_every_slot(address, 2);
    for stream in &mut idle {
      stream.write_all(b"POST /mcp HTTP/1.1\r\n").unwrap();
    }
    let start = Instant::now();
    assert_eq!(read_answer(&mut connect(address)).status, 503);
    assert!(start.elapsed() < Duration::from_secs(5));
  }
  assert_eq!(post_when_free(address, &rpc("ping", json!({}))).status, 200);
  assert!(log_without_busy(&log).is_empty());
}

/// 枠が無くて断るときも、既に届いている要求は読み捨てるので、503 は最後まで届く。要求の全体が届いたことを
/// `peek` で確かめてからサーバーに渡し、届く順序で結果が変わらないようにする。
/// A request that has already arrived is discarded before refusing it for lack of a slot, so the 503 gets through
/// whole. `peek` confirms that all of it is there before the server gets the connection, so timing plays no part.
#[test]
fn a_client_refused_for_lack_of_a_slot_can_read_the_whole_503() {
  let fx = Fixture::new();
  let request = raw_post(TOKEN, &"a".repeat(20_000));
  let size = request.len();
  let mut accepted = 0;
  let (address, _) = start_accepting(&fx, fs_store(&fx), limits(60_000, 1), move |listener| {
    let (stream, _) = listener.accept()?;
    accepted += 1;
    if accepted == 2 {
      let mut arrived = vec![0; size];
      while stream.peek(&mut arrived)? < size {
        thread::sleep(Duration::from_millis(1));
      }
    }
    Ok(stream)
  });
  let _holding_the_only_slot = connect(address);
  let mut refused = connect(address);
  refused.write_all(request.as_bytes()).unwrap();
  let answer = read_answer(&mut refused);
  assert_eq!((answer.status, answer.body.as_str()), (503, "busy\n"));
}

/// `slots` 個の枠を全部取った接続を返す。閉じたばかりの接続の枠は、サーバーが切断に気づくまで戻らないので、
/// 全部取れるまでやり直す。サーバーは 1 つのスレッドで、届いた順に受け取って断る。そのため、最後に繋いだ
/// `probe` が 503 を読めた時点で、先に繋いだ接続への 503 も、在ればもう届いている。待ち時間の長さで判断しない。
/// Returns connections holding all `slots` slots. The slot of a connection just closed is not back until the server
/// notices, so this retries until it has them all. One thread accepts and refuses in order of arrival: once
/// `probe`, connected last, has read its 503, any 503 for the earlier ones has arrived too. No timing is guessed.
fn hold_every_slot(address: SocketAddr, slots: usize) -> Vec<TcpStream> {
  let start = Instant::now();
  loop {
    let mut held: Vec<TcpStream> = (0..slots).map(|_| connect(address)).collect();
    // 枠を取れてしまった `probe` には、何も返らない。 / A `probe` that got a slot hears nothing back.
    let mut probe = connect(address);
    probe
      .set_read_timeout(Some(Duration::from_secs(1)))
      .unwrap();
    let mut reply = Vec::new();
    let refused = probe.read_to_end(&mut reply).is_ok() && reply.starts_with(b"HTTP/1.1 503 ");
    let all_held = refused
      && held.iter_mut().all(|stream| {
        stream.set_nonblocking(true).unwrap();
        let silent = stream
          .read(&mut [0; 16])
          .is_err_and(|e| e.kind() == io::ErrorKind::WouldBlock);
        stream.set_nonblocking(false).unwrap();
        silent
      });
    if all_held {
      return held;
    }
    assert!(
      start.elapsed() < Duration::from_secs(15),
      "the slots never came back"
    );
    // ここで閉じる接続の枠も戻るまで間を空ける。空けないと、次の回を自分でふさぐ。
    // Let the slots of these connections return too, or they would block the next round.
    drop((held, probe));
    thread::sleep(Duration::from_millis(100));
  }
}

/// 決めた回数だけ、ロックを持ったまま書き込みの途中で panic する保存先。
/// A store that panics mid-write, with the lock held, a given number of times.
struct Panicky {
  inner: FsStore,
  fuses: AtomicUsize,
}

impl Store for Panicky {
  fn read(&self, path: &RelPath) -> Result<String, StoreError> {
    self.inner.read(path)
  }
  fn exists(&self, path: &RelPath) -> bool {
    self.inner.exists(path)
  }
  fn markdown_files(&self) -> Vec<RelPath> {
    self.inner.markdown_files()
  }
  fn lock(&self) -> Result<StoreLock, StoreError> {
    self.inner.lock()
  }
  fn create(&self, path: &RelPath, body: &str) -> Result<(), StoreError> {
    let left = self.fuses.load(Ordering::SeqCst);
    if left > 0 {
      self.fuses.store(left - 1, Ordering::SeqCst);
      panic!("書き込みの途中で止まる");
    }
    self.inner.create(path, body)
  }
  fn replace(&self, path: &RelPath, body: &str) -> Result<(), StoreError> {
    self.inner.replace(path, body)
  }
  fn undo_create(&self, path: &RelPath) {
    self.inner.undo_create(path)
  }
}

#[test]
fn a_panic_costs_one_request_and_neither_the_server_nor_the_lock() {
  let fx = Fixture::new();
  let store = Panicky {
    inner: fs_store(&fx),
    fuses: AtomicUsize::new(3),
  };
  let (address, log) = start(&fx, store, limits(5000, 1), 0);
  for _ in 0..3 {
    let answer = post_when_free(address, &call(REMEMBER, memory("a")));
    assert_eq!((answer.status, answer.body.as_str()), (500, "panic\n"));
  }
  let answer = post_when_free(address, &call(REMEMBER, memory("a")));
  assert_eq!(answer.json()["result"]["isError"], false);
  let log = log_without_busy(&log);
  assert_eq!(log[..3], ["http result=refused status=500 reason=panic"; 3]);
  assert_eq!(
    log[3],
    "call tool=claudia_memory_remember result=ok path=home/a.md"
  );
}

#[test]
fn failing_accepts_are_waited_out_and_logged_once() {
  let fx = Fixture::new();
  let begun = Instant::now();
  let (address, log) = start(&fx, fs_store(&fx), limits(5000, 8), 5);
  assert_eq!(post(address, &rpc("ping", json!({}))).status, 200);
  assert!(begun.elapsed() >= Duration::from_millis(500));
  assert_eq!(log.lock().unwrap().len(), 1);
}

#[test]
fn simultaneous_writes_do_not_lose_inbox_lines() {
  let fx = Fixture::new();
  let (address, _) = start(&fx, fs_store(&fx), limits(20_000, 8), 0);
  let writers: Vec<_> = (0..8)
    .map(|n| thread::spawn(move || post(address, &call(REMEMBER, memory(&format!("m{n}"))))))
    .collect();
  for writer in writers {
    assert_eq!(writer.join().unwrap().json()["result"]["isError"], false);
  }
  let index = fs::read_to_string(fx.root().join("home/MEMORY.md")).unwrap();
  for n in 0..8 {
    assert!(index.contains(&format!("(m{n}.md)")), "{index}");
  }
}

// ---- ノートと下書き (実際のバイナリ) / notes and drafts (the real binary) ----

const DRAFT: &str = "claudia_memory_draft";

fn instructions(answer: &Answer) -> String {
  answer.json()["result"]["instructions"]
    .as_str()
    .unwrap()
    .to_string()
}

/// 下書きの置き場にあるファイルの名前。 / The file names in the drafts folder.
fn names_in(dir: &Path) -> Vec<String> {
  let mut names: Vec<String> = fs::read_dir(dir)
    .unwrap()
    .map(|e| e.unwrap().file_name().into_string().unwrap())
    .collect();
  names.sort();
  names
}

#[test]
fn drafts_over_http_need_both_the_folder_and_enable() {
  let fx = Fixture::new();
  fx.write("Vault/FleetingNotes/Fleeting-Example.md", "走り書き\n");
  let folder = fx.base.join("Vault/FleetingNotes");
  let drafts_dir = folder.display().to_string();
  let draft = call(DRAFT, json!({ "title": "下書き", "body": "SECRET-BODY" }));
  let list = rpc("tools/list", json!({}));
  let init = rpc("initialize", json!({}));
  let before = fx.snapshot();

  // 置き場だけ渡しても、有効にしなければ拒否され、一覧にも出ない
  // A drafts folder alone is refused and unlisted until the tool is enabled
  let serving = fx.serve(&["--drafts-dir", &drafts_dir]);
  assert_eq!(tool_names(&serving.post(&list)), ["claudia_memory_recall"]);
  assert_eq!(serving.post(&draft).json()["error"]["code"], -32602);
  assert_eq!(
    serving.stop(),
    [format!(
      "claudia-memory: call tool={DRAFT} result=refused reason=not-enabled"
    )]
  );

  // 有効にしても、置き場が無ければ使えず、説明文にも出ない
  // Enabled without a drafts folder, it is still unusable and left out of the instructions
  let serving = fx.serve(&["--enable", DRAFT]);
  assert_eq!(tool_names(&serving.post(&list)), ["claudia_memory_recall"]);
  assert!(instructions(&serving.post(&init))
    .ends_with(" ただし、この口で使えるツールは claudia_memory_recall だけである。"));
  assert_eq!(serving.post(&draft).json()["error"]["code"], -32602);
  assert_eq!(
    serving.stop(),
    [format!(
      "claudia-memory: call tool={DRAFT} result=refused reason=not-configured"
    )]
  );
  assert_eq!(names_in(&folder), ["Fleeting-Example.md"]);

  // 両方そろえば、新しいファイルを 1 つ置く。記録に本文は出ない。
  // With both, one new file is placed; the log carries no body
  let serving = fx.serve(&["--enable", DRAFT, "--drafts-dir", &drafts_dir]);
  assert_eq!(
    tool_names(&serving.post(&list)),
    ["claudia_memory_recall", DRAFT]
  );
  let text = instructions(&serving.post(&init));
  assert!(
    text.contains("claudia_memory_draft で下書きの置き場"),
    "{text}"
  );
  assert!(text.ends_with(
    " ただし、この口で使えるツールは claudia_memory_recall、claudia_memory_draft だけである。"
  ));
  let answer = serving.post(&draft);
  assert_eq!(answer.json()["result"]["isError"], false, "{answer:?}");
  let log = serving.stop();
  let names = names_in(&folder);
  assert_eq!(names.len(), 2);
  let placed = names.iter().find(|n| n.starts_with("Draft-")).unwrap();
  assert!(placed.ends_with("-下書き.md"), "{placed}");
  assert_eq!(
    log,
    [format!(
      "claudia-memory: call tool={DRAFT} result=ok path={placed}"
    )]
  );
  assert_eq!(fx.snapshot(), before);
}

#[test]
fn notes_are_readable_over_http_and_withheld_ones_are_not() {
  let fx = Fixture::new();
  fx.write(
    "Vault/ResearchNotes/Session-Example.md",
    "---\ndate: 2026-12-18\n---\n読めるノート\n",
  );
  fx.write(
    "Vault/ResearchNotes/Withheld-Example.md",
    "---\nremote_read: false\n---\nSECRET-WITHHELD\n",
  );
  fx.write("Vault/Secret/Secret-Example.md", "SECRET-FOLDER\n");
  let vault = fx.base.join("Vault").display().to_string();
  let serving = fx.serve(&["--notes-root", &vault, "--notes-folder", "ResearchNotes"]);
  assert!(serving
    .post(&recall("[[Session-Example]]"))
    .text()
    .contains("読めるノート"));
  let withheld = serving.post(&recall("[[Withheld-Example]]")).text();
  let missing = serving.post(&recall("[[Missing-Example]]")).text();
  assert_eq!(withheld.replace("Withheld", "Missing"), missing);
  let listing = serving.post(&recall("ResearchNotes")).text();
  assert!(
    listing.contains("[[ResearchNotes/Session-Example]]"),
    "{listing}"
  );
  for path in [
    "[[Secret/Secret-Example]]",
    "[[../Secret/Secret-Example]]",
    "[[Secret-Example]]",
    "Secret",
  ] {
    assert!(
      !serving.post(&recall(path)).text().contains("SECRET"),
      "{path}"
    );
  }
  assert!(!listing.contains("Withheld") && !withheld.contains("SECRET"));
  let log = serving.stop().join("\n");
  assert!(!log.contains("SECRET"), "{log}");
}
