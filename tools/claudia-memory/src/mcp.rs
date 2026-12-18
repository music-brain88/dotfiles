//! MCP の口。JSON-RPC の 1 メッセージを受けて、返すメッセージ (あれば) を作る。運び方は知らない。
//! The MCP surface: takes one JSON-RPC message and produces the reply, if any. Knows nothing of the transport.

use serde_json::{json, Value};

use crate::draft::{self, Drafts, NewDraft};
use crate::recall::{self, Asked, LinkError};
use crate::store::{RelPath, Store};
use crate::write::{self, NewMemory, Revision, WriteError, Written};

pub const TOOL_RECALL: &str = "claudia_memory_recall";
pub const TOOL_REMEMBER: &str = "claudia_memory_remember";
pub const TOOL_REVISE: &str = "claudia_memory_revise";
pub const TOOL_PROPOSE: &str = "claudia_memory_propose_core_change";
pub const TOOL_DRAFT: &str = "claudia_memory_draft";
const DEFAULT_PROTOCOL: &str = "2025-06-18";

/// 1 メッセージを処理するのに要るもの。保存先と、今日の日付 (YYYY-MM-DD) を返す時計と、呼び出しの記録の出し先。
/// 時計を外から渡すのは、規則を持つ部分を時刻に依存させず、テストで日付を決められるようにするためである。
/// 記録の出し先を外から渡すのは、どこに出すか (標準エラー、ジャーナル) を運び方の側が決めるためである。
/// What handling a message needs: the store, a clock returning today's date as YYYY-MM-DD, and a sink for
/// the call log. The clock is injected so the rule-bearing parts stay free of wall-clock time and tests can
/// fix the date; the sink is injected because where the log goes (stderr, the journal) is the transport's call.
pub struct Context<'a> {
  pub store: &'a dyn Store,
  pub today: &'a dyn Fn() -> String,
  /// ツールの呼び出し 1 回につき、1 行 (改行を含まない) を受け取る。
  /// Receives one line (without a line break) per tool call.
  pub log: &'a dyn Fn(&str),
}

/// ツールの呼び出し 1 回の記録。ツールが呼ばれたか、通ったか拒否したかを、後から確かめるために出す。
/// 記憶の本文と description は入れない。記録に、記憶の中身を残さないためである。
/// The record of one tool call, emitted so that it can be checked afterwards whether a tool was called and
/// whether it went through. It never carries a memory's body or description: the log must not keep memory content.
struct CallRecord {
  /// 拒否した理由の種類。通ったときは None。 / The kind of refusal; None when the call went through.
  refused: Option<&'static str>,
  /// 対象の記憶のパス。検査を通ったパスだけを入れる。 / The memory's path; only a validated path goes here.
  path: Option<String>,
  /// 下書きのツールが、作ったファイルを後始末で消せずに残したか。残したときの `path` は、残ったファイルの名前。
  /// Whether the draft tool left behind a file its cleanup could not remove; `path` then names that file.
  left: bool,
}

impl CallRecord {
  fn new() -> CallRecord {
    CallRecord {
      refused: None,
      path: None,
      left: false,
    }
  }

  fn refuse(&mut self, kind: &'static str) {
    self.refused = Some(kind);
  }

  /// 記録の 1 行。`tool=<名前> result=ok|refused [reason=<種類>] [left=yes] [path=<パス>]` の形で、パスを最後に置く
  /// (パスは空白を含みうる)。制御文字は `?` に置き換える。呼び出し側が渡した値で、記録の行を増やせないようにするためである。
  /// One log line: `tool=<name> result=ok|refused [reason=<kind>] [left=yes] [path=<path>]`, with the path last
  /// because it may contain spaces. Control characters become `?`, so caller-supplied values cannot add log lines.
  fn line(&self, tool: &str) -> String {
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
    let mut line = format!("tool={tool}");
    match self.refused {
      None => line.push_str(" result=ok"),
      Some(kind) => line.push_str(&format!(" result=refused reason={kind}")),
    }
    if self.left {
      line.push_str(" left=yes");
    }
    if let Some(path) = &self.path {
      let path: String = path
        .chars()
        .map(|c| if c.is_control() { '?' } else { c })
        .collect();
      line.push_str(&format!(" path={path}"));
    }
    line
  }
}

