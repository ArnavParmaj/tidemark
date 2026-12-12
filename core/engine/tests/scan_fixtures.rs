//! Scanner tests on throwaway folder trees (never the real home folder).
//! The oracle is `du -x` in 512-byte blocks: allocated size, hard links once, no other volumes.

use std::fs;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::Path;
use std::process::Command;
use std::sync::Arc;
use tidemark_engine::{Kind, ROOT, Scan, flags};

fn du_bytes(p: &Path) -> u64 {
    let o = Command::new("du")
        .args(["-x", "-s"])
        .arg(p)
        .env("BLOCKSIZE", "512")
        .output()
        .unwrap();
    String::from_utf8_lossy(&o.stdout)
        .split_whitespace()
        .next()
        .unwrap()
        .parse::<u64>()
        .unwrap()
        * 512
}

fn write(p: &Path, bytes: usize) {
    // Random-ish content so APFS cannot store it compressed or inline.
    let data: Vec<u8> = (0..bytes)
        .map(|i| (i.wrapping_mul(2654435761) >> 13) as u8)
        .collect();
    fs::write(p, data).unwrap();
}

fn clone(src: &Path, dst: &Path) {
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt;
    let (s, d) = (
        CString::new(src.as_os_str().as_bytes()).unwrap(),
        CString::new(dst.as_os_str().as_bytes()).unwrap(),
    );
    assert_eq!(
        unsafe { libc_clonefile(s.as_ptr(), d.as_ptr(), 0) },
        0,
        "clonefile failed"
    );
}
unsafe extern "C" {
    #[link_name = "clonefile"]
    fn libc_clonefile(
        src: *const std::ffi::c_char,
        dst: *const std::ffi::c_char,
        flags: u32,
    ) -> i32;
}

#[test]
fn sizes_match_du_with_links_clones_sparse_and_symlinks() {
    let tmp = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let r = tmp.path();
    fs::create_dir_all(r.join("a/b/c")).unwrap();
    fs::create_dir(r.join("empty")).unwrap();
    write(&r.join("a/big.bin"), 3_000_000);
    write(&r.join("a/b/c/small.txt"), 100);
    fs::hard_link(r.join("a/big.bin"), r.join("hardlink.bin")).unwrap();
    clone(&r.join("a/big.bin"), &r.join("clone.bin"));
    fs::File::create(r.join("sparse.img"))
        .unwrap()
        .set_len(50_000_000)
        .unwrap();
    write(&outside.path().join("elsewhere.bin"), 2_000_000);
    symlink(outside.path(), r.join("link-to-outside")).unwrap();
    symlink(r, r.join("a/loop")).unwrap();

    let rep = Scan::new().run(r).unwrap();
    let t = &rep.tree;
    assert_eq!(t.node(ROOT).total, du_bytes(r), "total must equal du -x");
    assert!(!rep.cancelled);

    // Exactly one of the two hard-link names is counted.
    let big = t.find(Path::new("a/big.bin")).unwrap();
    let hl = t.find(Path::new("hardlink.bin")).unwrap();
    let dup_count = [big, hl]
        .iter()
        .filter(|&&i| t.node(i).flags & flags::HARDLINK_DUP != 0)
        .count();
    assert_eq!(dup_count, 1);
    assert!(t.node(big).alloc + t.node(hl).alloc >= 3_000_000);

    // A clone is a separate file: du and Finder both count its full allocation.
    assert!(t.node(t.find(Path::new("clone.bin")).unwrap()).alloc >= 3_000_000);

    // Sparse: 50 MB logical, (almost) nothing allocated.
    assert!(t.node(t.find(Path::new("sparse.img")).unwrap()).alloc < 100_000);

    // Symlinks are leaves; the scan does not follow them out of the root or into a loop.
    let l = t.find(Path::new("link-to-outside")).unwrap();
    assert_eq!(t.node(l).kind, Kind::Symlink);
    assert_eq!(t.children(l).len(), 0);
    assert_eq!(
        t.node(t.find(Path::new("a/loop")).unwrap()).kind,
        Kind::Symlink
    );

    // Paths round-trip, and empty folders exist with no children.
    let small = t.find(Path::new("a/b/c/small.txt")).unwrap();
    assert_eq!(
        t.path(small),
        fs::canonicalize(r).unwrap().join("a/b/c/small.txt")
    );
    assert_eq!(t.children(t.find(Path::new("empty")).unwrap()).len(), 0);
    assert_eq!(rep.files, 7); // big, small, hardlink, clone, sparse, 2 symlinks
}

#[test]
fn unreadable_folder_is_reported_not_fatal() {
    let tmp = tempfile::tempdir().unwrap();
    let locked = tmp.path().join("locked");
    fs::create_dir(&locked).unwrap();
    write(&locked.join("secret.bin"), 10_000);
    write(&tmp.path().join("visible.bin"), 10_000);
    fs::set_permissions(&locked, fs::Permissions::from_mode(0o000)).unwrap();

    let rep = Scan::new().run(tmp.path());
    fs::set_permissions(&locked, fs::Permissions::from_mode(0o755)).unwrap(); // so tempdir can clean up
    let rep = rep.unwrap();

    if unsafe { libc_geteuid() } == 0 {
        return; // root can read anything; nothing to assert
    }
    let id = rep.tree.find(Path::new("locked")).unwrap();
    assert!(rep.tree.node(id).flags & flags::UNREADABLE != 0);
    assert_eq!(rep.unreadable.len(), 1);
    assert!(rep.tree.find(Path::new("visible.bin")).is_some());
}
unsafe extern "C" {
    #[link_name = "geteuid"]
    fn libc_geteuid() -> u32;
}

