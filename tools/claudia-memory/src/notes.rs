//! AgentMemory の外の、読ませてよいノート。起動の引数で渡した親フォルダの下の、決めたフォルダの直下だけを読ませる。
//!
//! 受け取った文字から、ファイルのパスを組み立てない。許可したフォルダの直下を列挙し、列挙で得た名前と、受け取った
//! 名前が完全に一致したものだけを読む。読ませないノートは、無いノートと同じに扱う。在ることを、返事の違いで
//! 知らせないためである。読ませないものは、次のとおりである。
//! - 許可していないフォルダのノートと、フォルダの直下に無いファイル (サブフォルダの中のファイル)
//! - シンボリックリンク (ファイル自身、許可したフォルダ自身、途中のフォルダ)
//! - `.md` でないファイル、`.` で始まる名前、制御文字を含む名前
//! - サーバーが出す wikilink のままでは戻れない名前 (`#`・`|`・`[`・`]` を含む名前と、前後に空白の在る名前)
//! - `MAX_FILE_BYTES` を超えるファイルと、UTF-8 でないファイル
//! - frontmatter に `remote_read` があり、その値が `true` でないノート (値が空でも読ませない)
//!
//! Notes outside AgentMemory that may be served: only the files directly inside the configured folders under the
//! configured parent folder. No file path is ever built from received text: the folders are listed, and only an
//! entry whose listed name equals the requested name exactly is read. A note that is not served is treated exactly
//! like a missing one, so that its existence never shows in a reply. Not served are:
//! - notes in folders not configured, and files below the top level of a folder (inside subfolders)
//! - symbolic links (the file itself, a configured folder itself, or any folder on the way)
//! - non-`.md` files, names starting with `.`, and names containing control characters
//! - names the printed wikilink cannot lead back to (names with `#`, `|`, `[` or `]`, or surrounding whitespace)
//! - files over `MAX_FILE_BYTES`, and files that are not UTF-8
//! - notes whose frontmatter carries `remote_read` with any value other than `true` (an empty value included)

use std::collections::HashMap;
use std::fs::{self, File};
use std::io::Read;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

use crate::frontmatter::{is_exactly, Fields};
use crate::store::MAX_FILE_BYTES;

/// フォルダの一覧に出す件数の上限。1 行がおよそ 100 バイトなので、返事はおよそ 10 KB に収まる。
/// The most notes a folder listing shows. A line is about 100 bytes, so the reply stays around 10 KB.
pub const MAX_LISTED: usize = 100;

/// 一覧に出す frontmatter の値の、文字数の上限。 / The most characters of a frontmatter value a listing shows.
const MAX_SHOWN_CHARS: usize = 40;

/// 読ませない印。 / The do-not-serve mark.
pub const REMOTE_READ: &str = "remote_read";

/// ノートの置き場。親フォルダと、その直下の、読ませるフォルダの名前 (起動の引数で渡した順)。
/// Where the notes live: the parent folder, and the names of the folders under it that are served, in the order given.
#[derive(Debug, Clone)]
pub struct Notes {
  root: PathBuf,
  /// 起動の引数で渡した親フォルダの、最後の名前。vault のルートから書いた wikilink の先頭と比べる。
  /// The last name of the parent folder as given at startup, matched against wikilinks written from the vault root.
  root_name: Option<String>,
  folders: Vec<String>,
}

/// ノートの名前 (か `フォルダ/名前`) を、そのまま `path` に渡せる wikilink にする。読むときに末尾の `.md` が 1 つ
/// 外されるので、名前が `.md` で終わるときは `.md` をもう 1 つ足す (`Guide.md` は `[[Guide.md.md]]` になる)。
/// A note's name (or `folder/name`) as a wikilink that can go straight into `path`. Reading strips one trailing
/// `.md`, so a name ending in `.md` gets another one (`Guide.md` becomes `[[Guide.md.md]]`).
pub fn wikilink(target: &str) -> String {
  match target.ends_with(".md") {
    true => format!("[[{target}.md]]"),
    false => format!("[[{target}]]"),
  }
}

