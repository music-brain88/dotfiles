//! HTTP の口の決まり。要求のヘッダーと本文を受け取り、どう答えるかを決める。ソケットには触らない。
//! 従うのは、MCP の Streamable HTTP のうち、`initialize` で握手する版 (2025-06-18 と 2025-11-25) である。
//! 2026-07-28 版は握手を廃止していて、`mcp` はまだ話せない。
//!
//! The rules of the HTTP endpoint: given a request's headers and body, decide the answer. No sockets here.
//! It follows MCP's Streamable HTTP in the revisions that open with an `initialize` handshake (2025-06-18 and
//! 2025-11-25). The 2026-07-28 revision dropped the handshake, and `mcp` does not speak it yet.

use serde_json::{json, Value};

use crate::gate::Gate;
use crate::mcp::{self, Context};
use crate::token::Token;

/// MCP の口のパス。 / The path of the MCP endpoint.
pub const PATH: &str = "/mcp";

/// 受け取る本文の上限。記憶 1 つは数 KB なので、十分に余る。
/// The largest body accepted; one memory is a few KB, so this leaves ample room.
pub const MAX_BODY_BYTES: usize = 256 * 1024;

/// 話せる版。新しいものを先に置く。2025-03-26 は、配列 (バッチ) を受け取ることをサーバーに求めるので入れない。
/// Revisions spoken here, newest first. 2025-03-26 is absent because it obliges servers to accept batches.
const PROTOCOLS: &[&str] = &["2025-11-25", "2025-06-18"];

/// 要求の、本文より前の部分。 / A request up to, but not including, its body.
#[derive(Debug, Default)]
pub struct Head {
  pub method: String,
  pub target: String,
  pub headers: Vec<(String, Vec<u8>)>,
}

impl Head {
  fn values<'a>(&'a self, name: &'a str) -> impl Iterator<Item = &'a [u8]> {
    self
      .headers
      .iter()
      .filter(move |(n, _)| n.eq_ignore_ascii_case(name))
      .map(|(_, value)| value.as_slice())
  }

  /// 本文を送る前に、受け付けるかどうかの返事を待っているかどうか。
  /// Whether the client waits for a go-ahead before sending the body.
  pub fn expects_continue(&self) -> bool {
    self
      .values("expect")
      .any(|v| v.eq_ignore_ascii_case(b"100-continue"))
  }
}

#[derive(Debug, PartialEq)]
pub struct Reply {
  pub status: u16,
  pub headers: Vec<(&'static str, &'static str)>,
  pub body: String,
  /// 拒否した理由の種類。ログに出す決まった短い語で、要求の中身は入れない。受け付けたときは None。
  /// The kind of refusal, a fixed short word for the log that never carries request content; None if accepted.
  pub refused: Option<&'static str>,
}

impl Reply {
  /// 要求を断る返事。本文は平文にする。両方の世代を話すクライアントは、400 の本文に 2026-07-28 版のエラーが
  /// 無いことを見て、`initialize` からやり直すためである。
  /// A refusal, in plain text: a client speaking both eras falls back to `initialize` when the body of a 400
  /// does not carry one of the errors defined by the 2026-07-28 revision.
  pub fn refuse(status: u16, reason: &'static str) -> Reply {
    let mut headers = vec![("Content-Type", "text/plain; charset=utf-8")];
    match status {
      401 => headers.push(("WWW-Authenticate", "Bearer")),
      405 => headers.push(("Allow", "POST")),
      _ => {}
    }
    Reply {
      status,
      headers,
      body: format!("{reason}\n"),
      refused: Some(reason),
    }
  }

  fn json(status: u16, body: &Value, refused: Option<&'static str>) -> Reply {
    Reply {
      status,
      headers: vec![("Content-Type", "application/json")],
      body: body.to_string(),
      refused,
    }
  }

  fn accepted() -> Reply {
    Reply {
      status: 202,
      headers: Vec::new(),
      body: String::new(),
      refused: None,
    }
  }
}

pub struct Endpoint {
  pub token: Token,
  pub gate: Gate,
}

