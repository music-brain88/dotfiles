//! 書き込み。記憶を足す・直す・core への起案を置く、の 3 つと、そのときに機械で守る 4 つの規則を持つ。
//!
//! - G1 層のゲート: `core/` には書けない。`episodes/` は足すだけで、既存のファイルは直せない。
//! - G2 スキーマの検査: 新しく書く frontmatter は決まった形にする。既存の記憶は、変える箇所だけを検査する。
//! - G3 黙って上書きしない: 直すときは、呼び出し側が読んだ版と、いまのファイルが同じときだけ通す。
//! - G4 索引の整合: 記憶を足したら、同じ呼び出しの中で、その枝の索引の受信箱に 1 行足す。
//!
//! 規則の正は AgentMemory の `core/memory-change-policy.md` と `core/agent-memory-ontology.md` にある。
//! ここはその 2 つを実装するだけで、列挙値はコードに書いてある。運び方 (mcp) は知らない。
//!
//! Writes: remembering, revising, and filing a proposal for a core change, with four machine-enforced rules.
//! G1 layer gate, G2 schema check (strict for new files, changed fields only for existing ones),
//! G3 no silent overwrite (the caller's version must match), G4 index consistency (an inbox line per new memory).
//! The rules themselves live in the vault; this module only implements them and knows nothing of the transport.

use std::fmt;

use crate::frontmatter::Document;
use crate::recall::version_of;
use crate::store::{RelPath, Store, StoreError};

pub const KINDS: &[&str] = &[
  "disposition",
  "preference",
  "fact",
  "decision",
  "procedure",
  "goal",
  "state",
  "episode",
];
pub const SUBJECTS: &[&str] = &["agent", "user", "project", "tool"];
pub const SCOPES: &[&str] = &["global", "project"];
pub const AUTHORITIES: &[&str] = &["user-explicit", "repository", "observed", "inferred"];
pub const STATUSES: &[&str] = &["tentative", "active", "stale", "superseded"];
/// `metadata.type` の値。索引を作る build_memory_index.py が、記憶を枝に振り分けるのに使う。
/// Values of `metadata.type`, which build_memory_index.py uses to sort memories into branches.
pub const MEMORY_TYPES: &[&str] = &["user", "feedback", "project", "reference"];

/// 直せる軸と、その軸が取れる値。 / The axes that can be revised, with their allowed values.
pub const AXES: &[(&str, &[&str])] = &[
  ("kind", KINDS),
  ("subject", SUBJECTS),
  ("scope", SCOPES),
  ("authority", AUTHORITIES),
  ("status", STATUSES),
];

pub const DEFAULT_BRANCH: &str = "home";
pub const DEFAULT_STATUS: &str = "tentative";
/// 起案を置くフォルダ。作業記憶の層にあり、忘却が既定である。
/// Where proposals are filed: the working-memory layer, forgotten by default.
pub const PROPOSAL_DIR: &str = "workbench/obsidian";

const INDEX_FILE: &str = "MEMORY.md";
const INBOX_HEADING: &str = "受信箱";
const MAX_NAME_CHARS: usize = 80;
/// 索引が 1 件の description に割り当てている予算 (UTF-8 のバイト数)。build_memory_index.py と同じ値。
/// The index's per-description budget in UTF-8 bytes; the same value as in build_memory_index.py.
const MAX_DESCRIPTION_BYTES: usize = 600;

#[derive(Debug, PartialEq, Eq)]
pub enum WriteError {
  /// G1: その層には書けない。 / The layer does not accept this write.
  Layer(String),
  /// G2: frontmatter の形が決まりに合わない。 / The frontmatter breaks the schema.
  Schema(String),
  /// G3: 呼び出し側が読んだ版と、いまのファイルが違う。いまの中身を持つ。
  /// The caller's version is not the current one; carries the current content.
  Stale {
    path: RelPath,
    current: String,
  },
  /// G4: 索引に 1 行足せない。 / The index line cannot be added.
  Index(String),
  /// 入力が足りないか、形が違う。 / The input is missing something or malformed.
  Input(String),
  Store(StoreError),
}

impl fmt::Display for WriteError {
  fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
    match self {
      WriteError::Layer(m) => write!(f, "層のゲートが拒否した。{m}"),
      WriteError::Schema(m) => write!(f, "スキーマの検査が拒否した。{m}"),
      WriteError::Stale { path, .. } => write!(
        f,
        "直前に読んだ版と、いまの {path} が違うので直さなかった。いまの中身を読み直してから、もう一度直すこと。"
      ),
      WriteError::Index(m) => write!(f, "索引に足せないので、記憶も書かなかった。{m}"),
      WriteError::Input(m) => write!(f, "入力を受け付けられない。{m}"),
      WriteError::Store(e) => write!(f, "{e}"),
    }
  }
}

