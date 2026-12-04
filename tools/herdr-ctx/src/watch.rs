//! 常駐のループ。スレッドを 2 本持つ。主スレッドは agents.json を書き、閾値を下から上に跨いだ agent を
//! 1 回だけ知らせる。もう 1 本は別の周期でレビュー依頼を集めて reviews.json を書く。2 本は状態を共有せず、
//! 書くファイルも別なので、gh の遅さと失敗は agent の周期に届かない。
//! SIGTERM は既定の動作のままにする。書き込みは一時ファイル + rename なので、途中で落ちても
//! 読む側に書きかけのファイルは見えず、systemd は SIGTERM での終了を正常終了として扱う。
//! The resident loop, on two threads. The main one writes agents.json and notifies once per upward
//! threshold crossing; the other gathers review requests on its own period into reviews.json. They
//! share no state and write different files, so gh's slowness and failures never reach the agent
//! cycle.
//! SIGTERM keeps its default action. Writes go through a temp file and rename, so dying mid-way
//! never exposes a partial file, and systemd treats a SIGTERM exit as clean.

use crate::github::{fetch_reviews, GitHub};
use crate::herdr::{show_notification, Herdr};
use crate::keyring::{Keyring, KeyringState};
use crate::report::{collect_rows, kilo, window_drift, Role, Row};
use chrono::{DateTime, SecondsFormat, Utc};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::panic::{self, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::process;
use std::thread;
use std::time::Duration;

pub const DEFAULT_INTERVAL_SECS: u64 = 30;
pub const DEFAULT_REVIEWS_INTERVAL_SECS: u64 = 300;

const AGENTS_FILE: &str = "agents.json";
const STATE_FILE: &str = "notify_state.json";
const REVIEWS_FILE: &str = "reviews.json";

/// 所有者だけが読み書きできる権限。reviews.json は非公開のリポジトリの名前と PR の題を含みうるので、
/// 同じ機械の他のユーザーに読ませない。
/// Owner-only read and write. reviews.json may hold private repository names and PR titles, so
/// other users on the same machine must not read it.
const PRIVATE_MODE: u32 = 0o600;

/// pane の「今いる段」と、その段を知らせた session。段は、知らせ済みの閾値(トークン数)のうち今の
/// context のトークン数以下で最大のもの。pane id は場所しか示さないので、session_id で記録の持ち主を見分ける。
/// A pane's level and the session it was announced for. The level is the highest notified threshold
/// (in tokens) not above the current context tokens. A pane id only names a place, so session_id
/// tells whose record it is.
///
/// window_drift は、窓のずれ(Issue #868)をこの記録の間に知らせたか。段とは別の印にするのは、
/// 前の版が書いた記録(司令塔や worker の 50 など)が残っていても、ずれの通知を取りこぼさないため。
/// 鍵が無い記録は false として読み、false の間は書き出さないので、前の版もこのファイルを読める。
/// 段に届かないまま窓のずれだけを知らせた記録は、threshold を NO_LEVEL(0)にする。null にしないのは、
/// 前の版が threshold を整数としてしか読めないから。どの段も 0 より上なので、後で段を跨ぐと知らせる。
/// window_drift tells whether a window drift (Issue #868) was announced under this record. It is
/// separate from the level so that a record left by an earlier version (a 50 for a commander or a
/// worker) never swallows the drift notice. A missing key reads as false and false is not written,
/// so earlier versions can still read the file. A record that announced only a drift, below every
/// threshold, has threshold NO_LEVEL (0): not null, since earlier versions read it as an integer
/// only. Every threshold is above 0, so crossing one later still notifies.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Notified {
  pub threshold: u64,
  pub session_id: Option<String>,
  #[serde(default, skip_serializing_if = "std::ops::Not::not")]
  pub window_drift: bool,
}

/// 段を持たない記録の threshold。窓のずれだけを知らせた記録が使う。
/// The threshold of a record without a level, used by a record that announced only a drift.
pub const NO_LEVEL: u64 = 0;

pub type NotifyState = BTreeMap<String, Notified>;

/// メモリ上の記録と、最後にファイルへ保存できた記録。分けて持つと、保存の失敗中も通知を繰り返さず、
/// 次の周期で保存を再試行できる。
/// The in-memory record and the last one saved to disk. Keeping both means a failed save neither
/// repeats notifications nor loses the retry on the next cycle.
#[derive(Debug, Default)]
pub struct WatchState {
  current: NotifyState,
  saved: NotifyState,
}

impl WatchState {
  fn load(ctx_dir: &Path) -> Self {
    let state = load_state(ctx_dir);
    Self {
      current: state.clone(),
      saved: state,
    }
  }
}

/// 通知の閾値の決め方。引数なしの起動は役割ごとの既定を使い、`--thresholds` を明示した起動は、
/// 明示した値を全部の agent に使う(Issue #867)。
/// How notice thresholds are chosen. Without arguments each role gets its default; an explicit
/// `--thresholds` applies the given values to every agent (Issue #867).
#[derive(Debug, Clone, PartialEq)]
pub enum Thresholds {
  ByRole,
  Fixed(Vec<u64>),
}

impl Thresholds {
  fn for_role(&self, role: Role) -> &[u64] {
    match self {
      Self::ByRole => role.thresholds(),
      Self::Fixed(values) => values,
    }
  }
}

#[derive(Debug, Clone, PartialEq)]
pub struct WatchOptions {
  pub interval: Duration,
  pub thresholds: Thresholds,
  pub reviews_interval: Duration,
}

#[derive(Debug, PartialEq)]
pub struct Notice {
  pub pane_id: String,
  pub title: String,
  pub body: String,
}

#[derive(Serialize)]
struct AgentsFile<'a> {
  generated_at: String,
  agents: &'a [Row],
}

/// `--thresholds` の値で、割合の書き方とみなす上限。閾値はトークン数で書くので、100 以下の値は、
/// 前の版の割合の書き方(`50,60,80` など)を写したものとみなしてエラーにする。そのまま受けると、
/// 50 トークンで知らせる閾値になるからである(Issue #875)。
/// The largest `--thresholds` value taken for a percent. Thresholds are tokens, so a value of 100 or
/// less is read as a copy of the old percent form (`50,60,80`) and rejected; taken as is, it would
/// notify at 50 tokens (Issue #875).
const PERCENT_LIKE_MAX: u64 = 100;

pub fn parse_thresholds(text: &str) -> Result<Vec<u64>, String> {
  let mut thresholds = text
    .split(',')
    .map(|part| {
      let value = part
        .trim()
        .parse::<u64>()
        .map_err(|_| format!("閾値を整数で読めない: {part}"))?;
      if value <= PERCENT_LIKE_MAX {
        return Err(format!(
          "閾値はトークン数で書く。{PERCENT_LIKE_MAX} 以下の値は割合の書き方とみなす: {part}"
        ));
      }
      Ok(value)
    })
    .collect::<Result<Vec<u64>, String>>()?;
  thresholds.sort_unstable();
  thresholds.dedup();
  Ok(thresholds)
}

fn notice(row: &Row, tokens: u64, announce_drift: bool) -> Notice {
  let label = row.name.as_deref().unwrap_or(&row.pane_id);
  let place = row
    .cwd
    .as_deref()
    .and_then(|cwd| Path::new(cwd).file_name())
    .map_or_else(
      || "?".to_string(),
      |name| name.to_string_lossy().into_owned(),
    );
  let status = row.agent_status.as_deref().unwrap_or("?");
  // 窓のずれは、ふつうの段の通知と見分けが付くように題に書く
  // A window drift goes into the title so it reads apart from an ordinary level notice
  let title = if announce_drift {
    format!("{label} context {} tokens: 窓が 400k でない", kilo(tokens))
  } else {
    format!("{label} context {} tokens", kilo(tokens))
  };
  let body = if announce_drift {
    format!("{place} / {status} / --autocompact 400k が外れている")
  } else {
    format!("{place} / {status}")
  };
  Notice {
    pane_id: row.pane_id.clone(),
    title,
    body,
  }
}

