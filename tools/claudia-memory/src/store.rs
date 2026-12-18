//! 保存先。AgentMemory のルートの下だけを、Markdown だけ、読み書きさせる。
//! どの層に書いてよいかは、ここでは決めない (write が決める)。ここが守るのは、パスの形と、ルートの外へ出ないことである。
//! Storage. Reads and writes Markdown files, and only those under the AgentMemory root.
//! Which layer may be written is decided elsewhere (in write); this module guards path shape and the root boundary.

use std::fmt;
use std::fs;
use std::io::{ErrorKind, Write as _};
use std::path::{Path, PathBuf};

use crate::draft::Drafts;
use crate::notes::Notes;

/// 1 ファイルの上限。索引と記憶は数 KB〜数十 KB なので、これを超えるものは読ませない。
/// Per-file cap. Indexes and memories are a few KB to tens of KB; anything larger is refused.
pub const MAX_FILE_BYTES: u64 = 512 * 1024;

/// 置き換えのときに、一時ファイルの名前を変えて試す回数。
/// How many temp-file names a replace tries.
const TEMP_FILE_ATTEMPTS: usize = 16;

/// ファイル名で探すときに下りる深さの上限。
/// How deep the file-name search descends.
const MAX_WALK_DEPTH: usize = 6;

#[derive(Debug, PartialEq, Eq)]
pub enum StoreError {
  /// パスの形が受け付けられない (ルートの外に出る、Markdown でない、など)。
  /// The path is not acceptable (escapes the root, is not Markdown, ...).
  BadPath(String),
  /// ファイルが無い。 / No such file.
  NotFound(String),
  /// ルートの外を指している (シンボリックリンクを含む)。 / Resolves outside the root (symlinks included).
  OutsideRoot(String),
  /// 辿った先が、読ませない場所にある (隠しファイル、Markdown でないファイル)。
  /// The path leads to a place that is not served (a hidden file, a non-Markdown file).
  Forbidden(String),
  /// 大きすぎる。 / Too large.
  TooLarge(String),
  /// 書き込み先が、シンボリックリンクを通る。 / The write would go through a symbolic link.
  ThroughSymlink(String),
  /// 同じパスのファイルが既にある。 / A file already exists at the path.
  AlreadyExists(String),
  /// この保存先は書き込みを受け付けない。 / This store does not accept writes.
  ReadOnly,
  /// 読み書きできなかった。 / Could not be read or written.
  Io(String),
}

impl fmt::Display for StoreError {
  fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
    match self {
      StoreError::BadPath(m) => write!(f, "パスを受け付けられない: {m}"),
      StoreError::NotFound(p) => write!(f, "ファイルが無い: {p}"),
      StoreError::OutsideRoot(p) => write!(f, "AgentMemory の外を指している: {p}"),
      StoreError::Forbidden(p) => write!(f, "辿った先が、読ませない場所にある: {p}"),
      StoreError::TooLarge(p) => write!(f, "ファイルが大きすぎる: {p}"),
      StoreError::ThroughSymlink(p) => write!(
        f,
        "シンボリックリンク越しには書かない (リンクの先の、実体のパスを渡すこと): {p}"
      ),
      StoreError::AlreadyExists(p) => write!(f, "同じパスのファイルが既にある: {p}"),
      StoreError::ReadOnly => write!(f, "この保存先は書き込みを受け付けない"),
      StoreError::Io(m) => write!(f, "読み書きできなかった: {m}"),
    }
  }
}

/// AgentMemory のルートからの相対パス。正規化済みで、ルートの外に出ない。
/// A path relative to the AgentMemory root: normalized, and never escaping the root.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct RelPath(String);

impl RelPath {
  /// 呼び出し側が渡した文字列を検査して正規化する。
  /// Validates and normalizes a caller-supplied string.
  pub fn parse(raw: &str) -> Result<RelPath, StoreError> {
    Self::resolve("", raw)
  }

