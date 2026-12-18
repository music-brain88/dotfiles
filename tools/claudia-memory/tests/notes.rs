//! AgentMemory の外のノートの読み出しと、下書きの置き場を、バイナリを実際に起動して、標準入出力で確かめる。
//! 本物のフォルダとシンボリックリンクを、一時フォルダに作る。読ませてはいけないファイルには、どれにも `SECRET` を
//! 入れておき、返事にそれが 1 つも出ないことを確かめる。
//! End-to-end tests over stdio for reading notes outside AgentMemory and for the drafts folder. Real folders and
//! symlinks are built in a temp folder; every file that must not be served carries `SECRET`, and no reply may
//! show it.

use std::fs;
use std::io::Write;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};

use claudia_memory::store::MAX_FILE_BYTES;
use serde_json::{json, Value};

static COUNTER: AtomicUsize = AtomicUsize::new(0);

const RECALL: &str = "claudia_memory_recall";
const DRAFT: &str = "claudia_memory_draft";
const SESSION: &str = "ClaudeCodeSession-20261218-Example";

/// 小さな AgentMemory と、その隣の小さな vault。 / A small AgentMemory, and a small vault beside it.
struct Fixture {
  base: PathBuf,
}

impl Fixture {
  fn new() -> Fixture {
    let n = COUNTER.fetch_add(1, Ordering::SeqCst);
    let base =
      std::env::temp_dir().join(format!("claudia-memory-notes-{}-{n}", std::process::id()));
    let _ = fs::remove_dir_all(&base);
    fs::create_dir_all(&base).unwrap();
    let fx = Fixture {
      base: fs::canonicalize(&base).unwrap(),
    };
    fx.write(
      "AgentMemory/core/MEMORY.md",
      "# Core\n\n索引の行は `- [名前](file.md)` の形で、wikilink は `[[名前]]` の形で書く。\n\n```\n- [見本](example.md)\n```\n\n- [Values](values.md)\n- [Sessions](../sessions/INDEX.md)\n",
    );
    fx.write("AgentMemory/core/values.md", "誠実さ。\n");
    fx.write("AgentMemory/home/MEMORY.md", "# Home\n\n## 受信箱\n\n");
    fx.write(
      "AgentMemory/sessions/INDEX.md",
      &format!("# Sessions\n\n- [[{SESSION}]]\n- [[Withheld-Example]]\n- [[Missing-Example]]\n- [[values]]\n"),
    );

    fx.write(
      &format!("Vault/ResearchNotes/{SESSION}.md"),
      &format!("---\ndate: 2026-12-18\ntype: research-note\ntriage: done\ndistilled_to:\n---\n\n# 例のセッション\n\n[[LiteratureNote-Example]] と [[Withheld-Example]] と [[values]] と [[Dup-Example]] と [[{SESSION}]] と [相対](Other.md)。\n"),
    );
    fx.write(
      "Vault/ResearchNotes/Older-Example.md",
      "---\ndate: 2026-11-01\ndistilled_to:\n  - \"[[PermanentNote-Example]]\"\n---\n古いノート。\n",
    );
    fx.write(
      "Vault/ResearchNotes/Undated-Example.md",
      "日付の無いノート。\n",
    );
    fx.write(
      "Vault/ResearchNotes/Withheld-Example.md",
      "---\ndate: 2026-12-17\nremote_read: false\n---\nSECRET-WITHHELD\n",
    );
    fx.write("Vault/ResearchNotes/Dup-Example.md", "研究ノートの側。\n");
    fx.write("Vault/LiteratureNotes/Dup-Example.md", "文献ノートの側。\n");
    fx.write("Vault/ResearchNotes/Half-Example.md", "読める側。\n");
    fx.write(
      "Vault/LiteratureNotes/Half-Example.md",
      "---\nremote_read: false\n---\nSECRET-HALF\n",
    );
    fx.write(
      "Vault/LiteratureNotes/LiteratureNote-Example.md",
      &format!("---\ndate: 2026-12-01\n---\n文献ノート。[[{SESSION}]] へ戻る。\n"),
    );
    fx.write(
      "Vault/ResearchNotes/Sub/Nested-Example.md",
      "SECRET-NESTED\n",
    );
    fx.write(
      "Vault/ResearchNotes/ResearchNotes/Doubled-Example.md",
      "SECRET-DOUBLED\n",
    );
    fx.write("Vault/ResearchNotes/Plain-Example.txt", "SECRET-PLAIN\n");
    fx.write("Vault/ResearchNotes/Plain-Example", "SECRET-NO-EXTENSION\n");
    fx.write("Vault/ResearchNotes/.Hidden-Example.md", "SECRET-HIDDEN\n");
    fx.write(
      "Vault/ResearchNotes/Big-Example.md",
      &format!("SECRET-BIG\n{}", "x".repeat(MAX_FILE_BYTES as usize)),
    );
    fx.write("Vault/Secret/Secret-Example.md", "SECRET-FOLDER\n");
    fx.write("Vault/Secret/ResearchNotes.md", "SECRET-FOLDER-NAMESAKE\n");
    fx.write("outside.md", "SECRET-OUTSIDE\n");
    fx.write(
      "Vault/FleetingNotes/Fleeting-Example.md",
      "利用者の走り書き。\n",
    );
    // ファイルのリンク (許可していないフォルダへ、許可したフォルダへ、vault の外へ)、フォルダのリンク
    // File links (into a folder not configured, into a configured one, out of the vault) and folder links
    fx.link(
      "../Secret/Secret-Example.md",
      "Vault/ResearchNotes/Link-Example.md",
    );
    fx.link(
      "../LiteratureNotes/LiteratureNote-Example.md",
      "Vault/ResearchNotes/Alias-Example.md",
    );
    let outside = fx.base.join("outside.md");
    fx.link(
      outside.to_str().unwrap(),
      "Vault/ResearchNotes/Outside-Example.md",
    );
    fx.link("Secret", "Vault/LinkedFolder");
    fx.link("../Secret", "Vault/ResearchNotes/SubLink");
    fx
  }

