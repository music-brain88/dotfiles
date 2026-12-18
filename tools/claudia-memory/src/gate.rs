//! 口ごとの制限。`mcp::handle` の手前と後ろに立ち、その口で有効にしたツールだけを通す。
//! 運び方 (HTTP など) を知らないので、待ち受けを起こさずにテストできる。
//!
//! 検査した値を、そのまま `mcp::handle` に渡す。メソッドの名前・ツールの名前・枝の読み方も `handle` と揃える。
//! 読み方がずれると、検査は通るのに別のものが実行される、という抜け道になるためである。
//!
//! Per-endpoint limits, standing before and after `mcp::handle`: only the tools enabled on this endpoint get
//! through. It knows nothing of the transport (HTTP and so on), so it is testable without listening.
//! The very value that was checked is handed to `mcp::handle`, and the method, tool name and branch are read the
//! way `handle` reads them: any difference would let one thing pass the check and another be executed.

use serde_json::{json, Value};

use crate::mcp::{
  self, Context, TOOL_DRAFT, TOOL_PROPOSE, TOOL_RECALL, TOOL_REMEMBER, TOOL_REVISE,
};
use crate::write;

/// この層で有効にできる、書き込みのツール。`claudia_memory_revise` と `claudia_memory_propose_core_change` は、
/// 書ける範囲を `home/` に絞る検査をまだ持たないので、入れていない。`claudia_memory_draft` は、下書きの置き場に
/// 新しいファイルを作るだけで、既に在るファイルを変えないので、入れてある。
/// The write tools this gate can enable. `claudia_memory_revise` and `claudia_memory_propose_core_change` are
/// left out because no check here confines them to `home/` yet. `claudia_memory_draft` is in: it only creates new
/// files in the drafts folder and never changes an existing one.
pub const ENABLEABLE: &[&str] = &[TOOL_REMEMBER, TOOL_DRAFT];

/// 書き込みを許す枝。`write::DEFAULT_BRANCH` とは別に持つ。既定の枝が変わったときに、枝を省いた書き込みが、
/// 許していない枝に黙って入るのではなく、拒否されるようにするためである。
/// The one branch writes may go to. Kept apart from `write::DEFAULT_BRANCH` so that, should that default ever
/// change, a write omitting the branch is refused instead of silently landing in a branch never allowed here.
const WRITABLE_BRANCH: &str = "home";

const NOT_ENABLED: &str = "not-enabled";
const BRANCH_NOT_ALLOWED: &str = "branch-not-allowed";

/// 1 つの口で有効なツール。作った時点では、読み出しだけが有効である。
/// The tools enabled on one endpoint. A fresh gate allows reading only.
#[derive(Debug, Clone)]
pub struct Gate {
  tools: Vec<&'static str>,
}

impl Default for Gate {
  fn default() -> Gate {
    Gate::read_only()
  }
}

impl Gate {
  pub fn read_only() -> Gate {
    Gate {
      tools: vec![TOOL_RECALL],
    }
  }

  /// 書き込みのツールを 1 つ有効にする。有効にできない名前なら、理由を返す。
  /// Enables one write tool, or says why that name cannot be enabled.
  pub fn enable(&mut self, tool: &str) -> Result<(), String> {
    let Some(known) = ENABLEABLE.iter().find(|t| **t == tool) else {
      return Err(format!(
        "この口で有効にできるツールではない: {tool:?} (有効にできるもの: {})",
        ENABLEABLE.join("、")
      ));
    };
    if !self.is_enabled(known) {
      self.tools.push(known);
    }
    Ok(())
  }

  fn is_enabled(&self, tool: &str) -> bool {
    self.tools.contains(&tool)
  }

