//! Spike 1: parallel getattrlistbulk walker vs du.
//! Usage: scan <path> [--private] [--threads N] [--single]
//! Prints allocated bytes (hard links counted once), counts, skipped mounts, errors.
use libc::*;
use std::collections::HashSet;
use std::ffi::{CStr, CString};
use std::sync::atomic::{AtomicU64, Ordering::Relaxed};
use std::sync::Mutex;
use std::time::Instant;

const SF_DATALESS: u32 = 0x4000_0000;
const VREG: u32 = 1;
const VDIR: u32 = 2;

#[derive(Default)]
struct Stats {
    bytes: AtomicU64,
    private: AtomicU64,
    files: AtomicU64,
    dirs: AtomicU64,
    dataless: AtomicU64,
    hardlink_dupes: AtomicU64,
    errors: AtomicU64,
    skipped_mounts: Mutex<Vec<String>>,
    inodes: Mutex<HashSet<(i32, u64)>>,
}

struct Cfg {
    root_dev: i32,
    private: bool,
}

#[inline]
fn rd<T: Copy>(buf: &[u8], off: usize) -> T {
    unsafe { std::ptr::read_unaligned(buf.as_ptr().add(off) as *const T) }
}

fn scan_dir(path: CString, cfg: &Cfg, st: &Stats) {
    let fd = unsafe { open(path.as_ptr(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) };
    if fd < 0 {
        st.errors.fetch_add(1, Relaxed);
        return;
    }
    // Device boundary + filesystem type guard (like du -x, plus devicefs/autofs/etc).
    let mut sfs: statfs = unsafe { std::mem::zeroed() };
    if unsafe { fstatfs(fd, &mut sfs) } == 0 {
        let fstype = unsafe { CStr::from_ptr(sfs.f_fstypename.as_ptr()) }.to_string_lossy().into_owned();
        let mut sb: stat = unsafe { std::mem::zeroed() };
        unsafe { fstat(fd, &mut sb) };
        if sb.st_dev != cfg.root_dev || !(fstype == "apfs" || fstype == "hfs") {
            st.skipped_mounts.lock().unwrap().push(format!("{} ({fstype})", path.to_string_lossy()));
            unsafe { close(fd) };
            return;
        }
    }
    st.dirs.fetch_add(1, Relaxed);

    let mut al = attrlist {
        bitmapcount: ATTR_BIT_MAP_COUNT,
        reserved: 0,
        commonattr: ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE
            | ATTR_CMN_FLAGS | ATTR_CMN_FILEID,
        volattr: 0,
        dirattr: 0,
        fileattr: ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE,
        forkattr: if cfg.private { ATTR_CMNEXT_PRIVATESIZE } else { 0 },
    };
    let mut opts = (FSOPT_NOFOLLOW | FSOPT_PACK_INVAL_ATTRS) as u64;
    if cfg.private {
        opts |= FSOPT_ATTR_CMN_EXTENDED as u64;
    }
    let mut buf = vec![0u8; 256 * 1024];
    let mut subdirs: Vec<CString> = Vec::new();
    loop {
        let n = unsafe {
            getattrlistbulk(fd, &mut al as *mut _ as *mut c_void, buf.as_mut_ptr() as *mut c_void, buf.len(), opts)
        };
        if n < 0 {
            // shortcut: ERANGE quirk on exactly-full buffers is just retried as end-of-dir here.
            st.errors.fetch_add(1, Relaxed);
            break;
        }
        if n == 0 {
            break;
        }
        let mut off = 0usize;
        for _ in 0..n {
            let len: u32 = rd(&buf, off);
            let e = &buf[off..off + len as usize];
            let mut p = 4 + 20; // length + attribute_set_t (5 x u32)
            let name_off: i32 = rd(e, p);
            let name_len: u32 = rd(e, p + 4);
            let name_start = (p as i64 + name_off as i64) as usize;
            let name = &e[name_start..name_start + name_len as usize - 1]; // strip NUL
            p += 8;
            let dev: i32 = rd(e, p);
            p += 4;
            let objtype: u32 = rd(e, p);
            p += 4;
            let flags: u32 = rd(e, p);
            p += 4;
            let ino: u64 = rd(e, p);
            p += 8;
            let nlink: u32 = rd(e, p);
            p += 4;
            let alloc: i64 = rd(e, p);
            p += 8;
            let private: i64 = if cfg.private { rd(e, p) } else { 0 };

            if objtype == VDIR {
                let mut child = path.as_bytes().to_vec();
                if child.last() != Some(&b'/') {
                    child.push(b'/');
                }
                child.extend_from_slice(name);
                subdirs.push(CString::new(child).unwrap());
            } else {
                if objtype == VREG && flags & SF_DATALESS != 0 {
                    st.dataless.fetch_add(1, Relaxed);
                }
                if nlink > 1 && !st.inodes.lock().unwrap().insert((dev, ino)) {
                    st.hardlink_dupes.fetch_add(1, Relaxed);
                } else {
                    st.bytes.fetch_add(alloc.max(0) as u64, Relaxed);
                    st.private.fetch_add(private.max(0) as u64, Relaxed);
                }
                st.files.fetch_add(1, Relaxed);
            }
            off += len as usize;
        }
    }
    unsafe { close(fd) };
    rayon::scope(|s| {
        for d in subdirs {
            s.spawn(move |_| scan_dir(d, cfg, st));
        }
    });
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let root = args.get(1).expect("usage: scan <path> [--private] [--threads N]");
    let private = args.iter().any(|a| a == "--private");
    let threads = args
        .iter()
        .position(|a| a == "--threads")
        .and_then(|i| args.get(i + 1))
        .and_then(|v| v.parse().ok())
        .unwrap_or(0);
    rayon::ThreadPoolBuilder::new().num_threads(threads).build_global().unwrap();

    let croot = CString::new(root.as_str()).unwrap();
    let mut sb: stat = unsafe { std::mem::zeroed() };
    assert_eq!(unsafe { stat(croot.as_ptr(), &mut sb) }, 0, "stat root");
    let cfg = Cfg { root_dev: sb.st_dev, private };
    let st = Stats::default();
    let t = Instant::now();
    scan_dir(croot, &cfg, &st);
    let el = t.elapsed();
    let mounts = st.skipped_mounts.lock().unwrap();
    println!(
        "root={root} threads={} private={private}\nelapsed_ms={}\nalloc_kib={}\nprivate_kib={}\nfiles={} dirs={} dataless={} hardlink_dupes={} errors={}\nskipped_mounts={}",
        rayon::current_num_threads(),
        el.as_millis(),
        st.bytes.load(Relaxed) / 1024,
        st.private.load(Relaxed) / 1024,
        st.files.load(Relaxed),
        st.dirs.load(Relaxed),
        st.dataless.load(Relaxed),
        st.hardlink_dupes.load(Relaxed),
        st.errors.load(Relaxed),
        mounts.len()
    );
    for m in mounts.iter().take(20) {
        println!("  skip: {m}");
    }
}
