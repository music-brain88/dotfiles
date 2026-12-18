//! 下書きの置き場。起動の引数で渡したフォルダに、新しいファイルを 1 つ作るだけで、既に在るファイルは変えない。
//! ファイルの名前 (`Draft-YYYYMMDD-<題名>.md`) と frontmatter は、ここが決める。呼び出し側が渡すのは、
//! 題名・本文・元にしたノートの名前の並びだけである。
//! The drafts folder. A draft is one new file in the folder given at startup; no existing file is ever changed.
//! The file name (`Draft-YYYYMMDD-<title>.md`) and the frontmatter are decided here; the caller supplies only the
//! title, the body and the names of the source notes.

use std::fmt;
use std::fs::{self, File, OpenOptions};
use std::io::{ErrorKind, Write as _};
use std::os::unix::fs::MetadataExt;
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

/// 見えない文字と、文字の向きを変える文字か。名前の見た目を偽れるので、題名と元のノートの名前に使わせない。
/// `char::is_control` は、これらを含まない (Unicode の書式文字 Cf であって、制御文字 Cc でないため)。
/// Whether `c` is invisible or changes text direction. Such characters can disguise a name, so titles and source
/// names refuse them. `char::is_control` misses them: they are format characters (Cf), not controls (Cc).
fn is_invisible(c: char) -> bool {
  matches!(
    c,
    '\u{061c}'
      | '\u{180e}'
      | '\u{200b}'..='\u{200f}'
      | '\u{202a}'..='\u{202e}'
      | '\u{2060}'..='\u{206f}'
      | '\u{feff}'
      | '\u{fff9}'..='\u{fffb}'
  )
}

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

/// 下書きを置けなかったときの理由と、作ったのに後始末で消せずに置き場に残ったファイルの名前。残ったファイルは、
/// 呼び出しの記録の 1 行の中に出す (記録は、呼び出し 1 回につき 1 行である)。
/// Why a draft was not placed, and the file this call made but could not remove in its cleanup. A left file goes
/// into the one log line of the call (the log keeps one line per call).
#[derive(Debug, PartialEq, Eq)]
pub struct Refused {
  pub error: DraftError,
  /// 作ったが、消せずに残ったファイルの名前。 / The name of the file made and left behind.
  pub left: Option<String>,
}

impl From<DraftError> for Refused {
  fn from(error: DraftError) -> Refused {
    Refused { error, left: None }
  }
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
    .find(|&c| c.is_control() || FORBIDDEN_IN_TITLE.contains(&c) || is_invisible(c))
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
    .any(|c| c.is_control() || matches!(c, '[' | ']' | '|' | '"' | '\\') || is_invisible(c))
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
/// 作った後に拒否して、後始末で消せなかったときは、そのファイルの名前を `Refused::left` で返す。
/// When it refuses after making a file and the cleanup cannot remove it, `Refused::left` names that file.
pub fn place(drafts: &Drafts, today: &str, draft: &NewDraft) -> Result<String, Refused> {
  let stem = stem_of(today, draft.title)?;
  check_body(draft.body)?;
  if draft.sources.len() > MAX_SOURCES {
    return Err(DraftError::Input(format!("sources は {MAX_SOURCES} 件まで。")).into());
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
    return Err(DraftError::DailyLimit.into());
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
      Err(e) => return Err(io(e).into()),
    };
    // 作ったファイルの dev と inode を読めなければ、消す相手を確かめられないので、消さずに残す。
    // Without the made file's dev and inode, the removal cannot be checked, so the file is left in place.
    let made = match file.metadata() {
      Ok(made) => made,
      Err(e) => {
        return Err(Refused {
          error: io(e),
          left: Some(file_name),
        })
      }
    };
    // 確かめてから作るまでの間に、置き場がシンボリックリンクに替えられていたら、作ったものを消して拒否する。
    // If the folder was swapped for a symlink between the check and the creation, remove what was made and refuse.
    if fs::canonicalize(&target).ok().as_deref() != Some(target.as_path()) {
      return Err(refuse_made(
        drafts,
        &target,
        &made,
        &file_name,
        DraftError::ThroughSymlink,
      ));
    }
    return match file
      .write_all(content.as_bytes())
      .and_then(|()| file.sync_all())
    {
      Ok(()) => Ok(file_name),
      Err(e) => Err(refuse_made(drafts, &target, &made, &file_name, io(e))),
    };
  }
  Err(DraftError::DailyLimit.into())
}

/// 作った後に拒否するときの返事。作ったファイルを消し、消せなかったときは、その名前を `left` に入れる。
/// 呼ぶ間、作ったファイルを開いたままにしておく。開いている間は、その inode の番号が別のファイルに使い回されない。
/// The refusal after a file was made: the file is removed, and when it cannot be, its name goes into `left`.
/// Callers keep the made file open meanwhile, so its inode number cannot be handed to another file.
fn refuse_made(
  drafts: &Drafts,
  target: &Path,
  made: &fs::Metadata,
  file_name: &str,
  error: DraftError,
) -> Refused {
  Refused {
    error,
    left: (!remove_own(drafts, target, made)).then(|| file_name.to_string()),
  }
}

