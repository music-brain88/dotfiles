//! agent と sidecar を結合して、list と self の出力を組み立てる。
//! Joins agents with sidecars and builds the output of list and self.

use crate::herdr::{get_agent, list_agents, Agent, Herdr};
use crate::sidecar::{read_sidecar, Sidecar, SidecarRead};
use chrono::{DateTime, Duration, TimeZone, Utc};
use serde::{Deserialize, Serialize};
use std::fmt::Display;
use std::path::Path;

/// updated_at がこれより古い sidecar には stale を付ける。statusline はイベントでしか走らないので、
/// 待機中の agent も stale になる。stale は「値が古いかもしれない」印で、値が誤りという意味ではない。
/// Sidecars older than this are marked stale. The statusline only runs on events, so idle agents
/// go stale too: it means "may be old", not "wrong".
const STALE_AFTER_MINUTES: i64 = 10;

const COMMANDER_PREFIX: &str = "commander-";
const COMMANDER_LIMIT: u32 = 60;
/// 司令塔が 60% で交代しないまま進んだときに、watch が 2 度目に知らせる段。司令塔の窓は設定で 1M なので、
/// 要約は約 96.7% まで走らず、80% でも約 167k の余白が残る。
/// The second watch notice for a commander that went past 60% without handing over. Its window is
/// 1M by the user setting, so compaction waits until about 96.7% and 80% still leaves about 167k.
const COMMANDER_OVERDUE: u32 = 80;
/// worker の上限。worker は自動の要約の窓 400k で動き、要約は分母 1M の pct で約 36.7% で走るので、
/// 差し戻しの 1 ラウンド分(約 67k)の余白を残して 30% にする(Issue #865)。
/// The worker limit. Workers run with a 400k auto-compact window, which compacts at about 36.7% of
/// the 1M denominator, so 30% leaves about 67k, one review round (Issue #865).
const WORKER_LIMIT: u32 = 30;
/// worker の自動の要約の窓(`--autocompact 400k`)。窓 400k の worker の context は、約 367k で要約に
/// 入るので、400k トークンを超えない。超えた worker は、窓が 400k ではない(起動のフラグが外れている。
/// herdr が `claude --resume <id>` で復元した pane など。Issue #868)。境界はトークンで持ち、pct との
/// 比較は分母(`context_window_size`)から計算する。分母が 1M なら 40% で、sidecar が頭打ちになっていた
/// 35〜37% より 3 ポイント上にある。分母が 400k 以下のモデルでは判定しない。そのモデルでは
/// `--autocompact 400k` がモデルの窓に丸められ、ずれ自体が起きないからである。
/// The worker's auto-compact window (`--autocompact 400k`). Such a worker compacts at about 367k,
/// so its context never passes 400k tokens; one that does has lost the flag (for example a pane
/// herdr restored with `claude --resume <id>`, Issue #868). The bound is kept in tokens and turned
/// into a pct with the denominator (`context_window_size`): 40% for 1M, three points above the 35-37%
/// plateau. A denominator of 400k or less is not judged: the flag is clamped to the model's window
/// there, and no drift can happen.
const WORKER_WINDOW_TOKENS: u64 = 400_000;
const COMMANDER_ADVICE: &str = "context が 60% を超えた。次の worker の報告の節目で /wtclose を呼び、新しいセッション(commander-<repo>-2)に交代する(Issue #784 の交代の規則)";
const WORKER_ADVICE: &str =
  "context が 30% を超えた。差し戻しのラウンドを受ける前に司令塔へ引き継ぎの準備を相談する";
const WINDOW_DRIFT_ADVICE: &str = "context が 400k トークンを超えたので、自動の要約の窓が 400k でない(起動の --autocompact 400k が外れている。herdr の復元の後など)。30% の閾値の根拠が当てはまらないことを司令塔へ知らせる(Issue #868)";

/// agent の役割。名前が `commander-` で始まれば司令塔、それ以外(名前が無い agent を含む)は worker。
/// self の助言と watch の既定の閾値は、この 1 つの判定を使う。
/// An agent's role: a name starting with `commander-` is a commander, anything else (unnamed
/// agents included) a worker. self's advice and watch's default thresholds share this one test.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Role {
  Commander,
  Worker,
}

impl Role {
  pub fn of(name: Option<&str>) -> Self {
    if name.is_some_and(|name| name.starts_with(COMMANDER_PREFIX)) {
      Self::Commander
    } else {
      Self::Worker
    }
  }