  /// `base_dir` (ルートからの相対のフォルダ) を起点に、`link` を解決する。
  /// Resolves `link` against `base_dir` (a folder relative to the root).
  pub fn resolve(base_dir: &str, link: &str) -> Result<RelPath, StoreError> {
    let link = link.trim();
    if link.is_empty() {
      return Err(StoreError::BadPath("空のパス".into()));
    }
    if link.starts_with('/') || link.contains('\\') || link.contains('\0') {
      return Err(StoreError::BadPath(format!(
        "絶対パスや \\ は使えない: {link}"
      )));
    }
    let mut parts: Vec<&str> = base_dir.split('/').filter(|p| !p.is_empty()).collect();
    for part in link.split('/') {
      match part {
        "" | "." => {}
        ".." => {
          if parts.pop().is_none() {
            return Err(StoreError::BadPath(format!(
              "AgentMemory の外に出る: {link}"
            )));
          }
        }
        p if p.starts_with('.') => {
          return Err(StoreError::BadPath(format!(
            "隠しファイルは読めない: {link}"
          )));
        }
        p => parts.push(p),
      }
    }
    let joined = parts.join("/");
    if !joined.ends_with(".md") {
      return Err(StoreError::BadPath(format!("読めるのは .md だけ: {link}")));
    }
    Ok(RelPath(joined))
  }

  pub fn as_str(&self) -> &str {
    &self.0
  }

  /// このファイルのあるフォルダ (ルートからの相対)。ルート直下なら空文字。
  /// The folder holding this file, relative to the root; empty at the top level.
  pub fn dir(&self) -> &str {
    match self.0.rfind('/') {
      Some(i) => &self.0[..i],
      None => "",
    }
  }
}

impl fmt::Display for RelPath {
  fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
    f.write_str(&self.0)
  }
}

/// 書き込みの間、保存先を独り占めする印。捨てると手放す。
/// A token holding the store for the duration of a write; dropping it releases the store.
pub struct StoreLock {
  _file: Option<fs::File>,
}

impl StoreLock {
  /// 何も独り占めしない印。独り占めの要らない保存先 (メモリ上の保存先など) が返す。
  /// A token that holds nothing, for stores that need no locking (in-memory ones, for instance).
  pub fn none() -> StoreLock {
    StoreLock { _file: None }
  }
}

/// 保存先の口。手元のフォルダのほかに、あとで別の保存先を足せるようにしてある。
/// The storage interface, so another backend can be added beside the local folder.
pub trait Store {
  fn read(&self, path: &RelPath) -> Result<String, StoreError>;
  fn exists(&self, path: &RelPath) -> bool;
  /// 読ませてよい Markdown を、ルートの下からすべて挙げる。並びは安定していて、core/ が先頭に来る。
  /// 保存先を歩くので、呼び出し側は 1 回の読み出しにつき 1 度だけ呼ぶ。
  /// Lists every servable Markdown file under the root, in a stable order with core/ first.
  /// This walks the storage, so callers invoke it at most once per recall.
  fn markdown_files(&self) -> Vec<RelPath>;

  /// 保存先を独り占めする。読んでから書くまでの間に、別のプロセスの書き込みが挟まらないようにするために、
  /// 書き込みの最初に呼ぶ。別のプロセスが持っている間は、手放されるまで待つ。
  /// Takes exclusive hold of the store. Called at the start of a write so that no other process can write
  /// between this one's read and its write; waits while another process holds it.
  fn lock(&self) -> Result<StoreLock, StoreError> {
    Ok(StoreLock::none())
  }

  /// 新しいファイルを作る。同じパスに何かがあれば、上書きせずに `AlreadyExists` を返す。
  /// Creates a new file; returns `AlreadyExists`, overwriting nothing, when the path is taken.
  fn create(&self, _path: &RelPath, _body: &str) -> Result<(), StoreError> {
    Err(StoreError::ReadOnly)
  }

  /// 既にあるファイルの中身を置き換える。無ければ `NotFound` を返す。
  /// Replaces the content of an existing file; returns `NotFound` when there is none.
  fn replace(&self, _path: &RelPath, _body: &str) -> Result<(), StoreError> {
    Err(StoreError::ReadOnly)
  }

  /// 直前の `create` を取り消す。2 つのファイルを続けて書く途中で失敗したときの後始末にだけ使う。
  /// Undoes the `create` that just happened; only for cleaning up when a two-file write fails midway.
  fn undo_create(&self, _path: &RelPath) {}

  /// AgentMemory の外の、読ませてよいノートの置き場。渡していない保存先では None で、ノートは 1 つも読めない。
  /// Where the notes outside AgentMemory that may be served live; None, serving no note, unless one was given.
  fn notes(&self) -> Option<&Notes> {
    None
  }

