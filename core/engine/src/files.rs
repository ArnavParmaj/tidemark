//! Your own files (tier 3): large, old and duplicate files. Only the safe part of a scan counts:
//! the home folder (or the scanned folder or drive) without `~/Library`, `~/Applications`,
//! hidden folders, `node_modules`, folders marked `.tidemark-ignore` and the inside of packages
//! (apps, photo libraries, projects), where removing one file breaks the whole.

use crate::rules::{Disk, below, skip_in_home};
use crate::tree::{Kind, NodeId, ROOT, Tree, flags};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::fs::{self, File};
use std::io::{Read, Seek, SeekFrom};
use std::os::darwin::fs::MetadataExt as _;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

/// Folders that Finder shows as one item. Never entered.
const PACKAGES: &[&str] = &[
    "app",
    "appex",
    "bundle",
    "framework",
    "plugin",
    "kext",
    "xpc",
    "photoslibrary",
    "photolibrary",
    "musiclibrary",
    "tvlibrary",
    "imovielibrary",
    "fcpbundle",
    "logicx",
    "band",
    "aplibrary",
    "migratedphotolibrary",
    "xcarchive",
    "xcodeproj",
    "xcworkspace",
    "playground",
    "sparsebundle",
    "rtfd",
    "pages",
    "numbers",
    "key",
    "mpkg",
    "pkg",
    "dsym",
    "lrdata",
];

/// Every file that counts as the user's own data, as tree nodes. Hard-link duplicates and
/// iCloud files not stored on this Mac are left out.
pub fn candidates(disk: &Disk) -> Vec<NodeId> {
    let mut out = Vec::new();
    if let Some(home) = disk.node(disk.home) {
        walk(disk.tree, home, true, &mut out);
    } else if let Ok(rel) =
        PathBuf::from(crate::category::user_facing(disk.tree.root_path())).strip_prefix(disk.home)
    {
        // A folder inside ~ was scanned: use it unless it sits in a skipped top folder.
        let first = rel
            .components()
            .next()
            .map(|c| c.as_os_str().to_string_lossy().into_owned());
        if first.is_none_or(|n| !skip_in_home(&n)) {
            walk(disk.tree, ROOT, false, &mut out);
        }
    } else {
        // Another folder or drive: all of it, minus hidden folders and packages.
        walk(disk.tree, ROOT, false, &mut out);
    }
    out
}

fn walk(t: &Tree, dir: NodeId, top: bool, out: &mut Vec<NodeId>) {
    if below(t, dir, ".tidemark-ignore").is_some() {
        return;
    }
    for c in t.children(dir) {
        let n = t.node(c);
        let name = t.name(c).to_string_lossy();
        match n.kind {
            Kind::File if n.flags & (flags::HARDLINK_DUP | flags::DATALESS) == 0 => out.push(c),
            Kind::Dir => {
                let ext = name.rsplit_once('.').map(|(_, e)| e.to_ascii_lowercase());
                let skip = (top && skip_in_home(&name))
                    || name.starts_with('.')
                    || name == "node_modules"
                    || ext.is_some_and(|e| PACKAGES.contains(&e.as_str()));
                if !skip {
                    walk(t, c, false, out);
                }
            }
            _ => {}
        }
    }
}

/// Files allocating at least `min` bytes, largest first.
pub fn large(t: &Tree, files: &[NodeId], min: u64) -> Vec<NodeId> {
    let mut v: Vec<NodeId> = files
        .iter()
        .copied()
        .filter(|&f| t.node(f).alloc >= min)
        .collect();
    v.sort_by_key(|&f| std::cmp::Reverse(t.node(f).alloc));
    v
}

/// Files of at least `min` bytes not changed since `before` (seconds since 1970), largest
/// first. Whether they were opened since is up to the caller (Spotlight, then access time).
pub fn unchanged_since(t: &Tree, files: &[NodeId], min: u64, before: i64) -> Vec<NodeId> {
    let mut v: Vec<NodeId> = files
        .iter()
        .copied()
        .filter(|&f| t.node(f).alloc >= min && t.node(f).mtime < before)
        .collect();
    v.sort_by_key(|&f| std::cmp::Reverse(t.node(f).alloc));
    v
}

