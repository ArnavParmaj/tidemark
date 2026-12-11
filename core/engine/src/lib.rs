//! Tidemark engine: scanning, the size tree, categories and chart layout. Rules and cleanup arrive in later milestones.

#[cfg(not(target_os = "macos"))]
compile_error!(
    "tidemark-engine currently supports macOS only (Windows support is planned after the Mac MVP)"
);

pub mod category;
pub mod layout;
pub mod scan;
pub mod tree;

pub use scan::{ProgressSnapshot, Report, Scan, Skipped};
pub use tree::{Kind, Node, NodeId, ROOT, Tree, flags};