/// 次の状態と、今回出す通知を決める。一度に複数の閾値を跨いでも通知は 1 回にする。
/// 段はトークン数で比べる(Issue #875)。下がったときは段を今のトークン数まで下げるだけで知らせない。記録を丸ごと消すと、上に跨いでいない
/// 下の閾値を次の周期で知らせてしまう。一覧に無い agent は next に写らないので、記録が消える。
/// Decides the next state and this tick's notices. Levels are in tokens (Issue #875). Crossing several
/// thresholds at once yields one notice. Going down only lowers the level silently: wiping the record would announce a lower
/// threshold that was never crossed upward. Agents absent from rows simply drop out of next.
///
/// session_id が変わった pane は、前の記録を無いものとして判定する。前の session が 800k で知らせた
/// pane で別の session が 620k から始まっても、新しい session の閾値を知らせるため。
/// A pane whose session_id changed is judged as if it had no record, so a new session starting at
/// 620k in a pane notified at 800k by an earlier session still gets its own notice.
///
/// 閾値は agent の役割(report::Role)ごとに選ぶ。記録の段は数のまま比べ、単位を換算しない。配備の
/// 前の版が書いた割合の記録(司令塔の 60 など)は、どのトークン数の段よりも小さい。このため、上に
/// 跨いでいない段は知らせず、段の上にいる agent には配備の直後に 1 回だけ重複の通知が出る。換算の
/// コードを残すより、重複の 1 回を許すほうが、失敗の向きが安全である(Issue #875)。
/// worker の窓のずれは、段に届いていなくても判定し、記録が続く間に 1 回だけ知らせる。
/// `--thresholds` を明示した起動では、境界が最小の閾値より下に来うるため。記録は、段にも境界にも
/// 届かなくなった周期に消え、その後もう一度境界を超えると、再び知らせる。窓のずれの題は、ずれを
/// 初めて知らせる通知だけに付け、その後に段を跨いだ通知はふつうの題にする。
/// Thresholds are picked per role (report::Role). Levels compare as plain numbers, with no unit
/// conversion. A percent record left by the version before the deploy (a commander's 60) is below
/// every token level, so no uncrossed level is announced, and an agent above a level gets one
/// duplicate notice right after the deploy. Allowing that one duplicate fails in a safer direction
/// than keeping conversion code around (Issue #875). A worker's window drift is judged even below
/// every threshold, since an explicit `--thresholds` can put the bound under the lowest one, and it
/// is announced once while the record lasts. The record goes once the tokens are below both every
/// threshold and the bound; passing the bound again then announces again. Only the first drift
/// notice carries the drift title; later level crossings get the ordinary one.
pub fn plan(
  prev: &NotifyState,
  rows: &[Row],
  thresholds: &Thresholds,
) -> (NotifyState, Vec<Notice>) {
  let mut next = NotifyState::new();
  let mut notices = Vec::new();
  for row in rows {
    // 別の session の値かもしれない行では判断しない。通知を出さず、記録も動かさない
    // A row that may hold another session's value decides nothing: no notice, no record change
    if row.session_match == Some(false) {
      if let Some(record) = prev.get(&row.pane_id) {
        next.insert(row.pane_id.clone(), record.clone());
      }
      continue;
    }
    let last = prev
      .get(&row.pane_id)
      .filter(|record| record.session_id == row.session_id);
    let Some(tokens) = row.ctx_tokens else {
      // /compact の直後などは値が null になる。トークン数を持たない古い sidecar も同じである。
      // 同じ session なら情報が無いだけなので記録は保つ
      // The tokens are null right after /compact and the like, and in an old sidecar without
      // them: within a session that is merely no information, so keep the record
      if let Some(record) = last {
        next.insert(row.pane_id.clone(), record.clone());
      }
      continue;
    };
    let role = Role::of(row.name.as_deref());
    let level = thresholds
      .for_role(role)
      .iter()
      .copied()
      .filter(|t| *t <= tokens)
      .max();
    let drift = window_drift(role, tokens);
    if level.is_none() && !drift {
      continue;
    }
    let drift_announced = last.is_some_and(|record| record.window_drift);
    next.insert(
      row.pane_id.clone(),
      Notified {
        threshold: level.unwrap_or(NO_LEVEL),
        session_id: row.session_id.clone(),
        window_drift: drift || drift_announced,
      },
    );
    let crossed = level.is_some_and(|level| last.is_none_or(|record| level > record.threshold));
    let first_drift = drift && !drift_announced;
    if crossed || first_drift {
      notices.push(notice(row, tokens, first_drift));
    }
  }
  (next, notices)
}

/// 同じディレクトリの一時ファイルに書いて置き換える。読む側に途中の状態を見せない。
/// 一時ファイルの名前は置き換え先の名前を含むので、2 本のスレッドが別のファイルを同時に書いてもぶつからない。
/// Writes to a temp file in the same directory, then replaces, so readers never see a partial file.
/// The temp name includes the target's name, so the two threads writing different files never clash.
fn write_atomic(path: &Path, content: &str) -> io::Result<()> {
  let tmp = temp_path(path);
  fs::write(&tmp, content)?;
  replace(&tmp, path)
}

/// write_atomic と同じく置き換えるが、一時ファイルを作る時点で所有者だけが読み書きできる権限にする。
/// 書いてから chmod すると、その間に他のユーザーが中身を読める。rename は一時ファイルの権限を持ち込むので、
/// 置き換える前のファイルが 0644 でも、置き換えた後は 0600 になる。
/// Replaces like write_atomic, but the temp file is owner-only from the moment it is created:
/// writing first and chmod-ing later would leave a window for other users to read it. rename
/// carries the temp file's mode over, so a 0644 destination becomes 0600 once replaced.
fn write_atomic_private(path: &Path, content: &str) -> io::Result<()> {
  let tmp = temp_path(path);
  // 前の周期が途中で落ちて残した一時ファイルは、別の権限を持つかもしれないので先に消す
  // A temp file left by a cycle that died mid-way may carry another mode, so remove it first
  match fs::remove_file(&tmp) {
    Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e),
    _ => {}
  }
  if let Err(e) = create_private(&tmp, content) {
    let _ = fs::remove_file(&tmp);
    return Err(e);
  }
  replace(&tmp, path)
}

/// create_new は既にあるパスを開かないので、権限は必ずここで作ったときの値になる。umask は作るときの権限を
/// 狭めることがあるので、開いた後にもう一度 0600 に揃える。
/// create_new never opens an existing path, so the mode is always the one set here. A umask can
/// narrow the mode at creation, so it is set to 0600 again once open.
fn create_private(tmp: &Path, content: &str) -> io::Result<()> {
  let mut file = OpenOptions::new()
    .write(true)
    .create_new(true)
    .mode(PRIVATE_MODE)
    .open(tmp)?;
  file.set_permissions(fs::Permissions::from_mode(PRIVATE_MODE))?;
  file.write_all(content.as_bytes())
}

fn temp_path(path: &Path) -> PathBuf {
  let mut tmp = path.as_os_str().to_owned();
  tmp.push(format!(".tmp.{}", process::id()));
  PathBuf::from(tmp)
}

fn replace(tmp: &Path, path: &Path) -> io::Result<()> {
  fs::rename(tmp, path).inspect_err(|_| {
    let _ = fs::remove_file(tmp);
  })
}

