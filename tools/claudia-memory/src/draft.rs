//! 下書きの置き場。起動の引数で渡したフォルダに、新しいファイルを 1 つ作るだけで、既に在るファイルは変えない。
//! ファイルの名前 (`Draft-YYYYMMDD-<題名>.md`) と frontmatter は、ここが決める。呼び出し側が渡すのは、
//! 題名・本文・元にしたノートの名前の並びだけである。
//! The drafts folder. A draft is one new file in the folder given at startup; no existing file is ever changed.
//! The file name (`Draft-YYYYMMDD-<title>.md`) and the frontmatter are decided here; the caller supplies only the
//! title, the body and the names of the source notes.

use std::fmt;
use std::fs::{self, File, OpenOptions};
use std::io::{ErrorKind, Write as _};
use std::path::{Path, PathBuf};

/// 本文の大きさの上限。蒸留の下書きは数 KB なので、十分に余裕がある。
/// The cap on the body. A distillation draft is a few KB, so this leaves ample room.
pub const MAX_BODY_BYTES: usize = 64 * 1024;

/// 1 日に置ける下書きの件数の上限。置き場に在る、その日の `Draft-YYYYMMDD-` で始まるファイルを数えて決める。
/// プロセスの中で数えないのは、起動し直すと数が戻るためである。
/// The cap on drafts per day, counted from the files in the folder whose names start with that day's
/// `Draft-YYYYMMDD-`; an in-process count would reset on restart.
pub const MAX_PER_DAY: usize = 20;

/// 題名の長さの上限 (文字数)。 / The cap on the title, in characters.
pub const MAX_TITLE_CHARS: usize = 60;

/// 題名の長さの上限 (バイト数)。ファイルの名前は 255 バイトまでなので、`Draft-YYYYMMDD-`・番号・`.md` を足しても
/// 収まるようにする。 / The cap on the title in bytes, so the file name stays within 255 bytes with the
/// `Draft-YYYYMMDD-` prefix, a number and `.md` added.
const MAX_TITLE_BYTES: usize = 180;

/// 元にしたノートの件数の上限と、1 つの名前の長さの上限。 / The caps on the number of sources and on each name.
pub const MAX_SOURCES: usize = 20;
const MAX_SOURCE_CHARS: usize = 200;

const PREFIX: &str = "Draft-";

/// 題名に使えない文字。パスの区切りのほかに、Obsidian のリンクを壊す文字と、Windows のファイルの名前に使えない
/// 文字も拒否する。vault を別の OS の端末と同期しても、名前が化けたり、リンクが切れたりしないようにするためである。
/// Characters refused in a title: path separators, plus characters that break Obsidian links and characters
/// Windows refuses in file names, so the vault syncs to other systems without mangled names or broken links.
const FORBIDDEN_IN_TITLE: &[char] = &[
  '/', '\\', ':', '*', '?', '"', '<', '>', '|', '[', ']', '#', '^',
];

/// 幅の無い文字と、文字の向きを変える文字。名前の見た目を偽れるので、題名と元のノートの名前に使わせない。
/// Zero-width and direction-changing characters. They can disguise a name, so titles and source names refuse them.
const INVISIBLE: &[char] = &[
  '\u{200b}', '\u{200c}', '\u{200d}', '\u{200e}', '\u{200f}', '\u{202a}', '\u{202b}', '\u{202c}',
  '\u{202d}', '\u{202e}', '\u{2066}', '\u{2067}', '\u{2068}', '\u{2069}', '\u{feff}',
];

/// 下書きの置き場。 / The drafts folder.
#[derive(Debug, Clone)]
pub struct Drafts {
  dir: PathBuf,
}

/// 置く下書き。 / A draft to place.
#[derive(Debug)]
pub struct NewDraft<'a> {
  pub title: &'a str,
  pub body: &'a str,
  pub sources: Vec<&'a str>,
}

#[derive(Debug, PartialEq, Eq)]
pub enum DraftError {
  /// 渡された値が受け付けられない。 / A supplied value is not acceptable.
  Input(String),
  /// 本文が大きすぎる。 / The body is too large.
  TooLarge(usize),
  /// その日の件数の上限に達した。 / The daily cap is reached.
  DailyLimit,
  /// 置き場が無い。 / The folder is missing.
  NoFolder,
  /// 置き場がシンボリックリンクを通る。 / The folder is reached through a symlink.
  ThroughSymlink,
  /// 書けなかった。パスは入れない (返事に、サーバーの中のパスを出さないため)。
  /// Could not write. No path is included, so replies never show paths on the server.
  Io(String),
}

