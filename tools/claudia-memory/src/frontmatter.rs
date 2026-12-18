//! frontmatter の最小の読み書き。YAML の実装ではない。
//! 1 行に 1 つの `key: value` と、`metadata:` 直下の 2 スペース字下げの `key: value` だけを扱う。
//! 索引を作る build_memory_index.py と同じ読み方にそろえてある。触らない行は、1 文字も変えずに書き戻す。
//! AgentMemory の外のノートを読む `Fields` だけは、読み落としの無い側に倒した、別の読み方をする。
//!
//! A minimal frontmatter reader and writer; not a YAML implementation.
//! It handles one `key: value` per line plus the two-space-indented keys right under `metadata:`,
//! matching how build_memory_index.py reads them. Lines it does not touch are written back verbatim.
//! `Fields`, which reads notes outside AgentMemory, alone reads differently, erring on the side of missing nothing.

/// 記憶のファイルを、frontmatter の行と本文に分けたもの。
/// A memory file split into its frontmatter lines and its body.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Document {
  /// frontmatter。無いファイルでは None。 / The frontmatter; None when the file has none.
  front: Option<Front>,
  /// 閉じの `---` の行より後ろ。frontmatter が無いファイルでは全文。
  /// Everything after the closing `---` line; the whole text when there is no frontmatter.
  body: String,
}

/// frontmatter の中身。行は、改行の文字 (LF か CRLF) を元のまま持つ。触らない行を 1 バイトも変えずに書き戻すためである。
/// The frontmatter. Each line keeps its own line ending (LF or CRLF), so untouched lines are written back
/// byte for byte.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Front {
  /// 開きの `---` の行 (改行を含む)。 / The opening fence line, line ending included.
  open: String,
  lines: Vec<Line>,
  /// 閉じの `---` の行 (改行を含む。ファイルの末尾なら改行が無いこともある)。
  /// The closing fence line, with its line ending (absent when the file ends there).
  close: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Line {
  text: String,
  eol: String,
}

/// 行が属する場所。 / Where a frontmatter line sits.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Place {
  Top,
  Metadata,
}

fn unquote(value: &str) -> &str {
  let value = value.trim();
  let bytes = value.as_bytes();
  if bytes.len() >= 2
    && bytes[0] == bytes[bytes.len() - 1]
    && (bytes[0] == b'"' || bytes[0] == b'\'')
  {
    &value[1..value.len() - 1]
  } else {
    value
  }
}

/// 1 行を、中身と改行の文字に分ける。 / Splits a line into its text and its line ending.
fn split_eol(piece: &str) -> (&str, &str) {
  let text = piece.trim_end_matches(['\n', '\r']);
  (text, &piece[text.len()..])
}

/// `prefix` + `key:` で始まる行なら、値 (コロンの後ろ) を返す。
/// Returns the value after the colon when the line starts with `prefix` + `key:`.
fn value_of<'a>(line: &'a str, prefix: &str, key: &str) -> Option<&'a str> {
  let rest = line
    .strip_prefix(prefix)?
    .strip_prefix(key)?
    .strip_prefix(':')?;
  if rest.is_empty() || rest.starts_with(' ') {
    Some(rest)
  } else {
    None
  }
}

fn is_top_level_key(line: &str) -> bool {
  line
    .chars()
    .next()
    .map(|c| c.is_ascii_alphabetic() || c == '_')
    .unwrap_or(false)
    && line.contains(':')
}

impl Document {
  pub fn parse(text: &str) -> Document {
    let mut pieces = text.split_inclusive('\n');
    let without_frontmatter = || Document {
      front: None,
      body: text.to_string(),
    };
    let Some(open) = pieces.next() else {
      return without_frontmatter();
    };
    if open.trim_end() != "---" {
      return without_frontmatter();
    }
    let mut offset = open.len();
    let mut lines = Vec::new();
    for piece in pieces {
      offset += piece.len();
      if piece.trim_end() == "---" {
        return Document {
          front: Some(Front {
            open: open.to_string(),
            lines,
            close: piece.to_string(),
          }),
          body: text[offset..].to_string(),
        };
      }
      let (line, eol) = split_eol(piece);
      lines.push(Line {
        text: line.to_string(),
        eol: eol.to_string(),
      });
    }
    // 閉じの `---` が無いものは、frontmatter として扱わない。
    // Without a closing fence the file is treated as having no frontmatter.
    without_frontmatter()
  }

  pub fn has_frontmatter(&self) -> bool {
    self.front.is_some()
  }

  pub fn body(&self) -> &str {
    &self.body
  }

  pub fn set_body(&mut self, body: String) {
    self.body = body;
  }