fn write_agents(ctx_dir: &Path, rows: &[Row], now: DateTime<Utc>) -> Result<(), String> {
  let file = AgentsFile {
    generated_at: now.to_rfc3339_opts(SecondsFormat::Secs, true),
    agents: rows,
  };
  let text = serde_json::to_string_pretty(&file).map_err(|e| format!("JSON を書けない: {e}"))?;
  fs::create_dir_all(ctx_dir).map_err(|e| format!("{} を作れない: {e}", ctx_dir.display()))?;
  write_atomic(&ctx_dir.join(AGENTS_FILE), &(text + "\n"))
    .map_err(|e| format!("{AGENTS_FILE} を書けない: {e}"))
}

fn load_state(ctx_dir: &Path) -> NotifyState {
  let path = ctx_dir.join(STATE_FILE);
  let Ok(text) = fs::read_to_string(&path) else {
    return NotifyState::new();
  };
  serde_json::from_str(&text).unwrap_or_else(|e| {
    eprintln!("herdr-ctx: {STATE_FILE} を読めないので空から始める: {e}");
    NotifyState::new()
  })
}

fn save_state(ctx_dir: &Path, state: &NotifyState) -> Result<(), String> {
  let text = serde_json::to_string(state).map_err(|e| format!("JSON を書けない: {e}"))?;
  write_atomic(&ctx_dir.join(STATE_FILE), &(text + "\n"))
    .map_err(|e| format!("{STATE_FILE} を書けない: {e}"))
}

/// 一覧を読んで agents.json を書き、通知を出して、次の記録を返す。
/// herdr に繋がらなければ stderr に 1 行書いて None を返す。
/// Reads the list, writes agents.json, sends notices and returns the next record.
/// If herdr is unreachable it writes one stderr line and returns None.
fn advance(
  herdr: &dyn Herdr,
  ctx_dir: &Path,
  thresholds: &Thresholds,
  prev: &NotifyState,
  now: DateTime<Utc>,
) -> Option<NotifyState> {
  let rows = match collect_rows(herdr, &ctx_dir.join("panes"), now) {
    Ok(rows) => rows,
    Err(reason) => {
      eprintln!("herdr-ctx: {reason}");
      return None;
    }
  };
  if let Err(reason) = write_agents(ctx_dir, &rows, now) {
    eprintln!("herdr-ctx: {reason}");
  }

  let (mut next, notices) = plan(prev, &rows, thresholds);
  for notice in notices {
    if let Err(reason) = show_notification(herdr, &notice.title, &notice.body) {
      eprintln!("herdr-ctx: 通知できない: {reason}");
      // 届かなかった通知は知らせた扱いにせず、次の周期でもう一度試す
      // An undelivered notice does not count, so the next cycle tries again
      match prev.get(&notice.pane_id) {
        Some(record) => next.insert(notice.pane_id, record.clone()),
        None => next.remove(&notice.pane_id),
      };
    }
  }
  Some(next)
}

/// 最後に保存できた記録と違う間は、周期ごとに保存を試みる。失敗してもメモリ上の記録は戻さない。
/// Tries to save on every cycle while the record differs from the last saved one. A failure never
/// rolls back the in-memory record.
fn persist(ctx_dir: &Path, state: &mut WatchState) {
  if state.current == state.saved {
    return;
  }
  match save_state(ctx_dir, &state.current) {
    Ok(()) => state.saved = state.current.clone(),
    Err(reason) => eprintln!("herdr-ctx: {reason}"),
  }
}

/// 1 周期ぶんの処理。herdr に繋がらない周期も、保存の再試行だけは行う。
/// One cycle. Even a cycle without herdr still retries a pending save.
pub fn tick(
  herdr: &dyn Herdr,
  ctx_dir: &Path,
  thresholds: &Thresholds,
  state: &mut WatchState,
  now: DateTime<Utc>,
) {
  if let Some(next) = advance(herdr, ctx_dir, thresholds, &state.current, now) {
    state.current = next;
  }
  persist(ctx_dir, state);
}

/// レビュー依頼の 1 周期。取得して reviews.json を所有者だけが読み書きできる権限で書く。
/// 取得・解釈・書き込みのどこかで失敗した周期は、
/// 前の reviews.json を残して理由を返す。空の一覧で上書きすると、読む側には「依頼が 0 件」に見えるため。
/// One review cycle: fetch and write reviews.json as owner-only. A cycle that fails anywhere (fetching, parsing,
/// writing) keeps the previous reviews.json and returns the reason, since an empty list would read
/// as "no requests".
pub fn refresh_reviews(
  github: &dyn GitHub,
  ctx_dir: &Path,
  now: DateTime<Utc>,
) -> Result<(), String> {
  let text = fetch_reviews(github, now)?.to_json()?;
  fs::create_dir_all(ctx_dir).map_err(|e| format!("{} を作れない: {e}", ctx_dir.display()))?;
  write_atomic_private(&ctx_dir.join(REVIEWS_FILE), &text)
    .map_err(|e| format!("{REVIEWS_FILE} を書けない: {e}"))
}

/// 鍵束の状態が変わった周期に、stderr に書く 1 行を返す。取得を見送り始めた周期と再開した周期だけが行を持つ。
/// 周期ごとに同じ行を書くと journal が埋まるため。
/// The stderr line for a change in the keyring's state. Only the cycle that starts skipping and the
/// one that resumes get a line; repeating it every cycle would flood the journal.
fn keyring_notice(last: KeyringState, current: KeyringState) -> Option<&'static str> {
  use KeyringState::{Locked, Unknown, Unlocked};
  match (last, current) {
    (Locked, Locked) => None,
    (_, Locked) => Some("鍵束がロックされているので、レビュー依頼の取得を見送る"),
    (Locked, Unlocked) => Some("鍵束が解錠されたので、レビュー依頼の取得を再開する"),
    (Locked, Unknown) => Some("鍵束の状態を確かめられないので、レビュー依頼の取得を再開する"),
    (Unlocked | Unknown, Unlocked | Unknown) => None,
  }
}

/// レビュー依頼のスレッドの 1 周期。stderr に書く行を返す。鍵束がロックされている周期は、gh を呼ばず
/// reviews.json も書き換えない。gh がトークンを読もうとして解錠を要求すると、画面の無い機械では
/// gnome-keyring-daemon が要求のたびに記述子を 1 個失い、やがて鍵束を開けなくなるため(Issue #823)。
/// 状態を確かめられない周期は gh を呼ぶ。Secret Service の無い機械では gh が鍵束を使わないため。
/// One cycle of the review thread, returning the lines for stderr. A cycle with a locked keyring
/// neither calls gh nor touches reviews.json: gh reading its token would request an unlock, and
/// without a display each request costs gnome-keyring-daemon one descriptor until it can no longer
/// open the keyring (Issue #823). A cycle with an unknown state still calls gh, since gh does not
/// use a keyring on a machine without a Secret Service.
///
/// last は最後に更新する。途中で panic した周期の行は、次の周期が書く。
/// last is updated at the end, so the line of a cycle that panicked is written by the next one.
fn review_cycle(
  keyring: &dyn Keyring,
  github: &dyn GitHub,
  ctx_dir: &Path,
  last: &mut KeyringState,
  now: DateTime<Utc>,
) -> Vec<String> {
  let current = keyring.state();
  let mut lines: Vec<String> = keyring_notice(*last, current)
    .map(str::to_string)
    .into_iter()
    .collect();
  if current != KeyringState::Locked {
    if let Err(reason) = refresh_reviews(github, ctx_dir, now) {
      lines.push(format!("レビュー依頼を更新できない: {reason}"));
    }
  }
  *last = current;
  lines
}