/// サーバーが出す wikilink のままで、同じ名前に戻れるか。読むときに、`|` と `#` の後ろは別名と見出しとして外され、
/// `[[`・`]]` はリンクの区切りと読まれ、前後の空白は外される。戻れない名前のノートは、一覧・辿れるノート・候補の
/// どれにも出さず、名前で引かれても見つからない扱いにする (断る側に倒す)。戻れない名前の読ませるフォルダは、
/// 起動の時点で拒否する。
/// Whether the wikilink the server prints leads back to the same name. Reading drops what follows `|` and `#` as
/// an alias and a heading, takes `[[` and `]]` as link brackets, and trims surrounding whitespace. Notes whose
/// names cannot make the round trip are never listed, followed or offered as candidates, and a lookup by name finds
/// nothing (erring on the side of refusing); a served folder with such a name is refused at startup.
fn is_linkable(name: &str) -> bool {
  !name.contains(['#', '|', '[', ']'])
    && !name.starts_with(char::is_whitespace)
    && !name.ends_with(char::is_whitespace)
}

/// フォルダの名前 1 つとして使えるか。 / Whether `name` is usable as a single folder name.
fn is_folder_name(name: &str) -> bool {
  !name.is_empty()
    && !name.starts_with('.')
    && !name.contains(['/', '\\'])
    && !name.chars().any(char::is_control)
}

impl Notes {
  pub fn new(root: &Path, folders: Vec<String>) -> Result<Notes, String> {
    if folders.is_empty() {
      return Err("--notes-root には、--notes-folder を 1 つ以上添える".to_string());
    }
    for (i, folder) in folders.iter().enumerate() {
      if !is_folder_name(folder) {
        return Err(format!(
          "--notes-folder には、フォルダの名前を 1 つだけ渡す: {folder:?}"
        ));
      }
      if !is_linkable(folder) {
        return Err(format!(
          "--notes-folder の名前には、wikilink のままでは読めない字 (# | [ ] と前後の空白) を使えない: {folder:?}"
        ));
      }
      if folders[..i].contains(folder) {
        return Err(format!("--notes-folder が重なっている: {folder}"));
      }
    }
    // 起動の時点で親フォルダが在れば、実体のパスに直す。無ければ、渡されたパスを絶対パスにして持つ。
    // 読むたびに、フォルダの実体のパスがこれと同じかを確かめる (folder_dir)。
    // If the parent exists at startup it is resolved to its real path; otherwise the given path is kept, made
    // absolute. Every read checks that the folder's real path still matches (folder_dir).
    let given = root;
    let root = fs::canonicalize(given)
      .or_else(|_| std::path::absolute(given))
      .map_err(|e| {
        format!(
          "--notes-root を絶対パスにできない: {}: {e}",
          given.display()
        )
      })?;
    // 先頭の名前は、渡されたままのパスから取る (親フォルダ自身がリンクでも、利用者が書く名前と合うように)。
    // The leading name comes from the path as given, so it matches what the user writes even through a link.
    let root_name = given
      .file_name()
      .or_else(|| root.file_name())
      .and_then(|name| name.to_str())
      .map(str::to_string);
    Ok(Notes {
      root,
      root_name,
      folders,
    })
  }

  pub fn root(&self) -> &Path {
    &self.root
  }

  pub fn folders(&self) -> &[String] {
    &self.folders
  }

  /// 名前が完全に一致する、許可したフォルダの番号。 / The index of the configured folder named exactly `name`.
  pub fn folder(&self, name: &str) -> Option<usize> {
    self.folders.iter().position(|f| f == name)
  }

  /// 許可したフォルダの実体のパス。フォルダが無いとき、フォルダ自身か途中のフォルダがシンボリックリンクのときは None。
  /// The real path of a configured folder; None when it is missing, or when it or any folder on the way is a symlink.
  /// 一緒に、フォルダの dev と inode を返す。一覧の前と後で、同じフォルダかを比べるためである。
  /// The folder's dev and inode come along, to compare the folder before and after listing it.
  fn folder_dir(&self, folder: usize) -> Option<(PathBuf, (u64, u64))> {
    let dir = self.root.join(&self.folders[folder]);
    let meta = fs::symlink_metadata(&dir).ok()?;
    if !meta.is_dir() {
      return None;
    }
    (fs::canonicalize(&dir).ok()? == dir).then_some((dir, (meta.dev(), meta.ino())))
  }

