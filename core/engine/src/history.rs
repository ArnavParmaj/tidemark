//! Undo log: one JSON line per action in `history/log.jsonl`, never rewritten (only "Clear
//! history" removes it), and restoring an item from the Trash to where it was.

use serde::{Deserialize, Serialize};
use std::ffi::CString;
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{FileExt, MetadataExt};
use std::path::{Path, PathBuf};

const FILE: &str = "log.jsonl";

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Action {
    /// An item was moved to the Trash or cleaned by its tool's command.
    Clean,
    /// A trashed item was put back.
    Restore,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Entry {
    pub action: Action,
    /// Seconds since the Unix epoch.
    pub time: i64,
    pub rule_id: String,
    pub name: String,
    /// The original path; empty for commands that clean a whole tool (e.g. a simulator runtime).
    pub path: String,
    /// Where the item is in the Trash; empty unless it was moved there.
    #[serde(default)]
    pub trash_path: String,
    pub bytes: u64,
    /// The command that ran, joined by spaces; empty for the Trash.
    #[serde(default)]
    pub command: String,
    /// Empty on success, else why it failed.
    #[serde(default)]
    pub error: String,
    /// Moved with the administrator prompt (a root-owned app); putting it back needs it too.
    #[serde(default)]
    pub admin: bool,
    /// File number of the item in the Trash, so Put Back never moves another file that later
    /// got the same Trash name. 0 in entries written before it was recorded.
    #[serde(default)]
    pub trash_ino: u64,
}

/// Appends one entry and flushes it before returning, so a crash halfway through a clean-up
/// still leaves a record of every item already moved.
pub fn append(dir: &Path, e: &Entry) -> io::Result<()> {
    fs::create_dir_all(dir)?;
    let mut line = serde_json::to_string(e).map_err(io::Error::other)?;
    line.push('\n');
    let mut f = OpenOptions::new()
        .create(true)
        .append(true)
        .read(true)
        .open(dir.join(FILE))?;
    // After a torn write the file ends mid-line; start on a fresh line so this entry survives.
    let mut last = [0u8];
    let len = f.metadata()?.len();
    if len > 0 && f.read_exact_at(&mut last, len - 1).is_ok() && last[0] != b'\n' {
        line.insert(0, '\n');
    }
    f.write_all(line.as_bytes())?;
    f.sync_data()
}

/// Every entry, oldest first. Lines that don't parse (a torn write, a newer format) are skipped.
pub fn read(dir: &Path) -> Vec<Entry> {
    fs::read_to_string(dir.join(FILE))
        .map(|s| {
            s.lines()
                .filter_map(|l| serde_json::from_str(l).ok())
                .collect()
        })
        .unwrap_or_default()
}

pub fn clear(dir: &Path) -> io::Result<()> {
    match fs::remove_file(dir.join(FILE)) {
        Err(e) if e.kind() != io::ErrorKind::NotFound => Err(e),
        _ => Ok(()),
    }
}

/// File number of `trash_path`, recorded when an item is logged; 0 if there is none.
pub fn ino(trash_path: &str) -> u64 {
    if trash_path.is_empty() {
        return 0;
    }
    fs::symlink_metadata(trash_path)
        .map(|m| m.ino())
        .unwrap_or(0)
}

/// Indexes of clean entries whose item is still in the Trash and was not put back since.
pub fn restorable(entries: &[Entry]) -> Vec<usize> {
    entries
        .iter()
        .enumerate()
        .filter(|(i, e)| {
            e.action == Action::Clean
                && e.error.is_empty()
                && !e.trash_path.is_empty()
                && fs::symlink_metadata(&e.trash_path)
                    .is_ok_and(|m| e.trash_ino == 0 || m.ino() == e.trash_ino)
                && !entries[i + 1..].iter().any(|r| {
                    r.action == Action::Restore
                        && r.error.is_empty()
                        && r.trash_path == e.trash_path
                })
        })
        .map(|(i, _)| i)
        .collect()
}

/// Moves a trashed item back to its original path, creating missing parent folders. Refuses,
/// atomically, if anything exists there now: nothing is ever overwritten.
pub fn restore(trash_path: &Path, original: &Path) -> Result<(), String> {
    if fs::symlink_metadata(trash_path).is_err() {
        return Err("It is no longer in the Trash.".into());
    }
    if fs::symlink_metadata(original).is_ok() {
        return Err("Something with the same name is there now.".into());
    }
    if let Some(parent) = original.parent() {
        fs::create_dir_all(parent).map_err(|e| format!("Could not recreate its folder: {e}"))?;
    }
    let c =
        |p: &Path| CString::new(p.as_os_str().as_bytes()).map_err(|_| "Invalid path.".to_string());
    let (from, to) = (c(trash_path)?, c(original)?);
    // RENAME_EXCL: fails instead of replacing if something appeared there in the meantime.
    if unsafe { libc::renamex_np(from.as_ptr(), to.as_ptr(), libc::RENAME_EXCL) } != 0 {
        let e = io::Error::last_os_error();
        return Err(match e.raw_os_error() {
            Some(libc::EEXIST) => "Something with the same name is there now.".into(),
            Some(libc::EXDEV) => {
                "It is on another disk than its Trash; move it back in Finder.".into()
            }
            _ => format!("Could not move it back: {e}"),
        });
    }
    Ok(())
}

/// Puts back the item of entry `index` and logs the restore (also a failed one).
pub fn restore_entry(dir: &Path, index: usize, now: i64) -> Result<(), String> {
    let log = read(dir);
    if !restorable(&log).contains(&index) {
        return Err("It is no longer in the Trash, or was already put back.".into());
    }
    let e = &log[index];
    let result = restore(Path::new(&e.trash_path), Path::new(&e.path));
    log_restore(dir, index, now, result)
}

/// Logs a put-back of entry `index` with its result, and returns that result. For admin items
/// the app checks the entry is restorable, moves the item itself, then logs it here.
pub fn log_restore(
    dir: &Path,
    index: usize,
    now: i64,
    result: Result<(), String>,
) -> Result<(), String> {
    let log = read(dir);
    let e = log.get(index).ok_or("History changed; open it again.")?;
    let entry = Entry {
        action: Action::Restore,
        time: now,
        error: result.clone().err().unwrap_or_default(),
        ..e.clone()
    };
    append(dir, &entry)
        .map_err(|e| format!("Put back, but the history could not be saved: {e}"))?;
    result
}

/// The folder the log lives in: `~/Library/Application Support/Tidemark/history`.
pub fn default_dir(home: &Path) -> PathBuf {
    home.join("Library/Application Support/Tidemark/history")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(action: Action, path: &Path, trash: &Path) -> Entry {
        Entry {
            action,
            time: 1,
            rule_id: "t.x".into(),
            name: "X".into(),
            path: path.display().to_string(),
            trash_path: trash.display().to_string(),
            bytes: 10,
            command: String::new(),
            error: String::new(),
            admin: false,
            trash_ino: ino(&trash.display().to_string()),
        }
    }

    #[test]
    fn log_restore_and_refuse() {
        let tmp = tempfile::tempdir().unwrap();
        let (dir, t) = (tmp.path().join("history"), tmp.path());
        let (orig, trash) = (t.join("proj/node_modules"), t.join("Trash/node_modules"));
        fs::create_dir_all(&trash).unwrap();
        fs::write(trash.join("a.js"), "x").unwrap();

        append(&dir, &entry(Action::Clean, &orig, &trash)).unwrap();
        // A torn last line is skipped, not fatal.
        fs::OpenOptions::new()
            .append(true)
            .open(dir.join(FILE))
            .unwrap()
            .write_all(b"{\"act")
            .unwrap();
        let log = read(&dir);
        assert_eq!(log.len(), 1);
        assert_eq!(restorable(&log), [0]);

        // Something new at the original path: refused, nothing moved.
        fs::create_dir_all(&orig).unwrap();
        assert!(restore(&trash, &orig).unwrap_err().contains("same name"));
        assert!(trash.join("a.js").exists());
        fs::remove_dir(&orig).unwrap();
        fs::remove_dir(t.join("proj")).unwrap();

        // Parent gone: recreated, item back.
        restore(&trash, &orig).unwrap();
        assert_eq!(fs::read_to_string(orig.join("a.js")).unwrap(), "x");
        assert!(!trash.exists());
        assert!(
            restore(&trash, &orig)
                .unwrap_err()
                .contains("no longer in the Trash")
        );

        append(&dir, &entry(Action::Restore, &orig, &trash)).unwrap();
        let log = read(&dir);
        assert_eq!(log.len(), 2);
        assert!(restorable(&log).is_empty());

        clear(&dir).unwrap();
        assert!(read(&dir).is_empty());
        clear(&dir).unwrap();
    }

    #[test]
    fn restore_entry_logs_and_refuses_twice() {
        let tmp = tempfile::tempdir().unwrap();
        let (dir, t) = (tmp.path().join("h"), tmp.path());
        let (orig, trash) = (t.join("a/cache"), t.join("Trash/cache"));
        fs::create_dir_all(&trash).unwrap();
        append(&dir, &entry(Action::Clean, &orig, &trash)).unwrap();
        restore_entry(&dir, 0, 5).unwrap();
        assert!(orig.is_dir());
        let log = read(&dir);
        assert_eq!((log[1].action.clone(), log[1].time), (Action::Restore, 5));
        assert!(restore_entry(&dir, 0, 6).is_err());
        assert!(restore_entry(&dir, 9, 6).is_err());

        // An item the app moved back itself (admin): logged although it has left the Trash.
        let (orig2, trash2) = (t.join("b/app"), t.join("Trash/app"));
        append(&dir, &entry(Action::Clean, &orig2, &trash2)).unwrap();
        let i = read(&dir).len() - 1;
        log_restore(&dir, i, 7, Ok(())).unwrap();
        assert_eq!(read(&dir).last().unwrap().action, Action::Restore);
        assert!(log_restore(&dir, 99, 7, Ok(())).is_err());
    }

    #[test]
    fn another_file_with_the_same_trash_name_is_not_put_back() {
        let tmp = tempfile::tempdir().unwrap();
        let (dir, t) = (tmp.path().join("h"), tmp.path());
        let (orig, trash) = (t.join("a/x"), t.join("Trash/x"));
        fs::create_dir_all(&trash).unwrap();
        append(&dir, &entry(Action::Clean, &orig, &trash)).unwrap();
        // The Trash is emptied, then another file named x is trashed.
        fs::remove_dir(&trash).unwrap();
        fs::write(&trash, "new").unwrap();
        assert!(restorable(&read(&dir)).is_empty());
        assert!(restore_entry(&dir, 0, 2).is_err());
        assert!(!orig.exists());
        // Old entries without a file number still restore.
        let mut old = entry(Action::Clean, &orig, &trash);
        old.trash_ino = 0;
        append(&dir, &old).unwrap();
        assert_eq!(restorable(&read(&dir)), [1]);
    }
}