  /// `mcp::handle` と同じ約束で、1 メッセージを処理する。通知には何も返さない。
  /// 知っているメソッドだけを渡す。`handle` に後からメソッドが増えても、この層が知るまでは通らない。
  /// Handles one message under the same contract as `mcp::handle`; notifications get no reply. Only known
  /// methods are passed on, so a method later added to `handle` stays closed until this gate learns of it.
  pub fn handle(&self, ctx: &Context, message: &Value) -> Option<Value> {
    let id = message.get("id")?;
    let method = message.get("method").and_then(Value::as_str).unwrap_or("");
    match method {
      "ping" => mcp::handle(ctx, message),
      "initialize" => mcp::handle(ctx, message).map(|reply| self.describe_limits(ctx, reply)),
      "tools/list" => mcp::handle(ctx, message).map(|reply| self.hide_disabled(reply)),
      "tools/call" => match self.refusal(ctx, id, message) {
        Some(refused) => Some(refused),
        None => mcp::handle(ctx, message),
      },
      other => Some(error(id, -32601, &format!("method not found: {other}"))),
    }
  }

  /// ツールの呼び出しを検査する。通してよければ None、拒否するなら返事を返す。
  /// Checks a tool call: None lets it through, otherwise this is the refusal to send back.
  fn refusal(&self, ctx: &Context, id: &Value, message: &Value) -> Option<Value> {
    let null = Value::Null;
    let params = message.get("params").unwrap_or(&null);
    let tool = params.get("name").and_then(Value::as_str).unwrap_or("");
    let arguments = params.get("arguments").unwrap_or(&null);
    if !self.is_enabled(tool) {
      (ctx.log)(&refused_line(tool, NOT_ENABLED, None));
      return Some(error(
        id,
        -32602,
        &format!("tool not enabled on this endpoint: {tool}"),
      ));
    }
    if tool == TOOL_REMEMBER && remember_branch(arguments) != Some(WRITABLE_BRANCH) {
      let target = remember_branch(arguments)
        .zip(arguments.get("name").and_then(Value::as_str))
        .and_then(|(branch, name)| write::target_of(branch, name))
        .map(|path| path.to_string());
      (ctx.log)(&refused_line(tool, BRANCH_NOT_ALLOWED, target.as_deref()));
      let text = format!(
        "記憶を足せなかった。この口から足せる枝は {WRITABLE_BRANCH} だけである。branch は省くか、{WRITABLE_BRANCH} を渡すこと。"
      );
      return Some(json!({
        "jsonrpc": "2.0",
        "id": id,
        "result": { "content": [{ "type": "text", "text": text }], "isError": true }
      }));
    }
    None
  }

  /// `tools/list` の返事から、有効でないツールを除く。`remember` の枝の説明も、この口で通るものに直す。
  /// 直さないと、モデルは説明どおりにほかの枝を指定して、毎回拒否される。
  /// Drops disabled tools from a `tools/list` reply, and narrows the description of `remember`'s branch to what
  /// passes here: left as is, the model would follow it, name other branches, and be refused every time.
  fn hide_disabled(&self, mut reply: Value) -> Value {
    if let Some(tools) = reply
      .pointer_mut("/result/tools")
      .and_then(Value::as_array_mut)
    {
      tools.retain(|tool| {
        tool
          .get("name")
          .and_then(Value::as_str)
          .is_some_and(|name| self.is_enabled(name))
      });
      for tool in tools.iter_mut() {
        if tool.get("name").and_then(Value::as_str) == Some(TOOL_REMEMBER) {
          if let Some(branch) = tool.pointer_mut("/inputSchema/properties/branch") {
            *branch = json!({
              "type": "string",
              "enum": [WRITABLE_BRANCH],
              "description": format!("足す先の枝。この口では {WRITABLE_BRANCH} だけ。省くと {WRITABLE_BRANCH}。")
            });
          }
        }
      }
    }
    reply
  }

  /// サーバーの説明文はすべてのツールを前提に書いてあるので、この口で使えるツールを書き足す。有効にしても、
  /// 保存先が出さないツール (置き場を渡していない下書きのツール) は書かない。
  /// The server instructions assume every tool, so state which ones work on this endpoint. A tool enabled here
  /// but not offered by the store (the draft tool without a drafts folder) is left out.
  fn describe_limits(&self, ctx: &Context, mut reply: Value) -> Value {
    let offered = mcp::offered_tools(ctx.store);
    let usable: Vec<&str> = self
      .tools
      .iter()
      .copied()
      .filter(|tool| offered.contains(tool))
      .collect();
    if let Some(Value::String(text)) = reply.pointer_mut("/result/instructions") {
      text.push_str(&format!(
        " ただし、この口で使えるツールは {} だけである。",
        usable.join("、")
      ));
    }
    reply
  }
}