impl WriteError {
  /// 拒否した理由の種類。呼び出しの記録に出す、決まった短い語である。
  /// The kind of refusal: a fixed short word for the call log.
  pub fn kind(&self) -> &'static str {
    match self {
      WriteError::Layer(_) => "layer",
      WriteError::Schema(_) => "schema",
      WriteError::Stale { .. } => "stale",
      WriteError::Index(_) => "index",
      WriteError::Input(_) => "input",
      WriteError::Store(_) => "store",
    }
  }
}

impl From<StoreError> for WriteError {
  fn from(e: StoreError) -> WriteError {
    WriteError::Store(e)
  }
}

/// 書けた結果。 / The outcome of a successful write.
#[derive(Debug, PartialEq, Eq)]
pub struct Written {
  pub path: RelPath,
  pub version: String,
}

/// 新しく足す記憶。 / A memory to add.
#[derive(Debug, Clone)]
pub struct NewMemory<'a> {
  pub branch: &'a str,
  pub name: &'a str,
  pub description: &'a str,
  pub memory_type: &'a str,
  pub kind: &'a str,
  pub subject: &'a str,
  pub scope: &'a str,
  pub authority: &'a str,
  pub status: &'a str,
  pub body: &'a str,
}

/// 既存の記憶への変更。None の項目は変えない。 / Changes to an existing memory; None leaves a field alone.
#[derive(Debug, Clone, Default)]
pub struct Revision<'a> {
  pub body: Option<&'a str>,
  pub description: Option<&'a str>,
  /// (軸の名前, 新しい値)。軸の名前は `AXES` のどれか。 / (axis, new value); the axis is one of `AXES`.
  pub axes: Vec<(&'a str, &'a str)>,
}

fn is_slug(value: &str, allow_upper_and_underscore: bool) -> bool {
  let mut chars = value.chars();
  let first_ok = chars
    .next()
    .map(|c| {
      c.is_ascii_lowercase()
        || c.is_ascii_digit()
        || (allow_upper_and_underscore && c.is_ascii_uppercase())
    })
    .unwrap_or(false);
  first_ok
    && value.chars().all(|c| {
      c.is_ascii_lowercase()
        || c.is_ascii_digit()
        || c == '-'
        || (allow_upper_and_underscore && (c.is_ascii_uppercase() || c == '_'))
    })
}

fn check_name(name: &str) -> Result<(), WriteError> {
  if !is_slug(name, false) || name.chars().count() > MAX_NAME_CHARS {
    return Err(WriteError::Schema(format!(
      "name は英小文字・数字・ハイフンだけで、英小文字か数字で始め、{MAX_NAME_CHARS} 文字以内にする: {name:?}"
    )));
  }
  Ok(())
}

fn check_description(description: &str) -> Result<(), WriteError> {
  let trimmed = description.trim();
  if trimmed.is_empty() {
    return Err(WriteError::Schema("description が空である".into()));
  }
  // frontmatter には引用符で囲んだ 1 行として書く。索引のスクリプトは外側の引用符を外すだけなので、
  // 中に引用符や逆斜線があると、読む道具によって値が変わる。
  // It is written as one double-quoted line. The index script only strips the outer quotes, so an inner
  // quote or backslash would make different readers see different values.
  if trimmed.contains(['\n', '\r', '"', '\\']) {
    return Err(WriteError::Schema(
      "description は 1 行で書き、\" と \\ を使わない (かぎ括弧を使う)".into(),
    ));
  }
  if trimmed.len() > MAX_DESCRIPTION_BYTES {
    return Err(WriteError::Schema(format!(
      "description が {} バイトあり、索引の予算の {MAX_DESCRIPTION_BYTES} バイトを超えている",
      trimmed.len()
    )));
  }
  Ok(())
}

fn check_enum(field: &str, value: &str, allowed: &[&str]) -> Result<(), WriteError> {
  if allowed.contains(&value) {
    Ok(())
  } else {
    Err(WriteError::Schema(format!(
      "{field} は {} のどれかにする: {value:?}",
      allowed.join(" | ")
    )))
  }
}

fn check_body(body: &str) -> Result<(), WriteError> {
  if body.trim().is_empty() {
    return Err(WriteError::Input("本文が空である".into()));
  }
  Ok(())
}

/// frontmatter の後ろに置く本文の形にそろえる。空行を 1 つ挟み、末尾は改行 1 つにする。
/// Normalizes a body for placement after the frontmatter: one blank line before, one newline at the end.
fn body_after_frontmatter(body: &str) -> String {
  format!("\n{}\n", body.trim())
}

fn first_component(path: &RelPath) -> &str {
  path.as_str().split('/').next().unwrap_or("")
}

fn file_name(path: &RelPath) -> &str {
  path.as_str().rsplit('/').next().unwrap_or("")
}

/// 記憶を足す先のパス。`branch` と `name` が、どちらも決まった形のときだけ返す。
/// 呼び出しの記録が、拒否した書き込みの対象を出すのに使う。検査を通った値だけでパスを作る。
/// The path a new memory would take, returned only when both `branch` and `name` are well-formed.
/// The call log uses it to name the target of a refused write; the path is built from checked values only.
pub fn target_of(branch: &str, name: &str) -> Option<RelPath> {
  if !is_slug(branch, true) || check_name(name).is_err() {
    return None;
  }
  RelPath::parse(&format!("{branch}/{name}.md")).ok()
}