  /// 使えないフォルダ (無いか、シンボリックリンクを通る) の名前。起動の記録に出す。
  /// The configured folders that cannot be used (missing, or reached through a symlink), for the startup log.
  pub fn unavailable_folders(&self) -> Vec<&str> {
    (0..self.folders.len())
      .filter(|&i| self.folder_dir(i).is_none())
      .map(|i| self.folders[i].as_str())
      .collect()
  }
}

/// ノートを読ませないか。frontmatter の中に、大文字小文字を区別せずに `remote_read` の字を含む行が 1 つでも在り、
/// その行がちょうど `remote_read: true` の形 (前後の空白と、キーと値の引用符の違いは許す) でなければ、読ませない。
/// 行の形を読み解かずに字だけで決めるのは、フロー形式 (`{remote_read: false}`)・明示のキー (`? remote_read`)・
/// 大文字のキー (`Remote_Read: false`) のような、読み解き方の違いで印を読み落とさないためである。
/// `remote_read: true` の行でも、値が次の字下げした行へ続いていれば (`true` の次の行に `false` など)、読ませない。
/// エスケープしたキー (`"remote\u005fread"`) は、この規則では拾えない (README に書いてある)。
/// Whether the note is withheld: some frontmatter line contains `remote_read` (ignoring ASCII case) and is not
/// exactly `remote_read: true` (surrounding spaces and quotes aside). Deciding on the characters alone, without
/// interpreting the line, keeps flow mappings, explicit keys and capitalised keys from slipping through.
/// A `remote_read: true` line whose value runs on into an indented following line (a `false` under the `true`)
/// withholds too. An escaped key (`"remote\u005fread"`) is not caught by this rule (the README says so).
pub fn is_withheld(text: &str) -> bool {
  Fields::parse(text)
    .lines_mentioning(REMOTE_READ)
    .iter()
    .any(|&(line, continued)| continued || !is_exactly(line, REMOTE_READ, "true"))
}

/// フォルダを列挙して見つけた、ノートの候補 1 つ。中身はまだ確かめていない。
/// One note candidate found by listing a folder; its content is not checked yet.
#[derive(Debug)]
struct Entry {
  folder: usize,
  /// `.md` を除いたファイルの名前。 / The file name without `.md`.
  name: String,
  /// 列挙したフォルダのパスに、列挙で得た名前を足したもの。 / The listed folder's path joined with the listed name.
  path: PathBuf,
  dev: u64,
  ino: u64,
}

impl Entry {
  fn from_listing(folder: usize, listed: &fs::DirEntry) -> Option<Entry> {
    let file_name = listed.file_name().into_string().ok()?;
    let name = file_name.strip_suffix(".md")?;
    if name.is_empty()
      || name.starts_with('.')
      || name.chars().any(char::is_control)
      || !is_linkable(name)
    {
      return None;
    }
    // DirEntry::metadata はシンボリックリンクを辿らない。リンクは、ファイルでないものとして落ちる。
    // DirEntry::metadata does not follow symlinks, so a link fails the is-a-file check.
    let meta = listed.metadata().ok()?;
    if !meta.file_type().is_file() || meta.len() > MAX_FILE_BYTES {
      return None;
    }
    Some(Entry {
      folder,
      name: name.to_string(),
      path: listed.path(),
      dev: meta.dev(),
      ino: meta.ino(),
    })
  }

  /// 中身を読む。読ませないノートなら None。
  /// 開いた後に、列挙したときと同じファイル (同じ dev と inode) かを確かめる。列挙と開くの間に、シンボリックリンクや
  /// 別のファイルに替えられていたら読まない。
  /// Reads the content; None when the note is not served. After opening, the file must still be the one that was
  /// listed (same dev and inode), so a swap to a symlink or another file in between is never read.
  fn load(&self) -> Option<String> {
    let mut file = File::open(&self.path).ok()?;
    let meta = file.metadata().ok()?;
    if !meta.is_file()
      || meta.dev() != self.dev
      || meta.ino() != self.ino
      || meta.len() > MAX_FILE_BYTES
    {
      return None;
    }
    let mut bytes = Vec::new();
    file
      .by_ref()
      .take(MAX_FILE_BYTES + 1)
      .read_to_end(&mut bytes)
      .ok()?;
    if bytes.len() as u64 > MAX_FILE_BYTES {
      return None;
    }
    let text = String::from_utf8(bytes).ok()?;
    (!is_withheld(&text)).then_some(text)
  }
}