/// `remember` の枝を、`mcp` の `call_remember` と同じ読み方で読む。省くか null なら既定の枝になる。
/// 文字列でないものは None にする。空文字はそのまま返るので、許す枝と一致せず拒否になる。
/// Reads `remember`'s branch the way `call_remember` in `mcp` does: absent or null is the default branch.
/// A non-string is None; a blank string comes back as is, so it matches no allowed branch and is refused.
fn remember_branch(arguments: &Value) -> Option<&str> {
  match arguments.get("branch") {
    None | Some(Value::Null) => Some(write::DEFAULT_BRANCH),
    Some(Value::String(branch)) => Some(branch),
    Some(_) => None,
  }
}

/// この層が拒否した呼び出しの記録。`mcp` の `CallRecord::line` と同じ形にする。ツールの名前は決まったものだけを
/// 出し、パスは `write::target_of` の検査を通ったものだけを受け取るので、呼び出し側の値で行は増えない。
/// The log line for a call refused here, in the shape of `CallRecord::line` in `mcp`. Only known tool names are
/// printed and the path has passed `write::target_of`, so caller-supplied values cannot add lines.
fn refused_line(tool: &str, reason: &str, path: Option<&str>) -> String {
  let known = [
    TOOL_RECALL,
    TOOL_REMEMBER,
    TOOL_REVISE,
    TOOL_PROPOSE,
    TOOL_DRAFT,
  ];
  let tool = if known.contains(&tool) {
    tool
  } else {
    "unknown"
  };
  let mut line = format!("tool={tool} result=refused reason={reason}");
  if let Some(path) = path {
    line.push_str(&format!(" path={path}"));
  }
  line
}

fn error(id: &Value, code: i64, message: &str) -> Value {
  json!({ "jsonrpc": "2.0", "id": id, "error": { "code": code, "message": message } })
}

#[cfg(test)]
mod tests {
  use super::*;
  use crate::store::{RelPath, Store, StoreError};
  use std::cell::RefCell;
  use std::collections::BTreeMap;

  /// 書き込みを覚えておく、メモリ上の保存先。 / An in-memory store that remembers writes.
  struct MemStore(RefCell<BTreeMap<String, String>>);

  impl MemStore {
    fn new() -> MemStore {
      let index = "# 索引\n\n## 受信箱\n\n";
      let files = [
        ("core/MEMORY.md", index),
        ("core/values.md", "---\nname: values\n---\n\n誠実さ。\n"),
        ("home/MEMORY.md", index),
        ("dotfiles/MEMORY.md", index),
        ("HOME/MEMORY.md", index),
        ("workbench/obsidian/_reachability.md", "置き場\n"),
      ];
      MemStore(RefCell::new(
        files
          .iter()
          .map(|(path, body)| (path.to_string(), body.to_string()))
          .collect(),
      ))
    }
  }

  impl Store for MemStore {
    fn read(&self, path: &RelPath) -> Result<String, StoreError> {
      let files = self.0.borrow();
      let body = files.get(path.as_str()).cloned();
      body.ok_or_else(|| StoreError::NotFound(path.to_string()))
    }
    fn exists(&self, path: &RelPath) -> bool {
      self.0.borrow().contains_key(path.as_str())
    }
    fn markdown_files(&self) -> Vec<RelPath> {
      Vec::new()
    }
    fn create(&self, path: &RelPath, body: &str) -> Result<(), StoreError> {
      self
        .0
        .borrow_mut()
        .insert(path.to_string(), body.to_string());
      Ok(())
    }
    fn replace(&self, path: &RelPath, body: &str) -> Result<(), StoreError> {
      self.create(path, body)
    }
  }

  struct Outcome {
    reply: Option<Value>,
    log: Vec<String>,
    /// 呼ぶ前に無かったか、中身が変わったファイル。 / Files that are new or changed after the call.
    touched: Vec<String>,
  }