  fn write(&self, rel: &str, body: &str) {
    let path = self.base.join(rel);
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, body).unwrap();
  }

  fn link(&self, target: &str, rel: &str) {
    symlink(target, self.base.join(rel)).unwrap();
  }

  fn path(&self, rel: &str) -> PathBuf {
    self.base.join(rel)
  }

  fn read(&self, rel: &str) -> String {
    fs::read_to_string(self.base.join(rel)).unwrap()
  }

  /// ノートを読ませる引数。リンクのフォルダ (LinkedFolder) も、許可したフォルダとして渡す。
  /// The arguments serving notes; the folder link (LinkedFolder) is passed as a configured folder too.
  fn notes_args(&self) -> Vec<String> {
    let mut args = vec![
      "--notes-root".to_string(),
      self.path("Vault").display().to_string(),
    ];
    for folder in ["ResearchNotes", "LiteratureNotes", "LinkedFolder"] {
      args.extend(["--notes-folder".to_string(), folder.to_string()]);
    }
    args
  }

  fn drafts_args(&self) -> Vec<String> {
    vec![
      "--drafts-dir".to_string(),
      self.path("Vault/FleetingNotes").display().to_string(),
    ]
  }

  /// 一時フォルダの中の、すべてのファイルとリンク (リンクは辿らず、指す先を記録する)。
  /// Every file and link in the temp folder (links are not followed; their targets are recorded).
  fn snapshot(&self) -> Vec<(PathBuf, String)> {
    fn walk(dir: &Path, found: &mut Vec<(PathBuf, String)>) {
      for entry in fs::read_dir(dir).unwrap() {
        let path = entry.unwrap().path();
        let meta = fs::symlink_metadata(&path).unwrap();
        if meta.file_type().is_symlink() {
          let target = fs::read_link(&path).unwrap().display().to_string();
          found.push((path, format!("-> {target}")));
        } else if meta.is_dir() {
          walk(&path, found);
        } else {
          let body = fs::read(&path).unwrap();
          found.push((
            path,
            format!(
              "{} bytes {:x}",
              body.len(),
              body.iter().map(|b| *b as u64).sum::<u64>()
            ),
          ));
        }
      }
    }
    let mut found = Vec::new();
    walk(&self.base, &mut found);
    found.sort();
    found
  }

  /// `talk_all` と同じことをして、標準エラーの行のうち、ツールの呼び出しの記録だけを返す。
  /// Like `talk_all`, keeping only the tool-call lines of stderr.
  fn talk(&self, extra: &[String], messages: &[Value]) -> (Vec<Value>, Vec<String>) {
    let (replies, log) = self.talk_all(extra, messages);
    let calls = log
      .into_iter()
      .filter(|l| l.starts_with("claudia-memory: call "))
      .collect();
    (replies, calls)
  }

  /// 引数を足してバイナリを起動し、メッセージを順に送って、返事と、標準エラーの行を返す。
  /// Starts the binary with extra arguments, sends the messages in order, and returns the replies and stderr lines.
  fn talk_all(&self, extra: &[String], messages: &[Value]) -> (Vec<Value>, Vec<String>) {
    let mut child = Command::new(env!("CARGO_BIN_EXE_claudia-memory"))
      .arg("--root")
      .arg(self.path("AgentMemory"))
      .args(extra)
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
}

impl Drop for Fixture {
  fn drop(&mut self) {
    let _ = fs::remove_dir_all(&self.base);
  }
}

fn call(id: usize, tool: &str, arguments: Value) -> Value {
  json!({ "jsonrpc": "2.0", "id": id, "method": "tools/call", "params": { "name": tool, "arguments": arguments } })
}

fn recall(id: usize, path: &str) -> Value {
  call(id, RECALL, json!({ "path": path }))
}

fn draft(id: usize, title: &str, body: &str) -> Value {
  call(id, DRAFT, json!({ "title": title, "body": body }))
}

fn text_of(reply: &Value) -> &str {
  reply["result"]["content"][0]["text"]
    .as_str()
    .unwrap_or_else(|| panic!("no text: {reply}"))
}

fn is_error(reply: &Value) -> bool {
  reply["result"]["isError"].as_bool().unwrap()
}

/// 下書きの返事から、置いたファイルの名前を取り出す。 / The placed file's name, out of a draft reply.
fn placed(reply: &Value) -> String {
  text_of(reply)
    .lines()
    .find_map(|l| l.strip_prefix("file: "))
    .unwrap_or_else(|| panic!("no file: {reply}"))
    .to_string()
}