impl Endpoint {
  /// 本文を読む前の検査。通らなければ、返す返事を返す。トークンを最初に見る。持たない相手には、パスや
  /// メソッドが合っているかどうかも教えない。
  /// The checks made before reading the body. The token comes first, so that a caller without it learns nothing,
  /// not even whether the path or method was right.
  pub fn admit(&self, head: &Head) -> Result<(), Reply> {
    if !self.is_authorized(head) {
      return Err(Reply::refuse(401, "token"));
    }
    // 「Origin があって不正なら 403」(2025-11-25 の Transports)。ブラウザから使う相手はいないので、Origin を
    // 付けてくる要求はすべて不正とみなす。ブラウザ以外は Origin を付けないので、ここを通る。
    // "If the Origin header is present and invalid, servers MUST respond with HTTP 403" (Transports, 2025-11-25).
    // No browser is a legitimate client, so any Origin is invalid; non-browser clients send none and pass.
    if head.values("origin").next().is_some() {
      return Err(Reply::refuse(403, "origin"));
    }
    if head.target.split('?').next() != Some(PATH) {
      return Err(Reply::refuse(404, "path"));
    }
    // GET は SSE を、DELETE はセッションの終了を求めるもので、どちらも提供しないので 405 を返す (同じ節)。
    // GET asks for an SSE stream and DELETE ends a session; offering neither, the answer is 405 (same page).
    if head.method != "POST" {
      return Err(Reply::refuse(405, "method"));
    }
    // 「不正か、対応していない版なら 400」。無いときは 2025-03-26 とみなすのが SHOULD だが、`initialize` には
    // 付かないので、断らずに通す。返事の形は、話せる版のどれでも同じである。
    // "Invalid or unsupported: MUST respond with 400." A missing header SHOULD be read as 2025-03-26, but
    // `initialize` never carries one, so it passes; replies look the same in every revision spoken here.
    let spoken = |v: &[u8]| PROTOCOLS.iter().any(|p| p.as_bytes() == v);
    if !head.values("mcp-protocol-version").all(spoken) {
      return Err(Reply::refuse(400, "protocol-version"));
    }
    Ok(())
  }

  /// 本文の長さ。`admit` を通った要求にだけ呼ぶ。長さの読み方が前段と食い違うと、1 つの要求が 2 つに見える
  /// 余地が生まれるので、迷う形 (重複、数字以外、`Transfer-Encoding` との併記) はすべて断る。
  /// The body's length; only for requests `admit` let through. If this server and a proxy in front of it read the
  /// length differently, one request could be taken for two, so every ambiguous form is refused: duplicates,
  /// anything but digits, and `Transfer-Encoding` alongside.
  pub fn body_length(&self, head: &Head) -> Result<usize, Reply> {
    let mut lengths = head.values("content-length");
    let first = lengths.next();
    if head.values("transfer-encoding").next().is_some() {
      return Err(match first {
        Some(_) => Reply::refuse(400, "content-length"),
        None => Reply::refuse(411, "length-required"),
      });
    }
    let Some(length) = first else {
      return Err(Reply::refuse(411, "length-required"));
    };
    if lengths.next().is_some() || length.is_empty() || !length.iter().all(u8::is_ascii_digit) {
      return Err(Reply::refuse(400, "content-length"));
    }
    // 数字だけなので、読めないのは桁があふれたときに限る。 / Digits only, so a failure here means overflow.
    match std::str::from_utf8(length).map(str::parse::<usize>) {
      Ok(Ok(length)) if length <= MAX_BODY_BYTES => Ok(length),
      _ => Err(Reply::refuse(413, "body-too-large")),
    }
  }

  /// `Authorization: Bearer <トークン>` が 1 つだけあって、一致するかどうか。
  /// Whether there is exactly one `Authorization: Bearer <token>`, and it matches.
  fn is_authorized(&self, head: &Head) -> bool {
    let mut values = head.values("authorization");
    let (Some(value), None) = (values.next(), values.next()) else {
      return false;
    };
    let Some((scheme, token)) = value.split_at_checked(b"Bearer ".len()) else {
      return false;
    };
    scheme.eq_ignore_ascii_case(b"Bearer ") && self.token.matches(token.trim_ascii())
  }

