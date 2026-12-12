//! Parallel directory scanner for local macOS volumes: APFS and HFS+ disks, and exFAT, FAT and
//! NTFS external drives.
//!
//! - Reads each directory with `getattrlistbulk` (many entries per syscall).
//! - Never follows symlinks, never opens files, never crosses into another volume.
//! - Counts each hard-linked file once and records allocated (not logical) sizes.
//!
//! See docs/spikes/01-scanner.md for the measurements behind this design.

use crate::tree::{Entry, Kind, NodeId, ROOT, Tree, flags};
use libc::{
    ATTR_BIT_MAP_COUNT, ATTR_CMN_DEVID, ATTR_CMN_FILEID, ATTR_CMN_FLAGS, ATTR_CMN_MODTIME,
    ATTR_CMN_NAME, ATTR_CMN_OBJTYPE, ATTR_CMN_RETURNED_ATTRS, ATTR_DIR_ALLOCSIZE,
    ATTR_DIR_MOUNTSTATUS, ATTR_FILE_ALLOCSIZE, ATTR_FILE_LINKCOUNT, FSOPT_NOFOLLOW,
    FSOPT_RETURN_REALDEV, O_CLOEXEC, O_DIRECTORY, O_NOFOLLOW, O_RDONLY, attrlist, c_void,
};
use std::collections::{HashMap, HashSet};
use std::ffi::{CStr, CString};
use std::io;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering::Relaxed};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const SF_DATALESS: u32 = 0x4000_0000;
const DIR_MNTSTATUS_MNTPOINT: u32 = 0x1;
const DIR_MNTSTATUS_TRIGGER: u32 = 0x2; // autofs trigger: opening it would mount something
const VREG: u32 = 1;
const VDIR: u32 = 2;
const VLNK: u32 = 5;
const BUF_SIZE: usize = 256 * 1024;

/// A directory that was not scanned, and why.
#[derive(Debug, Clone)]
pub struct Skipped {
    pub path: PathBuf,
    /// Filesystem type for mount points (`devicefs`, `autofs`, `apfs`, …) or the error text.
    pub reason: String,
}

pub struct Report {
    pub tree: Tree,
    pub files: u64,
    pub dirs: u64,
    pub skipped_mounts: Vec<Skipped>,
    pub unreadable: Vec<Skipped>,
    pub cancelled: bool,
    pub elapsed: Duration,
}

#[derive(Debug, Clone, Default)]
pub struct ProgressSnapshot {
    pub files: u64,
    pub dirs: u64,
    pub bytes: u64,
    pub current: PathBuf,
}

/// One scan. Share it (`Arc<Scan>`) to read progress or cancel from another thread.
#[derive(Default)]
pub struct Scan {
    files: AtomicU64,
    dirs: AtomicU64,
    bytes: AtomicU64,
    current: Mutex<Vec<u8>>,
    cancel: AtomicBool,
    threads: usize,
    /// The tree being built, readable while the scan runs.
    live: Mutex<Option<Arc<Mutex<Tree>>>>,
}

struct Ctx<'a> {
    scan: &'a Scan,
    root_dev: i32,
    /// The scan never leaves the root's volume, so every folder has this filesystem.
    root_fs: String,
    tree: Arc<Mutex<Tree>>,
    inodes: Mutex<HashSet<(i32, u64)>>,
    mounts: HashMap<Vec<u8>, String>,
    skipped: Mutex<Vec<Skipped>>,
    unreadable: Mutex<Vec<Skipped>>,
}

impl Scan {
    pub fn new() -> Self {
        Self::default()
    }

    /// Worker threads (0 = one per CPU).
    pub fn with_threads(threads: usize) -> Self {
        Scan {
            threads,
            ..Self::default()
        }
    }

    pub fn cancel(&self) {
        self.cancel.store(true, Relaxed);
    }

    pub fn progress(&self) -> ProgressSnapshot {
        ProgressSnapshot {
            files: self.files.load(Relaxed),
            dirs: self.dirs.load(Relaxed),
            bytes: self.bytes.load(Relaxed),
            current: PathBuf::from(std::ffi::OsStr::from_bytes(&self.current.lock().unwrap())),
        }
    }