fn tool_names(reply: &Value) -> Vec<String> {
  reply["result"]["tools"]
    .as_array()
    .unwrap()
    .iter()
    .map(|t| t["name"].as_str().unwrap().to_string())
    .collect()
}

fn list() -> Value {
  json!({ "jsonrpc": "2.0", "id": 0, "method": "tools/list" })
}

// ---- 読む側 / reading ----

#[test]
fn notes_are_read_by_name_and_by_folder_and_name() {
  let fx = Fixture::new();
  let (replies, log) = fx.talk(
    &fx.notes_args(),
    &[
      recall(1, &format!("[[{SESSION}]]")),
      recall(2, &format!("[[ResearchNotes/{SESSION}]]")),
      recall(3, " [[LiteratureNotes/LiteratureNote-Example]] "),
      recall(4, "[[values]]"),
    ],
  );
  for reply in &replies {
    assert!(!is_error(reply), "{reply}");
  }
  let text = text_of(&replies[0]);
  assert!(
    text.starts_with(&format!("===== [[ResearchNotes/{SESSION}]] =====\n")),
    "{text}"
  );
  assert!(text.contains("# 例のセッション"));
  // 直せないので version は付かない / not revisable, so no version
  assert!(!text.contains("version:"), "{text}");
  // 辿れるノートは [[名前]] の形。同じ名前が 2 つのフォルダに在るものは、フォルダ付きの候補になる。
  // Reachable notes come as [[name]]; a name in two folders comes as qualified candidates.
  assert!(text.contains("- [[LiteratureNote-Example]]\n"), "{text}");
  assert!(text.contains("- [[ResearchNotes/Dup-Example]]\n- [[LiteratureNotes/Dup-Example]]\n"));
  assert!(text.contains("- core/values.md\n"));
  // 読ませないノートと、ノートの中の Markdown リンクは、辿れないリンクに出る。自分自身へのリンクは出さない。
  // A withheld note and a Markdown link inside a note are unresolved; a link to the note itself is not listed.
  assert!(text.contains("- [[Withheld-Example]]\n"), "{text}");
  assert!(text.contains("- Other.md\n"));
  assert!(!text.contains(&format!("- [[{SESSION}]]\n")), "{text}");
  assert_eq!(text_of(&replies[1]), text);
  assert!(text_of(&replies[2]).contains("文献ノート。"));
  assert!(text_of(&replies[2]).contains(&format!("- [[{SESSION}]]\n")));
  // AgentMemory の中を先に探す / AgentMemory is searched first
  assert!(text_of(&replies[3]).starts_with("===== core/values.md =====\nversion: sha256:"));
  assert_eq!(
    log,
    [
      format!("claudia-memory: call tool={RECALL} result=ok path=[[ResearchNotes/{SESSION}]]"),
      format!("claudia-memory: call tool={RECALL} result=ok path=[[ResearchNotes/{SESSION}]]"),
      format!("claudia-memory: call tool={RECALL} result=ok path=[[LiteratureNotes/LiteratureNote-Example]]"),
      format!("claudia-memory: call tool={RECALL} result=ok path=core/values.md"),
    ]
  );
}

#[test]
fn withheld_and_unreachable_notes_get_the_same_answer_as_missing_ones() {
  let fx = Fixture::new();
  let targets = [
    "Missing-Example",
    "Withheld-Example",
    "ResearchNotes/Withheld-Example",
    "LiteratureNotes/Half-Example",
    "Secret-Example",
    "Secret/Secret-Example",
    "Nested-Example",
    "Sub/Nested-Example",
    "ResearchNotes/Sub/Nested-Example",
    "Doubled-Example",
    "ResearchNotes/ResearchNotes/Doubled-Example",
    "Plain-Example",
    "Plain-Example.txt",
    ".Hidden-Example",
    "Big-Example",
    "Link-Example",
    "Alias-Example",
    "Outside-Example",
    "LinkedFolder/Secret-Example",
    "ResearchNotes/SubLink/Secret-Example",
  ];
  let messages: Vec<Value> = targets
    .iter()
    .enumerate()
    .map(|(i, t)| recall(i, &format!("[[{t}]]")))
    .collect();
  let (replies, log) = fx.talk(&fx.notes_args(), &messages);
  assert_eq!(log.len(), targets.len());
  let expected_text = text_of(&replies[0]).replace(targets[0], "<name>");
  let expected_log = log[0].replace(targets[0], "<name>");
  assert_eq!(
    expected_text,
    "記憶を読めなかった。記憶もノートも見つからない: [[<name>]]"
  );
  assert_eq!(
    expected_log,
    format!("claudia-memory: call tool={RECALL} result=refused reason=read path=[[<name>]]")
  );
  for ((target, reply), line) in targets.iter().zip(&replies).zip(&log) {
    assert!(is_error(reply), "{target}");
    assert_eq!(
      text_of(reply).replace(target, "<name>"),
      expected_text,
      "{target}"
    );
    assert_eq!(line.replace(target, "<name>"), expected_log, "{target}");
  }
}