  /// 本文を処理する。`admit` を通った要求にだけ呼ぶ。 / Handles the body; only for requests `admit` let through.
  pub fn answer(&self, ctx: &Context, body: &[u8]) -> Reply {
    let Ok(mut message) = serde_json::from_slice::<Value>(body) else {
      return Reply::json(400, &mcp::parse_error(), Some("json"));
    };
    // 「本文は 1 つの要求・通知・応答でなければならない」。配列 (バッチ) は 2025-06-18 で廃止された。中身を
    // ばらして処理せず、全体を断る。
    // "The body MUST be a single JSON-RPC request, notification, or response." Batches were removed in
    // 2025-06-18: an array is refused whole, never unpacked.
    let Some(object) = message.as_object() else {
      return invalid("the body must be a single JSON-RPC message, not a batch");
    };
    if object.get("jsonrpc").and_then(Value::as_str) != Some("2.0") {
      return invalid("jsonrpc must be \"2.0\"");
    }
    let is_response = object.contains_key("result") || object.contains_key("error");
    match (object.get("method"), object.get("id")) {
      // 通知と応答には、本文なしの 202 を返す。 / Notifications and responses get 202 with no body.
      (Some(Value::String(_)), None) => {
        self.gate.handle(ctx, &message);
        return Reply::accepted();
      }
      (None, _) if is_response => return Reply::accepted(),
      (Some(Value::String(_)), Some(Value::String(_) | Value::Number(_))) => {}
      _ => return invalid("not a JSON-RPC request, notification, or response"),
    }
    settle_protocol(&mut message);
    match self.gate.handle(ctx, &message) {
      Some(reply) => Reply::json(200, &reply, None),
      None => Reply::accepted(),
    }
  }
}

fn invalid(reason: &str) -> Reply {
  let body =
    json!({ "jsonrpc": "2.0", "id": null, "error": { "code": -32600, "message": reason } });
  Reply::json(400, &body, Some("message"))
}

/// `initialize` が、話せない版を求めていたら、話せる一番新しい版に置き換える。`mcp::handle` は求められた版を
/// そのまま返すので、置き換えないと、後の要求のヘッダーにその版が付いて、すべて 400 になる。
/// When `initialize` asks for a revision not spoken here, substitutes the newest one that is. `mcp::handle`
/// echoes whatever was asked for, and every later request would then carry that revision and be refused with 400.
fn settle_protocol(message: &mut Value) {
  if message.get("method").and_then(Value::as_str) != Some("initialize") {
    return;
  }
  if let Some(asked) = message.pointer_mut("/params/protocolVersion") {
    if !asked.as_str().is_some_and(|v| PROTOCOLS.contains(&v)) {
      *asked = json!(PROTOCOLS[0]);
    }
  }
}

#[cfg(test)]
mod tests {
  use super::*;
  use crate::store::{RelPath, Store, StoreError};
  use std::cell::Cell;

  const TOKEN: &str = "0123456789abcdef0123456789abcdef";

  /// 読み出しの回数だけを数える、空の保存先。 / An empty store that only counts reads.
  #[derive(Default)]
  struct CountingStore(Cell<usize>);

  impl Store for CountingStore {
    fn read(&self, path: &RelPath) -> Result<String, StoreError> {
      self.0.set(self.0.get() + 1);
      Err(StoreError::NotFound(path.to_string()))
    }
    fn exists(&self, _path: &RelPath) -> bool {
      false
    }
    fn markdown_files(&self) -> Vec<RelPath> {
      Vec::new()
    }
  }

  fn endpoint() -> Endpoint {
    let file = std::env::temp_dir().join(format!(
      "claudia-memory-endpoint-{}-{:?}",
      std::process::id(),
      std::thread::current().id()
    ));
    std::fs::write(&file, TOKEN).unwrap();
    let token = Token::read(&file).ok().unwrap();
    std::fs::remove_file(&file).unwrap();
    Endpoint {
      token,
      gate: Gate::read_only(),
    }
  }

  fn head(method: &str, target: &str, headers: &[(&str, &str)]) -> Head {
    Head {
      method: method.into(),
      target: target.into(),
      headers: headers
        .iter()
        .map(|(n, v)| (n.to_string(), v.as_bytes().to_vec()))
        .collect(),
    }
  }

  fn status(head: &Head) -> u16 {
    endpoint().admit(head).err().map_or(200, |r| r.status)
  }