/// Last access time of `path`, or `None` when it can't be read.
pub fn accessed(path: &Path) -> Option<i64> {
    fs::symlink_metadata(path).ok().map(|m| m.atime())
}

/// One copy in a duplicate group.
#[derive(Debug, Clone, PartialEq)]
pub struct Copy {
    pub path: PathBuf,
    /// Bytes on disk, freed when this copy is removed.
    pub alloc: u64,
    pub mtime: i64,
    pub dev: u64,
    pub ino: u64,
}

/// Progress of a duplicate search, readable from another thread.
#[derive(Default)]
pub struct DupProgress {
    pub cancel: AtomicBool,
    /// Bytes read so far, and the most it can read.
    pub done: AtomicU64,
    pub total: AtomicU64,
}

const EDGE: u64 = 64 * 1024;
const SF_DATALESS: u32 = 0x4000_0000;

/// Groups of files with identical content, biggest savings first. Files are compared by size,
/// then a hash of their first and last 64 KB, then a full SHA-256. Hard links and APFS clones
/// of one file share their storage, so they count as one copy. iCloud files not on this Mac
/// are never opened (that would download them). Returns `None` if cancelled.
pub fn duplicates(paths: Vec<PathBuf>, min: u64, p: &DupProgress) -> Option<Vec<Vec<Copy>>> {
    // Real files only, one entry per storage (inode, then clone family).
    let mut seen = HashMap::new();
    for path in paths {
        let Ok(m) = fs::symlink_metadata(&path) else {
            continue;
        };
        if !m.file_type().is_file() || m.len() < min || m.st_flags() & SF_DATALESS != 0 {
            continue;
        }
        let storage = (m.dev(), clone_id(&path).unwrap_or(m.ino()));
        seen.entry(storage).or_insert((
            m.len(),
            Copy {
                path,
                alloc: m.blocks() * 512,
                mtime: m.mtime(),
                dev: m.dev(),
                ino: m.ino(),
            },
        ));
    }
    let mut by_size: HashMap<u64, Vec<Copy>> = HashMap::new();
    for (len, c) in seen.into_values() {
        by_size.entry(len).or_default().push(c);
    }
    let sized: Vec<(u64, Vec<Copy>)> = by_size.into_iter().filter(|(_, v)| v.len() > 1).collect();
    p.total.store(
        sized.iter().map(|(l, v)| l * v.len() as u64).sum(),
        Ordering::Relaxed,
    );

    let mut out = Vec::new();
    for (len, group) in sized {
        for edge_group in split(group, |c| hash(&c.path, len, true, p))? {
            for full in split(edge_group, |c| hash(&c.path, len, false, p))? {
                out.push(full);
            }
        }
    }
    for g in &mut out {
        g.sort_by(|a, b| a.path.cmp(&b.path));
    }
    out.sort_by_key(|g| std::cmp::Reverse(g.iter().map(|c| c.alloc).sum::<u64>() - g[0].alloc));
    Some(out)
}

/// Splits `group` by `key`, keeping groups of two or more. Unreadable files drop out.
fn split(
    group: Vec<Copy>,
    mut key: impl FnMut(&Copy) -> Option<Option<[u8; 32]>>,
) -> Option<Vec<Vec<Copy>>> {
    let mut by: HashMap<[u8; 32], Vec<Copy>> = HashMap::new();
    for c in group {
        if let Some(k) = key(&c)? {
            by.entry(k).or_default().push(c);
        }
    }
    Some(by.into_values().filter(|v| v.len() > 1).collect())
}