  /// watch が引数なしで起動したときの通知の閾値。self の上限と同じ定数から作るので、上限を変えると
  /// watch も変わる。司令塔の 50% は、手順書にも self の助言にも対応する決まりが無いので持たない。
  /// watch's notice thresholds when started without arguments. They come from the same constants as
  /// self's limits, so changing a limit moves watch too. A commander gets no 50%: neither the
  /// runbook nor self's advice has a rule for it.
  pub fn thresholds(self) -> &'static [u32] {
    match self {
      Self::Commander => &[COMMANDER_LIMIT, COMMANDER_OVERDUE],
      Self::Worker => &[WORKER_LIMIT],
    }
  }
}

/// worker の pct が、窓 400k では届かない値かを判定する。分母が無いときは判定しない。
/// Whether a worker's pct is out of reach for a 400k window. Without a denominator nothing is judged.
pub fn window_drift(role: Role, pct: u32, window: Option<u64>) -> bool {
  role == Role::Worker && beyond_worker_window(pct, window)
}

/// pct が 400k トークンを超えているか。pct は切り捨てなので、超えたと言えるのは pct が境界以上のとき。
/// Whether pct is past 400k tokens. pct is truncated, so only a pct at or above the bound counts.
fn beyond_worker_window(pct: u32, window: Option<u64>) -> bool {
  window.is_some_and(|window| {
    window > WORKER_WINDOW_TOKENS && u64::from(pct) * window >= WORKER_WINDOW_TOKENS * 100
  })
}

/// list の 1 行。鍵の順はこの宣言の順で、値が無い鍵も null で出す。
/// One list line. Keys follow this declaration order, and absent values are emitted as null.
#[derive(Debug, Clone, Serialize)]
pub struct Row {
  pub name: Option<String>,
  pub pane_id: String,
  pub agent_status: Option<String>,
  pub cwd: Option<String>,
  pub pct: Option<u32>,
  pub ctx_tokens: Option<u64>,
  pub context_window_size: Option<u64>,
  pub model: Option<String>,
  pub last_turn_at: Option<String>,
  pub stale: bool,
  pub note: Option<String>,
  /// sidecar が agent の session のものか。判定の材料が無いときは null。
  /// Whether the sidecar belongs to the agent's session; null when there is nothing to compare.
  pub session_match: Option<bool>,
  /// 通知の記録の持ち主を見分けるために watch が使う。list の出力の鍵には含めない。
  /// Used by watch to tell whose notification record this is; not part of the list output.
  #[serde(skip)]
  pub session_id: Option<String>,
}

fn is_stale(updated_at: Option<&str>, now: DateTime<Utc>) -> bool {
  match updated_at.and_then(|text| DateTime::parse_from_rfc3339(text).ok()) {
    Some(time) => {
      now.signed_duration_since(time.with_timezone(&Utc)) > Duration::minutes(STALE_AFTER_MINUTES)
    }
    // 時刻が読めない値は新しいと言えないので、古い側に倒す
    // A value without a readable time cannot be called fresh
    None => true,
  }
}

/// sidecar が agent の session のものかを判定する。同じ pane で新しい session が最初の statusline の
/// 更新より前に始まると、前の session の sidecar が残っている。session id は裏の job に乗ると TUI 側と
/// backend 側で違うことがあるので、transcript_path のファイル名も見る。それでも誤って false になりうる。
/// Tells whether a sidecar belongs to the agent's session. A new session starting before its first
/// statusline update finds the previous sidecar. Session ids can differ between the TUI and backend
/// sides on a background job, so the transcript file name counts too; a false can still be wrong.
fn session_match(agent_session: Option<&str>, sidecar: &Sidecar) -> Option<bool> {
  let agent_session = agent_session?;
  let session_id = sidecar.session_id.as_deref()?;
  if session_id == agent_session {
    return Some(true);
  }
  let transcript = sidecar
    .transcript_path
    .as_deref()
    .map(Path::new)
    .and_then(Path::file_stem);
  Some(transcript.is_some_and(|stem| stem == agent_session))
}

