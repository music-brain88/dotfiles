//! claudia-memory の入り口。サブコマンドなしなら標準入出力の口で、1 行に 1 つの JSON-RPC メッセージを読み、
//! 返事を 1 行で書く。`serve` なら HTTP の口で、127.0.0.1 だけで待つ。
//! 今日の日付 (記憶の modified に付ける) は、ここで端末の時計とタイムゾーンから決めて、mcp に渡す。
//! ツールの呼び出しの記録は、標準エラーに 1 回 1 行で出す。
//! The entry point of claudia-memory. Without a subcommand it is the stdio transport: one JSON-RPC message per
//! line in, one reply per line out. With `serve` it is the HTTP endpoint, listening on 127.0.0.1 only.

use std::env;
use std::io::{self, BufRead, Write};
use std::net::{Ipv4Addr, TcpListener};
use std::panic;
use std::path::PathBuf;
use std::process::ExitCode;

use claudia_memory::draft::Drafts;
use claudia_memory::endpoint::Endpoint;
use claudia_memory::gate::Gate;
use claudia_memory::http::{Limits, Server};
use claudia_memory::mcp;
use claudia_memory::notes::Notes;
use claudia_memory::store::FsStore;
use claudia_memory::token::Token;

/// `serve` の既定のポート。OS が一時的に配る範囲 (32768 から) の外に置く。
/// The default port of `serve`, outside the range the OS hands out for temporary use (32768 and up).
const DEFAULT_PORT: u16 = 7911;

const USAGE: &str = "claudia-memory — AgentMemory を MCP で読み書きさせる関所

使い方 / Usage:
  claudia-memory [--root <AgentMemory のフォルダ>] [ノートと下書きの引数]
      標準入出力で MCP を話す。 / Speaks MCP over stdio.
  claudia-memory serve --token-file <ファイル> [--root <フォルダ>] [--port <番号>] [--enable <ツール>]...
                       [ノートと下書きの引数]
      127.0.0.1 の HTTP で MCP を話す。 / Speaks MCP over HTTP on 127.0.0.1.

  --root   AgentMemory のルート。省くと、環境変数 CLAUDIA_MEMORY_ROOT、
           それも無ければ ~/Documents/Obsidian/AgentMemory を使う。
           The AgentMemory root. Defaults to $CLAUDIA_MEMORY_ROOT, then ~/Documents/Obsidian/AgentMemory.
  --token-file
           要求の Authorization: Bearer と比べるトークンを書いたファイル。
           The file holding the token that requests must present as Authorization: Bearer.
  --port   待つポート。省くと 7911。0 なら OS が選ぶ。 / The port; 7911 by default, 0 lets the OS choose.
  --enable 有効にする書き込みのツール。省くと、読み出しだけになる。有効にできるのは claudia_memory_remember
           (書ける枝は home だけ) と claudia_memory_draft (--drafts-dir が要る) である。
           A write tool to enable; reading only by default. claudia_memory_remember (home only) and
           claudia_memory_draft (needs --drafts-dir) can be enabled.

ノートと下書きの引数 / Notes and drafts (どちらの口でも使える / for both transports):
  --notes-root <フォルダ>
           AgentMemory の外の、読ませてよいノートの親フォルダ。--notes-folder と一緒に渡す。
           The parent folder of the notes outside AgentMemory that may be served; goes with --notes-folder.
  --notes-folder <名前>
           --notes-root の直下の、読ませるフォルダの名前。繰り返して渡せる。探す順は渡した順。
           A folder directly under --notes-root whose notes are served. Repeatable; searched in the order given.
  --drafts-dir <フォルダ>
           claudia_memory_draft が下書きを置くフォルダ。省くと、このツールは使えない。
           Where claudia_memory_draft places drafts. Without it the tool is unavailable.
  --version, --help";

/// `serve` に渡された引数。 / The arguments given to `serve`.
#[derive(Default)]
struct ServeArgs {
  token_file: Option<PathBuf>,
  port: Option<u16>,
  gate: Gate,
}

fn default_root() -> Option<PathBuf> {
  if let Some(root) = env::var_os("CLAUDIA_MEMORY_ROOT") {
    if !root.is_empty() {
      return Some(PathBuf::from(root));
    }
  }
  env::var_os("HOME").map(|home| PathBuf::from(home).join("Documents/Obsidian/AgentMemory"))
}

fn usage_error(reason: &str) -> ExitCode {
  eprintln!("claudia-memory: {reason}\n\n{USAGE}");
  ExitCode::from(2)
}