/// SHA-256 of the file (or of its first and last 64 KB when `edges`). The outer `None` means
/// cancelled; the inner one that the file couldn't be read as it was.
fn hash(path: &Path, len: u64, edges: bool, p: &DupProgress) -> Option<Option<[u8; 32]>> {
    if p.cancel.load(Ordering::Relaxed) {
        return None;
    }
    let read = || -> std::io::Result<[u8; 32]> {
        let mut f = File::options()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW)
            .open(path)?;
        let m = f.metadata()?;
        if !m.file_type().is_file() || m.len() != len || m.st_flags() & SF_DATALESS != 0 {
            return Err(std::io::ErrorKind::InvalidData.into());
        }
        // Don't fill the page cache with files read once.
        unsafe { libc::fcntl(std::os::fd::AsRawFd::as_raw_fd(&f), libc::F_NOCACHE, 1) };
        let mut h = Sha256::new();
        let mut buf = vec![0u8; 1 << 20];
        let mut copy = |f: &mut File, mut n: u64| -> std::io::Result<()> {
            while n > 0 {
                if p.cancel.load(Ordering::Relaxed) {
                    return Err(std::io::ErrorKind::Interrupted.into());
                }
                let k = f.read(&mut buf[..n.min(1 << 20) as usize])?;
                if k == 0 {
                    return Err(std::io::ErrorKind::UnexpectedEof.into());
                }
                h.update(&buf[..k]);
                n -= k as u64;
                if !edges {
                    p.done.fetch_add(k as u64, Ordering::Relaxed);
                }
            }
            Ok(())
        };
        if edges && len > 2 * EDGE {
            copy(&mut f, EDGE)?;
            f.seek(SeekFrom::Start(len - EDGE))?;
            copy(&mut f, EDGE)?;
        } else {
            copy(&mut f, len)?;
        }
        Ok(h.finalize().into())
    };
    match read() {
        Ok(d) => Some(Some(d)),
        Err(e) if e.kind() == std::io::ErrorKind::Interrupted => None,
        Err(_) => Some(None),
    }
}