  /// 下書きの置き場。渡していない保存先では None で、下書きのツールは使えない。
  /// The drafts folder; None, leaving the draft tool unavailable, unless one was given.
  fn drafts(&self) -> Option<&Drafts> {
    None
  }
}

/// 手元のフォルダを保存先にする。 / A store backed by a local folder.
pub struct FsStore {
  root: PathBuf,
  notes: Option<Notes>,
  drafts: Option<Drafts>,
}

impl FsStore {
  /// `root` は実在するフォルダでなければならない。 / `root` must be an existing folder.
  pub fn open(root: &Path) -> Result<FsStore, StoreError> {
    let canonical =
      fs::canonicalize(root).map_err(|e| StoreError::Io(format!("{}: {e}", root.display())))?;
    if !canonical.is_dir() {
      return Err(StoreError::Io(format!(
        "フォルダではない: {}",
        root.display()
      )));
    }
    Ok(FsStore {
      root: canonical,
      notes: None,
      drafts: None,
    })
  }

  /// AgentMemory のルートの実体のパス。 / The real path of the AgentMemory root.
  pub fn root(&self) -> &Path {
    &self.root
  }

  /// ノートの置き場を添える。 / Attaches the place of the notes.
  pub fn with_notes(mut self, notes: Notes) -> FsStore {
    self.notes = Some(notes);
    self
  }

  /// 下書きの置き場を添える。 / Attaches the drafts folder.
  pub fn with_drafts(mut self, drafts: Drafts) -> FsStore {
    self.drafts = Some(drafts);
    self
  }

  /// 実体のパスに直し、シンボリックリンクを辿った先を検査する。
  /// 規則は、渡されたパスの文字列ではなく、辿り着いた先に当てる。ルートの中のリンクが、
  /// ルートの中の隠しファイルや .md でないファイルを指していても、読ませない。
  /// Resolves to the real path and checks where it leads after following symlinks.
  /// The rules apply to the destination, not to the string that was passed: a symlink inside the
  /// root must not expose a hidden or non-Markdown file that also lives inside the root.
  fn real_path(&self, path: &RelPath) -> Result<PathBuf, StoreError> {
    let joined = self.root.join(path.as_str());
    let real = fs::canonicalize(&joined).map_err(|_| StoreError::NotFound(path.to_string()))?;
    let Ok(target) = real.strip_prefix(&self.root) else {
      return Err(StoreError::OutsideRoot(path.to_string()));
    };
    let allowed = target
      .to_str()
      .map(|t| RelPath::parse(t).is_ok())
      .unwrap_or(false);
    if !allowed {
      return Err(StoreError::Forbidden(path.to_string()));
    }
    Ok(real)
  }

  /// 新しく作るファイルの実体のパス。親フォルダは実在し、シンボリックリンクを 1 つも通らずに辿り着けなければならない。
  /// 書き込みはリンクを辿らない。辿ると、どの層に書くかの検査 (write) が渡されたパスを見て通したものが、
  /// リンクの先の別の層 (core/ など) に書かれるためである。読み出しは、いまもリンクを辿る。
  /// 親フォルダは作らない。枝を増やすのは、サーバーの仕事ではないためである。
  /// The real path of a file about to be created. Its parent must exist and be reachable without passing
  /// through any symlink. Writes never follow links: the layer check (in write) passes the supplied path,
  /// and a link would land the write in another layer (core/, say). Reads still follow links.
  /// Parents are never created: adding a branch is not the server's job.
  fn new_file_path(&self, path: &RelPath) -> Result<PathBuf, StoreError> {
    let joined = self.root.join(path.as_str());
    let (Some(parent), Some(file_name)) = (joined.parent(), joined.file_name()) else {
      return Err(StoreError::BadPath(path.to_string()));
    };
    let real_parent = fs::canonicalize(parent)
      .map_err(|_| StoreError::NotFound(format!("{} (書き込み先のフォルダ)", path.dir())))?;
    let Ok(inside) = real_parent.strip_prefix(&self.root) else {
      return Err(StoreError::OutsideRoot(path.to_string()));
    };
    let hidden = inside.components().any(|c| {
      c.as_os_str()
        .to_str()
        .map(|s| s.starts_with('.'))
        .unwrap_or(true)
    });
    if hidden || !real_parent.is_dir() {
      return Err(StoreError::Forbidden(path.to_string()));
    }
    if real_parent != parent {
      return Err(StoreError::ThroughSymlink(path.to_string()));
    }
    Ok(real_parent.join(file_name))
  }