pub fn join(agent: &Agent, sidecar: &SidecarRead, now: DateTime<Utc>) -> Row {
  let mut row = Row {
    name: agent.name.clone(),
    pane_id: agent.pane_id.clone(),
    agent_status: agent.agent_status.clone(),
    cwd: agent.cwd.clone(),
    pct: None,
    ctx_tokens: None,
    context_window_size: None,
    model: None,
    last_turn_at: None,
    stale: false,
    note: None,
    session_match: None,
    session_id: None,
  };
  // pane には前の Claude の sidecar が残っていることがある。stale は古さしか示さないので、
  // 持ち主が違う agent に結合すると、別の使用率とモデルを報告してしまう
  // A pane can hold a sidecar left by an earlier Claude. stale only tells age, so joining it to
  // another kind of agent would report someone else's usage and model
  if !agent.is_claude() {
    row.note = Some("not a claude agent".to_string());
    return row;
  }
  match sidecar {
    SidecarRead::Found(sidecar) => {
      row.session_match = session_match(agent.session_value(), sidecar);
      row.session_id = sidecar.session_id.clone();
      row.pct = sidecar.pct();
      row.ctx_tokens = sidecar.total_input_tokens;
      row.context_window_size = sidecar.context_window_size;
      row.model = sidecar.model().map(str::to_string);
      row.last_turn_at = sidecar.updated_at.clone();
      row.stale = is_stale(sidecar.updated_at.as_deref(), now);
    }
    SidecarRead::Missing => row.note = Some("no sidecar".to_string()),
    SidecarRead::Unreadable => row.note = Some("unreadable sidecar".to_string()),
  }
  row
}

pub fn collect_rows(
  herdr: &dyn Herdr,
  panes_dir: &Path,
  now: DateTime<Utc>,
) -> Result<Vec<Row>, String> {
  let agents = list_agents(herdr)?;
  Ok(
    agents
      .iter()
      .map(|agent| join(agent, &read_sidecar(panes_dir, &agent.pane_id), now))
      .collect(),
  )
}

pub fn json_lines(rows: &[Row]) -> Result<String, String> {
  let mut text = String::new();
  for row in rows {
    let line = serde_json::to_string(row).map_err(|e| format!("JSON を書けない: {e}"))?;
    text.push_str(&line);
    text.push('\n');
  }
  Ok(text)
}

fn clock<Tz: TimeZone>(updated_at: &str, tz: &Tz) -> Option<String>
where
  Tz::Offset: Display,
{
  let time = DateTime::parse_from_rfc3339(updated_at).ok()?;
  Some(time.with_timezone(tz).format("%H:%M").to_string())
}

/// 人が読む表。名前の無い agent は pane id で見分ける。
/// A table for people. Unnamed agents are identified by their pane id.
pub fn table<Tz: TimeZone>(rows: &[Row], tz: &Tz) -> String
where
  Tz::Offset: Display,
{
  let mut lines = vec![["NAME", "STATUS", "PCT", "UPDATED"].map(str::to_string)];
  for row in rows {
    let updated = row
      .last_turn_at
      .as_deref()
      .and_then(|text| clock(text, tz))
      .unwrap_or_else(|| "-".to_string());
    lines.push([
      row.name.clone().unwrap_or_else(|| row.pane_id.clone()),
      row.agent_status.clone().unwrap_or_else(|| "-".to_string()),
      row.pct.map_or_else(
        || "-".to_string(),
        |pct| {
          let mark = if row.session_match == Some(false) {
            " (session?)"
          } else {
            ""
          };
          format!("{pct}%{mark}")
        },
      ),
      if row.stale {
        format!("{updated} (stale)")
      } else {
        updated
      },
    ]);
  }

  let mut widths = [0; 4];
  for line in &lines {
    for (width, cell) in widths.iter_mut().zip(line) {
      *width = (*width).max(cell.chars().count());
    }
  }

  let mut text = String::new();
  for line in &lines {
    let cells: Vec<String> = line
      .iter()
      .zip(widths)
      .map(|(cell, width)| format!("{cell:<width$}"))
      .collect();
    text.push_str(cells.join("  ").trim_end());
    text.push('\n');
  }
  text
}

/// UserPromptSubmit の hook が stdin に渡す JSON のうち、session の照合に使う鍵。
/// The keys of the UserPromptSubmit hook's stdin JSON used to match a session.
#[derive(Debug, Default, Deserialize)]
pub struct HookInput {
  pub session_id: Option<String>,
  pub transcript_path: Option<String>,
}

impl HookInput {
  /// 照合の材料がある JSON だけを受ける。手で `herdr-ctx self` を打ったときは stdin に JSON が無い。
  /// Accepts only JSON that can be matched. A manual `herdr-ctx self` has no JSON on stdin.
  pub fn parse(text: &str) -> Option<Self> {
    let input: Self = serde_json::from_str(text).ok()?;
    (input.session_id.is_some() || input.transcript_path.is_some()).then_some(input)
  }
}

