//! 読み出し。記憶のファイルを、版の印と、そこから辿れる記憶の一覧を付けて返す。
//! ノートの置き場を渡したときは、AgentMemory の外の、読ませてよいノート (notes) も `[[名前]]` で読ませる。
//! Recall. Returns a memory file with its version stamp and the memories reachable from it. When a place of notes
//! was given, notes outside AgentMemory that may be served (see notes) are readable as `[[name]]` too.

use std::collections::HashMap;

use sha2::{Digest, Sha256};

use crate::notes::{wikilink, Found, Listing, Note, NoteId, Shelf};
use crate::store::{RelPath, Store, StoreError};

/// 会話の最初に読む 2 つの索引。人格の索引と、配線していない場所の「家」の索引。
/// The two indexes read at the start of a conversation: the persona index and the "home" index.
pub const CORE_INDEX: &str = "core/MEMORY.md";
pub const HOME_INDEX: &str = "home/MEMORY.md";

/// 1 つの記憶を読んだ結果。 / One recalled memory.
#[derive(Debug)]
pub struct Recalled {
  pub path: RelPath,
  pub body: String,
  /// 中身のハッシュ。あとで記憶を直すときに、読んだ版と同じかを確かめるのに使う。
  /// Content hash, used later to check that an edit is based on the version that was read.
  pub version: String,
  /// このファイルから辿れる記憶 (AgentMemory のルートからの相対パス)。
  /// Memories reachable from this file, as paths relative to the AgentMemory root.
  pub links: Vec<RelPath>,
  /// このファイルから辿れる、AgentMemory の外のノート (`[[名前]]` の形で、path にそのまま渡せる)。
  /// Notes outside AgentMemory reachable from this file, as `[[name]]`, ready to pass as path.
  pub note_links: Vec<String>,
  /// 辿れなかったリンク (AgentMemory の外にあるか、見つからない)。
  /// Links that could not be followed (outside AgentMemory, or not found).
  pub unresolved: Vec<String>,
}

pub fn version_of(body: &str) -> String {
  let digest = Sha256::digest(body.as_bytes());
  let mut out = String::from("sha256:");
  for byte in digest {
    out.push_str(&format!("{byte:02x}"));
  }
  out
}

/// ファイル名から記憶を引く索引。保存先を歩くのは、最初に引いたときの 1 回だけにする。
/// wikilink が 1 つも無い読み出しでは、1 回も歩かない。ノートの棚も、同じく最初に引いたときだけ列挙する。
/// An index from file name to memories. The storage is walked once, on the first lookup,
/// and not at all when a recall meets no wikilink. The shelf of notes, likewise, is listed on first use only.
struct NameIndex<'a> {
  store: &'a dyn Store,
  by_name: Option<HashMap<String, Vec<RelPath>>>,
  /// 読ませるノートの棚。ノートの置き場を渡していない保存先では None。
  /// The shelf of notes that may be served; None when no place of notes was given.
  shelf: Option<Shelf<'a>>,
}

