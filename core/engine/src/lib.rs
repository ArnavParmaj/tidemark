//! Tidemark engine: scanning and the size tree. Rules, cleanup and layout arrive in later milestones.

#[cfg(not(target_os = "macos"))]
compile_error!(
    "tidemark-engine currently supports macOS only (Windows support is planned after the Mac MVP)"
);

pub mod scan;
pub mod tree;

pub use scan::{ProgressSnapshot, Report, Scan, Skipped};
pub use tree::{Kind, Node, NodeId, ROOT, Tree, flags};