/// 受信箱の節に 1 行足した索引を返す。受信箱の見出しが無ければ None。
/// Returns the index with one more inbox line, or None when it has no inbox heading.
fn with_inbox_line(index: &str, line: &str) -> Option<String> {
  let mut lines: Vec<&str> = index.lines().collect();
  let heading = lines
    .iter()
    .position(|l| l.starts_with("## ") && l.contains(INBOX_HEADING))?;
  let end = lines
    .iter()
    .enumerate()
    .skip(heading + 1)
    .find(|(_, l)| l.starts_with("## ") || l.starts_with("# "))
    .map(|(i, _)| i)
    .unwrap_or(lines.len());
  // 節の最後の、空でない行の後ろに足す。その行が箇条書きでなければ、空行を 1 つ挟む。
  // Append after the last non-empty line of the section, with a blank line first unless that line is a bullet.
  let last = (heading..end)
    .rev()
    .find(|&i| !lines[i].trim().is_empty())
    .unwrap_or(heading);
  let mut insert_at = last + 1;
  if !lines[last].starts_with("- ") {
    lines.insert(insert_at, "");
    insert_at += 1;
  }
  lines.insert(insert_at, line);
  Some(format!("{}\n", lines.join("\n")))
}

/// 記憶を足す。 / Adds a memory.
pub fn remember(store: &dyn Store, today: &str, memory: &NewMemory) -> Result<Written, WriteError> {
  // 索引を読んでから書き戻すまでの間に、別のプロセスが同じ索引に行を足すと、その行が消える。
  // 読む前から書き終えるまで、保存先を独り占めする。
  // Another process adding a line between this read of the index and its write-back would lose that line,
  // so the store is held from before the read until the write is done.
  let _lock = store.lock()?;
  if !is_slug(memory.branch, true) {
    return Err(WriteError::Input(format!(
      "branch は枝のフォルダ名 1 つで渡す (例: home、dotfiles): {:?}",
      memory.branch
    )));
  }
  if memory.branch == "core" {
    return Err(WriteError::Layer(
      "core/ (人格の憲法) には書けない。変えたいときは claudia_memory_propose_core_change で起案を置く".into(),
    ));
  }
  check_name(memory.name)?;
  check_description(memory.description)?;
  check_enum("type", memory.memory_type, MEMORY_TYPES)?;
  check_enum("kind", memory.kind, KINDS)?;
  check_enum("subject", memory.subject, SUBJECTS)?;
  check_enum("scope", memory.scope, SCOPES)?;
  check_enum("authority", memory.authority, AUTHORITIES)?;
  check_enum("status", memory.status, STATUSES)?;
  check_body(memory.body)?;

  let path = RelPath::parse(&format!("{}/{}.md", memory.branch, memory.name))?;
  if store.exists(&path) {
    return Err(WriteError::Input(format!(
      "{path} は既にある。直すときは claudia_memory_revise を使い、別の記憶なら name を変える"
    )));
  }

  // 先に索引を読み、足せることを確かめてから、記憶を書く。
  // Read the index and make sure the line can be added before writing the memory.
  let index_path = RelPath::parse(&format!("{}/{INDEX_FILE}", memory.branch))?;
  let index = match store.read(&index_path) {
    Ok(index) => index,
    Err(StoreError::NotFound(_)) => {
      return Err(WriteError::Index(format!(
        "枝 {} に {INDEX_FILE} が無い。枝の名前を確かめること",
        memory.branch
      )))
    }
    Err(e) => return Err(e.into()),
  };
  let description = memory.description.trim();
  let entry = format!("- [{0}]({0}.md) — {description}", memory.name);
  let Some(new_index) = with_inbox_line(&index, &entry) else {
    return Err(WriteError::Index(format!(
      "{index_path} に「{INBOX_HEADING}」の見出しが無い"
    )));
  };

  // 軸は最上位に書く (スキーマの正の形)。metadata.type は、索引が枝を決めるのに使う。
  // The axes go at the top level, as the schema defines; metadata.type lets the index pick a branch.
  let text = format!(
    "---\nname: {name}\ndescription: \"{description}\"\ntype: agent-memory\nkind: {kind}\nsubject: {subject}\nscope: {scope}\nauthority: {authority}\nstatus: {status}\nmodified: {today}\nmetadata:\n  type: {memory_type}\n---\n{body}",
    name = memory.name,
    kind = memory.kind,
    subject = memory.subject,
    scope = memory.scope,
    authority = memory.authority,
    status = memory.status,
    memory_type = memory.memory_type,
    body = body_after_frontmatter(memory.body),
  );

  store.create(&path, &text)?;
  if let Err(e) = store.replace(&index_path, &new_index) {
    store.undo_create(&path);
    return Err(WriteError::Index(format!(
      "{index_path} を書けなかった。{e}"
    )));
  }
  Ok(Written {
    version: version_of(&text),
    path,
  })
}