/// サーバーの説明文。届かないクライアントもある (2026-11 の Claude デスクトップ版の Chat には届かなかった) ので、
/// 起動の合図はこれに頼らず、クライアント側の指示文に置く。届くクライアントのために書いておく。
/// Server instructions. Some clients never surface them (Claude desktop Chat did not, as of 2026-11), so the
/// start-of-conversation cue lives in the client's own instructions; this text serves the clients that do.
const INSTRUCTIONS: &str = "クラウディアの記憶 (AgentMemory) を読み書きするサーバーである。会話の最初に claudia_memory_recall を引数なしで呼び、返ってきた索引に従って記憶を読むこと。記憶を足すときは claudia_memory_remember を、直すときは claudia_memory_revise を使う。";

/// サーバーの説明文。ノートの置き場と下書きの置き場を渡したときは、その使い方を書き足す。
/// The server instructions, with the use of notes and drafts added when their places were given.
fn instructions(store: &dyn Store) -> String {
  let mut text = INSTRUCTIONS.to_string();
  if let Some(notes) = store.notes() {
    text.push_str(&format!(
      " AgentMemory の外の、読ませてよいノート (フォルダ: {}) も、claudia_memory_recall の path に [[ノート名]] を渡すと読める。ノートは直せない。",
      notes.folders().join("、")
    ));
  }
  if store.drafts().is_some() {
    text.push_str(
      " 知識の蒸留の下書きは、claudia_memory_draft で下書きの置き場に新しいファイルとして置く。既に在るノートは変えない。",
    );
  }
  text
}

/// この保存先で使えるツールの名前。`tools/list` に出す順に並べる。下書きのツールは、置き場を渡したときだけ使える。
/// The tools this store offers, in `tools/list` order; the draft tool only when a drafts folder was given.
pub fn offered_tools(store: &dyn Store) -> Vec<&'static str> {
  let mut tools = vec![TOOL_RECALL, TOOL_REMEMBER, TOOL_REVISE, TOOL_PROPOSE];
  if store.drafts().is_some() {
    tools.push(TOOL_DRAFT);
  }
  tools
}

fn enum_property(description: &str, values: &[&str]) -> Value {
  json!({ "type": "string", "enum": values, "description": description })
}

fn remember_definition() -> Value {
  json!({
    "name": TOOL_REMEMBER,
    "description": "クラウディアの記憶 (AgentMemory) に、新しい記憶を 1 つ足す。ファイル名は name から決まり (<name>.md)、その枝の索引の受信箱に 1 行足される。既にある記憶は上書きしない (直すときは claudia_memory_revise)。人格の憲法 (core/) には足せない。本文は、事実や判断を書いた後に **Why:** (なぜ覚えるのか)・**How to apply:** (いつ行動に反映するか)・**Limits:** (当てはめない条件) を続ける形にする。",
    "inputSchema": {
      "type": "object",
      "properties": {
        "branch": { "type": "string", "description": "足す先の枝のフォルダ名 (例: home、dotfiles)。省くと home。話題が特定のプロジェクトのものなら、その枝を指定する。" },
        "name": { "type": "string", "description": "記憶の名前。英小文字・数字・ハイフンだけ (例: cafe-wifi-is-slow)。ファイル名と、ほかの記憶からの [[name]] のリンク先になる。" },
        "description": { "type": "string", "description": "1 行の要約。索引に載り、思い出すかどうかの判断に使われる。\" と \\ は使えない。" },
        "type": enum_property("索引が記憶を振り分ける種別。user (利用者について)、feedback (進め方への指示や確認された方法)、project (進行中の作業や制約)、reference (外部の資料や環境の事実)。", write::MEMORY_TYPES),
        "kind": enum_property("記憶の種類。", write::KINDS),
        "subject": enum_property("何についての記憶か。", write::SUBJECTS),
        "scope": enum_property("どこで効く記憶か。", write::SCOPES),
        "authority": enum_property("根拠の強さ。user-explicit (利用者が明言した)、repository (リポジトリに書いてある)、observed (観察した)、inferred (推測した)。", write::AUTHORITIES),
        "status": enum_property("省くと tentative (観察した段階)。利用者が確認したものは active。", write::STATUSES),
        "body": { "type": "string", "description": "記憶の本文 (Markdown)。frontmatter は書かない (サーバーが付ける)。" }
      },
      "required": ["name", "description", "type", "kind", "subject", "scope", "authority", "body"],
      "additionalProperties": false
    }
  })
}

