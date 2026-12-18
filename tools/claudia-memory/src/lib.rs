//! claudia-memory: AgentMemory を MCP で読み書きさせる関所。
//! 規則を持つ部分 (store・recall・write) を、運び方 (mcp と、main の標準入出力と、http) から切り離してある。
//! HTTP の口は、http (ソケット) → endpoint (HTTP の決まり) → gate (口ごとの制限) → mcp の順に通る。
//! あとで別の保存先を足すときは、store の口に合わせて足す。
//! AgentMemory の外の、読ませてよいノートは notes が、下書きの置き場は draft が受け持つ。どちらも、起動の引数で
//! 置き場を渡したときだけ、store の口から見える。
//!
//! claudia-memory: an MCP gatekeeper for the AgentMemory vault.
//! The rule-bearing parts (store, recall, write) are kept apart from the transports (mcp, stdio in main, http).
//! The HTTP endpoint goes through http (sockets), endpoint (HTTP rules), gate (per-endpoint limits), then mcp.
//! Another storage backend plugs in at the store interface.
//! Notes outside AgentMemory that may be served belong to notes, and the drafts folder to draft; each is visible
//! through the store interface only when its place was given at startup.

pub mod draft;
pub mod endpoint;
pub mod frontmatter;
pub mod gate;
pub mod http;
pub mod mcp;
pub mod notes;
pub mod recall;
pub mod store;
pub mod token;
pub mod write;