/// Detaches a disk image even if the test panics.
struct Mounted(std::path::PathBuf);
impl Drop for Mounted {
    fn drop(&mut self) {
        let _ = Command::new("hdiutil")
            .args(["detach", "-force", "-quiet"])
            .arg(&self.0)
            .status();
    }
}

#[test]
fn never_crosses_into_a_mounted_volume() {
    let tmp = tempfile::tempdir().unwrap();
    let r = tmp.path();
    let img = r.join("vol.dmg");
    let mnt = r.join("mnt");
    fs::create_dir(&mnt).unwrap();
    write(&r.join("own.bin"), 100_000);

    let made = Command::new("hdiutil")
        .args([
            "create",
            "-quiet",
            "-size",
            "8m",
            "-fs",
            "APFS",
            "-volname",
            "TidemarkTest",
        ])
        .arg(&img)
        .status();
    let attached = made.is_ok_and(|s| s.success())
        && Command::new("hdiutil")
            .args(["attach", "-quiet", "-nobrowse", "-mountpoint"])
            .arg(&mnt)
            .arg(&img)
            .status()
            .is_ok_and(|s| s.success());
    if !attached {
        eprintln!("skipping: hdiutil could not create or attach a disk image here");
        return;
    }
    let _guard = Mounted(mnt.clone());
    write(&mnt.join("inside.bin"), 2_000_000);

    let rep = Scan::new().run(r).unwrap();
    let t = &rep.tree;
    let m = t.find(Path::new("mnt")).unwrap();
    assert!(
        t.node(m).flags & flags::MOUNT_SKIPPED != 0,
        "mount point must be flagged"
    );
    assert_eq!(t.children(m).len(), 0, "must not list the other volume");
    assert!(
        t.node(ROOT).total
            < 2_000_000 + t.node(t.find(Path::new("vol.dmg")).unwrap()).alloc + 200_000
    );
    assert_eq!(rep.skipped_mounts.len(), 1);
    assert_eq!(rep.skipped_mounts[0].reason, "apfs");
}

/// Attaches a fresh disk image of `fs` at `mnt`, or `None` where hdiutil is unavailable.
fn attach(img: &Path, mnt: &Path, fs: &str) -> Option<Mounted> {
    let ok = |c: &mut Command| c.status().is_ok_and(|s| s.success());
    (ok(Command::new("hdiutil")
        .args([
            "create", "-quiet", "-size", "8m", "-fs", fs, "-volname", "TMTEST",
        ])
        .arg(img))
        && ok(Command::new("hdiutil")
            .args(["attach", "-quiet", "-nobrowse", "-mountpoint"])
            .arg(mnt)
            .arg(img)))
    .then(|| Mounted(mnt.to_path_buf()))
}

#[test]
fn scans_an_exfat_drive() {
    let tmp = tempfile::tempdir().unwrap();
    let mnt = tmp.path().join("mnt");
    fs::create_dir(&mnt).unwrap();
    let Some(_guard) = attach(&tmp.path().join("x.dmg"), &mnt, "ExFAT") else {
        eprintln!("skipping: hdiutil could not create or attach a disk image here");
        return;
    };
    fs::create_dir(mnt.join("photos")).unwrap();
    write(&mnt.join("photos/a.bin"), 1_000_000);
    write(&mnt.join("b.bin"), 300_000);

    let rep = Scan::new().run(&mnt).unwrap();
    let t = &rep.tree;
    let a = t
        .find(Path::new("photos/a.bin"))
        .expect("files on exFAT are listed");
    assert!(t.node(a).alloc >= 1_000_000, "allocated size is read");
    assert!(t.node(ROOT).total >= 1_300_000);
    assert!(rep.unreadable.is_empty() && rep.skipped_mounts.is_empty());
}

#[test]
fn cancel_and_progress() {
    let tmp = tempfile::tempdir().unwrap();
    for i in 0..50 {
        let d = tmp.path().join(format!("d{i}"));
        fs::create_dir(&d).unwrap();
        write(&d.join("f"), 5_000);
    }
    let scan = Scan::new();
    let rep = scan.run(tmp.path()).unwrap();
    let p = scan.progress();
    assert_eq!((p.files, p.dirs), (rep.files, rep.dirs));
    assert_eq!((rep.files, rep.dirs), (50, 51));
    assert!(p.bytes >= 50 * 5_000 && p.bytes <= rep.tree.node(ROOT).total);

    let cancelled = Arc::new(Scan::new());
    cancelled.cancel();
    let rep = cancelled.run(tmp.path()).unwrap();
    assert!(rep.cancelled);
    assert_eq!(
        rep.tree.len(),
        1,
        "a cancelled scan stops before listing anything"
    );
}

#[test]
fn rejects_non_directory_root() {
    let tmp = tempfile::tempdir().unwrap();
    let f = tmp.path().join("file");
    write(&f, 10);
    assert!(Scan::new().run(&f).is_err());
    assert!(Scan::new().run(&tmp.path().join("missing")).is_err());
}