/// 既存の記憶を直す。 / Revises an existing memory.
pub fn revise(
  store: &dyn Store,
  today: &str,
  path: &RelPath,
  version: &str,
  revision: &Revision,
) -> Result<Written, WriteError> {
  match first_component(path) {
    "core" => {
      return Err(WriteError::Layer(
        "core/ (人格の憲法) は直せない。変えたいときは claudia_memory_propose_core_change で起案を置く".into(),
      ))
    }
    "episodes" => {
      return Err(WriteError::Layer(
        "episodes/ (私記) は足すだけで、既存のファイルは直せない".into(),
      ))
    }
    _ => {}
  }
  let name = file_name(path);
  if name == INDEX_FILE || name == "INDEX.md" || path.as_str().split('/').any(|c| c == "index") {
    return Err(WriteError::Layer(format!(
      "{path} は索引である。索引は直せない (記憶の description を直すと、次に索引を作り直したときに反映される)"
    )));
  }
  // 版を確かめてから書くまでの間に、別のプロセスが同じ記憶を直すと、その変更を黙って上書きしてしまう。
  // The version check and the write must not be separated by another process's revision of the same memory.
  let _lock = store.lock()?;
  if revision.body.is_none() && revision.description.is_none() && revision.axes.is_empty() {
    return Err(WriteError::Input(
      "変える項目が 1 つも無い。body・description・軸のどれかを渡す".into(),
    ));
  }

  let current = store.read(path)?;
  if version_of(&current) != version.trim() {
    return Err(WriteError::Stale {
      path: path.clone(),
      current,
    });
  }

  // 検査するのは、変える箇所だけである。変えない軸が欠けていても、形が古くても、拒否しない。
  // Only what changes is checked: untouched axes may be missing or in an older shape.
  let mut document = Document::parse(&current);
  let touches_frontmatter = revision.description.is_some() || !revision.axes.is_empty();
  if touches_frontmatter && !document.has_frontmatter() {
    return Err(WriteError::Schema(format!(
      "{path} には frontmatter が無いので、description と軸は変えられない。本文だけなら直せる"
    )));
  }
  if let Some(description) = revision.description {
    check_description(description)?;
    document.set("description", &format!("\"{}\"", description.trim()));
  }
  for (axis, value) in &revision.axes {
    let Some((_, allowed)) = AXES.iter().find(|(known, _)| known == axis) else {
      return Err(WriteError::Schema(format!("直せる軸ではない: {axis}")));
    };
    check_enum(axis, value, allowed)?;
    document.set(axis, value);
  }
  if let Some(body) = revision.body {
    check_body(body)?;
    if document.has_frontmatter() {
      document.set_body(body_after_frontmatter(body));
    } else {
      // frontmatter の無い記憶では、本文がファイルの全文になる。本文が frontmatter の形で始まると、
      // 検査していない軸の値が、そのまま記憶の frontmatter になる。
      // In a memory without frontmatter the body is the whole file, so a body opening with a frontmatter
      // block would install axis values that were never checked.
      let text = format!("{}\n", body.trim());
      if Document::parse(&text).has_frontmatter() {
        return Err(WriteError::Schema(format!(
          "{path} には frontmatter が無い。本文を frontmatter (--- で囲んだ部分) で始めることはできない"
        )));
      }
      document.set_body(text);
    }
  }
  let unchanged_except_date = document.render() == current;
  if unchanged_except_date {
    return Err(WriteError::Input(
      "渡された内容が、いまの記憶と同じである".into(),
    ));
  }
  // modified はサーバーが付ける。frontmatter が無い記憶には、付ける場所が無い。
  // The server stamps `modified`; a file without frontmatter has nowhere to carry it.
  document.set("modified", today);

  let text = document.render();
  store.replace(path, &text)?;
  Ok(Written {
    version: version_of(&text),
    path: path.clone(),
  })
}