/// 棚の中のノートの印。同じ棚の中でだけ意味を持つ。 / A note's handle, meaningful within one shelf only.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NoteId(usize);

/// 名前で探した結果。読ませないノートは数えない。 / The result of a lookup by name; withheld notes are not counted.
#[derive(Debug, PartialEq, Eq)]
pub enum Found {
  Nothing,
  One(NoteId),
  /// 同じ名前が、2 つ以上の許可したフォルダに在る。 / The name exists in two or more configured folders.
  Many(Vec<NoteId>),
}

/// 読めたノート。 / A note that was read.
#[derive(Debug)]
pub struct Note {
  pub id: NoteId,
  pub folder: String,
  pub name: String,
  pub body: String,
}

impl Note {
  /// フォルダ付きの wikilink (`[[フォルダ/名前]]`)。 / The folder-qualified wikilink (`[[folder/name]]`).
  pub fn link(&self) -> String {
    wikilink(&format!("{}/{}", self.folder, self.name))
  }
}

/// 一覧の 1 行。 / One line of a listing.
#[derive(Debug)]
pub struct Row {
  pub name: String,
  pub date: Option<String>,
  pub triage: Option<String>,
  /// `distilled_to` が空でない値を持つか。 / Whether `distilled_to` holds a non-empty value.
  pub distilled: bool,
}

/// フォルダのノートの一覧。 / The listing of a folder's notes.
#[derive(Debug)]
pub struct Listing {
  pub folder: String,
  /// 読ませるノートの件数。`rows` は、このうちの先頭の `MAX_LISTED` 件まで。
  /// The number of served notes; `rows` holds at most the first `MAX_LISTED` of them.
  pub total: usize,
  pub rows: Vec<Row>,
}

/// 一覧に出す値。制御文字を `?` にして、長さを切る。 / A value as listed: control characters become `?`, and it is cut short.
fn shown(value: &str) -> String {
  value
    .chars()
    .take(MAX_SHOWN_CHARS)
    .map(|c| if c.is_control() { '?' } else { c })
    .collect()
}

/// 1 回の読み出しの間だけ使う、ノートの棚。フォルダを列挙するのは、最初に引いたときの 1 回だけにする。
/// ノートを 1 つも引かない読み出しでは、1 回も列挙しない。
/// A shelf of notes used for the length of one recall. Folders are listed once, on the first lookup, and not at
/// all when a recall looks up no note.
pub struct Shelf<'a> {
  notes: &'a Notes,
  entries: Option<Vec<Entry>>,
  visible: HashMap<usize, bool>,
}

impl<'a> Shelf<'a> {
  pub fn new(notes: &'a Notes) -> Shelf<'a> {
    Shelf {
      notes,
      entries: None,
      visible: HashMap::new(),
    }
  }

  pub fn notes(&self) -> &'a Notes {
    self.notes
  }

  fn entries(&mut self) -> &[Entry] {
    let notes = self.notes;
    self.entries.get_or_insert_with(|| {
      let mut found = Vec::new();
      for folder in 0..notes.folders.len() {
        let Some((dir, before)) = notes.folder_dir(folder) else {
          continue;
        };
        let Ok(listed) = fs::read_dir(&dir) else {
          continue;
        };
        let mut listed: Vec<_> = listed.flatten().collect();
        // 一覧の後にも、同じ実体のフォルダ (リンクでなく、dev と inode が同じ) かを確かめる。確かめてから一覧を
        // 取るまでの間に、フォルダがリンクに替えられていたら、そのフォルダは無いものとして扱う。確かめと一覧の間で
        // 替えて戻す競合は残る (フォルダのハンドルからの相対の一覧は、標準ライブラリだけでは書けない)。
        // Check again after listing that it is the same real folder (not a link, same dev and inode). A folder
        // swapped for a link between the check and the listing is treated as missing. A swap that is undone in
        // between still races (listing relative to a held directory handle needs more than the standard library).
        if notes.folder_dir(folder).map(|(_, after)| after) != Some(before) {
          continue;
        }
        listed.sort_by_key(|e| e.file_name());
        found.extend(listed.iter().filter_map(|e| Entry::from_listing(folder, e)));
      }
      found
    })
  }