  fn check_size(path: &RelPath, body: &str) -> Result<(), StoreError> {
    if body.len() as u64 > MAX_FILE_BYTES {
      return Err(StoreError::TooLarge(path.to_string()));
    }
    Ok(())
  }

  fn walk(&self, dir: &Path, depth: usize, found: &mut Vec<RelPath>) {
    if depth > MAX_WALK_DEPTH {
      return;
    }
    let Ok(entries) = fs::read_dir(dir) else {
      return;
    };
    let mut entries: Vec<_> = entries.flatten().collect();
    entries.sort_by_key(|e| e.file_name());
    for entry in entries {
      let name = entry.file_name();
      let Some(name) = name.to_str() else { continue };
      if name.starts_with('.') {
        continue;
      }
      // シンボリックリンクは辿らない。ルートの外へ出る道にも、循環にもなるため。
      // Never follow symlinks: they can lead outside the root, or loop.
      let Ok(kind) = entry.file_type() else {
        continue;
      };
      if kind.is_dir() {
        self.walk(&entry.path(), depth + 1, found);
      } else if kind.is_file() && name.ends_with(".md") {
        if let Ok(rel) = entry.path().strip_prefix(&self.root) {
          if let Some(rel) = rel.to_str() {
            if let Ok(parsed) = RelPath::parse(rel) {
              found.push(parsed);
            }
          }
        }
      }
    }
  }
}

impl Store for FsStore {
  fn read(&self, path: &RelPath) -> Result<String, StoreError> {
    let real = self.real_path(path)?;
    let meta = fs::metadata(&real).map_err(|e| StoreError::Io(format!("{path}: {e}")))?;
    if !meta.is_file() {
      return Err(StoreError::NotFound(path.to_string()));
    }
    if meta.len() > MAX_FILE_BYTES {
      return Err(StoreError::TooLarge(path.to_string()));
    }
    fs::read_to_string(&real).map_err(|e| StoreError::Io(format!("{path}: {e}")))
  }

  fn exists(&self, path: &RelPath) -> bool {
    self.real_path(path).map(|p| p.is_file()).unwrap_or(false)
  }

  fn markdown_files(&self) -> Vec<RelPath> {
    let mut found = Vec::new();
    self.walk(&self.root, 0, &mut found);
    // 人格の憲法 (core/) を先頭にする。同じ名前が複数あるときに、core を優先して辿らせるため。
    // Put core/ first so that it wins when several files share a name.
    found.sort_by_key(|p| (!p.as_str().starts_with("core/"), p.as_str().to_string()));
    found
  }

  fn create(&self, path: &RelPath, body: &str) -> Result<(), StoreError> {
    Self::check_size(path, body)?;
    let target = self.new_file_path(path)?;
    // create_new は、同じ名前のものがあれば (切れたシンボリックリンクでも) 失敗する。リンクを辿って書くことはない。
    // create_new fails when anything has that name, a dangling symlink included; it never writes through a link.
    let mut file = fs::OpenOptions::new()
      .write(true)
      .create_new(true)
      .open(&target)
      .map_err(|e| match e.kind() {
        ErrorKind::AlreadyExists => StoreError::AlreadyExists(path.to_string()),
        _ => StoreError::Io(format!("{path}: {e}")),
      })?;
    file.write_all(body.as_bytes()).map_err(|e| {
      let _ = fs::remove_file(&target);
      StoreError::Io(format!("{path}: {e}"))
    })
  }

