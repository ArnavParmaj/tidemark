//! UniFFI surface of the engine for the Swift app. Kept thin: no logic lives here.
//! Large data (layouts, listings) will cross as packed bytes; see docs/spikes/02-uniffi-bridge.md.

use std::sync::{Arc, Mutex};
use std::time::Duration;
use tidemark_engine::category::{Categories, categorize, user_facing};
use tidemark_engine::layout::{Request, layout};
use tidemark_engine::{Kind, NodeId, ROOT, Report, Scan, Tree};

uniffi::setup_scaffolding!();

#[derive(uniffi::Record)]
pub struct Progress {
    pub files: u64,
    pub dirs: u64,
    pub bytes: u64,
    pub current_path: String,
}

#[derive(uniffi::Record)]
pub struct ScanSummary {
    pub total_bytes: u64,
    pub files: u64,
    pub dirs: u64,
    pub unreadable_dirs: u64,
    pub skipped_mounts: u64,
    pub elapsed_ms: u64,
    pub cancelled: bool,
}

/// Receives events on a background thread; the Swift side forwards them to the main actor.
#[uniffi::export(with_foreign)]
pub trait ScanListener: Send + Sync {
    fn on_progress(&self, progress: Progress);
    fn on_finished(&self, summary: ScanSummary);
    fn on_failed(&self, message: String);
}

/// One file or folder, for lists and the details card.
#[derive(uniffi::Record)]
pub struct NodeInfo {
    pub id: u32,
    pub parent: u32,
    pub name: String,
    pub bytes: u64,
    pub category: u8,
    pub is_dir: bool,
    pub child_count: u32,
    pub mtime: i64,
    pub flags: u8,
}

/// Bytes per packed layout shape: see [`Scanner::layout`].
pub const SHAPE_BYTES: u32 = 64;

#[uniffi::export]
pub fn shape_stride() -> u32 {
    SHAPE_BYTES
}

struct Done {
    report: Report,
    cats: Categories,
}

#[derive(uniffi::Object)]
pub struct Scanner {
    scan: Mutex<Arc<Scan>>,
    done: Mutex<Option<Done>>,
}

impl Scanner {
    /// Runs `f` on the tree of the scan in progress (with running totals), else on the last result.
    fn read<R>(&self, f: impl FnOnce(&Tree, &Categories) -> R) -> Option<R> {
        let scan = self.scan.lock().unwrap().clone();
        let mut f = Some(f);
        if let Some(r) = scan.with_live_tree(|t| (f.take().unwrap())(t, &categorize(t))) {
            return Some(r);
        }
        let done = self.done.lock().unwrap();
        let d = done.as_ref()?;
        Some((f.take().unwrap())(&d.report.tree, &d.cats))
    }

    fn info(tree: &Tree, cats: &Categories, id: NodeId) -> NodeInfo {
        let n = tree.node(id);
        NodeInfo {
            id,
            parent: n.parent,
            name: if id == ROOT {
                user_facing(tree.root_path())
            } else {
                tree.name(id).to_string_lossy().into_owned()
            },
            bytes: n.total,
            category: cats.of[id as usize],
            is_dir: n.kind == Kind::Dir,
            child_count: tree.children(id).len() as u32,
            mtime: n.mtime,
            flags: n.flags,
        }
    }
}