fn same(left: Option<&str>, right: Option<&str>) -> bool {
  left.is_some() && left == right
}

/// sidecar が hook の session のものかを判定する。pane id は場所しか示さないので、同じ pane で新しい
/// session が最初の statusline の更新より前に prompt を送ると、前の session の sidecar が残っている。
/// transcript_path を第 2 の鍵にするのは、裏の job に乗った session では TUI 側と backend 側で
/// session id が違うことがあり、statusline がどちらを受け取るかは確かめられていないから。
/// Tells whether a sidecar belongs to the hook's session. A pane id only names a place, so a new
/// session prompting before its first statusline update still finds the previous sidecar.
/// transcript_path is the second key because a session on a background job can have different
/// session ids on the TUI and backend sides, and which one the statusline receives is unverified.
fn belongs_to(sidecar: &Sidecar, hook: &HookInput) -> bool {
  same(sidecar.session_id.as_deref(), hook.session_id.as_deref())
    || same(
      sidecar.transcript_path.as_deref(),
      hook.transcript_path.as_deref(),
    )
}

/// 使用率の 1 行の後に足す助言。窓のずれの行は、30% の助言の後に足す。
/// The advice lines after the usage line. The window drift line follows the 30% advice.
fn advice(name: Option<&str>, pct: u32, window: Option<u64>) -> Vec<&'static str> {
  let role = Role::of(name);
  let mut lines = Vec::new();
  match role {
    Role::Commander if pct >= COMMANDER_LIMIT => lines.push(COMMANDER_ADVICE),
    Role::Worker if pct >= WORKER_LIMIT => lines.push(WORKER_ADVICE),
    _ => {}
  }
  if window_drift(role, pct, window) {
    lines.push(WINDOW_DRIFT_ADVICE);
  }
  lines
}

/// self の出力。None は「何も出さない」を表す。hook の主の価値は 1 行目の使用率で、助言は従なので、
/// 役割を読むための herdr が失敗しても 1 行目は出し、助言だけを省いて理由を stderr に書く。
/// Output of self; None means print nothing. The hook's main value is the usage line and advice is
/// secondary, so a herdr failure while reading the role keeps the line and only drops the advice.
pub fn self_report<Tz: TimeZone>(
  herdr: &dyn Herdr,
  panes_dir: &Path,
  pane_id: Option<&str>,
  hook: Option<&HookInput>,
  tz: &Tz,
) -> Option<String>
where
  Tz::Offset: Display,
{
  let pane_id = pane_id?;
  let SidecarRead::Found(sidecar) = read_sidecar(panes_dir, pane_id) else {
    return None;
  };
  if hook.is_some_and(|hook| !belongs_to(&sidecar, hook)) {
    eprintln!("herdr-ctx: sidecar は別の session のもの");
    return None;
  }
  let pct = sidecar.pct()?;

  let model = sidecar.model().unwrap_or("?");
  let as_of = sidecar
    .updated_at
    .as_deref()
    .and_then(|text| clock(text, tz))
    .unwrap_or_else(|| "?".to_string());
  let mut text = format!("context {pct}% (pane {pane_id}, model {model}, as of {as_of})\n");

  // 役割が要るのは助言を足す可能性があるときだけ。hook は毎ターン走るので、下回る間は herdr を呼ばない。
  // 分母が 1M より大きいモデルでは、窓のずれの境界が 30% より下に来るので、境界も条件に入れる
  // The role only matters when advice may follow. The hook runs every turn, so skip herdr below it.
  // With a denominator above 1M the drift bound falls under 30%, so the bound counts too
  let window = sidecar.context_window_size;
  if pct >= WORKER_LIMIT.min(COMMANDER_LIMIT) || beyond_worker_window(pct, window) {
    match get_agent(herdr, pane_id) {
      Ok(agent) => {
        for line in advice(agent.name.as_deref(), pct, window) {
          text.push_str(line);
          text.push('\n');
        }
      }
      Err(reason) => eprintln!("herdr-ctx: {reason}"),
    }
  }
  Some(text)
}

#[cfg(test)]
mod tests {
  use super::*;
  use crate::herdr::AgentSession;
  use crate::sidecar::sidecar_path;
  use crate::testutil::{temp_dir, FakeHerdr, AGENT_GET_JSON, AGENT_LIST_JSON};
  use std::fs;

  fn now() -> DateTime<Utc> {
    DateTime::parse_from_rfc3339("2026-11-05T12:40:00Z")
      .unwrap()
      .with_timezone(&Utc)
  }