#[test]
fn names_that_try_to_leave_the_folders_return_nothing_from_outside() {
  let fx = Fixture::new();
  let secret = fx.path("Vault/Secret/Secret-Example").display().to_string();
  let paths = [
    "[[../Secret/Secret-Example]]".to_string(),
    "[[../../outside]]".to_string(),
    "[[ResearchNotes/../Secret/Secret-Example]]".to_string(),
    "[[ResearchNotes/../../outside]]".to_string(),
    "[[/etc/passwd]]".to_string(),
    format!("[[{secret}]]"),
    format!("[[{secret}.md]]"),
    "[[Secret-Example\u{0}]]".to_string(),
    "[[ResearchNotes/Secret-Example\u{0}.md]]".to_string(),
    "[[ResearchNotes\\..\\Secret\\Secret-Example]]".to_string(),
    "[[..\\Secret\\Secret-Example]]".to_string(),
    "[[ResearchNotes/]]".to_string(),
    "[[ResearchNotes//Secret-Example]]".to_string(),
    "[[.]]".to_string(),
    "[[..]]".to_string(),
    "[[./Secret-Example]]".to_string(),
    "[[../Secret]]".to_string(),
    "[[Secret]]".to_string(),
    "[[ResearchNotes]]".to_string(),
    "[[ResearchNotes/ResearchNotes]]".to_string(),
    "[[ResearchNotes/ResearchNotes/Doubled-Example]]".to_string(),
    "[[Vault/Secret/Secret-Example]]".to_string(),
    "[[LinkedFolder/Secret-Example]]".to_string(),
    "[[ResearchNotes/SubLink/Secret-Example]]".to_string(),
    "[[ResearchNotes/Link-Example]]".to_string(),
    "[[Outside-Example]]".to_string(),
    "[[[[Secret-Example]]]]".to_string(),
    "[[Secret-Example\n]]".to_string(),
    "ResearchNotes/".to_string(),
    "ResearchNotes/ResearchNotes".to_string(),
    "ResearchNotes/Secret-Example.md".to_string(),
    "../Vault/Secret/Secret-Example.md".to_string(),
    "../outside.md".to_string(),
    format!("{secret}.md"),
    "Secret".to_string(),
    "LinkedFolder".to_string(),
    "LinkedFolder/".to_string(),
    ".".to_string(),
    "..".to_string(),
  ];
  let messages: Vec<Value> = paths
    .iter()
    .enumerate()
    .map(|(i, p)| recall(i, p))
    .collect();
  let (replies, log) = fx.talk(&fx.notes_args(), &messages);
  assert_eq!(replies.len(), paths.len());
  for (path, reply) in paths.iter().zip(&replies) {
    let text = text_of(reply);
    assert!(!text.contains("SECRET"), "{path:?}: {text}");
  }
  // フォルダのリンクは、許可したフォルダとして渡しても、中身を一覧に出さない。
  // A folder link lists nothing, even when passed as a configured folder.
  let linked = text_of(&replies[paths.iter().position(|p| p == "LinkedFolder").unwrap()]);
  assert!(linked.contains("読めるノートは 0 件。"), "{linked}");
  assert!(!log.join("\n").contains("SECRET"));
}

#[test]
fn a_name_in_two_folders_returns_the_candidates_instead_of_a_note() {
  let fx = Fixture::new();
  let (replies, log) = fx.talk(
    &fx.notes_args(),
    &[
      recall(1, "[[Dup-Example]]"),
      recall(2, "[[LiteratureNotes/Dup-Example]]"),
      // 読ませない側は数えない / the withheld one is not counted
      recall(3, "[[Half-Example]]"),
    ],
  );
  assert!(is_error(&replies[0]));
  let text = text_of(&replies[0]);
  assert!(
    text.contains("\n- [[ResearchNotes/Dup-Example]]\n- [[LiteratureNotes/Dup-Example]]\n"),
    "{text}"
  );
  assert!(!text.contains("の側"), "{text}");
  assert!(text_of(&replies[1]).contains("文献ノートの側。"));
  assert!(text_of(&replies[2]).contains("読める側。"));
  assert!(!text_of(&replies[2]).contains("SECRET"));
  assert_eq!(
    log[0],
    format!(
      "claudia-memory: call tool={RECALL} result=refused reason=ambiguous path=[[Dup-Example]]"
    )
  );
}

#[test]
fn a_folder_name_lists_its_served_notes_newest_first() {
  let fx = Fixture::new();
  for i in 0..105 {
    fx.write(
      &format!("Vault/PermanentNotes/Permanent-{i:03}.md"),
      &format!("---\ndate: 2026-10-{:02}\n---\n", i % 28 + 1),
    );
  }
  let mut args = fx.notes_args();
  args.extend(["--notes-folder".to_string(), "PermanentNotes".to_string()]);
  let (replies, log) = fx.talk(
    &args,
    &[recall(1, "ResearchNotes"), recall(2, "PermanentNotes")],
  );
  let text = text_of(&replies[0]);
  assert!(!is_error(&replies[0]));
  assert!(!text.contains("SECRET"));
  let rows: Vec<&str> = text.lines().filter(|l| l.starts_with("- ")).collect();
  assert_eq!(
    rows,
    [
      format!("- [[ResearchNotes/{SESSION}]] date=2026-12-18 triage=done distilled_to=空"),
      "- [[ResearchNotes/Older-Example]] date=2026-11-01 triage=- distilled_to=あり".to_string(),
      "- [[ResearchNotes/Dup-Example]] date=- triage=- distilled_to=空".to_string(),
      "- [[ResearchNotes/Half-Example]] date=- triage=- distilled_to=空".to_string(),
      "- [[ResearchNotes/Undated-Example]] date=- triage=- distilled_to=空".to_string(),
    ]
  );
  assert!(text.contains("読めるノートは 5 件。"));
  // 多いフォルダは、上限で切る / a large folder is cut at the cap
  let many = text_of(&replies[1]);
  assert_eq!(many.lines().filter(|l| l.starts_with("- ")).count(), 100);
  assert!(many.contains("読めるノートは 105 件。"), "{many}");
  assert!(many.contains("古い方の 5 件は出していない"), "{many}");
  assert_eq!(
    log[0],
    format!("claudia-memory: call tool={RECALL} result=ok path=ResearchNotes")
  );
}

