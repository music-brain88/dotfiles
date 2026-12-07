//! frontmatter の最小の読み書き。YAML の実装ではない。
//! 1 行に 1 つの `key: value` と、`metadata:` 直下の 2 スペース字下げの `key: value` だけを扱う。
//! 索引を作る build_memory_index.py と同じ読み方にそろえてある。触らない行は、1 文字も変えずに書き戻す。
//!
//! A minimal frontmatter reader and writer; not a YAML implementation.
//! It handles one `key: value` per line plus the two-space-indented keys right under `metadata:`,
//! matching how build_memory_index.py reads them. Lines it does not touch are written back verbatim.

/// 記憶のファイルを、frontmatter の行と本文に分けたもの。
/// A memory file split into its frontmatter lines and its body.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Document {
  /// frontmatter の行 (前後の `---` を除く)。frontmatter が無いファイルでは None。
  /// The frontmatter lines without the `---` fences; None when the file has no frontmatter.
  lines: Option<Vec<String>>,
  /// 閉じの `---` の行より後ろ。frontmatter が無いファイルでは全文。
  /// Everything after the closing `---` line; the whole text when there is no frontmatter.
  body: String,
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
      lines: None,
      body: text.to_string(),
    };
    let Some(first) = pieces.next() else {
      return without_frontmatter();
    };
    if first.trim_end() != "---" {
      return without_frontmatter();
    }
    let mut offset = first.len();
    let mut lines = Vec::new();
    for piece in pieces {
      offset += piece.len();
      if piece.trim_end() == "---" {
        return Document {
          lines: Some(lines),
          body: text[offset..].to_string(),
        };
      }
      lines.push(piece.trim_end_matches(['\n', '\r']).to_string());
    }
    // 閉じの `---` が無いものは、frontmatter として扱わない。
    // Without a closing fence the file is treated as having no frontmatter.
    without_frontmatter()
  }

  pub fn has_frontmatter(&self) -> bool {
    self.lines.is_some()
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
    let lines = self.lines.as_ref()?;
    if let Some(i) = lines
      .iter()
      .position(|line| value_of(line, "", key).is_some())
    {
      return Some((i, Place::Top));
    }
    let mut in_metadata = false;
    for (i, line) in lines.iter().enumerate() {
      if is_top_level_key(line) {
        in_metadata = value_of(line, "", "metadata")
          .map(|v| v.trim().is_empty())
          .unwrap_or(false);
      } else if in_metadata && value_of(line, "  ", key).is_some() {
        return Some((i, Place::Metadata));
      }
    }
    None
  }

  /// `key` の値。最上位にあればそれを、無ければ `metadata:` の下の値を返す。空の値は無いものとして扱う。
  /// The value of `key`, from the top level or else from under `metadata:`; empty values count as absent.
  pub fn get(&self, key: &str) -> Option<&str> {
    let (i, place) = self.find(key)?;
    let line = &self.lines.as_ref()?[i];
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

  /// `key` の値を書く。行が既にあれば、その場所 (最上位か `metadata:` の下) で置き換える。
  /// 無ければ最上位に足す。`metadata:` の行があるときは、その手前に足す。
  /// frontmatter が無いファイルには何もしないで false を返す。
  ///
  /// Writes the value of `key`, replacing the line where it already is (top level or under `metadata:`).
  /// A missing key is added at the top level, before the `metadata:` line when there is one.
  /// Returns false, changing nothing, when the file has no frontmatter.
  pub fn set(&mut self, key: &str, value: &str) -> bool {
    let found = self.find(key);
    let Some(lines) = self.lines.as_mut() else {
      return false;
    };
    match found {
      Some((i, Place::Top)) => lines[i] = format!("{key}: {value}"),
      Some((i, Place::Metadata)) => lines[i] = format!("  {key}: {value}"),
      None => {
        let at = lines
          .iter()
          .position(|line| value_of(line, "", "metadata").is_some())
          .unwrap_or(lines.len());
        lines.insert(at, format!("{key}: {value}"));
      }
    }
    true
  }

  pub fn render(&self) -> String {
    match &self.lines {
      None => self.body.clone(),
      Some(lines) => {
        let mut out = String::from("---\n");
        for line in lines {
          out.push_str(line);
          out.push('\n');
        }
        out.push_str("---\n");
        out.push_str(&self.body);
        out
      }
    }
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
  fn a_key_that_only_shares_a_prefix_is_not_matched() {
    let doc = Document::parse("---\nkindness: high\n---\n");
    assert_eq!(doc.get("kind"), None);
  }
}