/// レビュー依頼のスレッドを立てる。本体は review_cycle を呼んで眠るだけの殻である。失敗は stderr に
/// 1 行書いて次の周期へ進み、万一の panic も周期の中で受け止める。スレッドが黙って死ぬと、reviews.json が
/// 古いまま誰も気づけないため。起動できなくても、agent の一覧と通知は続ける。
/// Starts the review thread, a thin shell that calls review_cycle and sleeps. Failures become
/// one stderr line and the next cycle follows; even an unexpected panic is caught per cycle, since
/// a silently dead thread would leave reviews.json stale with nobody noticing. If the thread cannot
/// start, the agent list and notices carry on.
fn spawn_reviews(
  keyring: impl Keyring + Send + 'static,
  github: impl GitHub + Send + 'static,
  ctx_dir: PathBuf,
  interval: Duration,
) {
  let spawned = thread::Builder::new()
    .name("reviews".to_string())
    .spawn(move || {
      let mut last = KeyringState::Unknown;
      loop {
        let cycle = panic::catch_unwind(AssertUnwindSafe(|| {
          review_cycle(&keyring, &github, &ctx_dir, &mut last, Utc::now())
        }));
        match cycle {
          Ok(lines) => lines.iter().for_each(|line| eprintln!("herdr-ctx: {line}")),
          Err(_) => eprintln!("herdr-ctx: レビュー依頼の周期が panic した。次の周期で続ける"),
        }
        thread::sleep(interval);
      }
    });
  if let Err(e) = spawned {
    eprintln!("herdr-ctx: レビュー依頼のスレッドを起動できない: {e}");
  }
}

pub fn run(
  herdr: &dyn Herdr,
  keyring: impl Keyring + Send + 'static,
  github: impl GitHub + Send + 'static,
  ctx_dir: &Path,
  options: &WatchOptions,
) -> ! {
  spawn_reviews(
    keyring,
    github,
    ctx_dir.to_path_buf(),
    options.reviews_interval,
  );
  let mut state = WatchState::load(ctx_dir);
  loop {
    tick(herdr, ctx_dir, &options.thresholds, &mut state, Utc::now());
    thread::sleep(options.interval);
  }
}

#[cfg(test)]
mod tests {
  use super::*;
  use crate::testutil::{
    temp_dir, FakeGitHub, FakeHerdr, FakeKeyring, AGENT_LIST_JSON, NOTIFY_NOT_SHOWN_JSON,
    NOTIFY_SHOWN_JSON, SEARCH_EMPTY_JSON, SEARCH_JSON,
  };

  fn fixed() -> Thresholds {
    Thresholds::Fixed(vec![500_000, 600_000, 800_000])
  }

  /// テストの行。位置は窓 1M に対する割合で書き、pct にはそのまま、ctx_tokens には位置 × 10,000 を
  /// 入れる。段の判定は ctx_tokens で行う。名前は司令塔にして、段の規則のテストに worker の窓のずれの
  /// 判定を混ぜない。
  /// A test row. The position is a percent of a 1M window: pct gets it as is and ctx_tokens gets the
  /// position times 10,000. Levels are judged on ctx_tokens. The name is a commander's, so the
  /// worker window drift stays out of the level rule tests.
  fn row(pct: Option<u32>) -> Row {
    row_in("session-a", pct)
  }

  fn row_in(session_id: &str, pct: Option<u32>) -> Row {
    Row {
      name: Some("commander-a".to_string()),
      pane_id: "w1:p1".to_string(),
      agent_status: Some("working".to_string()),
      cwd: Some("/home/archie/dotfiles".to_string()),
      pct,
      ctx_tokens: pct.map(|pct| u64::from(pct) * 10_000),
      context_window_size: None,
      model: None,
      last_turn_at: None,
      stale: false,
      note: None,
      session_match: None,
      session_id: Some(session_id.to_string()),
    }
  }

  /// pct の列を流して、周期ごとの通知の件数を返す。
  /// Feeds a sequence of pct values and returns the notice count per cycle.
  fn counts(sequence: &[Option<u32>]) -> Vec<usize> {
    let mut state = NotifyState::new();
    sequence
      .iter()
      .map(|pct| {
        let (next, notices) = plan(&state, &[row(*pct)], &fixed());
        state = next;
        notices.len()
      })
      .collect()
  }

  #[test]
  fn crossing_upward_notifies_once() {
    assert_eq!(
      counts(&[Some(49), Some(50), Some(55), Some(59)]),
      [0, 1, 0, 0]
    );
  }

  #[test]
  fn each_threshold_notifies_on_its_own() {
    assert_eq!(counts(&[Some(50), Some(60), Some(80)]), [1, 1, 1]);
  }

  #[test]
  fn jumping_over_several_thresholds_notifies_once() {
    assert_eq!(counts(&[Some(45), Some(85), Some(86)]), [0, 1, 0]);
  }

  #[test]
  fn the_first_sighting_above_a_threshold_notifies() {
    assert_eq!(counts(&[Some(62), Some(62)]), [1, 0]);
  }

  #[test]
  fn dropping_within_the_thresholds_does_not_announce_the_lower_one() {
    assert_eq!(counts(&[Some(62), Some(55)]), [1, 0]);
  }

  #[test]
  fn crossing_again_after_dropping_notifies_again() {
    assert_eq!(counts(&[Some(62), Some(55), Some(61)]), [1, 0, 1]);
  }

  #[test]
  fn dropping_below_every_threshold_clears_the_record() {
    let (state, _) = plan(&NotifyState::new(), &[row(Some(62))], &fixed());
    let (state, notices) = plan(&state, &[row(Some(10))], &fixed());
    assert!(state.is_empty());
    assert!(notices.is_empty());
    assert_eq!(counts(&[Some(62), Some(10), Some(52)]), [1, 0, 1]);
  }

  #[test]
  fn a_vanished_agent_loses_its_record() {
    let (state, _) = plan(&NotifyState::new(), &[row(Some(62))], &fixed());
    let (state, notices) = plan(&state, &[], &fixed());
    assert!(state.is_empty());
    assert!(notices.is_empty());

    let (_, notices) = plan(&state, &[row(Some(62))], &fixed());
    assert_eq!(notices.len(), 1);
  }

  #[test]
  fn a_null_pct_keeps_the_record() {
    assert_eq!(counts(&[Some(62), None, Some(63)]), [1, 0, 0]);
  }

  #[test]
  fn a_new_session_in_the_same_pane_starts_from_no_record() {
    let (state, _) = plan(
      &NotifyState::new(),
      &[row_in("session-a", Some(85))],
      &fixed(),
    );
    let (state, notices) = plan(&state, &[row_in("session-b", Some(62))], &fixed());
    assert_eq!(notices.len(), 1);
    assert_eq!(notices[0].title, "commander-a context 620k tokens");
    assert_eq!(
      state.get("w1:p1"),
      Some(&Notified {
        threshold: 600_000,
        session_id: Some("session-b".to_string()),
        window_drift: false,
      })
    );
  }

  #[test]
  fn a_null_pct_does_not_carry_the_record_into_another_session() {
    let (state, _) = plan(
      &NotifyState::new(),
      &[row_in("session-a", Some(85))],
      &fixed(),
    );
    let (state, notices) = plan(&state, &[row_in("session-b", None)], &fixed());
    assert!(state.is_empty());
    assert!(notices.is_empty());
  }

  #[test]
  fn a_mismatched_row_leaves_the_record_alone_and_stays_silent() {
    let (state, _) = plan(
      &NotifyState::new(),
      &[row_in("session-a", Some(62))],
      &fixed(),
    );
    let mut mismatched = row_in("session-b", Some(85));
    mismatched.session_match = Some(false);

    let (next, notices) = plan(&state, &[mismatched], &fixed());

    assert_eq!(next, state);
    assert!(notices.is_empty());
  }

  #[test]
  fn the_notice_uses_the_name_and_the_cwd_basename() {
    let (_, notices) = plan(&NotifyState::new(), &[row(Some(62))], &fixed());
    assert_eq!(notices[0].title, "commander-a context 620k tokens");
    assert_eq!(notices[0].body, "dotfiles / working");
  }