  /// `key` の行の位置と場所。最上位を先に探し、無ければ `metadata:` の下を探す。
  /// The index and place of the line for `key`: top level first, then under `metadata:`.
  fn find(&self, key: &str) -> Option<(usize, Place)> {
    let lines = &self.front.as_ref()?.lines;
    if let Some(i) = lines
      .iter()
      .position(|line| value_of(&line.text, "", key).is_some())
    {
      return Some((i, Place::Top));
    }
    let mut in_metadata = false;
    for (i, line) in lines.iter().enumerate() {
      if is_top_level_key(&line.text) {
        in_metadata = value_of(&line.text, "", "metadata")
          .map(|v| v.trim().is_empty())
          .unwrap_or(false);
      } else if in_metadata && value_of(&line.text, "  ", key).is_some() {
        return Some((i, Place::Metadata));
      }
    }
    None
  }

  /// `key` の値。最上位にあればそれを、無ければ `metadata:` の下の値を返す。空の値は無いものとして扱う。
  /// The value of `key`, from the top level or else from under `metadata:`; empty values count as absent.
  pub fn get(&self, key: &str) -> Option<&str> {
    let (i, place) = self.find(key)?;
    let line = &self.front.as_ref()?.lines[i].text;
    let prefix = match place {
      Place::Top => "",
      Place::Metadata => "  ",
    };
    let value = unquote(value_of(line, prefix, key)?);
    if value.is_empty() {
      None
    } else {
      Some(value)
    }
  }

  /// `key` の値を書く。行が既にあれば、その場所 (最上位か `metadata:` の下) で置き換え、その行の改行の文字は保つ。
  /// 無ければ最上位に足す。`metadata:` の行があるときは、その手前に足す。足す行の改行の文字は、開きの `---` の行に合わせる。
  /// frontmatter が無いファイルには何もしないで false を返す。
  ///
  /// Writes the value of `key`, replacing the line where it already is (top level or under `metadata:`) and
  /// keeping that line's ending. A missing key is added at the top level, before the `metadata:` line when
  /// there is one, with the line ending of the opening fence.
  /// Returns false, changing nothing, when the file has no frontmatter.
  pub fn set(&mut self, key: &str, value: &str) -> bool {
    let found = self.find(key);
    let Some(front) = self.front.as_mut() else {
      return false;
    };
    match found {
      Some((i, Place::Top)) => front.lines[i].text = format!("{key}: {value}"),
      Some((i, Place::Metadata)) => front.lines[i].text = format!("  {key}: {value}"),
      None => {
        let at = front
          .lines
          .iter()
          .position(|line| value_of(&line.text, "", "metadata").is_some())
          .unwrap_or(front.lines.len());
        let eol = match split_eol(&front.open).1 {
          "" => "\n",
          eol => eol,
        };
        front.lines.insert(
          at,
          Line {
            text: format!("{key}: {value}"),
            eol: eol.to_string(),
          },
        );
      }
    }
    true
  }

  pub fn render(&self) -> String {
    let Some(front) = &self.front else {
      return self.body.clone();
    };
    let mut out = front.open.clone();
    for line in &front.lines {
      out.push_str(&line.text);
      out.push_str(&line.eol);
    }
    out.push_str(&front.close);
    out.push_str(&self.body);
    out
  }
}

/// AgentMemory の外のノートの frontmatter を、読み落としの無い側に倒して読む。`Document` とは読み方が違う。
/// 読ませない印 (`remote_read`) を読み落とすと、読ませないノートが外へ出るためである。
/// - 先頭の BOM と空の行を飛ばしてから、開きの `---` を探す。
/// - 閉じの `---` が無いときは、残りの全部の行を frontmatter として扱う。
/// - コロンの前の空白 (`key :`) と、引用符で囲んだキーも拾う。
/// - 行の区切りには、LF と CRLF のほかに、CR だけの改行も数える。
///
/// Reads the frontmatter of a note outside AgentMemory, erring on the side of missing nothing; it reads
/// differently from `Document`, because missing the do-not-serve mark (`remote_read`) would let a note out.
/// - A leading BOM and blank lines are skipped before looking for the opening `---`.
/// - Without a closing `---`, every remaining line is treated as frontmatter.
/// - Keys with a space before the colon (`key :`) and quoted keys are recognized.
/// - Lines end at LF, CRLF, and a lone CR too.
#[derive(Debug)]
pub struct Fields<'a> {
  lines: Vec<&'a str>,
}