impl<'a> NameIndex<'a> {
  fn new(store: &'a dyn Store) -> NameIndex<'a> {
    NameIndex {
      store,
      by_name: None,
      shelf: store.notes().map(Shelf::new),
    }
  }

  fn lookup(&mut self, file_name: &str) -> &[RelPath] {
    let store = self.store;
    let by_name = self.by_name.get_or_insert_with(|| {
      let mut map: HashMap<String, Vec<RelPath>> = HashMap::new();
      for path in store.markdown_files() {
        let name = path.as_str().rsplit('/').next().unwrap_or("").to_string();
        map.entry(name).or_default().push(path);
      }
      map
    });
    by_name.get(file_name).map(Vec::as_slice).unwrap_or(&[])
  }
}

/// 1 つの記憶を読む。 / Reads one memory.
pub fn recall(store: &dyn Store, path: &RelPath) -> Result<Recalled, StoreError> {
  recall_with(store, &mut NameIndex::new(store), path)
}

fn recall_with(
  store: &dyn Store,
  index: &mut NameIndex,
  path: &RelPath,
) -> Result<Recalled, StoreError> {
  let body = store.read(path)?;
  let links = resolve_links(store, index, Origin::Memory(path), &body);
  Ok(Recalled {
    path: path.clone(),
    version: version_of(&body),
    body,
    links: links.memories,
    note_links: links.notes,
    unresolved: links.unresolved,
  })
}

/// 引数なしの読み出し。人格の索引と「家」の索引を返す。「家」が無い保存先では、人格の索引だけを返す。
/// The no-argument recall: the persona index and the home index (only the former when there is no home).
pub fn recall_start(store: &dyn Store) -> Result<Vec<Recalled>, StoreError> {
  let mut index = NameIndex::new(store);
  let mut out = vec![recall_with(
    store,
    &mut index,
    &RelPath::parse(CORE_INDEX)?,
  )?];
  let home = RelPath::parse(HOME_INDEX)?;
  if store.exists(&home) {
    out.push(recall_with(store, &mut index, &home)?);
  }
  Ok(out)
}

/// `path` の引数の読み方。 / How the `path` argument reads.
#[derive(Debug, PartialEq, Eq)]
pub enum Asked {
  /// AgentMemory のルートからの相対パス (今までの読み方)。 / A path relative to the AgentMemory root, as before.
  Path(RelPath),
  /// `[[名前]]` か `[[フォルダ/名前]]` の、中の名前。 / The target inside `[[name]]` or `[[folder/name]]`.
  Link(String),
  /// `[[...]]` の形だが、名前として読めない (空になる、制御文字を含む、など)。そういう名前のノートは無い。
  /// Shaped `[[...]]` but not readable as a name (empty, or holding control characters); no note has such a name.
  Unreadable,
  /// 許可したフォルダの名前。そのフォルダのノートの一覧を返す。 / A configured folder's name: list its notes.
  Folder(usize),
}

/// `path` を読む。`[[...]]` とフォルダの名前は、ノートの置き場を渡したときだけ、そう読む。渡していなければ、
/// 今までと同じく、AgentMemory のルートからの相対パスとして読む。
/// Reads the `path` argument. `[[...]]` and folder names are read as such only when a place of notes was given;
/// otherwise the argument is a path relative to the AgentMemory root, as before.
pub fn parse_asked(store: &dyn Store, raw: &str) -> Result<Asked, StoreError> {
  if let Some(notes) = store.notes() {
    if let Some(folder) = notes.folder(raw) {
      return Ok(Asked::Folder(folder));
    }
    let trimmed = raw.trim();
    if let Some(inner) = trimmed
      .strip_prefix("[[")
      .and_then(|rest| rest.strip_suffix("]]"))
    {
      let readable =
        !inner.chars().any(char::is_control) && !inner.contains("[[") && !inner.contains("]]");
      let target = wikilink_target(inner);
      return Ok(match readable && !target.is_empty() {
        true => Asked::Link(target.to_string()),
        false => Asked::Unreadable,
      });
    }
  }
  RelPath::parse(raw).map(Asked::Path)
}

/// `[[...]]` で読めなかった理由。 / Why a `[[...]]` read failed.
#[derive(Debug)]
pub enum LinkError {
  /// 記憶もノートも見つからない。読ませないノートも、これになる。
  /// Neither a memory nor a note was found; a withheld note ends up here too.
  NotFound,
  /// 同じ名前のノートが、2 つ以上の許可したフォルダに在る。読まずに、`[[フォルダ/名前]]` の候補を返す。
  /// Notes of that name exist in two or more configured folders; nothing is read, and the candidates come back.
  Ambiguous(Vec<String>),
  /// AgentMemory の中で見つかったが、読めなかった。 / Found inside AgentMemory, but could not be read.
  Store(StoreError),
}

/// `[[...]]` で読んだもの。 / What a `[[...]]` read returned.
#[derive(Debug)]
pub struct LinkRead {
  /// モデルに渡すテキスト。 / The text handed to the model.
  pub text: String,
  /// 読んだもの (記憶のパスか、ノートのフォルダ付きの wikilink)。呼び出しの記録に出す。
  /// What was read (a memory path, or a note's qualified wikilink), for the call log.
  pub read: String,
}

/// `[[名前]]` か `[[フォルダ/名前]]` を読む。まず今までどおり AgentMemory の中を探し、無ければ許可したフォルダを、
/// 起動の引数で渡した順に探す。
/// Reads `[[name]]` or `[[folder/name]]`: AgentMemory first, as before, then the configured folders in the order
/// given at startup.
pub fn recall_link(store: &dyn Store, target: &str) -> Result<LinkRead, LinkError> {
  let mut index = NameIndex::new(store);
  if let Some(path) = resolve_wikilink(store, &mut index, "", target) {
    let item = recall_with(store, &mut index, &path).map_err(LinkError::Store)?;
    return Ok(LinkRead {
      text: render(&[item]),
      read: path.to_string(),
    });
  }
  let Some(shelf) = index.shelf.as_mut() else {
    return Err(LinkError::NotFound);
  };
  let id = match shelf.find(target) {
    Found::Nothing => return Err(LinkError::NotFound),
    Found::Many(ids) => {
      return Err(LinkError::Ambiguous(
        ids.into_iter().map(|id| shelf.link(id)).collect(),
      ))
    }
    Found::One(id) => id,
  };
  let note = shelf.read(id).ok_or(LinkError::NotFound)?;
  let links = resolve_links(store, &mut index, Origin::Note(note.id), &note.body);
  Ok(LinkRead {
    text: render_note(&note, &links),
    read: note.link(),
  })
}

/// 許可したフォルダの、ノートの一覧を返す。 / Lists the notes of a configured folder.
pub fn list_folder(store: &dyn Store, folder: usize) -> Option<String> {
  let mut shelf = Shelf::new(store.notes()?);
  Some(render_listing(&shelf.list(folder)))
}

/// リンクを拾った元。 / Where the links were found.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Origin<'r> {
  Memory(&'r RelPath),
  Note(NoteId),
}

/// 本文から辿れるもの。 / What a body leads to.
#[derive(Debug, Default)]
struct Links {
  memories: Vec<RelPath>,
  notes: Vec<String>,
  unresolved: Vec<String>,
}

fn push_new(list: &mut Vec<String>, item: String) {
  if !list.contains(&item) {
    list.push(item);
  }
}

/// 本文の Markdown リンクと wikilink を拾い、AgentMemory の中のファイルと、読ませてよいノートに解決する。
/// ノートの中の Markdown リンクは辿らない (辿れないリンクに出す)。wikilink は、AgentMemory の中を先に探し、
/// 無ければノートの棚を探す。読ませないノートへのリンクは、辿れないリンクに出す。
/// Collects Markdown links and wikilinks from the body and resolves them to files inside AgentMemory and to notes
/// that may be served. Markdown links inside a note are not followed (they are listed as unresolved). A wikilink is
/// looked up in AgentMemory first, then on the shelf of notes; a link to a withheld note is listed as unresolved.
fn resolve_links(store: &dyn Store, index: &mut NameIndex, origin: Origin, body: &str) -> Links {
  let mut links = Links::default();
  let from = match origin {
    Origin::Memory(from) => Some(from),
    Origin::Note(_) => None,
  };

  for target in markdown_link_targets(body) {
    let resolved = from.and_then(|from| RelPath::resolve(from.dir(), &target).ok());
    match resolved {
      Some(p) if store.exists(&p) => push_unique(&mut links.memories, from, p),
      _ => push_new(&mut links.unresolved, target),
    }
  }
  let from_dir = from.map(RelPath::dir).unwrap_or("");
  for target in wikilink_targets(body) {
    if let Some(p) = resolve_wikilink(store, index, from_dir, &target) {
      push_unique(&mut links.memories, from, p);
      continue;
    }
    let Some(shelf) = index.shelf.as_mut() else {
      push_new(&mut links.unresolved, format!("[[{target}]]"));
      continue;
    };
    match shelf.find(&target) {
      Found::Nothing => push_new(&mut links.unresolved, format!("[[{target}]]")),
      Found::One(id) => {
        if origin != Origin::Note(id) {
          push_new(&mut links.notes, wikilink(&target));
        }
      }
      Found::Many(ids) => {
        for id in ids {
          if origin != Origin::Note(id) {
            let link = shelf.link(id);
            push_new(&mut links.notes, link);
          }
        }
      }
    }
  }
  links
}

fn push_unique(links: &mut Vec<RelPath>, from: Option<&RelPath>, path: RelPath) {
  if Some(&path) != from && !links.contains(&path) {
    links.push(path);
  }
}

/// vault のルートから書いた wikilink の先頭に付く、AgentMemory のフォルダ名。
/// The AgentMemory folder name that leads a wikilink written from the vault root.
const VAULT_PREFIX: &str = "AgentMemory/";

/// wikilink 1 つを、AgentMemory の中で解決する。`from_dir` は、リンクを書いたファイルのフォルダ
/// (ノートや `path` の引数から引くときは空文字)。
/// フォルダ付きの wikilink (`[[core/values]]`、`[[AgentMemory/home/MEMORY]]`) は、パスとして解決し、
/// 見つからなければ辿れないリンクにする。名前だけの検索には落とさない。落とすと、AgentMemory の外の
/// ノートを指す wikilink が、同じ名前の中のファイルに化けるためである。
/// 名前だけの wikilink (`[[values]]`) は、ファイル名で探す。同じ名前が複数あるときは、
/// 同じフォルダのファイル、core/ のファイル、パスの順で先のもの、の順に選ぶ。
/// Resolves one wikilink inside AgentMemory; `from_dir` is the folder of the file holding the link (empty for a
/// note, or for the `path` argument).
/// A qualified wikilink is resolved as a path and left unresolved when missing; it never falls back
/// to a basename lookup, which would turn a link to a note outside AgentMemory into an in-root namesake.
/// An unqualified wikilink is looked up by file name, preferring the same folder, then core/, then path order.
fn resolve_wikilink(
  store: &dyn Store,
  index: &mut NameIndex,
  from_dir: &str,
  target: &str,
) -> Option<RelPath> {
  if target.contains('/') {
    let inside = target.strip_prefix(VAULT_PREFIX).unwrap_or(target);
    let path = RelPath::parse(&format!("{inside}.md")).ok()?;
    return store.exists(&path).then_some(path);
  }
  let matches = index.lookup(&format!("{target}.md"));
  matches
    .iter()
    .find(|p| p.dir() == from_dir)
    .or_else(|| matches.first())
    .cloned()
}

/// 本文から、コードブロックとインラインのコードを除いたもの。索引の説明文にあるリンクの見本
/// (`` `- [名前](file.md)` ``) を、本物のリンクとして拾わないためである。インラインのコードは空白 1 つに替える
/// (前後の文字がつながって、別のリンクに化けないように)。コードブロックの行は、空の行に替える。
/// フェンス (``` か ~~~) は、行の頭の空白と引用の `>` の後ろに在っても見る (リストの中のコードブロックのため)。
/// The body without code blocks and inline code, so that link examples in an index's prose
/// (`` `- [name](file.md)` ``) are not picked up as real links. Inline code becomes one space (so the text around
/// it cannot join into another link); code block lines become empty lines. A fence (``` or ~~~) counts after
/// leading spaces and quote markers `>` too, for code blocks inside lists.
fn prose(body: &str) -> String {
  let mut out = String::with_capacity(body.len());
  let mut fence: Option<(u8, usize)> = None;
  for line in body.split_inclusive('\n') {
    let head = line_head(line);
    let run_of = |c: u8| head.bytes().take_while(|&b| b == c).count();
    if let Some((c, len)) = fence {
      let run = run_of(c);
      if run >= len && head[run..].trim().is_empty() {
        fence = None;
      }
      out.push('\n');
      continue;
    }
    let opening = [b'`', b'~'].into_iter().find_map(|c| {
      let run = run_of(c);
      // ``` の後ろの情報文字列には ` を書けない (CommonMark)。書いてあれば、フェンスでなくインラインのコード。
      // A backtick fence's info string may not contain a backtick (CommonMark); if it does, it is inline code.
      (run >= 3 && !(c == b'`' && head[run..].contains('`'))).then_some((c, run))
    });
    if opening.is_some() {
      fence = opening;
      out.push('\n');
      continue;
    }
    strip_code_spans(line, &mut out);
  }
  out
}

/// 行の頭の空白・引用の `>`・リストの印 (`-`・`*`・`+`・`1.`・`1)` の後ろに空白が続くもの) を外す。
/// リストの印の後ろで開いたフェンス (`- ~~~`) を見分けるためである。見分けないと、閉じの行を新しい開きと読み、
/// 後ろの本物のリンクを隠す。
/// Strips leading spaces, quote markers `>` and list markers (`-`, `*`, `+`, `1.`, `1)` followed by a space), so a
/// fence opened after a list marker (`- ~~~`) is recognized; otherwise its closing line would read as a new
/// opening and hide the real links after it.
fn line_head(line: &str) -> &str {
  let mut head = line.trim_start_matches([' ', '\t', '>']);
  while let Some(rest) = after_list_marker(head) {
    head = rest.trim_start_matches([' ', '\t', '>']);
  }
  head
}

/// リストの印の後ろ。印でなければ None。 / What follows a list marker; None when there is no marker.
fn after_list_marker(text: &str) -> Option<&str> {
  let rest = match text.strip_prefix(['-', '*', '+']) {
    Some(rest) => rest,
    None => {
      let digits = text.bytes().take_while(u8::is_ascii_digit).count();
      if digits == 0 || digits > 9 {
        return None;
      }
      text[digits..].strip_prefix(['.', ')'])?
    }
  };
  rest.starts_with([' ', '\t']).then_some(rest)
}

/// 1 行から、インラインのコード (同じ数の ` で囲んだ所) を除いて、`out` に足す。閉じの無い ` は、そのまま残す。
/// Appends one line to `out` without its inline code (text between equal runs of backticks). An unmatched run of
/// backticks is kept as is.
fn strip_code_spans(line: &str, out: &mut String) {
  let bytes = line.as_bytes();
  let mut i = 0;
  let mut kept = 0;
  while i < bytes.len() {
    if bytes[i] != b'`' {
      i += 1;
      continue;
    }
    let run = bytes[i..].iter().take_while(|&&b| b == b'`').count();
    match closing_run(&line[i + run..], run) {
      Some(end) => {
        out.push_str(&line[kept..i]);
        out.push(' ');
        i += run + end + run;
        kept = i;
      }
      None => i += run,
    }
  }
  out.push_str(&line[kept..]);
}

/// `text` の中で、ちょうど `run` 個の ` が続く所の始まり。 / Where a run of exactly `run` backticks starts in `text`.
fn closing_run(text: &str, run: usize) -> Option<usize> {
  let bytes = text.as_bytes();
  let mut i = 0;
  while i < bytes.len() {
    if bytes[i] != b'`' {
      i += 1;
      continue;
    }
    let n = bytes[i..].iter().take_while(|&&b| b == b'`').count();
    if n == run {
      return Some(i);
    }
    i += n;
  }
  None
}

/// `[題](target.md)` の target を拾う。URL と、.md で終わらないものは対象にしない。コードの中は見ない。
/// Picks `target` out of `[title](target.md)`; URLs and non-.md targets are ignored, and so is code.
fn markdown_link_targets(body: &str) -> Vec<String> {
  let body = prose(body);
  let mut out = Vec::new();
  let mut rest = body.as_str();
  while let Some(start) = rest.find("](") {
    let after = &rest[start + 2..];
    let Some(end) = after.find(')') else { break };
    let raw = after[..end].trim();
    rest = &after[end + 1..];
    let target = raw.split('#').next().unwrap_or("").trim();
    if target.is_empty()
      || target.contains("://")
      || target.starts_with("mailto:")
      || !target.ends_with(".md")
    {
      continue;
    }
    out.push(target.to_string());
  }
  out
}

/// wikilink の中身 (`[[` と `]]` の間) から、先を取り出す。別名 (`|`) と見出し (`#`) は外し、末尾の `.md` と
/// 前後の `/` も外す。フォルダが付いていれば、付けたまま返す。
/// The target out of a wikilink's inside (between `[[` and `]]`): alias (`|`) and heading (`#`) dropped, a
/// trailing `.md` and surrounding `/` stripped, any folder part kept.
fn wikilink_target(inner: &str) -> &str {
  let target = inner.split(['|', '#']).next().unwrap_or("").trim();
  target
    .strip_suffix(".md")
    .unwrap_or(target)
    .trim_matches('/')
}

/// `[[先]]`・`[[先|別名]]`・`[[先#見出し]]` の先を拾う。フォルダが付いていれば、付けたまま返す。コードの中は見ない。
/// Picks the target out of `[[target]]`, `[[target|alias]]`, `[[target#heading]]`, keeping any folder part;
/// code is ignored.
fn wikilink_targets(body: &str) -> Vec<String> {
  let body = prose(body);
  let mut out = Vec::new();
  let mut rest = body.as_str();
  while let Some(start) = rest.find("[[") {
    let after = &rest[start + 2..];
    let Some(end) = after.find("]]") else { break };
    let inner = &after[..end];
    rest = &after[end + 2..];
    if inner.contains('\n') {
      continue;
    }
    let target = wikilink_target(inner);
    if !target.is_empty() && !out.iter().any(|t| t == target) {
      out.push(target.to_string());
    }
  }
  out
}

const MEMORY_LINKS_HEADER: &str =
  "--- ここから辿れる記憶 (claudia_memory_recall の path にそのまま渡せる) ---\n";
const NOTE_LINKS_HEADER: &str = "--- ここから辿れるノート (claudia_memory_recall の path にそのまま渡せる。AgentMemory の外のノートで、読み出しだけ) ---\n";
const UNRESOLVED_HEADER: &str = "--- 辿れないリンク (AgentMemory の外にあるか、見つからない) ---\n";
const NOTE_UNRESOLVED_HEADER: &str =
  "--- 辿れないリンク (読ませない場所にあるか、見つからない) ---\n";

fn push_section<T: std::fmt::Display>(out: &mut String, header: &str, items: &[T]) {
  if !items.is_empty() {
    out.push_str(header);
    for item in items {
      out.push_str(&format!("- {item}\n"));
    }
  }
}

/// 読んだ結果を、モデルに渡す 1 枚のテキストにする。
/// Renders recalled memories into the single text handed to the model.
pub fn render(items: &[Recalled]) -> String {
  let mut out = String::new();
  for item in items {
    out.push_str(&format!("===== {} =====\n", item.path));
    out.push_str(&format!("version: {}\n\n", item.version));
    out.push_str(item.body.trim_end());
    out.push_str("\n\n");
    push_section(&mut out, MEMORY_LINKS_HEADER, &item.links);
    push_section(&mut out, NOTE_LINKS_HEADER, &item.note_links);
    push_section(&mut out, UNRESOLVED_HEADER, &item.unresolved);
    out.push('\n');
  }
  out
}

/// 読んだノートを、モデルに渡すテキストにする。直せないので、version は付けない。
/// Renders a note for the model. It cannot be revised, so no version is attached.
fn render_note(note: &Note, links: &Links) -> String {
  let mut out = format!("===== {} =====\n", note.link());
  out.push_str("(AgentMemory の外のノートである。読み出しだけで、claudia_memory_revise では直せないので、version は付けない)\n\n");
  out.push_str(note.body.trim_end());
  out.push_str("\n\n");
  push_section(&mut out, MEMORY_LINKS_HEADER, &links.memories);
  push_section(&mut out, NOTE_LINKS_HEADER, &links.notes);
  push_section(&mut out, NOTE_UNRESOLVED_HEADER, &links.unresolved);
  out.push('\n');
  out
}

/// 同じ名前のノートが 2 つ以上のフォルダに在ったときの返事。 / The reply when a name is in two or more folders.
pub fn render_candidates(target: &str, candidates: &[String]) -> String {
  let mut out = format!(
    "[[{target}]] という名前のノートが、{} つのフォルダに在るので、読まなかった。読みたいものを、claudia_memory_recall の path にそのまま渡すこと。\n",
    candidates.len()
  );
  for candidate in candidates {
    out.push_str(&format!("- {candidate}\n"));
  }
  out
}

/// フォルダのノートの一覧を、モデルに渡すテキストにする。 / Renders a folder listing for the model.
fn render_listing(listing: &Listing) -> String {
  let folder = &listing.folder;
  let shown = listing.rows.len();
  let mut out = format!("===== {folder} (ノートの一覧) =====\n");
  out.push_str(&format!(
    "読めるノートは {} 件。date の新しい順に並べ、date の無いノートは後ろに置く。",
    listing.total
  ));
  if listing.total > shown {
    out.push_str(&format!("先頭の {shown} 件だけを出す。"));
  }
  out.push_str("行の頭の [[フォルダ/名前]] を、claudia_memory_recall の path にそのまま渡すと読める。distilled_to は、空か、値が在るか (あり) だけを出す。\n\n");
  for row in &listing.rows {
    out.push_str(&format!(
      "- {} date={} triage={} distilled_to={}\n",
      wikilink(&format!("{folder}/{}", row.name)),
      row.date.as_deref().unwrap_or("-"),
      row.triage.as_deref().unwrap_or("-"),
      if row.distilled { "あり" } else { "空" },
    ));
  }
  if listing.total > shown {
    out.push_str(&format!(
      "\n(古い方の {} 件は出していない。名前が分かれば、[[{folder}/名前]] で読める)\n",
      listing.total - shown
    ));
  }
  out
}

#[cfg(test)]
mod tests {
  use super::*;