    /// Runs `f` on the tree of the scan in progress (running totals). `None` when no scan runs.
    pub fn with_live_tree<R>(&self, f: impl FnOnce(&Tree) -> R) -> Option<R> {
        let live = self.live.lock().unwrap();
        let tree = live.as_ref()?.lock().unwrap();
        Some(f(&tree))
    }

    /// Scans `root` (a directory on a local volume, see [`SCANNABLE`]). Blocks until done or cancelled.
    pub fn run(&self, root: &Path) -> io::Result<Report> {
        let start = Instant::now();
        let root = std::fs::canonicalize(root)?;
        let croot = CString::new(root.as_os_str().as_bytes())?;
        let fd = open_dir(&croot)?;
        let (st, fstype) = fstat_and_type(fd);
        unsafe { libc::close(fd) };
        let st = st?;
        if !SCANNABLE.contains(&fstype.as_str()) {
            return Err(io::Error::new(
                io::ErrorKind::Unsupported,
                format!("unsupported filesystem: {fstype}"),
            ));
        }

        let ctx = Ctx {
            scan: self,
            root_dev: st.st_dev,
            root_fs: fstype,
            tree: Arc::new(Mutex::new(Tree::new(
                root.clone(),
                st.st_blocks as u64 * 512,
                st.st_mtime,
            ))),
            inodes: Mutex::new(HashSet::new()),
            mounts: mount_table(),
            skipped: Mutex::new(Vec::new()),
            unreadable: Mutex::new(Vec::new()),
        };
        let pool = rayon::ThreadPoolBuilder::new()
            .num_threads(self.threads)
            .thread_name(|i| format!("tidemark-scan-{i}"))
            .build()
            .map_err(io::Error::other)?;
        *self.live.lock().unwrap() = Some(ctx.tree.clone());
        pool.install(|| scan_dir(&ctx, croot.into_bytes(), ROOT));

        // Readers only touch the tree while holding `live`, so after this no other reference remains.
        self.live.lock().unwrap().take();
        let mut tree = Arc::try_unwrap(ctx.tree)
            .ok()
            .expect("live tree still shared")
            .into_inner()
            .unwrap();
        tree.compute_totals();
        let mut skipped_mounts = ctx.skipped.into_inner().unwrap();
        skipped_mounts.sort_by(|a, b| a.path.cmp(&b.path));
        Ok(Report {
            tree,
            files: self.files.load(Relaxed),
            dirs: self.dirs.load(Relaxed),
            skipped_mounts,
            unreadable: ctx.unreadable.into_inner().unwrap(),
            cancelled: self.cancel.load(Relaxed),
            elapsed: start.elapsed(),
        })
    }
}

fn open_dir(path: &CStr) -> io::Result<i32> {
    let fd = unsafe {
        libc::open(
            path.as_ptr(),
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC,
        )
    };
    if fd < 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(fd)
    }
}

/// Local filesystems the scanner reads. Network shares (smbfs, nfs) are left out: walking them
/// file by file is very slow. exFAT, FAT (msdos) and NTFS are common on external drives.
const SCANNABLE: &[&str] = &["apfs", "hfs", "exfat", "msdos", "ntfs"];

fn fstat_and_type(fd: i32) -> (io::Result<libc::stat>, String) {
    let mut st: libc::stat = unsafe { std::mem::zeroed() };
    let mut sfs: libc::statfs = unsafe { std::mem::zeroed() };
    if unsafe { libc::fstat(fd, &mut st) } != 0 {
        return (Err(io::Error::last_os_error()), String::new());
    }
    let fstype = if unsafe { libc::fstatfs(fd, &mut sfs) } == 0 {
        unsafe { CStr::from_ptr(sfs.f_fstypename.as_ptr()) }
            .to_string_lossy()
            .into_owned()
    } else {
        String::new()
    };
    (Ok(st), fstype)
}

/// Mount point path → filesystem type, used to label skipped mounts without touching them.
fn mount_table() -> HashMap<Vec<u8>, String> {
    let mut out = HashMap::new();
    let mut ptr: *mut libc::statfs = std::ptr::null_mut();
    let n = unsafe { libc::getmntinfo(&mut ptr, libc::MNT_NOWAIT) };
    for i in 0..n.max(0) as usize {
        let m = unsafe { &*ptr.add(i) };
        let on = unsafe { CStr::from_ptr(m.f_mntonname.as_ptr()) }
            .to_bytes()
            .to_vec();
        let ty = unsafe { CStr::from_ptr(m.f_fstypename.as_ptr()) }
            .to_string_lossy()
            .into_owned();
        out.insert(on, ty);
    }
    out
}