fn revise_definition() -> Value {
  json!({
    "name": TOOL_REVISE,
    "description": "クラウディアの記憶 (AgentMemory) の、既にある記憶を直す。先に claudia_memory_recall でその記憶を読み、返ってきた version をそのまま渡すこと。読んだ後にファイルが変わっていたら、直さずに、いまの中身を返す。渡した項目だけが変わり、modified はサーバーが更新する。name は変えられない。人格の憲法 (core/)・私記 (episodes/)・索引は直せない。",
    "inputSchema": {
      "type": "object",
      "properties": {
        "path": { "type": "string", "description": "直す記憶のパス。AgentMemory のルートからの相対パス (例: home/cafe-wifi-is-slow.md)。" },
        "version": { "type": "string", "description": "claudia_memory_recall がその記憶に付けて返した version (sha256:...)。" },
        "body": { "type": "string", "description": "新しい本文の全文 (Markdown)。frontmatter は書かない。省くと本文は変わらない。" },
        "description": { "type": "string", "description": "新しい 1 行の要約。省くと変わらない。" },
        "kind": enum_property("省くと変わらない。", write::KINDS),
        "subject": enum_property("省くと変わらない。", write::SUBJECTS),
        "scope": enum_property("省くと変わらない。", write::SCOPES),
        "authority": enum_property("省くと変わらない。", write::AUTHORITIES),
        "status": enum_property("省くと変わらない。古くなった記憶は stale、別の記憶に置き換わった記憶は superseded にする。", write::STATUSES)
      },
      "required": ["path", "version"],
      "additionalProperties": false
    }
  })
}

fn propose_definition() -> Value {
  json!({
    "name": TOOL_PROPOSE,
    "description": "人格の憲法 (core/ の記憶) を変えたいときの起案を置く。core/ には書かず、作業記憶のフォルダに起案のファイルを 1 つ作る。起案を core/ に反映するかどうかは、利用者が後で決める。",
    "inputSchema": {
      "type": "object",
      "properties": {
        "target": { "type": "string", "description": "変えたい core の記憶。core/ の下のファイル名から .md を除いたもの (例: values)。" },
        "change": { "type": "string", "description": "変えたい内容。どの記述を、どう変えるか。" },
        "reason": { "type": "string", "description": "変えたい理由。" }
      },
      "required": ["target", "change", "reason"],
      "additionalProperties": false
    }
  })
}