  #[test]
  fn markdown_targets_skip_urls_and_anchors() {
    let body = "[a](self-model.md) [b](https://example.com/x.md) [c](../core/MEMORY.md#top) [d](image.png) [e](#local)";
    assert_eq!(
      markdown_link_targets(body),
      vec!["self-model.md", "../core/MEMORY.md"]
    );
  }

  #[test]
  fn wikilink_targets_drop_alias_and_heading_but_keep_the_folder() {
    let body = "[[values]] [[decision-principles|原則]] [[self-model#名]] [[Zettelkasten/ResearchNotes/Note-1]] [[values]]";
    assert_eq!(
      wikilink_targets(body),
      vec![
        "values",
        "decision-principles",
        "self-model",
        "Zettelkasten/ResearchNotes/Note-1"
      ]
    );
  }

  /// 保存先を歩いた回数を数える、メモリ上の保存先。
  /// An in-memory store that counts how often the storage is walked.
  struct CountingStore {
    files: Vec<(&'static str, &'static str)>,
    walks: std::cell::Cell<usize>,
  }

  impl Store for CountingStore {
    fn read(&self, path: &RelPath) -> Result<String, StoreError> {
      self
        .files
        .iter()
        .find(|(p, _)| *p == path.as_str())
        .map(|(_, body)| body.to_string())
        .ok_or_else(|| StoreError::NotFound(path.to_string()))
    }
    fn exists(&self, path: &RelPath) -> bool {
      self.files.iter().any(|(p, _)| *p == path.as_str())
    }
    fn markdown_files(&self) -> Vec<RelPath> {
      self.walks.set(self.walks.get() + 1);
      self
        .files
        .iter()
        .map(|(p, _)| RelPath::parse(p).unwrap())
        .collect()
    }
  }