  fn agent() -> Agent {
    Agent {
      pane_id: "w3C:p1W".to_string(),
      agent: Some("claude".to_string()),
      agent_session: Some(AgentSession {
        value: Some("session-a".to_string()),
      }),
      name: Some("commander-dotfiles".to_string()),
      agent_status: Some("working".to_string()),
      cwd: Some("/home/archie/dotfiles".to_string()),
    }
  }

  fn sidecar(updated_at: &str) -> Sidecar {
    Sidecar {
      session_id: Some("session-a".to_string()),
      transcript_path: Some("/t/a.jsonl".to_string()),
      used_percentage: Some(62.0),
      context_window_size: Some(1_000_000),
      total_input_tokens: Some(620_000),
      model_id: Some("claude-fable-5-1".to_string()),
      model_name: Some("Fable 5.1".to_string()),
      updated_at: Some(updated_at.to_string()),
    }
  }

  fn write_sidecar(dir: &Path, pane_id: &str, pct: u32) {
    let text = format!(
      r#"{{"pane_id":"{pane_id}","used_percentage":{pct},"model_name":"Fable 5.1","updated_at":"2026-11-05T12:34:56Z"}}"#
    );
    fs::write(sidecar_path(dir, pane_id), text).unwrap();
  }

  #[test]
  fn join_without_a_sidecar_keeps_the_agent_with_a_note() {
    let row = join(&agent(), &SidecarRead::Missing, now());
    assert_eq!(row.name.as_deref(), Some("commander-dotfiles"));
    assert_eq!(row.pct, None);
    assert_eq!(row.note.as_deref(), Some("no sidecar"));
    assert!(!row.stale);
  }

  #[test]
  fn join_with_an_unreadable_sidecar_keeps_the_agent_with_a_note() {
    let row = join(&agent(), &SidecarRead::Unreadable, now());
    assert_eq!(row.pct, None);
    assert_eq!(row.note.as_deref(), Some("unreadable sidecar"));
  }

  #[test]
  fn join_does_not_attach_a_leftover_sidecar_to_another_kind_of_agent() {
    let mut copilot = agent();
    copilot.agent = Some("copilot".to_string());
    let found = SidecarRead::Found(sidecar("2026-11-05T12:34:56Z"));
    let row = join(&copilot, &found, now());
    assert_eq!(row.name.as_deref(), Some("commander-dotfiles"));
    assert_eq!(row.pct, None);
    assert_eq!(row.ctx_tokens, None);
    assert_eq!(row.context_window_size, None);
    assert_eq!(row.model, None);
    assert_eq!(row.last_turn_at, None);
    assert_eq!(row.session_id, None);
    assert!(!row.stale);
    assert_eq!(row.note.as_deref(), Some("not a claude agent"));
  }

  #[test]
  fn join_fills_the_row_from_a_fresh_sidecar() {
    let found = SidecarRead::Found(sidecar("2026-11-05T12:34:56Z"));
    let row = join(&agent(), &found, now());
    assert_eq!(row.pct, Some(62));
    assert_eq!(row.ctx_tokens, Some(620_000));
    assert_eq!(row.context_window_size, Some(1_000_000));
    assert_eq!(row.model.as_deref(), Some("Fable 5.1"));
    assert_eq!(row.last_turn_at.as_deref(), Some("2026-11-05T12:34:56Z"));
    assert_eq!(row.session_id.as_deref(), Some("session-a"));
    assert_eq!(row.session_match, Some(true));
    assert!(!row.stale);
    assert_eq!(row.note, None);
  }

  #[test]
  fn join_marks_an_old_sidecar_stale_but_keeps_the_value() {
    let found = SidecarRead::Found(sidecar("2026-11-05T12:29:59Z"));
    let row = join(&agent(), &found, now());
    assert!(row.stale);
    assert_eq!(row.pct, Some(62));
  }

  #[test]
  fn exactly_ten_minutes_is_not_stale_yet() {
    assert!(!is_stale(Some("2026-11-05T12:30:00Z"), now()));
  }

  #[test]
  fn an_unreadable_time_counts_as_stale() {
    assert!(is_stale(Some("yesterday"), now()));
    assert!(is_stale(None, now()));
  }

