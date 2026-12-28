//! Tidemark engine: scanning, the size tree, categories and chart layout. Cleanup rules live in `rules`; executing cleanup arrives later in M3.

#[cfg(not(target_os = "macos"))]
compile_error!(
    "tidemark-engine currently supports macOS only (Windows support is planned after the Mac MVP)"
);

pub mod apps;
pub mod category;
pub mod cleanup;
pub mod files;
pub mod history;
pub mod layout;
pub mod rules;
pub mod scan;
pub mod simulators;
pub mod tools;
pub mod tree;

pub use scan::{ProgressSnapshot, Report, Scan, Skipped};
pub use tree::{Kind, Node, NodeId, ROOT, Tree, flags};