  fn run(gate: &Gate, message: &Value) -> Outcome {
    let store = MemStore::new();
    let before = store.0.borrow().clone();
    let log = RefCell::new(Vec::new());
    let reply = gate.handle(
      &Context {
        store: &store,
        today: &|| "2026-12-17".to_string(),
        log: &|line| log.borrow_mut().push(line.to_string()),
      },
      message,
    );
    let touched = store
      .0
      .borrow()
      .iter()
      .filter(|(path, body)| before.get(*path) != Some(body))
      .map(|(path, _)| path.clone())
      .collect();
    Outcome {
      reply,
      log: log.into_inner(),
      touched,
    }
  }

  fn with_remember() -> Gate {
    let mut gate = Gate::read_only();
    gate.enable(TOOL_REMEMBER).unwrap();
    gate
  }

  fn call(tool: &str, arguments: Value) -> Value {
    json!({ "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": { "name": tool, "arguments": arguments } })
  }

  fn memory() -> Value {
    json!({
      "name": "cafe-wifi", "description": "カフェの wifi は遅い", "type": "reference", "kind": "fact",
      "subject": "tool", "scope": "global", "authority": "observed", "body": "SECRET-BODY"
    })
  }

  fn memory_in(branch: Value) -> Value {
    let mut memory = memory();
    memory["branch"] = branch;
    memory
  }

  fn listed(gate: &Gate) -> Vec<Value> {
    let list = json!({ "jsonrpc": "2.0", "id": 1, "method": "tools/list" });
    let reply = run(gate, &list).reply.unwrap();
    reply["result"]["tools"].as_array().unwrap().clone()
  }

  fn names(tools: &[Value]) -> Vec<&str> {
    tools.iter().map(|t| t["name"].as_str().unwrap()).collect()
  }

  #[test]
  fn every_write_tool_is_refused_by_default_and_leaves_one_log_line() {
    let calls = [
      (TOOL_REMEMBER, memory()),
      (
        TOOL_REVISE,
        json!({ "path": "core/values.md", "version": "sha256:0", "body": "x" }),
      ),
      (
        TOOL_PROPOSE,
        json!({ "target": "values", "change": "x", "reason": "y" }),
      ),
    ];
    for (tool, arguments) in calls {
      let outcome = run(&Gate::read_only(), &call(tool, arguments));
      assert_eq!(outcome.reply.unwrap()["error"]["code"], -32602, "{tool}");
      assert_eq!(
        outcome.log,
        [format!("tool={tool} result=refused reason=not-enabled")]
      );
      assert!(outcome.touched.is_empty(), "{tool}: {:?}", outcome.touched);
    }
  }

  #[test]
  fn enabling_remember_does_not_open_the_other_write_tools() {
    for tool in [TOOL_REVISE, TOOL_PROPOSE, "claudia_memory_forget", ""] {
      let outcome = run(&with_remember(), &call(tool, json!({})));
      assert_eq!(outcome.reply.unwrap()["error"]["code"], -32602, "{tool}");
      assert_eq!(outcome.log.len(), 1);
    }
  }

  #[test]
  fn only_known_write_tools_can_be_enabled() {
    for tool in [TOOL_REVISE, TOOL_PROPOSE, "remember", "", "*"] {
      assert!(Gate::read_only().enable(tool).is_err(), "{tool}");
    }
    let mut gate = with_remember();
    gate.enable(TOOL_REMEMBER).unwrap();
    assert_eq!(names(&listed(&gate)), [TOOL_RECALL, TOOL_REMEMBER]);
  }

  #[test]
  fn the_tool_list_shows_enabled_tools_only() {
    assert_eq!(names(&listed(&Gate::read_only())), [TOOL_RECALL]);
    let tools = listed(&with_remember());
    assert_eq!(names(&tools), [TOOL_RECALL, TOOL_REMEMBER]);
    assert_eq!(
      tools[1]["inputSchema"]["properties"]["branch"]["enum"],
      json!(["home"])
    );
  }

