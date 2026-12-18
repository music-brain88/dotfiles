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
/// 開きのフェンス (``` か ~~~) は、行の頭の空白・引用の `>`・リストの印の後ろに在っても見る。閉じは、開きと同じ
/// 引用とリストの項目の中の行だけを見る (`Fence::read`)。
/// The body without code blocks and inline code, so that link examples in an index's prose
/// (`` `- [name](file.md)` ``) are not picked up as real links. Inline code becomes one space (so the text around
/// it cannot join into another link); code block lines become empty lines. An opening fence (``` or ~~~) counts
/// after leading spaces, quote markers `>` and list markers too; a closing one only on a line inside the same
/// quote and list item as the opening (`Fence::read`).
fn prose(body: &str) -> String {
  let mut out = String::with_capacity(body.len());
  let mut fence: Option<Fence> = None;
  for line in body.split_inclusive('\n') {
    if let Some(open) = fence {
      match open.read(line) {
        InFence::Code => {
          out.push('\n');
          continue;
        }
        InFence::Close => {
          fence = None;
          out.push('\n');
          continue;
        }
        // コードブロックはここで終わり、この行は、下で改めて読む / The block ends; the line is read anew below
        InFence::Outside => fence = None,
      }
    }
    if let Some(open) = Fence::opening(line) {
      fence = Some(open);
      out.push('\n');
      continue;
    }
    strip_code_spans(line, &mut out);
  }
  out
}

/// 開いているコードブロックのフェンスと、開きの行の文脈 (引用の `>` の数、リストの印の有無と字下げ)。
/// ふつうのコードブロックの中の `> ~~~` や `- ~~~` を閉じと読むと、本物の閉じを新しい開きと読み、後ろの本物の
/// リンクを隠す。それを避けるために、閉じは開きと同じ文脈の行だけで見る。
/// The fence of an open code block and the context of its opening line (how many quote markers `>`, whether a
/// list marker came before it, and its indent). Reading `> ~~~` or `- ~~~` inside a plain code block as the
/// closing fence would turn the real closing fence into a new opening and hide the real links after it, so only a
/// line in the same context can close.
#[derive(Debug, Clone, Copy)]
struct Fence {
  /// フェンスの字 (` か ~) と、開きの字の数。 / The fence character (` or ~) and the length of the opening run.
  ch: u8,
  len: usize,
  /// 開きの行の、引用の `>` の数。 / How many quote markers `>` the opening line had.
  quotes: usize,
  /// 閉じを置ける字下げの幅 (最後の `>` の後ろから数える)。開きがリストの印の後ろに在ったときは、印の後ろの桁から
  /// 3 つ先まで。印が無いときは、0 から、開きの字下げの 3 つ先まで (行の上の項目の字下げは、この行からは分からない)。
  /// Where a closing fence may sit, in columns after the last `>`: from the column after the list marker to three
  /// beyond when the opening followed one; otherwise from 0 to three beyond the opening's indent (the indent of an
  /// enclosing item on an earlier line is unknown from this line).
  lowest: usize,
  highest: usize,
}

/// 開いているフェンスの下で、1 行がどう読めるか。 / How a line reads under an open fence.
#[derive(Debug, PartialEq, Eq)]
enum InFence {
  /// コードブロックの中身。 / Content of the code block.
  Code,
  /// 閉じのフェンス。 / The closing fence.
  Close,
  /// 開きの行の引用か、リストの項目の外に出た。コードブロックはそこで終わる (CommonMark と同じ)。
  /// The line falls outside the quote or list item the fence opened in, so the block ends there (as in CommonMark).
  Outside,
}

/// 字下げの幅と、その後ろ。`col` の桁から数え始め、タブは次の 4 の倍数の桁まで進める。
/// The indent width, counted on from column `col` (a tab advances to the next multiple of 4), and what follows.
fn indent(text: &str, mut col: usize) -> (usize, &str) {
  let rest = text.trim_start_matches([' ', '\t']);
  for b in text[..text.len() - rest.len()].bytes() {
    col = if b == b'\t' { col / 4 * 4 + 4 } else { col + 1 };
  }
  (col, rest)
}

impl Fence {
  /// 開きのフェンスの行なら、そのフェンス。行の頭の空白・引用の `>`・リストの印 (`-`・`*`・`+`・`1.`・`1)` の後ろに
  /// 空白が続くもの) の後ろに在っても見る。
  /// The fence a line opens, if any; it counts after leading spaces, quote markers `>` and list markers (`-`, `*`,
  /// `+`, `1.`, `1)` followed by a space).
  fn opening(line: &str) -> Option<Fence> {
    let mut quotes = 0;
    let mut listed = false;
    let mut col = 0;
    let mut rest = line;
    loop {
      let (at, text) = indent(rest, col);
      if let Some(after) = text.strip_prefix('>') {
        // `>` の後ろの空白 1 つは、引用の印の一部 / One space after `>` belongs to the quote marker
        quotes += 1;
        listed = false;
        col = 0;
        rest = after.strip_prefix(' ').unwrap_or(after);
      } else if let Some(after) = after_list_marker(text) {
        listed = true;
        col = at + (text.len() - after.len());
        rest = after;
      } else {
        col = at;
        rest = text;
        break;
      }
    }
    let (ch, len) = [b'`', b'~'].into_iter().find_map(|c| {
      let run = rest.bytes().take_while(|&b| b == c).count();
      // ``` の後ろの情報文字列には ` を書けない (CommonMark)。書いてあれば、フェンスでなくインラインのコード。
      // A backtick fence's info string may not contain a backtick (CommonMark); if it does, it is inline code.
      (run >= 3 && !(c == b'`' && rest[run..].contains('`'))).then_some((c, run))
    })?;
    let lowest = if listed { col } else { 0 };
    Some(Fence {
      ch,
      len,
      quotes,
      lowest,
      highest: col + 3,
    })
  }