impl DraftError {
  /// 呼び出しの記録に出す、拒否の種類。 / The kind of refusal, for the call log.
  pub fn kind(&self) -> &'static str {
    match self {
      DraftError::Input(_) => "input",
      DraftError::TooLarge(_) => "too-large",
      DraftError::DailyLimit => "daily-limit",
      DraftError::NoFolder => "no-folder",
      DraftError::ThroughSymlink => "symlink",
      DraftError::Io(_) => "io",
    }
  }
}

impl fmt::Display for DraftError {
  fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
    match self {
      DraftError::Input(m) => f.write_str(m),
      DraftError::TooLarge(n) => write!(
        f,
        "本文が大きすぎる ({n} バイト)。{} KiB まで。",
        MAX_BODY_BYTES / 1024
      ),
      DraftError::DailyLimit => write!(
        f,
        "今日の下書きは、もう {MAX_PER_DAY} 件ある。1 日に置けるのは {MAX_PER_DAY} 件まで。"
      ),
      DraftError::NoFolder => f.write_str("下書きの置き場が無い。"),
      DraftError::ThroughSymlink => {
        f.write_str("下書きの置き場がシンボリックリンクを通る。リンクの先には書かない。")
      }
      DraftError::Io(m) => write!(f, "書けなかった: {m}"),
    }
  }
}

fn io(e: std::io::Error) -> DraftError {
  DraftError::Io(e.to_string())
}

impl Drafts {
  pub fn new(dir: &Path) -> Result<Drafts, String> {
    // 置き場の親のフォルダは、起動の時点で在れば実体のパスに直す (vault の手前のシンボリックリンクは、運用の設定と
    // して受け入れる)。置き場自身の名前は辿らない。置き場自身がシンボリックリンクなら、置くたびに拒否する。
    // 置くたびに、置き場の実体のパスがこれと同じかを確かめる (checked_dir)。
    // The parent folder is resolved to its real path if it exists at startup (a symlink above the vault is accepted
    // as part of the setup). The folder's own name is never followed: if the folder itself is a symlink, every
    // placement is refused. Every placement checks that the folder's real path still matches (checked_dir).
    let absolute = std::path::absolute(dir)
      .map_err(|e| format!("--drafts-dir を絶対パスにできない: {}: {e}", dir.display()))?;
    let dir = match (absolute.parent(), absolute.file_name()) {
      (Some(parent), Some(name)) => fs::canonicalize(parent)
        .map(|parent| parent.join(name))
        .unwrap_or(absolute),
      _ => absolute,
    };
    Ok(Drafts { dir })
  }

  pub fn dir(&self) -> &Path {
    &self.dir
  }

  /// いま置けるか (置き場が在り、シンボリックリンクを通らないか)。起動の記録に使う。
  /// Whether drafts can be placed now (the folder exists and is not reached through a symlink), for the startup log.
  pub fn is_usable(&self) -> bool {
    self.checked_dir().is_ok()
  }

  /// 置き場のパス。置き場自身か途中のフォルダがシンボリックリンクなら、拒否する。
  /// The folder's path; refused when the folder itself or any folder on the way is a symlink.
  fn checked_dir(&self) -> Result<&Path, DraftError> {
    let meta = fs::symlink_metadata(&self.dir).map_err(|_| DraftError::NoFolder)?;
    if meta.file_type().is_symlink() {
      return Err(DraftError::ThroughSymlink);
    }
    if !meta.is_dir() {
      return Err(DraftError::NoFolder);
    }
    match fs::canonicalize(&self.dir) {
      Ok(real) if real == self.dir => Ok(&self.dir),
      Ok(_) => Err(DraftError::ThroughSymlink),
      Err(_) => Err(DraftError::NoFolder),
    }
  }
}

/// `YYYY-MM-DD` を `YYYYMMDD` にする。形が違えば None。 / `YYYY-MM-DD` as `YYYYMMDD`; None for any other shape.
fn compact_date(today: &str) -> Option<String> {
  let shaped = today.len() == 10
    && today.bytes().enumerate().all(|(i, b)| {
      if i == 4 || i == 7 {
        b == b'-'
      } else {
        b.is_ascii_digit()
      }
    });
  shaped.then(|| today.replace('-', ""))
}

fn check_title(title: &str) -> Result<(), DraftError> {
  let refuse = |m: String| Err(DraftError::Input(m));
  if title.is_empty() {
    return refuse("title が空である。".into());
  }
  if title.chars().count() > MAX_TITLE_CHARS || title.len() > MAX_TITLE_BYTES {
    return refuse(format!("title は {MAX_TITLE_CHARS} 文字まで。"));
  }
  if title.starts_with('.') || title.ends_with('.') {
    return refuse("title を . で始めたり、. で終えたりできない。".into());
  }
  if let Some(c) = title
    .chars()
    .find(|c| c.is_control() || FORBIDDEN_IN_TITLE.contains(c) || INVISIBLE.contains(c))
  {
    return refuse(format!(
      "title に使えない文字がある: {c:?}。使えないのは、制御文字と、{} である。",
      FORBIDDEN_IN_TITLE.iter().collect::<String>()
    ));
  }
  Ok(())
}

