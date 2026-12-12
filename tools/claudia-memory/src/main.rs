//! claudia-memory の標準入出力の口。1 行に 1 つの JSON-RPC メッセージを読み、返事を 1 行で書く。
//! 今日の日付 (記憶の modified に付ける) は、ここで端末の時計とタイムゾーンから決めて、mcp に渡す。
//! ツールの呼び出しの記録は、標準エラーに 1 回 1 行で出す。
//! The stdio transport of claudia-memory: one JSON-RPC message per line in, one reply per line out.

use std::env;
use std::io::{self, BufRead, Write};
use std::path::PathBuf;
use std::process::ExitCode;

use claudia_memory::mcp;
use claudia_memory::store::FsStore;

const USAGE: &str = "claudia-memory — AgentMemory を MCP (stdio) で読み書きさせる関所

使い方 / Usage:
  claudia-memory [--root <AgentMemory のフォルダ>]

  --root   AgentMemory のルート。省くと、環境変数 CLAUDIA_MEMORY_ROOT、
           それも無ければ ~/Documents/Obsidian/AgentMemory を使う。
           The AgentMemory root. Defaults to $CLAUDIA_MEMORY_ROOT, then ~/Documents/Obsidian/AgentMemory.
  --version, --help";

fn default_root() -> Option<PathBuf> {
  if let Some(root) = env::var_os("CLAUDIA_MEMORY_ROOT") {
    if !root.is_empty() {
      return Some(PathBuf::from(root));
    }
  }
  env::var_os("HOME").map(|home| PathBuf::from(home).join("Documents/Obsidian/AgentMemory"))
}

fn main() -> ExitCode {
  let mut root: Option<PathBuf> = None;
  let mut args = env::args().skip(1);
  while let Some(arg) = args.next() {
    match arg.as_str() {
      "--help" | "-h" => {
        println!("{USAGE}");
        return ExitCode::SUCCESS;
      }
      "--version" | "-V" => {
        println!("claudia-memory {}", env!("CARGO_PKG_VERSION"));
        return ExitCode::SUCCESS;
      }
      "--root" => match args.next() {
        Some(value) => root = Some(PathBuf::from(value)),
        None => {
          eprintln!("claudia-memory: --root には値が要る\n\n{USAGE}");
          return ExitCode::from(2);
        }
      },
      other => {
        eprintln!("claudia-memory: 知らない引数: {other}\n\n{USAGE}");
        return ExitCode::from(2);
      }
    }
  }

  let Some(root) = root.or_else(default_root) else {
    eprintln!(
      "claudia-memory: AgentMemory のルートが決まらない (--root か CLAUDIA_MEMORY_ROOT を指定する)"
    );
    return ExitCode::from(2);
  };
  let store = match FsStore::open(&root) {
    Ok(store) => store,
    Err(e) => {
      eprintln!("claudia-memory: AgentMemory のルートを開けない。{e}");
      return ExitCode::from(1);
    }
  };

  // 記憶の modified は、利用者の暮らす日付で付ける。UTC で付けると、朝の書き込みが前の日の日付になる。
  // `modified` carries the date the user lives in; stamping UTC would date morning writes a day early.
  let today = || chrono::Local::now().format("%Y-%m-%d").to_string();
  // 呼び出しの記録は、標準エラーに出す。標準出力は MCP の返事だけを運ぶ。保存は、このサーバーを起動した側
  // (MCP クライアントや systemd) が行う。
  // The call log goes to stderr; stdout carries MCP replies only. Whoever launched the server (the MCP client,
  // systemd) is the one to keep it.
  // 記録を書けなくても、処理は止めない。eprintln! は、書き込みに失敗すると (受け手が閉じた、出し先が一杯になった)
  // プロセスごと止まる。記憶を書いた後、返事を返す前に止まることになるので、失敗を捨てる書き方にする。
  // A failed log write must not stop the server. eprintln! panics when the write fails (the reader is gone,
  // the destination is full), which would kill the process after a memory was written and before the reply
  // went out; so the failure is dropped instead.
  let log = |line: &str| {
    let _ = writeln!(io::stderr(), "claudia-memory: call {line}");
  };
  let ctx = mcp::Context {
    store: &store,
    today: &today,
    log: &log,
  };

  let stdin = io::stdin();
  let mut stdout = io::stdout().lock();
  for line in stdin.lock().lines() {
    let Ok(line) = line else { break };
    let line = line.trim();
    if line.is_empty() {
      continue;
    }
    let reply = match serde_json::from_str(line) {
      Ok(message) => mcp::handle(&ctx, &message),
      Err(_) => Some(mcp::parse_error()),
    };
    if let Some(reply) = reply {
      // 標準出力が閉じられたら、クライアントが去ったということなので終える。
      // A closed stdout means the client is gone; stop.
      if writeln!(stdout, "{reply}").is_err() || stdout.flush().is_err() {
        break;
      }
    }
  }
  ExitCode::SUCCESS
}