  /// 正しいトークンに `extra` を足した要求への、`admit` の答え。受け付けたら 200 とする。
  /// The status `admit` gives a request with the right token plus `extra`; 200 stands for "let through".
  fn status_with(method: &str, target: &str, extra: &[(&str, &str)]) -> u16 {
    let bearer = format!("Bearer {TOKEN}");
    let mut headers = vec![("Authorization", bearer.as_str())];
    headers.extend_from_slice(extra);
    status(&head(method, target, &headers))
  }

  fn answer(body: &str) -> (Reply, usize) {
    let store = CountingStore::default();
    let reply = endpoint().answer(
      &Context {
        store: &store,
        today: &String::new,
        log: &|_| {},
      },
      body.as_bytes(),
    );
    (reply, store.0.get())
  }

  #[test]
  fn requests_without_the_right_token_get_401_whatever_else_they_ask() {
    let right = format!("Bearer {TOKEN}");
    let wrong = [
      vec![],
      vec![("Authorization", "")],
      vec![("Authorization", "Bearer")],
      vec![("Authorization", "Bearer ")],
      vec![("Authorization", TOKEN)],
      vec![("Authorization", "Bearer 0123456789abcdef0123456789abcdeF")],
      vec![("Authorization", "Basic 0123456789abcdef0123456789abcdef")],
      vec![("Authorization", "B\u{e9}arer x")],
      vec![("X-Authorization", right.as_str())],
      vec![
        ("Authorization", right.as_str()),
        ("Authorization", right.as_str()),
      ],
    ];
    for headers in &wrong {
      // パスやメソッドの誤りは、401 の陰に隠れる。 / A wrong path or method stays hidden behind the 401.
      for (method, target) in [("POST", PATH), ("GET", PATH), ("POST", "/nowhere")] {
        let reply = endpoint()
          .admit(&head(method, target, headers))
          .unwrap_err();
        assert_eq!(reply.status, 401, "{headers:?}");
        assert!(reply.headers.contains(&("WWW-Authenticate", "Bearer")));
        assert!(!reply.body.contains(TOKEN));
      }
    }
  }

  #[test]
  fn the_right_token_is_let_through() {
    assert_eq!(status_with("POST", "/mcp", &[]), 200);
    assert_eq!(status_with("POST", "/mcp?x=1", &[]), 200);
    let lower = format!("bearer {TOKEN}");
    assert_eq!(
      status(&head("POST", "/mcp", &[("AUTHORIZATION", &lower)])),
      200
    );
  }

  #[test]
  fn other_paths_methods_and_any_origin_are_refused() {
    for target in ["/", "/mcp/", "/MCP", "/mcp/../x", "http://127.0.0.1/mcp"] {
      assert_eq!(status_with("POST", target, &[]), 404, "{target}");
    }
    for method in ["GET", "DELETE", "PUT", "OPTIONS", "post"] {
      assert_eq!(status_with(method, "/mcp", &[]), 405, "{method}");
    }
    for origin in ["https://claude.ai", "http://127.0.0.1", "null", ""] {
      assert_eq!(status_with("POST", "/mcp", &[("Origin", origin)]), 403);
    }
  }

  #[test]
  fn repeated_origins_are_refused() {
    let twice = [
      ("Origin", "https://a.example"),
      ("origin", "https://b.example"),
    ];
    assert_eq!(status_with("POST", "/mcp", &twice), 403);
  }

  #[test]
  fn only_one_plain_content_length_is_accepted() {
    let length = |headers: &[(&str, &str)]| {
      endpoint()
        .body_length(&head("POST", PATH, headers))
        .map_err(|r| r.status)
    };
    let max = MAX_BODY_BYTES.to_string();
    assert_eq!(length(&[("Content-Length", "0")]), Ok(0));
    assert_eq!(length(&[("content-length", &max)]), Ok(MAX_BODY_BYTES));
    for bad in ["", "+5", "-1", "5, 5", "5 ", "0x5", "5.0", "\u{ff15}"] {
      assert_eq!(length(&[("Content-Length", bad)]), Err(400), "{bad:?}");
    }
    let over = (MAX_BODY_BYTES + 1).to_string();
    for big in [
      over.as_str(),
      "18446744073709551616",
      "99999999999999999999999999",
    ] {
      assert_eq!(length(&[("Content-Length", big)]), Err(413), "{big}");
    }
    let same_twice = [("Content-Length", "5"), ("Content-Length", "5")];
    assert_eq!(length(&same_twice), Err(400));
    assert_eq!(length(&[]), Err(411));
    for coding in ["chunked", "identity", ""] {
      assert_eq!(length(&[("Transfer-Encoding", coding)]), Err(411));
      let both = [("Content-Length", "5"), ("Transfer-Encoding", coding)];
      assert_eq!(length(&both), Err(400), "{coding:?}");
    }
  }