/// 作ったファイルを消す。置き場がまだ実体のフォルダで、消す相手が作ったファイル (同じ dev と inode) のときだけ
/// 消し、消せたかを返す。フォルダのハンドルからの相対で消す形 (unlinkat) は標準ライブラリだけでは書けないので、
/// 確かめてから消すまでの間の競合は残る。その間にフォルダを替えられるのは、vault を直接書ける者だけである。
/// Removes the file this call made, only while the drafts folder is still the real folder and the name still
/// points at the made file (same dev and inode); returns whether it was removed. Removing relative to a held
/// directory handle (unlinkat) needs more than the standard library, so a race between the check and the removal
/// remains; only someone who can write the vault directly can swap the folder in between.
fn remove_own(drafts: &Drafts, target: &Path, made: &fs::Metadata) -> bool {
  if drafts.checked_dir().is_err() {
    return false;
  }
  match fs::symlink_metadata(target) {
    Ok(now) if now.is_file() && now.dev() == made.dev() && now.ino() == made.ino() => {
      fs::remove_file(target).is_ok()
    }
    _ => false,
  }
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

  #[test]
  fn invisible_and_direction_characters_are_refused_in_titles_and_sources() {
    for c in [
      '\u{061c}', '\u{180e}', '\u{200b}', '\u{200f}', '\u{202a}', '\u{202e}', '\u{2060}',
      '\u{2061}', '\u{2064}', '\u{2066}', '\u{206f}', '\u{feff}', '\u{fff9}', '\u{fffb}',
    ] {
      assert!(check_title(&format!("題{c}名")).is_err(), "{c:?}");
      assert!(source_link(&format!("ノート{c}名")).is_err(), "{c:?}");
    }
    assert!(check_title("日本語の 題名").is_ok());
    assert!(source_link("[[日本語の ノート]]").is_ok());
  }

  #[test]
  fn the_cleanup_removes_only_the_file_it_made_inside_the_real_folder() {
    let base =
      std::env::temp_dir().join(format!("claudia-memory-draft-unit-{}", std::process::id()));
    let _ = fs::remove_dir_all(&base);
    fs::create_dir_all(base.join("drafts")).unwrap();
    fs::create_dir_all(base.join("elsewhere")).unwrap();
    let drafts = Drafts::new(&base.join("drafts")).unwrap();
    let target = drafts.dir().join("Draft-20261218-a.md");
    fs::write(&target, "").unwrap();
    let made = fs::metadata(&target).unwrap();

    // 名前が別のファイルに替わっていれば、消さない。作ったファイルは消さずに別の名前へ移し、生かしておく。
    // 消すと、ファイルシステムによっては (ext4 など) その inode の番号がすぐ次のファイルに使い回され、別のファイルが
    // 作ったファイルと同じ dev と inode を持つ。本番の後始末は、作ったファイルを開いたまま確かめるので、こうはならない。
    // A name now pointing at another file is kept. The made file is moved aside, not removed: once removed, some
    // filesystems (ext4, for one) hand its inode number straight to the next file, which then carries the made
    // file's dev and inode. The real cleanup checks while the made file is still open, so it never sees this.
    fs::rename(&target, drafts.dir().join("Draft-20261218-a-moved.md")).unwrap();
    fs::write(&target, "OTHER").unwrap();
    assert!(!remove_own(&drafts, &target, &made));
    assert_eq!(fs::read_to_string(&target).unwrap(), "OTHER");

    // 置き場がリンクに替わっていれば、リンクの先の同じ名前のファイルを消さない
    // With the folder swapped for a link, the file of the same name behind the link is kept
    let made = fs::metadata(&target).unwrap();
    fs::rename(drafts.dir(), base.join("moved")).unwrap();
    fs::write(base.join("elsewhere/Draft-20261218-a.md"), "OUTSIDE").unwrap();
    std::os::unix::fs::symlink(base.join("elsewhere"), drafts.dir()).unwrap();
    assert!(!remove_own(&drafts, &target, &made));
    assert_eq!(
      fs::read_to_string(base.join("elsewhere/Draft-20261218-a.md")).unwrap(),
      "OUTSIDE"
    );

    // 実体のフォルダで、作ったファイルのままなら消す / In the real folder, the made file is removed
    fs::remove_file(drafts.dir()).unwrap();
    fs::rename(base.join("moved"), drafts.dir()).unwrap();
    assert!(remove_own(&drafts, &target, &made));
    assert!(!target.exists());
    fs::remove_dir_all(&base).unwrap();
  }

  #[test]
  fn a_refusal_names_the_file_its_cleanup_had_to_leave() {
    let base =
      std::env::temp_dir().join(format!("claudia-memory-draft-left-{}", std::process::id()));
    let _ = fs::remove_dir_all(&base);
    fs::create_dir_all(base.join("drafts")).unwrap();
    let drafts = Drafts::new(&base.join("drafts")).unwrap();
    let name = "Draft-20261218-a.md";
    let target = drafts.dir().join(name);
    let file = File::create_new(&target).unwrap();
    let made = file.metadata().unwrap();

    // 置き場がリンクに替わっていれば、消さずに、残ったファイルの名前を返す
    // With the folder swapped for a link, nothing is removed and the left file is named
    fs::rename(drafts.dir(), base.join("moved")).unwrap();
    std::os::unix::fs::symlink(base.join("moved"), drafts.dir()).unwrap();
    assert_eq!(
      refuse_made(&drafts, &target, &made, name, DraftError::ThroughSymlink),
      Refused {
        error: DraftError::ThroughSymlink,
        left: Some(name.to_string()),
      }
    );
    assert!(base.join("moved").join(name).exists());

    // 実体のフォルダに戻れば、消して、残ったものは無い / Back in the real folder, it is removed and nothing is left
    fs::remove_file(drafts.dir()).unwrap();
    fs::rename(base.join("moved"), drafts.dir()).unwrap();
    assert_eq!(
      refuse_made(&drafts, &target, &made, name, DraftError::ThroughSymlink),
      DraftError::ThroughSymlink.into()
    );
    assert!(!target.exists());
    drop(file);
    fs::remove_dir_all(&base).unwrap();
  }
}