  fn is_visible(&mut self, i: usize) -> bool {
    if let Some(visible) = self.visible.get(&i) {
      return *visible;
    }
    let visible = self.entries()[i].load().is_some();
    self.visible.insert(i, visible);
    visible
  }

  /// `target` (`名前` か `フォルダ/名前`) のノートを探す。フォルダ付きなら、そのフォルダが許可したものでなければ
  /// 見つからない。名前は、列挙で得た名前と完全に一致しなければならない。
  /// Looks up `target` (`name` or `folder/name`). With a folder, the folder must be a configured one; the name must
  /// equal a listed name exactly.
  pub fn find(&mut self, target: &str) -> Found {
    // vault のルートから書いた形 (`<親フォルダの名前>/<フォルダ>/<名前>`) は、先頭の名前が起動の引数で渡した親フォルダの
    // 最後の名前と一致するときだけ、先頭を外す。外した後も、許可したフォルダと、一覧の名前との完全な一致を求める。
    // A link written from the vault root (`<parent>/<folder>/<name>`) loses its leading name only when that name
    // equals the last name of the parent folder given at startup; the folder and the exact name are still required.
    let target = match target.split_once('/') {
      Some((first, rest))
        if rest.contains('/') && self.notes.root_name.as_deref() == Some(first) =>
      {
        rest
      }
      _ => target,
    };
    let (folder, name) = match target.split_once('/') {
      Some((folder, name)) => match self.notes.folder(folder) {
        Some(folder) => (Some(folder), name),
        None => return Found::Nothing,
      },
      None => (None, target),
    };
    let candidates: Vec<usize> = self
      .entries()
      .iter()
      .enumerate()
      .filter(|(_, e)| e.name == name && folder.is_none_or(|f| e.folder == f))
      .map(|(i, _)| i)
      .collect();
    let visible: Vec<NoteId> = candidates
      .into_iter()
      .filter(|&i| self.is_visible(i))
      .map(NoteId)
      .collect();
    match visible.as_slice() {
      [] => Found::Nothing,
      [one] => Found::One(*one),
      _ => Found::Many(visible),
    }
  }

  /// ノートを読む。探した後に読ませないものに変わっていたら None。
  /// Reads a note; None when it turned unservable after the lookup.
  pub fn read(&mut self, id: NoteId) -> Option<Note> {
    let notes = self.notes;
    let entry = self.entries().get(id.0)?;
    Some(Note {
      id,
      folder: notes.folders[entry.folder].clone(),
      name: entry.name.clone(),
      body: entry.load()?,
    })
  }

  /// ノートのフォルダ付きの wikilink。 / The folder-qualified wikilink of a note.
  pub fn link(&mut self, id: NoteId) -> String {
    let notes = self.notes;
    let entry = &self.entries()[id.0];
    wikilink(&format!("{}/{}", notes.folders[entry.folder], entry.name))
  }

