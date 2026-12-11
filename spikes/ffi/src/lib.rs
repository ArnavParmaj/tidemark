//! Spike 2: UniFFI bridge — progress callbacks from a Rust worker thread, cancel, async fn, bulk records.
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::sync::Arc;
use std::time::{Duration, Instant};

uniffi::setup_scaffolding!();

#[uniffi::export(with_foreign)]
pub trait ScanListener: Send + Sync {
    fn on_progress(&self, files: u64, bytes: u64, current: String);
    fn on_done(&self, files: u64, bytes: u64, cancelled: bool);
}

#[derive(uniffi::Object, Default)]
pub struct Scan {
    cancel: AtomicBool,
}

fn walk(dir: &std::path::Path, s: &Scan, l: &dyn ScanListener, files: &mut u64, bytes: &mut u64, last: &mut Instant) {
    use std::os::unix::fs::MetadataExt;
    let Ok(rd) = std::fs::read_dir(dir) else { return };
    for e in rd.flatten() {
        if s.cancel.load(Relaxed) {
            return;
        }
        let Ok(md) = e.metadata() else { continue }; // symlink_metadata semantics (no follow)
        if md.is_dir() {
            walk(&e.path(), s, l, files, bytes, last);
        } else {
            *files += 1;
            *bytes += md.blocks() * 512;
        }
        if last.elapsed() >= Duration::from_millis(100) {
            *last = Instant::now();
            l.on_progress(*files, *bytes, e.path().to_string_lossy().into_owned());
        }
    }
}

#[uniffi::export]
impl Scan {
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }
    /// Runs on its own thread; returns immediately.
    pub fn start(self: Arc<Self>, path: String, listener: Arc<dyn ScanListener>) {
        std::thread::spawn(move || {
            let (mut f, mut b, mut last) = (0, 0, Instant::now());
            walk(std::path::Path::new(&path), &self, listener.as_ref(), &mut f, &mut b, &mut last);
            listener.on_done(f, b, self.cancel.load(Relaxed));
        });
    }
    pub fn cancel(&self) {
        self.cancel.store(true, Relaxed);
    }
}

#[derive(uniffi::Record)]
pub struct Rect {
    pub id: u32,
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
    pub depth: u8,
}

/// Stand-in for the layout module: n rectangles in a grid.
#[uniffi::export]
pub fn layout(n: u32, width: f32, height: f32) -> Vec<Rect> {
    let cols = (n as f32).sqrt().ceil() as u32;
    let (cw, ch) = (width / cols as f32, height / cols as f32);
    (0..n)
        .map(|i| Rect { id: i, x: (i % cols) as f32 * cw, y: (i / cols) as f32 * ch, w: cw, h: ch, depth: (i % 4) as u8 })
        .collect()
}

#[derive(Debug, uniffi::Error)]
pub enum TmError {
    NotFound { path: String },
}
impl std::fmt::Display for TmError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

/// Async export: exercises UniFFI's future bridge to Swift async/await.
#[uniffi::export]
pub async fn allocated_size(path: String) -> Result<u64, TmError> {
    use std::os::unix::fs::MetadataExt;
    std::fs::symlink_metadata(&path).map(|m| m.blocks() * 512).map_err(|_| TmError::NotFound { path })
}

/// Same layout, packed as little-endian f32 [x,y,w,h] per rect (crosses as Data, one copy).
#[uniffi::export]
pub fn layout_packed(n: u32, width: f32, height: f32) -> Vec<u8> {
    let mut out = Vec::with_capacity(n as usize * 16);
    for r in layout(n, width, height) {
        for v in [r.x, r.y, r.w, r.h] {
            out.extend_from_slice(&v.to_le_bytes());
        }
    }
    out
}