#[inline]
fn rd<T: Copy>(buf: &[u8], off: usize) -> T {
    assert!(
        off + std::mem::size_of::<T>() <= buf.len(),
        "attribute buffer overrun"
    );
    unsafe { std::ptr::read_unaligned(buf.as_ptr().add(off) as *const T) }
}

fn child_path(parent: &[u8], name: &[u8]) -> Vec<u8> {
    let mut p = Vec::with_capacity(parent.len() + 1 + name.len());
    p.extend_from_slice(parent);
    if p.last() != Some(&b'/') {
        p.push(b'/');
    }
    p.extend_from_slice(name);
    p
}

fn os_path(b: &[u8]) -> PathBuf {
    PathBuf::from(std::ffi::OsStr::from_bytes(b))
}

fn scan_dir(ctx: &Ctx, path: Vec<u8>, id: NodeId) {
    let scan = ctx.scan;
    if scan.cancel.load(Relaxed) {
        return;
    }
    let cpath = CString::new(path.clone()).expect("paths from the kernel contain no NUL");
    let fd = match open_dir(&cpath) {
        Ok(fd) => fd,
        Err(e) => {
            ctx.tree.lock().unwrap().set_flag(id, flags::UNREADABLE);
            ctx.unreadable.lock().unwrap().push(Skipped {
                path: os_path(&path),
                reason: e.to_string(),
            });
            return;
        }
    };
    // Second guard: even if the parent listing missed a mount point, never read another device.
    let (st, fstype) = fstat_and_type(fd);
    if st.map(|s| s.st_dev != ctx.root_dev).unwrap_or(true) || fstype != ctx.root_fs {
        unsafe { libc::close(fd) };
        ctx.tree.lock().unwrap().set_flag(id, flags::MOUNT_SKIPPED);
        ctx.skipped.lock().unwrap().push(Skipped {
            path: os_path(&path),
            reason: fstype,
        });
        return;
    }
    scan.dirs.fetch_add(1, Relaxed);
    *scan.current.lock().unwrap() = path.clone();

    let mut al = attrlist {
        bitmapcount: ATTR_BIT_MAP_COUNT,
        reserved: 0,
        commonattr: ATTR_CMN_RETURNED_ATTRS
            | ATTR_CMN_NAME
            | ATTR_CMN_DEVID
            | ATTR_CMN_OBJTYPE
            | ATTR_CMN_MODTIME
            | ATTR_CMN_FLAGS
            | ATTR_CMN_FILEID,
        volattr: 0,
        dirattr: ATTR_DIR_MOUNTSTATUS | ATTR_DIR_ALLOCSIZE,
        fileattr: ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE,
        forkattr: 0,
    };
    let opts = (FSOPT_NOFOLLOW | FSOPT_RETURN_REALDEV) as u64;
    let mut buf = vec![0u8; BUF_SIZE];
    let mut names: Vec<u8> = Vec::new();
    // (name range in `names`, kind, flags, alloc, mtime, descend)
    let mut items: Vec<(usize, usize, Kind, u8, u64, i64, bool)> = Vec::new();
    let (mut files, mut bytes) = (0u64, 0u64);
    let mut read_any = false;

    loop {
        let n = unsafe {
            libc::getattrlistbulk(
                fd,
                &mut al as *mut _ as *mut c_void,
                buf.as_mut_ptr() as *mut c_void,
                buf.len(),
                opts,
            )
        };
        if n == 0 {
            break;
        }
        if n < 0 {
            let e = io::Error::last_os_error();
            // APFS quirk: after a batch that exactly filled the buffer, the next call can fail with ERANGE.
            if !(read_any && e.raw_os_error() == Some(libc::ERANGE)) {
                ctx.tree.lock().unwrap().set_flag(id, flags::UNREADABLE);
                ctx.unreadable.lock().unwrap().push(Skipped {
                    path: os_path(&path),
                    reason: e.to_string(),
                });
            }
            break;
        }
        read_any = true;
        let mut off = 0usize;
        for _ in 0..n {
            let len = rd::<u32>(&buf, off) as usize;
            let e = &buf[off..off + len];
            off += len;
            // attribute_set_t of what was actually returned: dir/file groups are only present
            // for entries of that type, so parse by these bits, not by a fixed layout.
            let ret_dir: u32 = rd(e, 4 + 8);
            let ret_file: u32 = rd(e, 4 + 12);
            let mut p = 4 + 20; // entry length + attribute_set_t
            let name_ref: i32 = rd(e, p);
            let name_len = rd::<u32>(e, p + 4) as usize;
            let name_start = (p as i64 + name_ref as i64) as usize;
            let name = &e[name_start..name_start + name_len.saturating_sub(1)]; // drop trailing NUL
            p += 8;
            let dev: i32 = rd(e, p);
            p += 4;
            let objtype: u32 = rd(e, p);
            p += 4;
            let mtime: i64 = rd(e, p); // timespec.tv_sec
            p += 16;
            let bsd_flags: u32 = rd(e, p);
            p += 4;
            let ino: u64 = rd(e, p);
            p += 8;
            let (mut mount_status, mut dir_alloc, mut nlink, mut file_alloc) =
                (0u32, 0i64, 1u32, 0i64);
            if ret_dir & ATTR_DIR_MOUNTSTATUS != 0 {
                mount_status = rd(e, p);
                p += 4;
            }
            if ret_dir & ATTR_DIR_ALLOCSIZE != 0 {
                dir_alloc = rd(e, p);
                p += 8;
            }
            if ret_file & ATTR_FILE_LINKCOUNT != 0 {
                nlink = rd(e, p);
                p += 4;
            }
            if ret_file & ATTR_FILE_ALLOCSIZE != 0 {
                file_alloc = rd(e, p);
            }

            let (kind, mut fl, mut alloc, mut descend) = match objtype {
                VDIR => (Kind::Dir, 0u8, dir_alloc.max(0) as u64, true),
                VREG => (Kind::File, 0, file_alloc.max(0) as u64, false),
                VLNK => (Kind::Symlink, 0, file_alloc.max(0) as u64, false),
                _ => (Kind::Other, 0, file_alloc.max(0) as u64, false),
            };
            if kind == Kind::Dir
                && (mount_status & (DIR_MNTSTATUS_MNTPOINT | DIR_MNTSTATUS_TRIGGER) != 0
                    || dev != ctx.root_dev)
            {
                descend = false;
                fl |= flags::MOUNT_SKIPPED;
                let full = child_path(&path, name);
                let reason = ctx.mounts.get(&full).cloned().unwrap_or_else(|| {
                    if mount_status & DIR_MNTSTATUS_TRIGGER != 0 {
                        "autofs trigger".into()
                    } else {
                        "other volume".into()
                    }
                });
                ctx.skipped.lock().unwrap().push(Skipped {
                    path: os_path(&full),
                    reason,
                });
            }
            if kind != Kind::Dir {
                files += 1;
                if bsd_flags & SF_DATALESS != 0 {
                    fl |= flags::DATALESS;
                }
                if nlink > 1 && !ctx.inodes.lock().unwrap().insert((dev, ino)) {
                    fl |= flags::HARDLINK_DUP;
                    alloc = 0;
                }
            }
            bytes += alloc;
            let s = names.len();
            names.extend_from_slice(name);
            items.push((s, names.len(), kind, fl, alloc, mtime, descend));
        }
    }
    unsafe { libc::close(fd) };
    scan.files.fetch_add(files, Relaxed);
    scan.bytes.fetch_add(bytes, Relaxed);

    let entries: Vec<Entry> = items
        .iter()
        .map(|&(s, e, kind, flags, alloc, mtime, _)| Entry {
            name: &names[s..e],
            kind,
            flags,
            alloc,
            mtime,
        })
        .collect();
    let first = ctx.tree.lock().unwrap().push_children(id, &entries);
    drop(entries);

    rayon::scope(|sc| {
        for (i, it) in items.iter().enumerate() {
            if it.6 {
                let child = child_path(&path, &names[it.0..it.1]);
                let child_id = first + i as NodeId;
                sc.spawn(move |_| scan_dir(ctx, child, child_id));
            }
        }
    });
}