/// core の記憶を変えたいときの起案を、作業記憶の層に置く。core には書かない。
/// Files a proposal for changing a core memory in the working-memory layer; core itself is never written.
pub fn propose_core_change(
  store: &dyn Store,
  today: &str,
  target: &str,
  change: &str,
  reason: &str,
) -> Result<Written, WriteError> {
  if !is_slug(target, true) {
    return Err(WriteError::Input(format!(
      "target は core/ の下のファイル名から .md を除いたもので渡す (例: values): {target:?}"
    )));
  }
  let target_path = RelPath::parse(&format!("core/{target}.md"))?;
  if !store.exists(&target_path) {
    return Err(WriteError::Input(format!("{target_path} が無い")));
  }
  if change.trim().is_empty() || reason.trim().is_empty() {
    return Err(WriteError::Input(
      "change (変えたい内容) と reason (理由) の両方が要る".into(),
    ));
  }
  let _lock = store.lock()?;
  let text = format!(
    "---\ntype: agent-workbench\nkind: core-proposal\ntarget: {target_path}\ncreated: {today}\n---\n\n# core への起案: {target_path}\n\n## 変えたい内容\n\n{}\n\n## 理由\n\n{}\n",
    change.trim(),
    reason.trim()
  );
  let date = today.replace('-', "");
  let slug = target.to_ascii_lowercase().replace('_', "-");
  // 同じ日に同じ対象への起案が既にあれば、番号を付けて別のファイルにする。既存の起案は上書きしない。
  // A second proposal for the same target on the same day gets a numbered file; nothing is overwritten.
  for n in 1..=9 {
    let suffix = if n == 1 {
      String::new()
    } else {
      format!("-{n}")
    };
    let path = RelPath::parse(&format!(
      "{PROPOSAL_DIR}/{date}-core-proposal-{slug}{suffix}.md"
    ))?;
    match store.create(&path, &text) {
      Ok(()) => {
        return Ok(Written {
          version: version_of(&text),
          path,
        })
      }
      Err(StoreError::AlreadyExists(_)) => continue,
      Err(e) => return Err(e.into()),
    }
  }
  Err(WriteError::Input(format!(
    "今日は {target_path} への起案が既に 9 件ある"
  )))
}

#[cfg(test)]
mod tests {
  use super::*;
  use std::cell::RefCell;
  use std::collections::BTreeMap;

  const TODAY: &str = "2026-12-08";
  const HOME_INDEX: &str =
    "- [Core index](../core/MEMORY.md)\n\n## 受信箱\n\n新しい記憶を保存したら、この下に 1 行足す。\n";

  /// メモリ上の保存先。`fail_replace` に入れたパスへの置き換えは失敗させる。
  /// An in-memory store; replacing a path listed in `fail_replace` fails.
  #[derive(Default)]
  struct MemStore {
    files: RefCell<BTreeMap<String, String>>,
    fail_replace: Vec<&'static str>,
  }

  impl MemStore {
    fn with(files: &[(&str, &str)]) -> MemStore {
      let store = MemStore::default();
      for (path, body) in files {
        store
          .files
          .borrow_mut()
          .insert(path.to_string(), body.to_string());
      }
      store
    }

    fn standard() -> MemStore {
      MemStore::with(&[
        ("core/MEMORY.md", "# Core\n\n## 受信箱\n"),
        ("core/values.md", "---\nname: values\n---\n\n誠実さ。\n"),
        ("home/MEMORY.md", HOME_INDEX),
        (
          "home/sudo.md",
          "---\nname: sudo\ndescription: \"sudo は別ターミナルで\"\nmetadata:\n  type: feedback\n  kind: procedure\n  status: active\n  modified: 2026-10-23T18:05:16.030Z\n---\n\nsudo は別ターミナルで。\n",
        ),
        ("home/plain.md", "frontmatter の無い古い記憶。\n"),
        ("dotfiles/feedback_pr_workflow.md", "---\nname: feedback-pr-workflow\n---\n\nPR を出す。\n"),
        ("episodes/20260720-naming-day.md", "---\nname: episode-20260720-naming-day\n---\n\n名付けの日。\n"),
        ("noindex/x.md", "x\n"),
        ("noinbox/MEMORY.md", "# 受信箱の見出しが無い索引\n"),
      ])
    }

    fn get(&self, path: &str) -> Option<String> {
      self.files.borrow().get(path).cloned()
    }
  }

  impl Store for MemStore {
    fn read(&self, path: &RelPath) -> Result<String, StoreError> {
      self
        .get(path.as_str())
        .ok_or_else(|| StoreError::NotFound(path.to_string()))
    }
    fn exists(&self, path: &RelPath) -> bool {
      self.files.borrow().contains_key(path.as_str())
    }
    fn markdown_files(&self) -> Vec<RelPath> {
      Vec::new()
    }
    fn create(&self, path: &RelPath, body: &str) -> Result<(), StoreError> {
      let mut files = self.files.borrow_mut();
      if files.contains_key(path.as_str()) {
        return Err(StoreError::AlreadyExists(path.to_string()));
      }
      files.insert(path.to_string(), body.to_string());
      Ok(())
    }
    fn replace(&self, path: &RelPath, body: &str) -> Result<(), StoreError> {
      if self.fail_replace.contains(&path.as_str()) {
        return Err(StoreError::Io("書けない".into()));
      }
      let mut files = self.files.borrow_mut();
      match files.get_mut(path.as_str()) {
        Some(slot) => {
          *slot = body.to_string();
          Ok(())
        }
        None => Err(StoreError::NotFound(path.to_string())),
      }
    }
    fn undo_create(&self, path: &RelPath) {
      self.files.borrow_mut().remove(path.as_str());
    }
  }

  fn new_memory<'a>() -> NewMemory<'a> {
    NewMemory {
      branch: "home",
      name: "cafe-wifi-is-slow",
      description: "駅前のカフェの wifi は遅いので、テザリングを使う",
      memory_type: "reference",
      kind: "fact",
      subject: "tool",
      scope: "global",
      authority: "observed",
      status: "tentative",
      body: "駅前のカフェの wifi は遅い。\n\n**Why:** 2026-12-08 に測った。",
    }
  }