  #[test]
  fn the_server_instructions_name_the_tools_that_work_here() {
    let hello = json!({ "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {} });
    let reply = run(&Gate::read_only(), &hello).reply.unwrap();
    let text = reply["result"]["instructions"].as_str().unwrap();
    assert!(
      text.ends_with("この口で使えるツールは claudia_memory_recall だけである。"),
      "{text}"
    );
  }

  #[test]
  fn remember_writes_to_home_when_the_branch_is_home_omitted_or_null() {
    for arguments in [memory(), memory_in(Value::Null), memory_in(json!("home"))] {
      let outcome = run(&with_remember(), &call(TOOL_REMEMBER, arguments));
      assert_eq!(outcome.reply.unwrap()["result"]["isError"], false);
      assert_eq!(outcome.touched, ["home/MEMORY.md", "home/cafe-wifi.md"]);
      assert_eq!(
        outcome.log,
        ["tool=claudia_memory_remember result=ok path=home/cafe-wifi.md"]
      );
    }
  }

  #[test]
  fn remember_refuses_every_other_branch_value() {
    let branches = [
      json!("dotfiles"),
      json!("core"),
      json!("HOME"),
      json!(" home"),
      json!("home "),
      json!("home/"),
      json!("./home"),
      json!("home/../dotfiles"),
      json!("home\u{0}"),
      json!("home\ntool=x"),
      json!(""),
      json!("  "),
      json!(0),
      json!(true),
      json!(["home"]),
      json!({ "home": "home" }),
    ];
    for branch in branches {
      let outcome = run(
        &with_remember(),
        &call(TOOL_REMEMBER, memory_in(branch.clone())),
      );
      assert_eq!(
        outcome.reply.unwrap()["result"]["isError"],
        true,
        "{branch}"
      );
      assert!(
        outcome.touched.is_empty(),
        "{branch}: {:?}",
        outcome.touched
      );
      assert_eq!(outcome.log.len(), 1, "{branch}");
      let line = &outcome.log[0];
      assert!(
        line.starts_with("tool=claudia_memory_remember result=refused reason=branch-not-allowed")
      );
      assert!(
        !line.contains('\n') && !line.contains("SECRET-BODY"),
        "{line}"
      );
    }
  }

  #[test]
  fn a_refused_branch_is_logged_with_the_memory_it_was_aimed_at() {
    let message = call(TOOL_REMEMBER, memory_in(json!("dotfiles")));
    assert_eq!(
      run(&with_remember(), &message).log,
      ["tool=claudia_memory_remember result=refused reason=branch-not-allowed path=dotfiles/cafe-wifi.md"]
    );
  }

  /// `handle` は `id: null` も「id がある」と読んで処理するので、この層も同じく検査する。
  /// `handle` treats `id: null` as having an id and executes it, so this gate must check it as well.
  #[test]
  fn a_null_id_does_not_slip_past_the_gate() {
    let mut message = call(TOOL_REMEMBER, memory());
    message["id"] = Value::Null;
    let outcome = run(&Gate::read_only(), &message);
    assert!(outcome.reply.unwrap().get("error").is_some());
    assert!(outcome.touched.is_empty());
  }

  #[test]
  fn notifications_and_arrays_run_nothing() {
    let mut notification = call(TOOL_REMEMBER, memory());
    notification.as_object_mut().unwrap().remove("id");
    let batch = json!([
      call(TOOL_REMEMBER, memory()),
      call(
        TOOL_REVISE,
        json!({ "path": "core/values.md", "version": "sha256:0" })
      )
    ]);
    for message in [notification, batch, json!("tools/call"), Value::Null] {
      let outcome = run(&with_remember(), &message);
      assert!(outcome.reply.is_none() && outcome.log.is_empty() && outcome.touched.is_empty());
    }
  }

  #[test]
  fn unknown_methods_never_reach_the_handler() {
    for method in [
      json!("tools/Call"),
      json!("resources/list"),
      json!(["tools/call"]),
    ] {
      let message = json!({ "jsonrpc": "2.0", "id": 1, "method": method, "params": { "name": TOOL_REMEMBER, "arguments": memory() } });
      let outcome = run(&with_remember(), &message);
      assert_eq!(outcome.reply.unwrap()["error"]["code"], -32601);
      assert!(outcome.touched.is_empty());
    }
  }
}