fn recall_definition(store: &dyn Store) -> Value {
  let mut description = "クラウディアの記憶 (AgentMemory) を読む。会話の最初に、引数なしで 1 回呼ぶこと。引数なしで呼ぶと、人格の索引 (core/MEMORY.md) と「家」の索引 (home/MEMORY.md) が返る。返ってきた「ここから辿れる記憶」のパスを path に渡すと、その記憶を読める。各ファイルに付く version は、あとでその記憶を直すときに使う版の印である。".to_string();
  let mut path = "読みたい記憶のパス。AgentMemory のルートからの相対パスで、.md で終わる (例: core/self-model.md)。省くと、最初に読む 2 つの索引が返る。".to_string();
  if let Some(notes) = store.notes() {
    let folders = notes.folders().join("、");
    description.push_str(&format!(
      " AgentMemory の外の、読ませてよいノート (フォルダ: {folders}) も読める。path に [[ノート名]] か [[フォルダ名/ノート名]] を渡すと、まず AgentMemory の中を、無ければそれらのフォルダを探す。同じ名前のノートが 2 つ以上のフォルダに在るときは、読まずに [[フォルダ名/ノート名]] の候補を返す。フォルダ名だけを渡すと、そのフォルダのノートの一覧が返る。ノートは読み出しだけで、直せない (version も付かない)。"
    ));
    path.push_str(&format!(
      " [[ノート名]] か [[フォルダ名/ノート名]] を渡すと、AgentMemory の外のノートも読める (例: [[ClaudeCodeSession-20261218-Example]])。フォルダ名 ({folders}) だけを渡すと、そのフォルダのノートの一覧が返る。"
    ));
  }
  json!({
    "name": TOOL_RECALL,
    "description": description,
    "inputSchema": {
      "type": "object",
      "properties": {
        "path": {
          "type": "string",
          "description": path
        }
      },
      "additionalProperties": false
    }
  })
}

fn draft_definition() -> Value {
  json!({
    "name": TOOL_DRAFT,
    "description": format!(
      "知識の蒸留の下書きを 1 件、下書きの置き場に新しいファイルとして置く。既に在るファイルは変えない。ファイルの名前はサーバーが Draft-YYYYMMDD-<title>.md の形で決め、同じ名前が在れば番号を足す。frontmatter (type: draft、date、created、origin: remote、sources、promoted_to) はサーバーが付ける。下書きを清書してノートにするかどうかは、利用者が後で決める。1 日に置けるのは {} 件まで。",
      draft::MAX_PER_DAY
    ),
    "inputSchema": {
      "type": "object",
      "properties": {
        "title": { "type": "string", "description": format!("下書きの題名。ファイルの名前になる。日本語も使える。{} 文字まで。制御文字と / \\ : * ? \" < > | [ ] # ^ は使えず、. で始めたり終えたりできない。", draft::MAX_TITLE_CHARS) },
        "body": { "type": "string", "description": format!("本文 (Markdown)。frontmatter は書かない (サーバーが付ける)。{} KiB まで。", draft::MAX_BODY_BYTES / 1024) },
        "sources": {
          "type": "array",
          "items": { "type": "string" },
          "description": format!("元にしたノートの名前の並び (例: ClaudeCodeSession-20261218-Example)。[[ ]] は付けても付けなくてもよい。frontmatter の sources に wikilink で書かれる。{} 件まで。省くと空。", draft::MAX_SOURCES)
        }
      },
      "required": ["title", "body"],
      "additionalProperties": false
    }
  })
}

fn ok(id: &Value, result: Value) -> Value {
  json!({ "jsonrpc": "2.0", "id": id, "result": result })
}

fn error(id: &Value, code: i64, message: &str) -> Value {
  json!({ "jsonrpc": "2.0", "id": id, "error": { "code": code, "message": message } })
}

/// ツールの結果。失敗はプロトコルのエラーにせず、isError を立てたテキストで返す (モデルが読んで直せるように)。
/// A tool result. Failures are reported as text with isError set, not as protocol errors, so the model can react.
fn tool_text(id: &Value, text: String, is_error: bool) -> Value {
  ok(
    id,
    json!({ "content": [{ "type": "text", "text": text }], "isError": is_error }),
  )
}

/// 文字列の引数を読む。無い・null・空文字は None にする。文字列でなければ、理由を返す。
/// Reads a string argument: absent, null and empty become None; a non-string yields the reason.
fn string_arg<'a>(arguments: &'a Value, key: &str) -> Result<Option<&'a str>, String> {
  match arguments.get(key) {
    None | Some(Value::Null) => Ok(None),
    Some(Value::String(s)) if s.trim().is_empty() => Ok(None),
    Some(Value::String(s)) => Ok(Some(s.as_str())),
    Some(_) => Err(format!("{key} は文字列で渡すこと。")),
  }
}

