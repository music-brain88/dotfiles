//! HTTP の口のトークン。ファイルから読み、要求が持ってきた値と定数時間で比べる。
//! トークンの中身は、エラーの文にもログにも出さない。
//! The HTTP endpoint's token: read from a file, compared in constant time with what a request presents.
//! Its content never appears in an error message or the log.

use std::fs;
use std::hint::black_box;
use std::path::Path;

use sha2::{Digest, Sha256};

/// これより短いトークンでは起動しない。`openssl rand -hex 32` は 64 文字になる。
/// Shorter tokens are refused at startup; `openssl rand -hex 32` yields 64 characters.
pub const MIN_TOKEN_CHARS: usize = 32;

/// トークンのハッシュだけを持つ。値そのものは持たないので、`Debug` などから漏れることがない。
/// Holds only the hash of the token, never the value, so nothing can leak it later on.
pub struct Token {
  digest: [u8; 32],
}

impl Token {
  /// ファイルから読む。前後の空白 (末尾の改行など) は除く。 / Reads the file, trimming surrounding whitespace.
  pub fn read(path: &Path) -> Result<Token, String> {
    let raw = fs::read_to_string(path)
      .map_err(|e| format!("トークンのファイルを読めない: {}: {e}", path.display()))?;
    Token::parse(&raw).map_err(|reason| format!("{reason}: {}", path.display()))
  }

  fn parse(raw: &str) -> Result<Token, String> {
    let value = raw.trim();
    if value.is_empty() {
      return Err("トークンのファイルが空である".into());
    }
    // ヘッダーに載せられない文字が混ざっていると、正しいトークンを渡しても一致しない。起動のときに気づけるようにする。
    // A character that cannot travel in a header would make even the right token fail; say so at startup.
    if !value.bytes().all(|b| b.is_ascii_graphic()) {
      return Err("トークンに、空白か、ASCII の印字できる文字でないものが混ざっている".into());
    }
    if value.len() < MIN_TOKEN_CHARS {
      return Err(format!(
        "トークンが短すぎる ({MIN_TOKEN_CHARS} 文字以上にする)"
      ));
    }
    Ok(Token {
      digest: Sha256::digest(value).into(),
    })
  }

  /// 同じトークンかどうか。どちらもハッシュにしてから、途中で抜けずに全部のバイトを比べる。
  /// 長さの違いも、何文字目まで合っていたかも、かかる時間に出ない。
  /// Whether this is the same token. Both sides are hashed and every byte is compared without leaving early, so
  /// neither a length mismatch nor the number of matching characters shows in the time taken.
  pub fn matches(&self, presented: &[u8]) -> bool {
    let presented: [u8; 32] = Sha256::digest(presented).into();
    let difference = self
      .digest
      .iter()
      .zip(presented.iter())
      .fold(0u8, |acc, (a, b)| black_box(acc | (a ^ b)));
    black_box(difference) == 0
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  const GOOD: &str = "0123456789abcdef0123456789abcdef";

  #[test]
  fn only_the_exact_token_matches() {
    let token = Token::parse(&format!("{GOOD}\n")).ok().unwrap();
    assert!(token.matches(GOOD.as_bytes()));
    let longer = format!("{GOOD}0");
    let upper = GOOD.to_uppercase();
    for wrong in ["", " ", &GOOD[..31], &longer, &upper] {
      assert!(!token.matches(wrong.as_bytes()), "{wrong:?}");
    }
  }

  #[test]
  fn empty_short_and_unsendable_tokens_are_refused_without_showing_them() {
    let short = &GOOD[..MIN_TOKEN_CHARS - 1];
    let spaced = format!("{GOOD} {GOOD}");
    for bad in [
      "",
      "\n",
      "  \n\t",
      short,
      &spaced,
      "とーくんとーくんとーくんとーくんとーくん",
    ] {
      let Err(reason) = Token::parse(bad) else {
        panic!("accepted {bad:?}");
      };
      if !bad.trim().is_empty() {
        assert!(!reason.contains(bad.trim()), "{reason}");
      }
    }
  }

  #[test]
  fn a_missing_file_is_an_error() {
    assert!(Token::read(Path::new("/nonexistent/claudia-memory-token")).is_err());
  }
}