#[test]
fn memories_link_to_notes_and_code_examples_are_not_links() {
  let fx = Fixture::new();
  let messages = [recall(1, "sessions/INDEX.md"), recall(2, "core/MEMORY.md")];
  let (replies, _) = fx.talk(&fx.notes_args(), &messages);
  let index = text_of(&replies[0]);
  assert!(
    index.contains(&format!("--- ここから辿れるノート (claudia_memory_recall の path にそのまま渡せる。AgentMemory の外のノートで、読み出しだけ) ---\n- [[{SESSION}]]\n")),
    "{index}"
  );
  assert!(index.contains("- core/values.md\n"));
  assert!(
    index.contains("- [[Withheld-Example]]\n- [[Missing-Example]]\n"),
    "{index}"
  );
  // コードの中のリンクの見本は、辿れないリンクに出ない / link examples in code are not unresolved links
  let core = text_of(&replies[1]);
  assert!(!core.contains("辿れないリンク"), "{core}");
  assert!(
    core.contains("- core/values.md\n- sessions/INDEX.md\n"),
    "{core}"
  );

  // ノートの置き場を渡さなければ、今までどおり (ノートは辿れないリンクで、[[...]] はパスとして拒否)
  // Without a place of notes, as before: notes are unresolved and [[...]] is refused as a path
  let (replies, _) = fx.talk(
    &[],
    &[
      recall(1, "sessions/INDEX.md"),
      recall(2, &format!("[[{SESSION}]]")),
      recall(3, "ResearchNotes"),
    ],
  );
  let index = text_of(&replies[0]);
  assert!(!index.contains("辿れるノート"));
  assert!(index.contains(&format!("- [[{SESSION}]]\n")));
  assert!(is_error(&replies[1]) && is_error(&replies[2]));
  assert!(text_of(&replies[1]).contains("読めるのは .md だけ"));
}