/// 書き込みのツールの、文字列の引数を読む。無いか null なら None にする。空文字は拒否する。
/// 空文字を「省いた」と読むと、決まった値でないものが検査を通らずに既定値に化けるか、黙って捨てられる。
/// Reads a string argument of a write tool: absent or null becomes None, and a blank string is refused.
/// Reading blank as "omitted" would let a value outside the schema turn into the default, or vanish, unchecked.
fn write_arg<'a>(arguments: &'a Value, key: &str) -> Result<Option<&'a str>, String> {
  match arguments.get(key) {
    None | Some(Value::Null) => Ok(None),
    Some(Value::String(s)) if s.trim().is_empty() => Err(format!(
      "{key} が空である。省くときは、引数ごと渡さないこと。"
    )),
    Some(Value::String(s)) => Ok(Some(s.as_str())),
    Some(_) => Err(format!("{key} は文字列で渡すこと。")),
  }
}

fn required_arg<'a>(arguments: &'a Value, key: &str) -> Result<&'a str, String> {
  write_arg(arguments, key)?.ok_or_else(|| format!("{key} が要る。"))
}

/// 知らない引数を拒否する。黙って捨てると、呼び出し側は変わったと思い込むためである。
/// Refuses unknown arguments: dropping them silently would let the caller believe they took effect.
fn check_known_args(arguments: &Value, known: &[&str]) -> Result<(), String> {
  let Some(map) = arguments.as_object() else {
    return Ok(());
  };
  match map.keys().find(|k| !known.contains(&k.as_str())) {
    Some(unknown) => Err(format!("知らない引数: {unknown}。")),
    None => Ok(()),
  }
}

fn written_text(headline: &str, written: &Written, note: &str) -> String {
  format!(
    "{headline}\npath: {}\nversion: {}\n{note}",
    written.path, written.version
  )
}

fn write_failure(
  ctx: &Context,
  id: &Value,
  record: &mut CallRecord,
  lead: &str,
  error: WriteError,
) -> Value {
  record.refuse(error.kind());
  let mut text = format!("{lead}{error}");
  // 版が違ったときは、いまの中身を、読み出しと同じ形で付けて返す。呼び出し側は、読み直さずに直し直せる。
  // On a stale version, attach the current content in the recall format so the caller can retry at once.
  if let WriteError::Stale { path, .. } = &error {
    if let Ok(current) = recall::recall(ctx.store, path) {
      text.push_str("\n\n");
      text.push_str(&recall::render(&[current]));
    }
  }
  tool_text(id, text, true)
}

fn call_remember(ctx: &Context, id: &Value, record: &mut CallRecord, arguments: &Value) -> Value {
  let parsed = (|| {
    check_known_args(
      arguments,
      &[
        "branch",
        "name",
        "description",
        "type",
        "kind",
        "subject",
        "scope",
        "authority",
        "status",
        "body",
      ],
    )?;
    Ok::<_, String>(NewMemory {
      branch: write_arg(arguments, "branch")?.unwrap_or(write::DEFAULT_BRANCH),
      name: required_arg(arguments, "name")?,
      description: required_arg(arguments, "description")?,
      memory_type: required_arg(arguments, "type")?,
      kind: required_arg(arguments, "kind")?,
      subject: required_arg(arguments, "subject")?,
      scope: required_arg(arguments, "scope")?,
      authority: required_arg(arguments, "authority")?,
      status: write_arg(arguments, "status")?.unwrap_or(write::DEFAULT_STATUS),
      body: required_arg(arguments, "body")?,
    })
  })();
  let memory = match parsed {
    Ok(memory) => memory,
    Err(reason) => {
      record.refuse("input");
      return tool_text(id, format!("記憶を足せなかった。{reason}"), true);
    }
  };
  // 拒否したときも、どの記憶を足そうとしたかを記録に出す。
  // A refusal is logged with the memory it was aimed at, too.
  record.path = write::target_of(memory.branch, memory.name).map(|p| p.to_string());
  match write::remember(ctx.store, &(ctx.today)(), &memory) {
    Ok(written) => {
      record.path = Some(written.path.to_string());
      tool_text(
        id,
        written_text(
          "記憶を足した。",
          &written,
          &format!("索引 {}/MEMORY.md の受信箱に 1 行足した。", memory.branch),
        ),
        false,
      )
    }
    Err(e) => write_failure(ctx, id, record, "記憶を足せなかった。", e),
  }
}