#[uniffi::export]
impl Scanner {
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(Scanner {
            scan: Mutex::new(Arc::new(Scan::new())),
            done: Mutex::new(None),
        })
    }

    /// Starts scanning `path` on background threads and returns immediately.
    /// Progress arrives about every 100 ms, then exactly one `on_finished` or `on_failed`.
    pub fn start(self: Arc<Self>, path: String, listener: Arc<dyn ScanListener>) {
        let scan = Arc::new(Scan::new());
        *self.scan.lock().unwrap() = scan.clone();
        let running = Arc::new(());
        let ticker = {
            let (scan, listener, running) =
                (scan.clone(), listener.clone(), Arc::downgrade(&running));
            // Progress comes from a timer, never from the walk itself (spike 2 finding).
            std::thread::spawn(move || {
                while running.strong_count() > 0 {
                    std::thread::sleep(Duration::from_millis(100));
                    let p = scan.progress();
                    listener.on_progress(Progress {
                        files: p.files,
                        dirs: p.dirs,
                        bytes: p.bytes,
                        current_path: p.current.to_string_lossy().into_owned(),
                    });
                }
            })
        };
        std::thread::spawn(move || {
            let result = scan.run(path.as_ref());
            drop(running);
            ticker.join().ok();
            match result {
                Ok(r) => {
                    let summary = ScanSummary {
                        total_bytes: r.tree.node(ROOT).total,
                        files: r.files,
                        dirs: r.dirs,
                        unreadable_dirs: r.unreadable.len() as u64,
                        skipped_mounts: r.skipped_mounts.len() as u64,
                        elapsed_ms: r.elapsed.as_millis() as u64,
                        cancelled: r.cancelled,
                    };
                    let cats = categorize(&r.tree);
                    *self.done.lock().unwrap() = Some(Done { report: r, cats });
                    listener.on_finished(summary);
                }
                Err(e) => listener.on_failed(e.to_string()),
            }
        });
    }

    pub fn cancel(&self) {
        self.scan.lock().unwrap().cancel();
    }

    /// Sunburst and treemap shapes below `root`, packed little-endian, `shape_stride()` bytes each:
    /// id u32, kind u8 (0 node, 1 smaller items, 2 free, 3 hidden), depth u8, category u8, pad u8,
    /// bytes u64, then f64 x0, x1, rx, ry, rw, rh. Works during a scan (running totals) and after.
    /// `free` and `hidden` add root-level segments for the whole-disk view.
    pub fn layout(
        &self,
        root: u32,
        rings: u8,
        min_fraction: f64,
        aspect: f64,
        free: u64,
        hidden: u64,
    ) -> Vec<u8> {
        self.read(|tree, cats| {
            if root as usize >= tree.len() {
                return Vec::new();
            }
            let req = Request {
                root,
                rings,
                min_fraction,
                aspect,
                free,
                hidden,
            };
            let shapes = layout(tree, &cats.of, &req);
            let mut out = Vec::with_capacity(shapes.len() * SHAPE_BYTES as usize);
            for s in shapes {
                out.extend_from_slice(&s.id.to_le_bytes());
                out.extend_from_slice(&[s.kind as u8, s.depth, s.cat, 0]);
                out.extend_from_slice(&s.bytes.to_le_bytes());
                for v in [s.x0, s.x1, s.rx, s.ry, s.rw, s.rh] {
                    out.extend_from_slice(&v.to_le_bytes());
                }
            }
            out
        })
        .unwrap_or_default()
    }

    /// Details of one node, or `None` if there is no tree yet.
    pub fn node(&self, id: u32) -> Option<NodeInfo> {
        self.read(|t, c| ((id as usize) < t.len()).then(|| Self::info(t, c, id)))
            .flatten()
    }

    /// Children of a folder, largest first, at most `limit`.
    pub fn children(&self, id: u32, limit: u32) -> Vec<NodeInfo> {
        self.read(|t, c| {
            if id as usize >= t.len() {
                return Vec::new();
            }
            let mut kids: Vec<NodeId> = t.children(id).collect();
            kids.sort_by_key(|&k| std::cmp::Reverse(t.node(k).total));
            kids.truncate(limit as usize);
            kids.into_iter().map(|k| Self::info(t, c, k)).collect()
        })
        .unwrap_or_default()
    }

    /// The path as users see it (without the `/System/Volumes/Data` prefix).
    pub fn path(&self, id: u32) -> String {
        self.read(|t, _| {
            if (id as usize) < t.len() {
                user_facing(&t.path(id))
            } else {
                String::new()
            }
        })
        .unwrap_or_default()
    }

    /// Bytes per category (Apps, Developer, Media, Documents, Caches, iCloud, System, Other).
    pub fn category_totals(&self) -> Vec<u64> {
        self.read(|_, c| c.totals.to_vec()).unwrap_or_default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;

    struct Collect(Mutex<mpsc::Sender<String>>);
    impl ScanListener for Collect {
        fn on_progress(&self, _: Progress) {}
        fn on_finished(&self, s: ScanSummary) {
            self.0
                .lock()
                .unwrap()
                .send(format!("finished files={}", s.files))
                .unwrap();
        }
        fn on_failed(&self, m: String) {
            self.0.lock().unwrap().send(format!("failed {m}")).unwrap();
        }
    }

    #[test]
    fn start_reports_exactly_one_outcome() {
        let dir = std::env::temp_dir().join(format!("tidemark-ffi-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("f"), b"x").unwrap();
        for (path, want) in [
            (dir.to_string_lossy().into_owned(), "finished files=1"),
            ("/nope/missing".into(), "failed"),
        ] {
            let (tx, rx) = mpsc::channel();
            Scanner::new().start(path, Arc::new(Collect(Mutex::new(tx))));
            let got = rx.recv_timeout(Duration::from_secs(10)).unwrap();
            assert!(got.starts_with(want), "{got}");
            assert!(
                rx.recv_timeout(Duration::from_millis(300)).is_err(),
                "only one outcome"
            );
        }
        std::fs::remove_dir_all(dir).ok();
    }
}