  fn counting_store() -> CountingStore {
    CountingStore {
      files: vec![
        ("core/MEMORY.md", "[[values]] [[self-model]] [[missing-1]] [[missing-2]] [[missing-3]]"),
        ("core/self-model.md", "[plain](values.md)"),
        ("core/values.md", "誠実さ"),
        ("home/MEMORY.md", "[[values]] [[MEMORY]] [[AgentMemory/core/MEMORY]] [[Zettelkasten/ResearchNotes/values]] [[core/self-model]]"),
      ],
      walks: std::cell::Cell::new(0),
    }
  }

  #[test]
  fn the_storage_is_walked_once_per_recall_however_many_wikilinks_there_are() {
    let store = counting_store();
    let items = recall_start(&store).unwrap();
    assert_eq!(items.len(), 2);
    assert_eq!(store.walks.get(), 1);
  }

  #[test]
  fn a_recall_without_wikilinks_never_walks_the_storage() {
    let store = counting_store();
    recall(&store, &RelPath::parse("core/self-model.md").unwrap()).unwrap();
    assert_eq!(store.walks.get(), 0);
  }

  #[test]
  fn qualified_wikilinks_resolve_as_paths_and_never_fall_back_to_a_namesake() {
    let store = counting_store();
    let home = recall(&store, &RelPath::parse("home/MEMORY.md").unwrap()).unwrap();
    let links: Vec<&str> = home.links.iter().map(RelPath::as_str).collect();
    // [[AgentMemory/core/MEMORY]] は core/MEMORY.md に、[[core/self-model]] は core/self-model.md に解決される。
    // [[MEMORY]] は同じフォルダの home/MEMORY.md (自分自身) なので、一覧には出ない。
    assert_eq!(
      links,
      vec!["core/values.md", "core/MEMORY.md", "core/self-model.md"]
    );
    // AgentMemory の外を指す wikilink は、同じ名前の core/values.md に化けない。
    assert_eq!(
      home.unresolved,
      vec!["[[Zettelkasten/ResearchNotes/values]]"]
    );
  }