fn call_revise(ctx: &Context, id: &Value, record: &mut CallRecord, arguments: &Value) -> Value {
  let parsed = (|| {
    if arguments.get("name").is_some() {
      return Err(
        "name は変えられない。ほかの記憶からのリンク ([[name]]) が name で解決されるためである。"
          .to_string(),
      );
    }
    let mut known = vec!["path", "version", "body", "description"];
    known.extend(write::AXES.iter().map(|(axis, _)| *axis));
    check_known_args(arguments, &known)?;
    let path = RelPath::parse(required_arg(arguments, "path")?).map_err(|e| e.to_string())?;
    let version = required_arg(arguments, "version")?;
    let mut revision = Revision {
      body: write_arg(arguments, "body")?,
      description: write_arg(arguments, "description")?,
      axes: Vec::new(),
    };
    for (axis, _) in write::AXES {
      if let Some(value) = write_arg(arguments, axis)? {
        revision.axes.push((*axis, value));
      }
    }
    Ok((path, version, revision))
  })();
  let (path, version, revision) = match parsed {
    Ok(parsed) => parsed,
    Err(reason) => {
      record.refuse("input");
      return tool_text(id, format!("記憶を直せなかった。{reason}"), true);
    }
  };
  record.path = Some(path.to_string());
  match write::revise(ctx.store, &(ctx.today)(), &path, version, &revision) {
    Ok(written) => tool_text(
      id,
      written_text(
        "記憶を直した。",
        &written,
        "続けて直すときは、この version を渡すこと。",
      ),
      false,
    ),
    Err(e) => write_failure(ctx, id, record, "記憶を直せなかった。", e),
  }
}

fn call_propose(ctx: &Context, id: &Value, record: &mut CallRecord, arguments: &Value) -> Value {
  let parsed = (|| {
    check_known_args(arguments, &["target", "change", "reason"])?;
    Ok::<_, String>((
      required_arg(arguments, "target")?,
      required_arg(arguments, "change")?,
      required_arg(arguments, "reason")?,
    ))
  })();
  let (target, change, reason) = match parsed {
    Ok(parsed) => parsed,
    Err(reason) => {
      record.refuse("input");
      return tool_text(id, format!("起案を置けなかった。{reason}"), true);
    }
  };
  match write::propose_core_change(ctx.store, &(ctx.today)(), target, change, reason) {
    Ok(written) => {
      record.path = Some(written.path.to_string());
      tool_text(
        id,
        written_text(
          "core への起案を置いた。core/ は変えていない。",
          &written,
          "起案を core/ に反映するかどうかは、利用者が決める。",
        ),
        false,
      )
    }
    Err(e) => write_failure(ctx, id, record, "起案を置けなかった。", e),
  }
}

/// 記録に出す wikilink の長さの上限 (文字数)。 / The most characters of a wikilink the call log carries.
const MAX_LOGGED_LINK_CHARS: usize = 200;