  /// 開いているフェンスの下で、1 行を読む。開きと同じ数の `>` を外した後ろが、閉じを置ける字下げの幅に在る、
  /// 開き以上の長さのフェンスだけのときに閉じる。`>` が足りない行と、リストの項目の字下げより浅い行は、
  /// 開きの引用か項目の外の行である。空の行は、どちらでもなく中身とする。
  /// Reads one line under the open fence. It closes when, after as many `>` as the opening had, it holds nothing
  /// but a fence at least as long as the opening's, at an indent where a closing fence may sit. A line with fewer
  /// `>`, or indented less than the list item, is outside the opening's quote or item; a blank line is content.
  fn read(&self, line: &str) -> InFence {
    let mut rest = line;
    for _ in 0..self.quotes {
      let text = rest.trim_start_matches([' ', '\t']);
      match text.strip_prefix('>') {
        Some(after) => rest = after.strip_prefix(' ').unwrap_or(after),
        None if text.trim().is_empty() => return InFence::Code,
        None => return InFence::Outside,
      }
    }
    if rest.trim().is_empty() {
      return InFence::Code;
    }
    let (col, text) = indent(rest, 0);
    if col < self.lowest {
      return InFence::Outside;
    }
    let run = text.bytes().take_while(|&b| b == self.ch).count();
    if col <= self.highest && run >= self.len && text[run..].trim().is_empty() {
      InFence::Close
    } else {
      InFence::Code
    }
  }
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
  fn only_a_line_in_the_opening_s_own_context_closes_a_fence() {
    // どの区切りも、2 行目は中身。閉じと読むと、後ろの本物の閉じを新しい開きと読み、`[[後ろN]]` が消える
    // In every group the second line is content; read as the closing fence, it would turn the real closing fence
    // after it into a new opening and hide `[[後ろN]]`
    let body = concat!(
      "~~~\n",
      "> ~~~\n",
      "[[見本1]]\n",
      "~~~\n",
      "[[後ろ1]] [後ろ1](after1.md)\n",
      "~~~\n",
      "- ~~~\n",
      "~~~\n",
      "[[後ろ2]]\n",
      "```\n",
      "1. ```\n",
      "```\n",
      "[[後ろ3]]\n",
      "~~~\n",
      "    ~~~\n",
      "~~~\n",
      "[[後ろ4]]\n",
      "> ```\n",
      "> > ```\n",
      "> ```\n",
      "[[後ろ5]]\n",
      "- ~~~\n",
      "  - ~~~\n",
      "  [[見本6]]\n",
      "  ~~~\n",
      "[[後ろ6]] [後ろ6](after6.md)\n",
    );
    assert_eq!(
      wikilink_targets(body),
      vec!["後ろ1", "後ろ2", "後ろ3", "後ろ4", "後ろ5", "後ろ6"]
    );
    assert_eq!(markdown_link_targets(body), vec!["after1.md", "after6.md"]);
  }

  #[test]
  fn a_fence_opened_in_a_quote_or_a_list_item_ends_with_it() {
    // 開きの引用かリストの項目の外の行が来たら、コードブロックもそこで終わる (CommonMark と同じ)。その行は改めて読む
    // A line outside the quote or list item the fence opened in ends the block there (as in CommonMark), and the
    // line itself is read anew
    let body = concat!(
      "> ```\n",
      "> [[引用の中の見本]]\n",
      "\n",
      "[[引用の後ろ]]\n",
      "- ~~~\n",
      "  [[項目の中の見本]]\n",
      "\n",
      "[[項目の後ろ]]\n",
      "> ~~~\n",
      "```\n",
      "[[開き直した中の見本]]\n",
      "```\n",
      "[[最後]]\n",
    );
    assert_eq!(
      wikilink_targets(body),
      vec!["引用の後ろ", "項目の後ろ", "最後"]
    );
  }

  #[test]
  fn a_fence_remembers_where_its_closing_may_sit() {
    let fence = |line: &str| Fence::opening(line).unwrap();
    // 字下げした項目の続きの行で開いたフェンスは、同じ字下げで閉じる / Opened on an indented continuation line
    assert_eq!(fence("    ```\n").read("    ```\n"), InFence::Close);
    assert_eq!(fence("    ```\n").read("        ```\n"), InFence::Code);
    // リストの印の後ろで開いたものは、印より浅い行で終わる / After a list marker, a shallower line is outside
    assert_eq!(fence("1. ~~~\n").read("   ~~~\n"), InFence::Close);
    assert_eq!(fence("1. ~~~\n").read("  ~~~\n"), InFence::Outside);
    // 引用の中の閉じは、同じ数の `>` の後ろ / Inside a quote, the closing follows as many `>`
    assert_eq!(fence(">```\n").read("> ```\n"), InFence::Close);
    assert_eq!(fence("> > ```\n").read("> ```\n"), InFence::Outside);
    assert_eq!(fence("> > ```\n").read(">> ```\n"), InFence::Close);
    assert_eq!(fence("- > ```\n").read("  > ```\n"), InFence::Close);
    // 空の行は中身 / A blank line is content
    assert_eq!(fence("> - ~~~\n").read("\n"), InFence::Code);
    // 短いフェンスと、違う字のフェンスは閉じない / A shorter fence or another character does not close
    assert_eq!(fence("````\n").read("```\n"), InFence::Code);
    assert_eq!(fence("~~~\n").read("```\n"), InFence::Code);
    assert!(Fence::opening("``` a ` b\n").is_none());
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