/// 題名を検査して、置くファイルの名前のうち、番号と `.md` を除いた部分 (`Draft-YYYYMMDD-<題名>`) を返す。
/// 題名の前後の空白は外す。
/// Checks the title and returns the file name without its number and `.md` (`Draft-YYYYMMDD-<title>`).
/// Surrounding spaces are trimmed from the title.
pub fn stem_of(today: &str, title: &str) -> Result<String, DraftError> {
  let date =
    compact_date(today).ok_or_else(|| DraftError::Io(format!("今日の日付を読めない: {today}")))?;
  let title = title.trim();
  check_title(title)?;
  Ok(format!("{PREFIX}{date}-{title}"))
}

fn check_body(body: &str) -> Result<(), DraftError> {
  if body.len() > MAX_BODY_BYTES {
    return Err(DraftError::TooLarge(body.len()));
  }
  if body.contains('\0') {
    return Err(DraftError::Input("body に NUL がある。".into()));
  }
  let first = body
    .trim_start_matches('\u{feff}')
    .lines()
    .find(|line| !line.trim().is_empty());
  if first.map(str::trim_end) == Some("---") {
    return Err(DraftError::Input(
      "body に frontmatter を書かない (サーバーが付ける)。先頭の --- を外すこと。".into(),
    ));
  }
  Ok(())
}

/// 元にしたノートの名前を、frontmatter に書く wikilink (`"[[名前]]"`) にする。`[[ ]]` は付いていても外す。
/// A source note's name as the wikilink written into the frontmatter (`"[[name]]"`); any `[[ ]]` is stripped first.
fn source_link(raw: &str) -> Result<String, DraftError> {
  let trimmed = raw.trim();
  let name = trimmed
    .strip_prefix("[[")
    .and_then(|s| s.strip_suffix("]]"))
    .unwrap_or(trimmed)
    .trim();
  if name.is_empty() {
    return Err(DraftError::Input("sources に空の名前がある。".into()));
  }
  if name.chars().count() > MAX_SOURCE_CHARS {
    return Err(DraftError::Input(format!(
      "sources の名前は {MAX_SOURCE_CHARS} 文字まで。"
    )));
  }
  if name
    .chars()
    .any(|c| c.is_control() || matches!(c, '[' | ']' | '|' | '"' | '\\') || INVISIBLE.contains(&c))
  {
    return Err(DraftError::Input(format!(
      "sources の名前に使えない文字がある: {name:?}。使えないのは、制御文字と、[ ] | \" \\ である。"
    )));
  }
  Ok(format!("\"[[{name}]]\""))
}

fn render(today: &str, sources: &[String], body: &str) -> String {
  let mut out = format!("---\ntype: draft\ndate: {today}\ncreated: {today}\norigin: remote\n");
  if sources.is_empty() {
    out.push_str("sources: []\n");
  } else {
    out.push_str("sources:\n");
    for source in sources {
      out.push_str(&format!("  - {source}\n"));
    }
  }
  out.push_str("promoted_to:\n---\n\n");
  out.push_str(body);
  if !body.ends_with('\n') {
    out.push('\n');
  }
  out
}