  #[test]
  fn the_notice_falls_back_to_the_pane_id() {
    // 名前の無い agent は worker なので、窓のずれの境界より下の 350k で確かめる
    // An unnamed agent is a worker, so check at 350k, below the drift bound
    let mut unnamed = row(Some(35));
    unnamed.name = None;
    let (_, notices) = plan(&NotifyState::new(), &[unnamed], &Thresholds::ByRole);
    assert_eq!(notices[0].title, "w1:p1 context 350k tokens");
  }

  #[test]
  fn thresholds_are_parsed_sorted_and_deduplicated() {
    assert_eq!(
      parse_thresholds("800000, 500000,600000,500000").unwrap(),
      [500_000, 600_000, 800_000]
    );
    assert!(parse_thresholds("500000,x").is_err());
    assert!(parse_thresholds("").is_err());
  }

  /// 前の版の割合の書き方を写した `--thresholds` は、50 トークンの閾値として受けずにエラーにする。
  /// An explicit `--thresholds` copied from the old percent form is rejected, not taken as 50 tokens.
  #[test]
  fn thresholds_in_the_old_percent_form_are_rejected() {
    let error = parse_thresholds("50,60,80").unwrap_err();
    assert!(error.contains("トークン数"), "{error}");
    assert!(parse_thresholds("300000,100").is_err());
    assert_eq!(parse_thresholds("101").unwrap(), [101]);
  }

  fn named(name: &str, pct: Option<u32>) -> Row {
    Row {
      name: Some(name.to_string()),
      context_window_size: Some(1_000_000),
      ..row(pct)
    }
  }

  /// 役割ごとの既定の閾値で、名前の付いた agent の pct の列を流し、周期ごとの通知の件数を返す。
  /// Feeds a named agent's pct values with the per-role defaults and returns notices per cycle.
  fn counts_by_role(name: &str, sequence: &[u32]) -> Vec<usize> {
    let mut state = NotifyState::new();
    sequence
      .iter()
      .map(|pct| {
        let (next, notices) = plan(&state, &[named(name, Some(*pct))], &Thresholds::ByRole);
        state = next;
        notices.len()
      })
      .collect()
  }

  #[test]
  fn by_role_a_worker_is_notified_once_when_crossing_300k_tokens() {
    assert_eq!(
      counts_by_role("claude-gauge", &[29, 30, 33, 36, 37]),
      [0, 1, 0, 0, 0]
    );
  }

  #[test]
  fn by_role_a_commander_is_notified_at_600k_and_800k_tokens_only() {
    assert_eq!(
      counts_by_role("commander-dotfiles", &[30, 50, 59, 60, 70, 80]),
      [0, 0, 0, 1, 0, 1]
    );
  }

  #[test]
  fn explicit_thresholds_apply_to_every_role() {
    let mut state = NotifyState::new();
    let mut seen = Vec::new();
    for (name, pct) in [("commander-dotfiles", 50), ("claude-gauge", 30)] {
      let (next, notices) = plan(&state, &[named(name, Some(pct))], &fixed());
      state = next;
      seen.push(notices.len());
    }
    assert_eq!(seen, [1, 0]);
  }

  fn record(threshold: u64) -> NotifyState {
    NotifyState::from([(
      "w1:p1".to_string(),
      Notified {
        threshold,
        session_id: Some("session-a".to_string()),
        window_drift: false,
      },
    )])
  }

  /// 配備の前の版が書いた割合の記録は、どのトークン数の段よりも小さい数として比べる。段に届かない
  /// agent には何も知らせず、記録を消す(Issue #875)。
  /// A percent record written before the deploy compares as a number below every token level. An
  /// agent below every level hears nothing and loses the record (Issue #875).
  #[test]
  fn a_percent_record_from_before_the_deploy_announces_no_uncrossed_level() {
    let commander = |pct| named("commander-dotfiles", Some(pct));
    let (state, notices) = plan(&record(60), &[commander(55)], &Thresholds::ByRole);
    assert!(notices.is_empty());
    assert!(state.is_empty());
    let (_, notices) = plan(&state, &[commander(60)], &Thresholds::ByRole);
    assert_eq!(notices.len(), 1);

    // 分母が約 400k の worker は、30% を知らせた記録が残っていても、300k に届くまで知らせない
    // A worker with a denominator of about 400k hears nothing below 300k despite its 30% record
    let worker = Row {
      pct: Some(32),
      ctx_tokens: Some(128_338),
      ..named("claude-gauge", None)
    };
    let (state, notices) = plan(&record(30), &[worker], &Thresholds::ByRole);
    assert!(notices.is_empty());
    assert!(state.is_empty());
  }

  /// 段の上にいる agent は、割合の記録が残っていても、配備の直後に 1 回だけ知らせる。前の版が同じ位置を
  /// 知らせていた場合は重複になるが、次の周期からは知らせない。
  /// An agent above a level is told once right after the deploy despite its percent record. That
  /// duplicates the old notice for the same position, but the next cycle stays silent.
  #[test]
  fn a_percent_record_from_before_the_deploy_gives_one_duplicate_notice_at_most() {
    let commander = |pct| named("commander-dotfiles", Some(pct));
    let (state, notices) = plan(&record(60), &[commander(62)], &Thresholds::ByRole);
    assert_eq!(notices.len(), 1);
    assert_eq!(state["w1:p1"].threshold, 600_000);
    let (_, notices) = plan(&state, &[commander(63)], &Thresholds::ByRole);
    assert!(notices.is_empty());

    let (state, notices) = plan(&record(80), &[commander(85)], &Thresholds::ByRole);
    assert_eq!(notices.len(), 1);
    assert_eq!(state["w1:p1"].threshold, 800_000);
  }

  #[test]
  fn a_higher_record_is_lowered_without_repeating_the_worker_notice() {
    let (state, notices) = plan(
      &record(500_000),
      &[named("claude-gauge", Some(32))],
      &Thresholds::ByRole,
    );
    assert!(notices.is_empty());
    assert_eq!(state["w1:p1"].threshold, 300_000);
  }

  #[test]
  fn a_worker_past_400k_is_told_once_that_its_window_is_not_400k() {
    let mut state = NotifyState::new();
    let mut titles = Vec::new();
    for pct in [35, 39, 41, 45, 38, 42] {
      let (next, notices) = plan(
        &state,
        &[named("claude-gauge", Some(pct))],
        &Thresholds::ByRole,
      );
      state = next;
      titles.push(notices.into_iter().map(|n| n.title).collect::<Vec<_>>());
    }
    assert_eq!(titles[0], ["claude-gauge context 350k tokens"]);
    assert!(titles[1].is_empty());
    assert_eq!(
      titles[2],
      ["claude-gauge context 410k tokens: 窓が 400k でない"]
    );
    assert!(titles[3..].iter().all(Vec::is_empty), "{titles:?}");
  }

  #[test]
  fn the_drift_notice_comes_back_after_the_record_is_cleared() {
    assert_eq!(counts_by_role("claude-gauge", &[45, 10, 45]), [1, 0, 1]);
  }