#[test]
fn notes_cannot_be_revised_and_the_tools_describe_the_folders() {
  let fx = Fixture::new();
  let before = fx.read(&format!("Vault/ResearchNotes/{SESSION}.md"));
  let (replies, _) = fx.talk(
    &fx.notes_args(),
    &[
      json!({ "jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {} }),
      list(),
      call(
        2,
        "claudia_memory_revise",
        json!({ "path": format!("[[ResearchNotes/{SESSION}]]"), "version": "sha256:0", "body": "SECRET" }),
      ),
    ],
  );
  let instructions = replies[0]["result"]["instructions"].as_str().unwrap();
  assert!(
    instructions.contains("ResearchNotes、LiteratureNotes、LinkedFolder"),
    "{instructions}"
  );
  let tools = &replies[1]["result"]["tools"];
  assert!(tools[0]["description"]
    .as_str()
    .unwrap()
    .contains("[[ノート名]]"));
  assert!(!tool_names(&replies[1]).contains(&DRAFT.to_string()));
  assert!(is_error(&replies[2]));
  assert_eq!(
    fx.read(&format!("Vault/ResearchNotes/{SESSION}.md")),
    before
  );
}

#[test]
fn bad_notes_arguments_stop_the_server_at_startup() {
  let fx = Fixture::new();
  for args in [
    vec!["--notes-folder", "ResearchNotes"],
    vec!["--notes-root", "/nonexistent"],
    vec![
      "--notes-root",
      "/nonexistent",
      "--notes-folder",
      "../Secret",
    ],
    vec!["--notes-root", "/nonexistent", "--notes-folder", "a/b"],
    vec!["--notes-root", "/nonexistent", "--notes-folder", "A#B"],
    vec![
      "--notes-root",
      "/nonexistent",
      "--notes-folder",
      "A",
      "--notes-folder",
      "A",
    ],
  ] {
    let status = Command::new(env!("CARGO_BIN_EXE_claudia-memory"))
      .arg("--root")
      .arg(fx.path("AgentMemory"))
      .args(&args)
      .stdin(Stdio::null())
      .stdout(Stdio::null())
      .stderr(Stdio::null())
      .status()
      .unwrap();
    assert_eq!(status.code(), Some(2), "{args:?}");
  }
  // 使えないフォルダは失敗にせず、記録に出す / an unusable folder is logged, not a failure
  let (_, log) = fx.talk_all(&fx.notes_args(), &[]);
  assert_eq!(
    log,
    ["claudia-memory: notes folder=LinkedFolder unavailable"]
  );
  let (_, log) = fx.talk_all(&fx.drafts_args(), &[]);
  assert!(log.is_empty(), "{log:?}");
  fx.link("Secret", "Vault/DraftsLink");
  for drafts in ["Vault/NoSuchFolder", "Vault/DraftsLink"] {
    let args = [
      "--drafts-dir".to_string(),
      fx.path(drafts).display().to_string(),
    ];
    let (_, log) = fx.talk_all(&args, &[]);
    assert_eq!(
      log,
      ["claudia-memory: drafts folder unavailable"],
      "{drafts}"
    );
  }
  let (replies, log) = fx.talk_all(
    &[
      "--notes-root".to_string(),
      fx.path("Vault").display().to_string(),
      "--notes-folder".to_string(),
      "NoSuchFolder".to_string(),
    ],
    &[recall(1, "NoSuchFolder")],
  );
  assert_eq!(
    log[0],
    "claudia-memory: notes folder=NoSuchFolder unavailable"
  );
  assert!(text_of(&replies[0]).contains("読めるノートは 0 件。"));
}

// ---- 書く側 / drafts ----

#[test]
fn a_draft_is_a_new_file_and_never_overwrites() {
  let fx = Fixture::new();
  let call_draft = call(
    1,
    DRAFT,
    json!({ "title": "蒸留の下書き", "body": "SECRET-BODY の本文\n", "sources": [SESSION, "[[LiteratureNote-Example]]"] }),
  );
  let (replies, log) = fx.talk(&fx.drafts_args(), &[list(), call_draft.clone()]);
  assert!(tool_names(&replies[0]).contains(&DRAFT.to_string()));
  assert!(!is_error(&replies[1]), "{}", replies[1]);
  let first = placed(&replies[1]);
  let date = first
    .strip_prefix("Draft-")
    .and_then(|rest| rest.strip_suffix("-蒸留の下書き.md"))
    .unwrap_or_else(|| panic!("{first}"));
  assert_eq!(date.len(), 8);
  let dashed = format!("{}-{}-{}", &date[..4], &date[4..6], &date[6..]);
  assert_eq!(
    fx.read(&format!("Vault/FleetingNotes/{first}")),
    format!("---\ntype: draft\ndate: {dashed}\ncreated: {dashed}\norigin: remote\nsources:\n  - \"[[{SESSION}]]\"\n  - \"[[LiteratureNote-Example]]\"\npromoted_to:\n---\n\nSECRET-BODY の本文\n")
  );
  assert_eq!(
    log,
    [format!(
      "claudia-memory: call tool={DRAFT} result=ok path={first}"
    )]
  );

  // 利用者が直した後に、同じ題名で置いても、直したファイルは変わらない。
  // Placing the same title after the user edited the first leaves the edited file alone.
  fs::write(
    fx.path(&format!("Vault/FleetingNotes/{first}")),
    "USER-EDIT\n",
  )
  .unwrap();
  let (replies, log) = fx.talk(&fx.drafts_args(), &[call_draft.clone(), call_draft]);
  assert_eq!(
    placed(&replies[0]),
    format!("Draft-{date}-蒸留の下書き-2.md")
  );
  assert_eq!(
    placed(&replies[1]),
    format!("Draft-{date}-蒸留の下書き-3.md")
  );
  assert_eq!(
    fx.read(&format!("Vault/FleetingNotes/{first}")),
    "USER-EDIT\n"
  );
  assert_eq!(
    fx.read("Vault/FleetingNotes/Fleeting-Example.md"),
    "利用者の走り書き。\n"
  );
  assert!(!log.join("\n").contains("SECRET-BODY"));
}

#[test]
fn titles_cannot_leave_the_drafts_folder() {
  let fx = Fixture::new();
  let before = fx.snapshot();
  let titles = [
    "../escaped",
    "../../escaped",
    "a/b",
    "/escaped",
    "a\\b",
    "..\\escaped",
    "a\u{0}b",
    "a\nb",
    "a\r\nb",
    ".hidden",
    ".",
    "..",
    "",
    "[[x]]",
  ];
  let messages: Vec<Value> = titles
    .iter()
    .enumerate()
    .map(|(i, t)| draft(i, t, "本文"))
    .collect();
  let (replies, log) = fx.talk(&fx.drafts_args(), &messages);
  for (title, reply) in titles.iter().zip(&replies) {
    assert!(is_error(reply), "{title:?}: {reply}");
  }
  assert_eq!(fx.snapshot(), before);
  for line in &log {
    assert!(line.contains("result=refused reason=input"), "{line}");
    assert!(!line.contains("path="), "{line}");
  }
}

#[test]
fn drafts_never_go_through_symlinks() {
  let fx = Fixture::new();
  // 置き場自身がリンク / the drafts folder itself is a link
  fx.link("Secret", "Vault/DraftsLink");
  let before = fx.snapshot();
  let (replies, log) = fx.talk(
    &[
      "--drafts-dir".to_string(),
      fx.path("Vault/DraftsLink").display().to_string(),
    ],
    &[draft(1, "リンクの先", "本文")],
  );
  assert!(is_error(&replies[0]));
  assert!(text_of(&replies[0]).contains("シンボリックリンク"));
  assert_eq!(
    log,
    [format!(
      "claudia-memory: call tool={DRAFT} result=refused reason=symlink path=Draft-{}-リンクの先.md",
      &log[0][log[0].find("Draft-").unwrap() + 6..][..8]
    )]
  );
  assert_eq!(fx.snapshot(), before);

  // 置くファイルの名前が、リンク (切れたリンクと、外を指すリンク) として既に在る
  // The file name is already taken by links (a dangling one, and one pointing outside)
  let (replies, _) = fx.talk(&fx.drafts_args(), &[draft(1, "日付を知る", "本文")]);
  let date = placed(&replies[0])["Draft-".len().."Draft-".len() + 8].to_string();
  fx.link(
    fx.path("created-through-link.md").to_str().unwrap(),
    &format!("Vault/FleetingNotes/Draft-{date}-Link.md"),
  );
  fx.link(
    fx.path("outside.md").to_str().unwrap(),
    &format!("Vault/FleetingNotes/Draft-{date}-Link-2.md"),
  );
  let (replies, _) = fx.talk(&fx.drafts_args(), &[draft(1, "Link", "SECRET-BODY")]);
  assert_eq!(placed(&replies[0]), format!("Draft-{date}-Link-3.md"));
  assert!(!fx.path("created-through-link.md").exists());
  assert_eq!(fx.read("outside.md"), "SECRET-OUTSIDE\n");
}

#[test]
fn drafts_are_capped_in_size_and_per_day_and_refuse_frontmatter() {
  let fx = Fixture::new();
  let mut messages = vec![
    draft(0, "大きすぎる", &"a".repeat(64 * 1024 + 1)),
    draft(1, "frontmatter 付き", "---\ntype: permanent\n---\n本文"),
  ];
  messages.extend((0..21).map(|i| draft(2 + i, &format!("下書き {i}"), "本文")));
  let (replies, log) = fx.talk(&fx.drafts_args(), &messages);
  assert!(is_error(&replies[0]));
  assert!(log[0].contains("reason=too-large"), "{}", log[0]);
  assert!(is_error(&replies[1]));
  assert!(log[1].contains("reason=input"), "{}", log[1]);
  for reply in &replies[2..22] {
    assert!(!is_error(reply), "{reply}");
  }
  assert!(is_error(&replies[22]));
  assert!(log[22].contains("reason=daily-limit"), "{}", log[22]);
  // 起動し直しても、置き場のファイルを数えるので、上限は戻らない
  // A restart does not reset the cap: it is counted from the files in the folder
  let (replies, log) = fx.talk(&fx.drafts_args(), &[draft(1, "起動し直した後", "本文")]);
  assert!(is_error(&replies[0]));
  assert!(log[0].contains("reason=daily-limit"));
  let drafts = fs::read_dir(fx.path("Vault/FleetingNotes"))
    .unwrap()
    .filter(|e| {
      e.as_ref()
        .unwrap()
        .file_name()
        .to_str()
        .unwrap()
        .starts_with("Draft-")
    })
    .count();
  assert_eq!(drafts, 20);
}

#[test]
fn the_draft_tool_is_absent_without_a_drafts_folder() {
  let fx = Fixture::new();
  let before = fx.snapshot();
  let (replies, log) = fx.talk(&[], &[list(), draft(1, "置けない", "本文")]);
  assert!(!tool_names(&replies[0]).contains(&DRAFT.to_string()));
  assert_eq!(replies[1]["error"]["code"], -32602);
  assert_eq!(
    log,
    [format!(
      "claudia-memory: call tool={DRAFT} result=refused reason=not-configured"
    )]
  );
  assert_eq!(fx.snapshot(), before);

  // 置き場を AgentMemory の中にはできない / the drafts folder may not be inside AgentMemory
  let status = Command::new(env!("CARGO_BIN_EXE_claudia-memory"))
    .arg("--root")
    .arg(fx.path("AgentMemory"))
    .arg("--drafts-dir")
    .arg(fx.path("AgentMemory/home"))
    .stdin(Stdio::null())
    .stdout(Stdio::null())
    .stderr(Stdio::null())
    .status()
    .unwrap();
  assert_eq!(status.code(), Some(2));
}

#[test]
fn names_ending_in_md_round_trip_through_every_link_the_server_prints() {
  let fx = Fixture::new();
  fx.write(
    "Vault/ResearchNotes/Guide.md.md",
    "---\ndate: 2026-12-17\n---\nGUIDE-BODY\n",
  );
  fx.write("Vault/ResearchNotes/Twin.md.md", "TWIN-RESEARCH\n");
  fx.write("Vault/LiteratureNotes/Twin.md.md", "TWIN-LITERATURE\n");
  fx.write("Vault/ResearchNotes/Linker-Example.md", "[[Guide.md.md]]\n");
  let (replies, _) = fx.talk(
    &fx.notes_args(),
    &[
      recall(1, "ResearchNotes"),
      recall(2, "[[Linker-Example]]"),
      recall(3, "[[Twin.md.md]]"),
    ],
  );
  // 一覧・辿れるノート・候補が出したリンクを、そのまま path に渡す
  // Every link the listing, the followable notes and the candidates print goes straight back into path
  let listing = text_of(&replies[0]);
  assert!(
    listing.contains("- [[ResearchNotes/Guide.md.md]] date=2026-12-17"),
    "{listing}"
  );
  assert!(
    text_of(&replies[1]).contains("[[Guide.md.md]]"),
    "{}",
    text_of(&replies[1])
  );
  assert!(is_error(&replies[2]));
  let candidates = text_of(&replies[2]);
  for candidate in [
    "[[ResearchNotes/Twin.md.md]]",
    "[[LiteratureNotes/Twin.md.md]]",
  ] {
    assert!(candidates.contains(candidate), "{candidates}");
  }
  let (replies, _) = fx.talk(
    &fx.notes_args(),
    &[
      recall(1, "[[ResearchNotes/Guide.md.md]]"),
      recall(2, "[[Guide.md.md]]"),
      recall(3, "[[ResearchNotes/Twin.md.md]]"),
      recall(4, "[[LiteratureNotes/Twin.md.md]]"),
    ],
  );
  for (reply, body) in replies.iter().zip([
    "GUIDE-BODY",
    "GUIDE-BODY",
    "TWIN-RESEARCH",
    "TWIN-LITERATURE",
  ]) {
    assert!(!is_error(reply), "{reply}");
    assert!(text_of(reply).contains(body), "{reply}");
  }
  assert!(text_of(&replies[0]).starts_with("===== [[ResearchNotes/Guide.md.md]] =====\n"));
}

#[test]
fn names_a_printed_wikilink_cannot_lead_back_to_are_never_shown_or_read() {
  let fx = Fixture::new();
  let unlinkable = [
    "Hash#Example",
    "Pipe|Example",
    "Open[Example",
    "Close]Example",
    "Trailing-Example ",
    " Leading-Example",
  ];
  for name in unlinkable {
    fx.write(&format!("Vault/ResearchNotes/{name}.md"), "UNLINKABLE\n");
  }
  fx.write("Vault/LiteratureNotes/Open[Example.md", "UNLINKABLE\n");
  fx.write(
    "Vault/ResearchNotes/Pointer-Example.md",
    "[[Open[Example]] [[Close]Example]] [[ResearchNotes/Close]Example]]\n",
  );
  let (replies, log) = fx.talk(
    &fx.notes_args(),
    &[
      recall(1, "ResearchNotes"),
      // 2 つのフォルダに在っても、候補にしない / not offered as candidates, though in two folders
      recall(2, "[[Open[Example]]"),
      recall(3, "[[ResearchNotes/Close]Example]]"),
      recall(4, "[[Pointer-Example]]"),
    ],
  );
  for reply in &replies {
    assert!(!text_of(reply).contains("UNLINKABLE"), "{reply}");
  }
  let listing = text_of(&replies[0]);
  assert!(listing.contains("読めるノートは 6 件。"), "{listing}");
  for name in unlinkable {
    assert!(!listing.contains(name.trim()), "{name:?}: {listing}");
  }
  for (reply, target) in replies[1..3]
    .iter()
    .zip(["Open[Example", "ResearchNotes/Close]Example"])
  {
    assert!(is_error(reply), "{reply}");
    assert_eq!(
      text_of(reply),
      format!("記憶を読めなかった。記憶もノートも見つからない: [[{target}]]")
    );
  }
  assert_eq!(
    log[1],
    format!("claudia-memory: call tool={RECALL} result=refused reason=read path=[[Open[Example]]")
  );
  // 本文のリンクは、辿れるノートに出さず、辿れないリンクに出す / Body links go to the unresolved list
  let pointer = text_of(&replies[3]);
  assert!(!pointer.contains("ここから辿れるノート"), "{pointer}");
  assert!(
    pointer
      .contains("- [[Open[Example]]\n- [[Close]Example]]\n- [[ResearchNotes/Close]Example]]\n"),
    "{pointer}"
  );
}

#[test]
fn links_written_from_the_vault_root_are_read_only_under_the_given_parent() {
  let fx = Fixture::new();
  fx.write(
    "Vault/ResearchNotes/Linker-Example.md",
    &format!("[[Vault/ResearchNotes/{SESSION}]]\n"),
  );
  let (replies, log) = fx.talk(
    &fx.notes_args(),
    &[
      recall(1, &format!("[[Vault/ResearchNotes/{SESSION}]]")),
      recall(2, "[[Vault/LiteratureNotes/LiteratureNote-Example]]"),
      // 先頭が親フォルダの名前でない 3 段の形と、許可していないフォルダは、今までどおり見つからない
      // A three-part link led by another name, or naming a folder not served, is still not found
      recall(3, &format!("[[Other/ResearchNotes/{SESSION}]]")),
      recall(4, "[[Vault/Secret/Secret-Example]]"),
      recall(5, "[[Vault/ResearchNotes/../Secret/Secret-Example]]"),
      recall(6, "[[Vault/Vault/ResearchNotes/Linker-Example]]"),
      recall(7, "[[Linker-Example]]"),
    ],
  );
  assert!(!is_error(&replies[0]), "{}", replies[0]);
  assert!(text_of(&replies[0]).starts_with(&format!("===== [[ResearchNotes/{SESSION}]] =====\n")));
  assert!(!is_error(&replies[1]), "{}", replies[1]);
  for reply in &replies[2..6] {
    assert!(is_error(reply), "{reply}");
    assert!(!text_of(reply).contains("SECRET"), "{reply}");
  }
  let linker = text_of(&replies[6]);
  assert!(
    linker.contains(&format!("[[Vault/ResearchNotes/{SESSION}]]")),
    "{linker}"
  );
  assert!(
    log[0].contains(&format!("path=[[ResearchNotes/{SESSION}]]")),
    "{log:?}"
  );
}