  /// 許可したフォルダの、読ませるノートの一覧。date の新しい順で、date の無いノートは後ろに置く。同じ date は名前の順。
  /// The served notes of a configured folder: newest `date` first, notes without one last, ties by name.
  pub fn list(&mut self, folder: usize) -> Listing {
    let notes = self.notes;
    let mut rows: Vec<Row> = self
      .entries()
      .iter()
      .filter(|e| e.folder == folder)
      .filter_map(|e| {
        let body = e.load()?;
        let fields = Fields::parse(&body);
        Some(Row {
          name: e.name.clone(),
          date: fields.top("date").map(shown),
          triage: fields.top("triage").map(shown),
          distilled: fields.has_value("distilled_to"),
        })
      })
      .collect();
    rows.sort_by(|a, b| {
      b.date
        .is_some()
        .cmp(&a.date.is_some())
        .then_with(|| b.date.cmp(&a.date))
        .then_with(|| a.name.cmp(&b.name))
    });
    let total = rows.len();
    rows.truncate(MAX_LISTED);
    Listing {
      folder: notes.folders[folder].clone(),
      total,
      rows,
    }
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  #[test]
  fn folder_names_must_be_single_plain_names() {
    let root = Path::new("/nonexistent-notes-root");
    for bad in [
      "",
      ".",
      "..",
      ".hidden",
      "a/b",
      "a\\b",
      "a\nb",
      // wikilink のままでは戻れない名前 / names a printed wikilink cannot lead back to
      "a#b",
      "a|b",
      "a[b",
      "a]b",
      "a ",
      " a",
      "a\u{3000}",
    ] {
      assert!(Notes::new(root, vec![bad.to_string()]).is_err(), "{bad:?}");
    }
    assert!(Notes::new(root, Vec::new()).is_err());
    assert!(Notes::new(root, vec!["A".into(), "A".into()]).is_err());
    let notes = Notes::new(root, vec!["ResearchNotes".into(), "ノート".into()]).unwrap();
    assert_eq!(notes.folder("ノート"), Some(1));
    assert_eq!(notes.folder("researchnotes"), None);
  }

  #[test]
  fn only_an_explicit_true_lets_a_note_out() {
    assert!(!is_withheld("本文だけ\n"));
    assert!(!is_withheld("---\ndate: 2026-12-18\n---\n"));
    assert!(!is_withheld("---\nremote_read: true\n---\n"));
    assert!(!is_withheld("---\nremote_read: \"True\"\n---\n"));
    for withheld in [
      "---\nremote_read: false\n---\n",
      "---\nremote_read: False\n---\n",
      "---\nremote_read: no\n---\n",
      "---\nremote_read:\n---\n",
      "---\nremote_read: true # 後で外す\n---\n",
      "---\nremote_read: true\nremote_read: false\n---\n",
      // フロー形式・明示のキー・大文字のキーも、字を含むので読ませない
      // A flow mapping, an explicit key and a capitalised key all contain the characters, so they withhold
      "---\n{remote_read: false}\n---\n",
      "---\n? remote_read\n: false\n---\n",
      "---\nRemote_Read: false\n---\n",
      "---\nREMOTE_READ: true\n---\n",
      "---\ntags: [a, remote_read]\n---\n",
      // 値が次の字下げした行へ続くと、YAML の値は `true false` になるので読ませない。間の空の行とコメントは飛ばす
      // A value running on into an indented line is `true false` in YAML, so it withholds; blank lines and
      // comments in between are skipped
      "---\nremote_read: true\n  false\n---\n",
      "---\nremote_read: true\n\tfalse\n---\n",
      "---\nremote_read: true\n\n  false\n---\n",
      "---\nremote_read: true\n  # まだ\n  false\n---\n",
      "---\r\nremote_read: true\r\n  false\r\n---\r\n",
      "---\nremote_read: \"true\"\n  x\n---\n",
      // CR だけの改行と CRLF も、行の区切りとして読む / A lone CR and CRLF end lines too
      "---\rremote_read: false\r---\r本文\r",
      "---\r\nremote_read: false\r\n---\r\n",
    ] {
      assert!(is_withheld(withheld), "{withheld:?}");
    }
    assert!(!is_withheld("---\r\nremote_read: true\r\n---\r\n"));
    assert!(!is_withheld("---\r remote_read : 'true' \r---\r"));
    // 次の行が字下げされていなければ、続きではない。コメントだけの行と空の行も、続きではない
    // An unindented next line is no continuation, and neither are comment-only and blank lines
    assert!(!is_withheld("---\nremote_read: true\ntags:\n  - a\n---\n"));
    assert!(!is_withheld(
      "---\nremote_read: true\n  # 後で見直す\n\ndate: 2026-12-18\n---\n"
    ));
    assert!(!is_withheld("---\nremote_read: true\n"));
    // エスケープしたキーは拾えない (README に書いてある) / An escaped key is not caught (documented in the README)
    assert!(!is_withheld("---\n\"remote\\u005fread\": false\n---\n"));
  }

  #[test]
  fn listed_values_are_cut_short_and_lose_control_characters() {
    assert_eq!(shown("a\u{7}b"), "a?b");
    assert_eq!(shown(&"x".repeat(100)).chars().count(), MAX_SHOWN_CHARS);
  }
}