  #[test]
  fn a_record_from_the_old_version_does_not_swallow_the_drift_notice() {
    let old: NotifyState =
      serde_json::from_str(r#"{"w1:p1":{"threshold":50,"session_id":"session-a"}}"#).unwrap();
    let (state, notices) = plan(
      &old,
      &[named("claude-gauge", Some(55))],
      &Thresholds::ByRole,
    );
    assert_eq!(notices.len(), 1);
    assert_eq!(
      notices[0].title,
      "claude-gauge context 550k tokens: 窓が 400k でない"
    );
    assert_eq!(
      notices[0].body,
      "dotfiles / working / --autocompact 400k が外れている"
    );
    assert!(state["w1:p1"].window_drift);
  }

  #[test]
  fn a_commander_gets_no_drift_notice() {
    let (state, notices) = plan(
      &NotifyState::new(),
      &[named("commander-dotfiles", Some(85))],
      &Thresholds::ByRole,
    );
    assert_eq!(notices[0].title, "commander-dotfiles context 850k tokens");
    assert!(!state["w1:p1"].window_drift);
  }

  /// 窓のずれはトークン数だけで決まるので、sidecar に分母が無い worker も判定する。
  /// A drift depends on the tokens alone, so a worker without a denominator is judged too.
  #[test]
  fn a_worker_without_a_window_size_is_judged_by_its_tokens() {
    let worker = Row {
      context_window_size: None,
      ..named("claude-gauge", Some(45))
    };
    let (state, notices) = plan(&NotifyState::new(), &[worker], &Thresholds::ByRole);
    assert_eq!(
      notices[0].title,
      "claude-gauge context 450k tokens: 窓が 400k でない"
    );
    assert!(state["w1:p1"].window_drift);
  }

  #[test]
  fn a_record_without_drift_is_written_in_the_old_shape() {
    let text = serde_json::to_string(&record(300_000)).unwrap();
    assert_eq!(
      text,
      r#"{"w1:p1":{"threshold":300000,"session_id":"session-a"}}"#
    );
  }

  /// pct の列を流して、周期ごとの通知の題を返す。
  /// Feeds pct values and returns the notice titles per cycle.
  fn titles(
    rows: impl Fn(u32) -> Row,
    sequence: &[u32],
    thresholds: &Thresholds,
  ) -> Vec<Vec<String>> {
    let mut state = NotifyState::new();
    sequence
      .iter()
      .map(|pct| {
        let (next, notices) = plan(&state, &[rows(*pct)], thresholds);
        state = next;
        notices.into_iter().map(|n| n.title).collect()
      })
      .collect()
  }

  fn in_window(window: u64) -> impl Fn(u32) -> Row {
    move |pct| Row {
      context_window_size: Some(window),
      ..named("claude-gauge", Some(pct))
    }
  }

  #[test]
  fn a_worker_on_a_2m_window_is_judged_by_tokens_not_by_the_window() {
    let seen = titles(
      in_window(2_000_000),
      &[29, 30, 33, 41, 45],
      &Thresholds::ByRole,
    );
    let none: [String; 0] = [];
    assert_eq!(seen[0], none);
    assert_eq!(seen[1], ["claude-gauge context 300k tokens"]);
    assert_eq!(seen[2], none);
    assert_eq!(
      seen[3],
      ["claude-gauge context 410k tokens: 窓が 400k でない"]
    );
    assert_eq!(seen[4], none);
  }

  #[test]
  fn a_drift_only_record_has_no_level_and_goes_below_the_bound() {
    let window = in_window(1_000_000);
    let (state, _) = plan(&NotifyState::new(), &[window(41)], &fixed());
    assert_eq!(
      state["w1:p1"],
      Notified {
        threshold: NO_LEVEL,
        session_id: Some("session-a".to_string()),
        window_drift: true,
      }
    );
    let (state, notices) = plan(&state, &[window(39)], &fixed());
    assert!(state.is_empty());
    assert!(notices.is_empty());
  }

  #[test]
  fn explicit_thresholds_still_hear_about_the_drift_past_400k() {
    let seen = titles(in_window(1_000_000), &[39, 40, 41, 45], &fixed());
    let none: [String; 0] = [];
    assert_eq!(seen[0], none);
    assert_eq!(seen[1], none);
    assert_eq!(
      seen[2],
      ["claude-gauge context 410k tokens: 窓が 400k でない"]
    );
    assert_eq!(seen[3], none);
  }

  #[test]
  fn only_the_first_drift_notice_carries_the_drift_title() {
    let seen = titles(in_window(1_000_000), &[50, 60, 80], &fixed());
    assert_eq!(
      seen[0],
      ["claude-gauge context 500k tokens: 窓が 400k でない"]
    );
    assert_eq!(seen[1], ["claude-gauge context 600k tokens"]);
    assert_eq!(seen[2], ["claude-gauge context 800k tokens"]);
  }

  fn write_sidecar_file(ctx_dir: &Path, file: &str, pct: u32) {
    let panes = ctx_dir.join("panes");
    fs::create_dir_all(&panes).unwrap();
    let tokens = u64::from(pct) * 10_000;
    let text = format!(
      r#"{{"used_percentage":{pct},"total_input_tokens":{tokens},"updated_at":"2026-11-05T12:34:56Z"}}"#
    );
    fs::write(panes.join(file), text).unwrap();
  }

  fn write_pane(ctx_dir: &Path, pct: u32) {
    write_sidecar_file(ctx_dir, "w3C_p1W.json", pct);
  }

  fn write_owned_pane(ctx_dir: &Path, session_id: &str, transcript_path: &str, pct: u32) {
    let panes = ctx_dir.join("panes");
    fs::create_dir_all(&panes).unwrap();
    let tokens = u64::from(pct) * 10_000;
    let text = format!(
      r#"{{"session_id":"{session_id}","transcript_path":"{transcript_path}","used_percentage":{pct},"total_input_tokens":{tokens},"updated_at":"2026-11-05T12:34:56Z"}}"#
    );
    fs::write(panes.join("w3C_p1W.json"), text).unwrap();
  }

  fn level(state: &WatchState) -> Option<u64> {
    state.current.get("w3C:p1W").map(|record| record.threshold)
  }

  fn now() -> DateTime<Utc> {
    DateTime::parse_from_rfc3339("2026-11-05T12:35:00Z")
      .unwrap()
      .with_timezone(&Utc)
  }

  #[test]
  fn tick_writes_agents_json_and_notifies_only_once() {
    let dir = temp_dir("tick");
    write_pane(&dir, 62);
    let herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    let mut state = WatchState::default();

    tick(&herdr, &dir, &fixed(), &mut state, now());
    tick(&herdr, &dir, &fixed(), &mut state, now());

    let notified = herdr.notified.borrow();
    assert_eq!(notified.len(), 1);
    assert_eq!(notified[0].0, "commander-dotfiles context 620k tokens");
    assert_eq!(notified[0].1, "dotfiles / working");

    let text = fs::read_to_string(dir.join(AGENTS_FILE)).unwrap();
    let file: serde_json::Value = serde_json::from_str(&text).unwrap();
    assert_eq!(file["generated_at"], "2026-11-05T12:35:00Z");
    assert_eq!(file["agents"].as_array().unwrap().len(), 3);
    assert_eq!(file["agents"][0]["pct"], 62);
  }

  #[test]
  fn a_sidecar_of_another_session_is_not_announced() {
    let dir = temp_dir("other-session");
    write_owned_pane(&dir, "session-old", "/t/session-old.jsonl", 62);
    let herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    let mut state = WatchState::default();

    tick(&herdr, &dir, &fixed(), &mut state, now());

    assert!(herdr.notified.borrow().is_empty());
    assert!(state.current.is_empty());
    let text = fs::read_to_string(dir.join(AGENTS_FILE)).unwrap();
    let file: serde_json::Value = serde_json::from_str(&text).unwrap();
    assert_eq!(file["agents"][0]["session_match"], false);
    assert_eq!(file["agents"][0]["pct"], 62);
  }

  #[test]
  fn a_transcript_file_name_matching_the_agent_session_is_announced() {
    let dir = temp_dir("same-transcript");
    write_owned_pane(&dir, "session-job", "/t/session-a.jsonl", 62);
    let herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    let mut state = WatchState::default();

    tick(&herdr, &dir, &fixed(), &mut state, now());

    assert_eq!(herdr.notified.borrow().len(), 1);
  }

  #[test]
  fn a_sidecar_without_a_session_id_is_announced() {
    let dir = temp_dir("no-session-id");
    write_pane(&dir, 62);
    let herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    let mut state = WatchState::default();

    tick(&herdr, &dir, &fixed(), &mut state, now());

    assert_eq!(herdr.notified.borrow().len(), 1);
    let text = fs::read_to_string(dir.join(AGENTS_FILE)).unwrap();
    let file: serde_json::Value = serde_json::from_str(&text).unwrap();
    assert!(file["agents"][0]["session_match"].is_null());
  }

  #[test]
  fn a_leftover_sidecar_under_another_kind_of_agent_is_not_announced() {
    let dir = temp_dir("leftover");
    write_sidecar_file(&dir, "w3U_p1.json", 70);
    let herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    let mut state = WatchState::default();

    tick(&herdr, &dir, &fixed(), &mut state, now());

    assert!(herdr.notified.borrow().is_empty());
    assert!(state.current.is_empty());
  }

  #[test]
  fn the_state_survives_a_restart() {
    let dir = temp_dir("restart");
    write_pane(&dir, 62);
    let herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    let mut state = WatchState::default();
    tick(&herdr, &dir, &fixed(), &mut state, now());

    let mut restarted = WatchState::load(&dir);
    assert_eq!(restarted.current, state.current);
    tick(&herdr, &dir, &fixed(), &mut restarted, now());
    assert_eq!(herdr.notified.borrow().len(), 1);
  }

  #[test]
  fn a_failed_save_is_retried_without_notifying_again() {
    let dir = temp_dir("save-retry");
    write_pane(&dir, 62);
    // 置き換え先がディレクトリだと rename が失敗する / rename fails onto a directory
    fs::create_dir(dir.join(STATE_FILE)).unwrap();
    let herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    let mut state = WatchState::default();

    tick(&herdr, &dir, &fixed(), &mut state, now());
    assert_eq!(level(&state), Some(600_000));
    assert!(state.saved.is_empty());

    fs::remove_dir(dir.join(STATE_FILE)).unwrap();
    tick(&herdr, &dir, &fixed(), &mut state, now());

    assert_eq!(state.saved, state.current);
    assert_eq!(load_state(&dir), state.current);
    assert_eq!(herdr.notified.borrow().len(), 1);
  }

  #[test]
  fn a_pending_save_is_retried_even_while_herdr_is_unreachable() {
    let dir = temp_dir("save-retry-down");
    write_pane(&dir, 62);
    fs::create_dir(dir.join(STATE_FILE)).unwrap();
    let mut herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    let mut state = WatchState::default();
    tick(&herdr, &dir, &fixed(), &mut state, now());

    fs::remove_dir(dir.join(STATE_FILE)).unwrap();
    herdr.list = Err("no herdr server is running".to_string());
    tick(&herdr, &dir, &fixed(), &mut state, now());

    assert_eq!(load_state(&dir), state.current);
  }

  #[test]
  fn a_failed_notice_is_retried_on_the_next_tick() {
    let dir = temp_dir("retry");
    write_pane(&dir, 62);
    let mut herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    herdr.notify_result = Err("no server".to_string());
    let mut state = WatchState::default();

    tick(&herdr, &dir, &fixed(), &mut state, now());
    assert!(state.current.is_empty());

    herdr.notify_result = Ok(NOTIFY_SHOWN_JSON.to_string());
    tick(&herdr, &dir, &fixed(), &mut state, now());
    assert_eq!(level(&state), Some(600_000));
  }

  #[test]
  fn a_notice_that_was_not_shown_is_retried_on_the_next_tick() {
    let dir = temp_dir("not-shown");
    write_pane(&dir, 62);
    let mut herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    herdr.notify_result = Ok(NOTIFY_NOT_SHOWN_JSON.to_string());
    let mut state = WatchState::default();

    tick(&herdr, &dir, &fixed(), &mut state, now());
    assert!(state.current.is_empty());

    herdr.notify_result = Ok(NOTIFY_SHOWN_JSON.to_string());
    tick(&herdr, &dir, &fixed(), &mut state, now());
    assert_eq!(level(&state), Some(600_000));
    assert_eq!(herdr.notified.borrow().len(), 2);
  }

  #[test]
  fn an_unreachable_herdr_keeps_the_state_and_writes_nothing() {
    let dir = temp_dir("unreachable");
    let mut herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    herdr.list = Err("no herdr server is running".to_string());
    let record = Notified {
      threshold: 600_000,
      session_id: None,
      window_drift: false,
    };
    let current = NotifyState::from([("w3C:p1W".to_string(), record)]);
    let mut state = WatchState {
      saved: current.clone(),
      current,
    };

    tick(&herdr, &dir, &fixed(), &mut state, now());

    assert_eq!(level(&state), Some(600_000));
    assert!(!dir.join(AGENTS_FILE).exists());
  }

  #[test]
  fn a_broken_state_file_starts_empty() {
    let dir = temp_dir("broken-state");
    fs::write(dir.join(STATE_FILE), "{broken").unwrap();
    assert!(load_state(&dir).is_empty());
  }

  #[test]
  fn write_atomic_leaves_no_temp_file() {
    let dir = temp_dir("atomic");
    write_atomic(&dir.join("a.json"), "{}\n").unwrap();
    let names: Vec<_> = fs::read_dir(&dir)
      .unwrap()
      .map(|e| e.unwrap().file_name())
      .collect();
    assert_eq!(names, ["a.json"]);
  }

  fn read_reviews(dir: &Path) -> serde_json::Value {
    serde_json::from_str(&fs::read_to_string(dir.join(REVIEWS_FILE)).unwrap()).unwrap()
  }

  const PREVIOUS_REVIEWS: &str = "{\"previous\":true}\n";

  #[test]
  fn a_review_cycle_writes_reviews_json() {
    let dir = temp_dir("reviews");

    refresh_reviews(&FakeGitHub::answering(SEARCH_JSON), &dir, now()).unwrap();

    let file = read_reviews(&dir);
    assert_eq!(file["generated_at"], "2026-11-05T12:35:00Z");
    assert_eq!(file["total_count"], 152);
    assert_eq!(file["review_requests"].as_array().unwrap().len(), 3);
    assert_eq!(file["review_requests"][0]["repo"], "owner/zeta");
  }

  #[test]
  fn a_review_cycle_creates_the_ctx_dir() {
    let dir = temp_dir("reviews-mkdir").join("ctx");

    refresh_reviews(&FakeGitHub::answering(SEARCH_EMPTY_JSON), &dir, now()).unwrap();

    assert_eq!(read_reviews(&dir)["total_count"], 0);
  }

  #[test]
  fn no_requests_overwrite_the_previous_file_with_an_empty_list() {
    let dir = temp_dir("reviews-empty");
    fs::write(dir.join(REVIEWS_FILE), PREVIOUS_REVIEWS).unwrap();

    refresh_reviews(&FakeGitHub::answering(SEARCH_EMPTY_JSON), &dir, now()).unwrap();

    let file = read_reviews(&dir);
    assert_eq!(file["total_count"], 0);
    assert!(file["review_requests"].as_array().unwrap().is_empty());
  }

  #[test]
  fn a_failed_fetch_keeps_the_previous_file() {
    let dir = temp_dir("reviews-fail");
    fs::write(dir.join(REVIEWS_FILE), PREVIOUS_REVIEWS).unwrap();

    let error = refresh_reviews(&FakeGitHub::failing("gh: boom"), &dir, now()).unwrap_err();

    assert_eq!(error, "gh: boom");
    assert_eq!(
      fs::read_to_string(dir.join(REVIEWS_FILE)).unwrap(),
      PREVIOUS_REVIEWS
    );
  }

  #[test]
  fn a_broken_response_keeps_the_previous_file() {
    let dir = temp_dir("reviews-broken");
    fs::write(dir.join(REVIEWS_FILE), PREVIOUS_REVIEWS).unwrap();

    let error = refresh_reviews(&FakeGitHub::answering("not json"), &dir, now()).unwrap_err();

    assert!(error.starts_with("GitHub の JSON を読めない"), "{error}");
    assert_eq!(
      fs::read_to_string(dir.join(REVIEWS_FILE)).unwrap(),
      PREVIOUS_REVIEWS
    );
  }

  #[test]
  fn a_failed_write_is_reported() {
    let dir = temp_dir("reviews-write");
    // 置き換え先がディレクトリだと rename が失敗する / rename fails onto a directory
    fs::create_dir(dir.join(REVIEWS_FILE)).unwrap();

    let error = refresh_reviews(&FakeGitHub::answering(SEARCH_JSON), &dir, now()).unwrap_err();

    assert!(error.starts_with("reviews.json を書けない"), "{error}");
  }

  #[test]
  fn a_failed_fetch_writes_no_file() {
    let dir = temp_dir("reviews-none");

    assert!(refresh_reviews(&FakeGitHub::failing("gh: boom"), &dir, now()).is_err());

    assert!(!dir.join(REVIEWS_FILE).exists());
  }

  /// 鍵束の状態の列を 1 周期ずつ流して、周期ごとの行を返す。
  /// Feeds a sequence of keyring states, one per cycle, and returns the lines per cycle.
  fn cycle_lines(github: &FakeGitHub, dir: &Path, states: &[KeyringState]) -> Vec<Vec<String>> {
    let mut last = KeyringState::Unknown;
    states
      .iter()
      .map(|state| review_cycle(&FakeKeyring(*state), github, dir, &mut last, now()))
      .collect()
  }

  #[test]
  fn a_locked_keyring_skips_gh_and_keeps_the_previous_file() {
    let dir = temp_dir("keyring-locked");
    fs::write(dir.join(REVIEWS_FILE), PREVIOUS_REVIEWS).unwrap();
    let github = FakeGitHub::answering(SEARCH_JSON);

    cycle_lines(&github, &dir, &[KeyringState::Locked, KeyringState::Locked]);

    assert_eq!(github.calls.get(), 0);
    assert_eq!(
      fs::read_to_string(dir.join(REVIEWS_FILE)).unwrap(),
      PREVIOUS_REVIEWS
    );
  }

  #[test]
  fn a_locked_keyring_creates_no_file() {
    let dir = temp_dir("keyring-locked-none");

    cycle_lines(
      &FakeGitHub::answering(SEARCH_JSON),
      &dir,
      &[KeyringState::Locked],
    );

    assert!(!dir.join(REVIEWS_FILE).exists());
  }

  #[test]
  fn an_unlocked_or_unknown_keyring_still_calls_gh() {
    for state in [KeyringState::Unlocked, KeyringState::Unknown] {
      let dir = temp_dir(&format!("keyring-{state:?}"));
      fs::write(dir.join(REVIEWS_FILE), PREVIOUS_REVIEWS).unwrap();
      let github = FakeGitHub::answering(SEARCH_JSON);

      let lines = cycle_lines(&github, &dir, &[state]);

      assert_eq!(github.calls.get(), 1, "{state:?}");
      assert_eq!(read_reviews(&dir)["total_count"], 152, "{state:?}");
      assert!(lines[0].is_empty(), "{state:?}: {lines:?}");
    }
  }

  #[test]
  fn fetching_resumes_once_the_keyring_is_unlocked() {
    let dir = temp_dir("keyring-resume");
    let github = FakeGitHub::answering(SEARCH_JSON);

    cycle_lines(
      &github,
      &dir,
      &[KeyringState::Locked, KeyringState::Unlocked],
    );

    assert_eq!(github.calls.get(), 1);
    assert_eq!(read_reviews(&dir)["total_count"], 152);
  }

  #[test]
  fn lines_appear_only_when_skipping_starts_and_when_it_ends() {
    use KeyringState::{Locked, Unlocked};
    let dir = temp_dir("keyring-lines");

    let lines = cycle_lines(
      &FakeGitHub::answering(SEARCH_JSON),
      &dir,
      &[
        Locked, Locked, Locked, Unlocked, Unlocked, Locked, Locked, Unlocked,
      ],
    );

    let skipped = ["鍵束がロックされているので、レビュー依頼の取得を見送る".to_string()];
    let resumed = ["鍵束が解錠されたので、レビュー依頼の取得を再開する".to_string()];
    let none: [String; 0] = [];
    assert_eq!(lines[0], skipped);
    assert_eq!(lines[1], none);
    assert_eq!(lines[2], none);
    assert_eq!(lines[3], resumed);
    assert_eq!(lines[4], none);
    assert_eq!(lines[5], skipped);
    assert_eq!(lines[6], none);
    assert_eq!(lines[7], resumed);
  }

  #[test]
  fn losing_track_of_a_locked_keyring_says_once_that_fetching_resumes() {
    use KeyringState::{Locked, Unknown, Unlocked};
    let dir = temp_dir("keyring-lost");

    let lines = cycle_lines(
      &FakeGitHub::answering(SEARCH_JSON),
      &dir,
      &[Locked, Unknown, Unknown, Unlocked, Unknown],
    );

    assert_eq!(
      lines[1],
      ["鍵束の状態を確かめられないので、レビュー依頼の取得を再開する"]
    );
    assert!(lines[2..].iter().all(Vec::is_empty), "{lines:?}");
  }

  #[test]
  fn a_failed_fetch_is_still_reported_every_cycle() {
    let dir = temp_dir("keyring-fail");

    let lines = cycle_lines(
      &FakeGitHub::failing("gh: boom"),
      &dir,
      &[
        KeyringState::Locked,
        KeyringState::Unlocked,
        KeyringState::Unlocked,
      ],
    );

    let failed = "レビュー依頼を更新できない: gh: boom";
    assert_eq!(lines[0].len(), 1, "{lines:?}");
    assert_eq!(lines[1].len(), 2, "{lines:?}");
    assert_eq!(lines[1][1], failed);
    assert_eq!(lines[2], [failed]);
  }

  fn mode_of(path: &Path) -> u32 {
    fs::metadata(path).unwrap().permissions().mode() & 0o777
  }

  #[test]
  fn a_new_reviews_json_is_owner_only() {
    let dir = temp_dir("reviews-mode-new");

    refresh_reviews(&FakeGitHub::answering(SEARCH_JSON), &dir, now()).unwrap();

    assert_eq!(mode_of(&dir.join(REVIEWS_FILE)), 0o600);
  }

  #[test]
  fn a_world_readable_reviews_json_becomes_owner_only_once_replaced() {
    let dir = temp_dir("reviews-mode-replace");
    let path = dir.join(REVIEWS_FILE);
    fs::write(&path, PREVIOUS_REVIEWS).unwrap();
    fs::set_permissions(&path, fs::Permissions::from_mode(0o644)).unwrap();

    refresh_reviews(&FakeGitHub::answering(SEARCH_JSON), &dir, now()).unwrap();

    assert_eq!(mode_of(&path), 0o600);
    assert_eq!(read_reviews(&dir)["total_count"], 152);
  }

  #[test]
  fn a_leftover_temp_file_with_another_mode_still_yields_owner_only() {
    let dir = temp_dir("reviews-mode-leftover");
    let path = dir.join(REVIEWS_FILE);
    let leftover = temp_path(&path);
    fs::write(&leftover, "{half").unwrap();
    fs::set_permissions(&leftover, fs::Permissions::from_mode(0o666)).unwrap();

    refresh_reviews(&FakeGitHub::answering(SEARCH_JSON), &dir, now()).unwrap();

    assert_eq!(mode_of(&path), 0o600);
    assert_eq!(read_reviews(&dir)["total_count"], 152);
    assert!(!leftover.exists());
  }
}