  #[test]
  fn json_lines_has_one_object_per_agent_with_every_key() {
    let dir = temp_dir("json-lines");
    write_sidecar(&dir, "w3C:p1W", 62);
    write_sidecar(&dir, "w3U:p1", 70);
    let rows = collect_rows(&FakeHerdr::with_list(AGENT_LIST_JSON), &dir, now()).unwrap();
    let text = json_lines(&rows).unwrap();

    let lines: Vec<&str> = text.lines().collect();
    assert_eq!(lines.len(), 3);

    let first: serde_json::Value = serde_json::from_str(lines[0]).unwrap();
    assert_eq!(first["name"], "commander-dotfiles");
    assert_eq!(first["pct"], 62);
    assert_eq!(first["stale"], false);
    assert!(first["note"].is_null());

    let second: serde_json::Value = serde_json::from_str(lines[1]).unwrap();
    assert!(second["name"].is_null());
    assert!(second["pct"].is_null());
    assert_eq!(second["note"], "no sidecar");

    let third: serde_json::Value = serde_json::from_str(lines[2]).unwrap();
    assert!(third["pct"].is_null());
    assert_eq!(third["note"], "not a claude agent");

    let keys = [
      "name",
      "pane_id",
      "agent_status",
      "cwd",
      "pct",
      "ctx_tokens",
      "context_window_size",
      "model",
      "last_turn_at",
      "stale",
      "note",
      "session_match",
    ];
    let object = second.as_object().unwrap();
    assert_eq!(object.len(), keys.len());
    for key in keys {
      assert!(object.contains_key(key), "{key}");
    }
  }

  #[test]
  fn table_shows_name_status_pct_and_time() {
    let found = SidecarRead::Found(sidecar("2026-11-05T12:34:56Z"));
    let mut unnamed = agent();
    unnamed.name = None;
    let rows = vec![
      join(&agent(), &found, now()),
      join(&unnamed, &SidecarRead::Missing, now()),
    ];
    let text = table(&rows, &Utc);
    let lines: Vec<&str> = text.lines().collect();
    assert_eq!(lines[0], "NAME                STATUS   PCT  UPDATED");
    assert_eq!(lines[1], "commander-dotfiles  working  62%  12:34");
    assert_eq!(lines[2], "w3C:p1W             working  -    -");
  }

  #[test]
  fn table_marks_a_sidecar_of_another_session_and_keeps_the_value() {
    let mut other = sidecar("2026-11-05T12:34:56Z");
    other.session_id = Some("session-old".to_string());
    other.transcript_path = Some("/t/session-old.jsonl".to_string());
    let row = join(&agent(), &SidecarRead::Found(other), now());
    assert_eq!(row.session_match, Some(false));
    assert_eq!(row.pct, Some(62));
    assert!(table(&[row], &Utc).contains("62% (session?)"));
  }

  #[test]
  fn table_flags_stale_rows() {
    let found = SidecarRead::Found(sidecar("2026-11-05T12:00:00Z"));
    let text = table(&[join(&agent(), &found, now())], &Utc);
    assert!(text.contains("12:00 (stale)"), "{text}");
  }