  #[test]
  fn only_spoken_protocol_versions_are_accepted() {
    for version in PROTOCOLS {
      assert_eq!(
        status_with("POST", "/mcp", &[("mcp-protocol-version", version)]),
        200
      );
    }
    for version in ["2026-07-28", "2025-03-26", "1900-01-01", ""] {
      let extra = [("MCP-Protocol-Version", version)];
      assert_eq!(status_with("POST", "/mcp", &extra), 400, "{version}");
    }
  }

  #[test]
  fn a_refused_version_does_not_look_like_a_server_of_the_new_era() {
    let reply = Reply::refuse(400, "protocol-version");
    assert!(serde_json::from_str::<Value>(&reply.body).is_err());
  }

  #[test]
  fn initialize_settles_on_a_version_the_header_check_accepts() {
    for (asked, settled) in [
      (json!("2025-06-18"), "2025-06-18"),
      (json!("2025-11-25"), "2025-11-25"),
      (json!("2025-03-26"), "2025-11-25"),
      (json!("2026-07-28"), "2025-11-25"),
      (json!(1), "2025-11-25"),
    ] {
      let hello = json!({ "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": { "protocolVersion": asked } });
      let (reply, _) = answer(&hello.to_string());
      let body: Value = serde_json::from_str(&reply.body).unwrap();
      assert_eq!(body["result"]["protocolVersion"], settled, "{asked}");
      assert_eq!(
        status_with("POST", "/mcp", &[("MCP-Protocol-Version", settled)]),
        200
      );
    }
  }

  #[test]
  fn requests_get_json_and_notifications_and_responses_get_202() {
    let (reply, _) = answer(r#"{"jsonrpc":"2.0","id":"a","method":"ping"}"#);
    assert_eq!((reply.status, reply.refused), (200, None));
    assert_eq!(reply.headers, [("Content-Type", "application/json")]);
    for body in [
      r#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
      r#"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"claudia_memory_recall"}}"#,
      r#"{"jsonrpc":"2.0","id":1,"result":{}}"#,
      r#"{"jsonrpc":"2.0","id":1,"error":{"code":1,"message":"x"}}"#,
    ] {
      let (reply, reads) = answer(body);
      assert_eq!(
        (reply.status, reply.body.as_str(), reads),
        (202, "", 0),
        "{body}"
      );
    }
  }

  #[test]
  fn batches_and_malformed_messages_run_nothing() {
    let recall =
      r#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"claudia_memory_recall"}}"#;
    assert!(answer(recall).1 > 0, "a plain recall reads the store");
    for body in [
      format!("[{recall}]"),
      format!("[{recall},{recall}]"),
      "[]".into(),
      recall.replace(r#""id":1"#, r#""id":null"#),
      recall.replace(r#""id":1"#, r#""id":[1]"#),
      recall.replace(r#""tools/call""#, r#"["tools/call"]"#),
      r#"{"jsonrpc":"2.0","id":1}"#.into(),
      recall.replace(r#""jsonrpc":"2.0","#, ""),
      recall.replace(r#""2.0""#, r#""1.0""#),
      recall.replace(r#""2.0""#, "2.0"),
      r#"{"method":"notifications/initialized"}"#.into(),
      r#"{"id":1,"result":{}}"#.into(),
      "{}".into(),
      "null".into(),
      "".into(),
      format!("{recall}{recall}"),
      "\u{0}".into(),
    ] {
      let (reply, reads) = answer(&body);
      assert_eq!((reply.status, reads), (400, 0), "{body}");
      assert!(reply.refused.is_some());
    }
  }
}