/// HTTP の口を起動する。起動できたら戻らない。引数かトークンが正しくないときは、終了コード 2 で終わる。
/// Starts the HTTP endpoint and does not return once it is up. Bad arguments or a bad token exit with 2.
fn serve(
  args: ServeArgs,
  store: &FsStore,
  today: &(dyn Fn() -> String + Sync),
  log: &(dyn Fn(&str) + Sync),
  notices: &[String],
) -> ExitCode {
  let Some(token_file) = args.token_file else {
    return usage_error("serve には --token-file が要る");
  };
  let token = match Token::read(&token_file) {
    Ok(token) => token,
    Err(reason) => {
      eprintln!("claudia-memory: {reason}");
      return ExitCode::from(2);
    }
  };
  let port = args.port.unwrap_or(DEFAULT_PORT);
  let bound = TcpListener::bind((Ipv4Addr::LOCALHOST, port)).and_then(|l| Ok((l.local_addr()?, l)));
  let (address, listener) = match bound {
    Ok(bound) => bound,
    Err(e) => {
      eprintln!("claudia-memory: 127.0.0.1:{port} で待てない: {e}");
      return ExitCode::from(1);
    }
  };
  // 既定の panic の報告は、メッセージに文字列の中身を入れることがある (文字の途中で切ったときなど)。記憶の中身が
  // ジャーナルに残らないように、場所だけを出す。
  // The default panic report may quote the string involved (slicing inside a character, for one). Print only the
  // location, so that memory content does not end up in the journal.
  panic::set_hook(Box::new(|info| {
    let location = info.location().map(|l| format!(" at={l}"));
    let _ = writeln!(
      io::stderr(),
      "claudia-memory: http panic{}",
      location.unwrap_or_default()
    );
  }));
  log(&format!("http listening={address}"));
  for notice in notices {
    log(notice);
  }
  let endpoint = Endpoint {
    token,
    gate: args.gate,
  };
  Server {
    endpoint: &endpoint,
    store,
    today,
    log,
    limits: Limits::default(),
  }
  .run(&listener)
}

/// ノートと下書きの置き場を、保存先に添える。起動の時点で見つからない置き場は、失敗にせず、記録に出す行
/// (`notices`) に足す。置き場の無い機械でも、AgentMemory の読み書きは止めないためである。
/// Attaches the places of notes and drafts to the store. A place missing at startup is not a failure; it is added
/// to the lines to log (`notices`), so a machine without it still serves AgentMemory.
fn attach_places(
  store: FsStore,
  notes_root: Option<PathBuf>,
  notes_folders: Vec<String>,
  drafts_dir: Option<PathBuf>,
  notices: &mut Vec<String>,
) -> Result<FsStore, ExitCode> {
  let store = match (notes_root, notes_folders.is_empty()) {
    (None, true) => store,
    (None, false) => return Err(usage_error("--notes-folder には --notes-root が要る")),
    (Some(root), _) => {
      let notes = Notes::new(&root, notes_folders).map_err(|reason| usage_error(&reason))?;
      for folder in notes.unavailable_folders() {
        notices.push(format!("notes folder={folder} unavailable"));
      }
      store.with_notes(notes)
    }
  };
  let Some(dir) = drafts_dir else {
    return Ok(store);
  };
  let drafts = Drafts::new(&dir).map_err(|reason| usage_error(&reason))?;
  // 下書きを AgentMemory の中に置かせない。置かせると、記憶の層の検査 (write) を通らない書き込みになる。
  // Drafts never go inside AgentMemory: that would be a write that bypasses the layer checks (in write).
  if drafts.dir().starts_with(store.root()) {
    eprintln!("claudia-memory: --drafts-dir は AgentMemory の外に置く");
    return Err(ExitCode::from(2));
  }
  if !drafts.is_usable() {
    notices.push("drafts folder unavailable".to_string());
  }
  Ok(store.with_drafts(drafts))
}

fn main() -> ExitCode {
  let mut root: Option<PathBuf> = None;
  let mut notes_root: Option<PathBuf> = None;
  let mut notes_folders: Vec<String> = Vec::new();
  let mut drafts_dir: Option<PathBuf> = None;
  let mut args = env::args().skip(1).peekable();
  let mut serve_args = args
    .next_if(|arg| arg == "serve")
    .map(|_| ServeArgs::default());
  while let Some(arg) = args.next() {
    if let Some(serve_args) = &mut serve_args {
      if let "--token-file" | "--port" | "--enable" = arg.as_str() {
        let Some(value) = args.next() else {
          return usage_error(&format!("{arg} には値が要る"));
        };
        match arg.as_str() {
          "--token-file" => serve_args.token_file = Some(PathBuf::from(value)),
          "--port" => match value.parse() {
            Ok(port) => serve_args.port = Some(port),
            Err(_) => return usage_error(&format!("--port は 0 から 65535 の数で渡す: {value}")),
          },
          _ => {
            if let Err(reason) = serve_args.gate.enable(&value) {
              return usage_error(&reason);
            }
          }
        }
        continue;
      }
    }
    match arg.as_str() {
      "--help" | "-h" => {
        println!("{USAGE}");
        return ExitCode::SUCCESS;
      }
      "--version" | "-V" => {
        println!("claudia-memory {}", env!("CARGO_PKG_VERSION"));
        return ExitCode::SUCCESS;
      }
      "--root" | "--notes-root" | "--notes-folder" | "--drafts-dir" => {
        let Some(value) = args.next() else {
          return usage_error(&format!("{arg} には値が要る"));
        };
        match arg.as_str() {
          "--root" => root = Some(PathBuf::from(value)),
          "--notes-root" => notes_root = Some(PathBuf::from(value)),
          "--notes-folder" => notes_folders.push(value),
          _ => drafts_dir = Some(PathBuf::from(value)),
        }
      }
      other => return usage_error(&format!("知らない引数: {other}")),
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
  let mut notices = Vec::new();
  let store = match attach_places(store, notes_root, notes_folders, drafts_dir, &mut notices) {
    Ok(store) => store,
    Err(code) => return code,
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
    let _ = writeln!(io::stderr(), "claudia-memory: {line}");
  };
  if let Some(serve_args) = serve_args {
    return serve(serve_args, &store, &today, &log, &notices);
  }
  for notice in &notices {
    log(notice);
  }
  let ctx = mcp::Context {
    store: &store,
    today: &today,
    log: &|line| log(&format!("call {line}")),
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