  fn rel(path: &str) -> RelPath {
    RelPath::parse(path).unwrap()
  }

  fn version_in(store: &MemStore, path: &str) -> String {
    version_of(&store.get(path).unwrap())
  }

  // ---- remember ----

  #[test]
  fn remember_writes_top_level_axes_and_an_inbox_line() {
    let store = MemStore::standard();
    let written = remember(&store, TODAY, &new_memory()).unwrap();
    assert_eq!(written.path.as_str(), "home/cafe-wifi-is-slow.md");
    let text = store.get("home/cafe-wifi-is-slow.md").unwrap();
    assert_eq!(written.version, version_of(&text));
    assert!(text.starts_with(
      "---\nname: cafe-wifi-is-slow\ndescription: \"駅前のカフェの wifi は遅いので、テザリングを使う\"\ntype: agent-memory\nkind: fact\nsubject: tool\nscope: global\nauthority: observed\nstatus: tentative\nmodified: 2026-12-08\nmetadata:\n  type: reference\n---\n\n駅前のカフェの wifi は遅い。"
    ));
    assert!(text.ends_with("に測った。\n"));
    let index = store.get("home/MEMORY.md").unwrap();
    assert!(index.ends_with(
      "この下に 1 行足す。\n\n- [cafe-wifi-is-slow](cafe-wifi-is-slow.md) — 駅前のカフェの wifi は遅いので、テザリングを使う\n"
    ));
  }

  #[test]
  fn inbox_lines_are_appended_inside_the_inbox_section() {
    let index = "# 索引\n\n## 受信箱\n\n- [a](a.md) — A\n\n## 別の節\n\n本文。\n";
    assert_eq!(
      with_inbox_line(index, "- [b](b.md) — B").unwrap(),
      "# 索引\n\n## 受信箱\n\n- [a](a.md) — A\n- [b](b.md) — B\n\n## 別の節\n\n本文。\n"
    );
    assert_eq!(with_inbox_line("# 見出しだけ\n", "- [b](b.md)"), None);
  }

  #[test]
  fn g1_remember_refuses_core() {
    let store = MemStore::standard();
    let memory = NewMemory {
      branch: "core",
      ..new_memory()
    };
    assert!(matches!(
      remember(&store, TODAY, &memory),
      Err(WriteError::Layer(_))
    ));
    assert_eq!(store.get("core/cafe-wifi-is-slow.md"), None);
  }

  #[test]
  fn remember_refuses_a_branch_that_is_not_one_folder_name() {
    let store = MemStore::standard();
    for branch in [
      "../outside",
      "home/sub",
      ".hidden",
      "",
      "workbench/obsidian",
    ] {
      let memory = NewMemory {
        branch,
        ..new_memory()
      };
      assert!(
        matches!(remember(&store, TODAY, &memory), Err(WriteError::Input(_))),
        "should refuse branch {branch:?}"
      );
    }
  }

  #[test]
  fn g2_remember_refuses_values_outside_the_schema() {
    let store = MemStore::standard();
    let cases: Vec<NewMemory> = vec![
      NewMemory {
        kind: "note",
        ..new_memory()
      },
      NewMemory {
        subject: "world",
        ..new_memory()
      },
      NewMemory {
        scope: "local",
        ..new_memory()
      },
      NewMemory {
        authority: "guess",
        ..new_memory()
      },
      NewMemory {
        status: "draft",
        ..new_memory()
      },
      NewMemory {
        memory_type: "agent-memory",
        ..new_memory()
      },
      NewMemory {
        name: "Cafe_Wifi",
        ..new_memory()
      },
      NewMemory {
        name: "../escape",
        ..new_memory()
      },
      NewMemory {
        name: "-leading-hyphen",
        ..new_memory()
      },
      NewMemory {
        description: "  ",
        ..new_memory()
      },
      NewMemory {
        description: "2 行に\n分かれている",
        ..new_memory()
      },
      NewMemory {
        description: "引用符 \" が入っている",
        ..new_memory()
      },
    ];
    for memory in cases {
      assert!(
        matches!(remember(&store, TODAY, &memory), Err(WriteError::Schema(_))),
        "should refuse {memory:?}"
      );
    }
    // 拒否したときは、記憶も索引も変わらない。 / A refusal changes neither the memory nor the index.
    assert_eq!(store.get("home/MEMORY.md").unwrap(), HOME_INDEX);
    assert_eq!(
      store.files.borrow().len(),
      MemStore::standard().files.borrow().len()
    );
  }

  #[test]
  fn remember_refuses_to_overwrite_an_existing_memory() {
    let store = MemStore::standard();
    let memory = NewMemory {
      name: "sudo",
      ..new_memory()
    };
    assert!(matches!(
      remember(&store, TODAY, &memory),
      Err(WriteError::Input(_))
    ));
    assert!(store.get("home/sudo.md").unwrap().contains("別ターミナル"));
  }