fn call_recall(store: &dyn Store, id: &Value, record: &mut CallRecord, arguments: &Value) -> Value {
  let path = match string_arg(arguments, "path") {
    Ok(path) => path,
    Err(reason) => {
      record.refuse("input");
      return tool_text(id, reason, true);
    }
  };
  let asked = match path.map(|raw| recall::parse_asked(store, raw)) {
    None => {
      return match recall::recall_start(store) {
        Ok(items) => tool_text(id, recall::render(&items), false),
        Err(e) => {
          record.refuse("read");
          tool_text(id, format!("記憶を読めなかった。{e}"), true)
        }
      }
    }
    Some(Ok(asked)) => asked,
    Some(Err(e)) => {
      record.refuse("read");
      return tool_text(id, format!("記憶を読めなかった。{e}"), true);
    }
  };
  match asked {
    Asked::Path(p) => {
      record.path = Some(p.to_string());
      match recall::recall(store, &p) {
        Ok(item) => tool_text(id, recall::render(&[item]), false),
        Err(e) => {
          record.refuse("read");
          tool_text(id, format!("記憶を読めなかった。{e}"), true)
        }
      }
    }
    Asked::Folder(folder) => {
      record.path = store.notes().map(|notes| notes.folders()[folder].clone());
      match recall::list_folder(store, folder) {
        Some(text) => tool_text(id, text, false),
        None => {
          record.refuse("read");
          tool_text(id, "記憶を読めなかった。".to_string(), true)
        }
      }
    }
    // 読ませないノートと無いノートは、同じ返事と同じ記録にする。在ることを、違いで知らせないためである。
    // A withheld note and a missing one get the same reply and the same log line, so neither betrays existence.
    Asked::Unreadable => {
      record.refuse("read");
      tool_text(
        id,
        "記憶を読めなかった。記憶もノートも見つからない。".to_string(),
        true,
      )
    }
    Asked::Link(target) => {
      let shown: String = target.chars().take(MAX_LOGGED_LINK_CHARS).collect();
      record.path = Some(format!("[[{shown}]]"));
      match recall::recall_link(store, &target) {
        Ok(read) => {
          record.path = Some(read.read);
          tool_text(id, read.text, false)
        }
        Err(LinkError::NotFound) => {
          record.refuse("read");
          tool_text(
            id,
            format!("記憶を読めなかった。記憶もノートも見つからない: [[{target}]]"),
            true,
          )
        }
        Err(LinkError::Ambiguous(candidates)) => {
          record.refuse("ambiguous");
          tool_text(id, recall::render_candidates(&target, &candidates), true)
        }
        Err(LinkError::Store(e)) => {
          record.refuse("read");
          tool_text(id, format!("記憶を読めなかった。{e}"), true)
        }
      }
    }
  }
}

/// 元にしたノートの名前の並びを読む。無いか null なら空の並びにする。
/// Reads the list of source note names; absent or null is an empty list.
fn sources_arg(arguments: &Value) -> Result<Vec<&str>, String> {
  let wrong = || "sources は文字列の並びで渡すこと。".to_string();
  match arguments.get("sources") {
    None | Some(Value::Null) => Ok(Vec::new()),
    Some(Value::Array(items)) => items.iter().map(|v| v.as_str().ok_or_else(wrong)).collect(),
    Some(_) => Err(wrong()),
  }
}

fn call_draft(
  ctx: &Context,
  drafts: &Drafts,
  id: &Value,
  record: &mut CallRecord,
  arguments: &Value,
) -> Value {
  let parsed = (|| {
    check_known_args(arguments, &["title", "body", "sources"])?;
    Ok::<_, String>(NewDraft {
      title: required_arg(arguments, "title")?,
      body: required_arg(arguments, "body")?,
      sources: sources_arg(arguments)?,
    })
  })();
  let new_draft = match parsed {
    Ok(new_draft) => new_draft,
    Err(reason) => {
      record.refuse("input");
      return tool_text(id, format!("下書きを置けなかった。{reason}"), true);
    }
  };
  let today = (ctx.today)();
  // 拒否したときも、題名が検査を通っていれば、どのファイルを置こうとしたかを記録に出す。本文は出さない。
  // A refusal is logged with the file it was aimed at when the title passed its check; the body never is.
  record.path = draft::stem_of(&today, new_draft.title)
    .ok()
    .map(|stem| format!("{stem}.md"));
  match draft::place(drafts, &today, &new_draft) {
    Ok(file_name) => {
      let text = format!(
        "下書きを置いた。既に在るファイルは変えていない。\nfile: {file_name}\n下書きをノートにするかどうかは、利用者が決める。"
      );
      record.path = Some(file_name);
      tool_text(id, text, false)
    }
    Err(refused) => {
      record.refuse(refused.error.kind());
      // 作ったファイルを消せずに残したときは、残ったファイルの名前を、この呼び出しの 1 行の記録に出す。
      // A file left behind by the cleanup is named in this call's one log line.
      if let Some(left) = refused.left {
        record.left = true;
        record.path = Some(left);
      }
      tool_text(id, format!("下書きを置けなかった。{}", refused.error), true)
    }
  }
}

