//! UniFFI surface of the engine for the Swift app. Kept thin: no logic lives here.
//! Large data (layouts, listings) will cross as packed bytes; see docs/spikes/02-uniffi-bridge.md.

use std::sync::{Arc, Mutex};
use std::time::Duration;
use tidemark_engine::{ROOT, Report, Scan};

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

#[derive(uniffi::Object)]
pub struct Scanner {
    scan: Arc<Scan>,
    report: Mutex<Option<Report>>,
}

#[uniffi::export]
impl Scanner {
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(Scanner {
            scan: Arc::new(Scan::new()),
            report: Mutex::new(None),
        })
    }

    /// Starts scanning `path` on background threads and returns immediately.
    /// Progress arrives about every 100 ms, then exactly one `on_finished` or `on_failed`.
    pub fn start(self: Arc<Self>, path: String, listener: Arc<dyn ScanListener>) {
        let running = Arc::new(());
        let ticker = {
            let (scan, listener, running) = (
                self.scan.clone(),
                listener.clone(),
                Arc::downgrade(&running),
            );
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
            let result = self.scan.run(path.as_ref());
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
                    *self.report.lock().unwrap() = Some(r);
                    listener.on_finished(summary);
                }
                Err(e) => listener.on_failed(e.to_string()),
            }
        });
    }

    pub fn cancel(&self) {
        self.scan.cancel();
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