/// `key: value` の行を、キーと値に分ける。キーは引用符と前後の空白を外す。
/// Splits a `key: value` line, stripping quotes and surrounding spaces from the key.
fn key_and_value(line: &str) -> Option<(&str, &str)> {
  let (key, value) = line.split_once(':')?;
  Some((unquote(key), value))
}

/// 行が、ちょうど `key: value` の形か。前後の空白と、キーと値を囲む引用符は許す。値は大文字小文字を問わない。
/// Whether the line is exactly `key: value`; surrounding spaces and quotes around the key and the value are
/// allowed, and the value ignores ASCII case.
pub fn is_exactly(line: &str, key: &str, value: &str) -> bool {
  key_and_value(line.trim())
    .is_some_and(|(k, v)| k == key && unquote(v).eq_ignore_ascii_case(value))
}

impl<'a> Fields<'a> {
  pub fn parse(text: &'a str) -> Fields<'a> {
    let text = text.strip_prefix('\u{feff}').unwrap_or(text);
    // CR だけの改行も行の区切りにする。CRLF は、間に空の行が 1 つ挟まるだけで、frontmatter の読み方は変わらない。
    // A lone CR ends a line too; a CRLF only adds an empty line in between, which changes nothing here.
    let mut lines = text
      .split(['\n', '\r'])
      .skip_while(|line| line.trim().is_empty());
    if lines.next().map(str::trim_end) != Some("---") {
      return Fields { lines: Vec::new() };
    }
    Fields {
      lines: lines.take_while(|line| line.trim_end() != "---").collect(),
    }
  }

  /// `key` の行の値 (引用符を外したもの) を、字下げの深さに関わらず、すべて返す。
  /// Every value (unquoted) of a `key` line, at any indentation.
  pub fn values(&self, key: &str) -> Vec<&'a str> {
    self
      .lines
      .iter()
      .filter_map(|line| key_and_value(line.trim_start()))
      .filter(|(k, _)| *k == key)
      .map(|(_, value)| unquote(value))
      .collect()
  }

  /// 大文字小文字を区別せずに `word` の字を含む行を、すべて返す。行の形 (キーかどうか) は問わない。
  /// 行ごとに、値が次の行へ続いているか (`is_continued`) を添える。
  /// Every line that contains `word`, ignoring ASCII case, whatever shape the line has, each with whether
  /// its value runs on into the following lines (`is_continued`).
  pub fn lines_mentioning(&self, word: &str) -> Vec<(&'a str, bool)> {
    let word = word.to_ascii_lowercase();
    self
      .lines
      .iter()
      .enumerate()
      .filter(|(_, line)| line.to_ascii_lowercase().contains(&word))
      .map(|(i, line)| (*line, self.is_continued(i)))
      .collect()
  }

  /// `at` の行の値が、次の行へ続いているか。空の行とコメントだけの行を飛ばし、その次の行が字下げされていれば、
  /// 続いているとみなす。YAML では、`key: true` の次の字下げした `false` は、値 `true false` の続きである。
  /// 行を YAML として読み解かずに、字下げだけで決める (続きでない字下げの行も、続きの側に倒す)。
  /// Whether the value of line `at` runs on into the following lines: blank lines and comment-only lines are
  /// skipped, and an indented line after them counts as a continuation. In YAML, an indented `false` after
  /// `key: true` continues the value into `true false`. Only the indentation decides, without interpreting
  /// the line, so an indented line that is not a continuation is still taken as one.
  fn is_continued(&self, at: usize) -> bool {
    self.lines[at + 1..]
      .iter()
      .find(|line| !line.trim().is_empty() && !line.trim_start().starts_with('#'))
      .is_some_and(|line| line.starts_with([' ', '\t']))
  }

  /// 最上位 (字下げの無い行) の `key` の値。最初の 1 つを返す。空の値は None にする。
  /// The value of the first top-level (unindented) `key` line; an empty value is None.
  pub fn top(&self, key: &str) -> Option<&'a str> {
    self.top_line(key).and_then(|i| {
      let value = unquote(key_and_value(self.lines[i])?.1);
      (!value.is_empty()).then_some(value)
    })
  }

  fn top_line(&self, key: &str) -> Option<usize> {
    self.lines.iter().position(|line| {
      !line.starts_with([' ', '\t']) && key_and_value(line).is_some_and(|(k, _)| k == key)
    })
  }

  /// 最上位の `key` が、空でない値を持つか。行の値が空 (`key:`) でも、続く行に並び (`  - [[ノート]]` や
  /// `- [[ノート]]`) があれば、値を持つとみなす。`[]`・`""`・`~`・`null` は空とみなす。YAML のコメント
  /// (`# …`) は値に数えず、続く行を見る間に字下げの無いコメントの行が在っても、その先の並びまで見る。
  /// Whether the top-level `key` holds a non-empty value. An empty line value (`key:`) still counts when the
  /// following lines carry a list (`  - [[note]]` or `- [[note]]`). `[]`, `""`, `~` and `null` count as empty.
  /// YAML comments (`# ...`) never count as a value, and an unindented comment line among the following lines
  /// does not stop the look at the list after it.
  pub fn has_value(&self, key: &str) -> bool {
    let is_empty =
      |value: &str| matches!(unquote(without_comment(value)), "" | "[]" | "~" | "null");
    let Some(i) = self.top_line(key) else {
      return false;
    };
    let value = key_and_value(self.lines[i]).map(|(_, v)| v).unwrap_or("");
    if !is_empty(value) {
      return true;
    }
    self.lines[i + 1..]
      .iter()
      .take_while(|line| line.trim().is_empty() || line.starts_with([' ', '\t', '-', '#']))
      .any(|line| !is_empty(line.trim().trim_start_matches('-')))
  }
}