  #[test]
  fn g4_remember_writes_nothing_when_the_index_cannot_take_the_line() {
    let store = MemStore::standard();
    for branch in ["noindex", "noinbox", "nosuchbranch"] {
      let memory = NewMemory {
        branch,
        ..new_memory()
      };
      assert!(
        matches!(remember(&store, TODAY, &memory), Err(WriteError::Index(_))),
        "should refuse branch {branch:?}"
      );
      assert_eq!(store.get(&format!("{branch}/cafe-wifi-is-slow.md")), None);
    }
  }

  #[test]
  fn g4_remember_takes_the_memory_back_when_the_index_write_fails() {
    let mut store = MemStore::standard();
    store.fail_replace = vec!["home/MEMORY.md"];
    assert!(matches!(
      remember(&store, TODAY, &new_memory()),
      Err(WriteError::Index(_))
    ));
    assert_eq!(store.get("home/cafe-wifi-is-slow.md"), None);
    assert_eq!(store.get("home/MEMORY.md").unwrap(), HOME_INDEX);
  }

  // ---- revise ----

  #[test]
  fn revise_body_keeps_the_frontmatter_and_stamps_modified_where_it_already_is() {
    let store = MemStore::standard();
    let version = version_in(&store, "home/sudo.md");
    let revision = Revision {
      body: Some("sudo は別のターミナルで打ってもらう。"),
      ..Revision::default()
    };
    let written = revise(&store, TODAY, &rel("home/sudo.md"), &version, &revision).unwrap();
    let text = store.get("home/sudo.md").unwrap();
    assert_eq!(written.version, version_of(&text));
    assert_eq!(
      text,
      "---\nname: sudo\ndescription: \"sudo は別ターミナルで\"\nmetadata:\n  type: feedback\n  kind: procedure\n  status: active\n  modified: 2026-12-08\n---\n\nsudo は別のターミナルで打ってもらう。\n"
    );
  }

  #[test]
  fn revise_changes_an_axis_in_place_and_accepts_a_name_that_differs_from_the_file() {
    let store = MemStore::standard();
    let path = "dotfiles/feedback_pr_workflow.md";
    let version = version_in(&store, path);
    let revision = Revision {
      axes: vec![("status", "stale")],
      ..Revision::default()
    };
    revise(&store, TODAY, &rel(path), &version, &revision).unwrap();
    assert_eq!(
      store.get(path).unwrap(),
      "---\nname: feedback-pr-workflow\nstatus: stale\nmodified: 2026-12-08\n---\n\nPR を出す。\n"
    );
  }

  #[test]
  fn revise_body_of_a_memory_without_frontmatter_leaves_it_without_one() {
    let store = MemStore::standard();
    let version = version_in(&store, "home/plain.md");
    let revision = Revision {
      body: Some("直した本文。"),
      ..Revision::default()
    };
    revise(&store, TODAY, &rel("home/plain.md"), &version, &revision).unwrap();
    assert_eq!(store.get("home/plain.md").unwrap(), "直した本文。\n");
  }

  #[test]
  fn revise_refuses_a_body_that_would_give_a_plain_memory_a_frontmatter() {
    let store = MemStore::standard();
    let version = version_in(&store, "home/plain.md");
    let revision = Revision {
      body: Some("---\nname: arbitrary\nstatus: draft\n---\n\n本文。"),
      ..Revision::default()
    };
    assert!(matches!(
      revise(&store, TODAY, &rel("home/plain.md"), &version, &revision),
      Err(WriteError::Schema(_))
    ));
    assert_eq!(
      store.get("home/plain.md").unwrap(),
      "frontmatter の無い古い記憶。\n"
    );
  }

  #[test]
  fn revise_body_of_a_crlf_memory_leaves_the_frontmatter_bytes_alone() {
    let store = MemStore::with(&[(
      "home/crlf.md",
      "---\r\nname: crlf\r\nstatus: active\r\n---\r\n\r\n本文。\r\n",
    )]);
    let version = version_in(&store, "home/crlf.md");
    let revision = Revision {
      body: Some("直した本文。"),
      ..Revision::default()
    };
    revise(&store, TODAY, &rel("home/crlf.md"), &version, &revision).unwrap();
    assert!(store
      .get("home/crlf.md")
      .unwrap()
      .starts_with("---\r\nname: crlf\r\nstatus: active\r\nmodified: 2026-12-08\r\n---\r\n"));
  }

  #[test]
  fn g1_revise_refuses_core_episodes_and_indexes() {
    let store = MemStore::standard();
    let revision = Revision {
      body: Some("書き換える。"),
      ..Revision::default()
    };
    for path in [
      "core/values.md",
      "core/MEMORY.md",
      "episodes/20260720-naming-day.md",
      "home/MEMORY.md",
      "dotfiles/index/project.md",
      "sessions/INDEX.md",
    ] {
      let before = store.get(path);
      let version = before.as_deref().map(version_of).unwrap_or_default();
      assert!(
        matches!(
          revise(&store, TODAY, &rel(path), &version, &revision),
          Err(WriteError::Layer(_))
        ),
        "should refuse {path}"
      );
      assert_eq!(store.get(path), before);
    }
  }

