//! バイナリを実際に起動して、標準入出力で MCP を話す通しのテスト。
//! End-to-end tests: spawn the real binary and speak MCP over stdio.

use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};

use serde_json::{json, Value};

static COUNTER: AtomicUsize = AtomicUsize::new(0);

/// テストごとに、小さな AgentMemory を一時フォルダに作る。
/// Builds a small AgentMemory tree in a fresh temp folder for each test.
struct Fixture {
  base: PathBuf,
}

impl Fixture {
  fn new() -> Fixture {
    let n = COUNTER.fetch_add(1, Ordering::SeqCst);
    let base = std::env::temp_dir().join(format!("claudia-memory-test-{}-{n}", std::process::id()));
    let _ = fs::remove_dir_all(&base);
    let fx = Fixture { base };
    fx.write("AgentMemory/core/MEMORY.md", "# Core\n\n- [Self model](self-model.md) — 私は誰か\n- [Sessions](../sessions/INDEX.md)\n- [外](https://example.com/x.md)\n");
    fx.write(
      "AgentMemory/core/self-model.md",
      "私はクラウディア。[[values]] と [[MOC-ObsidianWorkflow]] を見る。\n",
    );
    fx.write("AgentMemory/core/values.md", "誠実さ。\n");
    fx.write(
      "AgentMemory/home/MEMORY.md",
      "- [Core index](../core/MEMORY.md)\n- [sudo](sudo.md)\n\n## 受信箱\n\n新しい記憶を保存したら、この下に 1 行足す。\n",
    );
    fx.write(
      "AgentMemory/home/sudo.md",
      "---\nname: sudo\ndescription: \"sudo は別ターミナルで\"\nmetadata:\n  type: feedback\n  status: active\n---\n\nsudo は別ターミナルで。\n",
    );
    fx.write(
      "AgentMemory/workbench/obsidian/_reachability.md",
      "作業記憶の置き場。\n",
    );
    fx.write("AgentMemory/sessions/INDEX.md", "# Sessions\n");
    fx.write("AgentMemory/core/notes.txt", "Markdown ではない\n");
    fx.write("outside.md", "SECRET-OUTSIDE\n");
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

  fn read(&self, rel: &str) -> String {
    fs::read_to_string(self.base.join(rel)).unwrap()
  }

  fn exists(&self, rel: &str) -> bool {
    self.base.join(rel).exists()
  }

  /// フォルダの中のファイル名を、並べ替えて返す。 / The sorted file names in a folder.
  fn names_in(&self, rel: &str) -> Vec<String> {
    let mut names: Vec<String> = fs::read_dir(self.base.join(rel))
      .unwrap()
      .map(|e| e.unwrap().file_name().into_string().unwrap())
      .collect();
    names.sort();
    names
  }
}

impl Drop for Fixture {
  fn drop(&mut self) {
    let _ = fs::remove_dir_all(&self.base);
  }
}

/// メッセージを順に送り、返ってきた行を JSON として集める。
/// Sends the messages in order and collects the reply lines as JSON.
fn talk(root: &Path, messages: &[Value]) -> Vec<Value> {
  talk_with_log(root, messages).0
}

/// `talk` と同じことをして、標準エラーに出た呼び出しの記録の行も返す。
/// Like `talk`, and also returns the call-log lines written to stderr.
fn talk_with_log(root: &Path, messages: &[Value]) -> (Vec<Value>, Vec<String>) {
  let mut child = Command::new(env!("CARGO_BIN_EXE_claudia-memory"))
    .arg("--root")
    .arg(root)
    .stdin(Stdio::piped())
    .stdout(Stdio::piped())
    .stderr(Stdio::piped())
    .spawn()
    .unwrap();
  {
    let stdin = child.stdin.as_mut().unwrap();
    for message in messages {
      writeln!(stdin, "{message}").unwrap();
    }
  }
  let output = child.wait_with_output().unwrap();
  let stderr = String::from_utf8(output.stderr).unwrap();
  assert!(output.status.success(), "stderr: {stderr}");
  let replies = String::from_utf8(output.stdout)
    .unwrap()
    .lines()
    .map(|l| serde_json::from_str(l).unwrap())
    .collect();
  (replies, stderr.lines().map(str::to_string).collect())
}

fn call(id: u64, arguments: Value) -> Value {
  json!({ "jsonrpc": "2.0", "id": id, "method": "tools/call", "params": { "name": "claudia_memory_recall", "arguments": arguments } })
}

fn call_tool(id: u64, name: &str, arguments: Value) -> Value {
  json!({ "jsonrpc": "2.0", "id": id, "method": "tools/call", "params": { "name": name, "arguments": arguments } })
}

/// 読み出しの結果から、version の値を取り出す。 / Pulls the version out of a recall result.
fn version_in(text: &str) -> String {
  text
    .lines()
    .find_map(|l| l.strip_prefix("version: "))
    .unwrap()
    .to_string()
}

fn new_memory() -> Value {
  json!({
    "name": "cafe-wifi-is-slow",
    "description": "駅前のカフェの wifi は遅いので、テザリングを使う",
    "type": "reference",
    "kind": "fact",
    "subject": "tool",
    "scope": "global",
    "authority": "observed",
    "body": "駅前のカフェの wifi は遅い。"
  })
}

/// 記憶を足す引数の 1 項目を差し替える。 / The remember arguments with one field replaced.
fn new_memory_with(key: &str, value: &str) -> Value {
  let mut memory = new_memory();
  memory[key] = json!(value);
  memory
}

fn text_of(reply: &Value) -> &str {
  reply["result"]["content"][0]["text"].as_str().unwrap()
}

fn is_error(reply: &Value) -> bool {
  reply["result"]["isError"].as_bool().unwrap()
}

#[test]
fn initialize_and_list_expose_the_recall_tool() {
  let fx = Fixture::new();
  let replies = talk(
    &fx.root(),
    &[
      json!({ "jsonrpc": "2.0", "id": 0, "method": "initialize", "params": { "protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": { "name": "t", "version": "0" } } }),
      json!({ "jsonrpc": "2.0", "method": "notifications/initialized" }),
      json!({ "jsonrpc": "2.0", "id": 1, "method": "tools/list" }),
    ],
  );
  // 通知には返事をしないので、返事は 2 つ。 / Notifications get no reply, so there are two.
  assert_eq!(replies.len(), 2);
  assert_eq!(replies[0]["result"]["protocolVersion"], "2025-11-25");
  assert_eq!(replies[0]["result"]["serverInfo"]["name"], "claudia-memory");
  let tools = replies[1]["result"]["tools"].as_array().unwrap();
  let names: Vec<&str> = tools.iter().map(|t| t["name"].as_str().unwrap()).collect();
  assert_eq!(
    names,
    vec![
      "claudia_memory_recall",
      "claudia_memory_remember",
      "claudia_memory_revise",
      "claudia_memory_propose_core_change"
    ]
  );
}

#[test]
fn recall_without_arguments_returns_core_and_home_indexes() {
  let fx = Fixture::new();
  let replies = talk(&fx.root(), &[call(1, json!({}))]);
  assert!(!is_error(&replies[0]));
  let text = text_of(&replies[0]);
  assert!(text.contains("===== core/MEMORY.md ====="));
  assert!(text.contains("===== home/MEMORY.md ====="));
  assert!(text.contains("私は誰か"));
  // リンクは、AgentMemory のルートからのパスに直って返る。 / Links come back as root-relative paths.
  assert!(text.contains("- core/self-model.md\n"));
  assert!(text.contains("- sessions/INDEX.md\n"));
  assert!(text.contains("- home/sudo.md\n"));
  // URL は辿れる記憶に入らない。 / URLs are not listed as reachable memories.
  assert!(!text.contains("example.com/x.md\n- "));
}

#[test]
fn recall_without_home_returns_only_core() {
  let fx = Fixture::new();
  fs::remove_dir_all(fx.root().join("home")).unwrap();
  let replies = talk(&fx.root(), &[call(1, json!({}))]);
  assert!(!is_error(&replies[0]));
  assert!(text_of(&replies[0]).contains("===== core/MEMORY.md ====="));
  assert!(!text_of(&replies[0]).contains("home/MEMORY.md ====="));
}

#[test]
fn recall_by_path_returns_body_version_and_resolved_wikilinks() {
  let fx = Fixture::new();
  let replies = talk(
    &fx.root(),
    &[call(1, json!({ "path": "core/self-model.md" }))],
  );
  assert!(!is_error(&replies[0]));
  let text = text_of(&replies[0]);
  assert!(text.contains("私はクラウディア"));
  let version = text
    .lines()
    .find(|l| l.starts_with("version: sha256:"))
    .unwrap();
  assert_eq!(version.len(), "version: sha256:".len() + 64);
  assert!(text.contains("- core/values.md\n"));
  // AgentMemory の外のノートへの wikilink は、辿れないリンクとして出る。
  // A wikilink to a note outside AgentMemory is reported as unresolved.
  assert!(text.contains("- [[MOC-ObsidianWorkflow]]\n"));
}

#[test]
fn paths_outside_the_root_are_refused() {
  let fx = Fixture::new();
  let outside = fx.base.join("outside.md");
  let attempts = [
    "../outside.md",
    "core/../../outside.md",
    outside.to_str().unwrap(),
    "core/notes.txt",
    "core/.hidden.md",
    "core/missing.md",
  ];
  let messages: Vec<Value> = attempts
    .iter()
    .enumerate()
    .map(|(i, p)| call(i as u64, json!({ "path": p })))
    .collect();
  let replies = talk(&fx.root(), &messages);
  assert_eq!(replies.len(), attempts.len());
  for (reply, attempt) in replies.iter().zip(attempts) {
    assert!(is_error(reply), "should refuse {attempt}");
    assert!(
      !text_of(reply).contains("SECRET-OUTSIDE"),
      "leaked through {attempt}"
    );
  }
}

#[cfg(unix)]
#[test]
fn symlinks_leading_outside_the_root_are_refused() {
  let fx = Fixture::new();
  std::os::unix::fs::symlink(fx.base.join("outside.md"), fx.root().join("core/leak.md")).unwrap();
  let replies = talk(&fx.root(), &[call(1, json!({ "path": "core/leak.md" }))]);
  assert!(is_error(&replies[0]));
  assert!(!text_of(&replies[0]).contains("SECRET-OUTSIDE"));
}

/// ルートの中のリンクでも、辿った先が隠しファイルや .md でないファイルなら読ませない。
/// 規則は、渡されたパスの文字列ではなく、辿り着いた先に当てる。
/// A symlink inside the root must not expose a hidden or non-Markdown file that also lives inside the root:
/// the rules apply to where the path leads, not to the string that was passed.
#[cfg(unix)]
#[test]
fn symlinks_to_forbidden_files_inside_the_root_are_refused() {
  let fx = Fixture::new();
  fx.write("AgentMemory/.secret.md", "SECRET-HIDDEN\n");
  fx.write("AgentMemory/.vault/inner.md", "SECRET-HIDDEN-DIR\n");
  fx.write("AgentMemory/notes.txt", "SECRET-TEXT\n");
  let root = fx.root();
  std::os::unix::fs::symlink(root.join(".secret.md"), root.join("core/alias-hidden.md")).unwrap();
  std::os::unix::fs::symlink(
    root.join(".vault/inner.md"),
    root.join("core/alias-hidden-dir.md"),
  )
  .unwrap();
  std::os::unix::fs::symlink(root.join("notes.txt"), root.join("core/alias-text.md")).unwrap();
  let attempts = [
    "core/alias-hidden.md",
    "core/alias-hidden-dir.md",
    "core/alias-text.md",
  ];
  let messages: Vec<Value> = attempts
    .iter()
    .enumerate()
    .map(|(i, p)| call(i as u64, json!({ "path": p })))
    .collect();
  let replies = talk(&root, &messages);
  for (reply, attempt) in replies.iter().zip(attempts) {
    assert!(is_error(reply), "should refuse {attempt}");
    assert!(
      !text_of(reply).contains("SECRET-"),
      "leaked through {attempt}"
    );
  }
  // 禁じたファイルへのリンクは、索引の「辿れる記憶」にも出さない。
  // Links to forbidden files are not listed as reachable either.
  fx.write(
    "AgentMemory/core/MEMORY.md",
    "- [a](alias-hidden.md)\n- [b](alias-text.md)\n- [ok](self-model.md)\n",
  );
  let replies = talk(&root, &[call(1, json!({}))]);
  let text = text_of(&replies[0]);
  assert!(text.contains("- core/self-model.md\n"));
  assert!(!text.contains("- core/alias-hidden.md\n"));
  assert!(!text.contains("- core/alias-text.md\n"));
}

/// ルートの中の、読んでよい Markdown を指すリンクは、そのまま読める。
/// A symlink to an allowed Markdown file inside the root still works.
#[cfg(unix)]
#[test]
fn symlinks_to_allowed_files_inside_the_root_are_served() {
  let fx = Fixture::new();
  let root = fx.root();
  std::os::unix::fs::symlink(
    root.join("core/values.md"),
    root.join("home/values-alias.md"),
  )
  .unwrap();
  let replies = talk(&root, &[call(1, json!({ "path": "home/values-alias.md" }))]);
  assert!(!is_error(&replies[0]));
  assert!(text_of(&replies[0]).contains("誠実さ"));
}

#[test]
fn protocol_errors_are_reported() {
  let fx = Fixture::new();
  let mut child = Command::new(env!("CARGO_BIN_EXE_claudia-memory"))
    .arg("--root")
    .arg(fx.root())
    .stdin(Stdio::piped())
    .stdout(Stdio::piped())
    .spawn()
    .unwrap();
  {
    let stdin = child.stdin.as_mut().unwrap();
    writeln!(stdin, "not json").unwrap();
    writeln!(
      stdin,
      "{}",
      json!({ "jsonrpc": "2.0", "id": 7, "method": "no/such" })
    )
    .unwrap();
    writeln!(stdin, "{}", json!({ "jsonrpc": "2.0", "id": 8, "method": "tools/call", "params": { "name": "other_tool", "arguments": {} } })).unwrap();
    writeln!(stdin, "{}", call(9, json!({ "path": 3 }))).unwrap();
  }
  let output = child.wait_with_output().unwrap();
  let replies: Vec<Value> = String::from_utf8(output.stdout)
    .unwrap()
    .lines()
    .map(|l| serde_json::from_str(l).unwrap())
    .collect();
  assert_eq!(replies[0]["error"]["code"], -32700);
  assert_eq!(replies[1]["error"]["code"], -32601);
  assert_eq!(replies[2]["error"]["code"], -32602);
  assert!(is_error(&replies[3]));
}

#[test]
fn a_missing_root_fails_at_startup() {
  let status = Command::new(env!("CARGO_BIN_EXE_claudia-memory"))
    .arg("--root")
    .arg("/nonexistent/claudia-memory-root")
    .stdin(Stdio::null())
    .stderr(Stdio::null())
    .status()
    .unwrap();
  assert_eq!(status.code(), Some(1));
}

// ---- 書き込み / Writes ----

#[test]
fn remember_writes_the_memory_and_the_inbox_line_and_recall_reads_it_back() {
  let fx = Fixture::new();
  let replies = talk(
    &fx.root(),
    &[
      call_tool(1, "claudia_memory_remember", new_memory()),
      call(2, json!({ "path": "home/cafe-wifi-is-slow.md" })),
    ],
  );
  assert!(!is_error(&replies[0]), "{}", text_of(&replies[0]));
  assert!(text_of(&replies[0]).contains("path: home/cafe-wifi-is-slow.md\n"));
  let text = fx.read("AgentMemory/home/cafe-wifi-is-slow.md");
  assert!(text.starts_with(
    "---\nname: cafe-wifi-is-slow\ndescription: \"駅前のカフェの wifi は遅いので、テザリングを使う\"\ntype: agent-memory\nkind: fact\nsubject: tool\nscope: global\nauthority: observed\nstatus: tentative\nmodified: "
  ));
  assert!(text.ends_with("\nmetadata:\n  type: reference\n---\n\n駅前のカフェの wifi は遅い。\n"));
  // modified は、サーバーが YYYY-MM-DD で付ける。 / The server stamps `modified` as YYYY-MM-DD.
  let modified = text
    .lines()
    .find_map(|l| l.strip_prefix("modified: "))
    .unwrap();
  assert_eq!(modified.len(), 10);
  assert!(modified
    .chars()
    .enumerate()
    .all(|(i, c)| if i == 4 || i == 7 {
      c == '-'
    } else {
      c.is_ascii_digit()
    }));
  assert!(fx.read("AgentMemory/home/MEMORY.md").ends_with(
    "この下に 1 行足す。\n\n- [cafe-wifi-is-slow](cafe-wifi-is-slow.md) — 駅前のカフェの wifi は遅いので、テザリングを使う\n"
  ));
  // 足した記憶は、同じ version で読み返せる。 / The new memory reads back with the same version.
  assert!(!is_error(&replies[1]));
  assert_eq!(
    version_in(text_of(&replies[1])),
    version_in(text_of(&replies[0]))
  );
}

#[test]
fn remember_refuses_core_bad_schema_and_existing_memories_without_writing() {
  let fx = Fixture::new();
  let index_before = fx.read("AgentMemory/home/MEMORY.md");
  let core_before = fx.names_in("AgentMemory/core");
  let home_before = fx.names_in("AgentMemory/home");
  let replies = talk(
    &fx.root(),
    &[
      call_tool(
        1,
        "claudia_memory_remember",
        new_memory_with("branch", "core"),
      ),
      call_tool(
        2,
        "claudia_memory_remember",
        new_memory_with("kind", "note"),
      ),
      call_tool(
        3,
        "claudia_memory_remember",
        new_memory_with("name", "../escape"),
      ),
      call_tool(
        4,
        "claudia_memory_remember",
        new_memory_with("name", "sudo"),
      ),
      call_tool(
        5,
        "claudia_memory_remember",
        new_memory_with("branch", "sessions"),
      ),
      call_tool(6, "claudia_memory_remember", json!({ "name": "no-body" })),
      call_tool(
        7,
        "claudia_memory_remember",
        new_memory_with("modified", "1999-01-01"),
      ),
    ],
  );
  assert_eq!(replies.len(), 7);
  for reply in &replies {
    assert!(is_error(reply), "{}", text_of(reply));
  }
  assert!(text_of(&replies[0]).contains("層のゲート"));
  assert!(text_of(&replies[1]).contains("スキーマの検査"));
  assert!(text_of(&replies[2]).contains("スキーマの検査"));
  assert!(text_of(&replies[3]).contains("既にある"));
  // 受信箱の無い枝には足せない。 / A branch without an inbox takes no memory.
  assert!(text_of(&replies[4]).contains("索引に足せない"));
  assert!(text_of(&replies[6]).contains("知らない引数: modified"));
  assert_eq!(fx.read("AgentMemory/home/MEMORY.md"), index_before);
  assert_eq!(fx.names_in("AgentMemory/core"), core_before);
  assert_eq!(fx.names_in("AgentMemory/home"), home_before);
  assert_eq!(fx.names_in("AgentMemory/sessions"), vec!["INDEX.md"]);
}

#[cfg(unix)]
#[test]
fn remember_refuses_a_branch_that_is_a_symlink_leading_outside_the_root() {
  let fx = Fixture::new();
  fx.write("elsewhere/MEMORY.md", "## 受信箱\n\nルートの外の索引。\n");
  std::os::unix::fs::symlink(fx.base.join("elsewhere"), fx.root().join("linked")).unwrap();
  let replies = talk(
    &fx.root(),
    &[call_tool(
      1,
      "claudia_memory_remember",
      new_memory_with("branch", "linked"),
    )],
  );
  assert!(is_error(&replies[0]));
  assert_eq!(fx.names_in("elsewhere"), vec!["MEMORY.md"]);
  assert_eq!(
    fx.read("elsewhere/MEMORY.md"),
    "## 受信箱\n\nルートの外の索引。\n"
  );
}

#[test]
fn revise_changes_only_what_is_passed_and_leaves_no_temp_file() {
  let fx = Fixture::new();
  let read = talk(&fx.root(), &[call(1, json!({ "path": "home/sudo.md" }))]);
  let version = version_in(text_of(&read[0]));
  let replies = talk(
    &fx.root(),
    &[call_tool(
      1,
      "claudia_memory_revise",
      json!({ "path": "home/sudo.md", "version": version, "body": "sudo は別のターミナルで打ってもらう。", "status": "stale" }),
    )],
  );
  assert!(!is_error(&replies[0]), "{}", text_of(&replies[0]));
  let text = fx.read("AgentMemory/home/sudo.md");
  assert!(text.starts_with("---\nname: sudo\ndescription: \"sudo は別ターミナルで\"\nmodified: "));
  assert!(text.ends_with(
    "\nmetadata:\n  type: feedback\n  status: stale\n---\n\nsudo は別のターミナルで打ってもらう。\n"
  ));
  assert_ne!(version_in(text_of(&replies[0])), version);
  // 一時ファイルは残らない。 / No temp file is left behind.
  assert_eq!(
    fx.names_in("AgentMemory/home"),
    vec!["MEMORY.md", "sudo.md"]
  );
}

#[test]
fn revise_with_a_stale_version_changes_nothing_and_returns_the_current_content() {
  let fx = Fixture::new();
  let before = fx.read("AgentMemory/home/sudo.md");
  let replies = talk(
    &fx.root(),
    &[call_tool(
      1,
      "claudia_memory_revise",
      json!({ "path": "home/sudo.md", "version": "sha256:0000", "body": "古い版をもとにした書き換え。" }),
    )],
  );
  assert!(is_error(&replies[0]));
  let text = text_of(&replies[0]);
  assert!(text.contains("直前に読んだ版と、いまの home/sudo.md が違う"));
  // いまの中身と version が付いて返るので、読み直さずに直し直せる。
  // The current content and version come back, so the caller can retry without another recall.
  assert!(text.contains("===== home/sudo.md ====="));
  assert!(text.contains("sudo は別ターミナルで。"));
  assert!(version_in(text).starts_with("sha256:"));
  assert_eq!(fx.read("AgentMemory/home/sudo.md"), before);
}

#[test]
fn revise_refuses_core_indexes_and_a_new_name() {
  let fx = Fixture::new();
  let read = talk(
    &fx.root(),
    &[
      call(1, json!({ "path": "core/values.md" })),
      call(2, json!({ "path": "home/MEMORY.md" })),
      call(3, json!({ "path": "home/sudo.md" })),
    ],
  );
  let replies = talk(
    &fx.root(),
    &[
      call_tool(
        1,
        "claudia_memory_revise",
        json!({ "path": "core/values.md", "version": version_in(text_of(&read[0])), "body": "書き換える。" }),
      ),
      call_tool(
        2,
        "claudia_memory_revise",
        json!({ "path": "home/MEMORY.md", "version": version_in(text_of(&read[1])), "body": "書き換える。" }),
      ),
      call_tool(
        3,
        "claudia_memory_revise",
        json!({ "path": "home/sudo.md", "version": version_in(text_of(&read[2])), "name": "another-name" }),
      ),
    ],
  );
  for reply in &replies {
    assert!(is_error(reply), "{}", text_of(reply));
  }
  assert!(text_of(&replies[0]).contains("層のゲート"));
  assert!(text_of(&replies[1]).contains("索引は直せない"));
  assert!(text_of(&replies[2]).contains("name は変えられない"));
  assert_eq!(fx.read("AgentMemory/core/values.md"), "誠実さ。\n");
  assert!(fx.read("AgentMemory/home/sudo.md").contains("name: sudo\n"));
}

#[test]
fn a_core_proposal_lands_in_the_workbench_and_core_stays_untouched() {
  let fx = Fixture::new();
  let core_before = fx.names_in("AgentMemory/core");
  let replies = talk(
    &fx.root(),
    &[
      call_tool(
        1,
        "claudia_memory_propose_core_change",
        json!({ "target": "values", "change": "誠実さの説明を足す。", "reason": "外出先で気づいた。" }),
      ),
      call_tool(
        2,
        "claudia_memory_propose_core_change",
        json!({ "target": "no-such-memory", "change": "変える。", "reason": "理由。" }),
      ),
    ],
  );
  assert!(!is_error(&replies[0]), "{}", text_of(&replies[0]));
  assert!(is_error(&replies[1]));
  let names = fx.names_in("AgentMemory/workbench/obsidian");
  assert_eq!(names.len(), 2);
  let proposal = names
    .iter()
    .find(|n| n.ends_with("-core-proposal-values.md"))
    .unwrap();
  let text = fx.read(&format!("AgentMemory/workbench/obsidian/{proposal}"));
  assert!(text.contains("kind: core-proposal\ntarget: core/values.md\n"));
  assert!(text.contains("## 変えたい内容\n\n誠実さの説明を足す。\n"));
  assert_eq!(fx.names_in("AgentMemory/core"), core_before);
  assert_eq!(fx.read("AgentMemory/core/values.md"), "誠実さ。\n");
}

#[test]
fn a_core_proposal_fails_when_the_workbench_folder_is_missing() {
  let fx = Fixture::new();
  fs::remove_dir_all(fx.root().join("workbench")).unwrap();
  let replies = talk(
    &fx.root(),
    &[call_tool(
      1,
      "claudia_memory_propose_core_change",
      json!({ "target": "values", "change": "変える。", "reason": "理由。" }),
    )],
  );
  assert!(is_error(&replies[0]));
  // サーバーはフォルダを作らない。 / The server never creates folders.
  assert!(!fx.exists("AgentMemory/workbench"));
}

#[cfg(unix)]
#[test]
fn a_new_file_is_never_created_through_a_folder_symlink_leading_outside_the_root() {
  // 起案の置き場が、ルートの外を指すシンボリックリンクになっている。索引を読まない書き込みなので、
  // 新しいファイルを作る側の検査だけが、外への書き込みを止める。
  // The proposal folder is a symlink leading outside the root. This write reads no index, so only the
  // check on the file-creation side stands between the request and a write outside the root.
  let fx = Fixture::new();
  fs::remove_dir_all(fx.root().join("workbench/obsidian")).unwrap();
  fs::create_dir_all(fx.base.join("elsewhere")).unwrap();
  std::os::unix::fs::symlink(
    fx.base.join("elsewhere"),
    fx.root().join("workbench/obsidian"),
  )
  .unwrap();
  let replies = talk(
    &fx.root(),
    &[call_tool(
      1,
      "claudia_memory_propose_core_change",
      json!({ "target": "values", "change": "変える。", "reason": "理由。" }),
    )],
  );
  assert!(is_error(&replies[0]), "{}", text_of(&replies[0]));
  assert!(text_of(&replies[0]).contains("AgentMemory の外を指している"));
  assert!(fx.names_in("elsewhere").is_empty());
}

#[cfg(unix)]
#[test]
fn a_new_file_is_never_created_inside_a_hidden_folder_reached_through_a_symlink() {
  let fx = Fixture::new();
  fs::remove_dir_all(fx.root().join("workbench/obsidian")).unwrap();
  fs::create_dir_all(fx.root().join(".hidden")).unwrap();
  std::os::unix::fs::symlink(
    fx.root().join(".hidden"),
    fx.root().join("workbench/obsidian"),
  )
  .unwrap();
  let replies = talk(
    &fx.root(),
    &[call_tool(
      1,
      "claudia_memory_propose_core_change",
      json!({ "target": "values", "change": "変える。", "reason": "理由。" }),
    )],
  );
  assert!(is_error(&replies[0]), "{}", text_of(&replies[0]));
  assert!(fx.names_in("AgentMemory/.hidden").is_empty());
}

// ---- シンボリックリンク越しの書き込み / Writes through symlinks ----

#[cfg(unix)]
#[test]
fn revise_never_writes_through_a_symlink_to_a_protected_memory() {
  // 読み出しは、ルートの中の Markdown を指すリンクを辿る。書き込みは辿らない。辿ると、層のゲートが
  // 渡されたパス (home/) だけを見て通し、リンクの先 (core/) を書き換えてしまう。
  // Reads follow a link to Markdown inside the root; writes must not, or the layer gate would pass the
  // supplied path (home/) while the write lands on the link's destination (core/).
  let fx = Fixture::new();
  let root = fx.root();
  std::os::unix::fs::symlink(
    root.join("core/values.md"),
    root.join("home/values-alias.md"),
  )
  .unwrap();
  let read = talk(&root, &[call(1, json!({ "path": "home/values-alias.md" }))]);
  assert!(!is_error(&read[0]));
  let replies = talk(
    &root,
    &[call_tool(
      1,
      "claudia_memory_revise",
      json!({ "path": "home/values-alias.md", "version": version_in(text_of(&read[0])), "body": "書き換える。" }),
    )],
  );
  assert!(is_error(&replies[0]), "{}", text_of(&replies[0]));
  assert!(text_of(&replies[0]).contains("シンボリックリンク"));
  assert_eq!(fx.read("AgentMemory/core/values.md"), "誠実さ。\n");
}

#[cfg(unix)]
#[test]
fn new_files_are_never_created_through_a_folder_symlink_inside_the_root() {
  // フォルダのリンクがルートの中の core/ を指している。辿った先はルートの中の、隠しでない場所である。
  // The folder links point at core/ inside the root: the destination is inside the root and not hidden.
  let fx = Fixture::new();
  let root = fx.root();
  let core_before = fx.names_in("AgentMemory/core");
  fs::remove_dir_all(root.join("workbench/obsidian")).unwrap();
  std::os::unix::fs::symlink(root.join("core"), root.join("workbench/obsidian")).unwrap();
  std::os::unix::fs::symlink(root.join("home"), root.join("alias")).unwrap();
  let home_before = fx.names_in("AgentMemory/home");
  let index_before = fx.read("AgentMemory/home/MEMORY.md");
  let replies = talk(
    &root,
    &[
      call_tool(
        1,
        "claudia_memory_propose_core_change",
        json!({ "target": "values", "change": "変える。", "reason": "理由。" }),
      ),
      call_tool(
        2,
        "claudia_memory_remember",
        new_memory_with("branch", "alias"),
      ),
    ],
  );
  for reply in &replies {
    assert!(is_error(reply), "{}", text_of(reply));
  }
  assert_eq!(fx.names_in("AgentMemory/core"), core_before);
  assert_eq!(fx.names_in("AgentMemory/home"), home_before);
  assert_eq!(fx.read("AgentMemory/home/MEMORY.md"), index_before);
}

#[cfg(unix)]
#[test]
fn revise_keeps_the_permissions_of_the_file() {
  use std::os::unix::fs::PermissionsExt;
  let fx = Fixture::new();
  let file = fx.root().join("home/sudo.md");
  fs::set_permissions(&file, fs::Permissions::from_mode(0o600)).unwrap();
  let read = talk(&fx.root(), &[call(1, json!({ "path": "home/sudo.md" }))]);
  let replies = talk(
    &fx.root(),
    &[call_tool(
      1,
      "claudia_memory_revise",
      json!({ "path": "home/sudo.md", "version": version_in(text_of(&read[0])), "body": "直した。" }),
    )],
  );
  assert!(!is_error(&replies[0]), "{}", text_of(&replies[0]));
  assert_eq!(
    fs::metadata(&file).unwrap().permissions().mode() & 0o777,
    0o600
  );
}

// ---- 同時の書き込み / Concurrent writers ----

#[test]
fn concurrent_processes_do_not_lose_each_others_inbox_lines() {
  // 口が 2 つ (標準入出力と HTTP) になると、同じ保存先に書くプロセスが 2 つ以上動く。
  // With two transports (stdio and HTTP), more than one process writes to the same store.
  let fx = Fixture::new();
  let root = fx.root();
  let writers: Vec<_> = (0..16)
    .map(|n| {
      let root = root.clone();
      std::thread::spawn(move || {
        let replies = talk(
          &root,
          &[call_tool(
            1,
            "claudia_memory_remember",
            new_memory_with("name", &format!("concurrent-{n}")),
          )],
        );
        assert!(!is_error(&replies[0]), "{}", text_of(&replies[0]));
      })
    })
    .collect();
  for writer in writers {
    writer.join().unwrap();
  }
  let index = fx.read("AgentMemory/home/MEMORY.md");
  for n in 0..16 {
    assert!(
      index.contains(&format!("- [concurrent-{n}](concurrent-{n}.md)")),
      "inbox line for concurrent-{n} is missing:\n{index}"
    );
    assert!(fx.exists(&format!("AgentMemory/home/concurrent-{n}.md")));
  }
}

#[test]
fn concurrent_revisions_of_one_version_let_exactly_one_through() {
  let fx = Fixture::new();
  let root = fx.root();
  let read = talk(&root, &[call(1, json!({ "path": "home/sudo.md" }))]);
  let version = version_in(text_of(&read[0]));
  let writers: Vec<_> = (0..12)
    .map(|n| {
      let (root, version) = (root.clone(), version.clone());
      std::thread::spawn(move || {
        let replies = talk(
          &root,
          &[call_tool(
            1,
            "claudia_memory_revise",
            json!({ "path": "home/sudo.md", "version": version, "body": format!("書き手 {n} の本文。") }),
          )],
        );
        !is_error(&replies[0])
      })
    })
    .collect();
  let succeeded = writers
    .into_iter()
    .map(|w| w.join().unwrap())
    .filter(|ok| *ok)
    .count();
  // 同じ版をもとにした書き換えは、1 つだけが通る。残りは、版が違うと言われる。
  // Of the revisions based on one version, exactly one goes through; the rest are told the version moved.
  assert_eq!(succeeded, 1);
}

// ---- 空の値 / Blank values ----

#[test]
fn blank_values_are_refused_instead_of_being_treated_as_omitted() {
  let fx = Fixture::new();
  let read = talk(&fx.root(), &[call(1, json!({ "path": "home/sudo.md" }))]);
  let before = fx.read("AgentMemory/home/sudo.md");
  let replies = talk(
    &fx.root(),
    &[
      call_tool(1, "claudia_memory_remember", new_memory_with("status", "")),
      call_tool(2, "claudia_memory_remember", new_memory_with("branch", " ")),
      call_tool(
        3,
        "claudia_memory_revise",
        json!({ "path": "home/sudo.md", "version": version_in(text_of(&read[0])), "body": "直した。", "kind": "" }),
      ),
    ],
  );
  for reply in &replies {
    assert!(is_error(reply), "{}", text_of(reply));
    assert!(text_of(reply).contains("空"), "{}", text_of(reply));
  }
  assert!(!fx.exists("AgentMemory/home/cafe-wifi-is-slow.md"));
  assert_eq!(fx.read("AgentMemory/home/sudo.md"), before);
}

// ---- 呼び出しの記録 / The call log ----

#[test]
fn every_tool_call_writes_one_log_line_to_stderr_and_other_messages_write_none() {
  let fx = Fixture::new();
  let read = talk(&fx.root(), &[call(1, json!({ "path": "home/sudo.md" }))]);
  let version = version_in(text_of(&read[0]));
  let (replies, log) = talk_with_log(
    &fx.root(),
    &[
      json!({ "jsonrpc": "2.0", "id": 0, "method": "initialize", "params": { "protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": { "name": "t", "version": "0" } } }),
      json!({ "jsonrpc": "2.0", "method": "notifications/initialized" }),
      json!({ "jsonrpc": "2.0", "id": 1, "method": "tools/list" }),
      call(2, json!({})),
      call(3, json!({ "path": "home/sudo.md" })),
      call(4, json!({ "path": "home/no-such-memory.md" })),
      call_tool(5, "claudia_memory_remember", new_memory()),
      call_tool(
        6,
        "claudia_memory_remember",
        new_memory_with("branch", "core"),
      ),
      call_tool(
        7,
        "claudia_memory_remember",
        new_memory_with("kind", "note"),
      ),
      call_tool(8, "claudia_memory_remember", json!({ "name": "no-body" })),
      call_tool(
        9,
        "claudia_memory_revise",
        json!({ "path": "home/sudo.md", "version": "sha256:0000", "body": "古い版をもとにした書き換え。" }),
      ),
      call_tool(
        10,
        "claudia_memory_revise",
        json!({ "path": "home/sudo.md", "version": version, "status": "stale" }),
      ),
      call_tool(
        11,
        "claudia_memory_propose_core_change",
        json!({ "target": "values", "change": "誠実さの説明を足す。", "reason": "外出先で気づいた。" }),
      ),
      call_tool(12, "no_such_tool", json!({})),
    ],
  );
  assert_eq!(replies.len(), 13);
  let proposal = fx
    .names_in("AgentMemory/workbench/obsidian")
    .into_iter()
    .find(|n| n.ends_with("-core-proposal-values.md"))
    .unwrap();
  // initialize・通知・tools/list は記録を出さない。記録は、tools/call の 1 回につき 1 行である。
  // initialize, notifications and tools/list write nothing: one line per tools/call, and only those.
  assert_eq!(
    log,
    vec![
      "claudia-memory: call tool=claudia_memory_recall result=ok".to_string(),
      "claudia-memory: call tool=claudia_memory_recall result=ok path=home/sudo.md".to_string(),
      "claudia-memory: call tool=claudia_memory_recall result=refused reason=read path=home/no-such-memory.md".to_string(),
      "claudia-memory: call tool=claudia_memory_remember result=ok path=home/cafe-wifi-is-slow.md".to_string(),
      "claudia-memory: call tool=claudia_memory_remember result=refused reason=layer path=core/cafe-wifi-is-slow.md".to_string(),
      "claudia-memory: call tool=claudia_memory_remember result=refused reason=schema path=home/cafe-wifi-is-slow.md".to_string(),
      "claudia-memory: call tool=claudia_memory_remember result=refused reason=input".to_string(),
      "claudia-memory: call tool=claudia_memory_revise result=refused reason=stale path=home/sudo.md".to_string(),
      "claudia-memory: call tool=claudia_memory_revise result=ok path=home/sudo.md".to_string(),
      format!("claudia-memory: call tool=claudia_memory_propose_core_change result=ok path=workbench/obsidian/{proposal}"),
      "claudia-memory: call tool=unknown result=refused reason=unknown-tool".to_string(),
    ]
  );
}

#[test]
fn the_call_log_never_carries_memory_content() {
  let fx = Fixture::new();
  let (replies, log) = talk_with_log(
    &fx.root(),
    &[
      call(1, json!({ "path": "home/sudo.md" })),
      call_tool(2, "claudia_memory_remember", new_memory()),
      call_tool(
        3,
        "claudia_memory_propose_core_change",
        json!({ "target": "values", "change": "誠実さの説明を足す。", "reason": "外出先で気づいた。" }),
      ),
    ],
  );
  for reply in &replies {
    assert!(!is_error(reply), "{}", text_of(reply));
  }
  let log = log.join("\n");
  // 読んだ記憶の本文、足した記憶の本文と description、起案の中身は、どれも記録に出ない。
  // Neither a recalled body, nor a new memory's body and description, nor a proposal's text shows up.
  for secret in [
    "別ターミナル",
    "駅前のカフェ",
    "テザリング",
    "誠実さの説明",
    "外出先で気づいた",
  ] {
    assert!(!log.contains(secret), "the log leaks {secret:?}:\n{log}");
  }
}

#[test]
fn caller_supplied_values_cannot_add_lines_to_the_call_log() {
  let fx = Fixture::new();
  // パスの途中の改行と、ツール名の中の改行。どちらも、偽の記録の行を作ろうとしている。
  // A line break inside the path and inside the tool name: both try to forge a log line.
  let forged = "claudia-memory: call tool=claudia_memory_remember result=ok path=core/values.md";
  let (_, log) = talk_with_log(
    &fx.root(),
    &[
      call(1, json!({ "path": format!("home/x\n{forged}\n.md") })),
      call_tool(2, &format!("x\n{forged}"), json!({})),
    ],
  );
  assert_eq!(log.len(), 2, "{log:?}");
  assert!(log[0].starts_with(
    "claudia-memory: call tool=claudia_memory_recall result=refused reason=read path=home/x?"
  ));
  assert_eq!(
    log[1],
    "claudia-memory: call tool=unknown result=refused reason=unknown-tool"
  );
}

#[test]
fn a_closed_stderr_does_not_stop_the_server_or_swallow_the_reply() {
  // 記録の受け手が先に閉じている。記録を書けなくても、記憶は書かれ、返事は返り、サーバーは正常に終わる。
  // The reader of the log is gone. Failing to log must not stop the write, the reply, or a clean exit.
  let fx = Fixture::new();
  let mut child = Command::new(env!("CARGO_BIN_EXE_claudia-memory"))
    .arg("--root")
    .arg(fx.root())
    .stdin(Stdio::piped())
    .stdout(Stdio::piped())
    .stderr(Stdio::piped())
    .spawn()
    .unwrap();
  drop(child.stderr.take());
  {
    let stdin = child.stdin.as_mut().unwrap();
    writeln!(
      stdin,
      "{}",
      call_tool(1, "claudia_memory_remember", new_memory())
    )
    .unwrap();
    writeln!(
      stdin,
      "{}",
      call(2, json!({ "path": "home/cafe-wifi-is-slow.md" }))
    )
    .unwrap();
  }
  let output = child.wait_with_output().unwrap();
  assert!(output.status.success(), "exit status: {:?}", output.status);
  let replies: Vec<Value> = String::from_utf8(output.stdout)
    .unwrap()
    .lines()
    .map(|l| serde_json::from_str(l).unwrap())
    .collect();
  assert_eq!(replies.len(), 2);
  assert!(!is_error(&replies[0]), "{}", text_of(&replies[0]));
  assert!(!is_error(&replies[1]), "{}", text_of(&replies[1]));
  assert!(fx.exists("AgentMemory/home/cafe-wifi-is-slow.md"));
}

#[test]
fn a_refused_remember_logs_the_memory_it_was_aimed_at() {
  let fx = Fixture::new();
  let (replies, log) = talk_with_log(
    &fx.root(),
    &[
      // 同じ名前の記憶が既にある。 / A memory of that name already exists.
      call_tool(
        1,
        "claudia_memory_remember",
        new_memory_with("name", "sudo"),
      ),
      // 受信箱の無い枝。 / A branch without an inbox.
      call_tool(
        2,
        "claudia_memory_remember",
        new_memory_with("branch", "sessions"),
      ),
      // 層のゲートが拒否する枝。 / A branch the layer gate refuses.
      call_tool(
        3,
        "claudia_memory_remember",
        new_memory_with("branch", "core"),
      ),
      // name の形が決まりに合わない。パスにできないので、出さない。 / A malformed name yields no path.
      call_tool(
        4,
        "claudia_memory_remember",
        new_memory_with("name", "../escape"),
      ),
    ],
  );
  for reply in &replies {
    assert!(is_error(reply), "{}", text_of(reply));
  }
  assert_eq!(
    log,
    vec![
      "claudia-memory: call tool=claudia_memory_remember result=refused reason=input path=home/sudo.md",
      "claudia-memory: call tool=claudia_memory_remember result=refused reason=index path=sessions/cafe-wifi-is-slow.md",
      "claudia-memory: call tool=claudia_memory_remember result=refused reason=layer path=core/cafe-wifi-is-slow.md",
      "claudia-memory: call tool=claudia_memory_remember result=refused reason=schema",
    ]
  );
}