/// The APFS clone family of a file: clones made with `cp -c` or Finder's Duplicate share it
/// (and their storage). `None` on other file systems.
fn clone_id(path: &Path) -> Option<u64> {
    use std::os::unix::ffi::OsStrExt;
    #[repr(C, packed(4))]
    struct Out {
        len: u32,
        returned: libc::attribute_set_t,
        clone: u64,
    }
    let c = std::ffi::CString::new(path.as_os_str().as_bytes()).ok()?;
    let mut al: libc::attrlist = unsafe { std::mem::zeroed() };
    al.bitmapcount = libc::ATTR_BIT_MAP_COUNT;
    al.commonattr = libc::ATTR_CMN_RETURNED_ATTRS;
    al.forkattr = libc::ATTR_CMNEXT_CLONEID;
    let mut out: Out = unsafe { std::mem::zeroed() };
    let r = unsafe {
        libc::getattrlist(
            c.as_ptr(),
            (&mut al as *mut libc::attrlist).cast(),
            (&mut out as *mut Out).cast(),
            size_of::<Out>(),
            libc::FSOPT_ATTR_CMN_EXTENDED | libc::FSOPT_NOFOLLOW,
        )
    };
    let returned = out.returned;
    (r == 0 && returned.forkattr & libc::ATTR_CMNEXT_CLONEID != 0).then_some(out.clone)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Scan;
    use std::process::Command;

    fn random(path: &Path, bytes: usize) {
        let mut v = vec![0u8; bytes];
        File::open("/dev/urandom")
            .unwrap()
            .read_exact(&mut v)
            .unwrap();
        fs::write(path, v).unwrap();
    }

    /// `fs::copy` clones on APFS (shared storage); this writes a copy with its own storage.
    fn real_copy(from: impl AsRef<Path>, to: impl AsRef<Path>) {
        fs::write(to, fs::read(from).unwrap()).unwrap();
    }

    fn names(g: &[Copy], base: &Path) -> Vec<String> {
        g.iter()
            .map(|c| c.path.strip_prefix(base).unwrap().display().to_string())
            .collect()
    }

    #[test]
    fn scope_large_old_and_duplicates() {
        let t = tempfile::tempdir().unwrap();
        let home = t.path().canonicalize().unwrap();
        let mb = 1 << 20;
        for d in [
            "Docs",
            "Library/Caches",
            ".hidden",
            "X.app/Contents",
            "proj/node_modules",
            "Photos.photoslibrary",
            "Kept",
            "Ignored",
        ] {
            fs::create_dir_all(home.join(d)).unwrap();
        }
        fs::write(home.join("Ignored/.tidemark-ignore"), "").unwrap();
        random(&home.join("Docs/a.mov"), 3 * mb);
        real_copy(home.join("Docs/a.mov"), home.join("Docs/a copy.mov"));
        fs::hard_link(home.join("Docs/a.mov"), home.join("Docs/a link.mov")).unwrap();
        assert!(
            Command::new("cp")
                .args(["-c"])
                .arg(home.join("Docs/a.mov"))
                .arg(home.join("Docs/a clone.mov"))
                .status()
                .unwrap()
                .success()
        );
        for d in [
            "Library/Caches",
            ".hidden",
            "X.app/Contents",
            "proj/node_modules",
            "Photos.photoslibrary",
            "Ignored",
        ] {
            real_copy(home.join("Docs/a.mov"), home.join(d).join("a.mov"));
        }
        // Same size, different content; and same first and last 64 KB with a different middle.
        random(&home.join("Docs/b1"), 2 * mb);
        random(&home.join("Docs/b2"), 2 * mb);
        let mut m = fs::read(home.join("Docs/b1")).unwrap();
        m[mb] ^= 1;
        fs::write(home.join("Docs/b1 middle"), m).unwrap();
        random(&home.join("Kept/small"), 100_000);
        real_copy(home.join("Kept/small"), home.join("Kept/small copy"));
        assert!(
            Command::new("touch")
                .args(["-t", "202001010000"])
                .arg(home.join("Docs/b2"))
                .status()
                .unwrap()
                .success()
        );

        let report = Scan::new().run(&home).unwrap();
        let disk = Disk {
            tree: &report.tree,
            home: &home,
            root: &home,
        };
        let files = candidates(&disk);
        let mut seen: Vec<String> = files
            .iter()
            .map(|&f| {
                disk.path(f)
                    .strip_prefix(&home)
                    .unwrap()
                    .display()
                    .to_string()
            })
            .collect();
        seen.sort();
        // The hard link counts once (the scan marks the second sighting).
        assert_eq!(seen.len(), 8, "{seen:?}");
        assert!(
            seen.iter()
                .all(|s| s.starts_with("Docs/") || s.starts_with("Kept/")),
            "{seen:?}"
        );

        let large: Vec<NodeId> = large(&report.tree, &files, 2 * mb as u64);
        assert!(
            large.len() >= 5
                && large
                    .iter()
                    .all(|&f| report.tree.node(f).alloc >= 2 * mb as u64)
        );
        let old = unchanged_since(&report.tree, &files, mb as u64, 1_600_000_000);
        assert_eq!(old.len(), 1);
        assert!(disk.path(old[0]).ends_with("Docs/b2"));
        assert!(accessed(&home.join("Docs/b2")).is_some());

        let paths: Vec<PathBuf> = files.iter().map(|&f| disk.path(f)).collect();
        let p = DupProgress::default();
        let groups = duplicates(paths.clone(), 50_000, &p).unwrap();
        let got: Vec<Vec<String>> = groups.iter().map(|g| names(g, &home)).collect();
        // a.mov, its hard link and its clone share storage: one copy. Only the real copy pairs.
        assert_eq!(got.len(), 2, "{got:?}");
        assert_eq!(got[0].len(), 2);
        assert!(got[0].contains(&"Docs/a copy.mov".to_string()));
        assert_eq!(got[1], ["Kept/small", "Kept/small copy"]);
        assert!(p.done.load(Ordering::Relaxed) > 0);

        // Above the minimum size only.
        assert_eq!(duplicates(paths.clone(), 200_000, &p).unwrap().len(), 1);
        // Cancelled before it starts.
        let c = DupProgress::default();
        c.cancel.store(true, Ordering::Relaxed);
        assert!(duplicates(paths, 1, &c).is_none());
    }
}