  fn replace(&self, path: &RelPath, body: &str) -> Result<(), StoreError> {
    Self::check_size(path, body)?;
    let real = self.real_path(path)?;
    // 書き込みはリンクを辿らない (new_file_path の説明を参照)。ファイル自身がリンクでも、途中のフォルダがリンクでも拒否する。
    // Writes never follow links (see new_file_path): refuse when the file itself or any folder on the way is one.
    if real != self.root.join(path.as_str()) {
      return Err(StoreError::ThroughSymlink(path.to_string()));
    }
    let meta = fs::metadata(&real).map_err(|e| StoreError::Io(format!("{path}: {e}")))?;
    if !meta.is_file() {
      return Err(StoreError::NotFound(path.to_string()));
    }
    // 同じフォルダの一時ファイルに書いてから名前を付け替える。途中で止まっても、半分だけ書かれたファイルは残らない。
    // 一時ファイルは隠しファイルなので、読み出しの対象にならない。一時ファイルは create_new で作る。同じ名前のものが
    // 先に置かれていても (シンボリックリンクでも)、それを辿って書くことはない。権限は、元のファイルのものを引き継ぐ。
    // Write a temp file in the same folder, then rename over the target, so a crash never leaves a half-written
    // file. The temp file is hidden, so it is never served. It is opened with create_new, so a file or symlink
    // planted under that name is never written through. It inherits the permissions of the original.
    let file_name = real
      .file_name()
      .and_then(|n| n.to_str())
      .ok_or_else(|| StoreError::BadPath(path.to_string()))?;
    let io = |e: std::io::Error| StoreError::Io(format!("{path}: {e}"));
    let mut opened = None;
    for attempt in 0..TEMP_FILE_ATTEMPTS {
      let temp = real.with_file_name(format!(".{file_name}.tmp-{}-{attempt}", std::process::id()));
      match fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temp)
      {
        Ok(file) => {
          opened = Some((file, temp));
          break;
        }
        Err(e) if e.kind() == ErrorKind::AlreadyExists => continue,
        Err(e) => return Err(io(e)),
      }
    }
    let Some((mut file, temp)) = opened else {
      return Err(StoreError::Io(format!(
        "{path}: 一時ファイルを作れなかった (同じ名前のものが既にある)"
      )));
    };
    let written = file
      .set_permissions(meta.permissions())
      .and_then(|()| file.write_all(body.as_bytes()))
      .and_then(|()| file.sync_all())
      .and_then(|()| fs::rename(&temp, &real));
    written.map_err(|e| {
      let _ = fs::remove_file(&temp);
      io(e)
    })
  }

  fn lock(&self) -> Result<StoreLock, StoreError> {
    // ルートのフォルダそのものに、勧告ロック (flock) を掛ける。ロック用のファイルを vault の中に作らずに済む。
    // 同じルートを開いたプロセスどうしが、書き込みを 1 つずつ順に行う。
    // An advisory lock (flock) on the root folder itself, so no lock file is created inside the vault.
    // Processes that opened the same root take turns writing.
    let io = |e: std::io::Error| StoreError::Io(format!("保存先を独り占めできなかった: {e}"));
    let file = fs::File::open(&self.root).map_err(io)?;
    file.lock().map_err(io)?;
    Ok(StoreLock { _file: Some(file) })
  }

  fn undo_create(&self, path: &RelPath) {
    if let Ok(target) = self.new_file_path(path) {
      let _ = fs::remove_file(target);
    }
  }

  fn notes(&self) -> Option<&Notes> {
    self.notes.as_ref()
  }

  fn drafts(&self) -> Option<&Drafts> {
    self.drafts.as_ref()
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  #[test]
  fn parse_accepts_plain_relative_markdown() {
    assert_eq!(
      RelPath::parse("core/self-model.md").unwrap().as_str(),
      "core/self-model.md"
    );
    assert_eq!(
      RelPath::parse("./core//MEMORY.md").unwrap().as_str(),
      "core/MEMORY.md"
    );
  }

  #[test]
  fn parse_rejects_escapes_and_non_markdown() {
    for bad in [
      "",
      "/etc/passwd",
      "../x.md",
      "core/../../x.md",
      "core\\x.md",
      "core/x.txt",
      ".git/config.md",
      "core/.hidden.md",
    ] {
      assert!(RelPath::parse(bad).is_err(), "should reject {bad:?}");
    }
  }

  #[test]
  fn resolve_follows_links_relative_to_the_file() {
    let from = RelPath::parse("obsidian/MEMORY.md").unwrap();
    assert_eq!(
      RelPath::resolve(from.dir(), "../core/MEMORY.md")
        .unwrap()
        .as_str(),
      "core/MEMORY.md"
    );
    assert_eq!(
      RelPath::resolve(from.dir(), "index/project.md")
        .unwrap()
        .as_str(),
      "obsidian/index/project.md"
    );
    assert!(RelPath::resolve(from.dir(), "../../outside.md").is_err());
  }

  #[test]
  fn dir_of_top_level_file_is_empty() {
    assert_eq!(RelPath::parse("MEMORY.md").unwrap().dir(), "");
  }
}
