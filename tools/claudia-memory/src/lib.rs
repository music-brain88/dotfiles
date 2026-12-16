//! claudia-memory: AgentMemory を MCP で読み書きさせる関所。
//! 規則を持つ部分 (store・recall・write) を、運び方 (mcp と main の標準入出力) から切り離してある。
//! あとで HTTP の口や別の保存先を足すときは、store・recall・write をそのまま使う。
//!
//! claudia-memory: an MCP gatekeeper for the AgentMemory vault.
//! The rule-bearing parts (store, recall, write) are kept apart from the transport (mcp, and stdio in main),
//! so an HTTP transport or another storage backend can reuse them as they are.

pub mod endpoint;
pub mod frontmatter;
pub mod gate;
pub mod mcp;
pub mod recall;
pub mod store;
pub mod token;
pub mod write;