/// 1 メッセージを処理する。通知 (id の無いメッセージ) には何も返さない。
/// Handles one message. Notifications (messages without an id) get no reply.
pub fn handle(ctx: &Context, message: &Value) -> Option<Value> {
  let method = message.get("method").and_then(Value::as_str).unwrap_or("");
  let id = message.get("id")?;
  let params = message.get("params").cloned().unwrap_or(Value::Null);
  let reply = match method {
    "initialize" => {
      let protocol = params
        .get("protocolVersion")
        .and_then(Value::as_str)
        .unwrap_or(DEFAULT_PROTOCOL);
      ok(
        id,
        json!({
          "protocolVersion": protocol,
          "capabilities": { "tools": {} },
          "serverInfo": { "name": "claudia-memory", "version": env!("CARGO_PKG_VERSION") },
          "instructions": instructions(ctx.store)
        }),
      )
    }
    "ping" => ok(id, json!({})),
    "tools/list" => {
      let mut tools = vec![
        recall_definition(ctx.store),
        remember_definition(),
        revise_definition(),
        propose_definition(),
      ];
      if ctx.store.drafts().is_some() {
        tools.push(draft_definition());
      }
      ok(id, json!({ "tools": tools }))
    }
    "tools/call" => {
      let name = params.get("name").and_then(Value::as_str).unwrap_or("");
      let arguments = params.get("arguments").cloned().unwrap_or(Value::Null);
      let mut record = CallRecord::new();
      let reply = match name {
        TOOL_RECALL => call_recall(ctx.store, id, &mut record, &arguments),
        TOOL_REMEMBER => call_remember(ctx, id, &mut record, &arguments),
        TOOL_REVISE => call_revise(ctx, id, &mut record, &arguments),
        TOOL_PROPOSE => call_propose(ctx, id, &mut record, &arguments),
        // 置き場を渡していなければ、知らないツールと同じに扱う。 / Without a drafts folder, as if unknown.
        TOOL_DRAFT => match ctx.store.drafts() {
          Some(drafts) => call_draft(ctx, drafts, id, &mut record, &arguments),
          None => {
            record.refuse("not-configured");
            error(id, -32602, &format!("unknown tool: {name}"))
          }
        },
        _ => {
          record.refuse("unknown-tool");
          error(id, -32602, &format!("unknown tool: {name}"))
        }
      };
      (ctx.log)(&record.line(name));
      reply
    }
    other => error(id, -32601, &format!("method not found: {other}")),
  };
  Some(reply)
}

/// JSON として読めなかった行への返事。 / The reply to a line that is not valid JSON.
pub fn parse_error() -> Value {
  error(&Value::Null, -32700, "parse error")
}

#[cfg(test)]
mod tests {
  use super::*;

  #[test]
  fn a_file_left_by_the_draft_cleanup_stays_inside_the_one_line_of_the_call() {
    let mut record = CallRecord::new();
    record.refuse("symlink");
    record.left = true;
    record.path = Some("Draft-20261218-題 名.md".to_string());
    assert_eq!(
      record.line(TOOL_DRAFT),
      "tool=claudia_memory_draft result=refused reason=symlink left=yes path=Draft-20261218-題 名.md"
    );
    // 残さなかったときは、項目を出さない / Nothing left, no item
    record.left = false;
    assert!(!record.line(TOOL_DRAFT).contains("left="));
  }
}