  #[test]
  fn version_is_a_stable_sha256() {
    assert_eq!(
      version_of(""),
      "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    );
  }

  #[test]
  fn links_written_as_code_are_not_links() {
    let body = concat!(
      "索引の行は `- [名前](file.md)` の形で書く。wikilink は ``[[名前]]`` の形。\n",
      "本物: [values](values.md) と [[self-model]]。\n",
      "```markdown\n",
      "- [見本](example.md)\n",
      "[[見本のノート]]\n",
      "```\n",
      "- リストの中:\n",
      "  ~~~~\n",
      "  [[リストの中の見本]]\n",
      "  ~~~\n",
      "  ~~~~\n",
      "> ```\n",
      "> [引用の中](quoted.md)\n",
      "> ```\n",
      "閉じの無い ` の後ろ [[後ろ]] と [後ろ](after.md)。\n",
      "[`コード`を含む題](titled.md)\n",
    );
    assert_eq!(
      markdown_link_targets(body),
      vec!["values.md", "after.md", "titled.md"]
    );
    assert_eq!(wikilink_targets(body), vec!["self-model", "後ろ"]);
  }

  #[test]
  fn a_fence_opened_after_a_list_marker_closes_where_it_should() {
    // 閉じの行を新しい開きと読むと、後ろの本物のリンクが消える
    // Reading the closing line as a new opening would hide the real links after it
    let body = concat!(
      "- ~~~\n",
      "  [[箇条書きの中の見本]] [見本](example.md)\n",
      "  ~~~\n",
      "[[後ろ1]] [後ろ1](after1.md)\n",
      "1. ```text\n",
      "   [[番号付きの中の見本]]\n",
      "   ```\n",
      "2) * ~~~\n",
      "     [[入れ子の中の見本]]\n",
      "     ~~~\n",
      "[[後ろ2]] [後ろ2](after2.md)\n",
      "- 普通の項目 [[項目の中]]\n",
    );
    assert_eq!(wikilink_targets(body), vec!["後ろ1", "後ろ2", "項目の中"]);
    assert_eq!(markdown_link_targets(body), vec!["after1.md", "after2.md"]);
  }

  #[test]
  fn a_wikilink_argument_is_read_only_when_notes_are_configured() {
    let store = counting_store();
    // ノートの置き場が無ければ、今までどおり AgentMemory のパスとして読む (.md で終わらないので拒否)。
    // Without a place of notes the argument is an AgentMemory path, as before (refused: no .md).
    assert!(parse_asked(&store, "[[values]]").is_err());
    assert_eq!(
      parse_asked(&store, "core/values.md"),
      Ok(Asked::Path(RelPath::parse("core/values.md").unwrap()))
    );
  }
}