  #[test]
  fn self_is_silent_without_a_pane_or_a_usable_sidecar() {
    let dir = temp_dir("self-silent");
    let herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    assert_eq!(self_report(&herdr, &dir, None, None, &Utc), None);
    assert_eq!(self_report(&herdr, &dir, Some("w1:p1"), None, &Utc), None);

    fs::write(sidecar_path(&dir, "w1:p1"), "{broken").unwrap();
    assert_eq!(self_report(&herdr, &dir, Some("w1:p1"), None, &Utc), None);

    fs::write(sidecar_path(&dir, "w1:p1"), r#"{"used_percentage":null}"#).unwrap();
    assert_eq!(self_report(&herdr, &dir, Some("w1:p1"), None, &Utc), None);
  }

  #[test]
  fn self_prints_one_line_below_the_limit_without_calling_herdr() {
    let dir = temp_dir("self-line");
    write_sidecar(&dir, "w3C:p1W", 49);
    let mut herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    herdr.get = Err("must not be called".to_string());
    let text = self_report(&herdr, &dir, Some("w3C:p1W"), None, &Utc).unwrap();
    assert_eq!(
      text,
      "context 49% (pane w3C:p1W, model Fable 5.1, as of 12:34)\n"
    );
  }

  fn report_for(name: &str, pct: u32) -> String {
    let dir = temp_dir(&format!("self-{name}-{pct}"));
    write_sidecar(&dir, "w3C:p1W", pct);
    let mut herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    herdr.get = Ok(AGENT_GET_JSON.replace("commander-dotfiles", name));
    self_report(&herdr, &dir, Some("w3C:p1W"), None, &Utc).unwrap()
  }

  /// 分母(context_window_size)を持つ sidecar で self を走らせる。
  /// Runs self on a sidecar that carries a denominator (context_window_size).
  fn report_in_window(name: &str, pct: u32, window: u64) -> String {
    let dir = temp_dir(&format!("self-window-{name}-{pct}-{window}"));
    let text = format!(
      r#"{{"used_percentage":{pct},"context_window_size":{window},"model_name":"Fable 5.1","updated_at":"2026-11-05T12:34:56Z"}}"#
    );
    fs::write(sidecar_path(&dir, "w3C:p1W"), text).unwrap();
    let mut herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    herdr.get = Ok(AGENT_GET_JSON.replace("commander-dotfiles", name));
    self_report(&herdr, &dir, Some("w3C:p1W"), None, &Utc).unwrap()
  }

  #[test]
  fn a_worker_past_400k_tokens_is_told_its_window_is_not_400k() {
    let below = report_in_window("claude-herdr-ctx-gauge", 39, 1_000_000);
    assert_eq!(below.lines().skip(1).collect::<Vec<_>>(), [WORKER_ADVICE]);
    let above = report_in_window("claude-herdr-ctx-gauge", 40, 1_000_000);
    assert_eq!(
      above.lines().skip(1).collect::<Vec<_>>(),
      [WORKER_ADVICE, WINDOW_DRIFT_ADVICE]
    );
  }

  #[test]
  fn the_drift_line_differs_from_the_thirty_percent_line() {
    assert_ne!(WINDOW_DRIFT_ADVICE, WORKER_ADVICE);
    assert!(WINDOW_DRIFT_ADVICE.contains("400k"));
    assert!(!WORKER_ADVICE.contains("400k"));
  }

  #[test]
  fn a_commander_is_never_told_about_the_worker_window() {
    let text = report_in_window("commander-dotfiles", 70, 1_000_000);
    assert_eq!(text.lines().skip(1).collect::<Vec<_>>(), [COMMANDER_ADVICE]);
    assert!(!window_drift(Role::Commander, 99, Some(1_000_000)));
  }

  #[test]
  fn the_drift_bound_follows_the_denominator() {
    assert!(!window_drift(Role::Worker, 39, Some(1_000_000)));
    assert!(window_drift(Role::Worker, 40, Some(1_000_000)));
    // 窓が 400k 以下のモデルは判定しない / a window of 400k or less is not judged
    assert!(!window_drift(Role::Worker, 100, Some(400_000)));
    assert!(!window_drift(Role::Worker, 100, Some(200_000)));
    assert!(window_drift(Role::Worker, 20, Some(2_000_000)));
    // 分母が無ければ判定しない / no denominator, no verdict
    assert!(!window_drift(Role::Worker, 99, None));
  }

  #[test]
  fn self_asks_herdr_below_thirty_when_the_drift_bound_is_lower() {
    let text = report_in_window("claude-herdr-ctx-gauge", 20, 2_000_000);
    assert_eq!(
      text.lines().skip(1).collect::<Vec<_>>(),
      [WINDOW_DRIFT_ADVICE]
    );
  }

  #[test]
  fn roles_get_their_default_notice_thresholds_from_the_limits() {
    assert_eq!(Role::of(Some("commander-dotfiles")), Role::Commander);
    assert_eq!(Role::of(Some("claude-herdr-ctx-gauge")), Role::Worker);
    assert_eq!(Role::of(None), Role::Worker);
    assert_eq!(
      Role::Commander.thresholds(),
      [COMMANDER_LIMIT, COMMANDER_OVERDUE]
    );
    assert_eq!(Role::Worker.thresholds(), [WORKER_LIMIT]);
  }

  #[test]
  fn commander_gets_the_handover_line_from_sixty() {
    assert_eq!(report_for("commander-dotfiles", 59).lines().count(), 1);
    let text = report_for("commander-dotfiles", 60);
    assert_eq!(text.lines().nth(1), Some(COMMANDER_ADVICE));
  }

  #[test]
  fn worker_gets_the_consult_line_from_thirty() {
    assert_eq!(report_for("claude-herdr-ctx-gauge", 29).lines().count(), 1);
    let text = report_for("claude-herdr-ctx-gauge", 30);
    assert_eq!(text.lines().nth(1), Some(WORKER_ADVICE));
  }

  #[test]
  fn an_unnamed_agent_counts_as_a_worker() {
    assert_eq!(advice(None, 30, None), [WORKER_ADVICE]);
    assert!(advice(None, 29, None).is_empty());
  }

  fn identified(session_id: Option<&str>, transcript_path: Option<&str>) -> Sidecar {
    Sidecar {
      session_id: session_id.map(str::to_string),
      transcript_path: transcript_path.map(str::to_string),
      ..Sidecar::default()
    }
  }

  fn hook(session_id: Option<&str>, transcript_path: Option<&str>) -> HookInput {
    HookInput {
      session_id: session_id.map(str::to_string),
      transcript_path: transcript_path.map(str::to_string),
    }
  }

  fn matched(
    agent_session: Option<&str>,
    session_id: Option<&str>,
    transcript_path: Option<&str>,
  ) -> Option<bool> {
    session_match(agent_session, &identified(session_id, transcript_path))
  }

  #[test]
  fn the_same_session_id_is_a_match() {
    assert_eq!(matched(Some("a"), Some("a"), None), Some(true));
  }

  #[test]
  fn a_different_session_id_and_transcript_is_a_mismatch() {
    assert_eq!(
      matched(Some("a"), Some("b"), Some("/t/b.jsonl")),
      Some(false)
    );
    assert_eq!(matched(Some("a"), Some("b"), None), Some(false));
  }

  #[test]
  fn a_transcript_file_name_can_match_the_agent_session() {
    assert_eq!(
      matched(Some("a"), Some("b"), Some("/t/a.jsonl")),
      Some(true)
    );
  }

  #[test]
  fn a_missing_id_gives_no_verdict() {
    assert_eq!(matched(Some("a"), None, Some("/t/a.jsonl")), None);
    assert_eq!(matched(None, Some("a"), Some("/t/a.jsonl")), None);
  }

  #[test]
  fn a_matching_session_id_is_enough() {
    let sidecar = identified(Some("a"), Some("/t/a.jsonl"));
    assert!(belongs_to(&sidecar, &hook(Some("a"), Some("/t/b.jsonl"))));
  }

  #[test]
  fn a_matching_transcript_path_covers_a_different_session_id() {
    let sidecar = identified(Some("a"), Some("/t/a.jsonl"));
    assert!(belongs_to(&sidecar, &hook(Some("b"), Some("/t/a.jsonl"))));
  }

  #[test]
  fn a_matching_transcript_path_covers_a_missing_session_id() {
    let sidecar = identified(None, Some("/t/a.jsonl"));
    assert!(belongs_to(&sidecar, &hook(Some("a"), Some("/t/a.jsonl"))));
  }

  #[test]
  fn no_matching_key_means_another_session() {
    let sidecar = identified(Some("a"), Some("/t/a.jsonl"));
    assert!(!belongs_to(&sidecar, &hook(Some("b"), Some("/t/b.jsonl"))));
    assert!(!belongs_to(&sidecar, &hook(Some("b"), None)));
    assert!(!belongs_to(&identified(None, None), &hook(Some("a"), None)));
  }

  #[test]
  fn hook_input_needs_json_with_a_key_to_match() {
    assert!(HookInput::parse("").is_none());
    assert!(HookInput::parse("not json").is_none());
    assert!(HookInput::parse("{}").is_none());
    assert!(HookInput::parse(r#"{"session_id":"a","prompt":"x"}"#).is_some());
    assert!(HookInput::parse(r#"{"transcript_path":"/t/a.jsonl"}"#).is_some());
  }

  #[test]
  fn self_prints_nothing_for_a_sidecar_of_another_session() {
    let dir = temp_dir("self-other-session");
    write_sidecar(&dir, "w3C:p1W", 62);
    let herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    let other = hook(Some("session-b"), Some("/t/b.jsonl"));
    assert_eq!(
      self_report(&herdr, &dir, Some("w3C:p1W"), Some(&other), &Utc),
      None
    );
  }

  #[test]
  fn self_keeps_the_usage_line_when_herdr_fails_above_the_limit() {
    let dir = temp_dir("self-herdr-fails");
    write_sidecar(&dir, "w3C:p1W", 62);
    let mut herdr = FakeHerdr::with_list(AGENT_LIST_JSON);
    herdr.get = Err("no herdr server is running".to_string());
    let text = self_report(&herdr, &dir, Some("w3C:p1W"), None, &Utc).unwrap();
    assert_eq!(
      text,
      "context 62% (pane w3C:p1W, model Fable 5.1, as of 12:34)\n"
    );
  }
}