/// 値から、YAML のコメントを外す。コメントは、値の頭か空白の後ろの `#` から行の終わりまでである。引用符で始まる
/// 値は、閉じの引用符までの `#` をコメントとして扱わない (`"[[ノート#見出し]]"` は値のまま)。
/// The value without its YAML comment: from a `#` at the start or after a space to the end of the line. In a value
/// that starts with a quote, a `#` before the closing quote is not a comment (`"[[note#heading]]"` stays a value).
fn without_comment(value: &str) -> &str {
  let text = value.trim_start();
  let from = match text.chars().next() {
    Some(q @ ('"' | '\'')) => text[1..].find(q).map_or(text.len(), |end| end + 2),
    _ => 0,
  };
  let bytes = text.as_bytes();
  let comment = (from..bytes.len())
    .find(|&i| bytes[i] == b'#' && (i == 0 || matches!(bytes[i - 1], b' ' | b'\t')));
  match comment {
    Some(i) => &text[..i],
    None => text,
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  const TOP: &str =
    "---\nname: values\ndescription: \"誠実さ\"\nkind: procedure\nmetadata:\n  type: feedback\n---\n\n本文。\n";
  const NESTED: &str = "---\nname: sudo\nmetadata:\n  node_type: memory\n  kind: procedure\n  status: active\n  modified: 2026-10-23T18:05:16.030Z\n---\n\n本文。\n";

  #[test]
  fn parse_and_render_round_trip_without_changes() {
    for text in [
      TOP,
      NESTED,
      "frontmatter の無い本文。\n",
      "---\n閉じが無い\n",
    ] {
      assert_eq!(Document::parse(text).render(), text);
    }
  }

  #[test]
  fn get_reads_top_level_first_and_then_metadata() {
    let top = Document::parse(TOP);
    assert_eq!(top.get("kind"), Some("procedure"));
    assert_eq!(top.get("description"), Some("誠実さ"));
    assert_eq!(top.get("type"), Some("feedback"));
    assert_eq!(top.get("status"), None);
    let nested = Document::parse(NESTED);
    assert_eq!(nested.get("kind"), Some("procedure"));
    assert_eq!(nested.get("status"), Some("active"));
  }

  #[test]
  fn set_replaces_the_line_where_it_already_is() {
    let mut nested = Document::parse(NESTED);
    assert!(nested.set("status", "stale"));
    assert!(nested.render().contains("\n  status: stale\n"));
    assert!(!nested.render().contains("\nstatus:"));
  }

  #[test]
  fn set_adds_a_missing_key_at_the_top_level_before_metadata() {
    let mut top = Document::parse(TOP);
    assert!(top.set("status", "active"));
    assert!(top
      .render()
      .contains("kind: procedure\nstatus: active\nmetadata:\n  type: feedback\n"));
  }

  #[test]
  fn set_does_nothing_without_frontmatter() {
    let mut plain = Document::parse("本文だけ。\n");
    assert!(!plain.has_frontmatter());
    assert!(!plain.set("status", "active"));
    assert_eq!(plain.render(), "本文だけ。\n");
  }

  #[test]
  fn crlf_line_endings_survive_untouched_and_new_lines_follow_them() {
    let text = "---\r\nname: sudo\r\nmetadata:\r\n  status: active\r\n---\r\n\r\n本文。\r\n";
    let mut doc = Document::parse(text);
    assert_eq!(doc.render(), text);
    assert_eq!(doc.get("status"), Some("active"));
    assert!(doc.set("status", "stale"));
    assert!(doc.set("modified", "2026-12-08"));
    assert_eq!(
      doc.render(),
      "---\r\nname: sudo\r\nmodified: 2026-12-08\r\nmetadata:\r\n  status: stale\r\n---\r\n\r\n本文。\r\n"
    );
  }

  #[test]
  fn a_key_that_only_shares_a_prefix_is_not_matched() {
    let doc = Document::parse("---\nkindness: high\n---\n");
    assert_eq!(doc.get("kind"), None);
  }

  #[test]
  fn fields_read_booleans_and_tell_empty_values_from_lists() {
    let text =
      "---\ndate: 2026-12-18\nremote_read: false\ndistilled_to:\ntriage: \"done\"\n---\n本文\n";
    let fields = Fields::parse(text);
    assert_eq!(fields.values("remote_read"), vec!["false"]);
    assert_eq!(fields.top("date"), Some("2026-12-18"));
    assert_eq!(fields.top("triage"), Some("done"));
    assert_eq!(fields.top("distilled_to"), None);
    assert!(!fields.has_value("distilled_to"));
    assert!(fields.has_value("date"));
    assert!(!fields.has_value("missing"));

    for listed in [
      "---\ndistilled_to:\n  - \"[[PermanentNote-Example]]\"\n---\n",
      "---\ndistilled_to:\n- \"[[PermanentNote-Example]]\"\n---\n",
      "---\ndistilled_to: \"[[PermanentNote-Example]]\"\n---\n",
    ] {
      assert!(Fields::parse(listed).has_value("distilled_to"), "{listed}");
    }
    for empty in [
      "---\ndistilled_to: []\n---\n",
      "---\ndistilled_to: \"\"\n---\n",
      "---\ndistilled_to:\n  -\ntype: x\n---\n",
      "---\ndistilled_to:\ntype: x\n  - y\n---\n",
    ] {
      assert!(!Fields::parse(empty).has_value("distilled_to"), "{empty}");
    }
  }

  #[test]
  fn comments_are_not_values_and_do_not_stop_the_look_at_a_list() {
    // コメントだけなら、未蒸留のまま / Only comments: still not distilled
    for empty in [
      "---\ndistilled_to: # pending\n---\n",
      "---\ndistilled_to: # \"[[PermanentNote-Example]]\"\n---\n",
      "---\ndistilled_to:\n  # pending\ntype: x\n---\n",
      "---\ndistilled_to:\n# pending\n  -  # later\n---\n",
      "---\ndistilled_to: \"\" # pending\n---\n",
      "---\ndistilled_to: [] # pending\n---\n",
    ] {
      assert!(!Fields::parse(empty).has_value("distilled_to"), "{empty:?}");
    }
    // コメントの先の並びと、引用符の中の `#` は値 / A list past a comment, and a `#` inside quotes, are values
    for listed in [
      "---\ndistilled_to:\n# 蒸留した先\n  - \"[[PermanentNote-Example]]\"\n---\n",
      "---\ndistilled_to: # 蒸留した先\n  - \"[[PermanentNote-Example]]\"\n---\n",
      "---\ndistilled_to: \"[[PermanentNote-Example#見出し]]\"\n---\n",
      "---\ndistilled_to:\n  - '[[PermanentNote-Example#見出し]]' # 注\n---\n",
      "---\ndistilled_to: [[PermanentNote-Example#見出し]]\n---\n",
    ] {
      assert!(
        Fields::parse(listed).has_value("distilled_to"),
        "{listed:?}"
      );
    }
    assert_eq!(without_comment(" \"a # b\" # c"), "\"a # b\" ");
    assert_eq!(without_comment("a#b # c"), "a#b ");
    assert_eq!(without_comment("'unclosed # c"), "'unclosed # c");
  }

  #[test]
  fn fields_do_not_miss_a_mark_hidden_by_odd_formatting() {
    for text in [
      "\u{feff}---\nremote_read: false\n---\n",
      "\n\n---\r\nremote_read: false\r\n---\r\n",
      "---\nremote_read : false\n---\n",
      "---\n\"remote_read\": false\n---\n",
      "---\nmetadata:\n  remote_read: false\n---\n",
      // 閉じの --- が無くても読む / read even without a closing fence
      "---\ntitle: x\nremote_read: false\n本文\n",
    ] {
      assert_eq!(
        Fields::parse(text).values("remote_read"),
        vec!["false"],
        "{text:?}"
      );
    }
    // frontmatter の外の行は読まない / lines outside the frontmatter are not read
    assert!(Fields::parse("本文\nremote_read: false\n")
      .values("remote_read")
      .is_empty());
    assert!(Fields::parse("---\na: b\n---\nremote_read: false\n")
      .values("remote_read")
      .is_empty());
  }
}
