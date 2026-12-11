//! Compact size tree: one flat arena of nodes plus a shared name pool.
//! Children of a directory are stored contiguously, and always after their parent,
//! so totals can be computed in one reverse pass.

use std::ffi::OsStr;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};

pub type NodeId = u32;
pub const ROOT: NodeId = 0;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Kind {
    File,
    Dir,
    Symlink,
    Other,
}

/// Bit flags on a node.
pub mod flags {
    /// iCloud file whose data is not stored locally.
    pub const DATALESS: u8 = 1;
    /// Second or later sighting of a hard-linked file; its size is not counted again.
    pub const HARDLINK_DUP: u8 = 2;
    /// Directory that could not be read (usually needs Full Disk Access).
    pub const UNREADABLE: u8 = 4;
    /// Directory that is a mount point of another volume; not descended into.
    pub const MOUNT_SKIPPED: u8 = 8;
}

#[derive(Clone, Copy, Debug)]
pub struct Node {
    pub parent: NodeId,
    first_child: NodeId,
    child_count: u32,
    name_off: u32,
    name_len: u16,
    pub kind: Kind,
    pub flags: u8,
    /// Bytes allocated on disk by this item itself (0 for hard-link duplicates).
    pub alloc: u64,
    /// `alloc` plus all descendants seen so far. Kept up to date while scanning, exact afterwards.
    pub total: u64,
    /// Modification time, seconds since the Unix epoch.
    pub mtime: i64,
}

/// What a scanner hands to [`Tree::push_children`] for each directory entry.
pub struct Entry<'a> {
    pub name: &'a [u8],
    pub kind: Kind,
    pub flags: u8,
    pub alloc: u64,
    pub mtime: i64,
}

pub struct Tree {
    nodes: Vec<Node>,
    names: Vec<u8>,
    root_path: PathBuf,
}

impl Tree {
    pub fn new(root_path: PathBuf, root_alloc: u64, root_mtime: i64) -> Self {
        let root = Node {
            parent: ROOT,
            first_child: 0,
            child_count: 0,
            name_off: 0,
            name_len: 0,
            kind: Kind::Dir,
            flags: 0,
            alloc: root_alloc,
            total: root_alloc,
            mtime: root_mtime,
        };
        Tree {
            nodes: vec![root],
            names: Vec::new(),
            root_path,
        }
    }

    pub fn len(&self) -> usize {
        self.nodes.len()
    }

    pub fn is_empty(&self) -> bool {
        self.nodes.len() <= 1
    }

    pub fn root_path(&self) -> &Path {
        &self.root_path
    }

    pub fn node(&self, id: NodeId) -> &Node {
        &self.nodes[id as usize]
    }

    pub fn name(&self, id: NodeId) -> &OsStr {
        let n = &self.nodes[id as usize];
        OsStr::from_bytes(
            &self.names[n.name_off as usize..n.name_off as usize + n.name_len as usize],
        )
    }

    pub fn children(&self, id: NodeId) -> impl ExactSizeIterator<Item = NodeId> + use<> {
        let n = &self.nodes[id as usize];
        n.first_child..n.first_child + n.child_count
    }

    /// Full path of a node.
    pub fn path(&self, id: NodeId) -> PathBuf {
        let mut parts = Vec::new();
        let mut cur = id;
        while cur != ROOT {
            parts.push(self.name(cur));
            cur = self.nodes[cur as usize].parent;
        }
        let mut p = self.root_path.clone();
        p.extend(parts.iter().rev());
        p
    }

    /// Looks up a path relative to the root, one component at a time.
    pub fn find(&self, rel: &Path) -> Option<NodeId> {
        let mut cur = ROOT;
        for comp in rel.components() {
            let want = comp.as_os_str();
            cur = self.children(cur).find(|&c| self.name(c) == want)?;
        }
        Some(cur)
    }

    pub fn set_flag(&mut self, id: NodeId, flag: u8) {
        self.nodes[id as usize].flags |= flag;
    }

    /// Appends all entries of one directory. Returns the id of the first child.
    /// Must be called at most once per directory. Running totals of all ancestors are updated,
    /// so a tree read during the scan shows the bytes found so far.
    pub fn push_children(&mut self, parent: NodeId, entries: &[Entry]) -> NodeId {
        let first = self.nodes.len() as NodeId;
        let mut added = 0;
        for e in entries {
            added += e.alloc;
            let name_off = self.names.len() as u32;
            self.names.extend_from_slice(e.name);
            self.nodes.push(Node {
                parent,
                first_child: 0,
                child_count: 0,
                name_off,
                name_len: e.name.len() as u16,
                kind: e.kind,
                flags: e.flags,
                alloc: e.alloc,
                total: e.alloc,
                mtime: e.mtime,
            });
        }
        let p = &mut self.nodes[parent as usize];
        p.first_child = first;
        p.child_count = entries.len() as u32;
        let mut cur = parent;
        loop {
            self.nodes[cur as usize].total += added;
            if cur == ROOT {
                break;
            }
            cur = self.nodes[cur as usize].parent;
        }
        first
    }

    /// Computes `total` for every node. Children always come after their parent.
    pub fn compute_totals(&mut self) {
        for n in self.nodes.iter_mut() {
            n.total = n.alloc;
        }
        for i in (1..self.nodes.len()).rev() {
            let (t, p) = (self.nodes[i].total, self.nodes[i].parent as usize);
            self.nodes[p].total += t;
        }
    }

    /// Approximate heap memory used by the tree.
    pub fn heap_bytes(&self) -> usize {
        self.nodes.capacity() * std::mem::size_of::<Node>() + self.names.capacity()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn e(name: &str, kind: Kind, alloc: u64) -> Entry<'_> {
        Entry {
            name: name.as_bytes(),
            kind,
            flags: 0,
            alloc,
            mtime: 0,
        }
    }

    #[test]
    fn totals_paths_and_find() {
        let mut t = Tree::new("/r".into(), 1, 0);
        let a = t.push_children(ROOT, &[e("a", Kind::Dir, 10), e("f", Kind::File, 5)]);
        let a1 = t.push_children(a, &[e("x", Kind::File, 100), e("b", Kind::Dir, 0)]);
        t.push_children(a1 + 1, &[e("y", Kind::File, 7)]);
        let live = t.node(ROOT).total;
        t.compute_totals();
        assert_eq!(
            live,
            t.node(ROOT).total,
            "running totals match the final pass"
        );
        assert_eq!(t.node(ROOT).total, 1 + 10 + 5 + 100 + 7);
        assert_eq!(t.node(a).total, 117);
        let y = t.find(Path::new("a/b/y")).unwrap();
        assert_eq!(t.path(y), PathBuf::from("/r/a/b/y"));
        assert_eq!(t.find(Path::new("a/nope")), None);
        assert_eq!(t.children(ROOT).len(), 2);
    }

    #[test]
    fn node_stays_compact() {
        assert!(
            std::mem::size_of::<Node>() <= 48,
            "Node grew to {}",
            std::mem::size_of::<Node>()
        );
    }
}