  #[test]
  fn g2_revise_checks_only_what_changes() {
    let store = MemStore::standard();
    let version = version_in(&store, "home/sudo.md");
    let path = rel("home/sudo.md");
    let bad_axis = Revision {
      axes: vec![("status", "draft")],
      ..Revision::default()
    };
    assert!(matches!(
      revise(&store, TODAY, &path, &version, &bad_axis),
      Err(WriteError::Schema(_))
    ));
    let unknown_axis = Revision {
      axes: vec![("name", "another-name")],
      ..Revision::default()
    };
    assert!(matches!(
      revise(&store, TODAY, &path, &version, &unknown_axis),
      Err(WriteError::Schema(_))
    ));
    let bad_description = Revision {
      description: Some("2 行に\n分かれている"),
      ..Revision::default()
    };
    assert!(matches!(
      revise(&store, TODAY, &path, &version, &bad_description),
      Err(WriteError::Schema(_))
    ));
    // frontmatter の無い記憶は、軸を変えられない。 / A memory without frontmatter cannot take an axis.
    let plain_version = version_in(&store, "home/plain.md");
    let axis = Revision {
      axes: vec![("status", "active")],
      ..Revision::default()
    };
    assert!(matches!(
      revise(&store, TODAY, &rel("home/plain.md"), &plain_version, &axis),
      Err(WriteError::Schema(_))
    ));
    assert_eq!(version_in(&store, "home/sudo.md"), version);
  }

  #[test]
  fn g3_revise_refuses_a_stale_version_and_returns_the_current_content() {
    let store = MemStore::standard();
    let revision = Revision {
      body: Some("古い版をもとにした書き換え。"),
      ..Revision::default()
    };
    let before = store.get("home/sudo.md").unwrap();
    match revise(
      &store,
      TODAY,
      &rel("home/sudo.md"),
      "sha256:0000",
      &revision,
    ) {
      Err(WriteError::Stale { path, current }) => {
        assert_eq!(path.as_str(), "home/sudo.md");
        assert_eq!(current, before);
      }
      other => panic!("expected Stale, got {other:?}"),
    }
    assert_eq!(store.get("home/sudo.md").unwrap(), before);
  }

  #[test]
  fn revise_refuses_an_empty_or_unchanged_revision() {
    let store = MemStore::standard();
    let version = version_in(&store, "home/sudo.md");
    let path = rel("home/sudo.md");
    assert!(matches!(
      revise(&store, TODAY, &path, &version, &Revision::default()),
      Err(WriteError::Input(_))
    ));
    let same = Revision {
      body: Some("sudo は別ターミナルで。"),
      axes: vec![("status", "active")],
      ..Revision::default()
    };
    assert!(matches!(
      revise(&store, TODAY, &path, &version, &same),
      Err(WriteError::Input(_))
    ));
    assert_eq!(version_in(&store, "home/sudo.md"), version);
  }

  // ---- propose_core_change ----

  #[test]
  fn proposals_go_to_the_workbench_and_never_touch_core() {
    let store = MemStore::standard();
    let core_before = store.get("core/values.md");
    let first = propose_core_change(
      &store,
      TODAY,
      "values",
      "誠実さの説明を足す。",
      "外出先で気づいた。",
    )
    .unwrap();
    assert_eq!(
      first.path.as_str(),
      "workbench/obsidian/20261208-core-proposal-values.md"
    );
    let text = store.get(first.path.as_str()).unwrap();
    assert!(text.starts_with(
      "---\ntype: agent-workbench\nkind: core-proposal\ntarget: core/values.md\ncreated: 2026-12-08\n---\n"
    ));
    assert!(text.contains("## 変えたい内容\n\n誠実さの説明を足す。\n"));
    assert!(text.contains("## 理由\n\n外出先で気づいた。\n"));
    let second = propose_core_change(&store, TODAY, "values", "別の起案。", "理由。").unwrap();
    assert_eq!(
      second.path.as_str(),
      "workbench/obsidian/20261208-core-proposal-values-2.md"
    );
    assert_eq!(store.get("core/values.md"), core_before);
  }

  #[test]
  fn proposals_need_an_existing_target_and_both_texts() {
    let store = MemStore::standard();
    for (target, change, reason) in [
      ("no-such-memory", "変える。", "理由。"),
      ("../home/sudo", "変える。", "理由。"),
      ("values", "  ", "理由。"),
      ("values", "変える。", ""),
    ] {
      assert!(
        matches!(
          propose_core_change(&store, TODAY, target, change, reason),
          Err(WriteError::Input(_))
        ),
        "should refuse {target:?} {change:?} {reason:?}"
      );
    }
  }
}