/// 下書きを 1 件置き、置いたファイルの名前を返す。同じ名前が在れば、上書きせずに番号を足す (`-2`、`-3`、…)。
/// 作るときはリンクを辿らない (`create_new` は、同じ名前のものが在れば、切れたシンボリックリンクでも失敗する)。
/// Places one draft and returns the file name. A taken name is never overwritten; a number is added (`-2`, `-3`,
/// ...). Creation never follows a link: `create_new` fails on any existing name, a dangling symlink included.
pub fn place(drafts: &Drafts, today: &str, draft: &NewDraft) -> Result<String, DraftError> {
  let stem = stem_of(today, draft.title)?;
  check_body(draft.body)?;
  if draft.sources.len() > MAX_SOURCES {
    return Err(DraftError::Input(format!(
      "sources は {MAX_SOURCES} 件まで。"
    )));
  }
  let sources = draft
    .sources
    .iter()
    .map(|s| source_link(s))
    .collect::<Result<Vec<_>, _>>()?;
  let content = render(today, &sources, draft.body);

  let dir = drafts.checked_dir()?;
  // 置き場を独り占めする。数えてから作るまでの間に、別のプロセスの下書きが挟まって、上限を超えないようにする。
  // Hold the folder, so another process cannot place a draft between the count and the creation.
  let lock = File::open(dir).map_err(io)?;
  lock.lock().map_err(io)?;
  let day_prefix = &stem[..PREFIX.len() + "YYYYMMDD-".len()];
  let placed_today = fs::read_dir(dir)
    .map_err(io)?
    .flatten()
    .filter(|e| {
      e.file_name()
        .to_str()
        .is_some_and(|n| n.starts_with(day_prefix))
    })
    .count();
  if placed_today >= MAX_PER_DAY {
    return Err(DraftError::DailyLimit);
  }
  for n in 1..=MAX_PER_DAY + 1 {
    let file_name = match n {
      1 => format!("{stem}.md"),
      n => format!("{stem}-{n}.md"),
    };
    let target = dir.join(&file_name);
    let mut file = match OpenOptions::new()
      .write(true)
      .create_new(true)
      .open(&target)
    {
      Ok(file) => file,
      Err(e) if e.kind() == ErrorKind::AlreadyExists => continue,
      Err(e) => return Err(io(e)),
    };
    // 確かめてから作るまでの間に、置き場がシンボリックリンクに替えられていたら、作ったものを消して拒否する。
    // If the folder was swapped for a symlink between the check and the creation, remove what was made and refuse.
    if fs::canonicalize(&target).ok().as_deref() != Some(target.as_path()) {
      let _ = fs::remove_file(&target);
      return Err(DraftError::ThroughSymlink);
    }
    return file
      .write_all(content.as_bytes())
      .and_then(|()| file.sync_all())
      .map(|()| file_name)
      .map_err(|e| {
        let _ = fs::remove_file(&target);
        io(e)
      });
  }
  Err(DraftError::DailyLimit)
}

#[cfg(test)]
mod tests {
  use super::*;

  #[test]
  fn the_file_name_carries_the_date_and_the_title() {
    assert_eq!(
      stem_of("2026-12-18", "  蒸留の下書き 1  ").unwrap(),
      "Draft-20261218-蒸留の下書き 1"
    );
    assert!(stem_of("2026-12-1", "x").is_err());
    assert!(stem_of("2026/12/18", "x").is_err());
  }

  #[test]
  fn titles_that_could_leave_the_folder_or_break_links_are_refused() {
    for bad in [
      "",
      "   ",
      "../x",
      "a/b",
      "a\\b",
      "a\0b",
      "a\nb",
      "a\rb",
      "a\tb",
      ".hidden",
      "end.",
      "..",
      "a:b",
      "a|b",
      "[[x]]",
      "a#b",
      "a^b",
      "a\u{202e}b",
      "a\u{200b}b",
    ] {
      assert!(stem_of("2026-12-18", bad).is_err(), "{bad:?}");
    }
    assert!(stem_of("2026-12-18", &"字".repeat(MAX_TITLE_CHARS)).is_ok());
    assert!(stem_of("2026-12-18", &"字".repeat(MAX_TITLE_CHARS + 1)).is_err());
    // 4 バイトの文字は、文字数より先にバイト数の上限に当たる / 4-byte characters hit the byte cap first
    assert!(stem_of("2026-12-18", &"😀".repeat(MAX_TITLE_CHARS)).is_err());
  }

  #[test]
  fn the_server_writes_the_frontmatter_and_sources_become_wikilinks() {
    let sources = vec![
      source_link("ClaudeCodeSession-20261218-Example").unwrap(),
      source_link("[[LiteratureNote-Example]]").unwrap(),
    ];
    assert_eq!(
      render("2026-12-18", &sources, "本文"),
      "---\ntype: draft\ndate: 2026-12-18\ncreated: 2026-12-18\norigin: remote\nsources:\n  - \"[[ClaudeCodeSession-20261218-Example]]\"\n  - \"[[LiteratureNote-Example]]\"\npromoted_to:\n---\n\n本文\n"
    );
    assert!(render("2026-12-18", &[], "x\n").contains("sources: []\n"));
    for bad in ["", "[[]]", "a\"b", "a]]b", "a\nb", "a|b"] {
      assert!(source_link(bad).is_err(), "{bad:?}");
    }
  }

  #[test]
  fn a_body_may_not_bring_its_own_frontmatter() {
    assert!(check_body("---\ntype: x\n---\n本文").is_err());
    assert!(check_body("\n  \n---\n").is_err());
    assert!(check_body("\u{feff}---\n").is_err());
    assert!(check_body("本文\n\n---\n\n続き").is_ok());
    assert_eq!(
      check_body(&"a".repeat(MAX_BODY_BYTES + 1)),
      Err(DraftError::TooLarge(MAX_BODY_BYTES + 1))
    );
  }
}
